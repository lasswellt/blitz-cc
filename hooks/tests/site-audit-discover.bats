#!/usr/bin/env bats
# site-audit discover: crawl and sweep alternate until a round adds no page and no state (fixed point).
# The loop logic runs against a fake runner (no browser); the integration tests seed pages.json with an empty
# sitemap so the crawl starts from the fixture's /discover page only, whose next page appears behind a tab.
load '_helpers'
load '_site_audit'

setup() {
  command -v node >/dev/null || skip "node not installed"
  command -v jq >/dev/null || skip "jq not installed"
}

teardown() { stop_site; }

# seed_state <out>: pages.json with no sitemap URLs and no robots rules, so crawl --resume visits --url only.
seed_state() {
  mkdir -p "$1/state"
  jq -n --arg u "$SITE_URL" '{pages: [], frontier: [], gaps: [], sitemap: {sources: [], urls: [], at: "2026-01-01T00:00:00Z"},
    robots: {url: ($u + "/robots.txt"), status: 200, sitemaps: [], disallow: [], allow: [], crawlDelay: null}}' > "$1/state/pages.json"
}

# fake_loop <out> <script>: run discoverLoop with a runner whose behaviour per call is given as JS
# (variables: sub, args, call, doc, save()). Prints {summary, calls} as JSON.
fake_loop() {
  node --input-type=module -e "
    import fs from 'node:fs';
    import path from 'node:path';
    const { discoverLoop } = await import('$SA_REPO/scripts/site-audit/discover.mjs');
    const { prepareOut } = await import('$SA_REPO/scripts/site-audit/lib.mjs');
    const out = process.argv[1];
    const paths = prepareOut(out);
    const calls = [];
    const run = async (sub, args) => {
      const call = calls.length;
      calls.push({ sub, args });
      const doc = fs.existsSync(paths.pages) ? JSON.parse(fs.readFileSync(paths.pages, 'utf8')) : { pages: [], frontier: [], states: [], gaps: [] };
      const save = () => fs.writeFileSync(paths.pages, JSON.stringify(doc));
      ${2}
      return { code: 0, summary: { sub } };
    };
    const opts = { url: 'http://127.0.0.1:9/', resume: process.argv[2] === 'resume' };
    const summary = await discoverLoop({ opts, paths, crawlArgs: ['--url', opts.url], sweepArgs: ['--url', opts.url], maxRounds: Number(process.argv[3] || 6), run, log: () => {} });
    console.log(JSON.stringify({ summary, calls }));
  " "$1" "${3:-fresh}" "${4:-6}" </dev/null
}

@test "discover: usage errors exit 2 and --help exits 0" {
  run_sa discover --out "$BATS_TEST_TMPDIR/out"
  [ "$status" -eq 2 ]
  run_sa discover --url http://127.0.0.1:9/ --out "$BATS_TEST_TMPDIR/out" --max-rounds 0
  [ "$status" -eq 2 ]
  run_sa discover --url http://127.0.0.1:9/ --out "$BATS_TEST_TMPDIR/out" --scheme sepia
  [ "$status" -eq 2 ]
  run_sa discover --url http://127.0.0.1:9/ --out "$BATS_TEST_TMPDIR/out" --bogus
  [ "$status" -eq 2 ]
  run_sa discover --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--max-rounds"* ]]
}

@test "discover loop: stops at the first round that adds no page and no state" {
  local out="$BATS_TEST_TMPDIR/out"
  mkdir -p "$out/state"
  echo '{"stale":true}' > "$out/state/interactions.jsonl"
  # Round 1 crawl finds /a, sweep adds /b to the frontier and a state; round 2 crawl visits /b; round 3 adds nothing.
  run fake_loop "$out" '
    if (sub === "crawl" && call === 0) { doc.pages = [{ url: "http://h/a" }]; doc.frontier = []; save(); }
    if (sub === "sweep" && call === 1) { doc.frontier = ["http://h/b"]; doc.states = [{ key: "s1" }]; save(); }
    if (sub === "crawl" && call === 2) { doc.pages.push({ url: "http://h/b" }); doc.frontier = []; save(); }'
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.summary.fixedPoint and .summary.roundsRun == 3 and .summary.gaps == []'
  # A fresh run starts crawl without --resume once; every sweep and every later crawl resumes.
  printf '%s' "$output" | jq -e '[.calls[] | (.args | index("--resume")) != null] == [false,true,true,true,true,true]'
  printf '%s' "$output" | jq -e '[.calls[].sub] == ["crawl","sweep","crawl","sweep","crawl","sweep"]'
  [ ! -f "$out/state/interactions.jsonl" ]
  [ "$(jq -s 'map([.round, .newPages, .newStates, .fixedPoint])' "$out/state/rounds.jsonl" | jq -c .)" = '[[1,2,1,false],[2,1,0,false],[3,0,0,true]]' ]
  jq -e '.fixedPoint and .rounds == 3' "$out/state/discover.json"
  jq -e '.discover.fixedPoint' "$out/state/run.json"
}

@test "discover loop: the round cap is a gap, unexplained frontier URLs are gaps, --resume continues the numbering" {
  local out="$BATS_TEST_TMPDIR/out"
  run fake_loop "$out" '
    if (sub === "sweep") { doc.frontier = ["http://h/n" + call]; doc.states = [...(doc.states || []), { key: "s" + call }]; save(); }' fresh 2
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.summary.fixedPoint == false and .summary.roundsRun == 2'
  printf '%s' "$output" | jq -e '.summary.gaps[0].item == "discover fixed point" and (.summary.gaps[0].reason | test("max-rounds 2"))'
  printf '%s' "$output" | jq -e '.summary.gaps[1] == {item: "http://h/n3", reason: "not crawled: discover max-rounds 2 cap reached", sub: "discover"}'
  # Every gap has an item and a reason, so coverage --check can read it.
  jq -e '[.gaps[] | (.item | length > 0) and (.reason | length > 0)] | all' "$out/state/discover.json"
  run fake_loop "$out" '' resume 3
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.summary.fixedPoint and .summary.roundsRun == 1 and .summary.rounds == 3'
  printf '%s' "$output" | jq -e '[.calls[] | (.args | index("--resume")) != null] | all'
  [ "$(jq -s '[.[].round]' "$out/state/rounds.jsonl" | jq -c .)" = '[1,2,3]' ]
}

@test "discover loop: a later sweep that loads none of its pages is a gap; a first sweep that loads nothing is fatal" {
  local out="$BATS_TEST_TMPDIR/out"
  # Round 1 sweeps /a and finds /b; round 2 crawls /b, but its sweep loads nothing (exit 4) and records a gap.
  run fake_loop "$out" '
    if (sub === "crawl" && call === 0) { doc.pages = [{ url: "http://h/a" }]; doc.frontier = []; save(); }
    if (sub === "sweep" && call === 1) { doc.swept = ["http://h/a"]; doc.frontier = ["http://h/b"]; save(); }
    if (sub === "crawl" && call === 2) { doc.pages.push({ url: "http://h/b" }); doc.frontier = []; save(); }
    if (sub === "sweep" && call > 1) {
      doc.gaps = [...(doc.gaps || []), { item: "http://h/b", reason: "page could not be loaded: HTTP 429", sub: "sweep" }];
      save();
      return { code: 4, summary: null };
    }'
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.summary.fixedPoint and .summary.roundsRun == 3'
  printf '%s' "$output" | jq -e '[.summary.gaps[].item] == ["sweep round 2", "sweep round 3"]'
  jq -e '[.gaps[] | (.item | length > 0) and (.reason | length > 0)] | all' "$out/state/discover.json"
  [ "$(jq -s 'length' "$out/state/rounds.jsonl")" -eq 3 ]
  # Nothing was ever swept: exit 4 from the first sweep stays fatal.
  rm -rf "$out"
  run node --input-type=module -e "
    const { discoverLoop } = await import('$SA_REPO/scripts/site-audit/discover.mjs');
    const { prepareOut } = await import('$SA_REPO/scripts/site-audit/lib.mjs');
    const paths = prepareOut('$out');
    try {
      await discoverLoop({ opts: { url: 'http://h/', resume: false }, paths, crawlArgs: [], sweepArgs: [], maxRounds: 3,
        run: async (sub) => ({ code: sub === 'sweep' ? 4 : 0, summary: null }), log: () => {} });
      console.log('no error');
    } catch (e) { console.log(e.exitCode); }
  " </dev/null
  [ "$status" -eq 0 ]
  [ "$output" = "4" ]
}

@test "discover: a failing sub-step exit code is propagated" {
  local out="$BATS_TEST_TMPDIR/out"
  run node --input-type=module -e "
    const { discoverLoop } = await import('$SA_REPO/scripts/site-audit/discover.mjs');
    const { prepareOut } = await import('$SA_REPO/scripts/site-audit/lib.mjs');
    const paths = prepareOut('$out');
    try {
      await discoverLoop({ opts: { url: 'http://h/', resume: false }, paths, crawlArgs: [], sweepArgs: [], maxRounds: 3,
        run: async (sub) => ({ code: sub === 'crawl' ? 4 : 0, summary: null }), log: () => {} });
    } catch (e) { console.log(e.exitCode); }
  " </dev/null
  [ "$status" -eq 0 ]
  [ "$output" = "4" ]
}

@test "discover: the tab-only page is crawled in a later round and the fixed point is reached with zero writes" {
  sa_require_browser
  start_site
  seed_state "$SA_OUT"
  run_sa discover --url "$SITE_URL/discover" --out "$SA_OUT" --rate 0 --resume --no-external
  [ "$status" -eq 0 ]
  [ "$(sa_writes)" -eq 0 ]
  local pages="$SA_OUT/state/pages.json" rounds="$SA_OUT/state/rounds.jsonl"
  # /discover/older.html is linked only from the "Older notes" tab panel: sweep finds it, the next crawl visits it.
  jq -e --arg u "$SITE_URL" '.pages[] | select(.url == ($u + "/discover/older.html")) | .status == 200 and .via == "sweep"' "$pages"
  jq -e '.frontier == [] and (.states | length) >= 2' "$pages"
  jq -e --arg u "$SITE_URL" '[.swept[]] | index($u + "/discover/older.html")' "$pages"
  # Round 1 found the page behind the tab, round 2 crawled and swept it, round 3 added nothing.
  [ "$(jq -s 'length' "$rounds")" -eq 3 ]
  [ "$(jq -s '.[0].newUrls' "$rounds")" -eq 1 ]
  [ "$(jq -s '.[1].visited' "$rounds")" -eq 1 ]
  jq -s -e '.[2] | .newPages == 0 and .newStates == 0 and .fixedPoint' "$rounds"
  jq -s -e '[.[] | has("round") and has("newPages") and has("newStates") and has("at")] | all' "$rounds"
  jq -e '.fixedPoint and .gaps == []' "$SA_OUT/state/discover.json"
  # Every control has an outcome; a second --resume run adds nothing and continues the numbering.
  [ "$(jq -s '[.[] | select(.outcome == null)] | length' "$SA_OUT/state/interactions.jsonl")" -eq 0 ]
  run_sa discover --url "$SITE_URL/discover" --out "$SA_OUT" --rate 0 --resume --no-external
  [ "$status" -eq 0 ]
  jq -s -e 'length == 4 and .[3].round == 4 and .[3].fixedPoint' "$rounds"
  [ "$(sa_writes)" -eq 0 ]
}
