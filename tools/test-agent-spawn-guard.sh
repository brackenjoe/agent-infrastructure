#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Joe Fernandez
#
# Test for tools/claude-hooks/agent-spawn-guard.py. Exit 0 if every case
# passed, 1 if any failed, 2 if the hook or python3 is missing.
#
#   tools/test-agent-spawn-guard.sh
#
# Offline. Hook JSON goes in on stdin; stdout and the exit code are checked.
# Does not test the wiring in .claude/settings.json, and cannot test that
# Claude Code really sends agent_id from a subagent: check-permissions.sh's
# spawn-guard probe does that live, through the AGENT_SPAWN_GUARD_LOG lines
# these cases pin down.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
HOOK="$HERE/claude-hooks/agent-spawn-guard.py"
command -v python3 >/dev/null || { echo "python3 not found" >&2; exit 2; }
[ -f "$HOOK" ] || { echo "hook not found: $HOOK" >&2; exit 2; }

TMP=$(mktemp -d) || { echo "mktemp failed" >&2; exit 2; }
trap 'rm -rf "$TMP"' EXIT

pass=0
failn=0
ok() { pass=$((pass + 1)); echo "ok    $1"; }
bad() { failn=$((failn + 1)); echo "FAIL  $1: $2"; }

# run_hook JSON: stdout in $out, exit code in $rc
run_hook() {
  printf '%s' "$1" | python3 -I "$HOOK" >"$TMP/out" 2>"$TMP/err"
  rc=$?
  out=$(cat "$TMP/out")
}

# spawn TOOL AGENT_ID TYPE BG: JSON for a spawn. AGENT_ID "-" omits it,
# TYPE "-" omits subagent_type, BG is true, false or - (omit).
spawn() {
  python3 -I -c '
import json, sys
tool, aid, st, bg = sys.argv[1:5]
d = {"tool_name": tool, "agent_type": "manager", "tool_input": {"description": "d", "prompt": "p"}}
if aid != "-":
    d["agent_id"] = aid
if st != "-":
    d["tool_input"]["subagent_type"] = st
if bg != "-":
    d["tool_input"]["run_in_background"] = (bg == "true")
print(json.dumps(d))' "$@"
}

# deny NAME JSON WANT: a deny decision whose reason contains WANT
deny() {
  run_hook "$2"
  if [ "$rc" -ne 0 ]; then bad "$1" "rc=$rc: $(cat "$TMP/err")"; return; fi
  if printf '%s' "$out" | python3 -I -c '
import json, sys
h = json.load(sys.stdin)["hookSpecificOutput"]
sys.exit(0 if h["hookEventName"] == "PreToolUse" and h["permissionDecision"] == "deny" and sys.argv[1] in h["permissionDecisionReason"] else 1)' "$3"; then
    ok "$1"
  else
    bad "$1" "no deny containing '$3', stdout: $out"
  fi
}

# silent NAME JSON
silent() {
  run_hook "$2"
  if [ "$rc" -eq 0 ] && [ -z "$out" ]; then ok "$1"; else bad "$1" "rc=$rc stdout: $out"; fi
}

# exit2 NAME JSON
exit2() {
  run_hook "$2"
  if [ "$rc" -eq 2 ] && [ -s "$TMP/err" ]; then ok "$1"; else bad "$1" "rc=$rc, want 2 with stderr"; fi
}

# not the Agent tool
silent "Bash call from a subagent: silent" '{"tool_name":"Bash","agent_id":"a1","tool_input":{"command":"ls"}}'
# main thread (no agent_id): anything passes
silent "main thread, Explore, flag omitted: silent" "$(spawn Agent - Explore -)"
silent "main thread, domain agent, background true: silent" "$(spawn Agent - web-apps true)"
silent "main thread, no type: silent" "$(spawn Agent - - -)"
silent "main thread, builder background: silent" "$(spawn Agent - builder true)"
silent "empty agent_id counts as main thread: silent" "$(spawn Agent "" Explore -)"
silent "agent_type without agent_id: silent" '{"tool_name":"Agent","agent_type":"manager","tool_input":{"subagent_type":"general-purpose"}}'
# subagent, allowed types
for t in builder reviewer web-fetch; do
  silent "subagent $t foreground: silent" "$(spawn Agent a1 "$t" false)"
  deny "subagent $t background true: deny" "$(spawn Agent a1 "$t" true)" "spawn $t without run_in_background, or with it false"
  silent "subagent $t flag missing: silent (2.1.358 drops it before the hook)" "$(spawn Agent a1 "$t" -)"
done
deny "subagent builder flag null: deny" '{"tool_name":"Agent","agent_id":"a1","tool_input":{"subagent_type":"builder","run_in_background":null}}' "without run_in_background, or with it false"
silent "subagent builder flag text false: silent (2.1.358 sends it untyped)" '{"tool_name":"Agent","agent_id":"a1","tool_input":{"subagent_type":"builder","run_in_background":"false"}}'
deny "subagent builder flag text true: deny" '{"tool_name":"Agent","agent_id":"a1","tool_input":{"subagent_type":"builder","run_in_background":"true"}}' "without run_in_background, or with it false"
deny "subagent builder flag text False: deny" '{"tool_name":"Agent","agent_id":"a1","tool_input":{"subagent_type":"builder","run_in_background":"False"}}' "without run_in_background, or with it false"
deny "subagent Explore flag text false: deny" '{"tool_name":"Agent","agent_id":"a1","tool_input":{"subagent_type":"Explore","run_in_background":"false"}}' "only the manager spawns Explore"
# subagent, other types
for t in Explore general-purpose fork web-apps manager Builder; do
  deny "subagent $t foreground: deny" "$(spawn Agent a1 "$t" false)" "only the manager spawns $t;"
done
deny "subagent Explore background: deny" "$(spawn Agent a1 Explore true)" "only the manager spawns Explore"
deny "subagent missing type: deny" "$(spawn Agent a1 - false)" "only the manager spawns"
deny "subagent empty type: deny" "$(spawn Agent a1 "" false)" "only the manager spawns"
deny "subagent type not a string: deny" '{"tool_name":"Agent","agent_id":"a1","tool_input":{"subagent_type":["builder"],"run_in_background":false}}' "only the manager spawns"
deny "subagent no tool_input: deny" '{"tool_name":"Agent","agent_id":"a1"}' "only the manager spawns"
# alias Task
silent "alias Task, subagent builder foreground: silent" "$(spawn Task a1 builder false)"
deny "alias Task, subagent Explore: deny" "$(spawn Task a1 Explore false)" "only the manager spawns Explore"
deny "alias Task, subagent builder background: deny" "$(spawn Task a1 builder true)" "without run_in_background, or with it false"
silent "alias Task, main thread: silent" "$(spawn Task - Explore true)"
# no environment variable bypasses it
printf '%s' "$(spawn Agent a1 Explore false)" | AGENT_SPAWN_GUARD=off AGENT_SPAWN_GUARD_ALLOW=Explore python3 -I "$HOOK" >"$TMP/out" 2>&1
if grep -q '"deny"' "$TMP/out"; then ok "environment variables do not bypass"; else bad "env bypass" "$(cat "$TMP/out")"; fi
# AGENT_SPAWN_GUARD_LOG: two lines per Agent call, nothing for other tools
# logcase NAME JSON WANT...: the log holds exactly the WANT lines, in order
logcase() {
  local name="$1" json="$2"; shift 2
  rm -f "$TMP/spawn.log"
  printf '%s' "$json" | AGENT_SPAWN_GUARD_LOG="$TMP/spawn.log" python3 -I "$HOOK" >/dev/null 2>&1
  local want got
  want=$(printf '%s\n' "$@")
  got=$(cat "$TMP/spawn.log" 2>/dev/null)
  if [ "$got" = "$want" ]; then ok "$name"; else bad "$name" "log: $(printf '%s' "$got" | tr '\n' '|')"; fi
}
logcase "log: main thread spawn passes" '{"tool_name":"Agent","tool_input":{"subagent_type":"spawnprobe","run_in_background":false}}' \
  "invoked agent_id=no agent_type=- subagent_type=spawnprobe bg=false" "pass"
logcase "log: main thread with agent_type, bg missing" '{"tool_name":"Agent","agent_type":"manager","tool_input":{"subagent_type":"Explore"}}' \
  "invoked agent_id=no agent_type=manager subagent_type=Explore bg=missing" "pass"
logcase "log: subagent Explore denied" '{"tool_name":"Agent","agent_id":"a1","agent_type":"spawnprobe","tool_input":{"subagent_type":"Explore","run_in_background":false}}' \
  "invoked agent_id=yes agent_type=spawnprobe subagent_type=Explore bg=false" "deny"
logcase "log: subagent background builder denied" '{"tool_name":"Agent","agent_id":"a1","agent_type":"spawnprobe","tool_input":{"subagent_type":"builder","run_in_background":true}}' \
  "invoked agent_id=yes agent_type=spawnprobe subagent_type=builder bg=true" "deny"
logcase "log: subagent foreground builder passes" '{"tool_name":"Agent","agent_id":"a1","agent_type":"spawnprobe","tool_input":{"subagent_type":"builder","run_in_background":false}}' \
  "invoked agent_id=yes agent_type=spawnprobe subagent_type=builder bg=false" "pass"
rm -f "$TMP/spawn.log"
printf '%s' '{"tool_name":"Bash","agent_id":"a1","tool_input":{"command":"ls"}}' | AGENT_SPAWN_GUARD_LOG="$TMP/spawn.log" python3 -I "$HOOK" >/dev/null 2>&1
if [ ! -e "$TMP/spawn.log" ]; then ok "log: a Bash call writes nothing"; else bad "log Bash" "file written"; fi
rm -f "$TMP/spawn.log"
printf '%s' "$(spawn Agent a1 Explore false)" | python3 -I "$HOOK" >/dev/null 2>&1
if [ ! -e "$TMP/spawn.log" ]; then ok "log: variable unset writes nothing"; else bad "log unset" "file written"; fi
printf '%s' "$(spawn Agent a1 Explore false)" | AGENT_SPAWN_GUARD_LOG="$TMP/nodir/x.log" python3 -I "$HOOK" >"$TMP/out" 2>&1
if grep -q '"deny"' "$TMP/out"; then ok "log: unwritable path does not block the decision"; else bad "log unwritable" "$(cat "$TMP/out")"; fi
# bad input
exit2 "malformed JSON: exit 2" '{"tool_name": "Agent", '
exit2 "empty input: exit 2" ''
exit2 "JSON not an object: exit 2" '[1,2]'
exit2 "garbage: exit 2" 'not json at all'

echo "$pass passed, $failn failed"
[ "$failn" -eq 0 ]
