#!/bin/sh
# platform: macOS-only -- the disposable 10.9.5 CI guest: it installs packages, swaps the default keychain and
#           removes the test app's data from the home directory; POSIX sh and /usr/bin/python 2.7
# spec: electron/tests/probes/verify.py judge_baseline -- runs the upstream suites five times, one line per run
#   usage: guest-baseline.sh prepare INPUTS STATE
#          guest-baseline.sh webkit1-suites STATE (the test host, WebKit1, once)
#          guest-baseline.sh run STATE
#          guest-baseline.sh passes STATE SET COUNT ATTEMPTS HOST ROOT OUT [NAME=VALUE...]
#          guest-baseline.sh downloads STATE COUNT HOST ROOT OUT
#          guest-run.sh calls prepare before it filters the network and run while the filter holds. prepare
#          installs ca-certs, openssl35 and node24 from the three pkgs in INPUTS
#          (build/fetch-electron-probe-inputs.sh), checks the installed node and records "ok", or why not, in STATE.
#          run first tests the trace library (trace_hooks.py). If that fails it prints
#          ELECTRON-PROBE {"mode": "trace-hooks", "status": "failed", ...}, which fails the job, and goes on. Then
#          five times: assembles the test bundle (assemble.sh), makes a fresh default keychain, runs the
#          bundle in the Aqua session under a deadline, judges its report (check/check-suite.sh) and prints
#          ELECTRON-PROBE {"mode": "baseline", "run": N, ...}, then the report itself. No run follows one that
#          passed its deadline, nor starts unless its deadline fits in the budget; each is reported incomplete.
#          passes and downloads are guest-stage1.sh's. passes runs the suites as run does, with HOST and with ROOT's
#          runtime/js and tests/app, traced, with each NAME=VALUE in the app's environment, until COUNT passes are
#          complete or ATTEMPTS were made. A pass is complete when its report and its trace are. Each prints an
#          ELECTRON-PROBE {"mode": "stage1", "part": "pass", "set": SET, "attempt": N, ...} line, and one that is
#          complete its raw trace; OUT/N keeps its trace and checks.json, and OUT/complete lists the complete ones. If
#          the trace library failed its test there is no pass. A pass that crashed prints crash.txt and the system's
#          crash report. downloads runs suite 14-downloads alone up to COUNT times and stops at the first crash. It is
#          traced, for the crash's backtrace, unless the trace library failed its test, and prints a line of part
#          "downloads" for each run. In both, a run past its deadline does not stop the next.
#          All always exit 0: the verdict is verify.py's, on the job's log. GUEST_AQUA, GUEST_MARKER, PYTHON and
#          BASELINE_NODE replace the guest's paths, BASELINE_WATCHDOG the seconds each run may take (900),
#          BASELINE_CRASH_WAIT those to wait for a crash report (15), RAW_LEDGER the file that counts what raw traces
#          were printed (OUT/raw),
#          BASELINE_STEP_WATCHDOG the seconds each security, trace_hooks.py, assemble.sh and check-suite.sh call may
#          take (300; for trace_hooks.py, overrunning is failing; any other
#          that overruns is stopped, its run is incomplete and no run follows) and BASELINE_BUDGET the seconds all
#          of them may take (4500). Without RECAULK_ELECTRON_PROBES=true in the
#          environment, which release.yml sets for a probes dispatch, neither changes anything.
set -u
say() { echo "electron guest-baseline: $*"; }
HERE="$(cd "$(dirname "$0")" && pwd)"
usage() { say "usage: guest-baseline.sh prepare INPUTS STATE | run STATE | webkit1-suites STATE | passes ... | downloads ... (see its head)"; exit 0; }
host= root= out=
case "$#:${1:-}" in
  3:prepare) phase=prepare state=$3; INPUTS="$(cd "$2" 2>/dev/null && pwd)" || usage ;;
  2:webkit1-suites) phase=run state=$2 host="$HERE/electron-test-host" root="$HERE/refactored" mode=webkit1-suites numbers=1 ;;
  2:run) mode=baseline numbers="1 2 3 4 5" phase=run state=$2 host="$HERE/electron-webkit-host" root="$HERE/upstream" ;;
  6:downloads) phase=downloads state=$2 set=downloads count=$3 attempts=$3 host=$4 root=$5 out=$6
               shift 6; set -- API_TEST_SUITES=14-downloads ;;
  [89]:passes|1[0-9]:passes) phase=passes state=$2 set=$3 count=$4 attempts=$5 host=$6 root=$7 out=$8; shift 8 ;;
  *) usage ;;
esac
# spec: electron/tests/probes/test_guest_stage1.py -- passes and downloads left only what goes in the app's environment
extra="$*"
[ "$phase" != prepare ] && [ "$phase" != run ] || extra=
[ "${mode:-}" != webkit1-suites ] || extra=RECAULK_ENGINE=webkit1
AQUA="${GUEST_AQUA:-/usr/local/bin/guest-macosx-aqua}"
MARKER="${GUEST_MARKER:-/usr/local/sbin/guest-macosx-shutdown}"
PYTHON="${PYTHON:-/usr/bin/python}"
NODE="${BASELINE_NODE:-/usr/local/mavergreen/node24/bin/node}"
WATCHDOG="${BASELINE_WATCHDOG:-900}"
STEP="${BASELINE_STEP_WATCHDOG:-300}"
# spec: .github/workflows/release.yml on-mavericks -- 75 minutes of the probes dispatch's 120, which leaves the rest
#       for the job's own steps (about 10 minutes) and the probes
BUDGET="${BASELINE_BUDGET:-4500}"
# spec: electron/tests/probes/test_guest_baseline.py -- only a mavericks-vm guest has the marker, and nothing below is safe on a machine someone keeps
[ -x "$MARKER" ] || { say "no $MARKER: not a disposable mavericks-vm guest, so nothing was changed"; exit 0; }
# spec: electron/tests/probes/test_guest_baseline.py -- the second key: the marker alone would let any guest run this
[ "${RECAULK_ELECTRON_PROBES:-}" = true ] || { say "RECAULK_ELECTRON_PROBES is not true: no probes run asked for this, so nothing was changed"; exit 0; }
: "${HOME:?}"
if [ "$phase" = prepare ]; then
  refuse() { echo "$1" > "$state"; say "$1"; exit 0; }
  # platform: node24's preinstall refuses without openssl35 and ca-certs, and its bin/node loads openssl35's dylibs
  for pkg in ca-certs openssl35 nodejs; do
    set -- "$INPUTS/$pkg"-*.pkg
    [ -f "$1" ] || refuse "no $pkg pkg in the inputs"
    sudo -n installer -pkg "$1" -target / || refuse "the $pkg install failed"
  done
  . "$HERE/pins"
  got="$(shasum -a 256 < "$NODE" 2>/dev/null)"
  [ "${got%% *}" = "$NODE24_NODE_SHA256" ] || refuse "the installed node is not the pinned one"
  # platform: a product's pkg may leave a launchd agent for its updater (which, if any, is UNVERIFIED), and one that
  #           ran during the suites would change the guest under them: they are listed for the log, not unloaded
  agents="$("$AQUA" launchctl list 2>/dev/null | grep -i mavergreen)" || agents=
  if [ -n "$agents" ]; then
    printf '%s\n' "$agents" | sed 's/^/electron guest-baseline: launchd after prepare: /'
  else
    say "launchd after prepare: no agent whose label names mavergreen"
  fi
  echo ok > "$state"
  exit 0
fi

D="$(mktemp -d "${TMPDIR:-/tmp}/guest-baseline.XXXXXX")" || { say "mktemp failed"; exit 0; }
keychain=
swapped=
old_keychain=
bounded() { "$PYTHON" "$HERE/bound.py" "$STEP" "$@"; }
# spec: electron/tests/probes/test_guest_baseline.py -- the default is put back only once the run asked for it to
#       change (just before default-keychain -s, which may change it part-way); a keychain create-keychain may
#       have begun is deleted whether or not it finished
drop_keychain() {
  [ -n "$keychain" ] || return 0
  [ -z "$swapped" ] || bounded "$AQUA" security default-keychain -s "$old_keychain" ||
    say "could not restore the default keychain $old_keychain"
  bounded "$AQUA" security delete-keychain "$keychain" || say "could not delete $keychain"
  keychain= swapped=
}
trap 'drop_keychain; rm -rf "${D:?}"; exit 0' EXIT
trap 'exit 0' HUP INT TERM

incomplete() {
  if [ "$phase" = run ]; then
    printf 'ELECTRON-PROBE {"mode": "%s", "run": %s, "status": "incomplete", "reason": "%s"}\n' "$mode" "$1" "$2"
    return
  fi
  number=$1 reason=$2
  shift 2
  part="$phase"
  [ "$phase" != passes ] || part=pass
  "$PYTHON" "$HERE/stage1.py" part part="$part" set="$set" attempt:="$number" status=incomplete reason="$reason" "$@"
}
prepared="$(cat "$state" 2>/dev/null)"
if [ "$prepared" != ok ]; then
  if [ "$phase" = run ]; then
    for n in $numbers; do incomplete "$n" "${prepared:-the baseline was not prepared}"; done
  else
    incomplete 0 "${prepared:-the baseline was not prepared}"
  fi
  exit 0
fi

began="$(date +%s)"
# spec: electron/tests/probes/test_guest_baseline.py -- phase run traces nothing, so it runs whether or not the trace library
#       works. verify.py lists no mode trace-hooks, so this line fails the job; hooks_failed is for what is traced. The
#       library is tested once for each STATE, by whichever phase comes first
hooks_failed=
# WebKit1 runs once with a read-only preparation file from another user.
hooks="$state.hooks"
[ "${mode:-}" != webkit1-suites ] || hooks="$D/hooks"
if [ ! -f "$hooks" ]; then
  status=0
  bounded "$PYTHON" "$HERE/trace_hooks.py" "$HERE" 2>&1 || status=$?
  echo "$status" > "$hooks"
  [ "$status" = 0 ] ||
    printf 'ELECTRON-PROBE {"mode": "trace-hooks", "status": "failed", "reason": "trace_hooks.py exited %s"}\n' "$status"
fi
[ "$(cat "$hooks" 2>/dev/null)" = 0 ] || hooks_failed=1
if [ "$phase" = passes ] && [ -n "$hooks_failed" ]; then
  incomplete 0 "the trace hooks failed their test"
  exit 0
fi

# spec: tests/electron/baseline.md "Guest effects and prerequisites" -- what one run leaves that the next would
#       read: the app's data under either of its names (package.json's and the bundle's), WebKit's stores and the
#       default store's cookies, which are in the jar every unsandboxed app shares. What the app may write under
#       the Darwin user temporary and cache directories is left in place; whether it writes there is UNVERIFIED
id=dev.electron-webkit.apitest
forget() {
  for dir in "Application Support/api-test" "Application Support/APITest" "WebKit/$id" "Caches/$id" \
             "Saved Application State/$id.savedState" "Cookies/$id.binarycookies" Cookies/Cookies.binarycookies; do
    rm -rf "$HOME/Library/${dir:?}"
  done
  "$AQUA" defaults delete "$id" >/dev/null 2>&1 || :
}

# spec: electron/tests/probes/test_guest_baseline.py -- the bundle gets its own process group, so a run past its
#       deadline is stopped with its Node and their children
cat > "$D/run.py" <<'PY'
import os
import signal
import subprocess
import sys
import time

run, app, limit = sys.argv[1], sys.argv[2], float(sys.argv[3])
# spec: tests/electron/baseline.md "Replay in an authorized guest" -- API_TEST_SUITES and API_TEST_QUIET unset
env = {"HOME": os.environ["HOME"], "USER": os.environ.get("USER", ""), "LOGNAME": os.environ.get("LOGNAME", ""),
       "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "en_US.UTF-8", "TMPDIR": os.path.join(run, "tmp")}
if sys.argv[4]:
    env.update(RECAULK_TRACE_DIR=sys.argv[4], DYLD_INSERT_LIBRARIES=sys.argv[5])
env.update(pair.split("=", 1) for pair in sys.argv[6:])


def stop(child):
    try:
        os.killpg(child.pid, signal.SIGKILL)
    except OSError:
        pass


with open(os.path.join(run, "stdout"), "w") as out, open(os.path.join(run, "stderr"), "w") as err:
    began = time.time()
    child = subprocess.Popen([app], stdout=out, stderr=err, env=env, cwd=run, preexec_fn=os.setsid)
    while child.poll() is None and time.time() - began < limit:
        time.sleep(0.2)
    status = "timeout" if child.poll() is None else str(child.returncode if child.returncode >= 0
                                                        else 128 - child.returncode)
    stop(child)
    child.wait()
with open(os.path.join(run, "status"), "w") as record:
    record.write("%s %d\n" % (status, round(time.time() - began)))
PY

# spec: tests/electron/check-suite.sh -- run after it has accepted the report, whose layout this relies on
cat > "$D/report.py" <<'PY'
import io
import json
import re
import sys

identity, log, suites, status, seconds, whole = sys.argv[1:7]
ids = {"teardown": "teardown"}
with io.open(suites, encoding="utf-8") as inventory:
    for row in inventory.read().split("\n"):
        if row:
            suite, name = row.split("\t")
            ids[name] = suite
reserved = re.compile(r"^\s*(?:-- |PASS\b|FAIL\b|\d+ FAILED:|\d+/\d+ checks passed|={5,})")
with io.open(log, encoding="utf-8", newline="") as report:
    lines = report.read().split("\n")
i = lines.index("===================== API TEST SUITE =====================") + 1
checks, suite = {}, None
while i < len(lines) and not lines[i].startswith("====="):
    line = lines[i]
    i += 1
    header = re.match(r"^-- (.+)  \(\d+/\d+\)$", line)
    if header:
        suite = ids[header.group(1)]
        continue
    row = re.match(r"^   (PASS|FAIL)  (.+)$", line)
    if not row:
        continue
    label, bracket, detail = row.group(2).partition("  [")
    if bracket:
        while i < len(lines) and not reserved.match(lines[i]):
            if lines[i] == "" and reserved.match(lines[i + 1] if i + 1 < len(lines) else ""):
                break
            detail += "\n" + lines[i]
            i += 1
        detail = detail[:-1]
    checks["%s\t%s" % (suite, label)] = {"value": row.group(1), "detail": detail}
if whole:
    with open(whole, "w") as kept:
        kept.write(json.dumps(checks, sort_keys=True))
# a job log line holds all of a run's checks, so each detail is cut short
for check in checks.values():
    check["detail"] = check["detail"][:200]
sys.stdout.write("ELECTRON-PROBE %s\n" % json.dumps(
    dict(json.loads(identity), status="ok", exit=int(status), seconds=int(seconds), checks=checks), sort_keys=True))
PY

# spec: electron/tests/probes/test_guest_baseline.py -- what the Darwin user directories hold for the app before each
#       run is logged, so that anything one run leaves to the next is seen
list_darwin_dirs() {
  for kind in DARWIN_USER_CACHE_DIR DARWIN_USER_TEMP_DIR; do
    base="$("$AQUA" getconf "$kind" 2>/dev/null)" || base=
    if [ -n "$base" ]; then
      ls -laR "${base%/}/$id" 2>&1
    else
      echo "no $kind"
    fi
  done | sed "s/^/$prefix before: /"
}

# spec: electron/tests/probes/test_guest_stage1.py -- the system's report on a crash of the bundle since the run began, which
#       names every thread. Whether ReportCrash writes one in the guest is UNVERIFIED; crash.txt does not need it
crash_reports() {
  tries=0
  while :; do
    find "$HOME/Library/Logs/DiagnosticReports" -name 'APITest*' -type f -newer "$run/began" > "$run/reports" 2>/dev/null
    [ ! -s "$run/reports" ] && [ "$tries" -lt "${BASELINE_CRASH_WAIT:-15}" ] || break
    sleep 1
    tries=$((tries + 1))
  done
  [ -s "$run/reports" ] || say "$label: the system wrote no crash report in ${BASELINE_CRASH_WAIT:-15} s"
  while read -r report; do
    head -n 400 "$report" | sed "s/^/$prefix crash report: /"
  done < "$run/reports"
}

room() {
  [ -n "$stop" ] || [ $(($(date +%s) - began + WATCHDOG)) -le "$BUDGET" ] ||
    stop="no room for another run in the budget of $BUDGET s"
  [ -z "$stop" ]
}

# spec: electron/tests/probes/test_guest_baseline.py -- one N: run N, from a new bundle and keychain to its line in the
#       log. Sets stop when no run may follow, crashed when the bundle died of a signal, and ok when the run is complete.
one() {
  n=$1 ok= crashed=
  if [ "$phase" = run ]; then
    label="run $n" prefix="$mode run $n" identity="{\"mode\": \"$mode\", \"run\": $n}"
  else
    label="$set pass $n" prefix="stage1 $set pass $n"
    identity="{\"mode\": \"stage1\", \"part\": \"pass\", \"set\": \"$set\", \"attempt\": $n}"
  fi
  trace= whole=
  if [ "$phase" != run ]; then
    mkdir -p "$out/$n" || { incomplete "$n" "no directory for its trace"; return; }
    [ -n "$hooks_failed" ] || trace="$out/$n"
    whole="$out/$n/checks.json"
  fi
  run="$D/run$n"
  mkdir -p "$run/tmp"
  forget
  list_darwin_dirs
  # spec: electron/upstream/tests/run.sh -- the bundle is rebuilt for every run
  app="$run/APITest.app"
  # spec: electron/tests/probes/test_guest_baseline.py -- a step past its bound ends the baseline, as a run past
  #       its deadline does
  status=0
  bounded sh "$HERE/assemble.sh" "$root" "$host" "$NODE" "$app" || status=$?
  [ "$status" != 124 ] || stop="$label: assemble.sh passed its bound of $STEP s"
  [ "$status" = 0 ] || { incomplete "$n" "${stop:-assemble.sh failed}"; return; }
  status=0
  old_keychain="$(bounded "$AQUA" security default-keychain)" || status=$?
  [ "$status" != 124 ] || { stop="$label: security passed its bound of $STEP s"; incomplete "$n" "$stop"; return; }
  [ "$status" = 0 ] || { incomplete "$n" "security default-keychain exited $status"; return; }
  old_keychain="$(printf '%s\n' "$old_keychain" | sed -n 's/^ *"\(.*\)" *$/\1/p')"
  # spec: electron/tests/probes/test_guest_baseline.py -- with no default to put back, the default would be left
  #       naming a deleted keychain, so the run makes none and is incomplete
  [ -n "$old_keychain" ] || { incomplete "$n" "security named no default keychain to restore"; return; }
  kc="$D/baseline$n.keychain"
  pw="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
  status=0
  # spec: electron/tests/probes/test_guest_baseline.py -- recorded before the call, so that one stopped or failed
  #       part-way is deleted too
  keychain="$kc"
  bounded "$AQUA" security create-keychain -p "$pw" "$kc" || status=$?
  [ "$status" != 124 ] || stop="$label: security passed its bound of $STEP s"
  [ "$status" = 0 ] || { incomplete "$n" "${stop:-could not create a keychain}"; drop_keychain; return; }
  status=0
  { bounded "$AQUA" security set-keychain-settings "$kc" && bounded "$AQUA" security unlock-keychain -p "$pw" "$kc" &&
    { swapped=1; bounded "$AQUA" security default-keychain -s "$kc"; }; } || status=$?
  [ "$status" != 124 ] || stop="$label: security passed its bound of $STEP s"
  [ "$status" = 0 ] || { incomplete "$n" "${stop:-could not make the keychain the default}"; drop_keychain; return; }
  # spec: electron/upstream/tests/run.sh -- it deletes this item before each run
  bounded "$AQUA" security delete-generic-password -s "$id.safeStorage" >/dev/null 2>&1 || :
  : > "$run/began"
  # shellcheck disable=SC2086  # guest-stage1.sh gives no value with a space
  "$AQUA" "$PYTHON" "$D/run.py" "$run" "$app/Contents/MacOS/APITest" "$WATCHDOG" "$trace" "$HERE/libelectron-trace.dylib" \
    $extra || say "$label: the runner exited $?"
  drop_keychain
  # spec: electron/tests/baseline/assemble.sh -- each bundle holds its own copy of Node, and downloads makes 20
  [ "$phase" = run ] || rm -rf "${app:?}"
  status= seconds=
  [ ! -f "$run/status" ] || read -r status seconds < "$run/status"
  [ "$status" != timeout ] || [ "$phase" != run ] || stop="$label timed out"
  checked=2
  case "$status" in
    ''|timeout) why="${status:-the runner left no status}" ;;
    *)
      # spec: tests/electron/check-suite.sh -- it accepts a report of every suite only
      if [ "$phase" = downloads ]; then
        checked=0
        grep '^[0-9]*/[0-9]* checks passed$' "$run/stdout" > "$run/check" 2>&1 || checked=2
        why="no report, shell status $status"
      else
        checked=0
        bounded env PATH="${NODE%/*}:$PATH" sh "$HERE/check/check-suite.sh" "$run/stdout" "$status" > "$run/check" 2>&1 ||
          checked=$?
        why="check-suite exit $checked, shell status $status"
        [ "$checked" != 124 ] || { stop="$label: check-suite.sh passed its bound of $STEP s"; why="$stop"; }
      fi
      [ "$status" -lt 128 ] || crashed=1 ;;
  esac
  say "$label: status ${status:-none} after ${seconds:-?} s; $(tail -n 1 "$run/check" 2>/dev/null)"
  if [ "$phase" != run ]; then
    for file in crash.txt error.txt; do
      [ ! -f "$out/$n/$file" ] || sed "s/^/$prefix $file: /" "$out/$n/$file"
    done
    [ -z "$crashed" ] || crash_reports
  fi
  untraced=
  if [ "$checked" -le 1 ] && [ "$phase" = passes ]; then
    untraced="$(bounded "$PYTHON" "$HERE/stage1.py" trace "$trace" 2>&1)" || untraced="trace incomplete: ${untraced:-no reason given}"
  fi
  if [ "$checked" -le 1 ] && [ "$phase" = downloads ]; then
    ok=1
    "$PYTHON" "$HERE/stage1.py" part part=downloads set=downloads attempt:="$n" status=ok exit:="$status" seconds:="$seconds" \
      failed:="$(grep -c '^   FAIL ' "$run/stdout")" passed="$(tail -n 1 "$run/check")"
    grep '^   FAIL ' "$run/stdout" | sed "s/^/$prefix stdout: /"
  elif [ "$checked" -le 1 ]; then
    if [ -n "$untraced" ]; then
      incomplete "$n" "$untraced" exit:="$status" seconds:="$seconds"
    elif "$PYTHON" "$D/report.py" "$identity" "$run/stdout" "$HERE/check/expected/suites.txt" "$status" "$seconds" "$whole"; then
      ok=1
    else
      incomplete "$n" "could not read the report"
    fi
    # spec: tests/electron/baseline.md "Reading results" -- the report itself too, should the job log cut the long line
    sed -n '/^=* API TEST SUITE =*$/,$p' "$run/stdout" | sed "s/^/$prefix stdout: /"
  else
    if [ "$phase" = run ]; then
      incomplete "$n" "$why"
    else
      incomplete "$n" "$why" crashed:="$([ -n "$crashed" ] && echo true || echo false)" seconds:="${seconds:-0}"
    fi
    # spec: tests/electron/baseline.md "Reading results" -- evidence that cannot be judged is kept: here, the job log
    for stream in stdout stderr; do
      [ ! -f "$run/$stream" ] || tail -n 300 "$run/$stream" | sed "s/^/$prefix $stream: /"
    done
  fi
}

stop=
if [ "$phase" = run ]; then
  for number in $numbers; do
    if room; then one "$number"; else incomplete "$number" "$stop"; fi
  done
  forget
  exit 0
fi

# spec: guest-stage1.sh -- its sets share the ledger, which bounds what all of them print
ledger="${RAW_LEDGER:-$out/raw}"
mkdir -p "$out"
: > "$out/complete"
attempt=1 finished=0
while [ "$finished" -lt "$count" ] && [ "$attempt" -le "$attempts" ]; do
  room || { incomplete "$attempt" "$stop"; break; }
  one "$attempt"
  if [ -n "$ok" ]; then
    finished=$((finished + 1))
    echo "$attempt" >> "$out/complete"
    # spec: electron/tests/baseline/stage1.py raw -- printed at once, so that a job stopped later has them
    [ "$phase" != passes ] || bounded "$PYTHON" "$HERE/stage1.py" raw "$ledger" "$set-$attempt" "$out/$attempt" ||
      say "$label: its raw trace was not printed"
  fi
  [ "$phase" != downloads ] || [ -z "$crashed" ] || break
  attempt=$((attempt + 1))
done
forget
