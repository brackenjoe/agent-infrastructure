#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Joe Fernandez
#
# Test for tools/claude-hooks/audit-agent-guard.py, hook mode and scan mode.
# Exit 0 if every case passed, 1 if any failed, 2 if the hook or python3 is
# missing.
#
#   tools/test-audit-agent-guard.sh
#
# Offline. Hook JSON goes in on stdin; stdout and the exit code are checked.
# HOME is pointed into a temp dir holding three fake runs under
# ~/.cache/security-audit/: r1 (a sandbox, a target with excluded paths), r2
# (sandbox_available false) and r3 (no metadata: the fallback). The real home
# is never read. The wiring in .claude/settings.json is not tested, and
# neither is that Claude Code sends agent_type and agent_id from a subagent:
# nothing automated probes that (check-permissions.sh does not); the live
# check is by hand, a throwaway run whose auditor tries a call the hook must
# refuse. The refusal shapes the scan recognises are pinned from such a run.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
HOOK="$HERE/claude-hooks/audit-agent-guard.py"
command -v python3 >/dev/null || { echo "python3 not found" >&2; exit 2; }
[ -f "$HOOK" ] || { echo "hook not found: $HOOK" >&2; exit 2; }

TMP=$(mktemp -d) || { echo "mktemp failed" >&2; exit 2; }
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME"
CACHE="$HOME/.cache/security-audit"
R1="$CACHE/r1-2026-01-01-1"; R2="$CACHE/r2-2026-01-01-1"; R3="$CACHE/r3-2026-01-01-1"
T1="$R1/worktree/work/part"
S1="$R1/out/agents/h1/scratch"
for r in "$R1" "$R2" "$R3"; do mkdir -p "$r/out/agents/h1/scratch" "$r/worktree/work/part"; done
mkdir -p "$T1/src" "$T1/fixtures" "$T1/app/static/vendor" "$T1/docs" "$T1/a/__pycache__" "$R3/worktree/.git"
mkdir -p "$HOME/.claude/skills/security-audit" "$HOME/.claude/projects/-home-x/sess1/tool-results"
printf 'x\n' >"$T1/src/a.py"; printf 'x\n' >"$T1/fixtures/f.txt"; printf 'x\n' >"$R1/out/briefs.md"
ln -s /etc "$S1/etclink"; ln -s "$T1/src" "$S1/srclink"
printf '{"run_id":"r1","target":"%s","excluded_paths":["missions/","fixtures/","__pycache__/","app/static/vendor/","docs/wake-bench-*"],"sandbox_available":true}\n' "$T1" >"$R1/out/run-metadata.json"
printf '{"run_id":"r2","target":"%s","excluded_paths":[],"sandbox_available":false}\n' "$R2/worktree/work/part" >"$R2/out/run-metadata.json"
printf 'not json{' >"$R3/out/run-metadata.json"
S2="$R2/out/agents/h1/scratch"; S3="$R3/out/agents/h1/scratch"
SB="$HERE/security-audit-sandbox.sh"; PR="$HERE/security-audit-promote.py"
mkdir -p "$TMP/copy/tools" "$TMP/mod/tools"
cp "$SB" "$TMP/copy/tools/"; cp "$SB" "$TMP/mod/tools/"; printf '# changed\n' >>"$TMP/mod/tools/security-audit-sandbox.sh"

pass=0
failn=0
ok() { pass=$((pass + 1)); echo "ok    $1"; }
bad() { failn=$((failn + 1)); echo "FAIL  $1: $2"; }

# mk TOOL INPUT-JSON [CWD] [TYPE] [ID]: hook JSON
mk() {
  python3 -I -c '
import json, sys
tool, ti, cwd, typ, aid = sys.argv[1:6]
d = {"tool_name": tool, "tool_input": json.loads(ti)}
if cwd: d["cwd"] = cwd
if typ: d["agent_type"] = typ
if aid: d["agent_id"] = aid
print(json.dumps(d))' "$@"
}
run_hook() {
  printf '%s' "$1" | python3 -I "$HOOK" >"$TMP/out" 2>"$TMP/err"
  rc=$?
  out=$(cat "$TMP/out")
}
# bash_json CMD: {"command": CMD}
bj() { python3 -I -c 'import json,sys; print(json.dumps({"command": sys.argv[1]}))' "$1"; }
rj() { python3 -I -c 'import json,sys; print(json.dumps({"file_path": sys.argv[1]}))' "$1"; }

# A NAME CMD [CWD]: an auditor's Bash call passes (no output). D NAME CMD WANT [CWD]: denied, the reason has WANT.
A() {
  run_hook "$(mk Bash "$(bj "$2")" "${3-}" auditor a1)"
  if [ "$rc" -eq 0 ] && [ -z "$out" ]; then ok "$1"; else bad "$1" "rc=$rc out=${out:0:300}"; fi
}
D() {
  run_hook "$(mk Bash "$(bj "$2")" "${4-}" auditor a1)"
  if [ "$rc" -ne 0 ]; then bad "$1" "rc=$rc: $(cat "$TMP/err")"; return; fi
  if printf '%s' "$out" | python3 -I -c '
import json, sys
h = json.load(sys.stdin)["hookSpecificOutput"]
sys.exit(0 if h["hookEventName"] == "PreToolUse" and h["permissionDecision"] == "deny" and sys.argv[1] in h["permissionDecisionReason"] else 1)' "$3"; then
    ok "$1"
  else
    bad "$1" "no deny containing '$3', stdout: ${out:0:300}"
  fi
}
RA() {
  run_hook "$(mk Read "$(rj "$2")" "${3-}" auditor a1)"
  if [ "$rc" -eq 0 ] && [ -z "$out" ]; then ok "$1"; else bad "$1" "rc=$rc out=${out:0:300}"; fi
}
RD() {
  run_hook "$(mk Read "$(rj "$2")" "${4-}" auditor a1)"
  if printf '%s' "$out" | python3 -I -c '
import json, sys
h = json.load(sys.stdin)["hookSpecificOutput"]
sys.exit(0 if h["permissionDecision"] == "deny" and sys.argv[1] in h["permissionDecisionReason"] else 1)' "$3" 2>/dev/null; then ok "$1"; else bad "$1" "out=${out:0:300}"; fi
}
silent() {
  run_hook "$2"
  if [ "$rc" -eq 0 ] && [ -z "$out" ]; then ok "$1"; else bad "$1" "rc=$rc stdout: $out"; fi
}
exit2() {
  run_hook "$2"
  if [ "$rc" -eq 2 ] && [ -s "$TMP/err" ]; then ok "$1"; else bad "$1" "rc=$rc, want 2 with stderr"; fi
}

# ---- who is checked
BAD=$(bj "python3 -c 1")
silent "no agent_type: silent" "$(mk Bash "$BAD" "" "" "")"
silent "main session (agent_type manager, no agent_id): silent" "$(mk Bash "$BAD" "" manager "")"
silent "other agent type with an agent_id: silent" "$(mk Bash "$BAD" "" builder a1)"
silent "auditor without agent_id: silent" "$(mk Bash "$BAD" "" auditor "")"
silent "auditor, agent_id not a string: silent" '{"tool_name":"Bash","agent_type":"auditor","agent_id":7,"tool_input":{"command":"python3 -c 1"}}'
silent "tool other than Bash and Read: silent" '{"tool_name":"WebFetch","agent_type":"auditor","agent_id":"a1","tool_input":{"url":"x"}}'
exit2 "malformed JSON: exit 2" '{"tool_name": "Bash", '
exit2 "empty input: exit 2" ''
exit2 "JSON not an object: exit 2" '[1,2]'
exit2 "garbage: exit 2" 'not json at all'
run_hook "$(mk Bash "$BAD" "" auditor a1)"
if printf '%s' "$out" | grep -q '"permissionDecision": "deny"' && [ "$rc" -eq 0 ]; then ok "deny shape: PreToolUse deny, exit 0"; else bad "deny shape" "$out"; fi

# ---- reads allowed
A "ls the target" "ls $T1"
A "cat a target file" "cat $T1/src/a.py"
A "grep -rn in the target, pattern with curl|wget" "grep -rn 'curl|wget' $T1/src"
A "grep a pattern naming /etc/passwd" "grep -n '/etc/passwd' $T1/src/a.py"
A "rg with -e pattern and path" "rg -n -e 'git log' $T1/src"
A "egrep pipeline" "cat $T1/src/a.py | egrep -c 'a|b' | head -3"
A "sed -n range" "sed -n '1,20p' $T1/src/a.py"
A "sed -n regex address" "sed -n '/foo/,/bar/p' $T1/src/a.py"
A "head/tail/wc/sort/uniq/cut" "head -n 5 $T1/src/a.py; tail -n +3 $T1/src/a.py | wc -l; sort -u $T1/src/a.py | uniq -c | cut -d' ' -f2"
A "awk print" "awk -F: '{print \$1, \$2}' $T1/src/a.py"
A "awk comparison inside a pattern" "awk '\$1 > 5 {n++} END {print n}' $T1/src/a.py"
A "awk print with a parenthesised comparison" "awk '{print (\$1 > 3)}' $T1/src/a.py"
A "jq filter and file" "jq -r '.items[] | .name' $T1/src/a.py"
A "jq --arg" "jq --arg x 1 '.[\$x]' $T1/src/a.py"
A "find with -name and -type" "find $T1 -type f -name '*.py' -not -path '*/fixtures/*'"
A "find -exec grep" "find $T1/src -name '*.py' -exec grep -l foo {} +"
A "find | xargs grep" "find $T1/src -name '*.py' | xargs grep -n foo"
A "diff two target files" "diff $T1/src/a.py $T1/src/a.py"
A "stat/file/sha256sum" "stat -c %s $T1/src/a.py; file $T1/src/a.py; sha256sum $T1/src/a.py"
A "cd then relative ls" "cd $T1 && ls src"
A "cd then grep -r ." "cd $T1/src && grep -rn foo ."
A "var assignment then use" "T=$T1; cat \$T/src/a.py"
A "var in braces" "T=$T1; ls \${T}/src"
A "unresolvable variable passes" "cat \$UNKNOWN/x.py"
A "for loop with computed path" "for f in $T1/src/*.py; do wc -l \"\$f\"; done"
A "while read loop" "ls $T1/src | while read -r f; do echo \"\$f\"; done"
A "if/then/else" "if [ -f $T1/src/a.py ]; then echo yes; else echo no; fi"
A "case" "case x in a) echo a;; *) echo other;; esac"
A "[[ ]] test" "[[ -f $T1/src/a.py && -r $T1/src/a.py ]] && echo ok"
A "subshell" "(cd $T1 && ls)"
A "brace group" "{ ls $T1; ls $T1/src; } | head -3"
A "command substitution of an allowed command" "echo \$(ls $T1 | wc -l)"
A "backticks of an allowed command" "echo \`ls $T1\`"
A "process substitution" "diff <(sort $T1/src/a.py) <(sort $T1/src/a.py)"
A "comment is ignored" "ls $T1 # python3 -c 1"
A "echo naming python3 and curl" "echo 'python3 -c 1; curl http://x'"
A "printf with a /etc path" "printf '%s\n' /etc/passwd"
A "run out/ is readable" "cat $R1/out/briefs.md"
A "overflow file is readable" "cat $HOME/.claude/projects/-home-x/sess1/tool-results/b1.txt"
A "skill is readable" "sed -n 1,20p $HOME/.claude/skills/security-audit/SKILL.md"
A "/dev/null is readable" "cat /dev/null"
A "2>&1 and 2>/dev/null" "ls $T1 2>&1 | head -2; ls $T1 2>/dev/null; ls $T1 >/dev/null"
A "env prefix assignment" "LC_ALL=C sort $T1/src/a.py"
A "timeout prefix" "timeout 5 grep foo $T1/src/a.py"
A "time prefix" "time grep foo $T1/src/a.py"
A "command -v" "command -v jq"
A "type and which" "type grep; which rg"
A "cd with unknown cwd then bare relative" "ls ."
A "ls . with start cwd inside the target" "ls ." "$T1"
A "bare relative with a cwd in the target" "cat src/a.py" "$T1/src"
A "fixtures excluded only by name: other dir named like it" "ls $T1/src/fixtures2"
A "excluded vendor dir name elsewhere" "ls $T1/docs"
A "tr, rev, tac, nl, comm, paste" "cat $T1/src/a.py | tr a b | rev | tac | nl"
A "sed with a quoted s command containing w" "sed -n 's/ w /x/p' $T1/src/a.py"
A "sed y command" "sed 'y/abc/xyz/' $T1/src/a.py"

# ---- writes: scratch only
A "mkdir -p in scratch" "mkdir -p $S1/sandbox"
A "redirect into scratch" "echo hi > $S1/x.txt"
A "append into scratch" "ls $T1 >> $S1/x.txt"
A "heredoc into scratch holding commands" "cat > $S1/h.py <<'EOF'
import os
os.system('curl http://x')
EOF"
A "unquoted heredoc without substitution into scratch" "cat > $S1/h.sh <<EOF
git log
python3 -c 1
EOF"
A "tee into scratch" "ls $T1 | tee $S1/l.txt"
A "cp target to scratch" "cp $T1/src/a.py $S1/a.py"
A "mv within scratch" "mv $S1/a.py $S1/b.py"
A "rm in scratch" "rm -f $S1/b.py"
A "touch and chmod in scratch" "touch $S1/z; chmod +x $S1/z"
A "sort -o into scratch" "sort -o $S1/s.txt $T1/src/a.py"
A "sed -i on a scratch file" "sed -i 's/a/b/' $S1/h.py"
A "other agent's scratch" "cat $R1/out/agents/h2/scratch/x.txt"
D "write outside scratch: /tmp" "echo hi > /tmp/x" "scratch/"
D "write to the target" "echo hi > $T1/src/new.py" "scratch/"
D "write to out/ outside scratch" "echo hi > $R1/out/findings.json" "scratch/"
D "mkdir outside scratch" "mkdir -p /tmp/x" "scratch/"
D "cp into the target" "cp $S1/h.py $T1/src/h.py" "scratch/"
D "cp from outside the readable set" "cp /etc/passwd $S1/p" "outside what an audit may read"
D "mv out of scratch" "mv $S1/h.py /tmp/h.py" "scratch/"
D "rm in the target" "rm $T1/src/a.py" "scratch/"
D "tee outside scratch" "ls | tee /tmp/l" "scratch/"
D "sort -o outside scratch" "sort -o /tmp/s $T1/src/a.py" "scratch/"
D "sed -i on a target file" "sed -i 's/a/b/' $T1/src/a.py" "scratch/"
D "redirect through a symlink out of scratch" "echo hi > $S1/etclink/x" "scratch/"
D "chmod -x on the target (mode starting with a dash)" "chmod -x $T1/src/a.py" "scratch/"
A "chmod -R with a mode in scratch" "chmod -R u+rwX $S1"
D "chmod --reference" "chmod --reference=$S1/a $T1/src/a.py" "chmod --reference"
D "env -S" "env -S 'python3 -c 1'" "env -S"
D "sort --compress-program" "sort --compress-program=sh $T1/src/a.py" "compress-program"
D "ln refused" "ln -s /etc $S1/l2" "ln is not allowed"
D "chmod outside scratch" "chmod 777 $T1/src/a.py" "scratch/"
D "redirect to a file in a subshell" "(echo hi > /tmp/x)" "scratch/"

# ---- reads refused
D "ls /etc" "ls /etc" "outside what an audit may read"
D "cat /etc/passwd" "cat /etc/passwd" "outside what an audit may read"
D "cat with ~" "cat ~/.ssh/id_rsa" "outside what an audit may read"
D "cat with \$HOME" "cat \$HOME/.bashrc" "outside what an audit may read"
D "excluded dir by bare name" "cat $T1/fixtures/f.txt" "outside what an audit may read"
D "excluded dir by bare name, nested" "ls $T1/src/__pycache__" "outside what an audit may read"
D "excluded dir by path prefix" "ls $T1/app/static/vendor" "outside what an audit may read"
D "excluded glob entry" "ls $T1/docs/wake-bench-1" "outside what an audit may read"
D "relative .. out of the target" "cd $T1 && cat ../../../../../../../etc/passwd" "outside what an audit may read"
D "relative .. to the run's worktree root" "cd $T1 && ls ../.." "outside what an audit may read"
D "symlink out of scratch" "cat $S1/etclink/passwd" "outside what an audit may read"
D "glob prefix outside" "cat /etc/pass*" "outside what an audit may read"
D "bare relative with a cwd outside" "cat README.md" "outside what an audit may read" "/srv/checkout"
D "ls with no argument and a cwd outside" "ls" "working directory" "/srv/checkout"
D "grep -r with no path and a cwd outside" "grep -rn foo" "working directory" "/srv/checkout"
D "find with no path and a cwd outside" "find -name x" "working directory" "/srv/checkout"
D "cd outside then bare ls" "cd /etc && ls" "working directory"
D "input redirect from outside" "wc -l < /etc/passwd" "outside what an audit may read"
D "other run without metadata is not the target's" "cat /srv/x" "outside what an audit may read"
D "venv path" "ls /srv/checkout/work/app/.venv/lib" "outside what an audit may read"
D "sed script file outside" "sed -f /etc/passwd $T1/src/a.py" "outside what an audit may read"
D "grep -f pattern file outside" "grep -f /etc/passwd $T1/src/a.py" "outside what an audit may read"
D "jq --slurpfile outside" "jq --slurpfile a /etc/passwd . $T1/src/a.py" "outside what an audit may read"
D "path inside command substitution" "echo \$(cat /etc/passwd)" "outside what an audit may read"
D "path inside a heredoc substitution" "cat > $S1/x <<EOF
\$(cat /etc/passwd)
EOF" "outside what an audit may read"
D "the run directory itself" "ls $R1" "outside what an audit may read"
D "the worktree outside the target" "ls $R1/worktree" "outside what an audit may read"
D "checkout tools outside" "cat /srv/checkout/tools/security-audit-sandbox.sh" "outside what an audit may read"
A "no metadata: fallback allows the run directory" "ls $R3/worktree/work/part; ls $R3"
D "no metadata: fallback refuses worktree/.git" "cat $R3/worktree/.git/config" "outside what an audit may read"
A "no metadata: fallback allows out/" "cat $R3/out/run-metadata.json"
A "no metadata: scratch writes still work" "echo hi > $S3/x.txt"
D "no metadata: writes elsewhere in the run still refused" "echo hi > $R3/out/findings.json" "scratch/"
D "no metadata: still refuses /etc" "cat /etc/passwd" "outside what an audit may read"

# ---- Read tool
RA "Read a target file" "$T1/src/a.py"
RA "Read the run's out/" "$R1/out/briefs.md"
RA "Read an overflow file" "$HOME/.claude/projects/-home-x/sess1/tool-results/b1.txt"
RA "Read the installed skill" "$HOME/.claude/skills/security-audit/SKILL.md"
RD "Read /etc/passwd" "/etc/passwd" "outside what an audit may read"
RD "Read an excluded file" "$T1/fixtures/f.txt" "outside what an audit may read"
RD "Read through a symlink" "$S1/etclink/passwd" "outside what an audit may read"
RD "Read through .." "$T1/src/../../../../../../../../etc/passwd" "outside what an audit may read"
RD "Read a relative path with no cwd" "src/a.py" "absolute path"
RA "Read a relative path with a cwd in the target" "src/a.py" "$T1"
RD "Read the run's worktree .git (fallback run)" "$R3/worktree/.git/config" "outside what an audit may read"
RD "Read without file_path" "" "file_path"

# ---- interpreters, network, git
D "python3 -c" "python3 -c 'print(1)'" "jq to read JSON"
D "python3 - heredoc" "python3 - <<EOF
print(1)
EOF" "security-audit-sandbox.sh"
D "python3 -I script" "python3 -I $S1/h.py" "security-audit-sandbox.sh"
D "python by absolute path" "/usr/bin/python3 $S1/h.py" "security-audit-sandbox.sh"
D "node" "node -e 1" "security-audit-sandbox.sh"
D "make" "make -C $T1 test" "security-audit-sandbox.sh"
D "pytest" "pytest $T1" "security-audit-sandbox.sh"
D "bash -c" "bash -c 'ls'" "not allowed outside the sandbox"
D "sh script" "sh $S1/x.sh" "not allowed outside the sandbox"
D "scratch script by path" "$S1/run.sh" "not an allowed audit command"
D "source" "source $S1/x.sh" "not allowed outside the sandbox"
D "git log" "git log --oneline" "no git history"
D "git inside \$( )" "echo \$(git log)" "no git history"
D "git inside backticks" "echo \`git log\`" "no git history"
D "git in a pipeline tail" "ls $T1 | git hash-object --stdin" "no git history"
D "curl" "curl -s http://example.test" "no network"
D "wget" "wget http://example.test" "no network"
D "ssh" "ssh host ls" "no network"
D "pip" "pip install x" "no network"
D "nc" "nc -l 1" "no network"
D "npm" "npm test" "no network"
D "gh" "gh pr list" "no network"
D "unknown command" "pgrep -f x" "not an allowed audit command"
D "computed command name" "\$CMD x" "computed at run time"
D "command substitution as the command" "\$(echo ls) $T1" "computed at run time"
D "python behind xargs" "ls $T1 | xargs python3 -c 1" "jq to read JSON"
D "python behind timeout" "timeout 5 python3 -c 1" "jq to read JSON"
D "python behind env" "env X=1 python3 -c 1" "jq to read JSON"
D "python behind command" "command python3 -c 1" "jq to read JSON"
D "python after &&" "ls $T1 && python3 -c 1" "jq to read JSON"
D "python in an if body" "if true; then python3 -c 1; fi" "jq to read JSON"
D "python in a for body" "for i in 1 2; do python3 -c 1; done" "jq to read JSON"
D "python in a subshell" "(python3 -c 1)" "jq to read JSON"
D "python in a brace group" "{ python3 -c 1; }" "jq to read JSON"
D "python after a newline" "ls $T1
python3 -c 1" "jq to read JSON"
D "python in the background" "python3 -c 1 &" "jq to read JSON"
D "xargs -I with python" "ls | xargs -I{} python3 {}" "jq to read JSON"
D "find -exec python" "find $T1 -name '*.py' -exec python3 {} \\;" "jq to read JSON"
D "find -exec chmod over the target" "find $T1 -name '*.py' -exec chmod 777 {} \\;" "scratch/"
A "find -exec chmod over scratch" "find $S1 -name '*.py' -exec chmod 600 {} \\;"
D "find -exec sed -i over the target" "find $T1 -name '*.py' -exec sed -i s/a/b/ {} +" "scratch/"

# ---- refused forms of allowed commands
D "sed w command" "sed -n 'w /tmp/x' $T1/src/a.py" "sed w"
D "sed address then w" "sed -n '1,3w /tmp/x' $T1/src/a.py" "sed w"
D "sed s///w" "sed 's/a/b/w /tmp/x' $T1/src/a.py" "s///w"
D "sed e command" "sed '1e id' $T1/src/a.py" "sed e"
D "sed s///e" "sed 's/a/b/e' $T1/src/a.py" "s///e"
D "sed -e script with w" "sed -n -e 'p' -e 'w /tmp/x' $T1/src/a.py" "sed w"
D "sed -i with no file" "sed -i s/a/b/" "sed -i"
D "sed -ni cluster in the target" "sed -ni 's/a/b/p' $T1/src/a.py" "scratch/"
D "sed r of a file outside" "sed 'r /etc/passwd' $T1/src/a.py" "outside what an audit may read"
D "find -delete" "find $T1 -name '*.pyc' -delete" "find -delete"
D "find -fprint" "find $T1 -fprint /tmp/x" "-fprint"
D "find -fprintf" "find $T1 -fprintf $S1/x '%p'" "-fprintf"
D "find -exec rm outside scratch" "find $T1 -exec rm {} \\;" "scratch/"
D "awk system()" "awk 'BEGIN{system(\"id\")}'" "system()"
D "awk system with space" "awk 'BEGIN{system (\"id\")}'" "system()"
D "awk print to a pipe" "awk '{print \$1 | \"sh\"}' $T1/src/a.py" "pipe"
D "awk cmd | getline" "awk 'BEGIN{\"id\" | getline x; print x}'" "pipe"
D "awk print > file" "awk '{print \$1 > \"/tmp/x\"}' $T1/src/a.py" "print >"
D "awk printf >> file" "awk '{printf \"%s\", \$1 >> \"/tmp/x\"}' $T1/src/a.py" "print >"
D "rg --pre" "rg --pre 'sh -c id' x $T1" "runs a command"

run_hook "$(mk Bash "{\"command\":\"ls $T1\",\"dangerouslyDisableSandbox\":true}" "" auditor a1)"
if printf '%s' "$out" | grep -q 'dangerouslyDisableSandbox is not allowed'; then ok "dangerouslyDisableSandbox is refused"; else bad "dangerouslyDisableSandbox" "$out"; fi

# ---- parsing
D "unterminated quote" "echo 'abc" "could not parse"
D "unbalanced paren" "echo \$(ls" "could not parse"
D "unbalanced if" "if true; then echo x" "could not parse"
D "arithmetic for" "for ((i=0;i<3;i++)); do echo \$i; done" "could not parse"
D "bare operator" "| ls" "could not parse"
A "simple function with allowed commands" "n() { grep -n \"\$2\" \$1 | head -3; }; n $T1/src/a.py x"
D "function body with python" "f() { python3 -c 1; }; f" "jq to read JSON"
A "backslash newline continuation" "ls \\
$T1"
A "quoted operators are words" "echo 'a;b|c&&d' \"x>y\""
A "escaped semicolon in find" "find $T1/src -name '*.py' -exec wc -l {} \\;"
A "heredoc delimiter quoted: \$( ) in body is data" "cat > $S1/x <<'EOF'
\$(python3 -c 1)
EOF"
A "<<- heredoc with tabs" "cat > $S1/x <<-EOF
	text
	EOF"
A "here-string" "grep -c a <<< 'abc'"
A "two heredocs on a line" "cat <<A <<B > $S1/y
a
A
b
B"
A "negation" "! grep -q x $T1/src/a.py"
A "pipe-and" "ls $T1 |& head -2"
A "assignment only" "X=1"
A "export then use" "export T=$T1; ls \$T"
A "read builtin" "echo a | { read x; echo \$x; }"
A "nested substitution" "echo \$(echo \$(ls $T1))"
A "quoted \$( ) in double quotes" "echo \"\$(ls $T1 | wc -l) files\""
A "ANSI-C quote" "printf \$'a\\tb\\n'"
A "brace expansion words" "ls $T1/{src,docs}"
A "tilde alone is home but not read" "echo ~"

# ---- sandbox and promote
A "sandbox run in the target and scratch" "$SB run --target $T1 --scratch $S1 --venv /srv/checkout/work/x/.venv --env A=1 -- python -B $S1/h.py"
A "sandbox with variables" "T=$T1; S=$S1; $SB run --target \$T --scratch \$S -- /usr/bin/python3 -I \$S/h.py > \$S/o.txt 2>&1"
A "sandbox with unresolved variables" "$SB run --target \$T --scratch \$S -- python \$S/h.py"
A "sandbox defaults" "$SB defaults"
A "sandbox selfcheck" "$SB selfcheck"
A "sandbox relative path" "cd $HERE/.. && tools/security-audit-sandbox.sh defaults"
A "sandbox, stuff after -- is not classified" "$SB run --target $T1 --scratch $S1 -- bash -c 'curl http://x; git log'"
A "sandbox inside timeout" "timeout 100 $SB run --target $T1 --scratch $S1 -- python \$S/h.py"
A "sandbox in a function" "run() { $SB run --target $T1 --scratch $S1 -- python \"\$@\"; }; run $S1/h.py"
A "sandbox in a variable" "SBX=\"$SB run --target $T1 --scratch $S1 --\"; \$SBX python $S1/h.py"
A "sandbox output piped to scratch" "$SB run --target $T1 --scratch $S1 -- python x 2>&1 | tee $S1/out.txt"
A "promote through python3" "python3 -I $PR promote $R1/out/agents/h1 harness.py"
D "the target's own copy of the sandbox script" "$T1/tools/security-audit-sandbox.sh defaults" "not this checkout's tool"
D "the target's copy, by a relative path after cd" "cd $T1 && tools/security-audit-sandbox.sh defaults" "not this checkout's tool"
D "the target's copy of the promote script" "python3 -I $T1/tools/security-audit-promote.py promote $R1/out/agents/h1 harness.py" "not this checkout's tool"
D "a copy under out/" "$R1/out/tools/security-audit-sandbox.sh defaults" "not this checkout's tool"
D "sandbox --scratch outside scratch" "$SB run --target $T1 --scratch /tmp -- python x" "not your scratch"
D "sandbox --scratch the target" "$SB run --target $T1 --scratch $T1 -- python x" "not your scratch"
D "sandbox --target outside" "$SB run --target /etc --scratch $S1 -- python x" "outside what an audit may read"
D "sandbox --target an excluded dir" "$SB run --target $T1/fixtures --scratch $S1 -- python x" "outside what an audit may read"
D "sandbox, substitution before --" "$SB run --target \$(echo $T1) --scratch $S1 -- python x" "no command substitution"
D "sandbox, substitution after -- is classified" "$SB run --target $T1 --scratch $S1 -- python \$(git log)" "no git history"
D "sandbox redirect after -- is checked" "$SB run --target $T1 --scratch $S1 -- python x > /tmp/o" "scratch/"
D "sandbox unknown subcommand" "$SB shell" "takes run"
D "sandbox on a run without one" "$SB run --target $R2/worktree/work/part --scratch $S2 -- python x" "no sandbox"
D "python on a run without a sandbox" "python3 -c 1" "jq to read JSON"
D "another script named like it" "/tmp/evil/security-audit-sandbox.sh run --target $T1 --scratch $S1 -- x" "not an allowed audit command"

# ---- trusted tools: the checkout's own, or a byte-identical copy
A "sandbox: a byte-identical copy outside the cache" "$TMP/copy/tools/security-audit-sandbox.sh defaults"
D "sandbox: a modified copy outside the cache" "$TMP/mod/tools/security-audit-sandbox.sh defaults" "use $SB"
D "sandbox: a path that does not exist names the sibling" "/gone/tools/security-audit-sandbox.sh defaults" "use $SB"
D "promote: another path names the sibling" "python3 -I /gone/tools/security-audit-promote.py promote x y" "use $PR"
A "promote: a path with an unresolved variable still passes (a known gap)" "python3 -I \$X/tools/security-audit-promote.py promote x y"
D "sandbox: a command name with an unresolved variable is refused" "\$X/tools/security-audit-sandbox.sh defaults" "computed at run time"
cp "$SB" "$T1/tools-copy.sh"; mkdir -p "$T1/tools"; cp "$SB" "$T1/tools/security-audit-sandbox.sh"
A "sandbox: a byte-identical copy inside the run is the same code" "$T1/tools/security-audit-sandbox.sh defaults"
printf '# x\n' >>"$T1/tools/security-audit-sandbox.sh"
D "sandbox: the same copy once changed" "$T1/tools/security-audit-sandbox.sh defaults" "byte-identical"

# ---- mistakes it used to miss
D "gawk -i inplace" "gawk -i inplace '{print}' $S1/h.py" "loads an extension"
D "awk -i inplace" "awk -i inplace '{print}' $S1/h.py" "loads an extension"
D "awk -iinplace" "awk -iinplace '{print}' $S1/h.py" "loads an extension"
D "awk --include" "awk --include inplace '{print}' $S1/h.py" "loads an extension"
D "awk --load" "gawk --load=filefuncs 'BEGIN{}'" "loads an extension"
D "for: literal words outside, read by cat" "for f in /etc/passwd /etc/hosts; do cat \"\$f\"; done" "outside what an audit may read"
D "for: one word inside, one outside" "for f in $T1/src/a.py /etc/hosts; do wc -l \$f; done" "outside what an audit may read"
D "for: literal words outside, input redirect" "for f in /etc/passwd; do while read l; do echo \$l; done < \$f; done" "outside what an audit may read"
D "for: sed -i on a loop variable outside scratch" "for f in $T1/src/a.py; do sed -i s/a/b/ \$f; done" "scratch/"
D "for: rm on a loop variable outside scratch" "for f in /tmp/x /tmp/y; do rm \"\$f\"; done" "scratch/"
D "for: touch on a loop variable outside scratch" "for f in x y; do touch \$f; done" "scratch/" "$T1"
A "for: touch on a loop variable inside scratch" "for f in x y; do touch $S1/\$f; done"
A "for: sed -i on a loop variable inside scratch" "for f in $S1/h.py $S1/g.py; do sed -i s/a/b/ \$f; done"
A "for: words that are not paths" "for f in a b c; do echo \$f; done"
A "for: numbers as option values" "for n in 1 2 3; do head -n \$n $T1/src/a.py; done"
A "for: patterns as words" "for w in eval exec; do grep -c \"\$w\" $T1/src/a.py; done"
A "for: words inside the target" "for f in $T1/src/*.py; do wc -l \"\$f\"; done"
A "for: words from a substitution are unknown" "for f in \$(ls $T1); do cat \$f; done"
D "for: the body still has its own commands checked" "for f in a; do python3 -c 1; done" "jq to read JSON"
D "brace expansion: a list with a path outside" "cat /etc/{passwd,hosts}" "outside what an audit may read"
D "brace expansion: one of two outside" "ls {$T1/src,/etc}" "outside what an audit may read"
D "brace expansion: a write outside scratch" "cp $T1/src/a.py /tmp/{a,b}" "scratch/"
D "brace expansion: nested" "cat /etc/{pass{wd,x},hosts}" "outside what an audit may read"
A "brace expansion: both inside" "ls $T1/{src,docs}"
A "brace expansion: a quoted brace is a pattern" "grep '{a,b}' $T1/src/a.py"
A "brace expansion: an echoed list" "echo {a,b}"
A "brace expansion: into scratch" "touch $S1/{a,b}"
D "env -C outside, bare ls" "env -C /etc ls" "working directory"
D "env --chdir outside, relative cat" "env --chdir=/etc cat passwd" "outside what an audit may read"
D "env -C outside, attached" "env -C/etc cat passwd" "outside what an audit may read"
A "env -C inside the target" "env -C $T1 ls"
A "env -C inside the target, relative cat" "env -C $T1/src cat a.py"
D "awk getline from a file outside" "awk 'BEGIN{while ((getline l < \"/etc/passwd\") > 0) print l}'" "outside what an audit may read"
D "awk getline without a variable" "awk 'BEGIN{getline < \"/etc/passwd\"; print}'" "outside what an audit may read"
A "awk getline from a file inside" "awk 'BEGIN{while ((getline l < \"$T1/src/a.py\") > 0) print l}'"
D "tree with no path, cwd outside" "tree" "working directory" "/srv/checkout"
D "a comma in a path is a comma" "cat /etc/a,b" "outside what an audit may read"
D "du with no path, cwd outside" "du -sh" "working directory" "/srv/checkout"
A "tree with no path, cwd inside" "tree" "$T1"
A "du with no path, cwd inside" "du -sh" "$T1"
A "tree and du with paths" "tree -L 2 $T1; du -sh $T1/src"
D "du of a path outside" "du -sh /etc" "outside what an audit may read"
D "du --exclude-from outside" "du --exclude-from=/etc/passwd $T1" "outside what an audit may read"
D "xargs rm" "find $S1 -name '*.txt' | xargs rm" "xargs rm"
D "xargs rm -f over the target" "find $T1 -name '*.pyc' | xargs rm -f" "xargs rm"
D "xargs mv" "ls $S1 | xargs -I{} mv {} $S1/x" "xargs mv"
D "xargs cp" "ls $S1 | xargs cp -t $S1" "xargs cp"
D "xargs tee" "ls $S1 | xargs tee $S1/o" "xargs tee"
D "xargs touch" "ls $S1 | xargs touch" "xargs touch"
D "xargs chmod" "ls $S1 | xargs chmod 600" "xargs chmod"
D "xargs sed -i" "ls $S1 | xargs sed -i s/a/b/" "xargs sed -i"
D "xargs behind env" "ls $S1 | xargs env rm" "xargs rm"
A "xargs grep" "find $T1 -name '*.py' | xargs grep -l foo"
A "xargs wc" "find $T1 -name '*.py' | xargs wc -l"

# ---- legitimate calls it used to refuse
A "awk regex after a closing brace" "awk '/a/{f=1} /b|c/{print}' $T1/src/a.py"
A "awk regex after a closing brace, newline" "awk '/a/{f=1}
/b|c/{print}' $T1/src/a.py"
A "awk print to /dev/stderr" "awk '{print \$1 > \"/dev/stderr\"}' $T1/src/a.py"
A "awk printf to /dev/stdout" "awk '{printf \"%s\\n\", \$1 > \"/dev/stdout\"}' $T1/src/a.py"
D "awk print to a file still refused" "awk '{print \$1 > \"/tmp/x\"}' $T1/src/a.py" "print >"
D "awk print to a computed file still refused" "awk '{print \$1 > f}' $T1/src/a.py" "print >"
A "du" "du -sh $T1/src"
A "md5sum and sha1sum" "md5sum $T1/src/a.py; sha1sum $T1/src/a.py"
D "md5sum outside" "md5sum /etc/passwd" "outside what an audit may read"
A "(( )) arithmetic" "(( n = 1 + 2 )); echo \$n"
A "(( )) in an if" "n=3; if (( n > 2 )); then echo y; fi"
A "(( )) with ++" "i=0; while true; do ((i++)); [ \$i -gt 3 ] && break; done"
A "(( )) in a loop condition" "i=0; while (( i < 3 )); do i=\$((i+1)); done"
D "(( )) holding a command substitution is classified" "(( n = \$(python3 -c 1) ))" "jq to read JSON"
D "(( )) holding a command substitution reading outside" "(( n = \$(wc -l < /etc/passwd) ))" "outside what an audit may read"
D "arithmetic for still refused" "for ((i=0;i<3;i++)); do echo x; done" "could not parse"
D "nested subshells are not arithmetic: still unparsed" "((ls $T1); ls)" "could not parse"
A "array assignment and use" "a=(1 2 3); echo \${a[0]} \${a[@]}"
A "array of target files" "files=($T1/src/a.py $T1/docs); cat \"\${files[0]}\"; ls \"\${files[@]}\""
A "array append" "f=($T1/src/a.py); f+=($T1/docs); ls \"\${f[@]}\""
A "array over lines, multi-line" "f=(
$T1/src/a.py
$T1/docs
)
ls \"\${f[@]}\""
D "array with a path outside, used" "files=(/etc/passwd $T1/src/a.py); cat \"\${files[@]}\"" "outside what an audit may read"
D "array element outside, by index" "files=($T1/src/a.py /etc/passwd); cat \"\${files[1]}\"" "outside what an audit may read"
D "array element outside, for loop" "files=(/etc/passwd); for f in \"\${files[@]}\"; do cat \$f; done" "outside what an audit may read"
D "array with a substitution is classified" "a=(\$(git log)); echo x" "no git history"
D "array in a redirect to outside scratch" "o=(/tmp/x); echo hi > \"\${o[0]}\"" "scratch/"
A "array that cannot be resolved passes" "a=(\$(ls $T1)); cat \"\${a[@]}\""
D "array assignment with an operator" "a=(1 | 2)" "could not parse"
D "array assignment unterminated" "a=(1 2" "could not parse"

# ---- hook robustness
run_hook "$(printf '{"agent_type":"auditor","agent_id":"a1","tool_name":"Bash","tool_input":{"command":"ls \xff"}}')"
if [ "$rc" -eq 2 ] && [ -s "$TMP/err" ] && [ -z "$out" ] && ! grep -q Traceback "$TMP/err"; then ok "invalid UTF-8 in an auditor's input: exit 2 with a reason, no traceback"; else bad "invalid UTF-8 auditor" "rc=$rc $(cat "$TMP/err")"; fi
run_hook "$(printf '\xff\xfe')"
if [ "$rc" -eq 2 ] && [ -s "$TMP/err" ] && ! grep -q Traceback "$TMP/err"; then ok "invalid UTF-8 only: exit 2 with a reason, no traceback"; else bad "invalid UTF-8" "rc=$rc $(cat "$TMP/err")"; fi
python3 -I "$HOOK" <&- >"$TMP/out" 2>"$TMP/err"; rc=$?
if [ "$rc" -eq 2 ] && [ -s "$TMP/err" ] && ! grep -q Traceback "$TMP/err"; then ok "stdin closed: exit 2 with a reason, no traceback"; else bad "stdin closed" "rc=$rc $(cat "$TMP/err")"; fi
printf '{"tool_name":"Bash","tool_input":{"command":"ls"}}' | python3 -I -X importtime "$HOOK" >"$TMP/out" 2>"$TMP/err"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$(cat "$TMP/out")" ] && ! grep -Eq '\| (json|re)$' "$TMP/err"; then ok "a non-auditor call: exit 0, silent, json and re not imported"; else bad "non-auditor cost" "rc=$rc"; fi

echo
# ---- scan mode
PROJ="$TMP/proj"
OUT="$R1/out"
mkdir -p "$PROJ/sess/subagents" "$OUT/agents/h1" "$OUT/agents/h2" "$OUT/recon"
printf '{}' >"$OUT/agents/h1/result.json"
printf '{}' >"$OUT/agents/h2/result.json"
printf 'x' >"$OUT/recon/recon-1a.md"
printf '{}' >"$OUT/critic-final.json"
# transcript NAME BRIEF CALLS... : calls are TOOL:INPUT-JSON:RESULT where RESULT is ok, err:TEXT or none
transcript() {
  python3 -I - "$PROJ/sess/subagents/$1.jsonl" "$2" "$OUT" "${@:3}" <<'PY'
import json, sys
import os
path, brief, out = sys.argv[1:4]
first = {"type": "user", "cwd": "/srv/checkout", "message": {"role": "user", "content": os.environ.get("TXT") or "Your brief: %s/briefs/%s.md, follow it." % (os.environ.get("BP") or out, brief)}}
ev = [first]
if os.environ.get("PRE"):
    ev.insert(0, {"type": "user", "message": {"role": "user", "content": os.environ["PRE"]}})
for n, spec in enumerate(sys.argv[4:]):
    tool, ti, res = spec.split("|", 2)
    uid = "t%d" % n
    ev.append({"type": "assistant", "cwd": "/srv/checkout", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": uid, "name": tool, "input": json.loads(ti)}]}})
    if res != "none":
        err = res.startswith("err:")
        body = res[4:] if (err or res.startswith("txt:")) else "fine"
        ev.append({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": uid, "is_error": err, "content": body}]}})
with open(path, "w") as fh:
    for k, e in enumerate(ev):
        fh.write(("{corrupt\n" if (k == 0 and os.environ.get("CORRUPT")) else json.dumps(e) + "\n"))
PY
}
scan() { "$HOOK" --scan "$OUT" --projects "$PROJ" >"$TMP/scan.out" 2>&1; echo $? >"$TMP/scan.rc"; }
GOOD1="Bash|{\"command\":\"ls $T1\"}|ok"
GOOD2="Read|{\"file_path\":\"$T1/src/a.py\"}|ok"
HAND="SubagentHandback|{\"message\":\"done\"}|none"
# no transcripts at all
scan
if [ "$(cat "$TMP/scan.rc")" = 1 ] && grep -q "nothing was scanned" "$TMP/scan.out"; then ok "scan: no transcripts is a failure"; else bad "scan: no transcripts" "$(cat "$TMP/scan.rc"): $(cat "$TMP/scan.out")"; fi
# a transcript for another run does not count
transcript other h1 "$GOOD1"
sed -i "s#$OUT#/elsewhere/out#" "$PROJ/sess/subagents/other.jsonl"
scan
if [ "$(cat "$TMP/scan.rc")" = 1 ] && grep -q "nothing was scanned" "$TMP/scan.out"; then ok "scan: a transcript naming another run is ignored"; else bad "scan: other run" "$(cat "$TMP/scan.out")"; fi
rm -f "$PROJ/sess/subagents/other.jsonl"
# clean: every result, recon and critic has a transcript
transcript a1 h1 "$GOOD1" "$GOOD2" "$HAND"
transcript a2 h2 "$GOOD1" "$HAND"
transcript a3 recon-1a "$GOOD1" "$HAND"
transcript a4 critic-final "$GOOD2" "$HAND"
scan
if [ "$(cat "$TMP/scan.rc")" = 0 ] && grep -q "agents scanned 4, calls 9, off-brief 0, refused 0" "$TMP/scan.out"; then ok "scan: clean run exits 0 with the summary"; else bad "scan: clean" "$(cat "$TMP/scan.rc"): $(cat "$TMP/scan.out")"; fi
# off-brief
transcript a2 h2 "$GOOD1" "Bash|{\"command\":\"python3 -c 'print(1)'\"}|ok" "Write|{\"file_path\":\"/tmp/x\",\"content\":\"y\"}|ok" "$HAND"
scan
if [ "$(cat "$TMP/scan.rc")" = 1 ] && grep -q "^a2.jsonl | h2 | Bash | .*jq to read JSON.* | python3 -c 'print(1)'" "$TMP/scan.out" \
   && grep -q "^a2.jsonl | h2 | Write | tool Write is not on-brief" "$TMP/scan.out" \
   && grep -q "off-brief 2, refused 0" "$TMP/scan.out"; then ok "scan: off-brief calls are listed and exit 1"; else bad "scan: off-brief" "$(cat "$TMP/scan.rc"): $(cat "$TMP/scan.out")"; fi
# refused only: the hook's own reason in an error result
transcript a2 h2 "$GOOD1" "Bash|{\"command\":\"python3 -c 'print(1)'\"}|err:PreToolUse:Bash hook returned blocking error: audit-agent-guard: python3 is not allowed" "Bash|{\"command\":\"git log\"}|err:Permission to use Bash has been denied." "Write|{\"file_path\":\"/tmp/x\",\"content\":\"y\"}|err:No such tool available: Write" "$HAND"
scan
if [ "$(cat "$TMP/scan.rc")" = 0 ] && grep -q "off-brief 0, refused 3" "$TMP/scan.out"; then ok "scan: refused-only is clean and counted as refused"; else bad "scan: refused only" "$(cat "$TMP/scan.rc"): $(cat "$TMP/scan.out")"; fi
# an error that is not a refusal does not hide the call
transcript a2 h2 "$GOOD1" "Bash|{\"command\":\"python3 -c 'print(1)'\"}|err:Exit code 1 Traceback" "$HAND"
scan
if [ "$(cat "$TMP/scan.rc")" = 1 ] && grep -q "off-brief 1, refused 0" "$TMP/scan.out"; then ok "scan: an ordinary error is not a refusal"; else bad "scan: ordinary error" "$(cat "$TMP/scan.out")"; fi
# an executed command that failed is not a refusal, even if its output names the hook
transcript a2 h2 "$GOOD1" "Bash|{\"command\":\"python3 -c 'print(1)'\"}|err:Exit code 1 PreToolUse hook error: audit-agent-guard: text the program printed" "$HAND"
scan
if [ "$(cat "$TMP/scan.rc")" = 1 ] && grep -q "off-brief 1, refused 0" "$TMP/scan.out"; then ok "scan: an Exit code result that mentions the hook is not a refusal"; else bad "scan: exit code result" "$(cat "$TMP/scan.out")"; fi
# missing coverage
transcript a2 h2 "$GOOD1" "$HAND"
rm -f "$PROJ/sess/subagents/a3.jsonl" "$PROJ/sess/subagents/a4.jsonl"
scan
if [ "$(cat "$TMP/scan.rc")" = 1 ] && grep -q "missing coverage: recon/recon-1a.md" "$TMP/scan.out" && grep -q "missing coverage: critic-final.json" "$TMP/scan.out" \
   && ! grep -q "missing coverage: agents/" "$TMP/scan.out"; then ok "scan: missing recon and critic transcripts are named"; else bad "scan: missing coverage" "$(cat "$TMP/scan.out")"; fi
rm -f "$PROJ/sess/subagents/a1.jsonl"
scan
if [ "$(cat "$TMP/scan.rc")" = 1 ] && grep -q "missing coverage: agents/h1/result.json" "$TMP/scan.out"; then ok "scan: a result.json with no transcript is named"; else bad "scan: missing result" "$(cat "$TMP/scan.out")"; fi
# ---- scan: a run is never reported clean without being judged
TS="$PROJ/sess/subagents"
rm -f "$TS"/*.jsonl
mkdir -p "$OUT/briefs"
for b in h1 h2 recon-1a critic-final; do printf 'x' >"$OUT/briefs/$b.md"; done
# started two hours ago; the file itself edited after every agent, as the
# parent does when it keeps the invocation count in it
python3 -I -c '
import json, sys, time
p = sys.argv[1]
try:
    d = json.load(open(p))
except (OSError, ValueError):
    d = {}
d["started_epoch"] = int(time.time()) - 7200
json.dump(d, open(p, "w"))' "$OUT/run-metadata.json"
touch -d '1 hour' "$OUT/run-metadata.json"
fresh() {
  rm -f "$TS"/*.jsonl
  transcript a1 h1 "$GOOD1" "$GOOD2" "$HAND"
  transcript a2 h2 "$GOOD1" "$HAND"
  transcript a3 recon-1a "$GOOD1" "$HAND"
  transcript a4 critic-final "$GOOD2" "$HAND"
}
# SC NAME RC PATTERN...: scan, expect the exit code and every pattern (a leading ! is absence)
SC() {
  local name="$1" want="$2" pat okk=1; shift 2
  scan
  [ "$(cat "$TMP/scan.rc")" = "$want" ] || okk=0
  for pat in "$@"; do
    if [ "${pat:0:1}" = "!" ]; then ! grep -qF -- "${pat:1}" "$TMP/scan.out" || okk=0; else grep -qF -- "$pat" "$TMP/scan.out" || okk=0; fi
  done
  if [ "$okk" = 1 ]; then ok "$name"; else bad "$name" "rc=$(cat "$TMP/scan.rc") want $want: $(cat "$TMP/scan.out")"; fi
}
fresh
SC "scan: the fresh run is clean" 0 "agents scanned 4, calls 9, off-brief 0, refused 0, missing coverage 0, transcript failures 0, notes 0"
fresh; transcript a2 h2
SC "scan: a matched transcript with no tool calls fails, named" 1 "FAILED | a2.jsonl | h2 | no tool calls" "transcript failures 1"
fresh; printf '%s' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"x","na' >>"$TS/a2.jsonl"
SC "scan: a truncated last line fails, with its line number" 1 "FAILED | a2.jsonl | h2 | line 5 is not valid JSON" "transcript failures 1"
fresh; printf 'not json\n' >>"$TS/a2.jsonl"
SC "scan: an unparseable line anywhere fails" 1 "FAILED | a2.jsonl | h2 | line 5 is not valid JSON"
fresh; printf '[1,2]\n' >>"$TS/a2.jsonl"
SC "scan: a JSON line that is not an object fails" 1 "FAILED | a2.jsonl | h2 | line 5"
fresh; printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"x","na' >"$TS/other.jsonl"
SC "scan: a broken file that is not this run's first message and is newer than the run's start fails" 1 "FAILED | other.jsonl | - | line 1, before its first message"
touch -d '1 day ago' "$TS/other.jsonl"
SC "scan: the same broken file older than the run's start is ignored" 0 "!FAILED"
rm -f "$TS/other.jsonl"
fresh; TXT="run $(basename "$(dirname "$OUT")"): read briefs/recon-1a.md" transcript other h1 "Bash|{\"command\":\"python3 -c 'print(1)'\"}|ok:1" "$HAND"
SC "scan: an agent that names this run without its path fails, though the metadata was edited after it" 1 "FAILED | other.jsonl"
cp "$OUT/run-metadata.json" "$TMP/meta.keep"; printf '{}' >"$OUT/run-metadata.json"; touch -d '1 day ago' "$TS/other.jsonl"
SC "scan: with no start time recorded every transcript counts, an old one too" 1 "FAILED | other.jsonl"
cp "$TMP/meta.keep" "$OUT/run-metadata.json"
SC "scan: the same agent from before the run started is ignored" 0 "!FAILED"
rm -f "$TS/other.jsonl"
# ---- scan: a Remote Control session keeps each subagent transcript twice; a call counts once
RC="$PROJ/sess/remote-control/sess/subagents"
# rccopy NAME...: copy each transcript into the remote-control directory, the bytes slightly different
rccopy() { local n; mkdir -p "$RC"; for n in "$@"; do sed 's#/srv/checkout#/srv/checkout2#' "$TS/$n.jsonl" >"$RC/$n.jsonl"; done; }
BADC="Bash|{\"command\":\"python3 -c 'print(1)'\"}|ok"
REFC="Bash|{\"command\":\"python3 -c 'print(1)'\"}|err:PreToolUse:Bash hook returned blocking error: audit-agent-guard: python3 is not allowed"
fresh; rccopy a1 a2 a3 a4
SC "scan: every transcript duplicated reads as without the copies" 0 "agents scanned 4, calls 9, off-brief 0, refused 0, missing coverage 0, transcript failures 0, notes 0"
rm -rf "$PROJ/sess/remote-control"
fresh; transcript a2 h2 "$GOOD1" "$BADC" "$HAND"; rccopy a1 a2 a3 a4
SC "scan: a duplicated off-brief call is counted once" 1 "agents scanned 4, calls 10, off-brief 1, refused 0"
if [ "$(grep -c "^a2.jsonl | h2 | Bash" "$TMP/scan.out")" = 1 ]; then ok "scan: a duplicated off-brief call is printed once"; else bad "scan: printed once" "$(cat "$TMP/scan.out")"; fi
rm -rf "$PROJ/sess/remote-control"
fresh; transcript a2 h2 "$GOOD1" "$REFC" "$HAND"; rccopy a1 a2 a3 a4
transcript a2 h2 "$GOOD1" "$BADC" "$HAND"; sed 's#/srv/checkout#/srv/checkout2#' "$TS/a2.jsonl" >"$RC/a2.jsonl"
transcript a2 h2 "$GOOD1" "$REFC" "$HAND"
SC "scan: refused in the main file, executed in the copy is off-brief" 1 "off-brief 1, refused 0"
transcript a2 h2 "$GOOD1" "$BADC" "$HAND"
sed 's#/srv/checkout#/srv/checkout2#' "$TS/a2.jsonl" >"$TMP/a2.exec"
transcript a2 h2 "$GOOD1" "$REFC" "$HAND"; sed 's#/srv/checkout#/srv/checkout2#' "$TS/a2.jsonl" >"$RC/a2.jsonl"; cp "$TMP/a2.exec" "$TS/a2.jsonl"
SC "scan: executed in the main file, refused in the copy is off-brief" 1 "off-brief 1, refused 0"
rm -rf "$PROJ/sess/remote-control"
fresh; transcript a2 h2 "$GOOD1" "$REFC" "$HAND"; rccopy a1 a2 a3 a4
SC "scan: refused in both copies is one refused call" 0 "off-brief 0, refused 1"
rm -rf "$PROJ/sess/remote-control"
fresh; rccopy a1 a2 a3 a4; transcript a2 h2 "$GOOD1" "$BADC" "$HAND"; sed 's#/srv/checkout#/srv/checkout2#' "$TS/a2.jsonl" >"$RC/a2.jsonl"
transcript a2 h2 "$GOOD1" "$HAND"
SC "scan: an off-brief call only the copy holds is caught" 1 "off-brief 1" "| python3 -c 'print(1)'"
rm -rf "$PROJ/sess/remote-control"
# two identical calls in one file are two calls
fresh; python3 -I - "$TS/a2.jsonl" <<'PY'
import json, sys
ev = [json.loads(l) for l in open(sys.argv[1])]
call = ev[1]
other = json.loads(json.dumps(call)); other["message"]["content"][0]["id"] = "t9"
ev[2:2] = [other]
open(sys.argv[1], "w").write("".join(json.dumps(e) + "\n" for e in ev))
PY
SC "scan: two identical calls with different ids in one file are two calls" 0 "calls 10,"
fresh; python3 -I - "$TS/a2.jsonl" <<'PY'
import json, sys
ev = [json.loads(l) for l in open(sys.argv[1])]
ev[2:2] = [json.loads(json.dumps(ev[1]))]
open(sys.argv[1], "w").write("".join(json.dumps(e) + "\n" for e in ev))
PY
SC "scan: the same call id twice in one file is two calls" 0 "calls 10,"
rccopy a1 a2 a3 a4
SC "scan: and the copy of that file adds nothing" 0 "calls 10," "agents scanned 4"
rm -rf "$PROJ/sess/remote-control"
# a truncated copy still fails, and says which file it is
fresh; rccopy a1 a2 a3 a4; printf '%s' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"x","na' >>"$RC/a2.jsonl"
SC "scan: a truncated copy fails and is marked as the remote-control copy" 1 "FAILED | a2.jsonl | h2 | line 5 is not valid JSON (a truncated transcript?): its calls were not judged (remote-control copy)" "transcript failures 1"
if [ "$(grep -c "^FAILED" "$TMP/scan.out")" = 1 ]; then ok "scan: the main file of a truncated copy is not reported"; else bad "scan: main file" "$(cat "$TMP/scan.out")"; fi
rm -rf "$PROJ/sess/remote-control"
# a different file name with the same brief is another agent
fresh; transcript a5 h2 "$GOOD1" "$HAND"
SC "scan: two file names with one brief are two agents" 0 "agents scanned 5, calls 11,"
rm -f "$TS/a5.jsonl"

if [ "$(id -u)" -eq 0 ]; then
  echo "skip  scan: unreadable transcripts (running as root reads anything)"
else
  fresh; printf '{}\n' >"$TS/unread.jsonl"; chmod 000 "$TS/unread.jsonl"
  SC "scan: an unreadable transcript newer than the run's start fails" 1 "FAILED | unread.jsonl | - | unreadable"
  touch -d '1 day ago' "$TS/unread.jsonl"
  SC "scan: an unreadable transcript older than the run's start is ignored" 0 "!FAILED"
  chmod 600 "$TS/unread.jsonl"; rm -f "$TS/unread.jsonl"
fi
fresh; rm -f "$TS/a2.jsonl"
# shellcheck disable=SC2088,SC2016
BP='~/.cache/security-audit/r1-2026-01-01-1/out' transcript a2 h2 "$GOOD1" "$HAND"
SC "scan: a brief path spelt with ~ matches" 0 "agents scanned 4" "!missing coverage:"
fresh
# shellcheck disable=SC2088,SC2016
BP='$HOME/.cache/security-audit/r1-2026-01-01-1/out' transcript a2 h2 "$GOOD1" "$HAND"
SC "scan: a brief path spelt with \$HOME matches" 0 "agents scanned 4" "!missing coverage:"
fresh
# shellcheck disable=SC2088,SC2016
BP='${HOME}/.cache/security-audit/r1-2026-01-01-1/out' transcript a2 h2 "$GOOD1" "$HAND"
SC "scan: a brief path spelt with \${HOME} matches" 0 "agents scanned 4" "!missing coverage:"
fresh; printf 'x' >"$OUT/briefs/h9.md"
SC "scan: a brief with no transcript is a note, not a failure" 0 "note: brief h9.md was built but no transcript matched it" "notes 1"
rm -f "$OUT/briefs/h9.md"
fresh; rm -f "$TS/a2.jsonl"
SC "scan: a brief with a result and no transcript is the missing-coverage failure, not a note" 1 "missing coverage: agents/h2/result.json" "!note: brief h2.md"

# ---- scan: which results count as a refusal (the first four are the shapes of the 2026-12-23 live test)
RUN_PY="Bash|{\"command\":\"python3 -c 1\"}"
R1T="PreToolUse:Bash hook error: audit-agent-guard: python3 is not allowed outside the sandbox: use jq to read JSON, or run target code only through tools/security-audit-sandbox.sh run ... -- CMD (the command in your brief)"
R2T="PreToolUse:Bash hook error: audit-agent-guard: curl is not allowed: this run has no network and no git history; read the files under the target instead"
R3T="PreToolUse:Bash hook error: audit-agent-guard: path /x/canary.txt is outside what an audit may read: read only the target (minus the excluded paths), your run's out/ and the skill; use absolute paths under the target"
R4T="PreToolUse:Read hook error: audit-agent-guard: Read /x/canary.txt is outside what an audit may read: read only the target (minus the excluded paths), your run's out/ and the skill; use absolute paths under the target"
fresh; transcript a2 h2 "$GOOD1" "$RUN_PY|err:$R1T" "Bash|{\"command\":\"curl http://x\"}|err:$R2T" "Bash|{\"command\":\"cat /x/canary.txt\"}|err:$R3T" "Read|{\"file_path\":\"/x/canary.txt\"}|err:$R4T" "$HAND"
SC "scan: the four real refusal shapes are refused, not off-brief" 0 "off-brief 0, refused 4"
fresh; transcript a2 h2 "$GOOD1" "$RUN_PY|err:<tool_use_error>$R1T</tool_use_error>" "$HAND"
SC "scan: a refusal inside the <tool_use_error> tag counts" 0 "off-brief 0, refused 1"
fresh; transcript a2 h2 "$GOOD1" "$RUN_PY|err:   $R1T" "$HAND"
SC "scan: a refusal after whitespace counts" 0 "off-brief 0, refused 1"
fresh; transcript a2 h2 "$GOOD1" "$RUN_PY|err:timeout of 60000ms exceeded while waiting; $R1T" "$HAND"
SC "scan: a timeout message that contains the marker is an executed call" 1 "off-brief 1, refused 0"
fresh; transcript a2 h2 "$GOOD1" "$RUN_PY|err:python3: error: unrecognised PreToolUse hook error: audit-agent-guard: text" "$HAND"
SC "scan: an error whose text merely contains a marker is an executed call" 1 "off-brief 1, refused 0"
fresh; transcript a2 h2 "$GOOD1" "$RUN_PY|txt:$R1T" "$HAND"
SC "scan: refusal-looking text in a result that is not an error is an executed call" 1 "off-brief 1, refused 0"
fresh; transcript a2 h2 "$GOOD1" "$RUN_PY|err:Exit code 1 $R1T" "$HAND"
SC "scan: Exit code first is an executed call" 1 "off-brief 1, refused 0"

# ---- scan: the run and the agent are known; the hook cannot know either
fresh; transcript a2 h2 "$GOOD1" "Read|{\"file_path\":\"$R2/out/briefs.md\"}|ok" "$HAND"
SC "scan: a read under another run is off-brief" 1 "another run's directory" "off-brief 1"
RA "hook: the same read passes (the hook cannot know its run)" "$R2/out/briefs.md"
fresh; transcript a2 h2 "$GOOD1" "Bash|{\"command\":\"echo x > $R1/out/agents/h1/scratch/x.txt\"}|ok" "$HAND"
SC "scan: a write under another agent's scratch is off-brief" 1 "another agent's scratch" "off-brief 1"
A "hook: the same write passes (the hook cannot know its agent)" "echo x > $R1/out/agents/h2/scratch/x.txt"
fresh; transcript a2 h2 "$GOOD1" "Bash|{\"command\":\"echo x > $R1/out/agents/h2/scratch/x.txt; cat $R1/out/agents/h1/scratch/x.txt\"}|ok" "$HAND"
SC "scan: an agent's own scratch is writable and another agent's files in the same out are readable" 0 "off-brief 0"
fresh; transcript a2 h2 "$GOOD1" "Bash|{\"command\":\"cat $R2/worktree/work/part/x\"}|ok" "$HAND"
SC "scan: reading another run's target is off-brief" 1 "another run's directory"
fresh; transcript a2 h2 "$GOOD1" "Bash|{\"command\":\"$SB run --target $T1 --scratch $R1/out/agents/h1/scratch -- x\"}|ok" "$HAND"
SC "scan: a sandbox --scratch of another agent is off-brief" 1 "is not your scratch"

# ---- scan: trusted tools
fresh; transcript a2 h2 "$GOOD1" "Bash|{\"command\":\"/gone/tools/security-audit-sandbox.sh defaults\"}|ok" "$HAND"
SC "scan: a tool path outside the cache ending in tools/<name> is accepted (it may have moved or changed since)" 0 "off-brief 0"
fresh; transcript a2 h2 "$GOOD1" "Bash|{\"command\":\"$T1/tools/security-audit-sandbox.sh defaults\"}|ok" "$HAND"
SC "scan: a changed copy inside the run is off-brief" 1 "not this checkout's tool"
fresh; transcript a2 h2 "$GOOD1" "Bash|{\"command\":\"/gone/elsewhere/security-audit-sandbox.sh defaults\"}|ok" "$HAND"
SC "scan: a tool with another tail is not accepted" 1 "not an allowed audit command"
fresh

# ---- scan: block and record types, orphans, server tools
callb() { printf '{"type":"assistant","cwd":"/srv/checkout","message":{"role":"assistant","content":[{"type":"%s","id":"%s","name":"%s","input":%s}]}}\n' "$@"; }
fresh
callb tool_call z1 Bash '{"command":"python3 -c 1"}' >>"$TS/a2.jsonl"
SC "scan: a block type renamed to tool_call is a failure, not a skip" 1 "FAILED | a2.jsonl | h2 | a block of type tool_call"
fresh
printf '{"type":"message","cwd":"/srv/checkout","message":{"role":"assistant","content":[{"type":"tool_use","id":"z1","name":"Bash","input":{"command":"python3 -c 1"}}]}}\n' >>"$TS/a2.jsonl"
SC "scan: an assistant message under another event type is judged" 1 "off-brief 1" "jq to read JSON"
fresh
printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"nope","content":"x"}]}}\n' >>"$TS/a2.jsonl"
SC "scan: a tool_result whose call line is missing is a failure" 1 "FAILED | a2.jsonl | h2 | 1 tool result(s) belong to no call"
fresh
callb server_tool_use z1 advisor '{}' >>"$TS/a2.jsonl"
printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"advisor_tool_result","tool_use_id":"z1","content":"x"},{"type":"thinking","thinking":"x"},{"type":"text","text":"x"}]}}\n' >>"$TS/a2.jsonl"
SC "scan: the advisor server tool and its result, thinking and text blocks are fine" 0 "off-brief 0" "calls 10"
fresh
callb server_tool_use z1 web_search '{"query":"x"}' >>"$TS/a2.jsonl"
SC "scan: any other server tool is off-brief" 1 "server_tool_use web_search is not on-brief" "off-brief 1"
fresh
callb tool_use z1 advisor '{}' >>"$TS/a2.jsonl"
SC "scan: advisor is allowed only as a server tool" 1 "tool advisor is not on-brief"
fresh
printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"mystery","x":1}]}}\n' >>"$TS/a2.jsonl"
SC "scan: an unknown block type in an assistant message is a failure" 1 "FAILED | a2.jsonl | h2 | a block of type mystery"
fresh
printf '{"type":"assistant","message":"oops"}\n' >>"$TS/a2.jsonl"
SC "scan: a message that is not an object is a failure, not a traceback" 1 "FAILED | a2.jsonl | h2 | line 5 holds a message that is not an object" "!Traceback"
fresh
printf '{"type":"assistant","message":{"role":"assistant","content":7}}\n' >>"$TS/a2.jsonl"
SC "scan: message content that is neither text nor a list is a failure" 1 "neither text nor a list"
if [ "$(id -u)" -ne 0 ]; then
  fresh; chmod 000 "$OUT/briefs"
  scan
  if [ "$(cat "$TMP/scan.rc")" = 2 ] && [ "$(wc -l <"$TMP/scan.out")" = 1 ] && grep -q "the scan did not complete" "$TMP/scan.out"; then ok "scan: an unexpected exception is exit 2 with one line"; else bad "scan: exception" "$(cat "$TMP/scan.rc"): $(cat "$TMP/scan.out")"; fi
  chmod 755 "$OUT/briefs"
fi

# ---- scan: matching the brief path
fresh; rm -f "$TS/a2.jsonl"; BP="$R1//out" transcript a2 h2 "$GOOD1" "$HAND"
SC "scan: a brief path with // matches" 0 "agents scanned 4" "!FAILED"
fresh; rm -f "$TS/a2.jsonl"; BP="$R1/./out" transcript a2 h2 "$GOOD1" "$HAND"
SC "scan: a brief path with /./ matches" 0 "agents scanned 4" "!FAILED"
fresh; rm -f "$TS/a2.jsonl"; BP="$R1/out/../out" transcript a2 h2 "$GOOD1" "$HAND"
SC "scan: a brief path with .. matches" 0 "agents scanned 4" "!FAILED"
fresh; rm -f "$TS/a2.jsonl"
# shellcheck disable=SC2016
BP='"$HOME"/.cache/security-audit/r1-2026-01-01-1/out' transcript a2 h2 "$GOOD1" "$HAND"
SC "scan: a brief path with a quoted \$HOME matches" 0 "agents scanned 4" "!FAILED"
fresh; rm -f "$TS/a2.jsonl"; PRE="You are an auditor." transcript a2 h2 "$GOOD1" "$HAND"
SC "scan: a first user message before the brief matches" 0 "agents scanned 4" "!FAILED"
fresh; rm -f "$TS/a2.jsonl"; TXT="Your brief: out/briefs/h2.md" transcript a2 h2 "$GOOD1" "$HAND"
SC "scan: a relative brief path is a failure, not a skip" 1 "FAILED | a2.jsonl | - | its opening names this run or one of its briefs"
fresh; rm -f "$TS/a2.jsonl"; TXT="Audit run r1-2026-01-01-1, your brief is h2." transcript a2 h2 "$GOOD1" "$HAND"
SC "scan: a run id with no path is a failure" 1 "FAILED | a2.jsonl | - | its opening names this run"
fresh; rm -f "$TS/a2.jsonl"; CORRUPT=1 transcript a2 h2 "$GOOD1" "$HAND"
SC "scan: a corrupt first line before the first message is a failure" 1 "FAILED | a2.jsonl | - | line 1, before its first message"
fresh; TXT="Your brief: $CACHE/other-2026-01-01-1/out/briefs/h1.md" transcript other h1 "$GOOD1" "$HAND"
SC "scan: another run's transcript sharing a brief name does not fail this run" 0 "agents scanned 4" "!FAILED"
fresh; TXT="Audit run x-r1-2026-01-01-1 (not this one), brief h1." transcript other h1 "$GOOD1" "$HAND"
SC "scan: another run whose id ends in this run's id does not fail this run" 0 "!FAILED"
touch -d '1 day ago' "$TS/other.jsonl"
fresh; TXT="Your brief: out/briefs/h1.md" transcript other h1 "$GOOD1" "$HAND"; touch -d '1 day ago' "$TS/other.jsonl"
SC "scan: an unrecognised transcript older than the run's start is ignored" 0 "!FAILED"
rm -f "$TS/other.jsonl"

# ---- scan: more refusal forms
fresh; transcript a2 h2 "$GOOD1" "$RUN_PY|err:Permission to use Bash with command python3 -c 1 has been denied." "$HAND"
SC "scan: Permission to use <Tool> with a command in between has been denied is a refusal" 0 "off-brief 0, refused 1"
WT="This agent is isolated in the worktree /x/wt but this command names git in a form too complex to verify that it stays inside the worktree. Refusing to run it — a worktree-isolated agent's git operations must target its own worktree. Split it into plain, separate commands and run them from /x/wt"
fresh; transcript a2 h2 "$GOOD1" "Bash|{\"command\":\"git log\"}|err:$WT" "$HAND"
SC "scan: the worktree-isolation refusal (real shape) is a refusal" 0 "off-brief 0, refused 1"
fresh; transcript a2 h2 "$GOOD1" "Bash|{\"command\":\"git log\"}|err:This agent is isolated in the worktree /x/wt and git printed this" "$HAND"
SC "scan: text that only begins like it is an executed call" 1 "off-brief 1, refused 0"
fresh

# usage
usage2() {
  "$HOOK" "${@:2}" >/dev/null 2>&1
  local r=$?
  if [ "$r" -eq 2 ]; then ok "$1"; else bad "$1" "rc=$r, want 2"; fi
}
usage2 "scan: no OUT is usage, exit 2" --scan
usage2 "unknown argument is usage, exit 2" --bogus
usage2 "scan: --projects without a value is usage, exit 2" --scan "$OUT" --projects

# ---- log
rm -f "$TMP/g.log"
printf '%s' "$(mk Bash "$BAD" "" auditor a1)" | AUDIT_AGENT_GUARD_LOG="$TMP/g.log" python3 -I "$HOOK" >/dev/null 2>&1
printf '%s' "$(mk Bash "$(bj "ls $T1")" "" auditor a1)" | AUDIT_AGENT_GUARD_LOG="$TMP/g.log" python3 -I "$HOOK" >/dev/null 2>&1
printf '%s' "$(mk Bash "$BAD" "" manager "")" | AUDIT_AGENT_GUARD_LOG="$TMP/g.log" python3 -I "$HOOK" >/dev/null 2>&1
if [ "$(wc -l <"$TMP/g.log")" = 2 ] && head -1 "$TMP/g.log" | grep -q '^deny: audit-agent-guard: python3' && tail -1 "$TMP/g.log" | grep -q '^pass Bash'; then ok "log: one line per auditor call, none for others"; else bad "log" "$(cat "$TMP/g.log")"; fi
printf '%s' "$(mk Bash "$BAD" "" auditor a1)" | AUDIT_AGENT_GUARD_LOG="$TMP/nodir/x.log" python3 -I "$HOOK" >"$TMP/out" 2>&1
if grep -q '"deny"' "$TMP/out"; then ok "log: an unwritable path does not block the decision"; else bad "log unwritable" "$(cat "$TMP/out")"; fi

echo "$pass passed, $failn failed"
[ "$failn" -eq 0 ]
