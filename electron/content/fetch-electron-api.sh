#!/bin/sh
# platform: host-agnostic -- curl, and sha256sum or shasum
# spec: electron/content/electron-api.pins -- fetches the electron-api.json of each release the inventory is generated
#       from (about 480 MB in all), which is why they are pinned and not committed
#   usage: sh electron/content/fetch-electron-api.sh OUTDIR
#          OUTDIR/<version>.json   each verified against its pin; one that is already there and right is not fetched
set -eu
[ $# -eq 1 ] || { echo "usage: sh electron/content/fetch-electron-api.sh OUTDIR" >&2; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$1"
out="$(cd "$1" && pwd)"
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi | cut -d' ' -f1; }
grep -v '^#' "$here/electron-api.pins" | while read -r version want; do
  f="$out/$version.json"
  if [ -f "$f" ] && [ "$(sha "$f")" = "$want" ]; then continue; fi
  curl -fsSL --retry 3 -o "$f.part" "https://github.com/electron/electron/releases/download/v$version/electron-api.json" \
    || { echo "fetch-electron-api: could not fetch Electron $version's electron-api.json" >&2; exit 1; }
  got="$(sha "$f.part")"
  [ "$got" = "$want" ] || { echo "fetch-electron-api: Electron $version's electron-api.json is sha256 $got, not the pinned $want" >&2; exit 1; }
  mv "$f.part" "$f"
done
[ $? -eq 0 ] || exit 1
echo "fetch-electron-api: $out has every pinned electron-api.json"
