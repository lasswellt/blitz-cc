#!/usr/bin/env bash
# skill-scan.sh: supply-chain scan of blitz's own shipped prompt and script surface.
#
# Snyk's ToxicSkills scan found critical issues in 13.4% of ~4,000 public skills
# (remote-fetch-and-run `!` lines, hidden Unicode, exfiltration). blitz ships skills,
# agents and bash hooks that run with the user's privileges, so CI holds them to:
#
#   bang-cmd     in every `!`cmd`` line in SKILL.md / agents / output styles, each command
#                of a pipeline or chain (split on | || && ; &) starts with an allow-listed
#                local, read-only command
#                (bash ${CLAUDE_PLUGIN_ROOT}/scripts/<name>.sh, git log|diff|status|show|
#                rev-parse|ls-files, git branch --show-current, cat, grep, head, tail, echo,
#                jq, ls, wc; sort with ordering flags only, reading stdin). Only '...', "..."
#                and backslash quoting is modelled: an open quote, brace expansion, any $
#                expansion but the plugin root or a whole quoted "$VAR" argument, process substitution, a line break or control character
#                inside the command, and the fenced ```! form are flagged
#   bang-danger  no network tool, pipe-to-shell, base64 decode, eval, sudo, URL, rm,
#                file write, or python import of os/subprocess/socket/urllib/requests
#                inside one
#   hidden-unicode  no zero-width or bidi control characters in any shipped text file
#   net-in-script   no network tool (curl, wget, nc, ssh, scp) in command position in hooks or scripts
#   launcher        no npx/bunx/uvx/pnpm dlx/yarn dlx/pipx run in hooks or scripts unless
#                it cannot download (`npx --no-install`) or pins an exact version
#                (name@1.2.3, name==1.2.3); run the project's node_modules/.bin instead
#                (either rule: a line may opt out with `# skill-scan: allow <reason>`)
#
# Usage: skill-scan.sh [--root DIR]     Exit: 0 clean · 1 findings · 2 usage
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
while [ $# -gt 0 ]; do
  case "$1" in
    --root) ROOT="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,27p' "$0"; exit 0 ;;
    *) echo "skill-scan: unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -d "$ROOT" ] || { echo "skill-scan: no such directory: $ROOT" >&2; exit 2; }

python3 - "$ROOT" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
findings = []
def add(p, n, rule, text):
    findings.append(f"{p.relative_to(root)}:{n}: {rule}: {text.strip()[:140]}")

# Every "!`" in the file opens a candidate command that runs to the next backtick, on this
# line or a later one. The lookahead makes matches overlap, so no pair of backticks can hide
# a later command, and the scan does not depend on reproducing how the platform decides which
# of them it runs: it checks a superset. Prose must not write a bare "!`".
BANG = re.compile(r'(?=!`([^`]*)`)')
FENCED = re.compile(r'```!')             # fenced form, anywhere on a line: not allow-listed at all
CTRL = re.compile('[\\x00-\\x1f\\x7f\\x85\\u2028\\u2029]')
ALLOW_FIRST = re.compile(r'''^\s*(
    bash\s+("\$\{CLAUDE_PLUGIN_ROOT\}/scripts/[A-Za-z0-9_-]+\.sh"|\$\{CLAUDE_PLUGIN_ROOT\}/scripts/[A-Za-z0-9_-]+\.sh)(?=\s|$) |
    git\s+(log|diff|status|show|rev-parse|ls-files)(?=\s|$) |
    git\s+branch\s+--show-current\s*$ |
    (cat|grep|head|tail|echo|jq|ls|wc)(?=\s|$) |
    sort(\s+-[bdfghiMnRrVu]+|\s+-k\s*[0-9][0-9.,A-Za-z]*|\s+-t\s*\S+)*\s*(2>/dev/null\s*)?$
)''', re.X)
SEP = re.compile(r'\|\||&&|;|\|&?|(?<![>&])&(?![>&])')
# The only redirects that are not file writes: to the null device, or a pure fd duplicate.
SAFE_REDIR = re.compile(r'[0-9]*>>?\s*/dev/null(?=[\s|;&)]|$)|[0-9]*>&[0-9]+(?=[\s|;&)]|$)')
WRITE_SEP = re.compile(r'>\|')
ROOT_VAR = '${CLAUDE_PLUGIN_ROOT}'
WHOLE_VAR = re.compile(r'"\$[A-Za-z_][A-Za-z0-9_]*"(?=\s|$)')
def writes_file(cmd):
    masked = mask_quotes(cmd)
    return masked is not None and '>' in SAFE_REDIR.sub('', masked)
def mask_quotes(cmd):
    """Walk the line as bash reads it. Returns the line with quoted and escaped characters
    replaced by 'x' (same length), or None when a quote is left open or the line uses brace
    expansion or any `$` expansion other than the plugin root (parameter, command, arithmetic,
    $'...'), which still runs inside double quotes, or process substitution."""
    out, state, i, n = [], None, 0, len(cmd)
    while i < n:
        c, nxt = cmd[i], cmd[i + 1] if i + 1 < n else ''
        if state == "'":
            if c == "'":
                state = None
            out.append('x')
        elif c == '\\' and nxt:
            out.append('xx'); i += 2; continue
        elif state is None and c == '"' and i and cmd[i - 1].isspace() and WHOLE_VAR.match(cmd, i):
            # A whole argument that is one quoted variable ("$DOC_PATH") cannot splice into a flag.
            m = WHOLE_VAR.match(cmd, i); out.append('x' * (m.end() - i)); i = m.end(); continue
        elif c == '$' and cmd.startswith(ROOT_VAR, i):
            out.append(ROOT_VAR if state is None else 'x' * len(ROOT_VAR)); i += len(ROOT_VAR); continue
        elif c in '`$' or (state is None and (c in '{}' or (c in '<>' and nxt == '('))):
            return None    # any other expansion: bash can build a flag or a path the scan never sees
        elif state == '"':
            if c == '"':
                state = None
            out.append('x')
        elif c in '\'"':
            state = c; out.append('x')
        else:
            out.append(c)
        i += 1
    return None if state else ''.join(out)
def bang_cmd_ok(cmd):
    if CTRL.search(cmd):
        return False
    masked = mask_quotes(cmd)
    if masked is None or WRITE_SEP.search(masked):
        return False
    start = 0
    for m in [*SEP.finditer(masked), None]:
        end = m.start() if m else len(cmd)
        if not ALLOW_FIRST.match(cmd[start:end]):
            return False
        start = m.end() if m else end
    return True
# Word lists are joined at run time so this file never spells a fetch-and-run pipeline.
NET_TOOLS = 'curl wget nc ncat ssh scp rsync ftp'.split()
SHELLS = 'sh bash zsh dash python3? node perl ruby'.split()
DANGER = [
    (re.compile(r'(^|[;&|(]\s*)(' + '|'.join(NET_TOOLS) + r')\b'), 'network tool'),
    (re.compile(r'\|\s*(' + '|'.join(SHELLS) + r')\b'), 'pipe to an interpreter'),
    (re.compile(r'base64\s+(-d|--decode)'), 'base64 decode'),
    (re.compile(r'\bev[a]l\b'), 'eval call'),
    (re.compile(r'\bsudo\b'), 'sudo'),
    (re.compile(r'https?://'), 'URL'),
    (re.compile(r'(^|[;&|]\s*)rm\s'), 'rm'),
    (re.compile(r'(^|\s)--output(?![A-Za-z-])'), 'file write'),
    (re.compile(r'\b(import\s+(os|subprocess|socket|urllib|requests|http)|__import__|os\.system|subprocess\.)'), 'python side effects'),
]
surfaces = list(root.glob('skills/*/SKILL.md')) + list(root.glob('agents/*.md')) + list(root.glob('output-styles/*.md'))
surfaces += list(root.glob('mods/*/skills/*/SKILL.md'))
for p in surfaces:
    text = p.read_text(errors='replace')
    for m in FENCED.finditer(text):
        add(p, text.count('\n', 0, m.start()) + 1, 'bang-cmd', 'fenced ```! block: use one inline line per command')
    for m in BANG.finditer(text):
        n, cmd = text.count('\n', 0, m.start()) + 1, m.group(1)
        shown = CTRL.sub(' ', cmd)
        if not bang_cmd_ok(cmd):
            add(p, n, 'bang-cmd', shown)
        if writes_file(cmd):
            add(p, n, 'bang-danger (file write)', shown)
        # Also read the line with quote characters and backslashes removed, which is what
        # bash hands the command: "--output=x" and --outpu\t=x are the same flag.
        bare = re.sub(r'[\'"\\]', '', cmd)
        for rx, what in DANGER:
            if rx.search(cmd) or rx.search(bare):
                add(p, n, f'bang-danger ({what})', shown)

HIDDEN = re.compile('[\u200b-\u200f\u202a-\u202e\u2066-\u2069]|(?<!^)\ufeff')
SKIP = {'.git', 'node_modules', '.cc-sessions', 'results'}
TEXT = [*root.rglob('*.md'), *root.rglob('*.sh'), *root.rglob('*.js'), *root.rglob('*.ts'),
        *root.rglob('*.tsx'), *root.rglob('*.json'), *root.rglob('*.yaml'), *root.rglob('*.yml'),
        *root.rglob('*.bash')]
for p in sorted(set(TEXT)):
    if not p.is_file() or SKIP & set(p.relative_to(root).parts):
        continue
    for n, line in enumerate(p.read_text(errors='replace').splitlines(), 1):
        if HIDDEN.search(line):
            add(p, n, 'hidden-unicode', repr(HIDDEN.search(line).group(0)))

NET = re.compile(r'(^|[;&|(`]\s*|\$\(\s*)(' + '|'.join(NET_TOOLS[:6]) + r')\s')
for p in list(root.glob('hooks/scripts/*.sh')) + list(root.glob('hooks/scripts/_lib/*.sh')) + list(root.glob('scripts/*.sh')):
    for n, line in enumerate(p.read_text(errors='replace').splitlines(), 1):
        code = line.split('#', 1)[0] if not line.lstrip().startswith('#') else ''
        if NET.search(code) and 'skill-scan: allow' not in line:
            add(p, n, 'net-in-script', line)

LAUNCH = re.compile(r'(^|[;&|(`\s"\[]|\$\(\s*)(npx|bunx|uvx|pnpm\s+dlx|yarn\s+dlx|pipx\s+run)\b(?P<rest>[^;&|\n]*)')  # skill-scan: allow the rule's own pattern
PINNED = re.compile(r'^\s*(--no-install\b|(-[^\s]+\s+)*[@A-Za-z0-9_./-]+(@\d+\.\d+\.\d+|==\d+\.\d+\.\d+)\b)')
for p in list(root.glob('hooks/scripts/*.sh')) + list(root.glob('hooks/scripts/_lib/*.sh')) + list(root.glob('scripts/*.sh')):
    for n, line in enumerate(p.read_text(errors='replace').splitlines(), 1):
        if line.lstrip().startswith('#') or 'skill-scan: allow' in line:
            continue
        for m in LAUNCH.finditer(line.split(' #', 1)[0]):
            if not PINNED.match(m.group('rest')):
                add(p, n, 'launcher', line)

for f in findings:
    print(f)
print(f"skill-scan: {'FAIL' if findings else 'OK'}: {len(findings)} finding(s) across {len(surfaces)} prompt files", file=sys.stderr)
sys.exit(1 if findings else 0)
PY
