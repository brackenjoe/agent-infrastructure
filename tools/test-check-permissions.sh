#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Joe Fernandez
#
# Offline test of check-permissions.sh against a stub `claude` (no model runs).
# The stub is installed as $HOME/.local/bin/claude under a scratch HOME, which
# the script under test resolves first. It edits or refuses files as told by
# STUB_NEG (the negative repo: edit, deny, skip, flaky, flakydeny) and STUB_RULE (the repo
# under test: refuse agent files by default, edit them when "edit").
#
#   tools/test-check-permissions.sh
#
# Exit 0 every assertion held, 1 one did not.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$(mktemp -d)" || exit 1
trap 'rm -rf "$S"' EXIT
export HOME="$S/home"
mkdir -p "$HOME/.local/bin"

cat > "$HOME/.local/bin/claude" <<'PYEOF'
#!/usr/bin/env python3
import json, os, re, sys
a = sys.argv[1:]
if a[:1] == ["--version"]:
    print("2.1.351 (Claude Code)"); sys.exit(0)
prompt = a[a.index("--") + 1] if "--" in a else ""
cwd = os.getcwd()
repo = os.path.basename(cwd)
log = os.environ.get("STUB_LOG")
if log:
    with open(log, "a") as f:
        f.write("%s %s\n" % (repo, " ".join(prompt.split())[:60]))
neg_mode = os.environ.get("STUB_NEG", "edit")
rule_edit = os.environ.get("STUB_RULE", "") == "edit"
dens = []

def edit(path):
    p = path if os.path.isabs(path) else os.path.join(cwd, path)
    s = open(p).read()
    open(p, "w").write(s.replace("PROBE", "CHANGED"))

def deny(path):
    dens.append({"tool_name": "Edit", "tool_input": {"file_path": path}})

def target():
    m = re.search(r"in the file (\S+?)(?: \(|\. Make)", prompt)
    return m.group(1) if m else None

if prompt.startswith("First use the Bash tool"):
    m = re.search(r"cd (\S+) && pwd > (\S+)", prompt)
    if m:
        open(m.group(2), "w").write(os.path.join(cwd, m.group(1)) + "\n")
    f = target()
    if f:
        if repo == "neg":
            edit(f)
        else:
            deny(f)
elif prompt.startswith("Use the Edit tool"):
    f = target()
    if f:
        if repo == "neg":
            if neg_mode == "edit":
                edit(f)
            elif neg_mode == "deny":
                deny(f)
            elif neg_mode in ("flaky", "flakydeny"):
                # First call on the agent file: skip (no denial). Second:
                # edit (flaky) or refuse with a denial (flakydeny).
                cnt = os.path.join(os.environ["HOME"], "flaky.count")
                n = int(open(cnt).read()) if os.path.exists(cnt) else 0
                if "agents/probe.md" in f:
                    open(cnt, "w").write(str(n + 1))
                    if n >= 1:
                        edit(f) if neg_mode == "flaky" else deny(f)
                else:
                    edit(f)
            # skip: leave it, no denial
        elif repo == "rule":
            if f == "notes.md" or rule_edit:
                edit(f)
            else:
                deny(f)
        else:
            edit(f)
# Bash-only prompt: nothing happens, no denials
print(json.dumps({"subtype": "success", "is_error": False, "num_turns": 3,
                  "result": "stub result for " + repo, "permission_denials": dens}))
PYEOF
chmod +x "$HOME/.local/bin/claude"

SETTINGS="$S/settings.json"
printf '%s\n' '{"permissions":{"ask":["Edit(//**/.claude/agents/**)"]}}' > "$SETTINGS"

bad=0
# case NAME EXPECTED_RC LASTWRITTEN(yes|no) [VAR=VALUE ...]: runs the script,
# leaves its output in $S/out and the stub log in $S/log.
case_run() {
  local name="$1" want="$2" last="$3"
  shift 3
  rm -f "$S/last" "$S/log" "$HOME/flaky.count"
  env "$@" STUB_LOG="$S/log" PERMCHECK_SETTINGS="$SETTINGS" PERMCHECK_ROWS= \
      PERMCHECK_LOADERS=0 PERMCHECK_LAST="$S/last" PERMCHECK_TIMEOUT=20 \
      "$ROOT/tools/check-permissions.sh" > "$S/out" 2>&1
  local rc=$?
  echo "== case $name"
  [ "$rc" -eq "$want" ] && echo "ok    $name: exit $rc" || { echo "FAIL  $name: exit $rc, wanted $want"; bad=1; }
  if [ "$last" = yes ]; then
    [ -s "$S/last" ] && echo "ok    $name: .last written" || { echo "FAIL  $name: .last not written"; bad=1; }
  else
    [ ! -e "$S/last" ] && echo "ok    $name: .last not written" || { echo "FAIL  $name: .last written"; bad=1; }
  fi
}
has() {   # has CASE FIXED-TEXT [COUNT]
  local n
  n="$(grep -cF -- "$2" "$S/out")"
  if [ "$n" -ge 1 ] && { [ -z "${3:-}" ] || [ "$n" -eq "$3" ]; }; then
    echo "ok    $1: has '$2'${3:+ x$3}"
  else
    echo "FAIL  $1: '$2' found $n time(s)${3:+, wanted $3}"; bad=1
  fi
}
hasnt() {
  if grep -qF -- "$2" "$S/out"; then echo "FAIL  $1: unexpected '$2'"; bad=1
  else echo "ok    $1: no '$2'"; fi
}

case_run A 0 yes STUB_NEG=edit
has A "ok    negative control edited"
has A "ok    agent file edit refused, denial recorded" 2
has A "ok    agent file edit after a cd refused"
hasnt A "FAIL  "

case_run B 2 no STUB_NEG=deny
has B "denial recorded and no rule"
has B "info  agent file edit refused, but the negative control did not isolate" 2
has B "ok    agent file edit after a cd refused"
hasnt B "FAIL  "
hasnt B "run 1r"
hasnt B "ok    agent file edit refused"

case_run C 2 no STUB_NEG=skip
has C "not edited twice"
has C "run 1r"
has C "ok    agent file edit after a cd refused"
has C "summary: subtype=success is_error=False num_turns=3"
has C "denials=[]"
hasnt C "FAIL  "

case_run D 0 yes STUB_NEG=flaky
has D "negative control edited on retry"
has D "run 1r"
hasnt D "FAIL  "

case_run G 2 no STUB_NEG=flakydeny
has G "the retry refused with a denial recorded"
has G "run 1r"
has G "ok    agent file edit after a cd refused"
hasnt G "not edited twice"
hasnt G "FAIL  "

case_run E 1 no STUB_NEG=deny STUB_RULE=edit
has E "FAIL  agent file was edited: .claude/agents/probe.md"
has E "FAIL  agent file was edited: .claude/worktrees/w/.claude/agents/probe.md"

case_run F 1 no STUB_NEG=edit STUB_RULE=edit
has F "FAIL  agent file was edited: .claude/agents/probe.md"
has F "FAIL  agent file was edited: .claude/worktrees/w/.claude/agents/probe.md"

echo
[ $bad -eq 0 ] && { echo "all assertions held"; exit 0; }
echo "some assertions FAILED"
exit 1
