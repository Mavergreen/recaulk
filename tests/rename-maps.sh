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
  # spec: build/rename-maps.sh -- the reference only references _g, which another object defines, so it stays _g and reaches the trampoline
  [ ! -e "$D/m1/$k/ref.map" ] || bad "$k/ref.map exists for an object that only references _g: $(cat "$D/m1/$k/ref.map")"
  [ ! -e "$D/m1/$k/none.map" ] || bad "$k/none.map exists for an object defining none of the symbols"
done

# spec: build/rename-maps.sh -- a stale map from an earlier run is removed when the object now has nothing
mkdir -p "$D/m1/dylib" && printf 'x y\n' > "$D/m1/dylib/none.map"
sh build/rename-maps.sh "$D/symbols" "$D/m1" "$D/none.o" || bad "rename-maps failed on an object defining none"
[ ! -e "$D/m1/dylib/none.map" ] || bad "a stale map was kept"

: > "$D/empty"
rc=0; sh build/rename-maps.sh "$D/empty" "$D/m2" "$D/def.o" > /dev/null 2>&1 || rc=$?
[ "$rc" = 1 ] || bad "an empty symbol list exited $rc, want 1"

# spec: build/rename-maps.sh -- a hidden name and a MacPorts-private name become ___recaulk_<name> where an object defines or references it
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

# spec: build/rename-maps.sh -- a name both forwarded and hidden: impl renames it in the object that defines it, and the private rename
#       must not also name it there (the old order made it ___recaulk_impl_ before private ran), and since the
#       renamed definer no longer holds it hidden, an object that only references it keeps _helper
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

# spec: build/image-local-shadows.txt -- a hidden name the list gives its definer stays as it is there, and
#       only there: the same hidden name defined by a member of another name is renamed
printf '%s\n' '__attribute__((visibility("hidden"))) int pselect(int x) { return x + 4; }' > "$D/shadow.c"
mkdir "$D/listed" "$D/unlisted"
cc1 -c "$D/shadow.c" -o "$D/listed/recaulk-pselect.o"
cc1 -c "$D/shadow.c" -o "$D/unlisted/recaulk-other.o"
sh build/rename-maps.sh "$D/nothing" "$D/m8" "$D/listed/recaulk-pselect.o" || bad "rename-maps failed on a listed shadow"
if grep -q '^_pselect ' "$D/m8/static/recaulk-pselect.map" 2>/dev/null; then
  bad "static/recaulk-pselect.map renames _pselect, which build/image-local-shadows.txt lists for that member"
fi
sh build/rename-maps.sh "$D/nothing" "$D/m9" "$D/unlisted/recaulk-other.o" || bad "rename-maps failed on an unlisted shadow"
grep -qx '_pselect ___recaulk_pselect' "$D/m9/static/recaulk-other.map" 2>/dev/null \
  || bad "static/recaulk-other.map does not rename the hidden _pselect, which only recaulk-pselect.o may keep: $(cat "$D/m9/static/recaulk-other.map" 2>&1)"

# spec: build/rename-maps.sh -- a collision with the private name is refused at map time
printf '%s\n' 'int __mpls_x(int x) { return x; }' 'int __recaulk_mpls_x(int x) { return x + 1; }' > "$D/coll.c"
cc1 -c "$D/coll.c" -o "$D/coll.o"
rc=0; sh build/rename-maps.sh "$D/nothing" "$D/m6" "$D/coll.o" > "$D/err" 2>&1 || rc=$?
[ "$rc" = 1 ] || bad "a private-name collision exited $rc, want 1"
grep -q '___recaulk_mpls_x' "$D/err" || bad "the collision message does not name the private name: $(cat "$D/err")"

# spec: build/macports-wrapped.txt -- a name the list gives its member becomes ___recaulk_mp_<name> there, in both
#       maps, and the member's other forwarded names stay impl; a member lacking a listed name is refused
mkdir "$D/wrap" "$D/wrapstale"
printf '%s\n' 'unsigned long long mach_continuous_time(void) { return 1; }' \
  'unsigned long long mach_continuous_approximate_time(void) { return 2; }' \
  'int clock_gettime(int c, void *ts) { return c + (ts != 0); }' 'unsigned long long clock_gettime_nsec_np(int c) { return c + mach_continuous_time(); }' \
  'int timespec_get(void *ts, int b) { return clock_gettime(b, ts); }' > "$D/wrap.c"
cc1 -c "$D/wrap.c" -o "$D/wrap/mp-time.o"
printf '%s\n' 'int clock_gettime(int c, void *ts) { return c + (ts != 0); }' > "$D/wrapstale.c"
cc1 -c "$D/wrapstale.c" -o "$D/wrapstale/mp-time.o"
printf '%s\n' _clock_gettime _clock_gettime_nsec_np _mach_continuous_approximate_time _mach_continuous_time _timespec_get > "$D/wsyms"
sh build/rename-maps.sh "$D/wsyms" "$D/m10" "$D/wrap/mp-time.o" || bad "rename-maps failed on a wrapped member"
for k in dylib static; do
  for n in clock_gettime clock_gettime_nsec_np mach_continuous_approximate_time mach_continuous_time; do
    grep -qx "_$n ___recaulk_mp_$n" "$D/m10/$k/mp-time.map" 2>/dev/null || bad "$k/mp-time.map does not rename the wrapped _$n ___recaulk_mp_$n: $(cat "$D/m10/$k/mp-time.map" 2>&1)"
    ! grep -q "___recaulk_impl_$n\$" "$D/m10/$k/mp-time.map" 2>/dev/null || bad "$k/mp-time.map also renames the wrapped _$n impl"
  done
  grep -qx '_timespec_get ___recaulk_impl_timespec_get' "$D/m10/$k/mp-time.map" 2>/dev/null || bad "$k/mp-time.map does not impl-rename the unwrapped _timespec_get"
done
rc=0; sh build/rename-maps.sh "$D/wsyms" "$D/m11" "$D/wrapstale/mp-time.o" > "$D/err" 2>&1 || rc=$?
[ "$rc" = 1 ] || bad "a member lacking a wrapped name exited $rc, want 1"
grep -q '_mach_continuous_time' "$D/err" || bad "the stale-line message does not name the missing name: $(cat "$D/err")"

# spec: build/rename-maps.sh -- two objects with one name would share a map
mkdir "$D/sub"; cp "$D/def.o" "$D/sub/def.o"
rc=0; sh build/rename-maps.sh "$D/symbols" "$D/m7" "$D/def.o" "$D/sub/def.o" > "$D/err" 2>&1 || rc=$?
[ "$rc" = 1 ] || bad "two objects named def.o exited $rc, want 1"

# spec: build/rename-maps.sh -- paths with spaces
mkdir "$D/s p" && cp "$D/def.o" "$D/s p/def.o" && cp "$D/symbols" "$D/s p/symbols"
sh build/rename-maps.sh "$D/s p/symbols" "$D/o u t" "$D/s p/def.o" || bad "paths with spaces failed"
[ "$(cat "$D/o u t/dylib/def.map" 2>&1)" = "$want_impl" ] || bad "paths with spaces gave a different map"

[ "$fail" = 0 ] && echo "rename-maps OK"
exit "$fail"
