#!/bin/sh
# platform: macOS-only -- the disposable 10.9.5 CI guest: it installs packages, filters the network, opens windows and crashes
#           programs on purpose; POSIX sh and /usr/bin/python 2.7, with no developer tools
# spec: electron/tests/node-probes/verify.py -- guest run A of the Electron runtime's stage 4, in two halves with a restart
#       between them. Every line that verify.py judges comes from run_node_probes.py
#   usage: guest-node.sh before-login   over ssh with nobody logged in, within 600 s. Installs what node24 needs and the release in
#                                       node24-version beside this file, filters the network with ../guest.pf, runs N7's first
#                                       half, and puts the filter back
#          guest-node.sh session        in the Aqua session, within 3600 s, with Aqua WebKit installed, the network filtered, and
#                                       guest-run.sh's electron-probes.keychain the unlocked default. All the rest
#          Both exit 0: the verdict is verify.py's, on the job's log. Without RECAULK_ELECTRON_PROBES=true in the environment,
#          or outside a mavericks-vm guest, neither changes anything. NODE_PROBES_INPUTS is what
#          build/fetch-electron-probe-inputs.sh fetched (electron-probe-inputs beside the directory the build was unpacked in);
#          NODE_PROBES_STATE is what outlives the restart (/var/tmp/recaulk-node-probes); GUEST_MARKER, PYTHON and
#          NODE_PROBES_NODE (node24's prefix) replace the guest's paths, for tests.
set -u
began="$(date +%s)"
say() { echo "guest-node: $*"; }
HERE="$(cd "$(dirname "$0")" && pwd)"
case "$#:${1:-}" in 1:before-login|1:session) ;; *) say "usage: guest-node.sh before-login|session"; exit 0 ;; esac
MARKER="${GUEST_MARKER:-/usr/local/sbin/guest-macosx-shutdown}"
PYTHON="${PYTHON:-/usr/bin/python}"
INPUTS="${NODE_PROBES_INPUTS:-$HERE/../../../electron-probe-inputs}"
STATE="${NODE_PROBES_STATE:-/var/tmp/recaulk-node-probes}"
[ -x "$MARKER" ] || { say "no $MARKER: not a disposable mavericks-vm guest, so nothing was changed"; exit 0; }
[ "${RECAULK_ELECTRON_PROBES:-}" = true ] || { say "RECAULK_ELECTRON_PROBES is not true, so nothing was changed"; exit 0; }
mkdir -p "$STATE"
node="${NODE_PROBES_NODE:-/usr/local/mavergreen/node24}"
want="$(cat "$HERE/node24-version")"
spent() { echo $(($(date +%s) - began)); }
# spec: electron/tests/baseline/bound.py -- it kills this program's group at the bound, and the probes are in groups of their
#       own, so each half ends by itself before that: probes HALF SECONDS, counted from the start of this program
probes() {
  NODE_PROBES_BUDGET=$(($2 - $(spent))) PYTHONDONTWRITEBYTECODE=1 "$PYTHON" "$HERE/run_node_probes.py" "$1" "$STATE" ||
    say "run_node_probes.py exited $?"
}
install() {   # install PKG...: the first that matches the caller's pattern
  if [ ! -f "$1" ]; then say "there is no $1"; return 1; fi
  sudo -n installer -pkg "$1" -target / || { say "$1 did not install"; return 1; }
}
# spec: electron/runtime/node/record-snapshot.sh -- record BLOB RELEASE SCRIPT AS...: writes BLOB's record with the command AS, once
#       the installed node has started from BLOB and run SCRIPT with status 0. Without a record nothing starts from BLOB.
#       A node that hangs must not take the half with it
bounded() { "$PYTHON" "$HERE/../baseline/bound.py" 60 "$@"; }
record() {
  blob="$1"; release="$2"; script="$3"; shift 3
  if [ -s "$blob" ] && bounded "$node/bin/node" --snapshot-blob "$blob" -e "$script" &&
     "$@" sh "$HERE/record-snapshot.sh" "$blob" "$release"; then
    say "recorded: $blob, of $release"
  else say "not recorded: $blob"; return 1; fi
}
# make-snapshot.js's marker: without it node did not start from the snapshot
marked='process.exitCode = globalThis.snapshotMarker === "from the snapshot" ? 0 : 3'
install_node() {   # with the openssl35 that it needs, which is newer than the baseline's
  install "$INPUTS"/node/openssl35-*.pkg || :
  install "$INPUTS/node/nodejs-$want.pkg" || say "error: the installed node24 is not $want, so what follows is not run A"
  # this node24's postinstall makes the snapshot, and no record
  record "$node/lib/node/startup.blob" "$want" 'process.exitCode = 0' sudo -n || say "so every start is slower"
}

if [ "$1" = session ]; then
  # platform: 10.9 tells of a crash in a dialog, which would take the keyboard from the probes
  defaults write com.apple.CrashReporter DialogType none || say "could not turn crash dialogs off"
  # spec: electron/tests/baseline/guest-baseline.sh prepare -- since the login it has installed the baseline's older node24 and
  #       openssl35 over these
  install_node
  # spec: electron/tests/probes/guest-run.sh -- it makes this keychain for the run; any other default is somebody's own
  default="$(security default-keychain | sed -n 's/^ *"\(.*\)" *$/\1/p')"
  case "$default" in
    */electron-probes.keychain) export NODE_PROBES_KEYCHAIN="$default" ;;
    *) say "the default keychain is '$default', not one made for this run" ;;
  esac
  say "ready after $(spent) s"
  probes session 3520
  exit 0
fi

for name in ca-certs node/libcxx22 openssl35; do install "$INPUTS/$name"-*.pkg || :; done
# the baseline's node24, an earlier build of the same Node, makes a snapshot, which the host must not give to this one
if [ "$(spent)" -lt 150 ] && install "$INPUTS"/nodejs-*.pkg &&
   bounded "$node/bin/node" --snapshot-blob "$STATE/other.blob" --build-snapshot "$HERE/make-snapshot.js" &&
   older="$(ls "$INPUTS"/nodejs-*.pkg)" && older="${older##*/nodejs-}" && record "$STATE/other.blob" "${older%.pkg}" "$marked" env; then
  say "a snapshot is made with $("$node/bin/node" -p 'process.version') of $(ls "$INPUTS"/nodejs-*.pkg)"
else
  rm -f "$STATE/other.blob" "$STATE/other.blob.record"
  say "no snapshot from another build"
fi
install_node

pf_token=
restore() {
  sudo -n pfctl -f /etc/pf.conf || say "could not reload /etc/pf.conf"
  if [ -n "$pf_token" ]; then sudo -n pfctl -X "$pf_token" || say "could not release the pfctl -E token"; fi
  exit 0
}
trap restore EXIT
trap 'exit 0' HUP INT TERM
sudo -n pfctl -f "$HERE/../guest.pf" || say "could not load guest.pf"
sudo -n pfctl -F states || say "could not flush PF states"
said="$(sudo -n pfctl -E 2>&1)" || say "could not enable PF"
echo "$said"
pf_token="$(printf '%s\n' "$said" | sed -n 's/^Token *: *\([0-9][0-9]*\).*/\1/p')"
say "ready after $(spent) s"
probes before-login 560
exit 0
