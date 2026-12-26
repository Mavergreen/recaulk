#!/bin/sh
# platform: host-agnostic -- curl, unzip, and sha256sum or shasum
# spec: electron/tests/stage2/genuine.pins -- fetches one pinned Electron and prints the path of its executable
#   usage: sh electron/tests/stage2/fetch-genuine.sh VERSION ARCH OUTDIR
#          OUTDIR/<version>/Electron.app   unpacked only once the zip matches its pin; OUTDIR/<version> must not exist
set -eu
[ $# -eq 3 ] || { echo "usage: sh electron/tests/stage2/fetch-genuine.sh VERSION ARCH OUTDIR" >&2; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"
base="${ELECTRON_RELEASES:-https://github.com/electron/electron/releases/download}"
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi | cut -d' ' -f1; }
want="$(awk -v v="$1" -v a="$2" '$1 == v && $2 == a { print $3 }' "$here/genuine.pins")"
[ -n "$want" ] || { echo "fetch-genuine: no pin for Electron $1 $2 in genuine.pins" >&2; exit 1; }
mkdir -p "$3"
out="$(cd "$3" && pwd)/$1"
mkdir "$out"
zip="$out/electron-v$1-darwin-$2.zip"
curl -fsSL --retry 3 -o "$zip" "$base/v$1/electron-v$1-darwin-$2.zip" \
  || { echo "fetch-genuine: could not fetch Electron $1 $2" >&2; exit 1; }
got="$(sha "$zip")"
[ "$got" = "$want" ] || { echo "fetch-genuine: Electron $1 $2 is sha256 $got, not the pinned $want" >&2; exit 1; }
unzip -q "$zip" -d "$out"
rm "$zip"
[ -x "$out/Electron.app/Contents/MacOS/Electron" ] || { echo "fetch-genuine: no Electron.app in the zip" >&2; exit 1; }
echo "$out/Electron.app/Contents/MacOS/Electron"
