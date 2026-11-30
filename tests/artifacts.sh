#!/bin/sh
# platform: host-agnostic -- otool and lipo inspect the built Mach-O files
set -eu
# platform: ls and sort order names by the locale's collation, which ignores case in macOS 26's en_US.UTF-8 and compares bytes in 10.9's
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
dylib="$T/lib/libRecaulkSystem.dylib"
[ -f "$dylib" ] || { echo "FAIL: $dylib missing: the link failed"; exit 1; }
fail=0
bad() { echo "FAIL: $*"; fail=1; }

for f in librecaulk.a librecaulk-cxxabi-exports.a librecaulk-objc.a libRecaulkSystem.dylib stand-in/libRecaulkAppKit.dylib; do
  [ "$("$LIPO" -info "$T/lib/$f" | sed -n 's/.*: //p' | xargs)" = x86_64 ] || bad "$f is not x86_64-only"
done
"$OTOOL" -l "$dylib" | grep -A2 LC_VERSION_MIN_MACOSX | grep -q 'version 10.9' || bad "dylib min is not 10.9"
[ "$("$OTOOL" -D "$dylib" | sed -n 2p)" = @rpath/libRecaulkSystem.dylib ] \
  || bad "install name is $("$OTOOL" -D "$dylib" | sed -n 2p)"
# spec: build/build-tree.sh -- temporary, with its -headerpad 0x40: 0x40 bytes free between the load commands and the
#       first section (the 64-bit Mach header is 32 bytes); removed with it
cmds="$("$OTOOL" -h "$dylib" | awk '$1 == "0xfeedfacf" { print $7 }')"
text="$("$OTOOL" -l "$dylib" | awk '$1 == "sectname" && $2 == "__text" { t = 1 } t && $1 == "offset" { print $2; exit }')"
[ -n "$cmds" ] && [ -n "$text" ] && [ $((text - 32 - cmds)) -ge 64 ] \
  || bad "the dylib's header pad is $((${text:-0} - 32 - ${cmds:-0})) bytes, want at least 64 (sizeofcmds '$cmds', __text at '$text')"
"$OTOOL" -L "$dylib" | sed -n 2p | grep -q 'compatibility version 1.0.0, current version 1356.0.0' \
  || bad "versions are not 1.0.0 / 1356.0.0: $("$OTOOL" -L "$dylib" | sed -n 2p)"
"$OTOOL" -l "$dylib" | grep -A2 LC_REEXPORT_DYLIB | grep -q 'name /usr/lib/libSystem.B.dylib' \
  || bad "no LC_REEXPORT_DYLIB of /usr/lib/libSystem.B.dylib"
got="$("$OTOOL" -L "$dylib" | sed '1,2d' | sed 's/^[[:space:]]*//; s/ (.*//; s|.*/||; s|\.framework.*||' | LC_ALL=C sort | tr '\n' ' ')"
# spec: src/backfills/cxxabi_*.c -- the libc++abi back-fills call the system's libc++abi.dylib
want="CoreFoundation CoreGraphics CoreServices CoreVideo Security libSystem.B.dylib libc++abi.dylib libobjc.A.dylib "
[ "$got" = "$want" ] || bad "linked libraries are '$got', want '$want'"
# spec: README.md "Stand-in classes" -- by @rpath, so an app loads the shim from its own Frameworks
for f in stand-in/libRecaulkAppKit.dylib; do
  [ "$("$OTOOL" -D "$T/lib/$f" | sed -n 2p)" = @rpath/libRecaulkAppKit.dylib ] || bad "$f's install name is not @rpath/libRecaulkAppKit.dylib"
  "$OTOOL" -l "$T/lib/$f" | grep -A2 LC_VERSION_MIN_MACOSX | grep -q 'version 10.9' || bad "$f's min is not 10.9"
done
[ -f "$T/include/recaulk/MacportsLegacySupport.h" ] || bad "include/recaulk/MacportsLegacySupport.h missing"
cmp -s sdk-metadata/recipes.json "$T/share/sdk-metadata/recipes.json" || bad "share/sdk-metadata/recipes.json is not the committed sdk-metadata/recipes.json"
cmp -s sdk-metadata/profiles.json "$T/share/sdk-metadata/profiles.json" || bad "share/sdk-metadata/profiles.json is not the committed sdk-metadata/profiles.json"
[ "$(ls "$T/share/sdk-metadata" | tr "\n" " ")" = "profiles.json recipes.json " ] || bad "share/sdk-metadata holds: $(ls "$T/share/sdk-metadata" | tr "\n" " ")"
[ "$(ls "$T/lib" | tr '\n' ' ')" = "libRecaulkSystem.dylib librecaulk-cxxabi-exports.a librecaulk-objc.a librecaulk.a stand-in " ] || bad "lib holds: $(ls "$T/lib" | tr '\n' ' ')"
[ -f "$T/share/recaulk/objc-providers.json" ] || bad "separate Objective-C provider metadata missing"
[ -f "$T/share/recaulk/objc-source.receipt" ] || bad "the Objective-C provider's source receipt is missing"
stray="$(cd "$B/stage" && find . -mindepth 1 -not -path ./usr -not -path ./usr/local -not -path ./usr/local/mavergreen \
  -not -path ./usr/local/mavergreen/recaulk -not -path './usr/local/mavergreen/recaulk/*' | head -5)"
[ -z "$stray" ] || bad "stage holds files outside usr/local/mavergreen/recaulk: $stray"
[ "$fail" = 0 ] && echo "artifacts OK"
exit $fail
