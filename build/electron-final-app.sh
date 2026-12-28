#!/bin/sh
# platform: host-agnostic. Run C only. No test library goes into the installed runtime.
# spec: electron/tests/stage2/final_loader.py. Usage: sh build/electron-final-app.sh STAGE2
set -eu
cd "$(dirname "$0")/.."
out="$(cd "$1" && pwd -P)"
D=$(mktemp -d "${TMPDIR:-/tmp}/final-app.XXXXXX")
trap 'rm -rf "${D:?}"' EXIT
sh build/fetch-node24.sh "$D/deps"
PROGRAMS="$D" python3 -B electron/tests/loader/make-final-app.py "$D/loader" "$out/launcher"
CL=$(sh build/fetch-clang22.sh)
edit="$CL/bin/llvm-install-name-tool"
cxx=/usr/local/mavergreen/libcxx22/lib
build_runtime() {
  work="$D/$1"
  runtime="$D/loader/$1"
  shift
  mkdir -p "$work/test" "$runtime"
  python3 -B electron/tests/loader/make-content.py "$work/content" --cells "$@"
  python3 -B electron/runtime/content/embed-content.py "$work/content" "$work/test/content.c"
  sh build/electron-core.sh --test "$work/test" "$work/programs" 20261226.1 "$D/deps"
  sh build/electron-test-loader.sh "$work" "$runtime/runtime.dylib"
  cp -R "$work/programs/js" "$work/programs/core.dylib" "$runtime/"
  "$edit" -rpath "$cxx" @loader_path/prefixes/libcxx22/lib "$runtime/core.dylib"
}
build_runtime recaulk-electron
build_runtime revision-2 --revision-2
build_runtime named-stores --revision-2 --named-stores
# As in tests/electron/core-build.sh, use the matching libnode without changing the guest baseline.
mkdir "$D/loader/prefixes"
mv "$D/deps/node24" "$D/deps/libcxx22" "$D/loader/prefixes/"
node="$D/loader/prefixes/node24"
"$edit" -rpath /usr/local/mavergreen/node24/lib @executable_path/../lib \
  -rpath "$cxx" @executable_path/../../libcxx22/lib "$node/bin/node"
"$edit" -rpath "$cxx" @loader_path/../../libcxx22/lib "$node/lib/libnode.137.dylib"
cp -R "$D/loader" "$out/"
