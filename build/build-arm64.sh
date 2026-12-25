#!/bin/sh
# platform: host-agnostic
#   usage: sh build/build-arm64.sh TREE WORK
#          Builds TREE/lib/librecaulk-arm64.a and TREE/share/recaulk/arm64-exports.txt from src/arm64/, in WORK, with
#          CC, AR, ARFLAGS, NM and NMEDIT (build/lib.sh recaulk_tools) and the pinned 11.3 SDK. build/build-lib.sh runs
#          it when the compiler targets AArch64.
# spec: README.md "arm64" -- what macOS 11's arm64 libraries lack that libcxx22's arm64 libc++ needs, forwarded to the
#       system's own where the running macOS has it, the x86_64 pipeline's steps for one arch: the forwarded set against
#       the 11.3 SDK, the impl renames, the trampolines and the resolver
set -eu
SELF="$(cd "$(dirname "$0")" && pwd)"
[ $# -eq 2 ] || { echo "usage: sh build/build-arm64.sh TREE WORK" >&2; exit 2; }
T="$1"; W="$2"
: "${CC:?}" "${AR:?}" "${ARFLAGS:?}" "${NM:?}" "${NMEDIT:?}" "${SHIPYARD_SCRIPTS:?}"
. "$SELF/tree-lib.sh"
SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh" --arch arm64)"
[ -f "$SDK/SDKSettings.json" ] || { echo "build-arm64: $SDK is not the 11.3 SDK (no SDKSettings.json)" >&2; exit 1; }
RECAULK_ARCH=arm64
RECAULK_TREE_BUILD=1
TARGET_FLAGS="--no-default-config --target=arm64-apple-macos11.0 -mmacosx-version-min=11.0 -arch arm64"
export CC SDK RECAULK_ARCH RECAULK_TREE_BUILD TARGET_FLAGS

rm -rf "${W:?}"
mkdir -p "$W/pass1" "$W/link-options" "$W/static" "$T/lib" "$T/share/recaulk"
sh "$SELF/member-link-options.sh" map "$SDK" > "$W/link-options.map"
# spec: build/build-tree.sh own_cc -- arm_cc SOURCE OBJECT RENAME-MAPS compiles one member, with its link options once
#       measured, against the 11.3 SDK's own libc++ headers (the SDK path may hold a space, so it stays one argument)
arm_cc() {
  _ac_h="$W/link-options/$(basename "$1" .cpp).h"
  set -- "$1" "$2" "$3" -Os -fPIC -Wall -fexceptions -std=c++11 -nostdinc++ -isystem "$SDK/usr/include/c++/v1" -c "$1" -o "$2"
  _ac_maps="$3"; shift 3
  [ ! -s "$_ac_h" ] || set -- "$@" -include "$_ac_h"
  RECAULK_RENAME_MAPS="$_ac_maps" sh "$SELF/cc-rename.sh" "$CC" $TARGET_FLAGS -isysroot "$SDK" "$@"
}
for c in "$MAVERICKS_ROOT"/src/arm64/*.cpp; do
  o="$W/pass1/recaulk-$(basename "$c" .cpp).o"
  arm_cc "$c" "$o" ""
  sh "$SELF/member-link-options.sh" header "$W/link-options.map" "$o" > "$W/link-options/$(basename "$c" .cpp).h"
  arm_cc "$c" "$o" ""
done
recaulk_archive "$W/librecaulk-backfills.a" "$W/pass1"/recaulk-*.o
sh "$SELF/forward-set.sh" "$SDK" "$W/librecaulk-backfills.a" > "$W/symbols.txt"
sh "$SELF/rename-maps.sh" "$W/symbols.txt" "$W/maps" "$W/pass1"/recaulk-*.o
for c in "$MAVERICKS_ROOT"/src/arm64/*.cpp; do
  arm_cc "$c" "$W/static/recaulk-$(basename "$c" .cpp).o" "$W/maps/static"
done
sh "$SELF/gen-trampolines.sh" "$W/symbols.txt" "$W/forward"
rm -f "$T/lib/librecaulk-arm64.a"
recaulk_archive "$T/lib/librecaulk-arm64.a" "$W/static"/recaulk-*.o "$W/forward"/fwd-*.o
recaulk_hide_internal "$T/lib/librecaulk-arm64.a"
# spec: README.md "arm64" -- every global librecaulk-arm64.a defines: what libcxx22's arm64 libc++abi.1.dylib exports, and
#       what another dylib linking the archive names in its -unexported_symbols_list
# platform: nm heads each member's symbols with the archive's path, and one holding a space would pass NF >= 3, so it
#           reads the archive from the archive's own directory
(cd "$T/lib" && "$NM" -gU -m librecaulk-arm64.a) \
  | awk 'NF >= 3 && / external / && !/private external/ { print $NF }' | LC_ALL=C sort -u > "$T/share/recaulk/arm64-exports.txt"
LC_ALL=C sort -u "$W/symbols.txt" | cmp -s - "$T/share/recaulk/arm64-exports.txt" \
  || { echo "build-arm64: librecaulk-arm64.a exports other than its forwarded set:" >&2; cat "$T/share/recaulk/arm64-exports.txt" >&2; exit 1; }
