#!/bin/sh
# platform: host-agnostic
# spec: components/node24/version -- what the Electron runtime's Node parts are compiled and tested against, on any host
#   usage: sh build/fetch-node24.sh DIR
#          DIR/node24     the node24 tree of the pinned release: headers, libnode, share/node/embedding.json. The pkg's
#                         postinstall writes lib/node/startup.blob, so it is not here
#          DIR/libcxx22   the libcxx22 tree of the clang-22 release components/clang22/version pins: libnode's C++ library
#          Both are verified against their release's SHA256SUMS. Their dylibs load each other from the installed
#          prefixes, so running anything needs openssl35 and libcxx22 installed.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
case "$#:${1:-}" in 1:[!-]*) ;; *) echo "usage: sh build/fetch-node24.sh DIR" >&2; exit 2 ;; esac
. "$ROOT/build/msc.sh"
mkdir -p "$1"
OUT="$(cd "$1" && pwd -P)"
node="$(cat "$ROOT/components/node24/version")"
cxx="$(cat "$ROOT/components/clang22/version")"
sh "$SHIPYARD_SCRIPTS/fetch_product_pkg.sh" --asset "nodejs-$node.pkg" node24 "$node" "$OUT/node24"
sh "$SHIPYARD_SCRIPTS/fetch_product_pkg.sh" libcxx22 "$cxx" "$OUT/libcxx22"
