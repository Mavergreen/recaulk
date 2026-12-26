#!/bin/sh
# platform: host-agnostic -- python3, curl, cpio and gzip, and the network; run by hand, never by a suite
# spec: electron/content/make-node-exports.sh -- each released Node that any content's requirements.json has still gives its committed
#       list, byte for byte. About 37 MB for each, deleted at the end
#   usage: sh tests/electron/node-exports-regenerate.sh
set -eu
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/node-exports-regenerate.XXXXXX")"
trap 'rm -rf "${work:?}"' EXIT
python3 -B -c 'import glob, json
print(*sorted({n["floor"] for f in glob.glob("electron/content/I1-C*/requirements.json") for n in json.load(open(f))["node"]}), sep="\n")' > "$work/floors"
[ -s "$work/floors" ] || { echo "FAIL: requirements.json has no Node"; exit 1; }
while read -r floor; do
  sh electron/content/make-node-exports.sh "$floor" "$work" < /dev/null
  cmp "$work/$floor.txt" "electron/content/node-exports/$floor.txt" || { echo "FAIL: $floor doesn't give the committed list"; exit 1; }
done < "$work/floors"
echo 'node-exports-regenerate OK'
