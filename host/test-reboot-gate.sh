#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Joe Fernandez
#
# Offline test of reboot-gate, reboot-gate-health and their units (beside
# this file). Touches no real /etc, /var or systemd: stub systemctl, loginctl,
# logger, curl, uname, uptime and sync sit first on PATH in a temp bin dir; the
# scripts are pointed at temp paths through REBOOT_REQUIRED, STATE_DIR,
# CGROUP_FS, BOOT_ID_FILE, BUSY_UNITS, LOCKS, PROC_LOCKS, WAIT_MAX, POLL, TUNNEL_READY_URL,
# PORTS, SERVICES and HTTP_EXPECT. Every stub appends its argv to $LOG. The lock
# cases use a REAL fcntl lock held by a python3 child, read through the real
# /proc/locks. Prints "ok    name", "FAIL  name: why" or "skip  name: why" per
# case and a count. Exit 0 only if nothing failed.
#
#   ./test-reboot-gate.sh
#
# Stub switches (environment of one run):
#   STUB_SESSIONS=N        loginctl list-sessions prints N sessions (default 0)
#   STUB_LOGINCTL_FAIL=1   loginctl exits 1
#   STUB_APT_STATE=S       state of apt-daily-upgrade.service (default inactive)
#   STUB_APT_CLEAR_AFTER=N the state shows for the first N is-active calls on
#                          the apt units, then inactive (default: always)
#   STUB_APT_LINES1=1      is-active on the apt units prints one line only
#   STUB_APT_FIRST=S       state of apt-daily.service (default inactive)
#   STUB_SHOW_FAIL=1       `systemctl show` exits 1
#   STUB_FAILED_RC=N       `systemctl --failed` exits N (default 0)
#   $UDIR/<unit>           what `systemctl show` prints for that unit (three
#                          Key=value lines); absent means not-found
#   STUB_REBOOT_RC=N       `systemctl reboot` exits N (default 0)
#   STUB_SVC_DOWN="a b"    these units are inactive for is-active (health)
#   STUB_FAILED_UNITS="a"  `systemctl --failed` lists these units
#   STUB_HTTP_8000=C, STUB_HTTP_8001=C  http code curl prints (default 200)
#   STUB_READY_FAIL=1      curl on /ready fails (default answers
#                          readyConnections 4)
# SC2015: `test && ok || bad` is used throughout; ok and bad only echo and
# count, so the bad branch cannot run after a passing test.
# shellcheck disable=SC2015
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 1
REBOOT="$HERE/reboot-gate"
HEALTH="$HERE/reboot-gate-health"
SVC="$HERE/reboot-gate.service"
HSVC="$HERE/reboot-gate-health.service"
TMR="$HERE/reboot-gate.timer"

pass=0; failn=0; skipn=0
ok()   { pass=$((pass + 1)); echo "ok    $1"; }
bad()  { failn=$((failn + 1)); echo "FAIL  $1: $2"; }
skip() { skipn=$((skipn + 1)); echo "skip  $1: $2"; }
# check NAME WHY CMD...: ok if CMD succeeds
check() { local n="$1" w="$2"; shift 2; if "$@" >/dev/null 2>&1; then ok "$n"; else bad "$n" "$w"; fi; }

T=$(mktemp -d) || exit 1
trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
BIN="$T/bin"; LOG="$T/calls.log"; mkdir -p "$BIN"
export LOG
UDIR="$T/units"; export UDIR

cat > "$BIN/systemctl" <<'STUB'
#!/bin/bash
echo "systemctl $*" >> "$LOG"
case "$1" in
  is-active)
    shift
    if [ "$1" = apt-daily.service ]; then
      c=$(cat "$LOG.apt" 2>/dev/null || echo 0); c=$((c + 1)); echo "$c" > "$LOG.apt"
      st="${STUB_APT_STATE:-inactive}"
      if [ -n "${STUB_APT_CLEAR_AFTER:-}" ] && [ "$c" -gt "$STUB_APT_CLEAR_AFTER" ]; then st=inactive; fi
      echo "${STUB_APT_FIRST:-inactive}"
      [ "${STUB_APT_LINES1:-}" = 1 ] || echo "$st"
      exit 3
    fi
    for d in ${STUB_SVC_DOWN:-}; do [ "$d" = "$1" ] && { echo inactive; exit 3; }; done
    echo active ;;
  --failed)
    for u in ${STUB_FAILED_UNITS:-}; do echo "$u loaded failed failed stub unit"; done
    exit "${STUB_FAILED_RC:-0}" ;;
  show)
    [ "${STUB_SHOW_FAIL:-}" = 1 ] && exit 1
    for last; do :; done
    if [ -f "$UDIR/$last" ]; then cat "$UDIR/$last"; else printf 'LoadState=not-found\nActiveState=inactive\nControlGroup=\n'; fi ;;
  reboot) exit "${STUB_REBOOT_RC:-0}" ;;
esac
exit 0
STUB
cat > "$BIN/loginctl" <<'STUB'
#!/bin/bash
echo "loginctl $*" >> "$LOG"
[ "${STUB_LOGINCTL_FAIL:-}" = 1 ] && exit 1
i=0
while [ "$i" -lt "${STUB_SESSIONS:-0}" ]; do
  i=$((i + 1)); echo "$i 1000 alice seat0 -"
done
exit 0
STUB
cat > "$BIN/logger" <<'STUB'
#!/bin/bash
echo "logger $*" >> "$LOG"
STUB
cat > "$BIN/curl" <<'STUB'
#!/bin/bash
echo "curl $*" >> "$LOG"
case "$*" in
  *"/ready"*)
    [ "${STUB_READY_FAIL:-}" = 1 ] && exit 22
    echo '{"status":200,"readyConnections":4}' ;;
  *":8000/"*) printf '%s' "${STUB_HTTP_8000:-200}" ;;
  *":8001/"*) printf '%s' "${STUB_HTTP_8001:-200}" ;;
  *) printf '000' ;;
esac
exit 0
STUB
cat > "$BIN/uname" <<'STUB'
#!/bin/bash
echo "uname $*" >> "$LOG"
echo "6.8.0-100-generic"
STUB
cat > "$BIN/uptime" <<'STUB'
#!/bin/bash
echo "uptime $*" >> "$LOG"
echo "2026-11-29 07:35:00"
STUB
cat > "$BIN/sync" <<'STUB'
#!/bin/bash
echo "sync $*" >> "$LOG"
STUB
chmod +x "$BIN"/*
export PATH="$BIN:$PATH"

# fresh: new empty dirs and defaults for one case
fresh() {
  rm -rf "$T/state" "$T/cg" "$T/units" "$T/rr"*; : > "$LOG"; rm -f "$LOG.apt"
  mkdir -p "$T/cg" "$UDIR"
  echo "boot-aaaa" > "$T/boot_id"
  : > "$T/proc_locks"
  unset STUB_SESSIONS STUB_LOGINCTL_FAIL STUB_APT_STATE STUB_APT_CLEAR_AFTER STUB_APT_LINES1 STUB_APT_FIRST STUB_SHOW_FAIL STUB_FAILED_RC \
        STUB_REBOOT_RC STUB_SVC_DOWN STUB_FAILED_UNITS STUB_HTTP_8000 \
        STUB_HTTP_8001 STUB_READY_FAIL
  export REBOOT_REQUIRED="$T/rr" STATE_DIR="$T/state" CGROUP_FS="$T/cg" BOOT_ID_FILE="$T/boot_id"
  unset BUSY_UNITS
  export LOCKS="$T/nolock" PROC_LOCKS="$T/proc_locks" WAIT_MAX=0 POLL=0
  unset STALE_DAYS
}
need() { echo "libgnutls30 linux-image-6.8.0-100" > "$T/rr.pkgs"; : > "$T/rr"; }

# runr [ARGS]: run reboot-gate; OUT and RC
runr() { OUT=$(bash "$REBOOT" "$@" 2>&1); RC=$?; }
nreboot() { grep -c '^systemctl reboot' "$LOG"; }

# --- reboot-gate ------------------------------------------------------
fresh; runr
[ "$RC" -eq 0 ] && [ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"no reboot required"* ]] \
  && ok "reboot: no flag -> exit 0, no reboot" || bad "reboot: no flag" "rc=$RC out=$OUT"

fresh; need; runr
[ "$RC" -eq 0 ] && [ "$(nreboot)" -eq 1 ] && grep -q '^kernel_before=6.8.0-100-generic$' "$STATE_DIR/pending" \
  && grep -q '^pkgs=libgnutls30' "$STATE_DIR/pending" && grep -q '^requested=' "$STATE_DIR/pending" \
  && grep -q '^age_days=0$' "$STATE_DIR/pending" \
  && ok "reboot: all clear -> one reboot, pending written" || bad "reboot: all clear" "rc=$RC reboots=$(nreboot) out=$OUT"
grep -q '^logger -t reboot-gate -p daemon.info' "$LOG" && ok "reboot: logs through logger" || bad "reboot: logger" "no logger call"

fresh; need; STUB_SESSIONS=1 runr
[ "$RC" -eq 0 ] && [ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"1-login-session(s)"* ]] && [[ "$OUT" == *"DEFERRED"* ]] \
  && [ ! -e "$STATE_DIR/pending" ] \
  && ok "reboot: a session -> deferred, exit 0, no pending" || bad "reboot: a session" "rc=$RC out=$OUT"

fresh; need; touch -d '8 days ago' "$T/rr"; STUB_SESSIONS=2 runr
[ "$RC" -eq 1 ] && [ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"2-login-session(s)"* ]] && [[ "$OUT" == *"WARNING: reboot deferred 8 days"* ]] \
  && ok "reboot: session + flag 8 days old -> exit 1, warning" || bad "reboot: stale deferral" "rc=$RC out=$OUT"

fresh; need; touch -d '3 days ago' "$T/rr"; STUB_SESSIONS=1 runr
[ "$RC" -eq 0 ] && [[ "$OUT" != *WARNING* ]] \
  && ok "reboot: session + flag 3 days old -> exit 0, no warning" || bad "reboot: young deferral" "rc=$RC out=$OUT"

fresh; need; STUB_LOGINCTL_FAIL=1 runr
[ "$RC" -eq 0 ] && [ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"probe-error:sessions"* ]] \
  && ok "reboot: loginctl failing -> probe-error:sessions, no reboot" || bad "reboot: loginctl fail" "rc=$RC out=$OUT"

fresh; need; WAIT_MAX=30 STUB_APT_STATE=activating STUB_APT_CLEAR_AFTER=2 runr
[ "$RC" -eq 0 ] && [ "$(nreboot)" -eq 1 ] && [[ "$OUT" == *"waiting"* ]] && [[ "$OUT" == *"apt-unit:apt-daily-upgrade-activating"* ]] \
  && ok "reboot: apt-daily-upgrade activating twice, then clear -> waited, rebooted" || bad "reboot: apt wait" "rc=$RC reboots=$(nreboot) out=$OUT"

fresh; need; STUB_APT_STATE=active runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"apt-unit:apt-daily-upgrade-active"* ]] \
  && ok "reboot: apt unit active -> blocker, no reboot" || bad "reboot: apt active" "out=$OUT"

fresh; need; STUB_APT_LINES1=1 runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"probe-error:apt-units"* ]] \
  && ok "reboot: is-active printing 1 line -> probe-error:apt-units" || bad "reboot: apt 1 line" "out=$OUT"

# a real fcntl lock, held by a python child, read through the real /proc/locks
fresh; need
LK="$T/lockfile"; : > "$LK"
python3 -c 'import fcntl,sys,time; f=open(sys.argv[1],"r+"); fcntl.lockf(f, fcntl.LOCK_EX); print("held", flush=True); time.sleep(float(sys.argv[2]))' "$LK" 4 > "$T/holder.out" &
HOLDER=$!
for _ in $(seq 1 50); do grep -q held "$T/holder.out" 2>/dev/null && break; sleep 0.1; done
LOCKS="$LK $T/nolock" PROC_LOCKS=/proc/locks runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"lock:$LK"* ]] && [[ "$OUT" != *"lock:$T/nolock"* ]] \
  && ok "reboot: real fcntl lock held -> lock: blocker, no reboot" || bad "reboot: real lock" "reboots=$(nreboot) out=$OUT"
LOCKS="$LK" PROC_LOCKS=/proc/locks runr --dry-run
[[ "$OUT" == *"HELD"* ]] && [[ "$OUT" == *"would defer: lock:$LK"* ]] \
  && ok "reboot: dry-run shows the held lock" || bad "reboot: dry-run lock" "out=$OUT"
kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null
LOCKS="$LK" PROC_LOCKS=/proc/locks runr
[ "$(nreboot)" -eq 1 ] && [[ "$OUT" != *"lock:"* ]] \
  && ok "reboot: after the holder exits -> no lock blocker, reboot" || bad "reboot: lock released" "reboots=$(nreboot) out=$OUT"

# waiter lines ("->") and the leading "N:" in a synthetic /proc/locks
fresh; need
LK="$T/lockfile2"; : > "$LK"
key=$(printf '%02x:%02x:%s' "$(stat -c %Hd "$LK")" "$(stat -c %Ld "$LK")" "$(stat -c %i "$LK")")
printf '1: POSIX  ADVISORY  WRITE 99 00:00:1 0 EOF\n2: -> POSIX  ADVISORY  WRITE 100 %s 0 EOF\n' "$key" > "$T/proc_locks"
LOCKS="$LK" runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"lock:$LK"* ]] \
  && ok "reboot: waiter line (->) matches" || bad "reboot: waiter line" "out=$OUT"
printf '1: POSIX  ADVISORY  WRITE 99 00:00:1 0 EOF\n' > "$T/proc_locks"
LOCKS="$LK" runr
[ "$(nreboot)" -eq 1 ] && ok "reboot: unrelated lock line -> no blocker" || bad "reboot: unrelated lock" "out=$OUT"

fresh; need; PROC_LOCKS="$T/does-not-exist" runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"probe-error:locks"* ]] \
  && ok "reboot: PROC_LOCKS unreadable -> probe-error:locks" || bad "reboot: proc locks" "out=$OUT"

# BUSY_UNITS: the cgroup comes from `systemctl show` (stub: files in $UDIR)
# setunit UNIT LOAD ACTIVE CGROUP; cgp CGROUP N writes N pids to its cgroup.procs
setunit() { printf 'LoadState=%s\nActiveState=%s\nControlGroup=%s\n' "$2" "$3" "$4" > "$UDIR/$1"; }
cgp() { local i; mkdir -p "$T/cg$1"; : > "$T/cg$1/cgroup.procs"; for ((i = 1; i <= $2; i++)); do echo "$i" >> "$T/cg$1/cgroup.procs"; done; }

fresh; need; export BUSY_UNITS="app.service"; setunit app.service loaded active /system.slice/app.service; cgp /system.slice/app.service 2; runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"busy:app.service(2 procs)"* ]] \
  && ok "reboot: BUSY_UNITS, 2 procs -> blocker" || bad "reboot: busy 2" "out=$OUT"

fresh; need; export BUSY_UNITS="app.service"; setunit app.service loaded active /system.slice/app.service; cgp /system.slice/app.service 1; runr
[ "$(nreboot)" -eq 1 ] && ok "reboot: BUSY_UNITS, 1 proc (idle) -> reboot" || bad "reboot: busy idle" "out=$OUT"

# the instance name is assembled so the source holds no name-at-name.suffix string
INST="worker@1"; INST="$INST.service"
fresh; need; export BUSY_UNITS="$INST"
setunit "$INST" loaded active "/system.slice/system-worker.slice/$INST"
cgp "/system.slice/system-worker.slice/$INST" 3; runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"busy:$INST(3 procs)"* ]] \
  && ok "reboot: template instance, cgroup from systemctl show -> blocker" || bad "reboot: busy instance" "out=$OUT"

fresh; need; export BUSY_UNITS="app.service"; setunit app.service loaded active /system.slice/app.service
cgp /system.slice/app.service 0; cgp /system.slice/app.service/job1 1; cgp /system.slice/app.service/job2 1; runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"busy:app.service(2 procs)"* ]] \
  && ok "reboot: empty top-level cgroup.procs, 2 procs in child cgroups -> blocker (2 procs)" || bad "reboot: busy children" "out=$OUT"

fresh; need; export BUSY_UNITS="app.service"; setunit app.service loaded active /system.slice/app.service
cgp /system.slice/app.service 0; runr
[ "$(nreboot)" -eq 1 ] && ok "reboot: empty cgroup.procs, no children -> no block" || bad "reboot: busy empty" "out=$OUT"

fresh; need; export BUSY_UNITS="app.service"; setunit app.service loaded inactive ""; runr
[ "$(nreboot)" -eq 1 ] && ok "reboot: inactive unit, empty ControlGroup -> no block" || bad "reboot: busy inactive" "out=$OUT"

fresh; need; export BUSY_UNITS="app.service"; setunit app.service loaded failed ""; runr
[ "$(nreboot)" -eq 1 ] && ok "reboot: failed unit, empty ControlGroup -> no block" || bad "reboot: busy failed" "out=$OUT"

fresh; need; export BUSY_UNITS="app.service"; setunit app.service loaded active ""; runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"probe-error:busy-unit:app.service"* ]] \
  && ok "reboot: active unit with empty ControlGroup -> probe-error" || bad "reboot: busy active no cg" "out=$OUT"

fresh; need; export BUSY_UNITS="app.service"; setunit app.service loaded active /system.slice/app.service; runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"probe-error:busy-unit:app.service"* ]] \
  && ok "reboot: ControlGroup directory missing -> probe-error" || bad "reboot: busy no dir" "out=$OUT"

fresh; need; export BUSY_UNITS="nosuch.service"; runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"probe-error:busy-unit:nosuch.service"* ]] \
  && ok "reboot: unit not-found -> probe-error:busy-unit:<unit>, no reboot" || bad "reboot: busy not-found" "out=$OUT"

fresh; need; export BUSY_UNITS="app"; setunit app loaded inactive ""; runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"probe-error:busy-unit"* ]] && [[ "$OUT" != *"probe-error:busy-unit:"* ]] \
  && ok "reboot: suffixless unit name -> probe-error:busy-unit, no reboot" || bad "reboot: busy suffixless" "out=$OUT"

fresh; need; export BUSY_UNITS="app.service"; setunit app.service loaded active /system.slice/app.service; cgp /system.slice/app.service 1; STUB_SHOW_FAIL=1 runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"probe-error:busy-unit:app.service"* ]] \
  && ok "reboot: systemctl show failing -> probe-error, no reboot" || bad "reboot: busy show fail" "out=$OUT"

fresh; need; setunit app.service loaded active /system.slice/app.service; cgp /system.slice/app.service 2; runr
[ "$(nreboot)" -eq 1 ] && ok "reboot: BUSY_UNITS empty, 2-proc cgroup present -> reboot (not probed)" || bad "reboot: busy empty list" "out=$OUT"

fresh; need; export BUSY_UNITS="app.service web.service"
setunit app.service loaded active /system.slice/app.service; setunit web.service loaded active /system.slice/web.service
cgp /system.slice/app.service 1; cgp /system.slice/web.service 3; runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"busy:web.service(3 procs)"* ]] && [[ "$OUT" != *"busy:app.service"* ]] \
  && ok "reboot: two units, second busy -> blocker names the second" || bad "reboot: busy second" "out=$OUT"

fresh; need; export BUSY_UNITS="app.service"; setunit app.service loaded active /system.slice/app.service
cgp /system.slice/app.service 2; chmod 000 "$T/cg/system.slice/app.service/cgroup.procs"; runr
if [ "$(id -u)" -eq 0 ]; then
  skip "reboot: cgroup.procs unreadable" "running as root, chmod 000 does not stop reads"
else
  [ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"probe-error:busy-unit:app.service"* ]] \
    && ok "reboot: cgroup.procs unreadable -> probe-error:busy-unit:<unit>, no reboot" || bad "reboot: busy unreadable" "out=$OUT"
fi

for badname in '../x' 'a/b' '..' '.' 'a b/c'; do
  fresh; need; export BUSY_UNITS="$badname"; runr
  [ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"probe-error:busy-unit"* ]] \
    && ok "reboot: invalid BUSY_UNITS name '$badname' -> probe-error:busy-unit, no reboot" || bad "reboot: busy invalid $badname" "out=$OUT"
done

fresh; need; export BUSY_UNITS="app.service"; setunit app.service loaded active /system.slice/app.service; cgp /system.slice/app.service 2; runr --dry-run
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"probe busy unit app.service: 2 proc(s)"* ]] && [[ "$OUT" == *"would defer: busy:app.service(2 procs)"* ]] \
  && ok "reboot: --dry-run shows the busy-unit note" || bad "reboot: dry-run busy" "out=$OUT"

fresh; need; runr --dry-run
[[ "$OUT" == *"probe busy units: none configured"* ]] \
  && ok "reboot: --dry-run with BUSY_UNITS empty says none configured" || bad "reboot: dry-run busy none" "out=$OUT"

# apt-daily.service itself (the first is-active line)
fresh; need; STUB_APT_FIRST=active runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"apt-unit:apt-daily-active"* ]] \
  && ok "reboot: apt-daily.service active -> blocker, no reboot" || bad "reboot: apt-daily active" "out=$OUT"

# a lock line with another device but the same inode still blocks (inode-only match)
fresh; need
LK="$T/lockfile3"; : > "$LK"
printf '1: POSIX  ADVISORY  WRITE 99 99:99:%s 0 EOF\n' "$(stat -c %i "$LK")" > "$T/proc_locks"
LOCKS="$LK" runr
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"lock:$LK"* ]] \
  && ok "reboot: /proc/locks line with a different device, same inode -> blocker" || bad "reboot: inode-only" "out=$OUT"

# a tool missing rather than failing: loginctl absent from PATH
fresh; need
BIN2="$T/bin2"; rm -rf "$BIN2"; mkdir -p "$BIN2"
for f in "$BIN"/*; do [ "$(basename "$f")" = loginctl ] || ln -s "$f" "$BIN2/"; done
for tool in bash grep awk sed stat date tr mkdir mv rm cat head sleep find wc dirname; do
  rp=$(command -v "$tool" 2>/dev/null) && [ ! -e "$BIN2/$tool" ] && ln -s "$rp" "$BIN2/$tool"
done
OUT=$(PATH="$BIN2" "$BIN2/bash" "$REBOOT" 2>&1); RC=$?
[ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"probe-error:sessions"* ]] \
  && ok "reboot: loginctl missing from PATH -> probe-error:sessions, no reboot" || bad "reboot: loginctl missing" "rc=$RC out=$OUT"

# first-seen: the age counts from the first sighting, not the flag's mtime
fresh; need; touch -d '8 days ago' "$T/rr"; STUB_SESSIONS=1 runr
[ "$RC" -eq 1 ] && [ -f "$STATE_DIR/first-seen" ] && grep -qx 'boot_id=boot-aaaa' "$STATE_DIR/first-seen" \
  && grep -q '^seen=[0-9][0-9]*$' "$STATE_DIR/first-seen" \
  && ok "reboot: flag 8 days old, blocked -> first-seen written, exit 1" || bad "reboot: first-seen written" "rc=$RC out=$OUT"
touch "$T/rr"; STUB_SESSIONS=1 runr
[ "$RC" -eq 1 ] && [[ "$OUT" == *"WARNING: reboot deferred 8 days"* ]] \
  && ok "reboot: flag rewritten to now, still WARNING (age did not reset)" || bad "reboot: age reset" "rc=$RC out=$OUT"

printf 'boot_id=boot-other\nseen=%s\n' "$(date +%s)" > "$STATE_DIR/first-seen"
touch -d '9 days ago' "$T/rr"; STUB_SESSIONS=1 runr
[ "$RC" -eq 1 ] && grep -qx 'boot_id=boot-aaaa' "$STATE_DIR/first-seen" && [[ "$OUT" == *"WARNING: reboot deferred 9 days"* ]] \
  && ok "reboot: first-seen from another boot is replaced" || bad "reboot: other boot" "rc=$RC out=$OUT $(cat "$STATE_DIR/first-seen")"

printf 'boot_id=boot-aaaa\nseen=junk\n' > "$STATE_DIR/first-seen"
STUB_SESSIONS=1 runr
grep -q '^seen=[0-9][0-9]*$' "$STATE_DIR/first-seen" && ok "reboot: first-seen with a non-numeric seen is rewritten" || bad "reboot: junk seen" "$(cat "$STATE_DIR/first-seen")"

rm -f "$T/rr"; runr
[ "$RC" -eq 0 ] && [ ! -e "$STATE_DIR/first-seen" ] && ok "reboot: no flag -> first-seen removed" || bad "reboot: first-seen removal" "rc=$RC"

fresh; need; touch -d '8 days ago' "$T/rr"; STUB_SESSIONS=1 runr --dry-run
[ "$RC" -eq 0 ] && [ ! -e "$STATE_DIR" ] && [[ "$OUT" == *"counted from flag mtime"* ]] && [[ "$OUT" == *"(8d)"* ]] \
  && ok "reboot: --dry-run writes no first-seen, says where the age comes from" || bad "reboot: dry-run first-seen" "rc=$RC out=$OUT"
mkdir -p "$STATE_DIR"; printf 'boot_id=boot-aaaa\nseen=%s\n' "$(( $(date +%s) - 3 * 86400 ))" > "$STATE_DIR/first-seen"
STUB_SESSIONS=1 runr --dry-run
[[ "$OUT" == *"counted from first-seen"* ]] && [[ "$OUT" == *"(3d)"* ]] \
  && ok "reboot: --dry-run uses a matching first-seen" || bad "reboot: dry-run uses first-seen" "out=$OUT"

# STALE_DAYS boundary, from first-seen
fresh; need; mkdir -p "$STATE_DIR"
printf 'boot_id=boot-aaaa\nseen=%s\n' "$(( $(date +%s) - 7 * 86400 ))" > "$STATE_DIR/first-seen"; STUB_SESSIONS=1 runr
[ "$RC" -eq 1 ] && [[ "$OUT" == *"WARNING"* ]] && ok "reboot: first seen exactly 7 days ago -> exit 1" || bad "reboot: boundary 7" "rc=$RC out=$OUT"
printf 'boot_id=boot-aaaa\nseen=%s\n' "$(( $(date +%s) - 6 * 86400 ))" > "$STATE_DIR/first-seen"; STUB_SESSIONS=1 runr
[ "$RC" -eq 0 ] && [[ "$OUT" != *WARNING* ]] && ok "reboot: first seen 6 days ago -> exit 0" || bad "reboot: boundary 6" "rc=$RC out=$OUT"

# unreadable boot id and unwritable state fail closed
fresh; need; BOOT_ID_FILE="$T/nope" runr
[ "$RC" -eq 1 ] && [ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"FAIL: cannot read the boot id"* ]] \
  && ok "reboot: boot id unreadable -> FAIL, exit 1, no reboot" || bad "reboot: boot id" "rc=$RC out=$OUT"
fresh; need; : > "$T/notadir"; STATE_DIR="$T/notadir/sub" runr
[ "$RC" -eq 1 ] && [ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"FAIL: cannot create"* ]] \
  && ok "reboot: STATE_DIR not creatable -> FAIL, exit 1, no reboot" || bad "reboot: state dir" "rc=$RC out=$OUT"

# stale pending
fresh; need; mkdir -p "$STATE_DIR"; echo requested=x > "$STATE_DIR/pending"; STUB_SESSIONS=1 runr --dry-run
[ -e "$STATE_DIR/pending" ] && ok "reboot: --dry-run leaves a stale pending alone" || bad "reboot: dry-run pending" "removed"
STUB_SESSIONS=1 runr
[ ! -e "$STATE_DIR/pending" ] && [[ "$OUT" == *"never consumed"* ]] \
  && ok "reboot: real run removes a stale pending and says so" || bad "reboot: stale pending" "out=$OUT"

# numeric variables
for v in WAIT_MAX POLL STALE_DAYS; do
  fresh; need; export "$v=abc"; runr
  [ "$RC" -eq 2 ] && [ "$(nreboot)" -eq 0 ] && ok "reboot: $v=abc -> exit 2" || bad "reboot: $v=abc" "rc=$RC out=$OUT"
  runr --dry-run
  [ "$RC" -eq 2 ] && ok "reboot: $v=abc --dry-run -> exit 2" || bad "reboot: $v=abc dry" "rc=$RC out=$OUT"
done

fresh; need; STUB_REBOOT_RC=1 runr
[ "$RC" -eq 1 ] && [[ "$OUT" == *"FAIL: systemctl reboot"* ]] && [ ! -e "$STATE_DIR/pending" ] \
  && ok "reboot: systemctl reboot failing -> exit 1, pending removed" || bad "reboot: reboot rc" "rc=$RC out=$OUT"

fresh; need; runr --dry-run
[ "$RC" -eq 0 ] && [ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"would reboot"* ]] && [ ! -e "$STATE_DIR" ] \
  && [[ "$OUT" == *"probe sessions: 0"* ]] \
  && ok "reboot: --dry-run all clear -> would reboot, no reboot, no STATE_DIR" || bad "reboot: dry-run clear" "rc=$RC out=$OUT"

fresh; need
t0=$SECONDS; POLL=30 WAIT_MAX=600 STUB_SESSIONS=1 runr --dry-run; el=$((SECONDS - t0))
[ "$RC" -eq 0 ] && [ "$(nreboot)" -eq 0 ] && [[ "$OUT" == *"would defer: 1-login-session(s)"* ]] && [ "$el" -lt 5 ] && [ ! -e "$STATE_DIR" ] \
  && ok "reboot: --dry-run blocked -> would defer, exit 0, no sleep (${el}s)" || bad "reboot: dry-run blocked" "rc=$RC el=$el out=$OUT"
! grep -q '^logger' "$LOG" && ok "reboot: --dry-run does not call logger" || bad "reboot: dry-run logger" "logger called"

fresh; STUB_SESSIONS=1 runr --dry-run
[ "$RC" -eq 0 ] && [[ "$OUT" == *"no reboot required"* ]] && [[ "$OUT" != *"would"* ]] \
  && ok "reboot: --dry-run with no flag -> nothing to do" || bad "reboot: dry-run no flag" "out=$OUT"

fresh; runr --bogus
[ "$RC" -eq 2 ] && ok "reboot: unknown option -> exit 2" || bad "reboot: usage" "rc=$RC"

# --- reboot-gate-health --------------------------------------------------
runh() { OUT=$(bash "$HEALTH" 2>&1); RC=$?; }
hfresh() {
  fresh
  export WAIT_MAX=2 POLL=1
  unset SERVICES PORTS TUNNEL_READY_URL HTTP_EXPECT
}
lb() { sed -n "s/^$1=//p" "$STATE_DIR/last-boot"; }

hfresh; mkdir -p "$STATE_DIR"
printf 'requested=2026-11-29T07:30:01+00:00\nkernel_before=6.8.0-90-generic\npkgs=x\nage_days=1\n' > "$STATE_DIR/pending"
SERVICES="app web tunnel" PORTS="8000 8001" TUNNEL_READY_URL=http://127.0.0.1:20241/ready runh
[ "$RC" -eq 0 ] && [ "$(lb result)" = ok ] && [ "$(lb trigger)" = timer ] && [ "$(lb kernel_before)" = 6.8.0-90-generic ] \
  && [ "$(lb requested)" = 2026-11-29T07:30:01+00:00 ] && [ "$(lb kernel)" = 6.8.0-100-generic ] \
  && [ "$(lb http)" = "8000:200 8001:200" ] && [ "$(lb ready)" = 4 ] && [ "$(lb failed_units)" = none ] \
  && [ "$(lb services)" = "app:active web:active tunnel:active" ] \
  && [ ! -e "$STATE_DIR/pending" ] \
  && ok "health: all good, pending present -> ok, trigger=timer, kernel_before carried, pending removed" \
  || bad "health: all good" "rc=$RC out=$OUT last-boot=$(cat "$STATE_DIR/last-boot" 2>/dev/null)"
[ "$(stat -c %a "$STATE_DIR/last-boot")" = 644 ] && ok "health: last-boot mode 644" || bad "health: mode" "$(stat -c %a "$STATE_DIR/last-boot")"
grep -q '^boot=2026-11-29T07:35:00' "$STATE_DIR/last-boot" && ok "health: boot= from uptime -s" || bad "health: boot" "$(cat "$STATE_DIR/last-boot")"

hfresh; runh
[ "$RC" -eq 0 ] && [ "$(lb trigger)" = other ] && [ -z "$(lb kernel_before)" ] && [ -z "$(lb requested)" ] && [ "$(lb result)" = ok ] \
  && ok "health: no pending -> trigger=other, empty kernel_before" || bad "health: no pending" "rc=$RC out=$OUT"

hfresh; runh
[ "$RC" -eq 0 ] && [ "$(lb result)" = ok ] && [ "$(lb ready)" = skipped ] && [ -z "$(lb services)" ] && [ -z "$(lb http)" ] \
  && ! grep -q '^curl' "$LOG" \
  && ok "health: nothing configured -> ok, ready=skipped, empty services and http, no curl" || bad "health: nothing configured" "rc=$RC last-boot=$(cat "$STATE_DIR/last-boot" 2>/dev/null)"

hfresh; STUB_FAILED_UNITS="foo.service bar.service" runh
[ "$RC" -eq 1 ] && [ "$(lb result)" = fail ] && [ "$(lb failed_units)" = "foo.service bar.service" ] \
  && ok "health: nothing configured + failed units -> fail, names recorded" || bad "health: failed units" "rc=$RC fu=$(lb failed_units)"

hfresh; STUB_FAILED_RC=1 runh
[ "$RC" -eq 1 ] && [ "$(lb result)" = fail ] && [ "$(lb failed_units)" = probe-error ] \
  && ok "health: systemctl --failed exiting non-zero -> fail, failed_units=probe-error" || bad "health: failed probe" "rc=$RC fu=$(lb failed_units)"

for v in WAIT_MAX POLL; do
  hfresh; t0=$SECONDS; export "$v=abc"; PORTS=8000 STUB_HTTP_8000=500 runh; el=$((SECONDS - t0))
  [ "$RC" -eq 1 ] && [ "$(lb result)" = fail ] && [[ "$OUT" == *"FAIL: $v"* ]] && [ "$el" -lt 5 ] \
    && ok "health: $v=abc -> fail, last-boot written, returns promptly (${el}s)" || bad "health: $v=abc" "rc=$RC el=$el out=$OUT"
done

hfresh; SERVICES="app web" runh
[ "$RC" -eq 0 ] && [ "$(lb services)" = "app:active web:active" ] && [ -z "$(lb http)" ] && [ "$(lb ready)" = skipped ] \
  && ok "health: SERVICES set, all active -> ok with the services string" || bad "health: services ok" "rc=$RC svc=$(lb services)"

hfresh; SERVICES="app web tunnel" STUB_SVC_DOWN="tunnel" runh
[ "$RC" -eq 1 ] && [ "$(lb result)" = fail ] && [[ "$(lb services)" == *"tunnel:inactive"* ]] \
  && ok "health: service inactive -> fail, state recorded" || bad "health: service down" "rc=$RC svc=$(lb services)"

hfresh; PORTS="8000 8001" runh
[ "$RC" -eq 0 ] && [ "$(lb http)" = "8000:200 8001:200" ] && [ "$(lb ready)" = skipped ] \
  && ok "health: PORTS, default expect 200, stubs answer 200 -> ok" || bad "health: ports ok" "rc=$RC http=$(lb http)"

hfresh; t0=$SECONDS; PORTS="8000 8001" STUB_HTTP_8000=500 runh; el=$((SECONDS - t0))
[ "$RC" -eq 1 ] && [ "$(lb result)" = fail ] && [ "$(lb http)" = "8000:500 8001:200" ] && [ "$el" -ge 2 ] \
  && ok "health: port answering 500 -> fail, exit 1 after WAIT_MAX (${el}s)" || bad "health: 500" "rc=$RC el=$el"

hfresh; PORTS="8000 8001" HTTP_EXPECT=403 STUB_HTTP_8000=403 STUB_HTTP_8001=403 runh
[ "$RC" -eq 0 ] && [ "$(lb http)" = "8000:403 8001:403" ] \
  && ok "health: HTTP_EXPECT=403, stubs answer 403 -> ok" || bad "health: expect 403" "rc=$RC http=$(lb http)"

hfresh; PORTS="8000" HTTP_EXPECT=403 runh
[ "$RC" -eq 1 ] && [ "$(lb result)" = fail ] \
  && ok "health: HTTP_EXPECT=403, port answers 200 -> fail" || bad "health: expect 403 mismatch" "rc=$RC"

for badexp in abc 20 2000 "40 3"; do
  hfresh; PORTS="8000" HTTP_EXPECT="$badexp" runh
  [ "$RC" -eq 1 ] && [ "$(lb result)" = fail ] && [ -n "$(lb checked)" ] && [[ "$OUT" == *"FAIL: HTTP_EXPECT"* ]] \
    && ok "health: HTTP_EXPECT='$badexp' -> fail closed, last-boot still written" || bad "health: bad HTTP_EXPECT '$badexp'" "rc=$RC out=$OUT"
done
hfresh; HTTP_EXPECT=abc runh
[ "$RC" -eq 1 ] && [ -n "$(lb checked)" ] && [ "$(lb result)" = fail ] \
  && ok "health: HTTP_EXPECT=abc with no ports still fails (every run)" || bad "health: bad expect, no ports" "rc=$RC"

hfresh; TUNNEL_READY_URL=http://127.0.0.1:20241/ready runh
[ "$RC" -eq 0 ] && [ "$(lb ready)" = 4 ] && [ "$(lb result)" = ok ] \
  && ok "health: TUNNEL_READY_URL set and ready -> ready=4, ok" || bad "health: ready ok" "rc=$RC ready=$(lb ready)"

hfresh; TUNNEL_READY_URL=http://127.0.0.1:20241/ready STUB_READY_FAIL=1 runh
[ "$RC" -eq 1 ] && [ "$(lb result)" = fail ] && [ "$(lb ready)" = 0 ] \
  && ok "health: TUNNEL_READY_URL set, never answers -> fail, ready=0" || bad "health: ready fail" "rc=$RC ready=$(lb ready)"

hfresh; PORTS="8000" STUB_HTTP_8000=500 runh
[ -n "$(lb checked)" ] && [ -n "$(lb waited_s)" ] && ok "health: fail still writes last-boot" || bad "health: fail record" "missing"

# --- units and sources ---------------------------------------------------
nogrep() { ! grep -q -- "$1" "$2"; }
check "scripts are executable" "not executable" test -x "$REBOOT" -a -x "$HEALTH"
check "bash -n reboot-gate" "syntax" bash -n "$REBOOT"
check "bash -n reboot-gate-health" "syntax" bash -n "$HEALTH"
if command -v shellcheck >/dev/null 2>&1; then
  check "shellcheck reboot-gate" "findings" shellcheck "$REBOOT"
  check "shellcheck reboot-gate-health" "findings" shellcheck "$HEALTH"
  check "shellcheck test" "findings" shellcheck "$HERE/test-reboot-gate.sh"
else
  skip "shellcheck" "not installed"
fi
if command -v systemd-analyze >/dev/null 2>&1; then
  V="$T/verify"; mkdir -p "$V"
  # verify wants ExecStart to exist: point it at an executable that does.
  sed 's#^ExecStart=/usr/local/sbin/reboot-gate$#ExecStart=/bin/true#' "$SVC" > "$V/reboot-gate.service"
  sed 's#^ExecStart=/usr/local/sbin/reboot-gate-health$#ExecStart=/bin/true#' "$HSVC" > "$V/reboot-gate-health.service"
  cp "$TMR" "$V/reboot-gate.timer"
  for u in reboot-gate.service reboot-gate-health.service reboot-gate.timer; do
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
for u in "$SVC" "$HSVC" "$TMR"; do
  check "$(basename "$u") has no OnFailure=" "present" nogrep '^OnFailure=' "$u"
done
check "service ExecStart exact" "line differs" grep -qxF 'ExecStart=/usr/local/sbin/reboot-gate' "$SVC"
check "health service ExecStart exact" "line differs" grep -qxF 'ExecStart=/usr/local/sbin/reboot-gate-health' "$HSVC"
check "timer OnCalendar" "missing" grep -qxF 'OnCalendar=*-*-* 07:30:00 UTC' "$TMR"
echo
echo "$pass passed, $failn failed, $skipn skipped"
[ "$failn" -eq 0 ]
