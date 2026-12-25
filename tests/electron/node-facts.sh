#!/bin/sh
# platform: host-agnostic -- the reader runs on any host; what looks at loaded images builds on any and runs on 10.9
# spec: electron/runtime/loader/EHNodeFacts.h -- the reader takes the pinned node24's own embedding.json and refuses
#       every departure from it by name, and a core takes only the libnode that file describes, on the libc++ that
#       libnode's load commands name
#   usage: sh tests/electron/node-facts.sh
#          NODE24_DIR, when set, is where build/fetch-node24.sh puts its trees, and they are kept
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/../.."
. build/msc.sh
L=electron/runtime/loader
U=electron/tests/unit
fail=0
count=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/node-facts.XXXXXX")"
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
release="$(uname -r)"
here=no
if [ "$(uname -s)" = Darwin ] && [ "${release%%.*}" = 13 ]; then here=yes; fi

# platform: --no-default-config, or clang22's clang.cfg adds Recaulk's archives and a libc++ of its own to the link
apple="--no-default-config --target=x86_64-apple-macos10.9 -isysroot $SDKROOT"
lld="-fuse-ld=lld --ld-path=$CL/ld64.lld"
strict="-std=c99 -O1 -Wall -Wextra -Werror -pedantic -I$L"
# shellcheck disable=SC2086
if [ "$(uname -s)" = Darwin ]; then
  "$CC" $apple $strict $lld "$U/node_facts.c" "$L/EHNodeFacts.c" -framework CoreFoundation -o "$D/node_facts"
else
  cc $strict "$U/node_facts.c" "$L/EHNodeFacts.c" -o "$D/node_facts"
fi

E="$N/node24/share/node/embedding.json"
prefix() {   # prefix NAME: a node24 prefix made for one case, with the release's own embedding.json, a stand-in libnode and no snapshot
  P="$D/$1"
  mkdir -p "$P/share/node" "$P/lib/node" "$P/include/node"
  cp "$E" "$P/share/node/embedding.json"
  : > "$P/lib/libnode.137.dylib"
}
edit() {   # edit OLD NEW: replaces the one OLD in P's embedding.json
  "$PY" - "$P/share/node/embedding.json" "$1" "$2" <<'EOF'
import sys
path, old, new = sys.argv[1:]
text = open(path).read()
if text.count(old) != 1:
    sys.exit("embedding.json has %d of %r, not one" % (text.count(old), old))
open(path, "w").write(text.replace(old, new))
EOF
}
refused() {   # refused WHY: the reader refuses P, and its reason holds WHY
  count=$((count + 1))
  rc=0
  "$D/node_facts" read "$P" > "$D/said" 2>&1 || rc=$?
  if [ "$rc" != 1 ]; then bad "${P##*/} is not refused (exit $rc): $(xargs < "$D/said")"
  elif ! grep -qF -- "$1" "$D/said"; then bad "${P##*/} is refused without saying '$1': $(cat "$D/said")"
  else echo "ok: ${P##*/}: $(sed "s,$D/,,g" "$D/said")"; fi
}
accepted() {   # accepted FIELD=VALUE...: the reader accepts P and says each
  count=$((count + 1))
  if ! "$D/node_facts" read "$P" > "$D/said" 2>&1; then bad "${P##*/} is refused: $(cat "$D/said")"; return 0; fi
  for want in "$@"; do
    grep -qxF -- "$want" "$D/said" || { bad "${P##*/}: not '$want' but: $(xargs < "$D/said")"; return 0; }
  done
  echo "ok: ${P##*/}: accepted"
}

pinned="$(cat components/node24/version)"
min="$("$PY" -c 'import json, sys; print(json.load(open(sys.argv[1]))["cxx_runtime"]["min_version"])' "$E")"
prefix released
accepted "prefix=$P" "release=$pinned" "libnode=$P/lib/libnode.137.dylib" "snapshot=" "cxx_product=libcxx22" "cxx_min=$min"
prefix with-snapshot; : > "$P/lib/node/startup.blob"
accepted "snapshot=$P/lib/node/startup.blob"
prefix through-a-link; real="$P"; ln -s "$P" "$D/link"; P="$D/link"
accepted "prefix=$real" "libnode=$real/lib/libnode.137.dylib"
prefix other-spacing; "$PY" -c 'import json, sys; d = json.load(open(sys.argv[1])); open(sys.argv[1], "w").write(json.dumps(d, sort_keys=True).replace("/", "\\/"))' "$P/share/node/embedding.json"
accepted "release=$pinned" "libnode=$P/lib/libnode.137.dylib"

P="$D/nothing"; mkdir "$P"; refused 'embedding.json: No such file or directory'
prefix json-links-out; mv "$P/share/node/embedding.json" "$D/embedding.json"; ln -s "$D/embedding.json" "$P/share/node/"; refused 'embedding.json leaves the prefix'
prefix json-is-a-pipe; rm "$P/share/node/embedding.json"; mkfifo "$P/share/node/embedding.json"; refused 'not a regular file'
prefix schema-2; edit '"schema": 1' '"schema": 2'; refused 'schema is 2, not 1'
prefix module-138; edit '"module_version": 137' '"module_version": 138'; refused 'module_version is 138, not 137'
prefix module-text; edit '"module_version": 137' '"module_version": "137"'; refused 'module_version'
prefix module-fraction; edit '"module_version": 137' '"module_version": 137.0'; refused 'module_version'
prefix module-huge; edit '"module_version": 137' '"module_version": 4294967433'; refused 'module_version'
prefix missing-key; edit '  "arch": "x86_64",
' ''; refused 'arch is missing'
prefix extra-key; edit '"arch": "x86_64"' '"arch": "x86_64", "sandbox": 1'; refused 'sandbox'
prefix doubled-key; edit '"arch": "x86_64"' '"arch": "x86_64", "arch": "x86_64"'; refused 'arch is there twice'
prefix missing-inner; edit '"product": "libcxx22", ' ''; refused 'product is missing'
prefix extra-inner; edit '"product": "libcxx22"' '"product": "libcxx22", "abi": 1'; refused 'abi'
prefix doubled-inner; edit '"product": "libcxx22"' '"product": "libcxx22", "product": "libcxx22"'; refused 'product is there twice'
prefix other-arch; edit '"arch": "x86_64"' '"arch": "arm64"'; refused 'arch is arm64, not x86_64'
prefix newer-macos; edit '"min_macos": "10.9"' '"min_macos": "10.13"'; refused 'min_macos is 10.13, not 10.9'
prefix release-unreadable; edit "$pinned" "24.24.0"; refused 'release is not X.Y.Z-mavericks.N: 24.24.0'
prefix release-of-another; edit "$pinned" "24.23.0-mavericks.15"; refused 'node_version'
prefix min-unreadable; edit "\"$min\"" '"22"'; refused 'min_version is not X.Y.Z-mavericks.N: 22'
prefix flags-not-a-list; edit '"cxxflags": [' '"cxxflags": ['; "$PY" - "$P/share/node/embedding.json" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1])); d["cxxflags"] = "-std=c++20"; json.dump(d, open(sys.argv[1], "w"))
EOF
refused 'cxxflags'
prefix cut-short; "$PY" -c 'import sys; t = open(sys.argv[1]).read().rstrip(); open(sys.argv[1], "w").write(t[:-1])' "$P/share/node/embedding.json"; refused 'embedding.json'
prefix trailing; echo '{}' >> "$P/share/node/embedding.json"; refused 'embedding.json'
prefix not-an-object; echo '[]' > "$P/share/node/embedding.json"; refused 'embedding.json'
prefix empty; : > "$P/share/node/embedding.json"; refused 'embedding.json'
prefix nul; "$PY" -c 'import sys; open(sys.argv[1], "ab").write(b"\0")' "$P/share/node/embedding.json"; refused 'embedding.json'
prefix long; "$PY" -c 'import sys; t = open(sys.argv[1]).read(); open(sys.argv[1], "w").write(t.replace("lib/libnode", "lib/" + "x" * 1100 + "/libnode"))' "$P/share/node/embedding.json"; refused 'dylib'
prefix big; "$PY" -c 'import sys; open(sys.argv[1], "a").write(" " * 70000)' "$P/share/node/embedding.json"; refused 'embedding.json'

outside="$D/outside"; mkdir "$outside"; : > "$outside/libnode.137.dylib"
prefix leaves-up; edit '"dylib": "lib/' '"dylib": "../outside/'; refused 'dylib leaves the prefix'
prefix leaves-inside; edit '"dylib": "lib/' '"dylib": "lib/../../outside/'; refused 'dylib leaves the prefix'
prefix leaves-absolute; edit '"dylib": "lib/' "\"dylib\": \"$outside/"; refused 'dylib leaves the prefix'
prefix leaves-by-link; rm "$P/lib/libnode.137.dylib"; ln -s "$outside/libnode.137.dylib" "$P/lib/"; refused 'dylib leaves the prefix'
prefix beside; mkdir "$D/beside-it"; : > "$D/beside-it/libnode.137.dylib"; rm "$P/lib/libnode.137.dylib"
ln -s "$D/beside-it/libnode.137.dylib" "$P/lib/"; refused 'dylib leaves the prefix'
prefix snapshot-leaves; edit '"startup_snapshot": "lib/' '"startup_snapshot": "../outside/'; refused 'startup_snapshot leaves the prefix'
prefix snapshot-links-out; ln -s "$outside/libnode.137.dylib" "$P/lib/node/startup.blob"; refused 'startup_snapshot leaves the prefix'
prefix headers-leave; edit '"headers": "include' '"headers": "../include'; refused 'headers leaves the prefix'
prefix no-dylib; rm "$P/lib/libnode.137.dylib"; refused 'lib/libnode.137.dylib: No such file or directory'
prefix dylib-directory; rm "$P/lib/libnode.137.dylib"; mkdir "$P/lib/libnode.137.dylib"; refused 'not a regular file'
prefix other-name; edit '@rpath/libnode.137' '@rpath/libnode.138'; refused 'install_name'

at_least() {   # at_least HAVE WANT ANSWER
  count=$((count + 1))
  got="$("$D/node_facts" at-least "$1" "$2")"
  if [ "$got" = "$3" ]; then echo "ok: at-least '$1' '$2' is $3"; else bad "at-least '$1' '$2' is $got, not $3"; fi
}
at_least 22.1.8-mavericks.9 22.1.8-mavericks.50 0
at_least 22.1.8-mavericks.50 22.1.8-mavericks.9 1
at_least 22.1.8-mavericks.50 22.1.8-mavericks.50 1
at_least 22.1.10-mavericks.1 22.1.9-mavericks.99 1
at_least 22.10.0-mavericks.1 22.9.9-mavericks.1 1
at_least 9.9.9-mavericks.9 10.0.0-mavericks.1 0
for unreadable in '' 22.1.8 22.1-mavericks.1 22.1.8-mavericks. 22.1.8-mavericks.5x 22.1.8-mavericks.-5 ' 22.1.8-mavericks.5' \
    22.1.8-mavericks.05 22.1.8-mavericks.99999999999 22.1.8.1-mavericks.5; do
  at_least "$unreadable" 22.1.8-mavericks.5 -1
  at_least 22.1.8-mavericks.5 "$unreadable" -1
done

"$PY" -c 'import json, sys
d = json.load(open(sys.argv[1]))
print("\n".join(["-D" + x for x in d["defines"]] + d["cxxflags"]))' "$E" > "$D/flags"
[ -s "$D/flags" ] || bad "embedding.json gives no flags"
flags="$(tr '\n' ' ' < "$D/flags")"
# shellcheck disable=SC2086
core() {   # core NAME LIBCXX-RPATH [LIBNODE-DIR]: a core that finds libc++ in LIBCXX-RPATH, and libnode in LIBNODE-DIR
  lib="${3:-$N/node24/lib}"
  "$CC" $apple -std=c99 -O1 -Wall -Wextra -Werror -pedantic -I"$L" -fvisibility=hidden -c "$L/EHNodeFacts.c" -o "$D/facts.o"
  "$CXX" $apple $flags -O1 -Wall -Wextra -Werror -fvisibility=hidden -isystem "$N/node24/include/node" -I"$L" \
    -c "$U/node_facts_core.cc" -o "$D/core.o"
  "$CXX" $apple $lld -nostdlib++ -dynamiclib -install_name "@rpath/$1" -o "$D/$1" "$D/core.o" "$D/facts.o" \
    "$lib/libnode.137.dylib" "$N/libcxx22/lib/libc++.1.dylib" -framework CoreFoundation -Wl,-rpath,"$lib" -Wl,-rpath,"$2"
}
count=$((count + 1))
if core core.dylib /usr/local/mavergreen/libcxx22/lib; then echo "ok: a core compiles with embedding.json's flags: $flags"
else bad "a core does not compile with embedding.json's flags"; fi
"$CL/llvm-otool" -L "$D/core.dylib" | sed 1d > "$D/loads"
[ "$(grep -c 'libc++\.' "$D/loads")" = 1 ] && grep -q '@rpath/libc++\.1\.dylib' "$D/loads" || bad "the core's libc++ is not libcxx22's: $(cat "$D/loads")"

# spec: electron/runtime/loader/EHNodeFacts.c -- a libc++ is known by load commands alone: `operator new` and the rest
#       are weak, and dyld may point them into another library. The planted line shows that this looks
looks_up() { grep -nE '(^|[^A-Za-z0-9_])(dlsym|dladdr|NSLookup[A-Za-z]*|NSIsSymbol[A-Za-z]*|_dyld_lookup[A-Za-z_]*|_Zn[a-z]+)([^A-Za-z0-9_]|$)' "$1"; }
count=$((count + 1))
! looks_up "$L/EHNodeFacts.c" || bad "EHNodeFacts.c looks a symbol up"
{ cat "$L/EHNodeFacts.c"; echo 'static void *planted(void) { return dlsym(RTLD_DEFAULT, "_Znwm"); }'; } > "$D/planted.c"
looks_up "$D/planted.c" > /dev/null || bad "a planted symbol lookup is not found"

if [ "$here" = no ]; then
  echo "node-facts: the image checks are built and not run: this is not 10.9"
  [ "$fail" = 0 ] && echo "node-facts OK ($count checks)"
  exit "$fail"
fi

checked() {   # checked NAME PREFIX EXPECT TEXT LIBRARY...: EXPECT is accepted or refused, and what is said holds TEXT
  name="$1"; want="$2 $3"; text="$4"; shift 4
  count=$((count + 1))
  rc=0
  env ${OVERRIDE:+DYLD_LIBRARY_PATH="$OVERRIDE"} ${INSERT:+DYLD_INSERT_LIBRARIES="$INSERT"} "$D/node_facts" images "${want% *}" "$@" > "$D/said" 2>&1 || rc=$?
  said="$(tail -n 1 "$D/said")"
  case "$rc:${want##* }:$said" in
    0:accepted:accepted|1:refused:refused:*"$text"*) echo "ok: images $name: $(printf '%s' "$said" | sed "s,$D/,,g")" ;;
    *) bad "images $name: exit $rc, not ${want##* } with '$text': $(cat "$D/said")" ;;
  esac
}
OVERRIDE=
INSERT=
installed=/usr/local/mavergreen/libcxx22/lib/libc++.1.dylib
[ -f "$installed" ] || { echo "FAIL: no $installed, which libnode loads"; exit 1; }

checked as-released "$N/node24" accepted '' "$D/core.dylib"

mkdir "$D/other-node"; cp "$N/node24/lib/libnode.137.dylib" "$D/other-node/"
OVERRIDE="$D/other-node"
checked second-libnode-by-variable "$N/node24" refused "$D/other-node/libnode.137.dylib" "$D/core.dylib"
OVERRIDE=
rm "$D/other-node/libnode.137.dylib"

mkdir "$D/other-cxx" "$D/other-cxx/lib"; cp "$N"/libcxx22/lib/*.dylib "$D/other-cxx/lib/"; cp "$N/libcxx22/mavergreen.plist" "$D/other-cxx/"
OVERRIDE="$D/other-cxx/lib"
checked second-libcxx-by-variable "$N/node24" refused "$installed" "$D/core.dylib"
OVERRIDE=

# spec: electron/runtime/loader/EHNodeFacts.c -- libnode is on the wrong one here too, though the right one is mapped
ln -s "$installed" "$D/right.dylib"
OVERRIDE="$D/other-cxx/lib"; INSERT="$D/right.dylib"
checked both-libcxx "$N/node24" refused "$D/other-cxx/lib/libc++.1.dylib is loaded as well" "$D/core.dylib"
OVERRIDE=; INSERT=

# spec: electron/runtime/loader/EHNodeFacts.c -- a core bound to another copy of libcxx22 than libnode's
core core-elsewhere.dylib "$D/other-cxx/lib"
checked core-on-another-libcxx "$N/node24" refused "$D/other-cxx/lib/libc++.1.dylib" "$D/core-elsewhere.dylib"

# spec: electron/runtime/loader/EHNodeFacts.c -- small libraries of our own, which carry a name and nothing else
# shellcheck disable=SC2086
small() { printf '%s\n' "$3" > "$D/small.c"; "$CC" $apple $lld -dynamiclib -install_name "$2" -o "$1" "$D/small.c"; }
small "$D/libnode.115.dylib" '@rpath/libnode.115.dylib' 'int another_node;'
checked another-libnode-as-well "$N/node24" refused "$D/libnode.115.dylib" "$D/core.dylib" "$D/libnode.115.dylib"
small "$D/plain.dylib" '@rpath/libnode.115.dylib' 'int renamed_node;'
checked a-renamed-libnode "$N/node24" refused "$D/plain.dylib" "$D/core.dylib" "$D/plain.dylib"
small "$D/libnodelike.dylib" '@rpath/libnodelike.dylib' 'int not_a_node;'
checked not-a-libnode "$N/node24" accepted '' "$D/core.dylib" "$D/libnodelike.dylib"

# spec: electron/runtime/loader/EHNodeFacts.c -- the trap is real: with this one mapped first, a search by symbol names it.
#       It is inserted, since the program loads the system's libc++ (libobjc needs it) before it could open one
mkdir "$D/first"
small "$D/first/libc++.1.dylib" "$D/first/libc++.1.dylib" '#include <stdlib.h>
__attribute__((weak)) void *new_(size_t n) __asm("__Znwm"); void *new_(size_t n) { return malloc(n ? n : 1); }
__attribute__((weak)) void delete_(void *p) __asm("__ZdlPv"); void delete_(void *p) { free(p); }'
INSERT="$D/first/libc++.1.dylib"
checked another-libcxx-first "$N/node24" accepted '' "$D/core.dylib"
grep -qxF "operator new: $D/first/libc++.1.dylib" "$D/said" || bad "the planted operator new is not the one a search finds: $(cat "$D/said")"

# spec: electron/runtime/loader/EHNodeFacts.c -- the same libnode under a prefix of our own, whose embedding.json asks for what the installed libcxx22 is not. The reason
#       names the libc++ of libnode's load commands, though a search by symbol would name the other
prefix asks; rm "$P/lib/libnode.137.dylib"
ln "$N/node24/lib/libnode.137.dylib" "$P/lib/" 2>/dev/null || cp "$N/node24/lib/libnode.137.dylib" "$P/lib/"
core core-asks.dylib /usr/local/mavergreen/libcxx22/lib "$P/lib"
checked its-own-prefix "$P" accepted '' "$D/core-asks.dylib"
edit "\"min_version\": \"$min\"" '"min_version": "99.0.0-mavericks.1"'
checked libcxx-too-old "$P" refused "$installed is libcxx22 $(sed -n '/<key>version</{n;s/.*<string>\(.*\)<.*/\1/p;}' /usr/local/mavergreen/libcxx22/mavergreen.plist), older than 99.0.0-mavericks.1" "$D/core-asks.dylib"
edit '99.0.0-mavericks.1' "$min"
edit '"product": "libcxx22"' '"product": "libcxx23"'
checked another-product "$P" refused "$installed is libcxx22, not libcxx23" "$D/core-asks.dylib"
edit '"product": "libcxx23"' '"product": "libcxx22"'

# spec: electron/runtime/loader/EHNodeFacts.c -- the same libnode on a libcxx22 whose version can't be read
sed 's/22\.1\.8-mavericks\.[0-9]*/22/' "$N/libcxx22/mavergreen.plist" > "$D/other-cxx/mavergreen.plist"
prefix no-version; rm "$P/lib/libnode.137.dylib"; cp "$N/node24/lib/libnode.137.dylib" "$P/lib/"
"$CL/llvm-install-name-tool" -rpath /usr/local/mavergreen/libcxx22/lib "$D/other-cxx/lib" "$P/lib/libnode.137.dylib"
core core-no-version.dylib "$D/other-cxx/lib" "$P/lib"
checked libcxx-without-a-version "$P" refused "$D/other-cxx/lib/libc++.1.dylib has a version that isn't" "$D/core-no-version.dylib"

# spec: electron/runtime/loader/EHNodeFacts.c -- two cores in C, which name no C++ library in their load commands, the first with libnode and the second without
printf '%s\n' '#include "EHNodeFacts.h"' 'int node_facts_core(const char *prefix, char *why, size_t size) {' \
  '    EHNodeFacts facts;' '    return EHNodeFactsRead(prefix, &facts, why, size) || EHNodeImagesCheck(&facts, why, size);' '}' > "$D/c.c"
# shellcheck disable=SC2086
"$CC" $apple $strict $lld -dynamiclib -install_name @rpath/core-c.dylib -o "$D/core-c.dylib" "$D/c.c" "$D/facts.o" \
  -Wl,-needed_library,"$N/node24/lib/libnode.137.dylib" -framework CoreFoundation -Wl,-rpath,"$N/node24/lib"
# shellcheck disable=SC2086
"$CC" $apple $strict $lld -dynamiclib -install_name @rpath/core-alone.dylib -o "$D/core-alone.dylib" "$D/c.c" "$D/facts.o" -framework CoreFoundation
checked core-without-libcxx "$N/node24" refused 'core-c.dylib loads no libc++' "$D/core-c.dylib"
checked no-libnode-loaded "$N/node24" refused 'no libnode is loaded' "$D/core-alone.dylib"

[ "$fail" = 0 ] && echo "node-facts OK ($count checks)"
exit "$fail"
