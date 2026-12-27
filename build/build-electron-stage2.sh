#!/bin/sh
# platform: host-agnostic -- clang22 and the pinned 10.9 SDK on any host
# spec: electron/tests/stage2/run_facts.py -- the programs that measure WebKit for the WKWebView engine, which nothing ships
#   usage: sh build/build-electron-stage2.sh OUTDIR
#          OUTDIR/facts-a.app, OUTDIR/facts-b.app   one program in two bundles, dev.mavergreen.recaulk.facts.a and .b: a main
#                              executable linked as the converted apps' launcher is, which loads facts.dylib from beside itself
#          OUTDIR/poster       the program that posts clicks and drags
#          OUTDIR/js           the runtime's world scripts, when electron/runtime/js has them: F1, F2, F3, F5 and F14 need them, and
#                              selection.py refuses stage2-facts in a build without them
#          OUTDIR/pages, OUTDIR/*.py, OUTDIR/tls.js   what they load, the driver, the servers and the verifier
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -eq 1 ] || { echo "usage: sh build/build-electron-stage2.sh OUTDIR" >&2; exit 2; }
. "$ROOT/build/msc.sh"
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
env="$(sh "$SHIPYARD_SCRIPTS/cc-env.sh" --sh --arch x86_64 "$ROOT/components/clang22")"
eval "$env"
S="$ROOT/electron/tests/stage2"
D="$(mktemp -d "${TMPDIR:-/tmp}/electron-stage2.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT

# spec: build/build-electron-panes.sh -- the launcher's flags: WebKit reads the SDK version the linker writes into this executable
env -i PATH=/usr/bin:/bin "$CC" --no-default-config --target=x86_64-apple-macos10.9 -mmacosx-version-min=10.9 \
  -isysroot "$SDKROOT" -std=c99 -Os -g0 -Wall -Wextra -Werror -pedantic \
  -fuse-ld=lld "--ld-path=$(dirname "$CC")/ld64.lld" -Wl,-headerpad,0x400 -Wl,-dead_strip -Wl,-x \
  "$S/launch.c" -o "$D/facts"
"$CC" $CFLAGS -fblocks -fno-objc-arc -O1 -Wall -Wextra -Werror -Wno-unused-parameter -fvisibility=hidden -dynamiclib \
  -install_name @loader_path/facts.dylib "$S/host.m" "$S/bridge.m" "$S/facts.m" "$S/p1.m" "$S/p5.m" "$S/p6.m" \
  "$ROOT/electron/tests/probes/report.m" -framework Cocoa -framework WebKit -framework Security -o "$D/facts.dylib"
"$CC" $CFLAGS -fblocks -fno-objc-arc -O1 -Wall -Wextra -Werror -Wno-unused-parameter "$S/poster.m" -framework Cocoa -o "$OUT/poster"

# spec: electron/tests/stage2/p1.m -- two apps' stores differ by the bundle's identifier alone
for app in a b; do
  contents="$OUT/facts-$app.app/Contents"
  rm -rf "$OUT/facts-$app.app"
  mkdir -p "$contents/MacOS"
  cp "$D/facts" "$D/facts.dylib" "$contents/MacOS/"
  cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleIdentifier</key><string>dev.mavergreen.recaulk.facts.$app</string>
<key>CFBundleName</key><string>facts-$app</string>
<key>CFBundleExecutable</key><string>facts</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>10.9</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
done
rm -rf "$OUT/pages" "$OUT/js"
cp -R "$S/pages" "$OUT/pages"
cp "$S/run_facts.py" "$S/fact_server.py" "$S/rows.py" "$S/verify.py" "$S/allowed-gaps.json" "$ROOT/electron/tests/panes/tls.js" "$OUT/"
J="$ROOT/electron/runtime/js"
if [ -f "$J/world-common.js" ]; then
  mkdir "$OUT/js"
  cp "$J/clone.js" "$J/world-common.js" "$J/world-page.js" "$J/world-preload.js" "$J/world-private.js" "$J/sandbox-surface.json" "$OUT/js/"
fi
