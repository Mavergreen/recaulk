#!/bin/sh
# platform: host-agnostic
# spec: electron/tests/probes/pins -- fetches on the runner what the probes install in the guest
#   usage: sh build/fetch-electron-probe-inputs.sh OUTDIR
#          OUTDIR/Aqua.WebKit.dmg               verified against its pinned SHA-256
#          OUTDIR/nodejs-<NODE24_TAG>.pkg       verified against that release's SHA256SUMS, and its bin/node
#                                               against the pinned SHA-256 (needs cpio and gzip to unpack)
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -eq 1 ] || { echo "usage: sh build/fetch-electron-probe-inputs.sh OUTDIR" >&2; exit 2; }
. "$ROOT/build/msc.sh"
. "$SHIPYARD_SCRIPTS/mavericks_fetch.sh"
. "$ROOT/electron/tests/probes/pins"
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
shipyard_fetch_verified "$AQUA_WEBKIT_URL" "$AQUA_WEBKIT_SHA256" "$OUT" Aqua.WebKit.dmg
PKG="$(sh "$SHIPYARD_SCRIPTS/fetch-release-pkg.sh" nodejs-24 "$NODE24_TAG" "nodejs-$NODE24_TAG.pkg" "$OUT")"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/probe-inputs.XXXXXX")"
trap 'rm -rf "${tmp:?}"' EXIT
sh "$SHIPYARD_SCRIPTS/pkg_read.sh" expand "$PKG" "$tmp/expanded"
sh "$SHIPYARD_SCRIPTS/pkg_read.sh" payload "$tmp/expanded" dev.mavergreen.nodejs.node24 "$tmp/payload"
node="$tmp/payload/usr/local/mavergreen/node24/bin/node"
if command -v sha256sum >/dev/null 2>&1; then got="$(sha256sum < "$node")"; else got="$(shasum -a 256 < "$node")"; fi
got="${got%% *}"
[ "$got" = "$NODE24_NODE_SHA256" ] || {
  echo "fetch-electron-probe-inputs: $PKG's bin/node is sha256 $got, not the pinned $NODE24_NODE_SHA256" >&2; exit 1; }
echo "fetch-electron-probe-inputs: $OUT is ready"
