#!/bin/sh
# platform: macOS-only -- the disposable 10.9.5 CI guest: it installs system frameworks, swaps the default
#           keychain and filters the network; POSIX sh and /usr/bin/python 2.7, with no developer tools
# spec: electron/tests/probes/verify.py -- runs the Electron runtime's stage-0 probes in the lane they are judged in
#   usage: guest-run.sh INPUTS [NAME...]
#          INPUTS holds Aqua.WebKit.dmg (build/fetch-electron-probe-inputs.sh). Installs its frameworks, makes a temporary
#          default keychain, filters the network to loopback and SSH (guest.pf), runs in the Aqua session what
#          selection.py makes of the NAMEs, or without one of the file suites, and puts the keychain and the packet filter
#          back. A selection that cannot run is an error, exit 2, before anything changes. In order: guest_dialogs.py; wkprobe's modes; an
#          ELECTRON-PROBE lane line; a stage-1 lane (baseline/guest-stage1.sh); the upstream suites
#          (baseline/guest-baseline.sh); the panes (panes/run_panes.py); node (node/guest-node.sh);
#          stage 2's facts (stage2/run_facts.py). A selection that needs the fresh user runs as that user, from a copy it can read,
#          and only after fresh_user.py has passed it. Exits 1 when a part of a
#          stage-1 lane or of node failed, or run_panes.py or run_facts.py died, after everything has run, 3 when panes is selected and a dialog that it cannot clear is on screen before
#          any lane, or when the user is not the fresh one, and else 0: the verdicts are the verifiers', which
#          guest-lanes.sh runs on this log. GUEST_AQUA, GUEST_MARKER, MIP_DIR, PYTHON, FRESH_SHARED and NODE_PREPARE_LOG replace the
#          guest's paths (test_guest_run.py). Without RECAULK_ELECTRON_PROBES=true in the environment, which release.yml sets
#          for a probes dispatch, it changes nothing.
set -u
say() { echo "electron guest-run: $*"; }
HERE="$(cd "$(dirname "$0")" && pwd)"
[ $# -ge 1 ] && INPUTS="$(cd "$1" 2>/dev/null && pwd)" || { say "usage: guest-run.sh INPUTS [NAME...]"; exit 0; }
shift
AQUA="${GUEST_AQUA:-/usr/local/bin/guest-macosx-aqua}"
MARKER="${GUEST_MARKER:-/usr/local/sbin/guest-macosx-shutdown}"
MIP="${MIP_DIR:-/usr/share/mip}"
PYTHON="${PYTHON:-/usr/bin/python}"
# spec: electron/tests/probes/test_guest_run.py -- only a mavericks-vm guest has the marker, and nothing below is safe on a machine someone keeps
[ -x "$MARKER" ] || { say "no $MARKER: not a disposable mavericks-vm guest, so nothing was changed"; exit 0; }
# spec: electron/tests/probes/test_guest_run.py -- the second key: the marker alone would let any guest run this
[ "${RECAULK_ELECTRON_PROBES:-}" = true ] || { say "RECAULK_ELECTRON_PROBES is not true: no probes run asked for this, so nothing was changed"; exit 0; }
# spec: electron/tests/probes/judge.py -- it takes what was selected from this line
plan="$("$PYTHON" "$HERE/selection.py" plan "$@")" || exit 2
eval "$plan"
say "suites selected: $selected ($selected_by)"
D="$(mktemp -d "${TMPDIR:-/tmp}/guest-run.XXXXXX")" || { say "mktemp failed"; exit 0; }

# spec: electron/tests/probes/test_guest_run.py -- the exit status, which stays 0 in lane stage0
failed=0
mounted=
keychain=
old_keychain=
filtered=
pf_was=
pf_token=
shared=
# spec: test_guest_run.py -- the panes alone get a non-localhost HTTP origin
# on loopback. Never take the privileged paths or the mapping from the caller.
alias_id=
pane_alias() (
  # Keep the caller's working directory off root's Python import path.
  cd / || exit 1
  sudo -n /usr/bin/python -ES - "$1" "$alias_id" <<'PY'
import os
import sys

action, token = sys.argv[1:]
if len(token) != 32 or token.strip("0123456789abcdef"):
    sys.exit(1)
entry = b"\n127.0.0.1 p0.recaulk.test # recaulk " + token.encode("ascii") + b"\n"
with open("/etc/hosts", "r+b", 0) as hosts:
    original = hosts.read()
    if action == "add":
        for line in original.splitlines():
            if b"p0.recaulk.test" in line.partition(b"#")[0].lower().split():
                sys.exit(1)
        if os.write(hosts.fileno(), entry) != len(entry):
            hosts.truncate(len(original))
            sys.exit(1)
    elif original.endswith(entry):
        hosts.truncate(len(original) - len(entry))
    elif entry in original:
        sys.exit("another writer appended to /etc/hosts")
PY
)
remove_alias() {
  [ -n "$alias_id" ] || return 0
  if pane_alias remove; then
    alias_id=
  else
    say "could not remove p0.recaulk.test"
    failed=1
  fi
}
restore() {
  remove_alias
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
  [ -z "$shared" ] || rm -rf "${shared:?}"
  rm -rf "${D:?}"
  exit "$failed"
}
trap restore EXIT
trap 'exit 0' HUP INT TERM

# spec: electron/tests/probes/fresh_user.py -- before anything is changed, and never as another user
if [ -n "$fresh" ]; then
  user="$("$PYTHON" "$HERE/fresh_user.py" name)"
  # platform: guest-macosx-aqua gets the command's status back in a file of the session's user, mode 0600: of the callers that are
  #           not that user only root can read it (mavericks-vm 924ce96). Its sudo -E keeps the caller's HOME, which this user cannot write
  printf '#!/bin/sh\nexec sudo -n -E "%s" env HOME=/Users/%s USER=%s LOGNAME=%s "$@"\n' "$AQUA" "$user" "$user" "$user" > "$D/aqua"
  chmod 755 "$D/aqua"
  AQUA="$D/aqua"
  # spec: electron/tests/probes/test_guest_run.py -- the workspace need not be readable by another user than the guest's own
  shared="$(mktemp -d "${FRESH_SHARED:-/Users/Shared}/electron-probes.XXXXXX")" && cp -R "$HERE/." "$shared" && chmod -R a+rX "$shared" ||
    { say "stopped before the lanes: fresh-user: no copy of the probes that it can read"; failed=3; exit; }
  HERE="$(cd "$shared" && pwd -P)"
  cd /
  "$AQUA" env RECAULK_ELECTRON_PROBES=true "$PYTHON" "$HERE/baseline/bound.py" 60 "$PYTHON" "$HERE/fresh_user.py" look > "$D/fresh" 2>&1 || failed=3
  cat "$D/fresh"
  # spec: electron/tests/probes/judge.py -- it takes the reason from this line
  [ "$failed" = 0 ] || { say "stopped before the lanes: $(sed -n '$p' "$D/fresh")"; exit; }
fi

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
# spec: electron/tests/panes/run_panes.py -- P0's TLS server is the Node that prepare installs, and node compares with it
# spec: electron/tests/stage2/run_facts.py -- and P6's https page
[ -z "$baseline$panes$node$stage2$final$webkit1" ] || suites prepare "$INPUTS" "$D/baseline-prepared"

# spec: .superpowers/specs/2026-12-24-electron-runtime-design.md "Stages" -- a default keychain of the run's own,
#       in the Aqua session, whose securityd is the one the probes reach
[ -n "$fresh" ] || old_keychain="$("$AQUA" security default-keychain | sed -n 's/^ *"\(.*\)" *$/\1/p')"
kc="$D/electron-probes.keychain"
pw="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
# spec: electron/tests/probes/test_guest_run.py -- with no default to put back, the default would be left naming a
#       deleted keychain, so the run makes none and the lane says so
if [ -n "$fresh" ]; then
  # spec: electron/tests/probes/guest-fresh-user.sh -- it was made with the user, for this run, and goes with the guest
  say "the fresh user's own login keychain stays the default"
  kc=
elif [ -z "$old_keychain" ]; then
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

# spec: electron/tests/probes/guest_dialogs.py -- what it says, and its status in $looked
dialogs() {
  looked=0
  "$AQUA" env RECAULK_ELECTRON_PROBES=true GUEST_MARKER="$MARKER" "$PYTHON" "$HERE/baseline/bound.py" 60 \
    "$PYTHON" "$HERE/guest_dialogs.py" "$@" > "$D/dialogs" 2>&1 || looked=$?
  cat "$D/dialogs"
}
# spec: electron/tests/probes/guest_dialogs.py -- last before the lanes, since an installer may leave a dialog too: G1's first
#       picture of the screen (run 51867871824) had one over the app's window, from tests/kext-runtime-test.sh
dialogs
unclear="$(sed -n '$s/^guest-dialogs: //p' "$D/dialogs")"
case "$looked:$panes" in
  0:*) ;;
  # spec: electron/tests/panes/verify_panes.py -- its verdicts are the ones that judge pixels, which a window left up would cover
  3:) say "going on, since no pane is measured: $unclear" ;;
  3:*) # spec: electron/tests/probes/judge.py -- it takes the reason from this line
     say "stopped before the lanes: $unclear"
     failed=3
     exit ;;
  *) say "guest_dialogs.py exited $looked, so whether a dialog is on screen is not known" ;;
esac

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

# spec: electron/tests/probes/judge.py filter_verdict -- the filter once PART has run, judged as the lane's two are: an
#       ELECTRON-PROBE lane-PART line
filter_after() {
  snapshot "pf_$1"
  sed "s/^/electron guest-run: after the $1: /" "$D/pf_$1.si" "$D/pf_$1.rules"
  "$PYTHON" - "$D" "$1" <<'PY' || say "could not write the lane-$1 line"
import json
import os
import sys

directory, part = sys.argv[1:]


def lines(name):
    try:
        with open(os.path.join(directory, name)) as dump:
            return dump.read().splitlines()
    except IOError:
        return []


status = lines("pf_%s.si" % part)
pf = {"enabled": any(line.startswith("Status: Enabled") for line in status), "status": status,
      "rules": lines("pf_%s.rules" % part)}
sys.stdout.write("ELECTRON-PROBE %s\n" % json.dumps({"mode": "lane-" + part, "pf_after_" + part: pf}, sort_keys=True))
PY
}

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
  filter_after suites
fi

# spec: electron/tests/probes/test_guest_run.py -- the panes go last, so that nothing they leave behind reaches the suites
# spec: electron/tests/panes/run_panes.py -- it checks for the guest itself, keeps to its own budget, and exits 0 unless it died
# spec: electron/tests/probes/selection.py PANES_LEAST -- $panes is the seconds the other parts leave it
if [ -n "$panes" ]; then
  if [ "$MARKER" = /usr/local/sbin/guest-macosx-shutdown ] && [ "$(/usr/bin/sw_vers -productVersion)" = 10.9.5 ]; then
    # Arm the exit trap before the write, including cancellation during setup.
    alias_id="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
    if pane_alias add; then
      say "added p0.recaulk.test"
    else
      say "could not add p0.recaulk.test"
    fi
  else
    say "skipped p0.recaulk.test (requires the disposable 10.9.5 guest)"
  fi
  "$AQUA" env RECAULK_ELECTRON_PROBES=true GUEST_MARKER="$MARKER" PANES_BUDGET="$panes" "$PYTHON" "$HERE/panes/run_panes.py" ||
    { say "run_panes.py exited $?"; failed=1; }
  remove_alias
  filter_after panes
  # spec: electron/tests/probes/guest_dialogs.py --list -- an alert that came up during the panes would explain a verdict; it changes none
  say "the windows after the panes:"
  dialogs --list
  [ "$looked" = 0 ] || say "guest_dialogs.py --list exited $looked"
fi

# spec: electron/tests/probes/selection.py node -- last, since it crashes things on purpose. Its verifier reads both halves here
if [ -n "$node" ]; then
  kept="${NODE_PREPARE_LOG:-/private/var/tmp/recaulk-electron-node-before-login.log}"
  cat "$kept" 2>/dev/null || { say "no $kept: nothing ran before the login"; failed=1; }
  "$AQUA" "$PYTHON" "$HERE/baseline/bound.py" 3600 sh "$HERE/node/guest-node.sh" session || { say "guest-node.sh session exited $?"; failed=1; }
  filter_after node
fi

# spec: electron/tests/stage2/run_facts.py LANE -- it keeps to its own budget, and is ended if it does not
if [ -n "$stage2" ]; then
  "$AQUA" env RECAULK_ELECTRON_PROBES=true GUEST_MARKER="$MARKER" "$PYTHON" "$HERE/baseline/bound.py" "$stage2" "$PYTHON" "$HERE/stage2/run_facts.py" ||
    { say "run_facts.py exited $?"; failed=1; }
  filter_after stage2-facts
  say "the windows after the facts:"
  dialogs --list
fi

# Keep the upstream suite's WebKit1 and keychain activity after the clean-user measurements.
if [ -n "$final" ]; then
  "$AQUA" env RECAULK_ELECTRON_PROBES=true GUEST_MARKER="$MARKER" PYTHON="$PYTHON" \
    sh "$HERE/stage2/guest-stage2.sh" || { say "guest-stage2.sh exited $?"; failed=1; }
  filter_after stage2-final
fi
if [ -n "$webkit1" ]; then
  GUEST_AQUA="$AQUA" GUEST_MARKER="$MARKER" PYTHON="$PYTHON" \
    sh "$HERE/baseline/guest-webkit1-suites.sh" "$D/baseline-prepared" || { say "guest-webkit1-suites.sh exited $?"; failed=1; }
  filter_after webkit1-suites
fi
