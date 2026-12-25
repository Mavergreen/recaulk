#!/bin/sh
# platform: macOS-only -- the disposable 10.9.5 CI guest: it installs packages, swaps the default keychain and
#           removes the test app's data from the home directory; POSIX sh and /usr/bin/python 2.7
# spec: electron/tests/probes/verify.py judge_baseline -- runs the upstream suites five times, one line per run
#   usage: guest-baseline.sh prepare INPUTS STATE
#          guest-baseline.sh run STATE
#          guest-run.sh calls prepare before it filters the network and run while the filter holds. prepare
#          installs ca-certs, openssl35 and node24 from the three pkgs in INPUTS
#          (build/fetch-electron-probe-inputs.sh), checks the installed node and records "ok", or why not, in STATE.
#          run first tests the trace library (trace_hooks.py). If that fails it prints
#          ELECTRON-PROBE {"mode": "trace-hooks", "status": "failed", ...}, which fails the job, and goes on. Then
#          five times: assembles the test bundle (assemble.sh), makes a fresh default keychain, runs the
#          bundle in the Aqua session under a deadline, judges its report (check/check-suite.sh) and prints
#          ELECTRON-PROBE {"mode": "baseline", "run": N, ...}, then the report itself. No run follows one that
#          passed its deadline, nor starts unless its deadline fits in the budget; each is reported incomplete.
#          Both always exit 0: the verdict is verify.py's, on the job's log. GUEST_AQUA, GUEST_MARKER, PYTHON and
#          BASELINE_NODE replace the guest's paths, BASELINE_WATCHDOG the seconds each run may take (900),
#          BASELINE_STEP_WATCHDOG the seconds each security, trace_hooks.py, assemble.sh and check-suite.sh call may
#          take (300; for trace_hooks.py, overrunning is failing; any other
#          that overruns is stopped, its run is incomplete and no run follows) and BASELINE_BUDGET the seconds all
#          of them may take (4500). Without RECAULK_ELECTRON_PROBES=true in the
#          environment, which release.yml sets for a probes dispatch, neither changes anything.
set -u
say() { echo "electron guest-baseline: $*"; }
HERE="$(cd "$(dirname "$0")" && pwd)"
usage() { say "usage: guest-baseline.sh prepare INPUTS STATE | run STATE"; exit 0; }
case "$#:${1:-}" in
  3:prepare) phase=prepare state=$3; INPUTS="$(cd "$2" 2>/dev/null && pwd)" || usage ;;
  2:run) phase=run state=$2 ;;
  *) usage ;;
esac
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
# spec: electron/tests/probes/test_guest_baseline.py -- COMMAND for at most STEP seconds, in a process group of its
#       own that is killed when it overruns; exits 124 then
cat > "$D/bound.py" <<'PY'
import os
import signal
import subprocess
import sys
import time

limit, command = float(sys.argv[1]), sys.argv[2:]
began = time.time()
child = subprocess.Popen(command, preexec_fn=os.setpgrp)
while child.poll() is None and time.time() - began < limit:
    time.sleep(0.1)
if child.poll() is None:
    try:
        os.killpg(child.pid, signal.SIGKILL)
    except OSError:
        pass
    child.wait()
    sys.stderr.write("electron guest-baseline: stopped after %g s: %s\n" % (limit, " ".join(command)))
    sys.exit(124)
sys.exit(child.returncode if child.returncode >= 0 else 128 - child.returncode)
PY
bounded() { "$PYTHON" "$D/bound.py" "$STEP" "$@"; }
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
  printf 'ELECTRON-PROBE {"mode": "baseline", "run": %s, "status": "incomplete", "reason": "%s"}\n' "$1" "$2"
}
prepared="$(cat "$state" 2>/dev/null)"
if [ "$prepared" != ok ]; then
  for n in 1 2 3 4 5; do incomplete "$n" "${prepared:-the baseline was not prepared}"; done
  exit 0
fi

# the budget covers the trace hooks' test too
began="$(date +%s)"
# spec: electron/tests/probes/test_guest_baseline.py -- the suites below are not traced, so they run whether or not the trace
#       library works. verify.py lists no mode trace-hooks, so this line fails the job; hooks_failed is for passes that
#       are traced to skip on
hooks_failed=
status=0
bounded "$PYTHON" "$HERE/trace_hooks.py" "$HERE" 2>&1 || status=$?
if [ "$status" != 0 ]; then
  # shellcheck disable=SC2034  # no pass is traced yet
  hooks_failed=1
  printf 'ELECTRON-PROBE {"mode": "trace-hooks", "status": "failed", "reason": "trace_hooks.py exited %s"}\n' "$status"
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

number, log, suites, status, seconds = sys.argv[1:6]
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
    # a job log line holds all of a run's checks, so each detail is cut short
    checks["%s\t%s" % (suite, label)] = {"value": row.group(1), "detail": detail[:200]}
sys.stdout.write("ELECTRON-PROBE %s\n" % json.dumps(
    {"mode": "baseline", "run": int(number), "status": "ok", "exit": int(status), "seconds": int(seconds),
     "checks": checks}, sort_keys=True))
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
  done | sed "s/^/baseline run $1 before: /"
}

stop=
for n in 1 2 3 4 5; do
  if [ -z "$stop" ] && [ $(($(date +%s) - began + WATCHDOG)) -gt "$BUDGET" ]; then
    stop="no room for another run in the budget of $BUDGET s"
  fi
  [ -z "$stop" ] || { incomplete "$n" "$stop"; continue; }
  run="$D/run$n"
  mkdir -p "$run/tmp"
  forget
  list_darwin_dirs "$n"
  # spec: electron/upstream/tests/run.sh -- the bundle is rebuilt for every run
  app="$run/APITest.app"
  # spec: electron/tests/probes/test_guest_baseline.py -- a step past its bound ends the baseline, as a run past
  #       its deadline does
  status=0
  bounded sh "$HERE/assemble.sh" "$HERE/upstream" "$HERE/electron-webkit-host" "$NODE" "$app" || status=$?
  [ "$status" != 124 ] || stop="run $n: assemble.sh passed its bound of $STEP s"
  [ "$status" = 0 ] || { incomplete "$n" "${stop:-assemble.sh failed}"; continue; }
  status=0
  old_keychain="$(bounded "$AQUA" security default-keychain)" || status=$?
  [ "$status" != 124 ] || { stop="run $n: security passed its bound of $STEP s"; incomplete "$n" "$stop"; continue; }
  [ "$status" = 0 ] || { incomplete "$n" "security default-keychain exited $status"; continue; }
  old_keychain="$(printf '%s\n' "$old_keychain" | sed -n 's/^ *"\(.*\)" *$/\1/p')"
  # spec: electron/tests/probes/test_guest_baseline.py -- with no default to put back, the default would be left
  #       naming a deleted keychain, so the run makes none and is incomplete
  [ -n "$old_keychain" ] || { incomplete "$n" "security named no default keychain to restore"; continue; }
  kc="$D/baseline$n.keychain"
  pw="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
  status=0
  # spec: electron/tests/probes/test_guest_baseline.py -- recorded before the call, so that one stopped or failed
  #       part-way is deleted too
  keychain="$kc"
  bounded "$AQUA" security create-keychain -p "$pw" "$kc" || status=$?
  [ "$status" != 124 ] || stop="run $n: security passed its bound of $STEP s"
  [ "$status" = 0 ] || { incomplete "$n" "${stop:-could not create a keychain}"; drop_keychain; continue; }
  status=0
  { bounded "$AQUA" security set-keychain-settings "$kc" && bounded "$AQUA" security unlock-keychain -p "$pw" "$kc" &&
    { swapped=1; bounded "$AQUA" security default-keychain -s "$kc"; }; } || status=$?
  [ "$status" != 124 ] || stop="run $n: security passed its bound of $STEP s"
  [ "$status" = 0 ] || { incomplete "$n" "${stop:-could not make the keychain the default}"; drop_keychain; continue; }
  # spec: electron/upstream/tests/run.sh -- it deletes this item before each run
  bounded "$AQUA" security delete-generic-password -s "$id.safeStorage" >/dev/null 2>&1 || :
  "$AQUA" "$PYTHON" "$D/run.py" "$run" "$app/Contents/MacOS/APITest" "$WATCHDOG" ||
    say "run $n: the runner exited $?"
  drop_keychain
  status= seconds=
  [ ! -f "$run/status" ] || read -r status seconds < "$run/status"
  [ "$status" != timeout ] || stop="run $n timed out"
  checked=2
  case "$status" in
    ''|timeout) why="${status:-the runner left no status}" ;;
    *)
      checked=0
      bounded env PATH="${NODE%/*}:$PATH" sh "$HERE/check/check-suite.sh" "$run/stdout" "$status" > "$run/check" 2>&1 ||
        checked=$?
      why="check-suite exit $checked, shell status $status"
      [ "$checked" != 124 ] || { stop="run $n: check-suite.sh passed its bound of $STEP s"; why="$stop"; } ;;
  esac
  say "run $n: status ${status:-none} after ${seconds:-?} s; $(tail -n 1 "$run/check" 2>/dev/null)"
  if [ "$checked" -le 1 ]; then
    "$PYTHON" "$D/report.py" "$n" "$run/stdout" "$HERE/check/expected/suites.txt" "$status" "$seconds" ||
      incomplete "$n" "could not read the report"
    # spec: tests/electron/baseline.md "Reading results" -- the report itself too, should the job log cut the long line
    sed -n '/^=* API TEST SUITE =*$/,$p' "$run/stdout" | sed "s/^/baseline run $n stdout: /"
  else
    incomplete "$n" "$why"
    # spec: tests/electron/baseline.md "Reading results" -- evidence that cannot be judged is kept: here, the job log
    for stream in stdout stderr; do
      [ ! -f "$run/$stream" ] || tail -n 300 "$run/$stream" | sed "s/^/baseline run $n $stream: /"
    done
  fi
done
forget
