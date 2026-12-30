#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Joe Fernandez
#
# Offline test of check-instruction-files.py (found beside this file). Builds
# throwaway git repos under a temp dir and runs the tool on them with --root
# and --settings. Prints "ok    name" or "FAIL  name: why" per case and a
# count. Exit 0 only if nothing failed.
#
#   ./test-check-instruction-files.sh
# SC2015: `test && ok || bad` is used; ok and bad only echo and count.
# shellcheck disable=SC2015
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 1
TOOL="$HERE/check-instruction-files.py"

pass=0; failn=0
ok()  { pass=$((pass + 1)); echo "ok    $1"; }
bad() { failn=$((failn + 1)); echo "FAIL  $1: $2"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

T=$(mktemp -d) || exit 1
# case 15 leaves mode 000 directories; give the mode back before removing
trap 'chmod -R u+rwX "$T" 2>/dev/null; rm -rf "$T"' EXIT

# newrepo NAME: fresh git repo at $T/NAME with an empty-key settings file
newrepo() {
  R="$T/$1"; mkdir -p "$R/.claude"
  git -C "$R" init -q
  git -C "$R" config user.name t; git -C "$R" config user.email t
  echo '{}' > "$R/.claude/settings.json"
  git -C "$R" add .claude/settings.json
  git -C "$R" -c core.hooksPath=/dev/null commit -q -m init
}
# put REL: create file REL under $R
put() { mkdir -p "$R/$(dirname "$1")"; echo x > "$R/$1"; }
# track REL: put + commit
track() { put "$1"; git -C "$R" add "$1"; git -C "$R" -c core.hooksPath=/dev/null commit -q -m "add $1"; }
# settings GLOB...: write claudeMdExcludes with the given globs
settings() {
  local list="" g
  for g in "$@"; do list="$list${list:+,}\"$g\""; done
  printf '{"claudeMdExcludes":[%s]}\n' "$list" > "$R/.claude/settings.json"
}
# run: RC, OUT (stdout), ERR
run() {
  OUT=$(python3 -I "$TOOL" --root "$R" --settings "$R/.claude/settings.json" 2>"$T/err"); RC=$?
  ERR=$(cat "$T/err")
}
summary() { echo "$OUT" | grep '^summary'; }

newrepo t1; run
eq "1 empty repo rc" "$RC" 0
eq "1 empty repo summary" "$(summary)" "summary found=0 ours=0 excluded=0 uncovered=0"

newrepo t2; put CLAUDE.md; put CLAUDE.local.md; put .claude/CLAUDE.md; put .claude/rules/a.md; put .claude/rules/d/b.md; run
eq "2 root-level files not counted" "$(summary)" "summary found=0 ours=0 excluded=0 uncovered=0"

newrepo t3; track work/x/CLAUDE.md; run
eq "3 tracked is ours rc" "$RC" 0
eq "3 tracked is ours" "$(summary)" "summary found=1 ours=1 excluded=0 uncovered=0"

newrepo t4; put tools/third/CLAUDE.md; run
eq "4 untracked rc" "$RC" 1
eq "4 untracked line" "$(echo "$OUT" | grep '^uncovered')" "uncovered tools/third/CLAUDE.md"

settings "$R/tools/**/CLAUDE.md"; run
eq "5 excluded rc" "$RC" 0
eq "5 excluded summary" "$(summary)" "summary found=1 ours=0 excluded=1 uncovered=0"

newrepo t6; echo 'node_modules/' > "$R/.gitignore"; put node_modules/p/CLAUDE.md; run
eq "6 gitignored is not excluded rc" "$RC" 1
eq "6 gitignored line" "$(echo "$OUT" | grep '^uncovered')" "uncovered node_modules/p/CLAUDE.md"

newrepo t7; mkdir -p "$R/tools/nested"
git -C "$R/tools/nested" init -q
git -C "$R/tools/nested" config user.name t; git -C "$R/tools/nested" config user.email t
echo x > "$R/tools/nested/CLAUDE.md"; git -C "$R/tools/nested" add CLAUDE.md
git -C "$R/tools/nested" -c core.hooksPath=/dev/null commit -q -m n
run
eq "7 nested repo rc" "$RC" 1
eq "7 nested repo line" "$(echo "$OUT" | grep '^uncovered')" "uncovered tools/nested/CLAUDE.md"

newrepo t8; put tools/third/CLAUDE.local.md; put tools/third/.claude/rules/sub/r.md; run
eq "8 local and rules uncovered" "$(summary)" "summary found=2 ours=0 excluded=0 uncovered=2"
settings "$R/tools/**/CLAUDE.local.md" "$R/tools/**/.claude/rules/**"; run
eq "8 local and rules excluded" "$(summary)" "summary found=2 ours=0 excluded=2 uncovered=0"

newrepo t9; put tools/CLAUDE.md; put toolsx/a/CLAUDE.md; put tools/a/b/CLAUDE.md; settings "$R/tools/**/CLAUDE.md"; run
eq "9 glob zero segments, deep, and no prefix match" "$(echo "$OUT" | grep -c '^uncovered')/$(summary)" "1/summary found=3 ours=0 excluded=2 uncovered=1"
eq "9 the uncovered one" "$(echo "$OUT" | grep '^uncovered')" "uncovered toolsx/a/CLAUDE.md"

newrepo t10; put .claude/worktrees/w/tools/t/CLAUDE.md; run
eq "10 worktrees pruned" "$(summary)" "summary found=0 ours=0 excluded=0 uncovered=0"

newrepo t11; put NOTCLAUDE.md; put claude.md; put sub/NOTCLAUDE.md; put sub/claude.md; run
eq "11 near-names not counted" "$(summary)" "summary found=0 ours=0 excluded=0 uncovered=0"

newrepo t12
echo 'not json' > "$R/.claude/settings.json"; run
eq "12 settings not JSON rc" "$RC" 2
case "$ERR" in error:*) ok "12 error line on stderr";; *) bad "12 error line on stderr" "got '$ERR'";; esac
echo '{"claudeMdExcludes":"x"}' > "$R/.claude/settings.json"; run
eq "12 excludes a string rc" "$RC" 2
echo '{"claudeMdExcludes":[1]}' > "$R/.claude/settings.json"; run
eq "12 excludes not strings rc" "$RC" 2
rm "$R/.claude/settings.json"; run
eq "12 missing settings rc" "$RC" 2
mkdir "$T/plain"; echo '{}' > "$T/plain/s.json"
OUT=$(python3 -I "$TOOL" --root "$T/plain" --settings "$T/plain/s.json" 2>&1); RC=$?
eq "12 not a git repo rc" "$RC" 2

newrepo t13; put zeta/CLAUDE.md; put alpha/CLAUDE.md; run
eq "13 sorted" "$(echo "$OUT" | grep '^uncovered' | tr '\n' '|')" "uncovered alpha/CLAUDE.md|uncovered zeta/CLAUDE.md|"

newrepo t14; mkdir -p "$T/outside"; echo x > "$T/outside/CLAUDE.md"; ln -s "$T/outside" "$R/link"; run
eq "14 symlinked dir not followed" "$(summary)" "summary found=0 ours=0 excluded=0 uncovered=0"

if [ "$(id -u)" -eq 0 ]; then
  echo "skip  15 unreadable directories: running as root, mode 000 does not stop root"
else
  newrepo t15; put tools/shut/CLAUDE.md; chmod 000 "$R/tools/shut"; run
  eq "15 unreadable dir rc" "$RC" 2
  eq "15 unreadable dir named" "$ERR" "error: could not check tools/shut: Permission denied"
  eq "15 the rest still summarised" "$(summary)" "summary found=0 ours=0 excluded=0 uncovered=0"
  put zz/CLAUDE.md; put aa/shut/x; chmod 000 "$R/aa/shut"; run
  eq "15 unread beats uncovered rc" "$RC" 2
  eq "15 uncovered still printed" "$(echo "$OUT" | grep '^uncovered')" "uncovered zz/CLAUDE.md"
  eq "15 every unread dir, sorted" "$(echo "$ERR" | tr '\n' '|')" \
    "error: could not check aa/shut: Permission denied|error: could not check tools/shut: Permission denied|"
  chmod 755 "$R/tools/shut" "$R/aa/shut"

  newrepo t16; put .claude/worktrees/w/x; chmod 000 "$R/.claude/worktrees/w"; run
  eq "16 unreadable under a skipped directory rc" "$RC" 0
  chmod 755 "$R/.claude/worktrees/w"
fi

echo
echo "$pass passing, $failn failing"
[ "$failn" -eq 0 ]
