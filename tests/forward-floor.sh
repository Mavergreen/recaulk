#!/bin/sh
# platform: host-agnostic -- builds x86_64 Mach-O with the assembly renamer and the forwarding generator; runs it on 10.9 (RECAULK_TEST_PHASE)
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
D="$(mktemp -d "${TMPDIR:-/tmp}/fwd-floor.XXXXXX")"
trap 'rm -rf "$D"' EXIT

if compiling; then
  xcc() { "$CC" $FLAGS -arch x86_64 -Os "$@"; }
  xcc -dynamiclib -install_name @executable_path/libmgsys.dylib -o "$(tbin libmgsys.dylib)" tests/c/forward_floor_sys.c
  printf '%s\n' _mgfl_value > "$D/symbols"
  # spec: build/build-lib.sh -- impl.o is renamed as a member is: rename-maps.sh reads it, cc-rename.sh compiles it again
  xcc -c tests/c/forward_floor_impl.c -o "$D/impl.o"
  sh build/rename-maps.sh "$D/symbols" "$D/maps" "$D/impl.o"
  RECAULK_RENAME_MAPS="$D/maps/dylib" sh build/cc-rename.sh "$CC" $FLAGS -arch x86_64 -Os -c tests/c/forward_floor_impl.c -o "$D/impl.o"
  SDK="$SDK" sh build/gen-trampolines.sh "$D/symbols" "$D/fwd"
  # spec: build/gen-trampolines.sh -- fwd-resolve.o compiled again as it compiles it, its dlsym and
  #       NSVersionOfRunTimeLibrary renamed to the stand-ins
  mkdir "$D/stand-ins"
  printf '_dlsym _mgfl_counting_dlsym\n_NSVersionOfRunTimeLibrary _mgfl_nsversion\n' > "$D/stand-ins/fwd-resolve.map"
  RECAULK_RENAME_MAPS="$D/stand-ins" sh build/cc-rename.sh "$CC" $FLAGS -arch x86_64 -Os -fPIC -Wall \
    -c src/forward/resolve.c -o "$D/fwd/fwd-resolve.o" \
    || { echo "FAIL: could not point fwd-resolve.o's dlsym and NSVersionOfRunTimeLibrary at the stand-ins"; exit 1; }
  "$NM" -u "$D/fwd/fwd-resolve.o" | grep -qx _mgfl_counting_dlsym \
    || { echo "FAIL: fwd-resolve.o does not call the dlsym stand-in _mgfl_counting_dlsym"; exit 1; }
  # spec: src/xnu_version.h -- a sysctl here would be a request a (deny default) sandbox denies
  if "$NM" -u "$D/fwd/fwd-resolve.o" | grep -qx -e _sysctl -e _sysctlbyname; then
    echo "FAIL: fwd-resolve.o asks the kernel its version with a sysctl"; exit 1
  fi
  recaulk_archive "$D/libfl.a" "$D/impl.o" "$D"/fwd/fwd-*.o
  xcc -o "$(tbin impl-path)" tests/c/forward_floor.c "$D/libfl.a"
  xcc -o "$(tbin forward-path)" tests/c/forward_floor.c "$D/libfl.a" "$(tbin libmgsys.dylib)"
  check_loads "$(tbin impl-path)" "$(tbin forward-path)" "$(tbin libmgsys.dylib)"
fi
runtime_half
fail=0
# spec: build/forward-set.sh -- the forwarded set is what the 10.9 SDK does not export, so on 10.9
#       a lookup can only fail, and a failing dlsym allocates
check() {
  got="$(MGFL_XNU="$2" "$(tbin "$1")" 2>&1)" || { echo "FAIL: $1 on xnu-$2 exited non-zero: $got"; fail=1; return; }
  want="$(printf 'lookups %s\nvalue %s\nagain %s\n' "$3" "$4" "$4")"
  [ "$got" = "$want" ] && return
  echo "FAIL: $1 on xnu-$2 printed, against what it should:"
  printf '%s\n' "$got" > "$D/got"; printf '%s\n' "$want" > "$D/want"
  diff "$D/want" "$D/got" | sed 's/^/  /' || true
  [ "$2" != 2422 ] || [ "$(sed -n 's/^lookups //p' "$D/got")" = 0 ] \
    || echo "FAIL: $1: on 10.9 a forwarded function looked itself up; from inside an allocator (upstream rustc's jemalloc locks with os_unfair_lock) dlsym's allocation re-enters it and crashes"
  fail=1
}
check impl-path 2422 0 7
check forward-path 2422 0 7
check impl-path 12377 1 7
check forward-path 12377 1 1007
[ "$fail" = 0 ] && echo "forward-floor OK"
exit $fail
