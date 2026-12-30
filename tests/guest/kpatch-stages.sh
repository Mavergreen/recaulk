#!/bin/sh
# platform: host-agnostic -- runs on the Linux runner that hosts the guest; tests/kpatch-stages-test.sh runs it with a stand-in ssh
#   usage: sh tests/guest/kpatch-stages.sh LOGS
#          Runs tests/guest/kpatch-boot.sh's stages in the 10.9 guest "ssh mavericks" reaches, restarting it between them,
#          and keeps each stage's output in LOGS/STAGE.log. A stage that fails does not stop the rest, since each says
#          something by itself; the exit is 1 if any failed. A guest that does not come back ends the run, and so does a
#          guest that restarted by itself during a stage, which is what a panic looks like from here.
#          The guest's ~/kpatch-dir names the workspace; its first step (release.yml, on-mavericks-kpatch-boot) writes that.
# spec: docs/kernel-patch-library.md "Tests"
set -eu
L="${1:?usage: kpatch-stages.sh LOGS}"
mkdir -p "$L"
fail=0
tries="${KPATCH_RESTART_TRIES:-60}"; pause="${KPATCH_RESTART_PAUSE:-5}"
# platform: 10.9's kern.bootsessionuuid is new at each boot; kern.boottime also moves when the clock is set
session() { timeout 20 ssh -o ConnectTimeout=5 mavericks 'sysctl -n kern.bootsessionuuid' 2>/dev/null; }
die() { echo "::error::$*"; collect; exit 1; }
# spec: docs/kernel-patch-library.md "Tests" -- what the guest itself kept, panic reports included; a guest that cannot answer leaves what there is
collect() {
  # shellcheck disable=SC2016
  timeout 60 ssh -o ConnectTimeout=5 mavericks 'sysctl kern.bootargs hw.ncpu; kextstat -l | grep -v com.apple
    for f in /Library/Logs/DiagnosticReports/Kernel*.panic; do [ ! -f "$f" ] || { echo "== $f"; sudo -n cat "$f"; }; done
    echo "== kext and probe lines of system.log"; sudo -n grep -i -e kext -e recaulk /var/log/system.log | tail -400' \
    > "$L/guest.log" 2>&1 || echo "kpatch-stages: the guest did not give all its logs (see guest.log)"
}
stage() {
  s="$(session)" && [ -n "$s" ] || die "the guest does not answer before $1"
  echo "::group::$1"
  rc=0
  # shellcheck disable=SC2016
  timeout 600 ssh -o ConnectTimeout=10 mavericks "cd \"\$(cat ~/kpatch-dir)\" && RECAULK_KEXT_LOAD=1 RECAULK_BUILD=\"\$PWD/mm-build\" sh tests/guest/kpatch-boot.sh $1" \
    > "$L/$1.log" 2>&1 < /dev/null || rc=$?
  cat "$L/$1.log"
  echo "::endgroup::"
  if [ "$rc" = 0 ]; then echo "ok $1"; else echo "::error::$1 failed (exit $rc)"; fail=1; fi
  now="$(session)" || now=
  if [ -z "$now" ]; then
    # spec: docs/kernel-patch-library.md "Tests" -- a guest that panicked is down for a while: wait for it, so that its panic report is kept
    wait_for_other "$s" || die "the guest stopped answering during $1"
    now=again
  fi
  [ "$now" = "$s" ] || die "the guest restarted by itself during $1: a panic? (guest.log has its report)"
}
wait_for_other() { # wait_for_other SESSION: 0 once the guest answers from another boot
  i=0
  while [ "$i" -lt "$tries" ]; do
    i=$((i + 1)); sleep "$pause"
    n="$(session)" || n=
    if [ -n "$n" ] && [ "$n" != "$1" ]; then return 0; fi
  done
  return 1
}
restart() {
  s="$(session)" && [ -n "$s" ] || die "the guest does not answer before a restart"
  # platform: the connection drops as the guest goes down, so ssh's exit says nothing
  timeout 60 ssh mavericks 'sudo -n shutdown -r now' < /dev/null || :
  wait_for_other "$s" || die "the guest did not come back from a restart"
}
stage arm;         restart
stage boot
stage newer
stage cpus1-arm;   restart
stage cpus1
stage missing-arm; restart
stage missing
collect
[ "$fail" = 0 ] && echo "kpatch-stages OK"
exit "$fail"
