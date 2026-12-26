#!/bin/sh
# platform: host-agnostic -- clang22 and the pinned 10.9 SDK on any host
# spec: electron/tests/panes/run_panes.py -- the browser-pane probes, which nothing ships
#   usage: sh build/build-electron-panes.sh OUTDIR
#          OUTDIR/panes.app, OUTDIR/panes-plist.app   the probes: a main executable linked as the converted apps'
#                              launcher is, which loads panes.dylib from beside itself. They differ in Info.plist: the
#                              second asks Aqua WebKit for BlockOrUpgradeMixedContent alone
#          OUTDIR/pages, OUTDIR/*.py, OUTDIR/tls.js   what they load, the driver, the servers and the verifier
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -eq 1 ] || { echo "usage: sh build/build-electron-panes.sh OUTDIR" >&2; exit 2; }
. "$ROOT/build/msc.sh"
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
env="$(sh "$SHIPYARD_SCRIPTS/cc-env.sh" --sh --arch x86_64 "$ROOT/components/clang22")"
eval "$env"
S="$ROOT/electron/tests/panes"
D="$(mktemp -d "${TMPDIR:-/tmp}/electron-panes.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT

# spec: build/build-electron-launcher.sh (branch electron-launcher) -- its flags, but for the dlopen'd library's name and
#       the POSIX extras this file does not need; WebKit reads the SDK version the linker writes into this executable
env -i PATH=/usr/bin:/bin "$CC" --no-default-config --target=x86_64-apple-macos10.9 -mmacosx-version-min=10.9 \
  -isysroot "$SDKROOT" -std=c99 -Os -g0 -Wall -Wextra -Werror -pedantic \
  -fuse-ld=lld "--ld-path=$(dirname "$CC")/ld64.lld" -Wl,-headerpad,0x400 -Wl,-dead_strip -Wl,-x \
  "$S/launch.c" -o "$D/panes"
"$CC" $CFLAGS -fblocks -fno-objc-arc -O1 -Wall -Wextra -Werror -Wno-unused-parameter -fvisibility=hidden -dynamiclib \
  -install_name @loader_path/panes.dylib "$S/probes.m" "$S/host.m" "$S/pixels.c" "$ROOT/electron/tests/probes/report.m" \
  -framework Cocoa -framework WebKit -framework QuartzCore -framework CoreVideo -framework Carbon -framework Security \
  -o "$D/panes.dylib"

for app in panes panes-plist; do
  contents="$OUT/$app.app/Contents"
  rm -rf "$OUT/$app.app"
  mkdir -p "$contents/MacOS"
  cp "$D/panes" "$D/panes.dylib" "$contents/MacOS/"
  # spec: WebKit AquaWebKitSupport/docs/SDK-ALIGNED-BEHAVIORS.md (9625.2.8.11.9.3) -- one behaviour by name
  behaviours=
  [ "$app" = panes ] ||
    behaviours='<key>AquaWebKitSDKAlignedBehaviors</key><dict><key>BlockOrUpgradeMixedContent</key><true/></dict>'
  cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleIdentifier</key><string>dev.mavergreen.recaulk.$app</string>
<key>CFBundleName</key><string>$app</string>
<key>CFBundleExecutable</key><string>panes</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>10.9</string>
<key>NSHighResolutionCapable</key><true/>
$behaviours
</dict></plist>
PLIST
done
rm -rf "$OUT/pages"
cp -R "$S/pages" "$OUT/pages"
cp "$S/run_panes.py" "$S/pane_server.py" "$S/verify_panes.py" "$S/tls.js" "$OUT/"
