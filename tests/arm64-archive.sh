#!/bin/sh
# platform: host-agnostic -- reads arm64 Mach-O with clang22's llvm tools and links a dylib with ld64.lld; runs nothing
# spec: README.md "arm64" -- librecaulk-arm64.a: arm64 alone, every member at 11.0 against the 11.3 SDK, exporting exactly
#       its forwarded set (what the 11.3 SDK lacks of what it defines) and every ___recaulk_ name hidden, with
#       share/recaulk/arm64-exports.txt listing that set; and libcxx22's arm64 libc++abi.1.dylib, linked as clang-22's
#       build/build-libcxx.sh links x86_64's, exports each of those names and links against nothing 11.0 lacks.
set -eu
cd "$(dirname "$0")/.."
. build/lib.sh
recaulk_tools
B="${RECAULK_BUILD:-$(recaulk_build_dir)}"
T="$B/stage/usr/local/mavergreen/recaulk"
[ -f "$T/lib/librecaulk.a" ] || { echo "not built: run sh build/build-lib.sh first"; exit 77; }
A="$T/lib/librecaulk-arm64.a"
L="$T/share/recaulk/arm64-exports.txt"
if [ ! -f "$A" ]; then
  if "$CC" --print-targets 2>/dev/null | grep -q aarch64; then
    echo "FAIL: $CC targets AArch64, but the build has no $A"; exit 1
  fi
  echo "SKIP: $CC cannot target AArch64, so the build has no arm64 back-fills (a native 10.9 build)"; exit 77
fi
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/arm64-archive.XXXXXX")"
trap 'rm -rf "$D"' EXIT
SDK113="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh" --arch arm64)"

[ "$("$LIPO" -info "$A" | sed -n 's/.*: //p' | xargs)" = arm64 ] || bad "librecaulk-arm64.a is not arm64 alone: $("$LIPO" -info "$A")"
# platform: llvm-otool -l prints each member's load commands in turn, so an archive has one LC_BUILD_VERSION per member
members="$("$AR" -t "$A" | grep -cv '^__\.SYMDEF')"
pins="$("$OTOOL" -l "$A" | awk '/cmd LC_BUILD_VERSION/ { on = 1; s = m = ""; next }
  on && $1 == "sdk" { s = $2 } on && $1 == "minos" { m = $2; print "minos " m " sdk " s; on = 0 }' | sort | uniq -c | xargs)"
[ "$pins" = "$members minos 11.0 sdk 11.3" ] || bad "librecaulk-arm64.a's $members members do not each record minos 11.0 and sdk 11.3: $pins"

# platform: nm heads each member's symbols with the archive's path, and one holding a space would pass NF >= 3, so it
#           reads the archive from the archive's own directory
public="$( (cd "$T/lib" && "$NM" -gU -m librecaulk-arm64.a) | awk 'NF >= 3 && / external / && !/private external/ { print $NF }' | LC_ALL=C sort -u)"
[ "$public" = ___cxa_init_primary_exception ] || bad "librecaulk-arm64.a exports '$(printf '%s ' $public)', want ___cxa_init_primary_exception"
[ -f "$L" ] && [ "$(cat "$L")" = "$public" ] || bad "share/recaulk/arm64-exports.txt is not the archive's exports"
leaked="$( (cd "$T/lib" && "$NM" -m librecaulk-arm64.a) | awk '/ external ___recaulk_/ && !/private external/ && !/\(undefined\)/ { print $NF }')"
[ -z "$leaked" ] || bad "librecaulk-arm64.a exports internal names: $(printf '%s ' $leaked)"
# platform: llvm-nm -m tags a function the compiler marked cold (n_desc 0x400) "[cold func]" before its name
(cd "$T/lib" && "$NM" -m librecaulk-arm64.a) | grep -Eq 'private external (\[cold func\] )?___recaulk_impl___cxa_init_primary_exception$' \
  || bad "librecaulk-arm64.a does not define Recaulk's own body, ___recaulk_impl___cxa_init_primary_exception, hidden"
# spec: build/forward-set.sh -- each export is one the 11.3 SDK's libraries lack, so the forwarding layer defers to the system
. build/sdk-exports.sh
sdk_exports "$SDK113" > "$D/sdk-exports"
for s in $public; do
  if grep -qxF -- "$s" "$D/sdk-exports"; then bad "the 11.3 SDK already exports $s, so librecaulk-arm64.a must not define it"; fi
done
grep -qxF ___cxa_current_primary_exception "$D/sdk-exports" \
  || bad "the SDK exports read do not hold ___cxa_current_primary_exception, so this test is not reading the 11.3 SDK's libc++abi"
# spec: README.md "How to use" -- each member carries the libraries its undefined names come from
"$OTOOL" -l "$A" | grep -A3 LC_LINKER_OPTION | grep -q 'string #1 -lc++abi' \
  || bad "no member of librecaulk-arm64.a carries -lc++abi as a linker option"

# spec: README.md "arm64" -- libcxx22's arm64 libc++abi.1.dylib, linked as its x86_64 one: -u each ___cxa_ and
#       type_info name the archive exports, the archive ahead of the re-export of the system's libc++abi, and an
#       exported_symbols_list of those names; it must export each, and link with nothing undefined against 11.0
grep -E '^(___cxa_|__ZT[IS])' "$L" > "$D/libc++abi.exp" || :
[ -s "$D/libc++abi.exp" ] || bad "arm64-exports.txt holds no C++ ABI name for libcxx22's libc++abi.1.dylib to export"
set --
while read -r s; do set -- "$@" "-Wl,-u,$s"; done < "$D/libc++abi.exp"
"$CC" --no-default-config --target=arm64-apple-macos11.0 -isysroot "$SDK113" -mmacosx-version-min=11.0 \
  -fuse-ld=lld --ld-path="$CL/bin/ld64.lld" -dynamiclib -install_name /usr/local/mavergreen/libcxx22/lib/libc++abi.1.dylib \
  -nostdlib -lSystem "$@" "$A" -Wl,-reexport-lc++abi -Wl,-exported_symbols_list,"$D/libc++abi.exp" -o "$D/libc++abi.1.dylib" \
  || bad "libcxx22's arm64 libc++abi.1.dylib does not link from librecaulk-arm64.a against the 11.3 SDK"
if [ -f "$D/libc++abi.1.dylib" ]; then
  got="$("$NM" -gU "$D/libc++abi.1.dylib" | awk 'NF == 3 { print $3 }' | LC_ALL=C sort -u)"
  [ "$got" = "$(LC_ALL=C sort -u "$D/libc++abi.exp")" ] \
    || bad "libcxx22's arm64 libc++abi.1.dylib exports '$(printf '%s ' $got)', want '$(tr '\n' ' ' < "$D/libc++abi.exp")'"
fi
[ "$fail" = 0 ] && echo "arm64-archive OK: librecaulk-arm64.a exports $(printf '%s ' $public)"
exit $fail
