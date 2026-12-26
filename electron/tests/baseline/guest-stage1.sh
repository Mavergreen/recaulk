#!/bin/sh
# platform: macOS-only -- the disposable 10.9.5 CI guest; POSIX sh and /usr/bin/python 2.7
# spec: electron/tests/probes/verify.py judge_stage1 -- records how the Electron host behaves, traced from outside it
#   usage: guest-stage1.sh LANE STATE
#          STATE is what guest-baseline.sh prepare wrote. guest-run.sh calls this with the network filtered, when
#          probes/suites selects one of these LANEs:
#            stage1-before  5 complete traced passes of the unmodified host in at most 8 attempts, each printed raw; the
#                           lanes that vary among them; the unit programs; and suite 14-downloads alone up to 20 times,
#                           until it crashes
#            stage1-final   the unit programs; those 5 passes; 5 of the refactored host, none retried; 5 of it with
#                           RECAULK_ENGINE_DEFER=1; and how both differ from the unmodified host's
#          No part stops the others. Each prints ELECTRON-PROBE {"mode": "stage1", "part": ...} lines, and at the end the
#          traces of the attempts that were not complete are printed raw too, if there is room. Exits 0 only when
#          judge_stage1 passes those lines. The parts share STAGE1_BUDGET seconds (3990): one that does not fit is
#          cut short or not run, and says so. STAGE1_DOWNLOADS replaces the 20, and STAGE1_WORK is where the
#          traces go (default: a directory this makes and removes).
set -u
say() { echo "electron guest-stage1: $*"; }
HERE="$(cd "$(dirname "$0")" && pwd)"
[ $# -eq 2 ] || { say "usage: guest-stage1.sh LANE STATE"; exit 1; }
lane=$1 state=$2
case "$lane" in stage1-before|stage1-final) ;; *) say "no lane $lane"; exit 1 ;; esac
AQUA="${GUEST_AQUA:-/usr/local/bin/guest-macosx-aqua}"
MARKER="${GUEST_MARKER:-/usr/local/sbin/guest-macosx-shutdown}"
PYTHON="${PYTHON:-/usr/bin/python}"
BUDGET="${STAGE1_BUDGET:-3990}"
# spec: electron/tests/probes/test_guest_stage1.py -- the same two keys as guest-baseline.sh's
[ -x "$MARKER" ] || { say "no $MARKER: not a disposable mavericks-vm guest, so nothing was changed"; exit 1; }
[ "${RECAULK_ELECTRON_PROBES:-}" = true ] || { say "RECAULK_ELECTRON_PROBES is not true: no probes run asked for this, so nothing was changed"; exit 1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/guest-stage1.XXXXXX")" || { say "mktemp failed"; exit 1; }
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
W="${STAGE1_WORK:-$D/work}"
mkdir -p "$W"
export RAW_LEDGER="$W/raw"
began="$(date +%s)"

# spec: electron/tests/probes/test_guest_stage1.py -- least SECONDS: that many, or what is left of the budget if that is less
least() {
  left=$((BUDGET - ($(date +%s) - began)))
  [ "$left" -gt 0 ] || left=0
  if [ "$1" -lt "$left" ]; then echo "$1"; else echo "$left"; fi
}
stage1() { "$PYTHON" "$HERE/stage1.py" "$@"; }
baseline() { sh "$HERE/guest-baseline.sh" "$@" || say "guest-baseline.sh exited $?"; }

# spec: tests/electron/baseline.md -- a pass takes 120 s and one that crashed took 90, so one that takes 300 hangs
passes() {
  set_=$1 count=$2 attempts=$3 host=$4 root=$5 seconds=$6
  shift 6
  BASELINE_WATCHDOG="${STAGE1_WATCHDOG:-300}" BASELINE_BUDGET="$(least "$seconds")" \
    baseline passes "$state" "$set_" "$count" "$attempts" "$host" "$root" "$W/$set_" "$@"
}
before() { passes before 5 8 "$HERE/electron-webkit-host" "$HERE/upstream" 2400; }

compared() {
  "$PYTHON" "$HERE/bound.py" "$(least 300)" "$PYTHON" "$HERE/stage1.py" "$@" ||
    say "stage1.py $1 exited $?"
}

# spec: electron/tests/unit/run-unit.sh -- one at a time, so that one that hangs costs only itself. Each with its seconds: what
#       its own alarms allow it (window_race has eleven cases of 30 s), twice for all but host and engine-wk, since
#       run-unit.sh runs them both ways, and 5 s more
UNITS='download_race:265 window_race:685 main_process:125 engine:265 engine-wk:265 host:65 store_identifier:25'
units() {
  for unit in $UNITS; do
    name="${unit%:*}" status=0
    "$AQUA" "$PYTHON" "$HERE/bound.py" "$(least "${unit#*:}")" sh "$HERE/../unit/run-unit.sh" "$HERE/../unit" "$name" \
      > "$D/unit" 2>&1 || status=$?
    cat "$D/unit"
    verdict="$(sed -n "s/^UNIT $name //p" "$D/unit" | tail -n 1)"
    stage1 part part=unit name="$name" status="${verdict:-NOTRUN run-unit.sh gave no verdict and exited $status}"
  done
}

# spec: electron/tests/baseline/stage1.py raw -- what crashed or was cut short is worth less than a complete pass, so it goes
#       last
leftovers() {
  for directory in "$W"/*/[0-9]*; do
    [ -d "$directory" ] || continue
    number="${directory##*/}"
    set_="${directory%/*}"
    if [ "${set_##*/}" = downloads ]; then
      [ -s "$directory/crash.txt" ] || [ -s "$directory/error.txt" ] || continue
    else
      ! grep -qx "$number" "$set_/complete" || continue
    fi
    compared raw "$RAW_LEDGER" "${set_##*/}-$number" "$directory"
  done
}

run() {
  stage1 part part=lane lane="$lane"
  if [ "$lane" = stage1-before ]; then
    before
    compared varying "$W/before"
    units
    BASELINE_WATCHDOG="${STAGE1_WATCHDOG:-120}" BASELINE_BUDGET="$(least 1200)" \
      baseline downloads "$state" "${STAGE1_DOWNLOADS:-20}" "$HERE/electron-webkit-host" "$HERE/upstream" "$W/downloads"
  else
    units
    before
    compared varying "$W/before"
    for set_ in after deferred; do
      if [ "$set_" = after ]; then
        passes after 5 5 "$HERE/electron-runtime-host" "$HERE/refactored" 1500
      else
        passes deferred 5 5 "$HERE/electron-runtime-host" "$HERE/refactored" 1500 RECAULK_ENGINE_DEFER=1
      fi
    done
    compared compare after "$W/before" "$W/after" "$HERE/check/expected/varying-lanes.txt"
    # spec: electron/tests/probes/verify.py judge_stage1 -- recorded, not judged: moving events by a turn reorders them
    compared compare deferred "$W/before" "$W/deferred" "$HERE/check/expected/varying-lanes.txt"
    compared details after "$W/before" "$W/after"
    compared details deferred "$W/before" "$W/deferred"
  fi
  leftovers
  stage1 expect "$RAW_LEDGER"
  stage1 part part=end seconds:=$(($(date +%s) - began))
}

# spec: electron/tests/probes/verify.py judge_stage1 -- judged here as well, so that the job fails without anyone reading its log
run 2>&1 | tee "$D/log"
stage1 verdict "$D/log"
