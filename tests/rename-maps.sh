#!/bin/sh
# platform: host-agnostic -- compiles x86_64 Mach-O objects and reads them with nm; clang22 when cached or
#           fetchable, else a system clang (RECAULK_RENAME_MAPS_CC overrides), else exit 77
# spec: README.md "How to use" -- a forwarded name an object defines becomes ___recaulk_impl_<name> there; a
#       hidden name or a MacPorts-private name becomes ___recaulk_<name> in every member that defines or
#       references it, so members that share it still link together
set -eu
cd "$(dirname "$0")/.."
D="$(mktemp -d "${TMPDIR:-/tmp}/rename-maps.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }

cc="${RECAULK_RENAME_MAPS_CC:-}"
if [ -z "$cc" ]; then
  if [ -n "${SHIPYARD_SCRIPTS:-}" ] && p="$(sh build/fetch-clang22.sh 2>/dev/null)" && [ -x "$p/bin/clang" ]; then
    cc="$p/bin/clang"
  elif command -v clang > /dev/null 2>&1; then
    cc="$(command -v clang)"
  fi
fi
[ -n "$cc" ] || { echo "SKIP: no compiler found"; exit 77; }
# platform: the object's symbols come from nm; llvm-nm sits beside clang22, else the system's
[ -n "${NM:-}" ] || { NM=nm; [ -x "$(dirname "$cc")/llvm-nm" ] && NM="$(dirname "$cc")/llvm-nm"; }
export NM
arch=""; flags=""
case "$(uname -s)" in Darwin) arch="-arch x86_64" ;; *) flags="--target=x86_64-apple-macosx10.9" ;; esac
cc1() { # shellcheck disable=SC2086
  "$cc" $arch $flags -Os "$@"
}

printf '%s\n' '__attribute__((noinline)) int g(int x) { return x * 3; }' 'int f(int x) { return g(x) + 1; }' > "$D/def.c"
printf '%s\n' 'int g(int);' 'int h(int x) { return g(x) - 1; }' > "$D/ref.c"
for n in def ref; do cc1 -c "$D/$n.c" -o "$D/$n.o"; done
printf '%s\n' _f _g > "$D/symbols"
cp "$D/def.o" "$D/pad.o"
printf '\n\n\n\n' >> "$D/pad.o"
# platform: clang 6 (10.9) gives each function an _<n>.eh symbol; Xcode 26's clang emits compact unwind and none, as -fno-asynchronous-unwind-tables does here
cc1 -fno-asynchronous-unwind-tables -c "$D/def.c" -o "$D/noeh.o"
printf '%s\n' 'int k(int x) { return x; }' > "$D/none.c"
cc1 -c "$D/none.c" -o "$D/none.o"

want_impl='_f ___recaulk_impl_f
_f.eh ___recaulk_impl_f.eh
_g ___recaulk_impl_g
_g.eh ___recaulk_impl_g.eh'
sh build/rename-maps.sh "$D/symbols" "$D/m1" "$D/def.o" "$D/ref.o" "$D/pad.o" "$D/noeh.o" "$D/none.o" || bad "rename-maps failed on well-formed objects"
for k in dylib static; do
  for o in def pad noeh; do
    [ "$(cat "$D/m1/$k/$o.map" 2>&1)" = "$want_impl" ] || bad "$k/$o.map is not the f and g renames: $(cat "$D/m1/$k/$o.map" 2>&1)"
  done
  # the reference only references _g, which another object defines, so it stays _g and reaches the trampoline
  [ ! -e "$D/m1/$k/ref.map" ] || bad "$k/ref.map exists for an object that only references _g: $(cat "$D/m1/$k/ref.map")"
  [ ! -e "$D/m1/$k/none.map" ] || bad "$k/none.map exists for an object defining none of the symbols"
done

# a stale map from an earlier run is removed when the object now has nothing
mkdir -p "$D/m1/dylib" && printf 'x y\n' > "$D/m1/dylib/none.map"
sh build/rename-maps.sh "$D/symbols" "$D/m1" "$D/none.o" || bad "rename-maps failed on an object defining none"
[ ! -e "$D/m1/dylib/none.map" ] || bad "a stale map was kept"

: > "$D/empty"
rc=0; sh build/rename-maps.sh "$D/empty" "$D/m2" "$D/def.o" > /dev/null 2>&1 || rc=$?
[ "$rc" = 1 ] || bad "an empty symbol list exited $rc, want 1"

# a hidden name and a MacPorts-private name become ___recaulk_<name> where an object defines or references it
printf '%s\n' '__attribute__((visibility("hidden"), noinline)) int helper(int x) { return x * 3; }' \
  'int __mpls_shared(int x) { return x + 2; }' 'int api_def(int x) { return helper(x) + __mpls_shared(x); }' > "$D/pdef.c"
printf '%s\n' 'int helper(int);' 'int __mpls_shared(int);' 'int api_ref(int x) { return helper(x) - __mpls_shared(x); }' > "$D/pref.c"
for n in pdef pref; do cc1 -c "$D/$n.c" -o "$D/$n.o"; done
printf '%s\n' _nothing > "$D/nothing"
sh build/rename-maps.sh "$D/nothing" "$D/m3" "$D/pdef.o" "$D/pref.o" || bad "rename-maps failed on private objects"
want_priv='___mpls_shared ___recaulk_mpls_shared
___mpls_shared.eh ___recaulk_mpls_shared.eh
_helper ___recaulk_helper
_helper.eh ___recaulk_helper.eh'
for o in pdef pref; do
  [ "$(cat "$D/m3/static/$o.map" 2>&1)" = "$want_priv" ] || bad "static/$o.map is not the helper and __mpls_shared renames: $(cat "$D/m3/static/$o.map" 2>&1)"
  [ ! -e "$D/m3/dylib/$o.map" ] || bad "dylib/$o.map holds private renames: $(cat "$D/m3/dylib/$o.map")"
done

# a name both forwarded and hidden: impl renames it in the object that defines it, and the private rename
# must not also name it there (the old order made it ___recaulk_impl_ before private ran), and since the
# renamed definer no longer holds it hidden, an object that only references it keeps _helper
printf '%s\n' _api_def _helper > "$D/both"
sh build/rename-maps.sh "$D/both" "$D/m5" "$D/pdef.o" "$D/pref.o" || bad "rename-maps failed on a name both forwarded and hidden"
want_both='_api_def ___recaulk_impl_api_def
_api_def.eh ___recaulk_impl_api_def.eh
_helper ___recaulk_impl_helper
_helper.eh ___recaulk_impl_helper.eh'
[ "$(cat "$D/m5/dylib/pdef.map" 2>&1)" = "$want_both" ] || bad "dylib/pdef.map: $(cat "$D/m5/dylib/pdef.map" 2>&1)"
want_both_s="$want_both
___mpls_shared ___recaulk_mpls_shared
___mpls_shared.eh ___recaulk_mpls_shared.eh"
[ "$(cat "$D/m5/static/pdef.map" 2>&1)" = "$want_both_s" ] || bad "static/pdef.map: $(cat "$D/m5/static/pdef.map" 2>&1)"
[ "$(cat "$D/m5/static/pref.map" 2>&1)" = "$(printf '%s\n' '___mpls_shared ___recaulk_mpls_shared' '___mpls_shared.eh ___recaulk_mpls_shared.eh')" ] \
  || bad "static/pref.map: $(cat "$D/m5/static/pref.map" 2>&1)"
[ ! -e "$D/m5/dylib/pref.map" ] || bad "dylib/pref.map exists for an object defining no forwarded name"

# a collision with the private name is refused at map time
printf '%s\n' 'int __mpls_x(int x) { return x; }' 'int __recaulk_mpls_x(int x) { return x + 1; }' > "$D/coll.c"
cc1 -c "$D/coll.c" -o "$D/coll.o"
rc=0; sh build/rename-maps.sh "$D/nothing" "$D/m6" "$D/coll.o" > "$D/err" 2>&1 || rc=$?
[ "$rc" = 1 ] || bad "a private-name collision exited $rc, want 1"
grep -q '___recaulk_mpls_x' "$D/err" || bad "the collision message does not name the private name: $(cat "$D/err")"

# two objects with one name would share a map
mkdir "$D/sub"; cp "$D/def.o" "$D/sub/def.o"
rc=0; sh build/rename-maps.sh "$D/symbols" "$D/m7" "$D/def.o" "$D/sub/def.o" > "$D/err" 2>&1 || rc=$?
[ "$rc" = 1 ] || bad "two objects named def.o exited $rc, want 1"

# paths with spaces
mkdir "$D/s p" && cp "$D/def.o" "$D/s p/def.o" && cp "$D/symbols" "$D/s p/symbols"
sh build/rename-maps.sh "$D/s p/symbols" "$D/o u t" "$D/s p/def.o" || bad "paths with spaces failed"
[ "$(cat "$D/o u t/dylib/def.map" 2>&1)" = "$want_impl" ] || bad "paths with spaces gave a different map"

[ "$fail" = 0 ] && echo "rename-maps OK"
exit "$fail"
