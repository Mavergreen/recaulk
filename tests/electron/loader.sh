#!/bin/sh
# platform: host-agnostic -- clang22 builds the loader for 10.9 on any host; the host's own compiler builds the observation
#           writer's test. The loader itself runs on 10.9 only, and elsewhere this says that it didn't
# spec: electron/runtime/loader/loader.h, EHObserve.h -- the loader links libSystem and CoreFoundation, exports the frozen
#       entry alone, and has nothing of WebKit's or AppKit's. What it refuses, and what is written of an app, is in run.py
#   usage: sh tests/electron/loader.sh
set -eu
cd "$(dirname "$0")/../.."
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the tests"; exit 1; }
C=electron/runtime/content
L=electron/runtime/loader
W=electron/runtime-support/webkit-order
T=electron/tests/loader
X=electron/content/schemas
D="$(mktemp -d "${TMPDIR:-/tmp}/loader.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
bad() { echo "FAIL: $*"; exit 1; }

python3 -B "$C/embed-content.py" electron/content/I1-C0 "$D/embedded.c"
mkdir "$D/shipped" "$D/programs"
python3 -B "$C/embed-names.py" "$X/hfs-names.json" "$C/nfc-names.json" "$D/names.c"
python3 -B "$C/embed-schema.py" "$D/schema.c" "receipt=$X/receipt-schema.json" "requirements=$X/requirements-schema.json" \
  "vocabulary=$X/vocabulary-schema.json" "observation=$X/observation-schema.json"

CL="$(sh build/fetch-clang22.sh)"
. build/msc.sh
SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
mavericks() { "$CL/bin/clang" --no-default-config --target=x86_64-apple-macos10.9 -isysroot "$SDK" -std=c11 -O1 -g -fvisibility=hidden \
  -Wall -Wextra -Wshadow -Wconversion -Werror "-I$C" "-I$L" "-I$W" "$@"; }
link() { mavericks -fuse-ld=lld "--ld-path=$CL/bin/ld64.lld" "$@"; }
runtime() { # OUT CONTENT, then what else differs between the shipped build and the test's
  out=$1 content=$2; shift 2
  link -dynamiclib -install_name /usr/local/mavergreen/recaulk/libexec/electron/runtime.dylib '-DEH_BUILD="20261225.1"' \
    "$C"/*.c "$content" "$D/names.c" "$D/schema.c" "$L/EHObserve.c" "$L/EHRefusal.c" "$L/EHImage.c" "$L/EHNodeFacts.c" "$L/loader.c" "$W/webkit_order.c" \
    -framework CoreFoundation "$@" -o "$out"
}
runtime "$D/shipped/runtime.dylib" "$D/embedded.c" "$L/EHDialog.c"
# spec: electron/tests/loader/make-content.py -- the shipped loader has the committed content, which presents nothing
# platform: in a UTF-8 locale grep misses text that is on a line with other bytes than that
LC_ALL=C grep -aqF "$(cat electron/content/I1-C0/requirements.json)" "$D/shipped/runtime.dylib" || bad "the shipped loader has not the committed requirements.json"
if LC_ALL=C grep -aq loader-test-presentation "$D/shipped/runtime.dylib"; then bad "the shipped loader has the test's content"; fi
# spec: README.md "Licences" -- the notice of the HFS+ tables stays with them
LC_ALL=C grep -aq 'contains Covered Code from hfs/hfscommon/Unicode/UCStringCompareData.h' "$D/shipped/runtime.dylib" || bad "the loader has no APSL notice of the HFS+ tables"

"$CL/bin/llvm-otool" -l "$D/shipped/runtime.dylib" > "$D/load"
loads="$(awk '$1 == "cmd" { dylib = ($2 ~ /_DYLIB$/ && $2 != "LC_ID_DYLIB") } dylib && $1 == "name" { print $2 }' "$D/load" | sort | xargs)"
[ "$loads" = '/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation /usr/lib/libSystem.B.dylib' ] \
  || bad "the loader loads $loads, not libSystem and CoreFoundation alone"
[ "$(awk '$1 == "cmd" { min = ($2 == "LC_VERSION_MIN_MACOSX") } min && $1 == "version" { print $2 }' "$D/load")" = 10.9 ] || bad "its minimum is not 10.9"
[ "$("$CL/bin/llvm-nm" -gjU "$D/shipped/runtime.dylib" | xargs)" = _recaulk_electron_main ] || bad "it exports more than the frozen entry"

# spec: electron/runtime/loader/loader.h -- by what its sources include, too: an import of WebKit that nothing uses leaves no load command
foreign() { # SOURCE...: the headers of WebKit's, AppKit's or the core's that they reach, or cannot find
  mavericks -M -MG -DEH_BUILD='""' "$@" | tr ' ' '\n' | grep -E '/(WebKit|AppKit|Cocoa)\.framework/|(^|/)WebKit/|EHWKImports\.h|runtime/host/' || :
}
printf '#include "EHWKImports.h"\n' > "$D/planted.c"
[ -n "$(foreign "$D/planted.c")" ] || bad "the check of the includes does not see EHWKImports.h"
printf '#include <WebKit/WebKit.h>\n' > "$D/planted.c"
[ -n "$(foreign "$D/planted.c")" ] || bad "the check of the includes does not see WebKit's"
found="$(foreign "$L"/*.c "$C"/*.c "$W/webkit_order.c")"
[ -z "$found" ] || bad "the loader includes $found"
"$CL/bin/llvm-strings" "$D/shipped/runtime.dylib" | grep -q LOADER_TEST && bad "the shipped loader has a test's setting"

# spec: electron/runtime/loader/EHObserve.h -- a full disk is a write that fails: observe_cli.c has it
if [ "$(uname -s)" = Darwin ]; then sanitize=; else sanitize='-fsanitize=address,undefined -fno-sanitize-recover=all'; fi
# platform: the host's own compiler, for what runs here: neither the caller's SDK, which may be 10.9's
observe() { env -u SDKROOT cc -std=c11 -g -O1 $sanitize "-I$C" "-I$L" "$@"; }
observe -Dwrite=eh_test_write -c "$L/EHObserve.c" -o "$D/EHObserve.o"
observe "$C"/*.c "$D/embedded.c" "$D/names.c" "$D/schema.c" "$D/EHObserve.o" "$T/observe_cli.c" -pthread -o "$D/programs/observe_cli"
PROGRAMS="$D/programs" python3 -B "$T/run.py" Observations

sh tests/electron/addon.sh
sh tests/electron/acceptance.sh
sh tests/electron/outside.sh
sh tests/electron/acceptance-host.sh
if [ "$(uname -s)" != Darwin ] || [ "$(uname -r | cut -d. -f1)" != 13 ]; then
  echo 'loader OK, but NOTRUN on this host: the loader itself, which runs on 10.9 only'
  exit 0
fi
link "$C/EHJSON.c" "$L/EHImage.c" "$L/EHNodeFacts.c" "$T/node_cli.c" -framework CoreFoundation -o "$D/programs/node_cli"
lib() { # OUT INSTALL-NAME [LINK FLAG...]: a small library, for the files of a made-up Node
  out=$1 name=$2; shift 2
  link -dynamiclib -install_name "$name" "$T/library.c" "$@" -o "$D/programs/$out"
}
lib libcxx.dylib @rpath/libc++.1.dylib
lib libcxx-rewrites.dylib @rpath/libc++.1.dylib -DREWRITES
lib libnode-alone.dylib @rpath/libnode.137.dylib
cxx="-Wl,-needed_library,$D/programs/libcxx.dylib"
lib libnode.dylib @rpath/libnode.137.dylib "$cxx" -Wl,-rpath,@loader_path/../../libcxx22/lib
lib libcxx-too.dylib @rpath/libc++.2.dylib
lib libnode-two.dylib @rpath/libnode.137.dylib "$cxx" "-Wl,-needed_library,$D/programs/libcxx-too.dylib" -Wl,-rpath,@loader_path/../../libcxx22/lib
lib libnode-two-rpaths.dylib @rpath/libnode.137.dylib "$cxx" -Wl,-rpath,@loader_path/none -Wl,-rpath,@loader_path/../../libcxx22/lib
PROGRAMS="$D/programs" python3 -B "$T/test_node.py"

python3 -B "$T/make-content.py" "$D/content"
python3 -B "$C/embed-content.py" "$D/content" "$D/test-content.c"
runtime "$D/programs/runtime.dylib" "$D/test-content.c" -DEH_LOADER_TEST "-I$T" "$T/dialog.c"
runtime "$D/programs/real-content.dylib" "$D/embedded.c" -DEH_LOADER_TEST "-I$T" "$T/dialog.c"
# spec: electron/runtime/loader/EHRefusal.h -- no dialog on a developer's screen: nothing that runs here has the one that shows it
for x in runtime real-content; do
  if "$CL/bin/llvm-nm" -u "$D/programs/$x.dylib" | grep -q CFUserNotification; then bad "the test build can show a dialog"; fi
done
"$CL/bin/llvm-nm" -u "$D/shipped/runtime.dylib" | grep -q _CFUserNotificationDisplayAlert || bad "the check for a dialog sees none in the shipped build"
core() { link -dynamiclib -fvisibility=default "$T/core.c" -framework CoreFoundation "$@"; }
core -o "$D/programs/core-alone.dylib"
core -DENTRY=EHOther -Wno-missing-prototypes -o "$D/programs/no-entry.dylib"
link "$T/start.c" -framework CoreFoundation -o "$D/programs/start"
link "$C/EHJSON.c" "$L/EHRefusal.c" "$T/dialog.c" "$T/refuse.c" -o "$D/programs/refuse"
link -dynamiclib electron/tests/launcher/stuck-syslog.c -o "$D/programs/stuck-syslog.dylib"
link -dynamiclib "$T/other-kernel.c" -o "$D/programs/other-kernel.dylib"
# spec: electron/content/schemas/requirements-schema.json, rule bound -- cores that take a name from a libnode, or from another library
prefixes=-Wl,-rpath,@loader_path/prefixes
libnode() { # OUT MODULES [FLAG...]
  out=$1 modules=$2; shift 2
  lib "$out" "@rpath/libnode.$modules.dylib" "$cxx" -Wl,-rpath,@loader_path/none -Wl,-rpath,@loader_path/../../libcxx22/lib "$@"
}
libnode libnode-full.dylib 137 -DHAS
libnode libnode-147.dylib 147 -DHAS
libnode libnode-newer.dylib 137 -DHAS -Wl,-compatibility_version,2 -Wl,-current_version,2
lib libother.dylib @rpath/libother.dylib -DHAS
libnode libnode-needs-other.dylib 137 -DNEEDS "$D/programs/libother.dylib" -Wl,-rpath,@loader_path
core "$T/library.c" -DNEEDS "$D/programs/libnode-full.dylib" "$prefixes/node24/lib" -o "$D/programs/core.dylib"
core "$T/library.c" -DNEEDS "$D/programs/libnode-147.dylib" "$prefixes/node26/lib" -o "$D/programs/core-on-147.dylib"
core "$T/library.c" -DNEEDS "$D/programs/libnode-newer.dylib" "$prefixes/node24/lib" -o "$D/programs/core-on-newer.dylib"
core "$T/library.c" -DNEEDS "$D/programs/libother.dylib" -Wl,-rpath,@loader_path -o "$D/programs/core-on-other.dylib"
core "$T/library.c" -DNEEDS "$D/programs/libnode-full.dylib" -Wl,-rpath,@loader_path/elsewhere/node24/lib -o "$D/programs/core-elsewhere.dylib"
PROGRAMS="$D/programs" python3 -B "$T/run.py" Loader
echo 'loader OK'
