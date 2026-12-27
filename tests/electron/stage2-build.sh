#!/bin/sh
# platform: host-agnostic -- reads a build; runs none of it, because the programs open windows, post clicks and store things
# spec: build/build-electron-stage2.sh -- what the guest gets is whole, its main executable says SDK 10.9 as the launcher's does,
#       and the two bundles differ in their identifiers alone
#   usage: sh tests/electron/stage2-build.sh DIR    (tests/electron/probes-build.sh runs it on OUTDIR/probes/stage2)
#          sh tests/electron/stage2-build.sh        builds one first, and removes it
set -eu
cd "$(dirname "$0")/../.."
. build/msc.sh
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/stage2-build.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
if [ $# -eq 0 ]; then
  sh build/build-electron-stage2.sh "$D/out"
  set -- "$D/out"
fi
CL="$(sh build/fetch-clang22.sh)"
S=electron/tests/stage2
for f in run_facts.py fact_server.py rows.py verify.py allowed-gaps.json; do
  cmp -s "$S/$f" "$1/$f" || bad "the build's $f is not the checkout's"
done
cmp -s electron/tests/panes/tls.js "$1/tls.js" || bad "the build's tls.js is not the checkout's"
diff -r "$S/pages" "$1/pages" || bad "the build's pages are not the checkout's"
# spec: electron/tests/probes/selection.py whole_stage2 -- a build has all of the world scripts or, before they are written, none
if [ -f electron/runtime/js/world-common.js ]; then
  for f in clone.js world-common.js world-page.js world-preload.js world-private.js sandbox-surface.json; do
    cmp -s "electron/runtime/js/$f" "$1/js/$f" || bad "the build's js/$f is not the checkout's"
  done
else
  [ ! -e "$1/js" ] || bad "the build has js/, and electron/runtime/js has no world scripts"
  echo "stage2-build: no world scripts yet, so F1, F2, F3, F5 and F14 cannot run"
fi
said_sdk() {
  # spec: tests/electron/panes-build.sh -- WebKit turns behaviours on by the SDK the main executable names
  got="$("$CL/bin/llvm-otool" -l "$1" | awk '$1 == "cmd" { min = ($2 == "LC_VERSION_MIN_MACOSX") } min && ($1 == "version" || $1 == "sdk") { printf "%s ", $2 }')"
  [ "$got" = "10.9 10.9 " ] || bad "$1 says version and SDK '$got', not 10.9 for both"
}
if [ -f "$1/poster" ]; then said_sdk "$1/poster"; else bad "the build has no poster"; fi
for app in a b; do
  for f in facts facts.dylib; do
    b="$1/facts-$app.app/Contents/MacOS/$f"
    [ -f "$b" ] || { bad "the build has no facts-$app.app $f"; continue; }
    said_sdk "$b"
    cmp -s "$b" "$1/facts-a.app/Contents/MacOS/$f" || bad "the two bundles' $f differ"
  done
  grep -qF "<key>CFBundleIdentifier</key><string>dev.mavergreen.recaulk.facts.$app</string>" "$1/facts-$app.app/Contents/Info.plist" ||
    bad "facts-$app.app is not dev.mavergreen.recaulk.facts.$app"
done
foreign="$("$CL/bin/llvm-otool" -L "$1/facts-a.app/Contents/MacOS/facts" | sed 1d | grep -v '^[[:space:]]*/usr/lib/libSystem\.B\.dylib ' || :)"
[ -z "$foreign" ] || bad "facts loads more than libSystem: $foreign"
# spec: electron/tests/stage2/guest.h -- each program looks for the marker itself, whoever starts it
for b in "$1/facts-a.app/Contents/MacOS/facts" "$1/facts-a.app/Contents/MacOS/facts.dylib" "$1/poster"; do
  LC_ALL=C grep -qF /usr/local/sbin/guest-macosx-shutdown "$b" || bad "$b does not look for the guest's marker"
done
[ "$fail" = 0 ] && echo 'stage2-build OK'
exit "$fail"
