#!/bin/sh
# platform: host-agnostic -- the Linux runner of the on-mavericks job, after its mavericks-vm step, whose guest is still up; ssh, timeout
# spec: electron/tests/probes/selection.py FRESH -- runs the probes' selection as a user this makes in the guest
#   usage: runner-fresh-user.sh PROBES INPUTS     (both relative to GITHUB_WORKSPACE, which the guest has at the same path)
#          Makes the user (guest-fresh-user.sh), restarts the guest, waits until it is logged in to Aqua, and runs guest-lanes.sh there;
#          its status is this one's. When any step before that fails it runs nothing, says "fresh-user: INCOMPLETE" and why, and exits 1:
#          it never falls back to the guest's own user. The tests replace FRESH_BOOT, FRESH_LOGIN and FRESH_EVERY, in seconds
set -u
[ $# -eq 2 ] || { echo "usage: runner-fresh-user.sh PROBES INPUTS" >&2; exit 2; }
probes=$1 inputs=$2
ws="${GITHUB_WORKSPACE:?}"
incomplete() {
  echo "electron judge: fresh-user: INCOMPLETE $*"
  echo "electron judge: INCOMPLETE"
  exit 1
}
# spec: https://github.com/Mavergreen/mavericks-vm README.md -- the action leaves an ssh configuration whose host is mavericks
guest() { ssh -F "$HOME/.ssh/config" -n mavericks "$@"; }
# platform: a guest that is going down may take a connection and never answer (UNVERIFIED), and ssh has no limit for that
ask() { timeout 25 ssh -F "$HOME/.ssh/config" -n mavericks "$@"; }
# spec: electron/tests/probes/test_fresh_user.py -- until_or SECONDS COMMAND...: whether COMMAND held within SECONDS
until_or() {
  end=$(($(date +%s) + $1))
  shift
  until "$@"; do
    [ "$(date +%s)" -lt "$end" ] || return 1
    sleep "${FRESH_EVERY:-5}"
  done
}
status=0
guest "cd $ws && RECAULK_ELECTRON_PROBES=true sh $probes/guest-fresh-user.sh make $inputs/guest-aqua.sh" || status=$?
[ "$status" = 0 ] || incomplete "guest-fresh-user.sh exited $status"

booted="$(ask 'sysctl -n kern.boottime')" && [ -n "$booted" ] || incomplete "the guest does not say when it booted"
ask 'sudo /usr/local/sbin/guest-macosx-shutdown -r' || :
# platform: the guest going down still answers for a moment, as mavericks-vm's aqua.sh found, so only another boot time is a restart
again() { now="$(ask 'sysctl -n kern.boottime' 2>/dev/null)" && [ -n "$now" ] && [ "$now" != "$booted" ]; }
until_or "${FRESH_BOOT:-600}" again || incomplete "the guest did not come back from its restart"
said=
logged_in() { said="$(ask '/usr/local/bin/guest-macosx-aqua --check' 2>&1)"; }
until_or "${FRESH_LOGIN:-240}" logged_in || incomplete "no Aqua session: $said"
echo "electron runner-fresh-user: the guest restarted, and is logged in: $said"
guest "cd $ws && RECAULK_ELECTRON_PROBES=true RECAULK_FRESH_LANE=true sh $probes/guest-lanes.sh $inputs"
