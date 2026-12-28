#!/bin/sh
# platform: host-agnostic -- builds wkprobe with clang22 on any host; also runs its modes on 10.9
# spec: build/build-electron-probes.sh -- wkprobe and the baseline's host are x86_64 programs for 10.9 that load
#       only the system's dylibs, and the modes it accepts are the modes verify.py has rules for
#   usage: sh tests/electron/probes-build.sh
#          PROBES_BUILD_OUT, when set, is where the build goes, and it is kept (release.yml packs it for the guest)
set -eu
cd "$(dirname "$0")/../.."
. build/msc.sh
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/probes-build.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM

# spec: tests/electron/probes-verify.sh -- both fail at once without python3, before anything is built
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to read verify.py's RULES"; exit 1; }
OUT="${PROBES_BUILD_OUT:-$D/out}"
sh build/build-electron-probes.sh "$OUT"
CL="$(sh build/fetch-clang22.sh)"
P="$OUT/wkprobe"
for f in wkprobe probes/suites probes/selection.py probes/judge.py probes/guest-lanes.sh probes/guest-prepare.sh probes/guest_dialogs.py probes/fresh_user.py probes/guest-fresh-user.sh probes/runner-fresh-user.sh probes/server.py probes/run-probes.sh probes/verify.py probes/aquawebkit-version probes/pages/selftest/index.html probes/pages/session/index.html \
         probes/pages/bridge-world/index.html probes/pages/bridge-world/frame.html \
         probes/pages/context-bridge/index.html probes/pages/context-bridge/bridge.js \
         probes/pages/context-bridge/attack.js probes/pages/context-bridge/late.html probes/pages/sync-path/index.html \
         probes/pages/sync-path/preload.js probes/pages/sync-path/attack.js probes/pages/sync-path/frame.html \
         probes/pages/sync-path/second.html probes/pages/sync-path/blank.txt probes/pages/storage/index.html \
         probes/pages/storage/popup.html probes/pages/sandbox/index.html wkprobe-a.app/Contents/Info.plist wkprobe-b.app/Contents/Info.plist \
         probes/guest-run.sh probes/guest.pf probes/baseline/electron-webkit-host probes/baseline/assemble.sh \
         probes/baseline/guest-baseline.sh probes/baseline/pins probes/baseline/upstream/runtime/js/bootstrap.js \
         probes/baseline/upstream/tests/app/main.js probes/baseline/check/check-suite.sh \
         probes/baseline/check/suite-inventory.sh probes/baseline/check/expected/checks.tsv \
         probes/baseline/electron-test-host probes/baseline/libelectron-trace.dylib \
         probes/baseline/trace-hooks probes/baseline/trace-hooks-bare probes/baseline/trace_hooks.py \
         probes/unit/download_race probes/unit/window_race probes/unit/main_process probes/unit/engine probes/unit/wk_bridge probes/unit/wk_loads probes/unit/wk_panels probes/unit/host probes/unit/store_identifier \
         probes/baseline/guest-webkit1-suites.sh probes/unit/engine-cases.txt probes/stage2/guest-stage2.sh \
         probes/guest_log.py probes/stage2/launcher probes/stage2/launcher.sha256 probes/stage2/final_loader.py probes/stage2/final_fixtures.py probes/stage2/final_apps.py probes/stage2/run_final.py probes/stage2/verify_final.py probes/stage2/final_stores.py probes/stage2/fact_server.py probes/stage2/pages/store.html probes/stage2/pages/worker.js probes/stage2/allowed-blocks.json \
         probes/unit/run-unit.sh probes/unit/slow_server.py probes/baseline/guest-stage1.sh \
         probes/baseline/stage1.py probes/baseline/bound.py probes/baseline/trace_compare.py \
         probes/baseline/check/expected/varying-lanes.txt probes/baseline/refactored/runtime/js/codec.js \
         probes/baseline/refactored/tests/app/main.js; do
  [ -f "$OUT/$f" ] || bad "the build has no $f"
done

# Both drivers must find the shared writer using only the staged package.
for driver in panes/run_panes stage2/run_final; do
  (cd "$OUT/probes/${driver%/*}" && python3 -B -c "import ${driver##*/}") ||
    bad "cannot import the packaged $driver"
done

# spec: stage2/verify_final.py -- import from the guest package alone, then reject an empty log.
status=0
python3 -B "$OUT/probes/stage2/verify_final.py" /dev/null > "$D/empty" || status=$?
[ "$status" = 1 ] && grep -qx 'named-stores: INCOMPLETE' "$D/empty" &&
  [ "$(tail -1 "$D/empty")" = 'stage2-final: INCOMPLETE' ] || bad "incomplete Stage 2 verifier or wrong verdict on an empty log"

# spec: build/build-electron-probes.sh -- BINARY is x86_64 for 10.9 and loads only what 10.9 provides
for_mavericks() {
  name=${1##*/}
  archs="$("$CL/bin/llvm-lipo" -info "$1" | sed -n 's/.*: //p' | xargs)"
  [ "$archs" = x86_64 ] || bad "$name is $archs, not x86_64 only"
  "$CL/bin/llvm-otool" -l "$1" > "$D/load"
  floor="$(awk '$1 == "cmd" { min = ($2 == "LC_VERSION_MIN_MACOSX") } min && $1 == "version" { print $2 }' "$D/load")"
  [ "$floor" = 10.9 ] || bad "$name's LC_VERSION_MIN_MACOSX is '$floor', not 10.9"
  awk '$1 == "cmd" { dylib = ($2 ~ /_DYLIB$/ && $2 != "LC_ID_DYLIB") } dylib && $1 == "name" { print $2 }' "$D/load" > "$D/dylibs"
  foreign="$(grep -v -e '^/usr/lib/' -e '^/System/Library/Frameworks/' "$D/dylibs" || :)"
  if [ "$1" = "$OUT/probes/stage2/loader/recaulk-electron/core.dylib" ] ||
     [ "$1" = "$OUT/probes/stage2/loader/revision-2/core.dylib" ] ||
     [ "$1" = "$OUT/probes/stage2/loader/named-stores/core.dylib" ]; then
    # spec: tests/electron/core-build.sh -- exactly these two libraries before the system frameworks
    [ "$(head -2 "$D/dylibs" | xargs)" = '@rpath/libnode.137.dylib @rpath/libc++.1.dylib' ] || bad "wrong core dependencies"
    foreign=$(sed 1,2d "$D/dylibs" | grep -v -e '^/usr/lib/' -e '^/System/Library/Frameworks/' || :)
  fi
  [ -z "$foreign" ] || bad "$name loads what 10.9 does not provide: $foreign"
}
for_mavericks "$OUT/probes/baseline/electron-webkit-host"
for_mavericks "$OUT/probes/baseline/electron-test-host"
for_mavericks "$OUT/probes/baseline/libelectron-trace.dylib"
# spec: electron/tests/trace/trace.m -- dyld applies its replacements only from this section, and Node, which
#       inherits the variable that inserts it, must not gain AppKit or WebKit from it
grep -q '^  sectname __interpose$' "$D/load" || bad "libelectron-trace.dylib has no __interpose section"
! grep -q -e '/AppKit\.framework/' -e '/Cocoa\.framework/' -e '/WebKit\.framework/' "$D/dylibs" ||
  bad "libelectron-trace.dylib loads $(grep -e AppKit -e Cocoa -e WebKit "$D/dylibs" | xargs)"
# spec: electron/tests/trace/trace.m -- it sees the host's socket close, and dyld replaces that call, only where close
#       is libSystem's: clang22's default config links Recaulk's own _close in (measured 2026-12-25)
for f in electron-webkit-host electron-test-host libelectron-trace.dylib; do
  "$CL/bin/llvm-nm" -u --just-symbol-name "$OUT/probes/baseline/$f" > "$D/undefined"
  grep -qx _close "$D/undefined" || bad "$f does not take _close from libSystem"
done
for_mavericks "$OUT/probes/baseline/trace-hooks"
for_mavericks "$OUT/probes/baseline/trace-hooks-bare"
for f in download_race window_race main_process engine wk_bridge wk_loads wk_panels host store_identifier; do
  for_mavericks "$OUT/probes/unit/$f"
done
for_mavericks "$OUT/probes/panes/panes.app/Contents/MacOS/panes.dylib"
for_mavericks "$OUT/probes/stage2/facts-a.app/Contents/MacOS/facts.dylib"
for_mavericks "$OUT/probes/stage2/poster"
for_mavericks "$OUT/probes/stage2/launcher"
digest=$(python3 -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$OUT/probes/stage2/launcher")
grep -q "^$digest " electron/launcher/launcher.sha256 || bad "unreviewed Stage 2 launcher $digest"
cmp -s electron/launcher/launcher.sha256 "$OUT/probes/stage2/launcher.sha256" || bad "wrong launcher pins"
plan=$(python3 -B "$OUT/probes/selection.py" plan)
fixture="$OUT/probes/stage2/loader"
if printf '%s\n' "$plan" | grep -q "^final='[1-9]"; then
  node="$fixture/prefixes/node24"
  [ -x "$node/bin/node" ] && [ -s "$node/lib/libnode.137.dylib" ] || bad "missing fixture Node"
  python3 -B -c 'import json, sys
with open(sys.argv[1]) as f:
    sys.exit(0 if json.load(f)["release"] == sys.argv[2] else 1)' "$node/share/node/embedding.json" "$(cat components/node24/version)" ||
    bad "the app needs its own pinned Node"
  cxx="$fixture/prefixes/libcxx22"
  [ -f "$cxx/mavergreen.plist" ] && [ -s "$cxx/lib/libc++.1.dylib" ] && [ -s "$cxx/lib/libc++abi.1.dylib" ] ||
    bad "missing fixture libcxx22"
  # The guest's WebKit1 baseline uses a different Node. Resolve all three images within this fixture.
  check_fixture_paths() {
    got=$("$CL/bin/llvm-otool" -l "$1" | awk '$1 == "cmd" { r = ($2 == "LC_RPATH") } r && $1 == "path" { print $2 }' | xargs)
    [ "$got" = "$2" ] || bad "$1 has unexpected run paths: $got"
  }
  check_fixture_paths "$node/bin/node" '/usr/local/mavergreen/openssl35/lib @executable_path/../../libcxx22/lib @executable_path/../lib'
  check_fixture_paths "$node/lib/libnode.137.dylib" '/usr/local/mavergreen/openssl35/lib @loader_path/../../libcxx22/lib'
  python3 -B tests/electron/check-cells.py "$fixture" "$OUT/probes/stage2/launcher" || bad "invalid converted fixture"
  contents="$fixture/Some.app/Contents"
  cmp -s "$OUT/probes/stage2/launcher" "$contents/MacOS/z" || bad "fixture launcher differs"
  for f in Info.plist Resources/app.asar/main.js Resources/drydock-electron/receipt.json Resources/drydock-electron/receipt.json.sha256; do
    [ -s "$contents/$f" ] || bad "launcher fixture lacks $f"
  done
  for app in a b; do
    contents="$fixture/$app.app/Contents"
    cmp -s "$OUT/probes/stage2/launcher" "$contents/MacOS/z" || bad "wrong launcher for $app"
    grep -Fq "<string>dev.mavergreen.test.store.$app</string>" "$contents/Info.plist" || bad "wrong bundle id for $app"
    cmp -s electron/tests/loader/store-app.js "$contents/Resources/app.asar/main.js" || bad "wrong storage program for $app"
  done
  contents="$fixture/named.app/Contents"
  cmp -s "$OUT/probes/stage2/launcher" "$contents/MacOS/z" || bad "wrong named-store launcher"
  cmp -s electron/tests/loader/named-stores.js "$contents/Resources/app.asar/main.js" || bad "wrong named-store program"
  for lib in recaulk-electron revision-2 named-stores; do
    check_fixture_paths "$fixture/$lib/core.dylib" '@loader_path/prefixes/node24/lib @loader_path/prefixes/libcxx22/lib'
    for image in runtime core; do
      b="$fixture/$lib/$image.dylib"
      for_mavericks "$b"
      LC_ALL=C grep -aq loader-test-presentation "$b" || bad "no test content in $image"
      LC_ALL=C grep -aqF 'recaulk:electron/tests/stage2/fixtures/a1/main.js#browser-window-bridge' "$b" || bad "no cell fixtures in $image"
      if "$CL/bin/llvm-nm" -u "$b" | grep -q CFUserNotification; then bad "fixture can display a dialog"; fi
    done
  done
  for image in runtime core; do
    if cmp -s "$fixture/recaulk-electron/$image.dylib" "$fixture/revision-2/$image.dylib"; then bad "unchanged $image across revisions"; fi
  done
elif [ -e "$fixture" ]; then
  bad "launcher fixture outside stage2-final"
fi
for_mavericks "$P"
grep -q '^/System/Library/Frameworks/WebKit\.framework/' "$D/dylibs" || bad "wkprobe does not link WebKit"

# spec: electron/tests/baseline/CMakeLists.txt -- the host is upstream's own code, linked without clang22's default
#       config, so it defines nothing Recaulk's archives define
set -- "$CL"/lib/librecaulk*.a
[ -f "$1" ] || bad "clang22 at $CL has no librecaulk*.a to compare the host with"
"$CL/bin/llvm-nm" -g --defined-only --just-symbol-name "$@" 2>/dev/null | grep -v -e '^$' -e ':$' | LC_ALL=C sort -u > "$D/recaulk"
[ -s "$D/recaulk" ] || bad "llvm-nm read no symbol from $*"
"$CL/bin/llvm-nm" -g --defined-only --just-symbol-name "$OUT/probes/baseline/electron-webkit-host" | LC_ALL=C sort -u > "$D/host"
[ -s "$D/host" ] || bad "llvm-nm read no symbol from electron-webkit-host"
shared="$(LC_ALL=C comm -12 "$D/recaulk" "$D/host" | head -n 5 | xargs)"
[ -z "$shared" ] || bad "electron-webkit-host defines what Recaulk's archives define: $shared"

# spec: tests/electron/suite-inventory.sh -- the guest's check-suite.sh reads expected/suites.txt through a stand-in,
#       as the guest has no git; here the real inventory holds that file to the pinned sources. It needs node and the
#       pinned upstream commit in this checkout: CI's build job has both (fetch-depth 0; node ran
#       test_guest_baseline.py unskipped in run 51723460031),
#       so there a missing one fails; elsewhere (a git archive copy) it says it did not run
pin="$(sed -n "s/^const pin = '\([0-9a-f]*\)';\$/\1/p" tests/electron/suite-inventory.sh)"
[ -n "$pin" ] || bad "suite-inventory.sh names no pinned upstream commit"
if command -v node >/dev/null 2>&1 && git cat-file -e "$pin^{commit}" 2>/dev/null; then
  sh tests/electron/suite-inventory.sh > "$D/suites" || bad "suite-inventory.sh exited $?"
  cmp -s "$D/suites" "$OUT/probes/baseline/check/expected/suites.txt" ||
    bad "the guest's expected/suites.txt is not what suite-inventory.sh derives from the pinned sources"
  [ "$(sh "$OUT/probes/baseline/check/suite-inventory.sh")" = "$(cat "$D/suites")" ] ||
    bad "the guest's suite-inventory.sh does not print the inventory"
elif [ -n "${CI:-}" ]; then
  bad "suite-inventory.sh needs node and the pinned upstream commit, and CI has them"
else
  echo "probes-build: suite-inventory.sh not run: it needs node and the pinned upstream commit in a git checkout"
fi
grep -q -e '^/System/Library/Frameworks/Cocoa\.framework/' -e '^/System/Library/Frameworks/AppKit\.framework/' "$D/dylibs" ||
  bad "wkprobe links neither Cocoa nor AppKit"

sh tests/electron/panes-build.sh "$OUT/probes/panes" || bad "the browser-pane probes are not as the guest needs them"
sh tests/electron/stage2-build.sh "$OUT/probes/stage2" || bad "stage 2's programs are not as the guest needs them"

# spec: electron/tests/probes/verify.py apart_by_app -- one executable in two bundles that differ in identifier
for app in a b; do
  cmp -s "$P" "$OUT/wkprobe-$app.app/Contents/MacOS/wkprobe" || bad "wkprobe-$app.app does not hold wkprobe"
  grep -q "<key>CFBundleIdentifier</key><string>dev\.mavergreen\.recaulk\.probe\.$app</string>" \
    "$OUT/wkprobe-$app.app/Contents/Info.plist" || bad "wkprobe-$app.app is not dev.mavergreen.recaulk.probe.$app"
  grep -q '<key>CFBundleInfoDictionaryVersion</key><string>6\.0</string>' "$OUT/wkprobe-$app.app/Contents/Info.plist" ||
    bad "wkprobe-$app.app's Info.plist has no CFBundleInfoDictionaryVersion 6.0"
done
grep -q 'wkprobe wkprobe-a\.app wkprobe-b\.app probes' .github/workflows/release.yml ||
  bad "release.yml's electron-probes artifact does not carry both bundles"

# spec: electron/tests/probes/probe.m "modes begin" -- the table wkprobe dispatches from is the set it accepts
sed -n '/^\/\/ modes begin/,/^\/\/ modes end/s/^ *{@"\([^"]*\)".*/\1/p' electron/tests/probes/probe.m | sort > "$D/modes"
[ -s "$D/modes" ] || bad "probe.m's mode table lists no mode"
python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import verify; print("\n".join(sorted(verify.RULES)))' \
  "$OUT/probes" > "$D/rules"
cmp -s "$D/modes" "$D/rules" || bad "wkprobe accepts [$(tr '\n' ' ' < "$D/modes")] and verify.py has rules for [$(tr '\n' ' ' < "$D/rules")]"

release="$(uname -r)"
if [ "$(uname -s)" = Darwin ] && [ "${release%%.*}" = 13 ]; then
  # spec: electron/tests/trace/trace_hooks.py -- under the guest's Python
  /usr/bin/python -B "$OUT/probes/baseline/trace_hooks.py" "$OUT/probes/baseline" || bad "trace_hooks.py exited $?"
  # spec: electron/tests/unit/run-unit.sh -- those that show no window; the races run in the guest
  sh "$OUT/probes/unit/run-unit.sh" "$OUT/probes/unit" main_process engine host || bad "run-unit.sh exited $?"
  sh "$OUT/probes/run-probes.sh" $(cat "$D/modes") > "$D/log" || bad "run-probes.sh exited $?"
  cat "$D/log"
  # spec: electron/tests/probes/verify.py -- session passes only with the pinned WebKit and a run only with the
  #       guest's lane line, so here every mode must report and only selftest must pass
  while read -r mode; do
    grep -q "^ELECTRON-PROBE {.*\"mode\":\"$mode\"" "$D/log" || bad "$mode printed no report of its own"
  done < "$D/modes"
  # spec: electron/tests/probes/verify.py unfinished -- "page did not load" is excused only when session in the
  #       same run loaded no page either
  python3 -B "$OUT/probes/verify.py" "$D/log" --unfinished || bad "a mode did not finish"
  python3 -B "$OUT/probes/verify.py" "$D/log" > "$D/verdicts" || :
  cat "$D/verdicts"
  grep -qx 'selftest: PASS' "$D/verdicts" || bad "the built probe's selftest does not pass"
  grep -qx 'server: PASS' "$D/verdicts" || bad "server.py did not last the run"
  webkit=/System/Library/Frameworks/WebKit.framework/Versions/A/WebKit
  mapped="$("$CL/bin/llvm-otool" -L "$webkit" | sed -n "s|^.$webkit (.*current version \([0-9.]*\))\$|\1|p")"
  [ -n "$mapped" ] && grep -q "\"mapped_current_version\":\"$mapped\"" "$D/log" ||
    bad "wkprobe does not report the mapped WebKit's current version, $mapped"
  # spec: electron/tests/probes/probe.m "restart_needed" -- here the session holds and WebKit is not the pin,
  #       so the installer's request is what decides
  aw="$(sed -n 's/^VERSION=//p' components/aquawebkit/version)"
  if ! grep -qF "\"version\":\"$aw\"" "$D/log"; then
    for printed in 1:true 0:false; do
      ELECTRON_RESTART_PRINTED="${printed%:*}" sh "$OUT/probes/run-probes.sh" session > "$D/restart" || bad "run-probes.sh exited $?"
      grep -q "\"restart_needed\":{\"value\":${printed#*:}}" "$D/restart" ||
        bad "with ELECTRON_RESTART_PRINTED=${printed%:*}, restart_needed is not ${printed#*:}"
    done
  fi
  status=0
  "$P" --mode no-such-mode --origin-a http://127.0.0.1:1 --origin-b http://127.0.0.1:2 --out "$D/none" 2>/dev/null || status=$?
  [ "$status" = 2 ] && [ ! -e "$D/none" ] || bad "wkprobe accepted a mode its table does not list (exit $status)"
else
  echo "probes-build: not 10.9, so wkprobe was built and not run"
fi
[ "$fail" = 0 ] && echo 'probes-build OK'
exit "$fail"
