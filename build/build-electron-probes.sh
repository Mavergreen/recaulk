#!/bin/sh
# platform: host-agnostic -- clang22 and the pinned 10.9 SDK on any host
# spec: electron/tests/probes/run-probes.sh -- the Electron runtime's stage-0 probes, which nothing ships
#   usage: sh build/build-electron-probes.sh OUTDIR
#          OUTDIR/wkprobe          the probe binary, x86_64 for 10.9
#          OUTDIR/wkprobe-a.app    the same binary in two bundles, dev.mavergreen.recaulk.probe.a and .b, which
#          OUTDIR/wkprobe-b.app    mode storage runs: WebKit keys an app's default store by its bundle
#          OUTDIR/probes/          the driver, the server, its pages and the verifier, and as aquawebkit-version
#                                  components/aquawebkit/version, which the verifier reads
#          OUTDIR/probes/panes/    the browser-pane probes (build/build-electron-panes.sh)
#          OUTDIR/probes/stage2/   what measures WebKit for the WKWebView engine (build/build-electron-stage2.sh)
#          OUTDIR/probes/baseline/ what the upstream suites' baseline runs in the guest (electron/tests/baseline):
#                                  the upstream host built from electron/upstream, its JavaScript and test app,
#                                  and the report checker; also electron-test-host, built from
#                                  electron/runtime, and libelectron-trace.dylib, which traces either host,
#                                  with its test, trace_hooks.py, and the two programs that runs;
#                                  and what a stage-1 lane adds: its driver, the trace comparer, and in refactored/
#                                  electron/runtime's JavaScript beside the same test app
#          OUTDIR/probes/unit/     the unit programs of electron/tests/unit, with run-unit.sh and slow_server.py
#          OUTDIR/probes/suites    what the guest runs (electron/tests/probes/selection.py, which also says what stage 4's
#                                  programs must put at OUTDIR/probes/node/ here)
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -eq 1 ] || { echo "usage: sh build/build-electron-probes.sh OUTDIR" >&2; exit 2; }
. "$ROOT/build/msc.sh"
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
# spec: tests/electron/probes-build.sh -- clang22's default config stays, so wkprobe links Recaulk as any
#       family binary does
env="$(sh "$SHIPYARD_SCRIPTS/cc-env.sh" --sh --arch x86_64 "$ROOT/components/clang22")"
eval "$env"
S="$ROOT/electron/tests/probes"
rm -rf "$OUT/probes"
mkdir -p "$OUT/probes"
cp "$S/guest_log.py" "$S/server.py" "$S/run-probes.sh" "$S/verify.py" "$S/selection.py" "$S/judge.py" "$S/guest-run.sh" \
  "$S/guest-lanes.sh" "$S/guest-prepare.sh" "$S/guest_dialogs.py" "$S/guest.pf" "$S/suites" \
  "$S/fresh_user.py" "$S/guest-fresh-user.sh" "$S/runner-fresh-user.sh" "$OUT/probes/"
cp "$ROOT/components/aquawebkit/version" "$OUT/probes/aquawebkit-version"
# spec: electron/tests/probes/verify.py pinned_webkit -- probe.m tests the two versions verify.py derives, so the
#       pin has one reader
pinned="$(python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import verify
if verify.AQUA_WEBKIT is None or verify.AQUA_WEBKIT_MAPPED is None: sys.exit(1)
print("%s %s" % (verify.AQUA_WEBKIT, verify.AQUA_WEBKIT_MAPPED))' "$OUT/probes")" ||
  { echo "build-electron-probes: verify.py derives no Aqua WebKit version from components/aquawebkit/version" >&2; exit 1; }
"$CC" $CFLAGS -fblocks -fno-objc-arc -O1 -Wall -Wextra -Werror -Wno-unused-parameter \
  -DAQUA_WEBKIT="@\"${pinned% *}\"" -DAQUA_WEBKIT_MAPPED="@\"${pinned#* }\"" \
  "$S/probe.m" "$S/report.m" -framework Cocoa -framework WebKit -o "$OUT/wkprobe"
cp -R "$S/pages" "$OUT/probes/pages"
sh "$ROOT/build/build-electron-panes.sh" "$OUT/probes/panes"
sh "$ROOT/build/build-electron-stage2.sh" "$OUT/probes/stage2"
sh "$ROOT/build/build-electron-launcher.sh" "$OUT/probes/stage2/launcher"

# spec: electron/tests/baseline/CMakeLists.txt -- the host is upstream's own code, so it takes neither clang22's
#       default config nor Recaulk; configured as build/build-updater.sh configures its CMake build
CL="$(sh "$ROOT/build/fetch-clang22.sh")"
if [ "$(uname -s)" = Linux ]; then SC="$(command -v cmake)" || { echo "build-electron-probes: no cmake on PATH" >&2; exit 1; }
else SC="$(command -v shipyard-cmake || echo /usr/local/mavergreen/bin/shipyard-cmake)"; fi
SY="$(dirname "$SHIPYARD_SCRIPTS")"
B="$(mktemp -d "${TMPDIR:-/tmp}/electron-host.XXXXXX")"
trap 'rm -rf "${B:?}"' EXIT
configure() {
  "$SC" -S "$1" -B "$2" -DCMAKE_TOOLCHAIN_FILE="$SY/MavericksToolchain.cmake" \
    -DCMAKE_OSX_ARCHITECTURES=x86_64 \
    -DCMAKE_OBJC_COMPILER="$CC" -DCMAKE_OBJC_COMPILER_TARGET=x86_64-apple-macos10.9 \
    -DCMAKE_OBJC_FLAGS=--no-default-config -DCMAKE_EXE_LINKER_FLAGS="-fuse-ld=lld --ld-path=$CL/bin/ld64.lld" \
    -DCMAKE_SHARED_LINKER_FLAGS="-fuse-ld=lld --ld-path=$CL/bin/ld64.lld" >&2
}
configure "$ROOT/electron/tests/baseline" "$B"
"$SC" --build "$B" --target electron-webkit-host --target electron-test-host --target electron-trace \
  --target trace-hooks --target trace-hooks-bare >&2
H="$OUT/probes/baseline"
mkdir -p "$H/upstream/runtime" "$H/upstream/tests" "$H/check"
cp "$B/electron-webkit-host" "$B/electron-test-host" "$B/libelectron-trace.dylib" "$B/trace-hooks" "$B/trace-hooks-bare" \
  "$ROOT/electron/tests/trace/trace_hooks.py" "$H/"
cp -R "$ROOT/electron/upstream/runtime/js" "$H/upstream/runtime/js"
cp -R "$ROOT/electron/upstream/tests/app" "$H/upstream/tests/app"
for f in assemble.sh guest-baseline.sh guest-webkit1-suites.sh guest-stage1.sh stage1.py bound.py; do
  cp "$ROOT/electron/tests/baseline/$f" "$H/"
done
cp "$ROOT/electron/tests/trace/trace_compare.py" "$S/pins" "$H/"
mkdir -p "$H/refactored/runtime" "$H/refactored/tests"
cp -R "$ROOT/electron/runtime/js" "$H/refactored/runtime/js"
cp -R "$ROOT/electron/upstream/tests/app" "$H/refactored/tests/app"
cp "$ROOT/tests/electron/check-suite.sh" "$H/check/"
cp -R "$ROOT/tests/electron/expected" "$H/check/expected"
# spec: tests/electron/suite-inventory.sh -- it prints expected/suites.txt after holding the sources to the pin with
#       git, which the guest lacks; there check-suite.sh reads the reviewed file
cat > "$H/check/suite-inventory.sh" <<'EOF'
#!/bin/sh
# platform: host-agnostic
exec cat "$(dirname "$0")/expected/suites.txt"
EOF

# spec: electron/tests/unit/CMakeLists.txt -- the refactored host's own sources, so linked as the hosts are
U="$ROOT/electron/tests/unit"
configure "$U" "$B/unit"
"$SC" --build "$B/unit" >&2
mkdir -p "$OUT/probes/unit"
for f in download_race window_race main_process engine wk_bridge wk_loads wk_panels host store_identifier; do
  cp "$B/unit/$f" "$OUT/probes/unit/"
done
cp "$U/run-unit.sh" "$U/slow_server.py" "$U/engine-cases.txt" "$OUT/probes/unit/"
A="$ROOT/electron/tests/stage2"
for file in guest-stage2.sh run_final.py verify_final.py final_cells.py final_fixtures.py final_units.py final_loader.py final_apps.py final_stores.py final_verdict.py \
            genuine.pins bridge-cases.json allowed-blocks.json required-slugs.json expected-differences.json; do
  cp "$A/$file" "$OUT/probes/stage2/"
done
cp "$ROOT/electron/launcher/launcher.sha256" "$OUT/probes/stage2/"
# Only the acceptance dispatch needs the pinned Node libraries and a test-only C=1.
plan=$(python3 -B "$OUT/probes/selection.py" plan)
if printf '%s\n' "$plan" | grep -q "^final='[1-9]"; then
  sh "$ROOT/build/electron-final-app.sh" "$OUT/probes/stage2"
fi
if [ -d "$A/expected" ]; then cp -R "$A/expected" "$OUT/probes/stage2/expected"; fi

for app in a b; do
  contents="$OUT/wkprobe-$app.app/Contents"
  rm -rf "$OUT/wkprobe-$app.app"
  mkdir -p "$contents/MacOS"
  cp "$OUT/wkprobe" "$contents/MacOS/wkprobe"
  cat > "$contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleIdentifier</key><string>dev.mavergreen.recaulk.probe.$app</string>
<key>CFBundleName</key><string>wkprobe-$app</string>
<key>CFBundleExecutable</key><string>wkprobe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>10.9</string>
<key>LSUIElement</key><true/>
</dict></plist>
EOF
done
