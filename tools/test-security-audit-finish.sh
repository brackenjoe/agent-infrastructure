#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Joe Fernandez
#
# Test for tools/security-audit-finish.py. Exit 0 if every case passed, 1 if
# any failed, 2 if the tool or python3 is missing.
#
#   tools/test-security-audit-finish.sh
#
# Offline, in a temp directory. The cases are for the consolidate subcommand:
# two hunters with one root cause through the merge map, auto and mapped
# verifier ids, a parent candidate, uncovered printed and no unit added, the
# hardening file (and none when there are no notes), every refusal with
# nothing written (a second run on a consolidated ledger, with and without
# --force; malformed hunter, ledger and map input; duplicate or unlisted
# fingerprints; verifier ids that collide), --force (including removing a
# stale hardening.md), which candidate is the root of a merged group, and a
# unit left in_progress reported with exit 0; the guard that holds when
# agent_id is cleared or agents/ moved away, the full-reset redo, and ledger
# fields of the wrong type refused up front.
# Then one smoke case each for handback, findings and derive; the evidence
# subcommand (one case per rule, the near misses, unreadable input); and usage.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
TOOL="$HERE/security-audit-finish.py"
command -v python3 >/dev/null || { echo "python3 not found" >&2; exit 2; }
[ -f "$TOOL" ] || { echo "tool not found: $TOOL" >&2; exit 2; }

TMP=$(mktemp -d) || { echo "mktemp failed" >&2; exit 2; }
trap 'rm -rf "$TMP"' EXIT

pass=0
failn=0
ok() { pass=$((pass + 1)); echo "ok    $1"; }
bad() { failn=$((failn + 1)); echo "FAIL  $1: $2"; }

# run ARGS...: stdout in $out, stderr in $err, exit code in $rc
run() {
  python3 -I "$TOOL" "$@" >"$TMP/out" 2>"$TMP/err"
  rc=$?
  out=$(cat "$TMP/out")
  err=$(cat "$TMP/err")
}

# snap DIR: a checksum of every file under DIR
snap() { (cd "$1" && find . -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum); }

# mk DIR: a pre-consolidation run. Hunters h1 (u1, u2) and h2 (u3, u4);
# u5 is a seeded unit with no hunter.
#   h1: u1 -> fp A, u2 -> none (covered); candidates [A]; one hardening note;
#       one uncovered entry.
#   h2: u3 -> fp A2 (the same root cause as A), u4 -> fp B; candidates
#       [A2, B]; one hardening note.
mk() {
  python3 -I - "$1" <<'PYEOF'
import json, os, sys
out = sys.argv[1]
def unit(cid, agent):
    return {"coverage_id": cid, "agent_id": agent, "status": "in_progress" if agent else "deferred",
            "local_checks": [], "reviewed_paths": [], "result_fingerprints": [], "unresolved": []}
ledger = [unit("u2", "h1"), unit("u1", "h1"), unit("u3", "h2"),
          unit("u4", "h2"), unit("u5", None)]
def chk(paths, art=False):
    c = {"agent_id": "x", "reviewed_paths": paths, "invariant": "i", "method": "m", "result": "r"}
    if art:
        c["artifact"] = "agents/x/artifacts/e.txt"
    return c
def cand(fp):
    return {"proposed_verdict": "needs_validation", "fingerprint": fp, "title": "t " + fp}
h1 = {"units": [
        {"coverage_id": "u1", "checks": [chk(["z.py", "a.py"]), chk(["a.py", "m.py"], True)],
         "candidate_fingerprints": ["A"], "unresolved": ["why"], "disposition": "candidate"},
        {"coverage_id": "u2", "checks": [chk(["q.py"])], "candidate_fingerprints": [],
         "unresolved": [], "disposition": "covered"}],
      "candidates": [cand("A")], "hardening": ["h1 note"],
      "uncovered": [{"surface": "S1", "boundary": "B1", "subsystem": "s", "attack_class": "c",
                     "starting_paths": ["p"], "reason": "r"}]}
h2 = {"units": [
        {"coverage_id": "u3", "checks": [chk(["b.py"])], "candidate_fingerprints": ["A2"],
         "unresolved": [], "disposition": "candidate"},
        {"coverage_id": "u4", "checks": [chk(["c.py"])], "candidate_fingerprints": ["B"],
         "unresolved": [], "disposition": "candidate"}],
      "candidates": [cand("A2"), cand("B")], "hardening": ["h2 note"], "uncovered": []}
os.makedirs(out + "/agents/h1")
os.makedirs(out + "/agents/h2")
json.dump(ledger, open(out + "/coverage-ledger.json", "w"), indent=1)
json.dump(h1, open(out + "/agents/h1/result.json", "w"))
json.dump(h2, open(out + "/agents/h2/result.json", "w"))
json.dump({"merge": {"A2": "A"}, "verifiers": {"B": "vb"},
           "parent_candidates": [{"linked_units": ["u5"], "candidate": cand("P")}]},
          open(out + "/map.json", "w"))
PYEOF
}

# py DIR EXPR: evaluate EXPR with `led` (ledger by id), `c` (candidates) loaded
py() {
  python3 -I - "$1" "$2" <<'PYEOF'
import json, sys
d, expr = sys.argv[1], sys.argv[2]
led = {u["coverage_id"]: u for u in json.load(open(d + "/coverage-ledger.json"))}
try:
    c = json.load(open(d + "/candidates.json"))
except OSError:
    c = None
print("yes" if eval(expr) else "no")
PYEOF
}

# expect NAME DIR EXPR
expect() {
  r=$(py "$2" "$3" 2>&1)
  if [ "$r" = yes ]; then ok "$1"; else bad "$1" "expression false: $3 ($r)"; fi
}

# refuse NAME DIR [ARGS...]: exit 1, nothing written under DIR, stderr names something
refuse() {
  local name=$1 dir=$2
  shift 2
  local before after
  before=$(snap "$dir")
  run consolidate "$dir" "$@"
  after=$(snap "$dir")
  if [ "$rc" -ne 1 ]; then bad "$name" "rc=$rc, want 1: $err"
  elif [ "$before" != "$after" ]; then bad "$name" "something was written"
  elif ! printf '%s' "$err" | grep -q 'security-audit-finish:'; then bad "$name" "no message: $err"
  else ok "$name"; fi
}

# ---------------------------------------------------------------- the main run
D="$TMP/main"; mk "$D"
run consolidate "$D" --map "$D/map.json"
[ "$rc" -eq 0 ] && ok "consolidate with a map: exit 0" || bad "consolidate with a map" "rc=$rc: $err"
expect "candidates keyed by fingerprint after the merge map (A, B, P; no A2)" "$D" 'sorted(c) == ["A", "B", "P"]'
expect "root cause: first seen is h1, linked units u1 and u3 (sorted union)" "$D" 'c["A"]["hunter"] == "h1" and c["A"]["linked_units"] == ["u1", "u3"]'
expect "root cause: merged_from holds the h2 pair" "$D" '[(m["hunter"], m["fingerprint"], m["candidate"]["fingerprint"]) for m in c["A"]["merged_from"]] == [("h2", "A2", "A2")]'
expect "an unmerged candidate has no merged_from" "$D" '"merged_from" not in c["B"] and list(c["B"]) == ["verifier", "hunter", "linked_units", "candidate"]'
expect "auto verifier ids are v<N> in fingerprint order (A=v1, P=v3)" "$D" 'c["A"]["verifier"] == "v1" and c["P"]["verifier"] == "v3"'
expect "mapped verifier id wins (B=vb)" "$D" 'c["B"]["verifier"] == "vb"'
expect "parent candidate: hunter parent, linked u5, its own candidate" "$D" 'c["P"]["hunter"] == "parent" and c["P"]["linked_units"] == ["u5"] and c["P"]["candidate"]["title"] == "t P"'
expect "parent-linked unit: status candidate and the fingerprint appended" "$D" 'led["u5"]["status"] == "candidate" and led["u5"]["result_fingerprints"] == ["P"]'
expect "unit with fingerprints: status candidate, fingerprints after the map" "$D" 'led["u3"]["status"] == "candidate" and led["u3"]["result_fingerprints"] == ["A"]'
expect "unit without fingerprints takes the disposition" "$D" 'led["u2"]["status"] == "covered" and led["u2"]["result_fingerprints"] == []'
expect "reviewed_paths is the sorted union; unresolved copied" "$D" 'led["u1"]["reviewed_paths"] == ["a.py", "m.py", "z.py"] and led["u1"]["unresolved"] == ["why"]'
expect "local_checks: artifact defaulted to null, a given one kept" "$D" '[x["artifact"] for x in led["u1"]["local_checks"]] == [None, "agents/x/artifacts/e.txt"]'
expect "ledger is sorted by coverage_id" "$D" 'list(led) == sorted(led)'
expect "uncovered is not turned into a unit" "$D" 'len(led) == 5'
case "$out" in *"uncovered, for the parent to seed"*"h1 | surface: S1 | boundary: B1"*) ok "uncovered printed under its heading" ;; *) bad "uncovered printed" "$out" ;; esac
case "$out" in *"merged: A2 (h2) into A"*) ok "merged pair printed" ;; *) bad "merged pair printed" "$out" ;; esac
case "$out" in *"A: verifier v1, hunter h1, 2 linked units"*) ok "candidate line has verifier and linked-unit count" ;; *) bad "candidate line" "$out" ;; esac
case "$out" in *"hardening notes: 2"*) ok "hardening count printed" ;; *) bad "hardening count" "$out" ;; esac
case "$out" in *"units by status: candidate 4, covered 1"*) ok "units by status printed" ;; *) bad "units by status" "$out" ;; esac
case "$out" in *"security-audit-run.sh validate $D"*) ok "validate reminder printed" ;; *) bad "validate reminder" "$out" ;; esac
case "$out" in *"STILL IN PROGRESS"*) bad "no in_progress warning when none is left" "$out" ;; *) ok "no in_progress warning when none is left" ;; esac
if [ "$(cat "$D/hardening.md")" = "$(printf '%s\n\n%s\n%s' '# Hardening notes (as handed back; the parent reads each against the source before relaying)' '- **h1**: h1 note' '- **h2**: h2 note')" ]; then ok "hardening.md: heading, then one line per note"; else bad "hardening.md" "$(cat "$D/hardening.md")"; fi
if ls "$D"/.tmp-* >/dev/null 2>&1; then bad "no temp files left" "$(ls -a "$D")"; else ok "no temp files left"; fi

# ------------------------------------------------------------------ no map, no notes
D2="$TMP/nomap"; mk "$D2"
python3 -I - "$D2" <<'PYEOF'
import json, sys
d = sys.argv[1]
for h in ("h1", "h2"):
    p = f"{d}/agents/{h}/result.json"
    r = json.load(open(p)); r["hardening"] = []; r["uncovered"] = []
    json.dump(r, open(p, "w"))
PYEOF
run consolidate "$D2"
[ "$rc" -eq 0 ] && ok "no map: exit 0" || bad "no map" "rc=$rc: $err"
expect "no map: A and A2 stay separate; auto ids v1 v2 v3" "$D2" 'sorted(c) == ["A", "A2", "B"] and [c[k]["verifier"] for k in sorted(c)] == ["v1", "v2", "v3"]'
[ ! -e "$D2/hardening.md" ] && ok "no notes: hardening.md not written" || bad "no notes" "hardening.md exists"
case "$out" in *"uncovered, for the parent to seed"*) bad "no uncovered: no heading" "$out" ;; *) ok "no uncovered: no heading" ;; esac

# ------------------------------------------------------------------------ refusals
D3="$TMP/ref"; mk "$D3"
echo '{}' >"$D3/candidates.json"
refuse "refuse: candidates.json exists" "$D3" --map "$D3/map.json"
rm "$D3/candidates.json"; echo x >"$D3/hardening.md"
refuse "refuse: hardening.md exists" "$D3" --map "$D3/map.json"
rm "$D3/hardening.md"
mapfail() { # NAME JSON: a map that must be refused
  printf '%s' "$2" >"$D3/bad.json"
  refuse "$1" "$D3" --map "$D3/bad.json"
}
mapfail "refuse: unknown MAP key" '{"merges": {}}'
mapfail "refuse: merge source no hunter fingerprint matches" '{"merge": {"NOPE": "A"}}'
mapfail "refuse: merge target no candidate ends up with" '{"merge": {"A2": "NOPE"}}'
mapfail "refuse: merge target moved on by the map itself" '{"merge": {"A2": "A", "A": "B"}}'
mapfail "refuse: verifiers key not a resulting fingerprint" '{"merge": {"A2": "A"}, "verifiers": {"A2": "vx"}}'
mapfail "refuse: parent candidate links a unit not in the ledger" '{"parent_candidates": [{"linked_units": ["nope"], "candidate": {"fingerprint": "P"}}]}'
mapfail "refuse: parent candidate without a fingerprint" '{"parent_candidates": [{"linked_units": ["u5"], "candidate": {}}]}'
mapfail "refuse: parent candidate reusing a hunter fingerprint" '{"parent_candidates": [{"linked_units": ["u5"], "candidate": {"fingerprint": "B"}}]}'
mapfail "refuse: two candidates given one verifier id" '{"verifiers": {"A": "vv", "B": "vv"}}'
mapfail "refuse: verifier id not canonical" '{"verifiers": {"A": "Bad Id"}}'
mapfail "refuse: auto id collides with a mapped one" '{"verifiers": {"B": "v1"}}'
printf '{' >"$D3/bad.json"
refuse "refuse: MAP that is not JSON" "$D3" --map "$D3/bad.json"
refuse "refuse: MAP file missing" "$D3" --map "$D3/none.json"
mv "$D3/agents/h2/result.json" "$D3/h2.bak"
refuse "refuse: a hunter has no result.json (named)" "$D3"
case "$err" in *h2*) ok "the missing hunter is named" ;; *) bad "the missing hunter is named" "$err" ;; esac
mv "$D3/h2.bak" "$D3/agents/h2/result.json"
python3 -I - "$D3" <<'PYEOF'
import json, sys
p = sys.argv[1] + "/agents/h2/result.json"
r = json.load(open(p)); r["units"][0]["coverage_id"] = "ghost"
json.dump(r, open(p, "w"))
PYEOF
refuse "refuse: result unit not in the ledger" "$D3"
case "$err" in *h2*ghost*) ok "unknown unit: hunter and id named" ;; *) bad "unknown unit named" "$err" ;; esac
python3 -I - "$D3" <<'PYEOF'
import json, sys
p = sys.argv[1] + "/agents/h2/result.json"
r = json.load(open(p)); r["units"][0]["coverage_id"] = "u1"
json.dump(r, open(p, "w"))
PYEOF
refuse "refuse: result unit belongs to another hunter" "$D3"
python3 -I - "$D3" <<'PYEOF'
import json, sys
p = sys.argv[1] + "/agents/h2/result.json"
r = json.load(open(p)); r["units"][0]["coverage_id"] = "u3"; r["candidates"] = [r["candidates"][1]]
json.dump(r, open(p, "w"))
PYEOF
refuse "refuse: unit lists a fingerprint its hunter returned no candidate for" "$D3"

# ----------------------------------------------------------------------- --force
D4="$TMP/force"; mk "$D4"
echo '{"A": {"stale": 1}}' >"$D4/candidates.json"; echo stale >"$D4/hardening.md"
run consolidate "$D4" --map "$D4/map.json" --force
if [ "$rc" -eq 0 ]; then ok "--force: exit 0 over existing files"; else bad "--force" "rc=$rc: $err"; fi
expect "--force: candidates.json replaced" "$D4" 'sorted(c) == ["A", "B", "P"]'
if grep -q '^- \*\*h1\*\*: h1 note' "$D4/hardening.md"; then ok "--force: hardening.md replaced"; else bad "--force hardening" "$(cat "$D4/hardening.md")"; fi

# ------------------------------------------------- rerun on a consolidated ledger
D6="$TMP/rerun"; mk "$D6"
python3 -I - "$D6" <<'PYEOF'
import json, sys
d = sys.argv[1]
L = json.load(open(d + "/coverage-ledger.json"))
L.append({"coverage_id": "u6", "agent_id": "h1", "status": "in_progress", "local_checks": [],
          "reviewed_paths": [], "result_fingerprints": [], "unresolved": []})
json.dump(L, open(d + "/coverage-ledger.json", "w"))
PYEOF
run consolidate "$D6" --map "$D6/map.json"
[ "$rc" -eq 0 ] && ok "rerun setup: first run, one unit left in_progress" || bad "rerun setup" "rc=$rc: $err"
refuse "rerun: a second run is refused" "$D6" --map "$D6/map.json"
refuse "rerun: --force does not lift it, nothing changes" "$D6" --map "$D6/map.json" --force
case "$err" in *"already consolidated"*) ok "rerun: the message says already consolidated" ;; *) bad "rerun message" "$err" ;; esac
refuse "rerun: --force with no map is refused too (the leftover hunter alone must not overwrite)" "$D6" --force
expect "rerun: candidates.json still has all three roots" "$D6" 'sorted(c) == ["A", "B", "P"]'

# a unit the parent filled in itself (its owner has no result.json) is ordinary input
D6b="$TMP/parentunit"; mk "$D6b"
python3 -I - "$D6b" <<'PYEOF'
import json, sys
d = sys.argv[1]
L = json.load(open(d + "/coverage-ledger.json"))
u = [x for x in L if x["coverage_id"] == "u5"][0]
u.update(agent_id="parent", status="covered", reviewed_paths=["p.py"],
         local_checks=[{"agent_id": "parent", "reviewed_paths": ["p.py"], "invariant": "i",
                        "method": "m", "result": "r", "artifact": None}])
json.dump(L, open(d + "/coverage-ledger.json", "w"))
PYEOF
run consolidate "$D6b" --map "$D6b/map.json"
if [ "$rc" -eq 0 ]; then ok "a parent-filled unit with local_checks does not count as consolidated"; else bad "parent-filled unit" "rc=$rc: $err"; fi

# ------------------------------------------------ --force removes a stale hardening.md
D7="$TMP/forcerm"; mk "$D7"
python3 -I - "$D7" <<'PYEOF'
import json, sys
d = sys.argv[1]
for h in ("h1", "h2"):
    p = f"{d}/agents/{h}/result.json"
    r = json.load(open(p)); r["hardening"] = []
    json.dump(r, open(p, "w"))
PYEOF
echo stale >"$D7/hardening.md"
run consolidate "$D7" --map "$D7/map.json" --force
if [ "$rc" -eq 0 ] && [ ! -e "$D7/hardening.md" ]; then ok "--force, no notes: the existing hardening.md is removed"; else bad "--force removal" "rc=$rc: $err"; fi
case "$out" in *"removed the existing"*) ok "--force, no notes: the output says so" ;; *) bad "--force removal message" "$out" ;; esac

# ------------------------------------------------------------- which one is the root
# merge A -> A2: h1 (first seen) returns A, h2 returns A2; the primary is h2's A2.
D8="$TMP/root"; mk "$D8"
printf '%s' '{"merge": {"A": "A2"}}' >"$D8/map2.json"
run consolidate "$D8" --map "$D8/map2.json"
[ "$rc" -eq 0 ] && ok "root: map A -> A2, exit 0" || bad "root map A -> A2" "rc=$rc: $err"
expect "root: the candidate with the key's own fingerprint is primary, not first seen" "$D8" 'c["A2"]["hunter"] == "h2" and c["A2"]["candidate"]["fingerprint"] == "A2"'
expect "root: the first seen goes to merged_from; linked units unioned" "$D8" '[(m["hunter"], m["fingerprint"]) for m in c["A2"]["merged_from"]] == [("h1", "A")] and c["A2"]["linked_units"] == ["u1", "u3"]'
# (the main run is the other order: A2 -> A, primary h1's A, merged_from h2's A2)

# ------------------------------------------------------ malformed input and mistakes
# bad NAME FILE CODE WANT: a fresh run with CODE applied to FILE (r = the result
# or the ledger L); must be refused, nothing written, stderr containing WANT.
bad_in() {
  local name=$1 file=$2 code=$3 want=$4 dir="$TMP/bad$RANDOM"
  mk "$dir"
  python3 -I - "$dir/$file" "$code" <<'PYEOF'
import json, sys
p, code = sys.argv[1], sys.argv[2]
r = json.load(open(p)); L = r
exec(code)
json.dump(r, open(p, "w"))
PYEOF
  refuse "$name" "$dir" --map "$dir/map.json"
  case "$err" in *"$want"*) ok "$name: message names it" ;; *) bad "$name: message" "want '$want' in: $err" ;; esac
}
R1=agents/h1/result.json
bad_in "malformed: result coverage_id not a string" $R1 'r["units"][0]["coverage_id"] = 5' "h1"
bad_in "malformed: result coverage_id a list (unhashable)" $R1 'r["units"][0]["coverage_id"] = ["u1"]' "h1"
bad_in "malformed: result unit not an object" $R1 'r["units"][0] = "u1"' "h1"
bad_in "malformed: uncovered not a list" $R1 'r["uncovered"] = "abc"' "uncovered"
bad_in "malformed: uncovered entry a string" $R1 'r["uncovered"] = ["abc"]' "uncovered"
bad_in "malformed: ledger agent_id an integer" coverage-ledger.json 'L[0]["agent_id"] = 5' "agent_id"
bad_in "malformed: ledger agent_id a list" coverage-ledger.json 'L[0]["agent_id"] = ["h1"]' "agent_id"
bad_in "malformed: checks not a list of objects" $R1 'r["units"][0]["checks"] = ["x"]' "checks"
bad_in "malformed: check reviewed_paths not a list" $R1 'r["units"][0]["checks"][0]["reviewed_paths"] = "a.py"' "reviewed_paths"
bad_in "malformed: reviewed_paths holds a non-string" $R1 'r["units"][0]["checks"][0]["reviewed_paths"] = [1]' "reviewed_paths"
bad_in "malformed: candidate_fingerprints not a list" $R1 'r["units"][0]["candidate_fingerprints"] = "A"' "candidate_fingerprints"
bad_in "malformed: candidate_fingerprints holds a non-string" $R1 'r["units"][0]["candidate_fingerprints"] = [["A"]]' "candidate_fingerprints"
bad_in "malformed: unresolved not a list" $R1 'r["units"][0]["unresolved"] = "why"' "unresolved"
bad_in "malformed: disposition not a string" $R1 'r["units"][1]["disposition"] = 5' "disposition"
bad_in "malformed: candidates not a list" $R1 'r["candidates"] = {"fingerprint": "A"}' "candidates"
bad_in "malformed: candidate not an object" $R1 'r["candidates"] = ["A"]' "h1"
bad_in "malformed: candidate fingerprint not a string" $R1 'r["candidates"][0]["fingerprint"] = 5' "h1"
bad_in "malformed: hardening not a list" $R1 'r["hardening"] = "note"' "hardening"
bad_in "mistake: the same fingerprint returned twice by one hunter" agents/h2/result.json 'r["candidates"].append(r["candidates"][1])' "twice"
bad_in "mistake: a candidate no unit of its hunter lists" $R1 'r["candidates"].append({"fingerprint": "Z", "title": "z"})' "Z"
bad_in "mistake: disposition not a ledger status for a consolidated unit" $R1 'r["units"][1]["disposition"] = "deferred"' "disposition"
bad_in "mistake: no fingerprints and no disposition" $R1 'del r["units"][1]["disposition"]' "disposition"
D9="$TMP/verid"; mk "$D9"
printf '%s' '{"verifiers": {"B": "h1"}}' >"$D9/bad.json"
refuse "mistake: verifier id equal to a ledger agent_id" "$D9" --map "$D9/bad.json"
mkdir "$D9/agents/vdir"
printf '%s' '{"verifiers": {"B": "vdir"}}' >"$D9/bad.json"
refuse "mistake: verifier id equal to an existing agents/ directory" "$D9" --map "$D9/bad.json"
mkdir "$D9/agents/v1"
refuse "mistake: an auto verifier id colliding with an existing agents/ directory" "$D9" --map "$D9/map.json"

# ------------------------------------------------------- a unit left in_progress
D5="$TMP/left"; mk "$D5"
python3 -I - "$D5" <<'PYEOF'
import json, sys
d = sys.argv[1]
L = json.load(open(d + "/coverage-ledger.json"))
L.append({"coverage_id": "u6", "agent_id": "h1", "status": "in_progress", "local_checks": [],
          "reviewed_paths": [], "result_fingerprints": [], "unresolved": []})
json.dump(L, open(d + "/coverage-ledger.json", "w"))
PYEOF
run consolidate "$D5" --map "$D5/map.json"
if [ "$rc" -eq 0 ]; then ok "unit left in_progress: exit stays 0"; else bad "left in_progress" "rc=$rc: $err"; fi
case "$out" in *"STILL IN PROGRESS: u6"*) ok "unit left in_progress: a line names it" ;; *) bad "in_progress line" "$out" ;; esac
expect "unit left in_progress: ledger keeps it in_progress" "$D5" 'led["u6"]["status"] == "in_progress"'

# ------------------------------------------- the rerun guard that does not trust agents/
# mkh3 DIR: mk, plus hunter h3 whose result has no units, so its unit u6 stays
# in_progress; consolidated once with the map (candidates A, B, P).
mkh3() {
  mk "$1"
  python3 -I - "$1" <<'PYEOF'
import json, os, sys
d = sys.argv[1]
L = json.load(open(d + "/coverage-ledger.json"))
L.append({"coverage_id": "u6", "agent_id": "h3", "status": "in_progress", "local_checks": [],
          "reviewed_paths": [], "result_fingerprints": [], "unresolved": []})
json.dump(L, open(d + "/coverage-ledger.json", "w"))
os.makedirs(d + "/agents/h3")
json.dump({"units": []}, open(d + "/agents/h3/result.json", "w"))
PYEOF
  run consolidate "$1" --map "$1/map.json"
  [ "$rc" -eq 0 ] || bad "mkh3 first run" "rc=$rc: $err"
}
G1="$TMP/bypassa"; mkh3 "$G1"
python3 -I - "$G1" <<'PYEOF'
import json, sys
d = sys.argv[1]
L = json.load(open(d + "/coverage-ledger.json"))
for u in L:
    if u["agent_id"] in ("h1", "h2"):
        u["agent_id"] = None
json.dump(L, open(d + "/coverage-ledger.json", "w"), indent=1)
PYEOF
refuse "bypass (a): agent_id cleared on consolidated units, --force refused" "$G1" --force
case "$err" in *"runs once"*) ok "bypass (a): message says consolidation runs once" ;; *) bad "bypass (a) message" "$err" ;; esac
case "$err" in *"A, B, P"*) ok "bypass (a): the vanishing keys are named" ;; *) bad "bypass (a) keys" "$err" ;; esac
refuse "bypass (a): without --force refused too" "$G1"
expect "bypass (a): candidates.json intact" "$G1" 'sorted(c) == ["A", "B", "P"]'
G2="$TMP/bypassb"; mkh3 "$G2"
mkdir "$G2/away"; mv "$G2/agents/h1" "$G2/agents/h2" "$G2/away/"
refuse "bypass (b): agents/h1 and h2 moved away, --force refused" "$G2" --force
case "$err" in *"runs once"*) ok "bypass (b): message says consolidation runs once" ;; *) bad "bypass (b) message" "$err" ;; esac
[ -f "$G2/hardening.md" ] && ok "bypass (b): hardening.md not deleted" || bad "bypass (b)" "hardening.md gone"
# an unreadable or non-object candidates.json under --force
G3="$TMP/badcands"; mk "$G3"
printf '{' >"$G3/candidates.json"
refuse "existing candidates.json unreadable: --force refused" "$G3" --map "$G3/map.json" --force
case "$err" in *candidates.json*"by hand"*) ok "unreadable candidates.json: named, removed by hand" ;; *) bad "unreadable message" "$err" ;; esac
printf '[]' >"$G3/candidates.json"
refuse "existing candidates.json not an object: --force refused" "$G3" --map "$G3/map.json" --force
case "$err" in *"not an object"*) ok "non-object candidates.json: named" ;; *) bad "non-object message" "$err" ;; esac
# a full reset of every hunter unit rebuilds every key: the redo passes, same bytes
G4="$TMP/redo"; mkh3 "$G4"
cp "$G4/candidates.json" "$TMP/redo-before.json"
python3 -I - "$G4" <<'PYEOF'
import json, sys
d = sys.argv[1]
L = json.load(open(d + "/coverage-ledger.json"))
for u in L:
    if u["agent_id"] in ("h1", "h2", "h3"):
        u.update(status="in_progress", local_checks=[], reviewed_paths=[],
                 result_fingerprints=[], unresolved=[])
json.dump(L, open(d + "/coverage-ledger.json", "w"), indent=1)
PYEOF
run consolidate "$G4" --map "$G4/map.json" --force
if [ "$rc" -eq 0 ]; then ok "full reset: the redo with --force passes"; else bad "full-reset redo" "rc=$rc: $err"; fi
if cmp -s "$G4/candidates.json" "$TMP/redo-before.json"; then ok "full reset: candidates.json byte-identical"; else bad "full-reset redo" "candidates.json differs"; fi

# ------------------------------------------------- ledger shape is checked before any write
ledbad() { # NAME CODE WANT: a ledger edit that must be refused, nothing written
  local dir="$TMP/led$RANDOM"
  mk "$dir"
  python3 -I - "$dir/coverage-ledger.json" "$2" <<'PYEOF'
import json, sys
p, code = sys.argv[1], sys.argv[2]
L = json.load(open(p))
exec(code)
json.dump(L, open(p, "w"))
PYEOF
  refuse "$1" "$dir" --map "$dir/map.json"
  case "$err" in *"$3"*) ok "$1: message names it" ;; *) bad "$1: message" "want '$3' in: $err" ;; esac
}
ledbad "ledger: status a list" 'L[4]["status"] = ["planned"]' "u5: status"
ledbad "ledger: status missing" 'del L[0]["status"]' "status"
ledbad "ledger: result_fingerprints a dict on a parent-linked unit" 'L[4]["result_fingerprints"] = {"a": 1}' "u5: result_fingerprints"
ledbad "ledger: local_checks a string" 'L[0]["local_checks"] = "x"' "local_checks"
ledbad "ledger: reviewed_paths an object" 'L[1]["reviewed_paths"] = {}' "reviewed_paths"
ledbad "ledger: unresolved a number" 'L[2]["unresolved"] = 3' "unresolved"
ledbad "ledger: coverage_id empty" 'L[3]["coverage_id"] = ""' "unit 3"
ledbad "ledger: a unit that is not an object" 'L[3] = "u4"' "unit 3"

# -------------------------------------------------------------- smoke: the others
# handback
H="$TMP/hb"; mkdir -p "$H"
python3 -I - "$H" <<'PYEOF'
import json, sys
h = sys.argv[1]
msg = "```json\n" + json.dumps({"units": [{"disposition": "covered"}], "candidates": []}) + "\n```"
ev = {"message": {"content": [{"type": "tool_use", "name": "SubagentHandback", "input": {"message": msg}}]}}
open(h + "/t.jsonl", "w").write(json.dumps(ev) + "\n")
open(h + "/empty.jsonl", "w").write("{}\n")
PYEOF
run handback "$H" h1="$H/t.jsonl"
if [ "$rc" -eq 0 ] && [ -f "$H/agents/h1/result.json" ] && printf '%s' "$out" | grep -q 'h1: hunter dispositions'; then ok "smoke handback: result.json written, hunter summary"; else bad "smoke handback" "rc=$rc out=$out err=$err"; fi
run handback "$H" h2="$H/empty.jsonl"
if [ "$rc" -eq 1 ] && [ ! -e "$H/agents/h2/result.json" ]; then ok "smoke handback: no hand-back exits 1"; else bad "smoke handback missing" "rc=$rc"; fi
# findings and derive, on the consolidated main run
python3 -I - "$D" <<'PYEOF'
import json, sys
d = sys.argv[1]
import os
for fp, v in json.load(open(d + "/candidates.json")).items():
    vid = v["verifier"]
    os.makedirs(f"{d}/agents/{vid}", exist_ok=True)
    rec = {"fingerprint": fp, "verdict": "needs_validation", "title": "T " + fp, "description": "desc",
           "claimed_root_cause": "claim", "trace": [], "evidence": [], "blockers": ["b"]}
    json.dump({"decision": "x", "record": rec}, open(f"{d}/agents/{vid}/result.json", "w"))
PYEOF
run findings "$D"
if [ "$rc" -eq 0 ] && [ "$(python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$D/findings.json")" = 3 ]; then ok "smoke findings: three records from candidates.json"; else bad "smoke findings" "rc=$rc out=$out err=$err"; fi
run derive "$D"
if [ "$rc" -eq 0 ] && grep -q '^## T A$' "$D/NEEDS-VALIDATION.md" && grep -q 'Hunter h1; Phase 3 verifier v1' "$D/NEEDS-VALIDATION.md"; then ok "smoke derive: NEEDS-VALIDATION.md carries the record and who-line"; else bad "smoke derive" "rc=$rc out=$out err=$err"; fi

# ---------------------------------------------------------------------- evidence
# evfix DIR CODE: a run with one confirmed verdict that passes all three rules
# (sandbox run, artifact, captured output, control line). CODE edits meta
# (run metadata), rec (the record) and d (the directory) before they are
# written.
evfix() {
  mkdir -p "$1/agents/v1/artifacts"
  python3 -I - "$1" "$2" <<'PYEOF'
import json, os, shutil, sys
d, code = sys.argv[1], sys.argv[2]
open(d + "/agents/v1/artifacts/out.txt", "w").write("x\n")
meta = {"sandbox_available": True}
rec = {"fingerprint": "A", "verdict": "confirmed",
       "evidence": [{"file": "a.py", "line": 1, "description": "$ python harness.py"},
                    {"file": "a.py", "line": 2, "description": "control: the guarded call raises nothing"}],
       "execution": {"instructions": ["run the harness"], "observed_result": "it crashed"}}
ev = rec["evidence"]
ex = rec["execution"]
exec(code)
json.dump(meta, open(d + "/run-metadata.json", "w"))
json.dump({"A": {"verifier": "v1", "hunter": "h1"}}, open(d + "/candidates.json", "w"))
json.dump({"decision": rec["verdict"], "record": rec}, open(d + "/agents/v1/result.json", "w"))
PYEOF
}
# evcase NAME CODE RC OUTPUT: the whole stdout and the exit code, nothing written
evcase() {
  local dir="$TMP/ev$((pass + failn))" before
  evfix "$dir" "$2"
  before=$(snap "$dir")
  run evidence "$dir"
  if [ "$rc" -eq "$3" ] && [ "$out" = "$4" ] && [ "$(snap "$dir")" = "$before" ]; then
    ok "evidence: $1"
  else
    bad "evidence: $1" "rc=$rc out=$out err=$err"
  fi
}
CLEAN="evidence: 1 confirmed, 0 flagged"
ONE="evidence: 1 confirmed, 1 flagged"
NONE="evidence: 0 confirmed, 0 flagged"
NL=$'\n'
NOOUT='ev[0]["description"] = "read the source"; '

evcase "a clean confirmed verdict passes" '' 0 "$CLEAN"
evcase "a: no artifact" 'os.unlink(d + "/agents/v1/artifacts/out.txt")' 3 "A (v1): a$NL$ONE"
evcase "a: an empty artifact" 'open(d + "/agents/v1/artifacts/out.txt", "w").close()' 3 "A (v1): a$NL$ONE"
evcase "a: a symlink is not an artifact" 'p = d + "/agents/v1/artifacts/out.txt"; os.unlink(p); os.symlink("/etc/hostname", p)' 3 "A (v1): a$NL$ONE"
evcase "a: confirmed without a sandbox" 'meta["sandbox_available"] = False' 3 "A (v1): a$NL$ONE"
evcase "b: a hedge word and no captured output" "$NOOUT"'ex["observed_result"] = "This Should crash"' 3 "A (v1): b (hedge: Should)$NL$ONE"
evcase "b: the first hedge word, a two-word one" "$NOOUT"'ex["observed_result"] = "it appears  to fail and would loop"' 3 "A (v1): b (hedge: appears to)$NL$ONE"
evcase "b: a hedge in instructions" "$NOOUT"'ex["instructions"] = ["I expect a crash"]' 3 "A (v1): b (hedge: I expect)$NL$ONE"
evcase "c: no control line" 'del ev[1]' 3 "A (v1): c$NL$ONE"
evcase "c: control named mid-line only" 'ev[1]["description"] = "no control: was run"' 3 "A (v1): c$NL$ONE"
evcase "c: a control line inside observed_result" 'del ev[1]; ex["observed_result"] = "crashed\ncontrol: no crash"' 0 "$CLEAN"
evcase "hedge inside a longer word does not flag" "$NOOUT"'ex["observed_result"] = "likelihood high, it wouldn\u0027t, the shoulder, unlikely"' 0 "$CLEAN"
evcase "hedge with a prompt line does not flag" 'ex["observed_result"] = "this should crash"' 0 "$CLEAN"
evcase "hedge with a >>> line does not flag" "$NOOUT"'ex["observed_result"] = "should crash\n>>> f()"' 0 "$CLEAN"
# shellcheck disable=SC2016  # the backticks are the fence under test
evcase "hedge with a fenced block does not flag" "$NOOUT"'ex["observed_result"] = "should crash\n```\nboom\n```"' 0 "$CLEAN"
evcase "hedge with the artifact path named does not flag" "$NOOUT"'ex["observed_result"] = "should crash, see agents/v1/artifacts/out.txt"' 0 "$CLEAN"
evcase "hedge with the artifact cited by path does not flag" "$NOOUT"'ev[0].update(file="agents/v1/artifacts/out.txt", description="should crash")' 0 "$CLEAN"
evcase "hedge with the artifact cited by bare name does not flag" "$NOOUT"'ev[0].update(file="out.txt", description="should crash")' 0 "$CLEAN"
BARE='meta["sandbox_available"] = True; os.unlink(d + "/agents/v1/artifacts/out.txt"); del ev[1]; ev[0]["description"] = "it should"; '
evcase "all three on one record" "$BARE" 3 "A (v1): a,b,c (hedge: should)$NL$ONE"
evcase "needs_validation is never flagged" "$BARE"'rec["verdict"] = "needs_validation"' 0 "$NONE"
evcase "rejected is never flagged" "$BARE"'rec["verdict"] = "rejected"' 0 "$NONE"
P5='rv = {"A": "p1"}; json.dump(rv, open(d + "/record-verifiers.json", "w")); os.makedirs(d + "/agents/p1"); '
evcase "a Phase 5 replacement is the record read" "$P5"'json.dump({"decision": "replace", "record": dict(rec, evidence=ev[:1])}, open(d + "/agents/p1/result.json", "w"))' 3 "A (v1): c$NL$ONE"
evcase "a Phase 5 agent's artifact counts" "$P5"'os.makedirs(d + "/agents/p1/artifacts"); shutil.move(d + "/agents/v1/artifacts/out.txt", d + "/agents/p1/artifacts/out.txt"); json.dump({"decision": "verified"}, open(d + "/agents/p1/result.json", "w"))' 0 "$CLEAN"

# evbad NAME WANT CODE: CODE runs on a written fixture; exit 2 naming WANT
evbad() {
  local dir="$TMP/evbad$((pass + failn))"
  evfix "$dir" ''
  (cd "$dir" && eval "$3")
  run evidence "$dir"
  case "$rc:$err" in
    2:security-audit-finish:*"$2"*) ok "evidence: $1 exits 2" ;;
    *) bad "evidence: $1" "rc=$rc out=$out err=$err" ;;
  esac
}
evbad "a verdict that is not JSON" "agents/v1/result.json" 'echo "{" > agents/v1/result.json'
evbad "a missing verdict" "agents/v1/result.json" 'rm agents/v1/result.json'
evbad "a result without a record" "has no record" 'echo "{}" > agents/v1/result.json'
evbad "no candidates.json" "candidates.json" 'rm candidates.json'
evbad "no run metadata" "run-metadata.json" 'rm run-metadata.json'
evbad "sandbox_available absent" "sandbox_available" 'echo "{}" > run-metadata.json'
evbad "mistyped evidence" "mistyped" 'echo "{\"record\": {\"fingerprint\": \"A\", \"verdict\": \"confirmed\", \"evidence\": 3}}" > agents/v1/result.json'
run evidence "$TMP/nonexistent"
case "$rc:$err" in
  2:*"OUT directory"*) ok "evidence: missing OUT exits 2" ;;
  *) bad "evidence: missing OUT" "rc=$rc err=$err" ;;
esac

# ------------------------------------------------------------------------ usage
run
[ "$rc" -eq 2 ] && ok "usage: no arguments exits 2" || bad "usage no args" "rc=$rc"
run consolidate
[ "$rc" -eq 2 ] && ok "usage: consolidate without OUT exits 2" || bad "usage consolidate" "rc=$rc"
run consolidate "$D" --map
[ "$rc" -eq 2 ] && ok "usage: --map without a value exits 2" || bad "usage --map" "rc=$rc"
run findings "$D" --map "$D/map.json"
[ "$rc" -eq 2 ] && ok "usage: --map on another mode exits 2" || bad "usage --map findings" "rc=$rc"
run derive "$D" --force
[ "$rc" -eq 2 ] && ok "usage: --force on derive exits 2" || bad "usage --force derive" "rc=$rc"
run consolidate "$TMP/nonexistent"
[ "$rc" -eq 1 ] && ok "missing OUT exits 1" || bad "missing OUT" "rc=$rc"

echo "$pass passed, $failn failed"
[ "$failn" -eq 0 ]
