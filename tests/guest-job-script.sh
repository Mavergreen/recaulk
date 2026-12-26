#!/bin/sh
# platform: host-agnostic -- runs the on-mavericks job's own guest script with every program it starts a stub
# spec: .github/workflows/release.yml, on-mavericks -- a failure before the pkg is installed still lets the later suites
#       report, and one after it still lets the probes run; the job is red whatever fails; a Recaulk already there stops it at once
set -eu
cd "$(dirname "$0")/.."
D="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/guest-job-script.XXXXXX")" && pwd -P)"
trap 'rm -rf "${D:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }

# spec: .github/workflows/release.yml -- the script is the block under run: in the step that uses mavericks-vm
awk '/^  on-mavericks:$/ { job = 1; next } /^  [a-z-]+:$/ { job = 0 }
     job && /uses: Mavergreen\/mavericks-vm@/ { step = 1 }
     job && step && /^          run: \|$/ { on = 1; next }
     on && /[^ ]/ && !/^            / { exit }
     on { print substr($0, 13) }' .github/workflows/release.yml > "$D/script"
grep -q 'sudo installer' "$D/script" || { echo "FAIL: this found no guest script in release.yml"; exit 1; }
# spec: tests/guest-job-script.sh -- the script uninstalls and installs as root, so it reaches nothing real: its system
#       paths move under this directory, and its PATH holds stubs alone
sed "s,/usr/,$D/usr/,g" "$D/script" > "$D/moved"
! grep -v '^ *#' "$D/moved" | sed "s,$D/,,g" | grep -E '(^|[ "=(])/[A-Za-z]' || { echo "FAIL: the guest script names a real path"; exit 1; }
mkdir -p "$D/bin" "$D/usr/local/bin" "$D/usr/libexec" "$D/work/tests/guest" "$D/work/build" "$D/work/electron-probes/probes"
ln -s /bin/sh "$D/bin/sh"
stub() { printf '#!/bin/sh\n%s\n' "$2" > "$D/$1"; chmod +x "$D/$1"; }
says='echo "$NAME" >> "$SAID"; case " $BREAK " in *" $NAME "*) exit 3 ;; esac'
stub bin/sw_vers ':'
stub bin/pkgutil 'exit 1'
stub bin/sudo 'case "$1" in -n) shift ;; esac; exec "$@"'
stub bin/true ':'
stub bin/installer "NAME=install; $says"
stub usr/local/bin/mavergreen "NAME=check; $says"
stub usr/libexec/PlistBuddy 'case " $BREAK " in *" version "*) echo 9.9.9 ;; *) echo 1.2.3 ;; esac'
stub usr/local/bin/guest-macosx-aqua 'exec "$@"'
stub work/tests/guest/run-runtime-tests.sh "NAME=suites; if [ \"\${1:-}\" = --before-install ]; then NAME=before; fi; $says"
stub work/build/launch-updater.sh "NAME=updater; $says"
stub work/electron-probes/probes/guest-lanes.sh "NAME=probes; $says"

# spec: tests/guest-job-script.sh -- run_with BREAK PROBES: the script's status in rc, and what ran in ran
run_with() {
  : > "$D/said"
  rc=0
  (cd "$D/work" && env -i PATH="$D/bin" SAID="$D/said" BREAK="$1" RECAULK_ELECTRON_PROBES="$2" RECAULK_VERSION=1.2.3 \
    /bin/sh "$D/moved") > "$D/out" 2>&1 || rc=$?
  ran="$(xargs < "$D/said")"
}
want() {
  [ "$ran" = "$2" ] || bad "$1: ran '$ran', want '$2': $(cat "$D/out")"
}
run_with '' false
[ "$rc" = 0 ] || bad "nothing fails, and the job does: $(cat "$D/out")"
want "nothing fails" "before install check suites updater"
for probes in true false; do
  last=; [ "$probes" = false ] || last=' probes'
  run_with before "$probes"
  [ "$rc" != 0 ] || bad "the tests before the install fail (probes $probes), and the job is green"
  want "the tests before the install fail" "before install check suites updater$last"
  grep -q 'FAIL.*before the pkg was installed' "$D/out" || bad "the job does not end by saying that the tests before the install failed"
done
for one in install check version suites updater probes; do
  run_with "$one" true
  [ "$rc" != 0 ] || bad "$one fails, and the job is green"
  run_with "before $one" true
  [ "$rc" != 0 ] || bad "the tests before the install fail and so does $one, and the job is green"
  grep -q 'FAIL: the tests before the install exited 3' "$D/out" || bad "$one stops the job, and nothing says that the tests before the install had failed"
done
for one in suites updater "suites updater" "before suites updater"; do
  run_with "$one" true
  [ "$rc" != 0 ] || bad "$one fail after the install, and the job is green"
  want "$one fail" "before install check suites updater probes"
  case " $one " in *" suites "*) grep -q 'FAIL: after the pkg was installed.* run-runtime-tests.sh' "$D/out" || bad "$one fail, and the job does not end by naming the suites" ;; esac
  case " $one " in *" updater "*) grep -q 'FAIL: after the pkg was installed.* launch-updater.sh' "$D/out" || bad "$one fail, and the job does not end by naming the updater" ;; esac
done
mkdir -p "$D/usr/local/mavergreen/recaulk"
run_with '' false
[ "$rc" != 0 ] || bad "a Recaulk is there before the install, and the job is green"
want "a Recaulk is there before the install" ""
[ "$fail" = 0 ] && echo "guest job script OK"
exit "$fail"
