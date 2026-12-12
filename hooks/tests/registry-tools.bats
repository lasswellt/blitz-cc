#!/usr/bin/env bats
# registry-tools.bats: the cross-language det-22..25 rows of check-registry.json
# (gitleaks, osv-scanner, semgrep, lizard). Each row's detection.command runs
# against a fake tool on PATH; a missing tool must exit with the row's `skip`
# code, never with a `pass` code (quality.reference.md §Exit-code contract).
load _helpers

setup() {
  command -v jq >/dev/null || skip "jq not installed"
  REGISTRY="$HOOKS_DIR/../../skills/_shared/check-registry.json"
  setup_fake_repo
  git init -q . && git config user.email t@t && git config user.name t
  echo a > a.txt && git add -A && git commit -qm base && git branch -q base
  echo b > b.txt && git add -A && git commit -qm next
  export BLITZ_BASE=base
  mkdir -p "$FAKE_REPO/.fakebin"
}
teardown() { teardown_fake_repo; }

cmd_of()  { jq -r --arg id "$1" '.checks[] | select(.id==$id) | .detection.command' "$REGISTRY"; }
exit_of() { jq -c --arg id "$1" '.checks[] | select(.id==$id) | .detection.exit' "$REGISTRY"; }
# fake <tool> <stdout> <exit>: a stand-in binary that records its args
fake() {
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" > "%s/.fakebin/%s.args"\nprintf "%%s" %q\nexit %s\n' \
    "$FAKE_REPO" "$1" "$2" "$3" > "$FAKE_REPO/.fakebin/$1"
  chmod +x "$FAKE_REPO/.fakebin/$1"
}
# row <id>: run the row's command with only the fake tools plus the base system on PATH
row() { run env PATH="$FAKE_REPO/.fakebin:/usr/bin:/bin" bash -c "$(cmd_of "$1")"; }
in_exit() { jq -e --arg k "$2" --argjson c "$3" '.[$k] // [] | index($c) != null' <<<"$(exit_of "$1")" >/dev/null; }

@test "every new row declares skip:[3], disjoint from pass" {
  for id in det-21 det-22 det-23 det-24 det-25; do
    in_exit "$id" skip 3
    ! in_exit "$id" pass 3
  done
}

@test "a missing tool exits with the skip code on every row" {
  for id in det-22 det-23 det-24 det-25; do
    row "$id"; [ "$status" -eq 3 ]
  done
}

@test "det-22 gitleaks: scans base..HEAD, 7 is a finding, 0 a pass" {
  fake gitleaks '' 7; row det-22; [ "$status" -eq 7 ]; in_exit det-22 finding 7
  grep -q -- '--log-opts base..HEAD' .fakebin/gitleaks.args
  grep -q -- '--redact' .fakebin/gitleaks.args
  fake gitleaks '' 0; row det-22; [ "$status" -eq 0 ]; in_exit det-22 pass 0
}

@test "det-23 osv-scanner: counts vulnerabilities; no sources is 0; a crash is error" {
  fake osv-scanner '{"results":[{"packages":[{"vulnerabilities":[{"id":"GHSA-1"},{"id":"GHSA-2"}]},{"vulnerabilities":[]}]}]}' 1
  row det-23; [ "$status" -eq 0 ]; [ "$output" = "2" ]
  fake osv-scanner '' 128; row det-23; [ "$status" -eq 0 ]; [ "$output" = "0" ]
  fake osv-scanner '' 127; row det-23; [ "$status" -eq 2 ]
  fake osv-scanner 'not json' 0; row det-23; [ "$status" -eq 2 ]
}

@test "det-24 semgrep: baseline is the merge base; its own exit 3 maps to error" {
  fake semgrep '' 1; row det-24; [ "$status" -eq 1 ]; in_exit det-24 finding 1
  grep -q -- "--baseline-commit $(git rev-parse base)" .fakebin/semgrep.args
  grep -q -- '--metrics off' .fakebin/semgrep.args
  fake semgrep '' 3; row det-24; [ "$status" -eq 2 ]
  fake semgrep '' 0; row det-24; [ "$status" -eq 0 ]
}

@test "det-25 lizard: counts warnings; zero warnings prints 0" {
  fake lizard $'src/a.py:3: warning: f has 22 NLOC, 18 CCN\nsrc/b.go:9: warning: g has 40 NLOC, 16 CCN\n' 1
  row det-25; [ "$output" = "2" ]; ! in_exit det-25 error "$status"
  fake lizard '' 0; row det-25; [ "$output" = "0" ]; ! in_exit det-25 error "$status"
  grep -q -- '-C 15 -w' .fakebin/lizard.args
}
