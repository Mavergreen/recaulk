#!/bin/sh
# platform: host-agnostic -- clang22 builds it for 10.9 on any host. The tests run on macOS, with that build on 10.9 and the
#           host compiler's elsewhere; on another system this says that they didn't
# spec: electron/runtime/host/EHAcceptance.h -- what the host lets an app do. It needs Foundation alone: no engine, view or
#       window. The cases are in test_acceptance.py
#   usage: sh tests/electron/acceptance.sh
set -eu
cd "$(dirname "$0")/../.."
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the tests"; exit 1; }
C=electron/runtime/content
L=electron/runtime/loader
H=electron/runtime/host
T=electron/tests/loader
X=electron/content/schemas
D="$(mktemp -d "${TMPDIR:-/tmp}/acceptance.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
bad() { echo "FAIL: $*"; exit 1; }

python3 -B "$T/make-content.py" "$D/content"
python3 -B "$C/embed-content.py" "$D/content" "$D/content.c"
python3 -B "$C/embed-names.py" "$X/hfs-names.json" "$C/nfc-names.json" "$D/names.c"
python3 -B "$C/embed-schema.py" "$D/schema.c" "receipt=$X/receipt-schema.json" "requirements=$X/requirements-schema.json" \
  "vocabulary=$X/vocabulary-schema.json" "observation=$X/observation-schema.json"
CL="$(sh build/fetch-clang22.sh)"
. build/msc.sh
SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
mavericks() { "$CL/bin/clang" --no-default-config --target=x86_64-apple-macos10.9 -isysroot "$SDK" -O1 -g \
  -Wall -Wextra -Wshadow -Wconversion -Werror "-I$C" "-I$L" "-I$H" "$@"; }
host() { env -u SDKROOT cc -O1 -g "-I$C" "-I$L" "-I$H" "$@"; }
build() { # COMPILER OUT [LINK FLAG...]
  cc=$1 out=$2; shift 2
  mkdir "$out.o"
  for f in "$C"/*.c "$D/content.c" "$D/names.c" "$D/schema.c"; do
    "$cc" -std=c11 -Dmalloc=eh_test_malloc -Dcalloc=eh_test_calloc -Drealloc=eh_test_realloc -c "$f" -o "$out.o/$(basename "$f" .c).o"
  done
  "$cc" -std=c11 -Dwrite=eh_test_write -c "$L/EHObserve.c" -o "$out.o/EHObserve.o"
  "$cc" -std=c11 -DEHAcceptCreation=eh_test_accept -c "$H/EHAcceptance.m" -o "$out.o/EHAcceptance.o"
  "$cc" -std=c11 -c "$T/acceptance_cli.m" -o "$out.o/acceptance_cli.o"
  "$cc" "$out.o"/*.o -framework Foundation "$@" -o "$out"
}
mkdir "$D/programs"
build mavericks "$D/mavericks" -fuse-ld=lld "--ld-path=$CL/bin/ld64.lld"
loads="$("$CL/bin/llvm-otool" -l "$D/mavericks" | awk '$1 == "cmd" { d = ($2 ~ /_DYLIB$/) } d && $1 == "name" { print $2 }' | sort | xargs)"
want='/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation /System/Library/Frameworks/Foundation.framework/Versions/C/Foundation /usr/lib/libSystem.B.dylib /usr/lib/libobjc.A.dylib'
[ "$loads" = "$want" ] || bad "it loads $loads"
found="$(mavericks -M "$H/EHAcceptance.m" | tr ' ' '\n' | grep -E '/(WebKit|AppKit|Cocoa)\.framework/|runtime/host/' | grep -v -e 'host/EHAcceptance\.[hm]$' -e 'host/EHAcceptor\.h$' || :)"
[ -z "$found" ] || bad "EHAcceptance includes $found"

[ "$(uname -s)" = Darwin ] || { echo 'acceptance: built, but NOTRUN on this host: it runs on macOS only'; exit 0; }
if [ "$(uname -r | cut -d. -f1)" = 13 ]; then mv "$D/mavericks" "$D/programs/acceptance_cli"; else build host "$D/programs/acceptance_cli"; fi
PROGRAMS="$D/programs" python3 -B "$T/test_acceptance.py"
echo 'acceptance OK'
