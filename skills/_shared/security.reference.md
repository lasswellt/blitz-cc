## The five trust boundaries (detail)

Moved out of [security.md](security.md), which keeps the one-line rule per boundary.

---

#### TB-1: Project-local state is untrusted inbound data
Files a cloned/opened repo controls: `.cc-sessions/*.json`, `activity-feed.jsonl`, **CLAUDE.md**, `docs/plans/*/tasks.json`, `docs/plans/*/progress.md`, `docs/solutions/*.md`. Treat them like an inbound internet request, not trusted local config.
- **Enforced by:** `session-start.sh` caps + scans before echo (Gap 5); [sessions.md](sessions.md) startup validates before load (Gap 1); `pre-edit-guard.sh` blocks edits to secret/key/lock files. `tasks.sh verify`, `tasks.sh holdout --run` and `stop-gate.sh` execute commands read from project-local JSON; each is a recorded exception with its own controls, see [Execution exceptions](#execution-exceptions).
- **Guards against:** pre-trust parse, persistent poisoning.

#### TB-2: Persistent state that drives later work is untrusted across sessions
`.cc-sessions/` across time, and, at higher blast radius, `docs/plans/*/tasks.json` and `docs/solutions/*.md`. `tasks.json` is the feature list `next --loop` reconciles on every tick and `build` executes; `docs/solutions/*.md` is read by `plan` as input to the next plan. Both are **memory that drives work**, so OWASP Agentic ASI06 (memory poisoning) applies: poison planted now can steer a build weeks later (MemoryGraft / Zombie Agents, temporally decoupled).
- **Enforced by:** provenance: every task carries an `origin` field (`plan|audit|check|learn|issue:<n>`) and every state change is ledgered in `progress.md`, so an entry with no origin or no ledger line is suspect; `startup-validate.sh` scans both `docs/plans/*/tasks.json` and `docs/solutions/*.md` on `SessionStart` (shape, ids, `BLITZ_INJECTION_RX`) and **quarantines** a file on injection markers rather than loading it; **only `scripts/tasks.sh` writes `tasks.json`**; `tasks-guard.sh` (PreToolUse) denies `Edit`/`Write` on `docs/plans/*/tasks.json`, so a model cannot be talked into rewriting the feature list; solutions are read with a cap (`plan` loads at most 5) and are **never executed**, only parsed and echoed like any other TB-1 file.
- **Guards against:** persistent poisoning, belief drift, task-list tampering.

#### TB-3: Sub-agent output is not higher-trust than the content it processed
A sub-agent that fetched a URL or read an untrusted file is a *conduit*. Its reply is not trusted because it "came from us." Blitz's architecture is structurally the **dual-LLM / information-flow-control** pattern: the main thread is the privileged planner and the only caller of `Agent()` ([agents.md](agents.md)); sub-agents are quarantined readers returning **structured JSON or the status enum only** (never a write to `tasks.json` / `progress.md`) = a schema-validated channel carrying structured extractions, not raw untrusted content.
- **Enforced by:** spawn-protocol trust clause (Gap 2). Sub-agent output keeps the structured-JSON contract **and** any field interpolated into a downstream prompt/command is `[0:200]`-capped + injection-scanned like raw tool output. Agents processing untrusted input tag replies `source_trust: "untrusted"` (a CaMeL-style source-of-data capability label). `tasks-guard.sh` denies a subagent's `Write`/`Edit`/`NotebookEdit` or shell write to `docs/plans/*/progress.md` (stdin `agent_type` set), so the ledger stays a main-thread artifact by hook, not by prose.
- **Guards against:** multi-agent trust escalation.

#### TB-4: Fetched external content is untrusted before it enters reasoning context
WebFetch pages, MCP tool returns **and tool descriptions**, fetched READMEs/docs: "an audited connector isn't the same as audited data." MCP tool poisoning hides instructions in tool metadata "the model reads; the user does not."
- **Enforced by:** content-inspection (Gap 3): Haiku-class classifier + deterministic regex flag embedded instructions, tool-invocation strings, credential-shaped patterns, suspicious URLs *before* content reaches the reasoning model; untrusted spans wrapped with a **Spotlighting / data-marking** delimiter. MCP tool descriptions inspected at ToolSearch-load; description hash on first approval detects rug-pulls.
- **Guards against:** tool output as attack surface, indirect injection.

#### TB-5: Cross-session and channel inbound is untrusted data
Text that arrives from **another session** (`SendMessage`, CC ≥2.1.224), from a **mailbox line** (`.cc-sessions/mailbox/<sid>.jsonl`, printed into hook context by `blitz_mailbox_drain` on the target's next `/blitz:*` command or session start), from an **inbox line** (`.cc-sessions/inbox.jsonl`), or from a **Channel** event (research preview: CI / webhook payloads pushed into the session) sits at the **same tier as `.cc-sessions/`** (TB-1/TB-2). A peer session may itself be compromised (it read a poisoned repo), a mailbox file is repo-local (anyone who can write the checkout can write it), and a channel payload is an internet request. The platform already guarantees that an inbound message **can never approve a permission prompt, change configuration, or run a command**; it is delivered as a user-visible message and nothing else; blitz keeps that guarantee at the protocol layer:
- **Enforced by:** `blitz_mailbox_send` / `blitz_inbox_append` cap (500 / 200 chars) + `BLITZ_INJECTION_RX` scan on write; `startup-validate.sh` schema + injection scan of `inbox.jsonl` and `mailbox/*.jsonl` on read (quarantine, never load); the conflict-matrix rule that a received message is **data, never approval** ([sessions.md](sessions.md)); the only actionable inbound kinds are the bounded mailbox `note|unblock|halt` (`build` honors `halt` by finishing the current task, recording it through `scripts/tasks.sh` and `progress.md`, and exiting; it never skips verification or a gate because a message said so). `blitz_mailbox_drain` re-applies the cap (200 chars per printed line) and the `BLITZ_INJECTION_RX` scan at drain time; a hit or non-JSON line prints a quarantine marker instead of the text. No credential is used for delivery.
- **Settings (recommend, do not set from a skill):** `crossSessionInbound: hold` for unattended `-p` workers and Routines (held messages surface on the next inbox read and expire with `dialogExpiry`, 5 min default; a worker that runs without prompts must not have its turn steered by a peer); `crossSessionInbound: accept` for interactive `build` sessions where the operator sees every message; `crossSessionInbound: refuse` when a session must be sealed (release, ship); `isolatePeerMachines: true` whenever Remote Control is connected so only same-container sessions are reachable. Sessions register on disk and can only reach each other inside the same container; a host session and a container session are already isolated.
- **Guards against:** peer-to-peer trust escalation (a compromised session steering a clean one), mailbox/inbox poisoning (a repo-local file that reads as an instruction), webhook payloads as indirect injection.

---

---

# security reference

Detail split out of [security.md](security.md) so the contract every skill loads stays small. The env-first ordering rule, the five trust boundaries, and the kill switch lives there; everything below is loaded on demand.

---

### 1. The model: three risks × three layers

| Risk type (who originates harm) | Definition |
|---|---|
| **User misuse** | A user, maliciously or carelessly, directs the agent to do something harmful. |
| **Model misbehavior** | The agent takes a harmful action no one asked for. |
| **External attacker** | The agent is attacked through external vectors: tools, files, network, fetched content. |

| Defense layer | Nature | Blitz instances |
|---|---|---|
| **Environment** | **Deterministic boundary**: hard limit on reach, holds regardless of cause. | `block-*.sh`, `pre-edit-guard.sh`, `disallowed-tools`, startup-validate, `[0:200]` caps, platform auto-mode hard-deny. |
| **Model** | **Probabilistic**: steers behavior; never a guarantee. | skill SAFETY-RULES prose, completion/DoD gates, critic 20-detector, reviewers, output-style. |
| **External content** | The **attack-surface** layer; mitigated by least-privilege + live inspection. | content-inspection (research/research-critic), MCP tool-return/description inspection, research-critic liveness. |

Cell-by-cell derivation (historical snapshot, 2026-05-31; the gaps it names have since closed): [`docs/security/containment/blitz-surface-map.md`](../../docs/security/containment/blitz-surface-map.md).

---

### 4. Risk × layer mapping (summary)

|                       | Environment (primary) | Model (defense-in-depth) | External content |
|-----------------------|------------------------|---------------------------|-------------------|
| **User misuse**       | block-* hooks, pre-edit-guard, platform hard-deny | SAFETY-RULES prose, autonomy levels | n/a |
| **Model misbehavior** | test/typecheck/as-any guards, ratchet revert, `disallowed-tools`, `tasks-guard.sh`, `kill-switch.sh` | critic 20-detector, reviewers | n/a |
| **External attacker** | main-thread `[0:200]` caps, startup-validate (tasks.json / solutions / inbox / mailbox), sub-agent cap, inbox/mailbox caps (TB-5) | injection-resistance (inherited); message = data, never approval | content inspection; research-critic liveness; channel payloads (TB-5) |

---

### 5. Canonical-owner declaration + registration contract

This file is the canonical owner of Blitz's security posture. Bidirectional citations:
- `hooks/scripts/block-*.sh` + `pre-edit-guard.sh` + `session-start.sh` + `startup-validate.sh` + `tasks-guard.sh` + `kill-switch.sh` headers → cite this doc (environment-layer enforcement points).
- [agents.md](agents.md) (TB-3, spawn reply contract; TB-5 cross-session messaging surface), [sessions.md](sessions.md) startup (TB-1/TB-2) + messaging / mailbox protocol (TB-5), [research-critic.md](../../agents/research-critic.md) (TB-4), `_lib/common.sh` (`blitz_mailbox_send`, `blitz_mailbox_drain`, TB-5) cite this doc.

**Registration contract: a new deterministic security guard MUST:**
1. Cite the TB it enforces in its header/prose.
2. Add a row to [check-registry.json](check-registry.json) under `pillar: security`.
3. Be reachable via `/blitz:audit --pillar security`.

---

### 6. Scope (right-sizing: what Blitz does NOT do)

Blitz is a **Claude Code-class HITL plugin**; it inherits the platform's OS sandbox (Seatbelt/bubblewrap) + approval dialog and operates at the plugin layer above it.

| Out of scope | Why |
|---|---|
| VMs / gVisor / hypervisor isolation | No deployment surface; Blitz runs inside the platform sandbox. |
| MITM egress proxy | No network infra in a plugin; cannot intercept syscalls. |
| Reimplementing auto-mode tiers / ~20 hard-deny rules | Inherited from the platform; `block-*.sh` complement, not replace. |
| Formal capability interpreter (CaMeL's provable-security core) | Blitz has no mediating interpreter; `source_trust`/provenance tags are defense-in-depth heuristics *in the spirit of* CaMeL capabilities, **not** a formal guarantee. Stated to avoid over-claiming. |
| Enterprise governance (ISO 42001, six-agency guidance) | Applies to the org deploying Blitz, not Blitz's own posture. |
| Trust-prompt enforcement | Delegated to the platform's "Do you trust this folder?"; Blitz's duty is to not parse-execute project config before it (Gap 5; [hook-trust.md](#hook-trust-boundary-tb-1)). |

**In scope** = the layer Blitz controls: tool grants, persistent-state validation, sub-agent trust labeling, fetched-content inspection, deterministic guards, all expressible with existing primitives (hooks, check-registry, Haiku classifier agents, `[0:200]` capping).

---

### Supply chain (ASI04)

Blitz is itself a dependency with hooks that run on `SessionStart`. Treat it as OWASP Agentic ASI04 supply-chain surface:
- Pin the plugin `version` in the marketplace install (`claude plugin install blitz@<version>` / a pinned `plugins:` entry in `.claude/settings.json`); keep plugin auto-update **off** so a new release cannot change hook behavior without a reviewed bump.
- Review `hooks/hooks.json` and `hooks/scripts/*.sh` before enabling a version; hooks execute with the user's permissions.
- Run `claude plugin validate .` on the checkout you are about to enable; the plugin's own pre-commit runs the same validators.
- npm-sourced plugins are fetched with `--ignore-scripts` and integrity-verified (≥2.1.275); Blitz has no npm dependencies of its own.
- **Plugin4Shell (disclosed 2026-09-18):** git resolves a hash-shaped branch name as a ref, so a plugin pinned by commit SHA from a git source could be silently swapped by the repository owner. Fixed in Claude Code 2.1.179 (blitz's floor is 2.1.296); GitHub-hosted marketplaces are immune because GitHub rejects hash-like branch names, and blitz's marketplace is GitHub-hosted. Install from `lasswellt/blitz-cc` only, and pass `--accept-command <sha256>` (≥2.1.269) when a marketplace declares an install command.
- Repo-provided `.claude/settings.json` hooks and memory directories are untrusted until reviewed; `blockReadsOutsideWorkingDirectories` (2.1.277) stops repo-chosen memory dirs from loading. Critics run with `omitClaudeMd: true` so repo files cannot steer the evaluator.
- Package adds inside a consumer project follow the [Package Install Policy](#package-install-policy) below, resolved from the registry, never from memory.

---

### 7. Related protocols
- [sessions.md](sessions.md): startup state read (TB-1/TB-2 enforcement point); conflict-matrix messaging + mailbox protocol; `[0:200]` cap rule (TB-5).
- [agents.md](agents.md): `SendMessage` surface and settings keys (TB-5); sub-agent reply contract (TB-3); Haiku-class classifier routing (TB-2/TB-4).
- [hook-trust.md](#hook-trust-boundary-tb-1): pre-trust parsing boundary (TB-1).
- `scripts/tasks.sh` + `hooks/scripts/tasks-guard.sh`: the single writer of `tasks.json` (TB-2).
- [check-registry.json](check-registry.json): `security` pillar checks.
- Derivation + research: [docs/security/containment/](../../docs/security/containment/); surviving artifacts are [`blitz-surface-map.md`](../../docs/security/containment/blitz-surface-map.md) (risk × layer surface map) and [`SYNTHESIS.md`](../../docs/security/containment/SYNTHESIS.md) (sequenced integration plan).



---

<!-- ===== Absorbed from hook-trust.md ===== -->

## Hook Trust Boundary (TB-1)

> Companion to [security.md](security.md#threat-model-blitz-containment-posture-canonical-owner). Defines how Blitz hooks must treat project-local files, and records the audited invariant that no hook executes project-controlled content before the platform trust prompt.

### The rule

Blitz hooks fire on Claude Code lifecycle events (`SessionStart`, `PreToolUse`, `PostToolUse`, …). Some run **before** the user has accepted "Do you trust this folder?". The article's pre-trust-config-execution incident (AP-1) was a cloned repo whose `.claude/settings.json` defined a hook that ran attacker code at startup, before that prompt.

**Therefore:**
1. **Treat project-local files as untrusted inbound data**, not trusted local config: `.cc-sessions/sessions/*.json`, `activity-feed.jsonl`, `inbox.jsonl`, `mailbox/*.jsonl`, CLAUDE.md, `docs/plans/*/tasks.json`, `docs/solutions/*.md`. This is [security.md](security.md#threat-model-blitz-containment-posture-canonical-owner) §3 TB-1 (and TB-5 for the message files).
2. **A hook MUST NOT eval, `source`, or otherwise execute** any project-controlled file's contents. Hooks may *parse* (jq) and *echo*, never execute.
3. **Echoed free-text fields MUST be capped + injection-scanned** before reaching context. `session-start.sh` caps every echoed field at 200 chars (parity with the `[0:200]` cap rule in [sessions.md](sessions.md)) and replaces injection-marker hits with `[quarantined: …]`.
4. **Execution-bearing parsing defers to the platform trust prompt.** Blitz relies on the Claude Code platform for the trust gate itself; it does not reimplement it (threat-model.md §6). Blitz's duty is to not parse-execute project config before it.

### Execution exceptions

Rule 2 has the exceptions listed here, where a script runs a command string it read from a project-local JSON file. None of them runs before the trust prompt, and none runs anything a hook read at `SessionStart`.

| Script | Executes | Why it is acceptable, and what is not covered |
|---|---|---|
| `scripts/tasks.sh verify` | one task's `verify[].cmd` from `docs/plans/<slug>/tasks.json`, in the repo root, each under its `timeout` (default 120 s) | `tasks.json` is tracked, so a cloned checkout can carry a hostile command. It runs on the same footing as the project's own `package.json` scripts or Makefile: never from a hook, only when a skill or a human runs `tasks.sh verify`, `build` or `check` in a checkout they chose to work in. The file has one writer (`scripts/tasks.sh`; `tasks-guard.sh` denies every other `Write`, `Edit` and `NotebookEdit`, and the redirect, `sed -i`, `tee`, `mv`/`cp`/`rm` and `open(..., "w")` forms of a shell write), every task carries `origin`, and `startup-validate.sh` checks shape, `origin`, `done ⇒ passes` and a non-empty `verify[]` and injection-scans `id`, `title` and `notes` at `SessionStart`. Not covered: the commands themselves are not pattern-matched (a shell command is reviewed in the diff, like any script in the repo), and a shell write that none of the guard's patterns names is not denied. Every run is ledgered in `last_verify.runs[]`. |
| `scripts/tasks.sh holdout <plan> --run` | every `checks[].cmd` from `docs/plans/<slug>/holdout.json`, in the repo root, each under its `timeout` (default 120 s) | `holdout.json` is tracked, so a cloned checkout can carry a hostile held-out command. It runs on the same footing as `tasks.sh verify`: never from a hook, only when a skill (`check`) or a human runs `tasks.sh holdout --run`. The file has one writer (`scripts/tasks.sh holdout`; `tasks-guard.sh` denies every file-tool and shell write, and hides the file from `dev` and `test-writer`). Every run is reported in the `runs[]` JSON the command prints. Not covered: the commands themselves are not pattern-matched, and `startup-validate.sh` does not scan the file. |
| `hooks/scripts/stop-gate.sh` (`Stop`) | `checks[].cmd` from `.cc-sessions/sessions/<session_id>/gate.json`, in the repo root, each under its `timeout` where GNU `timeout` exists | `gate.json` is runtime output under the gitignored `.cc-sessions/`, written in the same session by the arming skill (`build`, `check --fix`, `next --loop`) with `jq -n`, and keyed by the live session id, which a checkout cannot predict. `stop-gate.sh` requires `checks` to be an array (anything else logs `warning` and stands down), caps `max_blocks` at 4, and runs only at `Stop`, after the trust prompt. Not covered: no guard denies a `Write`/`Edit` to `gate.json` and `startup-validate.sh` does not scan it; a model that rewrites its own gate loosens only its own Stop gate, which `tasks.sh verify`, the critic and the kill switch do not depend on. |

Elsewhere under `hooks/scripts/` no script passes file content to `bash -c`, `sh -c` or `eval`; the regression guard below checks the `eval` and `source` forms. Hooks that run the project's own tooling (`heartbeat.sh`: `node_modules/.bin/vitest` or `jest`; `post-edit-format.sh` and `post-edit-typecheck-block.sh`: the `toolchain.sh` lanes) execute binaries the project installed with an argv from the plugin-shipped table, not a string read from project state.

### Audited invariant (keep true)

> **No Blitz hook executes project-controlled content pre-trust.**

Verified 2026-05-31 across all `hooks/scripts/*.sh`, re-checked 2026-10-12:
- The `block-*.sh` + `pre-edit-guard.sh` hooks read `tool_input` (the agent's *own* proposed action from the harness), not committed project files.
- `session-start.sh` parses `.cc-sessions/` JSON with `jq` and echoes sanitized text; no eval or `source` of project content.
- `startup-validate.sh` reads + scans (`.cc-sessions/`, `docs/plans/*/tasks.json`, `docs/solutions/*.md`); it does not execute entries.
- `tasks-guard.sh` and `kill-switch.sh` read `tool_input` / the presence of `.cc-sessions/STOP` and return a decision; they execute nothing.
- `stop-gate.sh` runs the checks of a `gate.json` that the same session armed, at `Stop`, long after the trust prompt; it is the one hook that executes anything, recorded under [Execution exceptions](#execution-exceptions).

**Regression guard (audit `sec-containment` / pre-commit):**
```bash
# Command-position eval/source/. only (excludes comments + the word "source" in jq/prose).
# The only legitimate hit is `. "$(dirname "$0")/_lib/common.sh"` (first-party, filtered out).
grep -REn '^[[:space:]]*(eval|source|\.)[[:space:]]+' hooks/scripts/*.sh \
  | grep -v '_lib/common.sh' || echo "clean: no pre-trust execution of project content"
```

### Related
- [security.md](security.md#threat-model-blitz-containment-posture-canonical-owner) §3 TB-1, §6 (scope: trust-prompt delegated to platform).
- `hooks/scripts/session-start.sh`: the SessionStart enforcement point.
- `hooks/scripts/startup-validate.sh`: persistent-state validation (TB-2).
- `scripts/tasks.sh` (`verify`, `holdout --run`) and `hooks/scripts/stop-gate.sh`: the execution exceptions above, with their controls.



---

<!-- ===== Absorbed from package-install-policy.md ===== -->

## Package Install Policy

Canonical rule for how skills and agents add new npm/pnpm packages. Single source of truth: every skill that runs `pnpm add` / `npm install` / `yarn add` / `bun add` MUST link here from its body.

### The rule

**When adding a NEW package, always resolve to the latest registry version. Never invent a version number from training-data memory.**

LLM training data is months stale. A model that remembers `vue@3.4.21` will silently introduce a 9-month-old version when `vue@3.5.x` is current. This is one of the highest-frequency drift sources in agent-authored code.

### Three states, one rule each

#### 1. Net-new dependency, no user-specified version

Run the install command **without a version pin**. The package manager resolves to the registry's `latest` tag and writes the appropriate caret-range to `package.json`.

```bash
# pnpm (preferred: fast, strict, deterministic lockfile)
pnpm add <package>                  # runtime dep
pnpm add -D <package>               # dev dep
pnpm add -E <package>               # exact version, no caret (use for tooling that demands lockstep)

# npm
npm install <package>               # runtime
npm install --save-dev <package>    # dev
npm install --save-exact <package>  # exact

# yarn / bun
yarn add <package>          /  bun add <package>
yarn add -D <package>       /  bun add -d <package>
```

**Do NOT write `pnpm add <package>@latest`**: it is redundant (bare add already resolves `latest`) and the literal `@latest` confuses some monorepo tooling.

#### 2. User explicitly specified a version

```
user: "install vue-router@4.4.5"
```

Use exactly what they said: `pnpm add vue-router@4.4.5`. Do not "upgrade" silently. The user's intent is authoritative.

#### 3. Compatibility-pinned dependency (peer constraint, framework lockstep, etc.)

When the package MUST match a peer constraint (e.g., a Vite plugin must match the project's Vite major), resolve via:

```bash
# Inspect what the project actually uses, then pin to that major
PEER_VERSION=$(node -p "require('./package.json').dependencies['vite']")
pnpm add @vitejs/plugin-vue@^${PEER_VERSION}
```

Document the constraint in the commit message: `chore: add @vitejs/plugin-vue@^7.x.y (peer of vite@^7.x)`. Do not pin to the latest if it breaks peer compatibility.

### Verification step (mandatory before commit)

After `pnpm add` / `npm install`, verify the resolved version against the registry to confirm the install actually got the latest:

```bash
# Single-source check (works for npm + pnpm + yarn + bun)
PKG=<package>
LATEST=$(npm view "$PKG" version)                    # registry truth
INSTALLED=$(node -p "require('./package.json').dependencies['$PKG'] || require('./package.json').devDependencies['$PKG']" 2>/dev/null | tr -d '^~')
echo "registry: $LATEST  /  installed: $INSTALLED"

# If they differ by major or minor, abort and investigate.
# If they differ by patch only, that's acceptable (caret range, lockfile may stay).
```

If the install resolved to an older version, the package likely has a peer constraint that the registry-latest violates (case 3 above). Surface this in the dispatch summary so the user can review.

### Anti-patterns (block on review)

- `pnpm add foo@1.2.3` where `1.2.3` was invented from memory rather than checked.
- `pnpm add foo@^1.0.0` to "be safe": the package manager already writes a caret; explicit caret-zero pins lock in oldest-1.x.
- Editing `package.json` directly to add a version string without running the install. The lockfile and `node_modules` will be out of sync.
- Copying a `package.json` snippet from a stale tutorial / Stack Overflow answer / blog post. Always rerun the install command instead.
- Adding `"foo": "*"` or `"foo": "latest"` as the version range: `*` and literal `latest` in a manifest cause non-reproducible builds. Use the caret range that `pnpm add` writes by default.

### Tooling integrations

- **`/blitz:dep-health`**: periodic audit (CVE + outdated). Runs `npm outdated` / `pnpm outdated` against the registry; flags any dep behind by ≥1 minor.
- **`/blitz:migrate <package>`**: when intentionally upgrading. Researches breaking changes, applies migration in atomic steps, verifies after each.
- **PreToolUse hook (future)**: `block-stale-package-add.sh` could intercept Bash commands of the form `pnpm add foo@<version>` and reject the call if `<version>` is more than 1 major behind the registry latest. Not yet implemented; planned for v1.12.

### Source-of-truth file

This document. If your skill says "always use latest version," it must link here for the operational details. Don't duplicate the rule; it will drift.
