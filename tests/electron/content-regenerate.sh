#!/bin/sh
# platform: host-agnostic -- python3, curl and the network; run by hand, never by a suite
# spec: electron/content/generate-inventory.py -- Electron's own files, at their pins, still generate the committed
#       inventory byte for byte, and Electron's sources still say what the defaults table quotes
#   usage: sh tests/electron/content-regenerate.sh [DIR]   DIR keeps the downloads, about 480 MB, for the next run
set -eu
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/content-regenerate.XXXXXX")"
trap 'rm -rf "${work:?}"' EXIT
inputs="${1:-$work/inputs}"
sh electron/content/fetch-electron-api.sh "$inputs"
mkdir "$work/one" "$work/two"
for n in one two; do python3 -B electron/content/generate-inventory.py --inputs "$inputs" --out "$work/$n"; done
diff -r "$work/one" "$work/two" || { echo "FAIL: two runs of the generator differ"; exit 1; }
for f in inventory.json aliases.json; do
  cmp "$work/one/$f" "electron/content/I1-C0/$f" || { echo "FAIL: the pinned inputs do not generate the committed $f"; exit 1; }
done
python3 -B - "$work/one/preference-names.json" <<'PY'
import json
import sys
names = json.load(open(sys.argv[1]))
have = json.load(open("electron/content/I1-C0/preferences.json"))["preferences"]
if names != [{"electron": p["electron"], "name": p["name"]} for p in have]:
    sys.exit("FAIL: the pinned inputs do not generate the committed preferences.json's names")
PY
python3 -B electron/content/check-defaults-sources.py "$inputs"
echo 'content-regenerate OK'
