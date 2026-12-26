#!/bin/sh
# platform: host-agnostic
# spec: electron/tests/probes/pins, components/aquawebkit/version -- fetches on the runner what the probes install
#       in the guest
#   usage: sh build/fetch-electron-probe-inputs.sh [--aqua-webkit] OUTDIR
#          --aqua-webkit fetches and verifies Aqua.WebKit.dmg alone (release.yml's build job, on each run that neither
#          publishes nor runs the probes)
#          OUTDIR/Aqua.WebKit.dmg               the release components/aquawebkit/version's VERSION names,
#                                               verified against its SHA256
#          OUTDIR/nodejs-<NODE24_TAG>.pkg       verified against that release's SHA256SUMS, and its bin/node
#                                               against the pinned SHA-256 (needs cpio and gzip to unpack)
#          OUTDIR/openssl35-<tag>.pkg           what that node24 pkg requires, each against its pinned SHA-256
#          OUTDIR/ca-certs-<tag>.pkg
#          OUTDIR/node/                         what electron/tests/node-probes install (build/fetch-electron-node-inputs.sh)
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
only=no
if [ "${1:-}" = --aqua-webkit ]; then only=yes; shift; fi
case "$#:${1:-}" in 1:[!-]*) ;; *) echo "usage: sh build/fetch-electron-probe-inputs.sh [--aqua-webkit] OUTDIR" >&2; exit 2 ;; esac
. "$ROOT/build/msc.sh"
. "$SHIPYARD_SCRIPTS/mavericks_fetch.sh"
. "$ROOT/electron/tests/probes/pins"
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
# spec: mavericks_fetch.sh "$shipyard_fetch_why" -- fetch WHAT URL SHA256 NAME: NAME verified into OUTDIR, or exit 1 saying
#       why; shipyard_fetch_verified leaves a failed download's cause for its caller to print
fetch() {
  shipyard_fetch_verified "$2" "$3" "$OUT" "$4" || {
    echo "fetch-electron-probe-inputs: $1: could not fetch and verify $2: ${shipyard_fetch_why:-its SHA-256 is not the pinned one}" >&2; exit 1; }
}
# spec: SKILL.md "components/aquawebkit/version" -- the URL is built from VERSION, so a Renovate bump that moves
#       VERSION alone fails here until SHA256 is updated
aw="$ROOT/components/aquawebkit/version"
AQUA_WEBKIT_VERSION="$(sed -n 's/^VERSION=//p' "$aw")"
AQUA_WEBKIT_SHA256="$(sed -n 's/^SHA256=//p' "$aw")"
[ -n "$AQUA_WEBKIT_VERSION" ] && [ -n "$AQUA_WEBKIT_SHA256" ] || {
  echo "fetch-electron-probe-inputs: $aw needs both VERSION= and SHA256=" >&2; exit 1; }
fetch "Aqua WebKit $AQUA_WEBKIT_VERSION" \
  "https://github.com/Wowfunhappy/WebKit/releases/download/$AQUA_WEBKIT_VERSION/Aqua.WebKit.dmg" \
  "$AQUA_WEBKIT_SHA256" Aqua.WebKit.dmg
[ "$only" = no ] || { echo "fetch-electron-probe-inputs: Aqua WebKit $AQUA_WEBKIT_VERSION matches its SHA256"; exit 0; }
releases=https://github.com/Mavergreen
fetch "openssl35 $OPENSSL35_TAG" "$releases/openssl-35/releases/download/$OPENSSL35_TAG/openssl35-$OPENSSL35_TAG.pkg" \
  "$OPENSSL35_SHA256" "openssl35-$OPENSSL35_TAG.pkg"
fetch "ca-certs $CACERTS_TAG" "$releases/ca-certs/releases/download/$CACERTS_TAG/ca-certs-$CACERTS_TAG.pkg" \
  "$CACERTS_SHA256" "ca-certs-$CACERTS_TAG.pkg"
PKG="$(sh "$SHIPYARD_SCRIPTS/fetch-release-pkg.sh" nodejs-24 "$NODE24_TAG" "nodejs-$NODE24_TAG.pkg" "$OUT")"

# spec: electron/tests/baseline/guest-baseline.sh -- in a directory of their own, as it installs OUTDIR/nodejs-*.pkg
sh "$ROOT/build/fetch-electron-node-inputs.sh" "$OUT/node"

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
