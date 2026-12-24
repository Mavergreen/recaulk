#!/bin/sh
# platform: host-agnostic -- clang22 and the pinned 10.9 SDK on any host
# spec: electron/tests/probes/run-probes.sh -- the Electron runtime's stage-0 probes, which nothing ships
#   usage: sh build/build-electron-probes.sh OUTDIR
#          OUTDIR/wkprobe          the probe binary, x86_64 for 10.9
#          OUTDIR/wkprobe-a.app    the same binary in two bundles, dev.mavergreen.recaulk.probe.a and .b, which
#          OUTDIR/wkprobe-b.app    mode storage runs: WebKit keys an app's default store by its bundle
#          OUTDIR/probes/          the driver, the server, its pages and the verifier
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
"$CC" $CFLAGS -fblocks -fno-objc-arc -O1 -Wall -Wextra -Werror -Wno-unused-parameter \
  "$S/probe.m" "$S/report.m" -framework Cocoa -framework WebKit -o "$OUT/wkprobe"
cp "$S/server.py" "$S/run-probes.sh" "$S/verify.py" "$S/guest-run.sh" "$S/guest.pf" "$OUT/probes/"
cp -R "$S/pages" "$OUT/probes/pages"
for app in a b; do
  contents="$OUT/wkprobe-$app.app/Contents"
  rm -rf "$OUT/wkprobe-$app.app"
  mkdir -p "$contents/MacOS"
  cp "$OUT/wkprobe" "$contents/MacOS/wkprobe"
  cat > "$contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.mavergreen.recaulk.probe.$app</string>
<key>CFBundleName</key><string>wkprobe-$app</string>
<key>CFBundleExecutable</key><string>wkprobe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>10.9</string>
<key>LSUIElement</key><true/>
</dict></plist>
EOF
done
