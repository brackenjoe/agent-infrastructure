#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Joe Fernandez
#
# Offline test of data-space and its units (beside this file). Stub `df`, `mountpoint` and `stat` sit
# first on PATH in a temp dir; each logs its arguments to $TD/<name>.args. The
# stubs answer from STUB_MOUNT_RC, STUB_DF_RC, STUB_DF_OUT (printf-escaped),
# STUB_STAT_SELF, STUB_STAT_PARENT (device numbers) and STUB_STAT_RC.
# Contacts no host. Prints "ok    name", "FAIL  name: why" or "skip  name: why"
# per case and a count. Exit 0 only if nothing failed.
#
#   ./test-data-space.sh
# SC2015: `test && ok || bad` is used; ok and bad only echo and count.
# shellcheck disable=SC2015
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 1
SCRIPT="$HERE/data-space"
SVC="$HERE/data-space@.service"
TMR="$HERE/data-space@.timer"
P=/srv/data

pass=0; failn=0; skipn=0
ok()   { pass=$((pass + 1)); echo "ok    $1"; }
bad()  { failn=$((failn + 1)); echo "FAIL  $1: $2"; }
skip() { skipn=$((skipn + 1)); echo "skip  $1: $2"; }
# eq NAME GOT WANT
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
# nogrep PATTERN FILE: true if the pattern matches nothing
nogrep() { ! grep -q -- "$1" "$2"; }
# check NAME WHY CMD...
check() { local n=$1 w=$2; shift 2; if "$@" >/dev/null 2>&1; then ok "$n"; else bad "$n" "$w"; fi; }

TD=$(mktemp -d) || exit 1
trap 'chmod -R u+rwx "$TD" 2>/dev/null; rm -rf "$TD"' EXIT
BIN="$TD/bin"; mkdir -p "$BIN"

cat > "$BIN/mountpoint" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$TD/mountpoint.args"
exit "${STUB_MOUNT_RC:-0}"
STUB
cat > "$BIN/df" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$TD/df.args"
# shellcheck disable=SC2059
[ -n "${STUB_DF_OUT:-}" ] && printf "$STUB_DF_OUT"
exit "${STUB_DF_RC:-0}"
STUB
# stat -c %d -- PATH: the parent is the argument ending in /..
cat > "$BIN/stat" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$TD/stat.args"
[ "${STUB_STAT_RC:-0}" -eq 0 ] || exit "$STUB_STAT_RC"
case ${*: -1} in
  */..) echo "${STUB_STAT_PARENT:-1}" ;;
  *) echo "${STUB_STAT_SELF:-2}" ;;
esac
STUB
chmod +x "$BIN/mountpoint" "$BIN/df" "$BIN/stat"
export TD
REALPATH=$PATH
export PATH="$BIN:$PATH"

# dfout SIZE AVAIL PCENT: a df --output=size,avail,pcent answer, escaped for
# the stub's printf (literal \n, and %% for the percent sign)
dfout() { printf '     1B-blocks        Avail Use%%%%\\n%s %s %s\\n' "$1" "$2" "$(printf '%s' "$3" | sed 's/%/%%/g')"; }
# run [VAR=val ...] -- ARGS...: sets RC, OUT, ERR; clears the stub logs
run() {
  local envs=()
  while [ "$1" != -- ]; do envs+=("$1"); shift; done; shift
  rm -f "$TD/df.args" "$TD/mountpoint.args" "$TD/stat.args"
  OUT=$(env "${envs[@]}" "$SCRIPT" "$@" 2>"$TD/err"); RC=$?
  ERR=$(cat "$TD/err")
}
# num NAME SIZE AVAIL PCENT T WANT_RC WANT_TEXT
num() {
  run STUB_DF_OUT="$(dfout "$2" "$3" "$4")" -- --path "$P" --threshold "$5"
  eq "$1 exit" "$RC" "$6"
  case $OUT in *"$7"*) ok "$1 line has '$7'" ;; *) bad "$1 line has '$7'" "got: $OUT" ;; esac
}

# live numbers
LIVE=$(dfout 52521566208 49313005568 2%)
run STUB_DF_OUT="$LIVE" -- --path "$P"
eq "live: exit" "$RC" 0
case $OUT in *"6.1% used"*) ok "live: 6.1% used" ;; *) bad "live: 6.1% used" "$OUT" ;; esac
case $OUT in *"df Use% 2%"*) ok "live: df Use% 2%" ;; *) bad "live: df Use% 2%" "$OUT" ;; esac
case $OUT in *"threshold 80%: ok") ok "live: threshold 80%: ok" ;; *) bad "live: threshold 80%: ok" "$OUT" ;; esac
eq "live: one stdout line" "$(printf '%s\n' "$OUT" | wc -l)" 1
eq "live: stderr empty" "$ERR" ""
check "live: line format" "no match" grep -Eq '^data-space: /srv/data [0-9]+\.[0-9]% used \(size-avail over size, reserved blocks counted as used; df Use% [0-9]+%\), threshold [0-9]+%: (ok|OVER)$' <<<"$OUT"
run STUB_DF_OUT="$LIVE" -- --path "$P" --threshold 1
eq "live T1: exit" "$RC" 1
case $OUT in *": OVER") ok "live T1: OVER" ;; *) bad "live T1: OVER" "$OUT" ;; esac

# boundary, reserved, T 100
num "boundary 80.0" 1000 200 80% 80 1 "80.0% used"
num "boundary 79.9" 1000 201 80% 80 0 "79.9% used"
# df says 79% (blocks reserved for root are not in its Use%), size-avail is 80.0
num "reserved" 1000 200 79% 80 1 "df Use% 79%"
num "T100 avail 0" 1000 0 100% 100 1 "100.0% used"
num "T100 avail 1" 1000 1 100% 100 0 "99.9% used"

# argument errors
for t in 0 101 abc -5 080 ''; do
  run -- --path "$P" --threshold "$t"
  eq "bad threshold '$t' exit" "$RC" 2
done
run -- --path "$P" --threshold 1000; eq "threshold 1000 exit" "$RC" 2
run -- --path "$P" --bogus; eq "unknown option exit" "$RC" 2
run -- --path; eq "--path no value exit" "$RC" 2
run -- --path "$P" --threshold; eq "--threshold no value exit" "$RC" 2
run -- --path "$P" extra; eq "extra arg exit" "$RC" 2
run --; eq "no --path exit" "$RC" 2
run -- --threshold 80; eq "--threshold only, no --path exit" "$RC" 2
run -- --path ''; eq "--path '' exit" "$RC" 2
case $ERR in *usage:*) ok "usage on stderr" ;; *) bad "usage on stderr" "$ERR" ;; esac
eq "bad args: df not called" "$([ -e "$TD/df.args" ] && echo called || echo no)" no
run -- --help; eq "--help exit" "$RC" 0

# the path and the default threshold reach both tools
run STUB_DF_OUT="$LIVE" -- --path "$P"
eq "path to mountpoint" "$(cat "$TD/mountpoint.args")" "-q -- /srv/data"
eq "path to df" "$(cat "$TD/df.args")" "-B1K --output=size,avail,pcent -- /srv/data"
case $OUT in *"threshold 80%"*) ok "default threshold 80" ;; *) bad "default threshold 80" "$OUT" ;; esac

# path with a space
run STUB_DF_OUT="$LIVE" -- --path "/mnt/a b"
eq "space path: exit" "$RC" 0
eq "space path to mountpoint" "$(cat "$TD/mountpoint.args")" "-q -- /mnt/a b"
eq "space path to df" "$(cat "$TD/df.args")" "-B1K --output=size,avail,pcent -- /mnt/a b"
eq "space path: one df call" "$(wc -l < "$TD/df.args")" 1

# not mounted
run STUB_MOUNT_RC=1 STUB_DF_OUT="$LIVE" -- --path "$P"
eq "unmounted: exit" "$RC" 2
case $OUT in *"data-space: /srv/data is not a mount point, or the unit's user cannot reach it (volume not mounted?)") ok "unmounted: message" ;; *) bad "unmounted: message" "$OUT" ;; esac
eq "unmounted: df never called" "$([ -e "$TD/df.args" ] && echo called || echo no)" no

# same filesystem as the parent, stat failure, P=/
run STUB_STAT_SELF=7 STUB_STAT_PARENT=7 STUB_DF_OUT="$LIVE" -- --path "$P"
eq "same device: exit" "$RC" 2
eq "same device: message" "$OUT" "data-space: /srv/data is on the same filesystem as its parent (volume not mounted, or a bind mount)"
eq "same device: df never called" "$([ -e "$TD/df.args" ] && echo called || echo no)" no
run STUB_STAT_RC=1 STUB_DF_OUT="$LIVE" -- --path "$P"
eq "stat failure: exit" "$RC" 2
case $OUT in *"stat probe failed"*) ok "stat failure: message" ;; *) bad "stat failure: message" "$OUT" ;; esac
eq "stat failure: df never called" "$([ -e "$TD/df.args" ] && echo called || echo no)" no
run STUB_STAT_SELF=7 STUB_STAT_PARENT=7 STUB_DF_OUT="$LIVE" -- --path /
eq "P=/ same device: exit" "$RC" 0
eq "P=/: stat not called" "$([ -e "$TD/stat.args" ] && echo called || echo no)" no
run STUB_DF_OUT="$LIVE" -- --path "$P"
eq "stat args" "$(cat "$TD/stat.args")" "-c %d -- /srv/data
-c %d -- /srv/data/.."

# KiB scale: the live numbers in KiB give the same percent
run STUB_DF_OUT="$(dfout 51290592 48157232 2%)" -- --path "$P"
eq "KiB live: exit" "$RC" 0
case $OUT in *"6.1% used"*) ok "KiB live: 6.1% used" ;; *) bad "KiB live: 6.1% used" "$OUT" ;; esac
# large, 15 digits (the most accepted): 50.0 % used
num "large T50" 200000000000000 100000000000000 50% 50 1 "50.0% used"
num "large T51" 200000000000000 100000000000000 50% 51 0 "50.0% used"
run STUB_DF_OUT="$(dfout 200000000000000 100000000000000 50%)" -- --path "$P" --threshold 50
case $OUT in *": OVER") ok "large T50: OVER" ;; *) bad "large T50: OVER" "$OUT" ;; esac
run STUB_DF_OUT="$(dfout 200000000000000 100000000000000 50%)" -- --path "$P" --threshold 51
case $OUT in *": ok") ok "large T51: ok" ;; *) bad "large T51: ok" "$OUT" ;; esac
# 16 digits is refused, not wrapped
run STUB_DF_OUT="$(dfout 2000000000000000 1000000000000000 50%)" -- --path "$P" --threshold 50
eq "16 digits: exit 2" "$RC" 2
case $OUT in *"number too large"*) ok "16 digits: message" ;; *) bad "16 digits: message" "$OUT" ;; esac

# df probe failures
run STUB_DF_RC=1 STUB_DF_OUT="$LIVE" -- --path "$P";                eq "df rc 1: exit" "$RC" 2
case $OUT in *"df probe failed"*) ok "df rc 1: message" ;; *) bad "df rc 1: message" "$OUT" ;; esac
run STUB_DF_OUT='garbage here now\nmore junk\n' -- --path "$P";       eq "df garbage: exit" "$RC" 2
case $OUT in *"df probe failed"*) ok "df garbage: message" ;; *) bad "df garbage: message" "$OUT" ;; esac
run STUB_DF_OUT="$(dfout 0 0 0%)" -- --path "$P";                    eq "size 0: exit" "$RC" 2
run STUB_DF_OUT='     1B-blocks        Avail Use%%\n' -- --path "$P";  eq "header only: exit" "$RC" 2
run STUB_DF_OUT="" -- --path "$P";                                   eq "df empty: exit" "$RC" 2
run STUB_DF_OUT="$(dfout 1000 2000 0%)" -- --path "$P";              eq "avail > size: exit" "$RC" 2

# one real run, no stubs
if PATH=$REALPATH mountpoint -q / 2>/dev/null; then
  OUT=$(PATH=$REALPATH "$SCRIPT" --path / --threshold 100 2>"$TD/err"); RC=$?
  case $RC in 0|1) ok "real run: exit $RC" ;; *) bad "real run: exit" "rc=$RC $OUT" ;; esac
  check "real run: line format" "got: $OUT" grep -Eq '^data-space: / [0-9]+\.[0-9]% used \(size-avail over size, reserved blocks counted as used; df Use% [0-9]+%\), threshold 100%: (ok|OVER)$' <<<"$OUT"
else
  skip "real run" "mountpoint -q / does not succeed here"
fi

# units
export PATH=$REALPATH
if command -v systemd-analyze >/dev/null 2>&1; then
  V="$TD/verify"; mkdir -p "$V"
  INST=srv-data  # systemd-escape --path /srv/data
  # verify wants ExecStart to exist: point it at an executable that does.
  sed 's#^ExecStart=/usr/local/sbin/data-space#ExecStart=/bin/true#' "$SVC" > "$V/data-space@.service"
  cp "$V/data-space@.service" "$V/data-space@${INST}.service"
  cp "$TMR" "$V/data-space@.timer"
  cp "$TMR" "$V/data-space@${INST}.timer"
  for u in "data-space@${INST}.service" "data-space@${INST}.timer"; do
    vout=$(systemd-analyze verify "$V/$u" 2>&1)
    if printf '%s\n' "$vout" | grep -Eqi 'error|failed'; then
      bad "verify $u" "$(printf '%s' "$vout" | head -n 3 | tr '\n' '|')"
    else
      ok "verify $u prints no error or failed line"
    fi
  done
else
  skip "systemd-analyze verify" "systemd-analyze not installed"
fi
# SC2016: the single quotes are meant, systemd expands the variable.
# shellcheck disable=SC2016
check "service ExecStart exact" "line differs" grep -qxF \
  'ExecStart=/usr/local/sbin/data-space --path %f --threshold ${DATA_SPACE_THRESHOLD}' "$SVC"
check "service default threshold 80" "missing" grep -qxF 'Environment=DATA_SPACE_THRESHOLD=80' "$SVC"
check "service ProtectHome=read-only" "missing" grep -qxF 'ProtectHome=read-only' "$SVC"
check "service DynamicUser=yes" "missing" grep -qxF 'DynamicUser=yes' "$SVC"
check "service has no OnFailure" "present" nogrep '^OnFailure' "$SVC"
check "service has no [Install]" "present" nogrep '^\[Install\]' "$SVC"
check "service has no ReadWritePaths" "present" nogrep '^ReadWritePaths' "$SVC"
check "timer OnBootSec=10min" "missing" grep -qxF 'OnBootSec=10min' "$TMR"
check "timer OnUnitActiveSec=5min" "missing" grep -qxF 'OnUnitActiveSec=5min' "$TMR"
check "timer no OnCalendar" "present" nogrep '^OnCalendar' "$TMR"
check "timer no Persistent" "present" nogrep '^Persistent' "$TMR"
check "timer WantedBy=timers.target" "missing" grep -qxF 'WantedBy=timers.target' "$TMR"

# modes and shellcheck
check "script is executable" "not executable" test -x "$SCRIPT"
if command -v shellcheck >/dev/null 2>&1; then
  check "shellcheck script" "findings" shellcheck "$SCRIPT"
  check "shellcheck test" "findings" shellcheck "$HERE/test-data-space.sh"
else
  skip "shellcheck" "not installed"
fi

echo "$pass passed, $failn failed, $skipn skipped"
[ "$failn" -eq 0 ]
