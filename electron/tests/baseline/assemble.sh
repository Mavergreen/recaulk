#!/bin/sh
# platform: macOS-only -- reads the system WebKit's version with PlistBuddy
# spec: electron/upstream/tests/run.sh -- the same test bundle, from a host and a Node given here instead of the
#       tree's prebuilt and vendor; it neither clears the keychain item nor runs the bundle (guest-baseline.sh does)
#   usage: assemble.sh UPSTREAM HOST NODE OUT.app
#          UPSTREAM holds runtime/js and tests/app. SYSTEM_WEBKIT_PLIST replaces the system WebKit's Info.plist and
#          PLISTBUDDY the reader (test_guest_baseline.py).
set -eu
[ $# -eq 4 ] || { echo "usage: assemble.sh UPSTREAM HOST NODE OUT.app" >&2; exit 2; }
root=$1 host=$2 node=$3 out=$4
case $out in *.app) ;; *) echo "assemble.sh: $out is not a .app path" >&2; exit 2 ;; esac
[ ! -e "$out" ] || { echo "assemble.sh: $out already exists" >&2; exit 2; }

mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources"
cp "$host" "$out/Contents/MacOS/APITest"
chmod +x "$out/Contents/MacOS/APITest"
mkdir -p "$out/Contents/Resources/runtime"
cp -R "$root/runtime/js/." "$out/Contents/Resources/runtime/"
cp -R "$root/tests/app" "$out/Contents/Resources/app"
# spec: electron/upstream/tests/run.sh -- the converter's Node goes in the bundle, as in an app it builds
cp "$node" "$out/Contents/Resources/node"

# spec: electron/upstream/tests/run.sh -- the host checks the WebKit the bundle names, so it names this machine's
webkit_version="$("${PLISTBUDDY:-/usr/libexec/PlistBuddy}" -c 'Print :CFBundleVersion' \
  "${SYSTEM_WEBKIT_PLIST:-/System/Library/Frameworks/WebKit.framework/Versions/Current/Resources/Info.plist}")"

cat > "$out/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>APITest</string>
  <key>CFBundleIdentifier</key><string>dev.electron-webkit.apitest</string>
  <key>CFBundleName</key><string>APITest</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>10.9</string>
  <key>EHRequiredWebKitVersion</key><string>$webkit_version</string>
</dict>
</plist>
PLIST
