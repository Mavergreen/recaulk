#!/bin/sh
# platform: host-agnostic -- clang22 and the pinned 10.9 SDK, on any host
# spec: electron/runtime/loader/loader.h EHCoreMain -- core.dylib, which the loader opens: the host with WKWebView's engine alone.
#       It is on the pinned node24's libnode, though Node runs as a child until stage 4
#   usage: sh build/electron-core.sh [--ship | --test DIR] OUTDIR RELEASE [NODE-DIR]
#          --ship                  for an app to use. It fails while a case of the engine's tests waits for something that isn't
#                                  built yet (tests/electron/engine-cases.sh). Without it nothing may get this core
#          --test DIR              for tests/electron/core-build.sh: with DIR/content.c for the content, the dialog that is a file,
#                                  electron/tests/loader/core_stand_ins.m and unit/outside.m, and libnode in prefixes/ beside the core
#          OUTDIR/core.dylib       x86_64, with its local symbols, and beside it core.dylib.dSYM, of that very image
#          OUTDIR/js/              the scripts that it and Node read, beside it as they are when installed
#          RELEASE                 Recaulk's
#          NODE-DIR                as build/fetch-node24.sh writes it; it is fetched if there is none given
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
usage() { echo "usage: sh build/electron-core.sh [--ship | --test DIR] OUTDIR RELEASE [NODE-DIR]" >&2; exit 2; }
ship='' test=''
case "${1:-}" in
  --ship) ship=1; shift ;;
  --test) [ $# -gt 1 ] || usage; test="$(cd "$2" && pwd -P)"; shift 2 ;;
esac
case "$#:${1:-}" in *:-*) usage ;; 2:*|3:*) ;; *) usage ;; esac
if [ -n "$ship" ]; then sh "$ROOT/tests/electron/engine-cases.sh" --none-waits || { echo "electron-core: not built, as it isn't finished" >&2; exit 1; }; fi
mkdir -p "$1"
OUT="$(cd "$1" && pwd -P)"
release="$2"
D="$(mktemp -d "${TMPDIR:-/tmp}/electron-core.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
if [ $# = 3 ]; then N="$(cd "$3" && pwd -P)"; else N="$D/node"; sh "$ROOT/build/fetch-node24.sh" "$N" >&2; fi
CL="$(sh "$ROOT/build/fetch-clang22.sh")"
. "$ROOT/build/msc.sh"
SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
R="$ROOT/electron/runtime"
X="$ROOT/electron/content/schemas"

python3 -B "$R/content/embed-content.py" "$ROOT/electron/content/I1-C0" "$D/embedded.c"
python3 -B "$R/content/embed-names.py" "$X/hfs-names.json" "$R/content/nfc-names.json" "$D/names.c"
python3 -B "$R/content/embed-schema.py" "$D/schema.c" "receipt=$X/receipt-schema.json" "requirements=$X/requirements-schema.json" \
  "vocabulary=$X/vocabulary-schema.json" "observation=$X/observation-schema.json"

set -- "$R/core/EHCore.m" "$R"/content/*.c "$D/embedded.c" "$D/names.c" "$D/schema.c"
for f in EHAddon EHImage EHNodeFacts EHObserve EHRefusal; do set -- "$@" "$R/loader/$f.c"; done
T="$ROOT/electron/tests/loader"
if [ -n "$test" ]; then
  cp "$test/content.c" "$D/embedded.c"
  set -- "$@" "$T/dialog.c" "$T/core_stand_ins.m" "$ROOT/electron/tests/unit/outside.m"
  prefixes=@loader_path/prefixes
else
  set -- "$@" "$R/loader/EHDialog.c"
  prefixes=/usr/local/mavergreen
fi
for f in "$R"/host/*.m; do
  case "${f##*/}" in
    # spec: electron/runtime/host/EHEngineChoice.h -- WebKit1's engine and what only a test host has stay out
    EHWebKit1*|EHProtocol.m|EHWebKitVersion.m|EHTestAcceptor.m|main.m) ;;
    *) set -- "$@" "$f" ;;
  esac
done
objects=
for f in "$@"; do
  o="$D/$(basename "${f%.*}").o"
  case "$f" in *.m) language="-fblocks -fno-objc-arc" ;; *) language="-std=c11" ;; esac
  if [ -n "$test" ] && [ "$f" = "$R/host/EHWKView.m" ]; then language="$language -DEH_FIXTURE_TRACE"; fi
  # shellcheck disable=SC2086
  "$CL/bin/clang" --no-default-config --target=x86_64-apple-macos10.9 -isysroot "$SDK" $language -O1 -g -fvisibility=hidden -Wall -Werror \
    "-DEH_BUILD=\"$release\"" "-I$R/host" "-I$R/content" "-I$R/loader" "-I$ROOT/electron/sdk/include" "-I$N/node24/include/node" -c "$f" -o "$o"
  objects="$objects $o"
done
# spec: electron/runtime/loader/EHNodeFacts.c EHNodeImagesCheck -- it names libnode's libc++ itself. libnode comes before all of the system's
# shellcheck disable=SC2086
"$CL/bin/clang" --no-default-config --target=x86_64-apple-macos10.9 -isysroot "$SDK" -fuse-ld=lld "--ld-path=$CL/bin/ld64.lld" -g \
  -dynamiclib -install_name /usr/local/mavergreen/recaulk/libexec/electron/core.dylib -Wl,-exported_symbol,_EHCoreMain \
  $objects -Wl,-needed_library,"$N/node24/lib/libnode.137.dylib" -Wl,-needed_library,"$N/libcxx22/lib/libc++.1.dylib" \
  "-Wl,-rpath,$prefixes/node24/lib" -Wl,-rpath,/usr/local/mavergreen/libcxx22/lib \
  -framework Cocoa -framework Security -framework IOKit -framework Carbon -framework QuartzCore -framework ApplicationServices \
  -framework CoreServices "-Wl,-weak_library,$ROOT/electron/sdk/WebKit.tbd" -o "$OUT/core.dylib"
rm -rf "$OUT/core.dylib.dSYM" "$OUT/js"
"$CL/bin/dsymutil" "$OUT/core.dylib" -o "$OUT/core.dylib.dSYM"
cp -R "$R/js" "$OUT/js"
# spec: electron/runtime/host/EHApp.h rendererRuntimeSource -- WebKit1's; a preload here is the app's own text
rm "$OUT/js/renderer.js"
