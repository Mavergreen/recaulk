#!/bin/sh
# platform: host-agnostic -- clang22 builds the core for 10.9 on any host. The core itself runs on 10.9 only, with Aqua WebKit and
#           what node24 loads installed, and elsewhere this says that it didn't
# spec: electron/runtime/loader/loader.h EHCoreMain -- core.dylib has WKWebView's engine alone, and no way to run without a receipt.
#       What it does when the loader calls it is in test_core.py
#   usage: sh tests/electron/core-build.sh
#          ELECTRON_CORE_NODE=DIR  as build/fetch-node24.sh writes it, if it is there already
set -eu
cd "$(dirname "$0")/../.."
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the tests"; exit 1; }
C=electron/runtime/content
T=electron/tests/loader
D="$(mktemp -d "${TMPDIR:-/tmp}/core-build.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
fail=0
bad() { echo "FAIL: $*"; fail=1; }

N="${ELECTRON_CORE_NODE:-}"
[ -n "$N" ] || { N="$D/node"; sh build/fetch-node24.sh "$N" >&2; }
CL="$(sh build/fetch-clang22.sh)"
B="$CL/bin"
sh build/electron-core.sh "$D/shipped" 20261226.1 "$N"
core="$D/shipped/core.dylib"

# spec: electron/runtime/host/EHEngineChoice.h -- nothing of WebKit1's engine, of a test host's switches or of what accepts everything
#       is in it, as a symbol or in a string. "28.0.0-webkit" is what WebKit1's preloads were told
forbidden='EHWebKit1|EHBridge|EHProtocol|WebKitLegacy|__electronHostBridge|28\.0\.0-webkit|RECAULK_ENGINE|EHTestAccept|LOADER_TEST'
within() { { "$B/llvm-nm" "$1" 2> /dev/null; "$B/llvm-strings" -a "$1"; } | grep -oE "($forbidden)[A-Za-z0-9_]*" | sort -u | xargs; }
found="$(within "$core")"
[ -z "$found" ] || bad "core.dylib has $found"
[ ! -e "$D/shipped/js/renderer.js" ] || bad "WebKit1's renderer.js is beside core.dylib"

"$B/llvm-otool" -l "$core" > "$D/load"
[ "$(awk '$1 == "cmd" { min = ($2 == "LC_VERSION_MIN_MACOSX") } min && $1 == "version" { print $2 }' "$D/load")" = 10.9 ] || bad "its minimum is not 10.9"
[ "$("$B/llvm-nm" -gjU "$core" | xargs)" = _EHCoreMain ] || bad "it exports $("$B/llvm-nm" -gjU "$core" | xargs)"
# spec: electron/runtime/loader/EHNodeFacts.c EHNodeImagesCheck -- the core names libnode and its C++ library itself, by the installed
#       prefixes, and before anything of the system's, whose WebKit has a libc++ of its own
awk '$1 == "cmd" { d = ($2 ~ /_DYLIB$/ && $2 != "LC_ID_DYLIB") ? $2 : "" } d != "" && $1 == "name" { print d, $2 }' "$D/load" > "$D/dylibs"
[ "$(head -n 2 "$D/dylibs" | xargs)" = 'LC_LOAD_DYLIB @rpath/libnode.137.dylib LC_LOAD_DYLIB @rpath/libc++.1.dylib' ] || bad "it loads first: $(head -n 2 "$D/dylibs" | xargs)"
[ "$(awk '$1 == "cmd" { r = ($2 == "LC_RPATH") } r && $1 == "path" { print $2 }' "$D/load" | xargs)" = '/usr/local/mavergreen/node24/lib /usr/local/mavergreen/libcxx22/lib' ] \
  || bad "its rpaths are $(awk '$1 == "cmd" { r = ($2 == "LC_RPATH") } r && $1 == "path" { print $2 }' "$D/load" | xargs)"
foreign="$(sed 1,2d "$D/dylibs" | grep -v -e ' /usr/lib/' -e ' /System/Library/Frameworks/' || :)"
[ -z "$foreign" ] || bad "it loads $foreign"
# spec: electron/runtime/host/EHWKImports.h -- without Aqua WebKit it still opens, and refuses by name
grep -qx 'LC_LOAD_WEAK_DYLIB /System/Library/Frameworks/WebKit.framework/Versions/A/WebKit' "$D/dylibs" || bad "it does not load WebKit weakly"
strong() { "$B/llvm-nm" -m "$1" | grep -E ' (_OBJC_(META)?CLASS_\$_WK|_WK)' | grep '(undefined)' | grep -v ' weak external ' || :; }
[ -z "$(strong "$core")" ] || bad "not weak imports: $(strong "$core")"
[ "$("$B/llvm-nm" -m "$core" | grep -cE ' weak external _OBJC_CLASS_\$_WKWebView ')" = 1 ] || bad "the check for strong imports does not see WKWebView's"

# spec: electron/tests/loader/make-content.py -- the shipped core has the committed content, as the loader has
# platform: in a UTF-8 locale grep misses text that is on a line with other bytes than that
LC_ALL=C grep -aqF "$(cat electron/content/I1-C0/requirements.json)" "$core" || bad "it has not the committed requirements.json"
if LC_ALL=C grep -aq loader-test-presentation "$core"; then bad "it has the test's content"; fi
LC_ALL=C grep -aqF 'contains Covered Code from hfs/hfscommon/Unicode/UCStringCompareData.h' "$core" || bad "it has no APSL notice of the HFS+ tables"

# spec: .superpowers/specs, Drydock's drydock-objc -- it reads the types of this very image from its .dSYM
uuid() { "$B/llvm-otool" -l "$1" | awk '$1 == "uuid" { print $2 }'; }
[ -n "$(uuid "$core")" ] && [ "$(uuid "$core")" = "$(uuid "$core.dSYM/Contents/Resources/DWARF/core.dylib")" ] || bad "the .dSYM is another image's"
[ "$("$B/llvm-nm" "$core" | grep -cE ' [tdb] ')" -gt 500 ] || bad "its local symbols are gone"
"$B/llvm-dwarfdump" --name EHApp "$core.dSYM" 2> /dev/null | grep -q 'DW_AT_name.*"EHApp"' || bad "the .dSYM has no type of EHApp's"

# spec: electron/runtime/loader/loader.h -- the checks that need no state come before `launched`, and nothing makes the engine a page's
#       script beside the app's own preloads. tests/electron/seams.sh holds the core to the one way to a state
sed 's|//.*||' electron/runtime/core/EHCore.m > "$D/core.m"
for name in setRendererRuntimeSource setPreloadForm emit:; do
  ! grep -q "$name" "$D/core.m" || bad "the core has $name"
done
echo 'core-build: BLOCKED: drydock-objc data -- whether each message the core sends is there on 10.9 and in Aqua WebKit is not checked'

# spec: tests/electron/core-build.sh within -- each of its names is seen where it is
cat > "$D/planted.m" <<'EOF'
#import <Foundation/Foundation.h>
@interface EHWebKit1Planted : NSObject
@end
@implementation EHWebKit1Planted
@end
const char *planted = "RECAULK_ENGINE", *too = "__electronHostBridge.x";
EOF
. build/msc.sh
SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
"$B/clang" --no-default-config --target=x86_64-apple-macos10.9 -isysroot "$SDK" -c "$D/planted.m" -o "$D/planted.o"
[ "$(within "$D/planted.o")" = 'EHWebKit1Planted RECAULK_ENGINE __electronHostBridge' ] || bad "the check of the names sees: $(within "$D/planted.o")"

# spec: build/electron-core.sh --test -- what the test runs differs from the shipped core by these alone
mkdir "$D/test" "$D/programs"
python3 -B "$T/make-content.py" "$D/content"
python3 -B "$C/embed-content.py" "$D/content" "$D/test/content.c"
sh build/electron-core.sh --test "$D/test" "$D/programs" 20261226.1 "$N"
if "$B/llvm-nm" -u "$D/programs/core.dylib" | grep -q CFUserNotification; then bad "the test build can show a dialog"; fi
"$B/llvm-nm" -u "$core" | grep -q _CFUserNotificationDisplayAlert || bad "the check for a dialog sees none in the shipped build"
[ -n "$(within "$D/programs/core.dylib")" ] || bad "the test's settings are not seen in its own core"

[ "$fail" = 0 ] || exit 1
if [ "$(uname -s)" != Darwin ] || [ "$(uname -r | cut -d. -f1)" != 13 ]; then
  echo 'core-build OK, but NOTRUN on this host: the core itself, which runs on 10.9 only'
  exit 0
fi
for name in openssl35 libcxx22; do
  [ -d "/usr/local/mavergreen/$name/lib" ] || { echo "core-build OK, but NOTRUN: the core itself, as $name isn't installed"; exit 0; }
done
[ -d /System/Library/Frameworks/WebKit.framework/Versions/A/Headers ] && ls /System/Library/Frameworks/WebKit.framework/Versions/A/Headers | grep -qx WKWebView.h ||
  { echo 'core-build OK, but NOTRUN: the core itself, as Aqua WebKit is not installed'; exit 0; }
# spec: tests/electron/loader.sh runtime -- the same loader, with the test's content, settings and dialog
L=electron/runtime/loader
R=electron/runtime-support/webkit-order
X=electron/content/schemas
link() { "$B/clang" --no-default-config --target=x86_64-apple-macos10.9 -isysroot "$SDK" -std=c11 -O1 -g -fvisibility=hidden \
  "-I$C" "-I$L" "-I$R" -fuse-ld=lld "--ld-path=$B/ld64.lld" "$@"; }
python3 -B "$C/embed-names.py" "$X/hfs-names.json" "$C/nfc-names.json" "$D/names.c"
python3 -B "$C/embed-schema.py" "$D/schema.c" "receipt=$X/receipt-schema.json" "requirements=$X/requirements-schema.json" \
  "vocabulary=$X/vocabulary-schema.json" "observation=$X/observation-schema.json"
link -dynamiclib '-DEH_BUILD="20261226.1"' -DEH_LOADER_TEST "-I$T" "$C"/*.c "$D/test/content.c" "$D/names.c" "$D/schema.c" "$T/dialog.c" \
  "$L/EHObserve.c" "$L/EHRefusal.c" "$L/EHImage.c" "$L/EHNodeFacts.c" "$L/loader.c" "$R/webkit_order.c" -framework CoreFoundation \
  -o "$D/programs/runtime.dylib"
# spec: electron/runtime/host/EHWKPreferences.h, on electron-s2-wk -- its engine refuses a view if the main program does not name SDK 10.11
link "$T/start.c" -framework CoreFoundation -Wl,-platform_version,macos,10.9,10.11 -o "$D/programs/start"
link -dynamiclib -install_name @rpath/libnode.137.dylib -compatibility_version 137.0.0 "$T/library.c" "-Wl,-needed_library,$N/libcxx22/lib/libc++.1.dylib" \
  -Wl,-rpath,/usr/local/mavergreen/libcxx22/lib -o "$D/programs/libnode-lacks.dylib"
# platform: the pinned node24's program looks for its libnode in the installed prefix, where another release may be. This one finds the
#           one beside it, and what they share where it is installed
cp -R "$N/node24" "$D/programs/node24"
"$B/llvm-install-name-tool" -rpath /usr/local/mavergreen/node24/lib @executable_path/../lib "$D/programs/node24/bin/node"
for name in $(env | sed -n 's/^\(EH_[A-Z_]*\)=.*/\1/p'); do unset "$name"; done
PROGRAMS="$D/programs" NODE="$D/programs/node24" python3 -B "$T/test_core.py"
echo 'core-build OK'
