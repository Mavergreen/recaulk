#!/bin/sh
# platform: host-agnostic
# spec: electron/tests/probes/pins, components/aquawebkit/version -- fetches on the runner what the probes install
#       in the guest
#   usage: sh build/fetch-electron-probe-inputs.sh OUTDIR
#          OUTDIR/Aqua.WebKit.dmg               the release components/aquawebkit/version's VERSION names,
#                                               verified against its SHA256
#          OUTDIR/nodejs-<NODE24_TAG>.pkg       verified against that release's SHA256SUMS, and its bin/node
#                                               against the pinned SHA-256 (needs cpio and gzip to unpack)
#          OUTDIR/openssl35-<tag>.pkg           what that node24 pkg requires, each against its pinned SHA-256
#          OUTDIR/ca-certs-<tag>.pkg
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -eq 1 ] || { echo "usage: sh build/fetch-electron-probe-inputs.sh OUTDIR" >&2; exit 2; }
. "$ROOT/build/msc.sh"
. "$SHIPYARD_SCRIPTS/mavericks_fetch.sh"
. "$ROOT/electron/tests/probes/pins"
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
# spec: SKILL.md "components/aquawebkit/version" -- the URL is built from VERSION, so a Renovate bump that moves
#       VERSION alone fails here until SHA256 is updated
aw="$ROOT/components/aquawebkit/version"
AQUA_WEBKIT_VERSION="$(sed -n 's/^VERSION=//p' "$aw")"
AQUA_WEBKIT_SHA256="$(sed -n 's/^SHA256=//p' "$aw")"
[ -n "$AQUA_WEBKIT_VERSION" ] && [ -n "$AQUA_WEBKIT_SHA256" ] || {
  echo "fetch-electron-probe-inputs: $aw needs both VERSION= and SHA256=" >&2; exit 1; }
shipyard_fetch_verified "https://github.com/Wowfunhappy/WebKit/releases/download/$AQUA_WEBKIT_VERSION/Aqua.WebKit.dmg" \
  "$AQUA_WEBKIT_SHA256" "$OUT" Aqua.WebKit.dmg
releases=https://github.com/Mavergreen
shipyard_fetch_verified "$releases/openssl-35/releases/download/$OPENSSL35_TAG/openssl35-$OPENSSL35_TAG.pkg" \
  "$OPENSSL35_SHA256" "$OUT" "openssl35-$OPENSSL35_TAG.pkg"
shipyard_fetch_verified "$releases/ca-certs/releases/download/$CACERTS_TAG/ca-certs-$CACERTS_TAG.pkg" \
  "$CACERTS_SHA256" "$OUT" "ca-certs-$CACERTS_TAG.pkg"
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
