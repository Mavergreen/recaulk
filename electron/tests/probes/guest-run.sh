#!/bin/sh
# platform: macOS-only -- the disposable 10.9.5 CI guest: it installs system frameworks, swaps the default
#           keychain and filters the network; POSIX sh and /usr/bin/python 2.7, with no developer tools
# spec: electron/tests/probes/verify.py -- runs the Electron runtime's stage-0 probes in the lane they are judged in
#   usage: guest-run.sh INPUTS [MODE...]
#          INPUTS holds Aqua.WebKit.dmg (build/fetch-electron-probe-inputs.sh). Installs its frameworks, makes
#          a temporary default keychain, filters the network to loopback and SSH (guest.pf), runs each MODE
#          in the Aqua session, prints a ELECTRON-PROBE lane line, and puts the keychain and the packet filter
#          back. With no MODE it takes those the file suites beside it names, and with none there every mode
#          verify.py has rules for, in its order, then baseline and panes. The log says which it runs. A MODE it
#          does not know is an error, exit 2, before anything changes; otherwise it exits 0: the verdict is verify.py's, on the job's log. Mode panes runs panes/run_panes.py last, whose lines
#          panes/verify_panes.py judges and verify.py ignores. Mode baseline is not wkprobe's: baseline/guest-baseline.sh runs
#          the upstream suites, after the lane line, in the same filtered network. GUEST_AQUA, GUEST_MARKER, MIP_DIR and PYTHON replace the
#          guest's paths (test_guest_run.py). Without RECAULK_ELECTRON_PROBES=true in the environment, which
#          release.yml sets for a probes dispatch, it changes nothing.
#          The file lane beside this one says what mode baseline does. stage0, or no such file: the above.
#          stage1-before or stage1-final: baseline/guest-stage1.sh runs that lane first, then the untraced suites, each
#          run under a shorter deadline and all in 1500 s, so that both fit in the job. In these two lanes this exits 1
#          when guest-stage1.sh, run-probes.sh or the lane file failed, after everything has run.
set -u
say() { echo "electron guest-run: $*"; }
HERE="$(cd "$(dirname "$0")" && pwd)"
[ $# -ge 1 ] && INPUTS="$(cd "$1" 2>/dev/null && pwd)" || { say "usage: guest-run.sh INPUTS [MODE...]"; exit 0; }
shift
AQUA="${GUEST_AQUA:-/usr/local/bin/guest-macosx-aqua}"
MARKER="${GUEST_MARKER:-/usr/local/sbin/guest-macosx-shutdown}"
MIP="${MIP_DIR:-/usr/share/mip}"
PYTHON="${PYTHON:-/usr/bin/python}"
# spec: electron/tests/probes/test_guest_run.py -- only a mavericks-vm guest has the marker, and nothing below is safe on a machine someone keeps
[ -x "$MARKER" ] || { say "no $MARKER: not a disposable mavericks-vm guest, so nothing was changed"; exit 0; }
# spec: electron/tests/probes/test_guest_run.py -- the second key: the marker alone would let any guest run this
[ "${RECAULK_ELECTRON_PROBES:-}" = true ] || { say "RECAULK_ELECTRON_PROBES is not true: no probes run asked for this, so nothing was changed"; exit 0; }
every="$(PYTHONDONTWRITEBYTECODE=1 "$PYTHON" -c \
  'import sys; sys.path.insert(0, sys.argv[1]); import verify; print(" ".join(list(verify.RULES) + ["baseline", "panes"]))' "$HERE")" ||
  { say "error: verify.py names no modes"; exit 2; }
asked_by="its arguments"
if [ $# -eq 0 ]; then
  asked_by="the file suites"
  [ -f "$HERE/suites" ] || { say "error: the build left out $HERE/suites, which says what to run"; exit 2; }
  set -- $(sed 's/#.*//' "$HERE/suites")
fi
if [ $# -eq 0 ]; then
  asked_by="no selection, so every suite"
  # shellcheck disable=SC2086  # mode names hold no spaces
  set -- $every
fi
for mode in "$@"; do
  case " $every " in *" $mode "*) ;; *) say "error: no suite is named $mode; there are: $every"; exit 2 ;; esac
done
say "suites selected: $* ($asked_by)"
D="$(mktemp -d "${TMPDIR:-/tmp}/guest-run.XXXXXX")" || { say "mktemp failed"; exit 0; }

# spec: electron/tests/probes/test_guest_run.py -- the exit status, which stays 0 in lane stage0
failed=0
mounted=
keychain=
old_keychain=
filtered=
pf_was=
pf_token=
restore() {
  if [ -n "$keychain" ]; then
    [ -z "$old_keychain" ] || "$AQUA" security default-keychain -s "$old_keychain" || say "could not restore the default keychain $old_keychain"
    "$AQUA" security delete-keychain "$keychain" || say "could not delete $keychain"
  fi
  if [ -n "$filtered" ]; then
    sudo -n pfctl -f /etc/pf.conf || say "could not reload /etc/pf.conf"
    [ -z "$pf_token" ] || sudo -n pfctl -X "$pf_token" || say "could not release the pfctl -E token"
    # platform: pfctl -X leaves PF enabled while another pf enable reference is held (UNVERIFIED)
    [ "$pf_was" != Disabled ] || sudo -n pfctl -d 2>/dev/null || :
  fi
  [ -z "$mounted" ] || hdiutil detach -quiet "$mounted" || say "could not detach $mounted"
  rm -rf "${D:?}"
  exit "$failed"
}
trap restore EXIT
trap 'exit 0' HUP INT TERM

probes=
panes=
baseline=
for mode in "$@"; do
  if [ "$mode" = baseline ]; then baseline=1; elif [ "$mode" = panes ]; then panes=1; else probes="$probes $mode"; fi
done
# spec: electron/tests/probes/test_guest_run.py -- lane says what mode baseline is; it runs nothing when baseline is not among the modes
stage1=
lane="$(cat "$HERE/lane" 2>/dev/null)" || lane=stage0
case "$lane" in
  stage0) ;;
  stage1-before|stage1-final)
    [ -z "$baseline" ] || stage1="$lane" ;;
  *) say "probes/lane names no lane: $lane; running stage0"; failed=1 ;;
esac
# spec: electron/tests/probes/verify.py judge_stage1 -- said first, so that a log cut short after this is not taken for stage 0's
[ -z "$stage1" ] || echo "ELECTRON-PROBE {\"lane\": \"$stage1\", \"mode\": \"stage1\", \"part\": \"lane\"}"
# platform: 10.9 tells a user of a crash in a dialog, which would be in a later pass's picture of the screen and may take the
#           keyboard. That it does so in this guest, and that this stops it, are UNVERIFIED
"$AQUA" defaults write com.apple.CrashReporter DialogType none || say "could not turn crash dialogs off"

suites() { GUEST_AQUA="$AQUA" GUEST_MARKER="$MARKER" PYTHON="$PYTHON" sh "$HERE/baseline/guest-baseline.sh" "$@" ||
  say "guest-baseline.sh exited $?"; }

restart=0
mkdir "$D/dmg"
# spec: .superpowers/plans/2026-12-24-electron-stage0.md "Global Constraints" -- the frameworks only, as
#       Drydock's runner-check/prepare.sh (bcf7d20): choices 2 to 4 are deselected
if hdiutil attach -nobrowse -quiet -readonly -mountpoint "$D/dmg" "$INPUTS/Aqua.WebKit.dmg"; then
  mounted="$D/dmg"
  {
    echo '<plist version="1.0"><array>'
    for choice in 2 3 4; do
      echo "<dict><key>choiceIdentifier</key><string>installer_choice_$choice</string><key>choiceAttribute</key><string>selected</string><key>attributeSetting</key><integer>0</integer></dict>"
    done
    echo '</array></plist>'
  } > "$D/choices.plist"
  sudo -n installer -pkg "$D/dmg/Install Aqua WebKit.pkg" -target / -applyChoiceChangesXML "$D/choices.plist" \
    > "$D/installer" 2>&1 || say "the Aqua WebKit install failed"
  cat "$D/installer"
  ! grep -qi 'requires restarting' "$D/installer" || restart=1
else
  say "could not attach $INPUTS/Aqua.WebKit.dmg"
fi

# spec: electron/tests/baseline/guest-baseline.sh -- what the suites need is installed before the network is filtered
# spec: electron/tests/panes/run_panes.py -- P0's TLS server is the Node that prepare installs
[ -z "$baseline$panes" ] || suites prepare "$INPUTS" "$D/baseline-prepared"

# spec: .superpowers/specs/2026-12-24-electron-runtime-design.md "Stages" -- a default keychain of the run's own,
#       in the Aqua session, whose securityd is the one the probes reach
old_keychain="$("$AQUA" security default-keychain | sed -n 's/^ *"\(.*\)" *$/\1/p')"
kc="$D/electron-probes.keychain"
pw="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
# spec: electron/tests/probes/test_guest_run.py -- with no default to put back, the default would be left naming a
#       deleted keychain, so the run makes none and the lane says so
if [ -z "$old_keychain" ]; then
  say "security named no default keychain to restore, so the probes get no keychain of their own"
  kc=
elif "$AQUA" security create-keychain -p "$pw" "$kc"; then
  keychain="$kc"
  "$AQUA" security set-keychain-settings "$kc" && "$AQUA" security unlock-keychain -p "$pw" "$kc" &&
    "$AQUA" security default-keychain -s "$kc" || { say "could not make $kc the default"; kc=; }
else
  say "could not create $kc"
  kc=
fi

snapshot() {
  sudo -n pfctl -si > "$D/$1.si" 2>/dev/null || :
  sudo -n pfctl -vvs rules > "$D/$1.rules" 2>/dev/null || :
}
pf_was="$(sudo -n pfctl -si 2>/dev/null | sed -n 's/^Status: \([A-Za-z]*\).*/\1/p')"
filtered=1
sudo -n pfctl -f "$HERE/guest.pf" || say "could not load guest.pf"
# spec: electron/tests/probes/guest.pf -- a connection with a state could pass the new rules (UNVERIFIED); SSH's
#       rules keep none
sudo -n pfctl -F states || say "could not flush PF states"
sudo -n pfctl -E > "$D/pfctl" 2>&1 || say "could not enable PF"
cat "$D/pfctl"
pf_token="$(sed -n 's/^Token *: *\([0-9][0-9]*\).*/\1/p' "$D/pfctl")"

snapshot pf_before
# shellcheck disable=SC2086  # mode names hold no spaces
[ -z "$probes" ] || "$AQUA" env ELECTRON_RESTART_PRINTED="$restart" sh "$HERE/run-probes.sh" $probes || { say "run-probes.sh exited $?"; [ -z "$stage1" ] || failed=1; }
snapshot pf_after

"$PYTHON" - "$D" "$MIP" "$kc" <<'PY' || say "could not write the lane line"
import json
import os
import sys

directory, mip, keychain = sys.argv[1:4]


def lines(name):
    try:
        with open(os.path.join(directory, name)) as dump:
            return dump.read().splitlines()
    except IOError:
        return []


def pf(when):
    status = lines(when + ".si")
    return {"enabled": any(line.startswith("Status: Enabled") for line in status), "status": status,
            "rules": lines(when + ".rules")}


bundles = os.path.join(mip, "Bundles")
lane = {"mode": "lane", "pf_before": pf("pf_before"), "pf_after": pf("pf_after"), "keychain": keychain or None,
        "mip": {"installed": os.path.isdir(mip), "disabled": os.path.exists(os.path.join(mip, "disabled")),
                "plugins": sorted(os.listdir(bundles)) if os.path.isdir(bundles) else []}}
sys.stdout.write("ELECTRON-PROBE %s\n" % json.dumps(lane, sort_keys=True))
PY

# spec: electron/tests/probes/test_guest_run.py -- the suites run last, with the filter still in force, so that the
#       probes' lines and the lane's are already in the log however the suites end; the filter is logged again after
if [ -n "$baseline" ]; then
  if [ -n "$stage1" ]; then
    # spec: .github/workflows/release.yml on-mavericks -- first, because what it records is what this lane is for
    GUEST_AQUA="$AQUA" GUEST_MARKER="$MARKER" PYTHON="$PYTHON" sh "$HERE/baseline/guest-stage1.sh" "$stage1" \
      "$D/baseline-prepared" || { say "guest-stage1.sh exited $?"; failed=1; }
    export BASELINE_WATCHDOG=300 BASELINE_BUDGET=1500
  fi
  suites run "$D/baseline-prepared"
  snapshot pf_suites
  cat "$D/pf_suites.si" "$D/pf_suites.rules" | sed 's/^/electron guest-run: after the suites: /'
  # spec: electron/tests/probes/verify.py judge_pf -- the filter after the suites, judged as the lane's two are
  "$PYTHON" - "$D" <<'PY' || say "could not write the lane-suites line"
import json
import os
import sys


def lines(name):
    try:
        with open(os.path.join(sys.argv[1], name)) as dump:
            return dump.read().splitlines()
    except IOError:
        return []


status = lines("pf_suites.si")
pf = {"enabled": any(line.startswith("Status: Enabled") for line in status), "status": status,
      "rules": lines("pf_suites.rules")}
sys.stdout.write("ELECTRON-PROBE %s\n" % json.dumps({"mode": "lane-suites", "pf_after_suites": pf}, sort_keys=True))
PY
fi

# spec: electron/tests/probes/test_guest_run.py -- the panes go last, so that nothing they leave behind reaches the suites
# spec: electron/tests/panes/run_panes.py -- it checks for the guest itself, and keeps to its own budget
[ -z "$panes" ] || "$AQUA" env RECAULK_ELECTRON_PROBES=true GUEST_MARKER="$MARKER" "$PYTHON" "$HERE/panes/run_panes.py" ||
  say "run_panes.py exited $?"
exit 0
