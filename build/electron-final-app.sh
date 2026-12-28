#!/bin/sh
# platform: host-agnostic. Run C only. No test library goes into the installed runtime.
# spec: electron/tests/stage2/final_loader.py. Usage: sh build/electron-final-app.sh STAGE2
set -eu
cd "$(dirname "$0")/.."
out="$(cd "$1" && pwd -P)"
D=$(mktemp -d "${TMPDIR:-/tmp}/final-app.XXXXXX")
trap 'rm -rf "${D:?}"' EXIT
mkdir "$D/test"
python3 -B electron/tests/loader/make-content.py "$D/content"
python3 -B electron/runtime/content/embed-content.py "$D/content" "$D/test/content.c"
sh build/fetch-node24.sh "$D/deps"
sh build/electron-core.sh --test "$D/test" "$D/programs" 20261226.1 "$D/deps"
sh build/electron-test-loader.sh "$D" "$D/programs/runtime.dylib"
PROGRAMS="$D/programs" python3 -B electron/tests/loader/make-final-app.py "$D/loader" "$out/launcher"
runtime="$D/loader/recaulk-electron"
mkdir "$runtime"
cp -R "$D/programs/js" "$D/programs/runtime.dylib" "$D/programs/core.dylib" "$runtime/"
# As in tests/electron/core-build.sh, use the matching libnode without changing the guest baseline.
mkdir "$D/loader/prefixes"
mv "$D/deps/node24" "$D/deps/libcxx22" "$D/loader/prefixes/"
CL=$(sh build/fetch-clang22.sh)
edit="$CL/bin/llvm-install-name-tool"
node="$D/loader/prefixes/node24"
cxx=/usr/local/mavergreen/libcxx22/lib
"$edit" -rpath /usr/local/mavergreen/node24/lib @executable_path/../lib \
  -rpath "$cxx" @executable_path/../../libcxx22/lib "$node/bin/node"
"$edit" -rpath "$cxx" @loader_path/../../libcxx22/lib "$node/lib/libnode.137.dylib"
"$edit" -rpath "$cxx" @loader_path/prefixes/libcxx22/lib "$runtime/core.dylib"
cp -R "$D/loader" "$out/"
