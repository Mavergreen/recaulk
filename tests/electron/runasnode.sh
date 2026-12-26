#!/bin/sh
# platform: host-agnostic -- the library builds on any host; its tests run on 10.9 alone
# spec: electron/runtime/node/EHRunAsNode.h -- runasnode.137.dylib builds against the pinned node24 and links nothing that
#       draws, and electron/tests/runasnode/run.py holds what it does
#   usage: sh tests/electron/runasnode.sh [run.py's TEST...]
#          NODE24_DIR, when set, is where build/fetch-node24.sh puts its trees, and they are kept
#          RUNASNODE_SOURCE, when set, is built instead of runasnode.cc: a broken one, to see the tests fail
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/../.."
. build/msc.sh
R=electron/runtime
T=electron/tests/runasnode
bad() { echo "FAIL: $*"; exit 1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/runasnode.XXXXXX")"
D="$(cd "$D" && pwd -P)"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
PY="$(command -v python3 || echo /usr/bin/python)"

N="${NODE24_DIR:-$D/dist}"
sh build/fetch-node24.sh "$N" > /dev/null
N="$(cd "$N" && pwd -P)"
env="$(sh "$SHIPYARD_SCRIPTS/cc-env.sh" --sh --arch x86_64 "$PWD/components/clang22")"
eval "$env"
CL="$(dirname "$CC")"

# spec: electron/runtime/loader/EHNodeFacts.c -- the snapshot must be inside the prefix, so this is one of our own
P="$D/prefix"
mkdir -p "$P/lib/node" "$P/share/node"
ln "$N/node24/lib/libnode.137.dylib" "$P/lib/" 2>/dev/null || cp "$N/node24/lib/libnode.137.dylib" "$P/lib/"
cp "$N/node24/share/node/embedding.json" "$P/share/node/"

flags="$("$PY" -c 'import json, sys
d = json.load(open(sys.argv[1]))
print(" ".join(["-D" + x for x in d["defines"]] + d["cxxflags"]))' "$P/share/node/embedding.json")"
[ -n "$flags" ] || bad "embedding.json gives no flags"

# platform: --no-default-config, or clang22's clang.cfg adds Recaulk's archives and a libc++ of its own to the link
apple="--no-default-config --target=x86_64-apple-macos10.9 -isysroot $SDKROOT -O1 -Wall -Wextra -Werror -fvisibility=hidden"
lld="-fuse-ld=lld --ld-path=$CL/ld64.lld"
# shellcheck disable=SC2086
{
  "$CC" $apple -std=c99 -c "$R/loader/EHNodeFacts.c" -o "$D/facts.o"
  "$CC" $apple -std=c99 -c "$R/node/EHNodeFilter.c" -o "$D/filter.o"
  "$CC" $apple -std=c99 -c "$R/node/EHNodeSnapshot.c" -o "$D/snapshot.o"
  "$CXX" $apple $flags -isystem "$N/node24/include/node" -c "${RUNASNODE_SOURCE:-$R/node/runasnode.cc}" -I"$R/node" -o "$D/runasnode.o"
  "$CXX" $apple $lld -nostdlib++ -dynamiclib -install_name @rpath/runasnode.137.dylib -o "$D/runasnode.137.dylib" \
    "$D/runasnode.o" "$D/filter.o" "$D/snapshot.o" "$D/facts.o" "$P/lib/libnode.137.dylib" "$N/libcxx22/lib/libc++.1.dylib" -framework CoreFoundation \
    -Wl,-rpath,"$P/lib" -Wl,-rpath,/usr/local/mavergreen/libcxx22/lib
  "$CC" $apple $lld -std=c99 "$T/launcher.c" -o "$D/launcher"
  "$CC" $apple $lld -std=c99 -dynamiclib -install_name @rpath/runtime.dylib "$T/runtime.c" "$D/facts.o" \
    -framework CoreFoundation -o "$D/runtime.dylib"
  echo 'int own;' > "$D/own.c"
  "$CC" $apple $lld -dynamiclib -install_name @rpath/own.dylib "$D/own.c" -o "$D/own.dylib"
}

# spec: electron/runtime/node/EHRunAsNode.h -- what it links
# platform: libcxx22's libc++.1.dylib re-exports the system's libc++abi, which so becomes a load command here as in libnode
"$CL/llvm-otool" -L "$D/runasnode.137.dylib" | sed -e 1,2d -e 's/^[[:space:]]*//' -e 's/ (.*//' | sort > "$D/links"
cat > "$D/want" <<EOF
/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation
/usr/lib/libSystem.B.dylib
/usr/lib/libc++abi.dylib
@rpath/libc++.1.dylib
@rpath/libnode.137.dylib
EOF
diff "$D/want" "$D/links" || bad "runasnode.137.dylib links something else"
exported="$("$CL/llvm-nm" -gUj "$D/runasnode.137.dylib" | grep -v '^__Z' | xargs)"
[ "$exported" = _recaulk_run_as_node ] || bad "runasnode.137.dylib exports $exported"
echo "ok: runasnode.137.dylib builds, and links nothing that draws"

release="$(uname -r)"
if [ "$(uname -s)" != Darwin ] || [ "${release%%.*}" != 13 ]; then
  echo "runasnode OK: built and not run, because this is not 10.9. INGREDIENTS.md says when to run it there"
  exit 0
fi

mkdir "$D/other-node"
ln "$P/lib/libnode.137.dylib" "$D/other-node/" 2>/dev/null || cp "$P/lib/libnode.137.dylib" "$D/other-node/"
# platform: node24's pkg has no snapshot: its postinstall makes it, with this command. The record is ours
DYLD_LIBRARY_PATH="$P/lib" "$N/node24/bin/node" --snapshot-blob "$P/lib/node/startup.blob" \
  --build-snapshot node:generate_default_snapshot > /dev/null
sh "$R/node/record-snapshot.sh" "$P/lib/node/startup.blob" "$(cat components/node24/version)"
# spec: electron/tests/runasnode/run.py -- an ordinary node of the same release, for what must happen without the rules
printf '#!/bin/sh\nDYLD_LIBRARY_PATH="%s" exec "%s" "$@"\n' "$P/lib" "$N/node24/bin/node" > "$D/node"
chmod +x "$D/node"
"$PY" "$T/run.py" "$D" "$D/node" "$@"
echo "runasnode OK"
