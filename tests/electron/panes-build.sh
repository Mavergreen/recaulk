#!/bin/sh
# platform: host-agnostic -- reads a build; runs none of it, because the probes open windows and take the keyboard
# spec: build/build-electron-panes.sh -- what the guest gets is whole, its main executable says SDK 10.9 as the launcher's
#       does, and the modes it accepts are those run_panes.py runs and verify_panes.py judges
#   usage: sh tests/electron/panes-build.sh DIR    (tests/electron/probes-build.sh runs it on OUTDIR/probes/panes)
#          sh tests/electron/panes-build.sh        builds one first, and removes it
set -eu
cd "$(dirname "$0")/../.."
. build/msc.sh
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/panes-build.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
if [ $# -eq 0 ]; then
  sh build/build-electron-panes.sh "$D/out"
  set -- "$D/out"
fi
CL="$(sh build/fetch-clang22.sh)"
S=electron/tests/panes
for f in run_panes.py pane_server.py verify_panes.py tls.js; do
  cmp -s "$S/$f" "$1/$f" || bad "the build's $f is not the checkout's"
done
diff -r "$S/pages" "$1/pages" || bad "the build's pages are not the checkout's"
for app in panes panes-plist; do
  for f in panes panes.dylib; do
    b="$1/$app.app/Contents/MacOS/$f"
    [ -f "$b" ] || { bad "the build has no $app.app $f"; continue; }
    # spec: build/build-electron-launcher.sh (branch electron-launcher) -- WebKit's RuntimeApplicationChecksCocoa.mm turns behaviours on by the SDK named here
    got="$("$CL/bin/llvm-otool" -l "$b" | awk '$1 == "cmd" { min = ($2 == "LC_VERSION_MIN_MACOSX") } min && ($1 == "version" || $1 == "sdk") { printf "%s ", $2 }')"
    [ "$got" = "10.9 10.9 " ] || bad "$app.app's $f says version and SDK '$got', not 10.9 for both"
    cmp -s "$b" "$1/panes.app/Contents/MacOS/$f" || bad "the two bundles' $f differ"
  done
done
foreign="$("$CL/bin/llvm-otool" -L "$1/panes.app/Contents/MacOS/panes" | sed 1d | grep -v '^[[:space:]]*/usr/lib/libSystem\.B\.dylib ' || :)"
[ -z "$foreign" ] || bad "panes loads more than libSystem: $foreign"
key='<key>AquaWebKitSDKAlignedBehaviors</key><dict><key>BlockOrUpgradeMixedContent</key><true/></dict>'
grep -qxF "$key" "$1/panes-plist.app/Contents/Info.plist" || bad "panes-plist.app does not ask for BlockOrUpgradeMixedContent"
! grep -q AquaWebKitSDKAlignedBehaviors "$1/panes.app/Contents/Info.plist" || bad "panes.app asks for a behaviour by name"
# spec: electron/tests/panes/probes.m "modes begin"
sed -n '/^\/\/ modes begin/,/^\/\/ modes end/s/^ *{"\([^"]*\)".*/\1/p' "$S/probes.m" | LC_ALL=C sort > "$D/modes"
python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import run_panes, verify_panes
assert set(verify_panes.PARTS) == set(m for m, _, _ in run_panes.RUNS)
print("\n".join(sorted(verify_panes.PARTS)))' "$S" > "$D/judged"
cmp -s "$D/modes" "$D/judged" || bad "panes accepts [$(xargs < "$D/modes")] and verify_panes.py judges [$(xargs < "$D/judged")]"
# spec: electron/tests/panes/verify_panes.py -- in the guest it finds the pinned WebKit through probes/verify.py beside it
[ "$fail" = 0 ] && echo 'panes-build OK'
exit "$fail"
