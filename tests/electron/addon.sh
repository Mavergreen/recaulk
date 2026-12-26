#!/bin/sh
# platform: host-agnostic -- clang22 builds it for 10.9 on any host. It runs on 10.9 only, and elsewhere this says that it didn't
# spec: electron/runtime/loader/EHAddon.h -- the app's main script and its addons, for the core. The cases are in test_addon.py
#   usage: sh tests/electron/addon.sh
set -eu
cd "$(dirname "$0")/../.."
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the tests"; exit 1; }
C=electron/runtime/content
L=electron/runtime/loader
T=electron/tests/loader
X=electron/content/schemas
D="$(mktemp -d "${TMPDIR:-/tmp}/addon.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM

python3 -B "$C/embed-content.py" electron/content/I1-C0 "$D/embedded.c"
python3 -B "$C/embed-names.py" "$X/hfs-names.json" "$C/nfc-names.json" "$D/names.c"
python3 -B "$C/embed-schema.py" "$D/schema.c" "receipt=$X/receipt-schema.json" "requirements=$X/requirements-schema.json" \
  "vocabulary=$X/vocabulary-schema.json"
CL="$(sh build/fetch-clang22.sh)"
. build/msc.sh
SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
link() { "$CL/bin/clang" --no-default-config --target=x86_64-apple-macos10.9 -isysroot "$SDK" -std=c11 -O1 -g -Wall -Wextra -Wshadow \
  -Wconversion -Werror "-I$C" "-I$L" -fuse-ld=lld "--ld-path=$CL/bin/ld64.lld" "$@"; }
link "$C"/*.c "$D/embedded.c" "$D/names.c" "$D/schema.c" "$L/EHImage.c" "$L/EHAddon.c" "$T/addon_cli.c" -o "$D/addon_cli"
lib() { # NAME [FLAG...]
  name=$1; shift
  link -dynamiclib -install_name "@rpath/$name.dylib" "$T/library.c" "$@" -o "$D/$name.dylib"
}
lib plain
lib shim -DHAS
lib flat -DNEEDS -Wl,-undefined,dynamic_lookup
for x in cxx:libc++.1 cxxabi:libc++abi stdcxx:libstdc++.6 objc:libobjc.A; do
  lib "on-${x%%:*}" "-Wl,-needed_library,$SDK/usr/lib/${x#*:}.dylib"
done
lib last "-Wl,-needed_library,$SDK/usr/lib/libc++.1.dylib"
link -dynamiclib -install_name @executable_path/../Resources/app.asar/lib/last.dylib "$T/library.c" -o "$D/at-executable.dylib"
lib on-executable "-Wl,-needed_library,$D/at-executable.dylib"
link -dynamiclib -install_name @loader_path/lib/last.dylib "$T/library.c" -o "$D/at-loader.dylib"
lib on-loader "-Wl,-needed_library,$D/at-loader.dylib"
for x in loader executable; do
  link -dynamiclib -install_name "@${x}_path/../x/last.dylib" "$T/library.c" -o "$D/beside-$x.dylib"
  lib "name-$x" "-Wl,-needed_library,$D/beside-$x.dylib"
  lib "rpath-$x" "-Wl,-needed_library,$D/last.dylib" "-Wl,-rpath,@${x}_path/../x"
done
lib on-executable-rpath "-Wl,-needed_library,$D/last.dylib" -Wl,-rpath,@executable_path/../Resources/app.asar/lib
for x in x y; do link -dynamiclib -install_name "@loader_path/$x/l.dylib" "$T/library.c" -o "$D/at-$x.dylib"; done
lib on-both "-Wl,-needed_library,$D/at-x.dylib" "-Wl,-needed_library,$D/at-y.dylib"
lib middle "-Wl,-needed_library,$D/last.dylib"
lib through "-Wl,-needed_library,$D/middle.dylib" -Wl,-rpath,@loader_path/none -Wl,-rpath,@loader_path/lib
link -dynamiclib -install_name @rpath/last.dylib "$T/library.c" -o "$D/last-plain.dylib"
lib pong
lib ping "-Wl,-needed_library,$D/pong.dylib"
lib pong "-Wl,-needed_library,$D/ping.dylib"
lib on-ping "-Wl,-needed_library,$D/ping.dylib" -Wl,-rpath,@loader_path/lib
[ "$(uname -s)" = Darwin ] && [ "$(uname -r | cut -d. -f1)" = 13 ] || { echo 'addon: built, but NOTRUN on this host: it runs on 10.9 only'; exit 0; }
PROGRAMS="$D" python3 -B "$T/test_addon.py"
echo 'addon OK'
