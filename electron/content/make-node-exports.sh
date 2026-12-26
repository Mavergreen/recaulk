#!/bin/sh
# platform: host-agnostic -- python3, curl, cpio and gzip, and the network
# spec: electron/content/schemas/requirements-schema.json, rule imports -- writes what the libnode of a Node release exports
#   usage: sh electron/content/make-node-exports.sh RELEASE OUTDIR
#          RELEASE is a floor, such as 24.24.0-mavericks.15; the result is OUTDIR/RELEASE.txt
#          The release's pkg, about 37 MB, is verified against its SHA256SUMS, and is deleted at the end
set -eu
[ $# -eq 2 ] || { echo "usage: sh electron/content/make-node-exports.sh RELEASE OUTDIR" >&2; exit 2; }
release=$1
here="$(cd "$(dirname "$0")" && pwd)"
out="$(cd "$2" && pwd)"
. "$here/../../build/msc.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/node-exports.XXXXXX")"
trap 'rm -rf "${work:?}"' EXIT
product="node${release%%.*}"
MAVERGREEN_PKG_CACHE="$work/cache" sh "$SHIPYARD_SCRIPTS/fetch_product_pkg.sh" --asset "nodejs-$release.pkg" \
  "$product" "$release" "$work/$product" >&2
library="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["dylib"])' "$work/$product/share/node/embedding.json")"
python3 -I "$here/list-exports.py" "$work/$product/$library" > "$work/list"
cp "$work/list" "$out/$release.txt"
echo "make-node-exports: $out/$release.txt has $(wc -l < "$out/$release.txt" | tr -d ' ') names"
