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
D="$(mktemp -d "${TMPDIR:-/tmp}/loader.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
bad() { echo "FAIL: $*"; exit 1; }

python3 -B "$C/embed-content.py" electron/content/I1-C0 "$D/embedded.c"
mkdir "$D/provisional" "$D/shipped" "$D/programs"
python3 -B "$C/embed-content.py" electron/runtime-support/provisional "$D/agreed.c" EHProvisionalEmbedded observation-schema.json requirements.json
python3 -B "$T/proposed.py" electron/runtime-support/provisional/observation-schema.json "$D/provisional/observation-schema.json"
cp electron/runtime-support/provisional/requirements.json "$D/provisional/"
cp "$D/provisional/observation-schema.json" "$D/programs/"
python3 -B "$C/embed-content.py" "$D/provisional" "$D/provisional.c" EHProvisionalEmbedded observation-schema.json requirements.json

CL="$(sh build/fetch-clang22.sh)"
. build/msc.sh
SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
mavericks() { "$CL/bin/clang" --no-default-config --target=x86_64-apple-macos10.9 -isysroot "$SDK" -std=c11 -O1 -g -fvisibility=hidden \
  -Wall -Wextra -Wshadow -Wconversion -Werror "-I$C" "-I$L" "-I$W" "$@"; }
link() { mavericks -fuse-ld=lld "--ld-path=$CL/bin/ld64.lld" "$@"; }
runtime() { # OUT SCHEMA.c, then what differs between the shipped build and the test's
  out=$1 schema=$2; shift 2
  link -dynamiclib -install_name /usr/local/mavergreen/recaulk/libexec/electron/runtime.dylib '-DEH_BUILD="20261225.1"' \
    "$C"/*.c "$D/embedded.c" "$schema" "$L/EHSchema.c" "$L/EHObserve.c" "$L/EHRefusal.c" "$L/loader.c" "$W/webkit_order.c" \
    -framework CoreFoundation "$@" -o "$out"
}
runtime "$D/shipped/runtime.dylib" "$D/agreed.c" "$L/EHDialog.c"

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
for schema in agreed provisional; do
  observe "$C"/*.c "$D/embedded.c" "$D/$schema.c" "$L/EHSchema.c" "$D/EHObserve.o" "$T/observe_cli.c" -pthread -o "$D/programs/observe_$schema"
done
PROGRAMS="$D/programs" python3 -B "$T/run.py" Observations

if [ "$(uname -s)" != Darwin ] || [ "$(uname -r | cut -d. -f1)" != 13 ]; then
  echo 'loader OK, but NOTRUN on this host: the loader itself, which runs on 10.9 only'
  exit 0
fi
runtime "$D/programs/runtime.dylib" "$D/provisional.c" -DEH_LOADER_TEST "-I$T" "$T/dialog.c"
# spec: electron/runtime/loader/EHRefusal.h -- no dialog on a developer's screen: nothing that runs here has the one that shows it
if "$CL/bin/llvm-nm" -u "$D/programs/runtime.dylib" | grep -q CFUserNotification; then bad "the test build can show a dialog"; fi
"$CL/bin/llvm-nm" -u "$D/shipped/runtime.dylib" | grep -q _CFUserNotificationDisplayAlert || bad "the check for a dialog sees none in the shipped build"
core() { link -dynamiclib -fvisibility=default "$T/core.c" "$C"/*.c "$D/embedded.c" -framework CoreFoundation "$@"; }
core -o "$D/programs/core.dylib"
core -DENTRY=EHOther -Wno-missing-prototypes -o "$D/programs/no-entry.dylib"
link "$T/start.c" -framework CoreFoundation -o "$D/programs/start"
link "$C/EHJSON.c" "$L/EHRefusal.c" "$T/dialog.c" "$T/refuse.c" -o "$D/programs/refuse"
link -dynamiclib electron/tests/launcher/stuck-syslog.c -o "$D/programs/stuck-syslog.dylib"
PROGRAMS="$D/programs" python3 -B "$T/run.py" Loader
echo 'loader OK'
