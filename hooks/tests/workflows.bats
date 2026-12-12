#!/usr/bin/env bats
# Contract tests for workflows/*.js: the args shape each skill passes is what the script accepts.
# The Workflow runtime is stubbed (agent/parallel/pipeline/phase/log) so only arg validation and
# result shaping run; no model is called. WF_AGENT_STUB (JS source of an async (prompt, opts)
# function) replaces the default agent stub for tests that need shaped replies.
load '_helpers'

WF="$HOOKS_DIR/../../workflows"

run_workflow() {  # run_workflow <script> <args-json>
  node --input-type=module -e "
    const fs = await import('node:fs');
    let src = fs.readFileSync('$WF/$1', 'utf8').replace(/^export const meta/m, 'const meta');
    globalThis.args = JSON.parse(process.argv[1]);
    globalThis.phase = () => {}; globalThis.log = () => {};
    globalThis.agent = process.env.WF_AGENT_STUB
      ? (0, eval)(process.env.WF_AGENT_STUB)
      : async (p, o) => ({ prompt: p.slice(0, 20), opts: o });
    globalThis.parallel = async (fns) => Promise.all(fns.map(f => f()));
    // pipeline(items, ...stages): each stage gets (prev, originalItem, index); a throwing stage yields null.
    globalThis.pipeline = async (items, ...stages) => Promise.all(items.map(async (item, i) => {
      let prev = item;
      try { for (const s of stages) prev = await s(prev, item, i); } catch { return null; }
      return prev;
    }));
    const fn = new (Object.getPrototypeOf(async function(){}).constructor)(src + '\n');
    try { console.log(JSON.stringify(await fn())); } catch (e) { console.error(e.message); process.exit(1); }
  " "$2"
}

@test "build-wave accepts {plan, wave, tasks, replySchema} and keys results by id" {
  run run_workflow build-wave.js '{"plan":"demo","wave":1,"tasks":[{"id":"T-001","role":"backend","prompt":"ROLE: backend"},{"id":"T-002","role":"test","prompt":"ROLE: test"}],"replySchema":{"type":"object"}}'
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.wave')" = "1" ]
  [ "$(printf '%s' "$output" | jq -r '.tasks[1].id')" = "T-002" ]
  [ "$(printf '%s' "$output" | jq -r '.tasks[0].result.opts.agentType')" = "blitz:dev" ]
  [ "$(printf '%s' "$output" | jq -r '.tasks[0].result.opts.isolation')" = "worktree" ]
}

@test "build-wave rejects the old {agents, storySchema} shape with a clear message" {
  run run_workflow build-wave.js '{"wave":1,"agents":[{"role":"backend","prompt":"x"}],"storySchema":{}}'
  [ "$status" -eq 1 ]
  [[ "$output" == *"args.tasks must be a non-empty array"* ]]
}

@test "review-fanout accepts {lenses, criticPrompt, surveySchema, criticSchema}" {
  run run_workflow review-fanout.js '{"lenses":[{"name":"security","prompt":"MODE: survey"}],"sequential":false,"criticPrompt":"MODE: reject","surveySchema":{"type":"object"},"criticSchema":{"type":"object"}}'
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.reviews[0].name')" = "security" ]
  [ "$(printf '%s' "$output" | jq -r '.critic.opts.agentType')" = "blitz:critic" ]
}

@test "audit-sweep accepts {roster, findingsSchema} and types its agents" {
  run run_workflow audit-sweep.js '{"roster":[{"name":"backend-a","prompt":"p"}],"findingsSchema":{"type":"object"}}'
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r '.agents[0].name')" = "backend-a" ]
  [ "$(printf '%s' "$output" | jq -r '.agents[0].result.opts.agentType')" = "general-purpose" ]
}

# --- site-audit.js (/blitz:site-audit-lenses) ---------------------------------------------------

SA_ARGS='{"out":"/tmp/out","url":"https://example.com","app":null,"competitors":["https://rival.example"],"source":null,"findingSchema":{"type":"object","properties":{"title":{"type":"string"}},"required":["title"]}}'

# A stub that answers by label: lens findings from $WF_FINDINGS (JSON keyed by lens name),
# refuter verdicts CONFIRMED for every id except those in $WF_SKIP_VERDICT, critic complete
# unless $WF_CRITIC_OPEN holds the gaps it should report.
SA_STUB='async (p, o) => {
  const L = o.label || "";
  const F = JSON.parse(process.env.WF_FINDINGS || "{}");
  if (L.startsWith("lens ")) { const n = L.slice(5).split(" ")[0]; return { findings: F[n] || [], discardedDrafts: [], verifiedClean: [], gaps: [], _opts: o }; }
  if (L.startsWith("refute ")) {
    const ids = [...p.matchAll(/"id":"([^"]+)"/g)].map(m => m[1]);
    const skip = (process.env.WF_SKIP_VERDICT || "").split(",");
    return { verdicts: [...new Set(ids)].filter(id => !skip.includes(id)).map(id => ({ id, verdict: "CONFIRMED", reason: "reproduced" })), _opts: o };
  }
  if (L.startsWith("benchmark synthesis")) return { markdown: "# b", topGaps: [], unread: [], _opts: o };
  if (L.startsWith("benchmark ")) return { scores: [], adopt: [], avoid: [], pagesRead: [], gaps: [], _opts: o };
  if (L.startsWith("completeness critic") && process.env.WF_CRITIC_OPEN) return { complete: false, gaps: JSON.parse(process.env.WF_CRITIC_OPEN) };
  if (L.startsWith("completeness critic")) return { complete: true, gaps: [], _opts: o, _untrusted: /UNTRUSTED DATA/.test(p) };
  return null;
}'

@test "site-audit rejects a bad args shape with a clear message" {
  run run_workflow site-audit.js '{"url":"https://example.com","findingSchema":{"type":"object"}}'
  [ "$status" -eq 1 ]; [[ "$output" == *"args.out"* ]]
  run run_workflow site-audit.js '{"out":"/o","url":"example.com","findingSchema":{"type":"object"}}'
  [ "$status" -eq 1 ]; [[ "$output" == *"args.url"* ]]
  run run_workflow site-audit.js '{"out":"/o","url":"https://example.com"}'
  [ "$status" -eq 1 ]; [[ "$output" == *"args.findingSchema"* ]]
  run run_workflow site-audit.js '{"out":"/o","url":"https://example.com","competitors":"a,b","findingSchema":{"type":"object"}}'
  [ "$status" -eq 1 ]; [[ "$output" == *"args.competitors"* ]]
  run run_workflow site-audit.js '{"out":"/o","url":"https://example.com","lenses":["vision","nope"],"findingSchema":{"type":"object"}}'
  [ "$status" -eq 1 ]; [[ "$output" == *"unknown lens"* ]]
  run run_workflow site-audit.js '{"out":"/o","url":"https://example.com","lenses":["source-trace"],"findingSchema":{"type":"object"}}'
  [ "$status" -eq 1 ]; [[ "$output" == *"needs args.source"* ]]
}

@test "site-audit returns {lenses, benchmark, deduped, verdicts, completeness} with typed agents" {
  WF_AGENT_STUB="$SA_STUB" run run_workflow site-audit.js "$SA_ARGS"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e 'has("lenses") and has("benchmark") and has("deduped") and has("verdicts") and has("completeness")'
  printf '%s' "$output" | jq -e '[.lenses[].name] == ["vision","drift-design-system","responsive","accessibility","performance-seo","conversion","brand-alignment"]'
  printf '%s' "$output" | jq -e '[.lenses[].result._opts | .model == "sonnet" and .effort == "medium" and .agentType == "general-purpose"] | all'
  printf '%s' "$output" | jq -e '.benchmark.competitors[0].result._opts.model == "sonnet" and .benchmark.synthesis._opts.agentType == "general-purpose"'
  printf '%s' "$output" | jq -e '.completeness.complete == true and .completeness.rounds[0].result._opts.model == "opus" and .completeness.rounds[0].result._opts.effort == "high" and .completeness.rounds[0].result._untrusted'
  # No competitors: the benchmark is skipped, not failed.
  WF_AGENT_STUB="$SA_STUB" run run_workflow site-audit.js "$(printf '%s' "$SA_ARGS" | jq -c '.competitors = []')"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.benchmark.skipped == "no competitors passed" and .benchmark.synthesis == null'
}

@test "site-audit runs the source-trace lens only when args.source is set" {
  WF_AGENT_STUB="$SA_STUB" run run_workflow site-audit.js "$SA_ARGS"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '[.lenses[].name] | index("source-trace") | not'
  WF_AGENT_STUB="$SA_STUB" run run_workflow site-audit.js "$(printf '%s' "$SA_ARGS" | jq -c '.source = "/src/site"')"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '[.lenses[].name] | index("source-trace")'
  WF_AGENT_STUB="$SA_STUB" run run_workflow site-audit.js "$(printf '%s' "$SA_ARGS" | jq -c '.source = "/src/site" | .lenses = ["vision","source-trace"]')"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '[.lenses[].name] == ["vision","source-trace"]'
}

@test "site-audit dedupe classes DUPLICATE, COINCIDENT and CLUSTER, and a missing verdict is UNVERIFIED" {
  export WF_FINDINGS='{
    "vision":[
      {"id":"V1","title":"Primary CTA button contrast too low","check":"vision","pages":["/pricing"],"severity":"P2","evidence":["a.png"]},
      {"id":"V2","title":"Primary CTA button contrast low","check":"vision","pages":["/pricing"],"severity":"P1","evidence":["b.png"]},
      {"id":"V3","title":"Hero heading spacing uneven","check":"vision","pages":["/","/about"],"severity":"P2"},
      {"id":"V4","title":"Hero heading margin uneven on mobile","check":"vision","pages":["/about","/contact"],"severity":"P3"}],
    "accessibility":[
      {"id":"A1","title":"CTA button text contrast below 4.5:1","check":"accessibility","pages":["https://example.com/pricing"],"severity":"P1","evidence":["c.png"]},
      {"id":"A2","title":"Skip link missing","check":"accessibility","pages":["/features"],"severity":"P2"}]}'
  export WF_SKIP_VERDICT="A2"
  WF_AGENT_STUB="$SA_STUB" run run_workflow site-audit.js "$SA_ARGS"
  [ "$status" -eq 0 ]
  # V1 and V2 are the same lens, same check, same page: DUPLICATE. A1 is another lens on the same page: COINCIDENT.
  printf '%s' "$output" | jq -e '[.deduped.relations[] | select(.a == "V1" and .b == "V2")][0].class == "DUPLICATE"'
  printf '%s' "$output" | jq -e '[.deduped.relations[] | select((.a == "V1" or .a == "V2") and .b == "A1")] | length > 0 and all(.class == "COINCIDENT")'
  # V3 and V4 overlap on /about only, with a weaker title match: CLUSTER, kept apart with one cluster id.
  printf '%s' "$output" | jq -e '[.deduped.relations[] | select(.a == "V3" and .b == "V4")][0].class == "CLUSTER"'
  printf '%s' "$output" | jq -e '[.deduped.findings[] | select(.id == "V3" or .id == "V4") | .cluster] | length == 2 and .[0] == .[1] and .[0] != null'
  # The merged CTA finding keeps the most severe member as primary and unions the evidence.
  printf '%s' "$output" | jq -e '[.deduped.findings[] | select(.members | index("V1"))][0] | .dedupe == "COINCIDENT" and (.members | length) == 3 and (.finding.evidence | sort) == ["a.png","b.png","c.png"] and (.lenses | sort) == ["accessibility","vision"]'
  printf '%s' "$output" | jq -e '.deduped.counts.input == 6 and .deduped.counts.output == 4'
  # One refuter per lens batch (opus, high); A2 got no verdict, so it is UNVERIFIED, never REFUTED.
  printf '%s' "$output" | jq -e '[.verdicts[] | select(.id == "A2")][0].verdict == "UNVERIFIED"'
  printf '%s' "$output" | jq -e '[.verdicts[] | select(.id != "A2") | .verdict] | all(. == "CONFIRMED")'
  printf '%s' "$output" | jq -e '(.verdicts | length) == 4'
}

@test "site-audit completeness gaps re-run their lens at most twice" {
  export WF_CRITIC_OPEN='[{"item":"/pricing dark","reason":"no verdict","lens":"vision"},{"item":"login area","reason":"needs an account","lens":"none"}]'
  WF_AGENT_STUB="$SA_STUB" run run_workflow site-audit.js "$SA_ARGS"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.completeness.extraRounds == 2 and (.completeness.rounds | length) == 3 and .completeness.complete == false'
  printf '%s' "$output" | jq -e '[.lenses[] | select(.name == "vision") | .round] == [0,1,2]'
  printf '%s' "$output" | jq -e '[.completeness.gaps[].item] == ["/pricing dark","login area"]'
}

@test "site-audit prompts send collector re-runs to a scratch root, never to the evidence root" {
  # Lens replies echo their prompt; the refuter and critic prompts are captured the same way.
  local stub='async (p, o) => {
    const L = o.label || "";
    if (L.startsWith("lens ")) return { findings: L === "lens vision" ? [{ id: "V1", title: "t", check: "vision", pages: ["/"] }] : [], discardedDrafts: [], verifiedClean: [], gaps: [], _prompt: p };
    if (L.startsWith("refute ")) return { verdicts: [{ id: "V1", verdict: "CONFIRMED", reason: "r" }], _prompt: p };
    if (L.startsWith("completeness critic")) return { complete: true, gaps: [], _prompt: p };
    return { markdown: "", topGaps: [], unread: [], scores: [], adopt: [], avoid: [], pagesRead: [], gaps: [] };
  }'
  WF_AGENT_STUB="$stub" run run_workflow site-audit.js "$(printf '%s' "$SA_ARGS" | jq -c '.competitors = []')"
  [ "$status" -eq 0 ]
  local prompts
  prompts="$(printf '%s' "$output" | jq -c '[.lenses[0].result._prompt, .completeness.rounds[0].result._prompt]')"
  printf '%s' "$prompts" | jq -e 'all(contains("probe --url <page url> --out /tmp/out/refutations/rerun-<finding id> --max-pages 1"))'
  printf '%s' "$prompts" | jq -e 'all(contains("Never give a re-run --out /tmp/out itself"))'
  printf '%s' "$prompts" | jq -e 'all(contains("--pages <path>") | not)'
}

@test "site-audit completeness follow-ups write lens-<name>-r<round>.json and keep the round-0 file" {
  local stub='async (p, o) => {
    const L = o.label || "";
    if (L.startsWith("lens ")) return { findings: [], discardedDrafts: [], verifiedClean: [], gaps: [], _prompt: p };
    if (L.startsWith("completeness critic r1")) return { complete: true, gaps: [] };
    if (L.startsWith("completeness critic")) return { complete: false, gaps: [{ item: "/pricing dark", reason: "no verdict", lens: "vision" }], _prompt: p };
    return { markdown: "", topGaps: [], unread: [], scores: [], adopt: [], avoid: [], pagesRead: [], gaps: [] };
  }'
  WF_AGENT_STUB="$stub" run run_workflow site-audit.js "$(printf '%s' "$SA_ARGS" | jq -c '.competitors = []')"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '[.lenses[] | select(.name == "vision") | .round] == [0,1]'
  local r0 r1
  r0="$(printf '%s' "$output" | jq -r '[.lenses[] | select(.name == "vision" and .round == 0)][0].result._prompt')"
  r1="$(printf '%s' "$output" | jq -r '[.lenses[] | select(.name == "vision" and .round == 1)][0].result._prompt')"
  [[ "$r0" == *"Write your full reply also to /tmp/out/state/lens-vision.json, then return it."* ]]
  [[ "$r0" != *"lens-vision-r"* ]]
  [[ "$r1" == *"Write your full reply also to /tmp/out/state/lens-vision-r1.json, then return it."* ]]
  [[ "$r1" == *"Leave /tmp/out/state/lens-vision.json and earlier round files as they are."* ]]
  [[ "$r1" == *"COMPLETENESS FOLLOW-UP"* ]]
  # The critic is told to read the round files too.
  printf '%s' "$output" | jq -e '.completeness.rounds[0].result._prompt | contains("lens-<name>-r<round>.json")'
}
