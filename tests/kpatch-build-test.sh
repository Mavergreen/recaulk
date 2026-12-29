#!/bin/sh
# platform: host-agnostic -- builds RecaulkPatch.kext, and the probe kexts tests/guest/kpatch-boot.sh loads, on any host; asks 10.9's kxld to link it (kextutil -n, no load) on 10.9 (RECAULK_TEST_PHASE)
# spec: docs/kernel-patch-library.md -- the library is an MH_KEXT_BUNDLE, reproducible, with exactly its interface's
#       exports, importing only from the public 10.9 KPI libraries its Info.plist names, and with no IOKitPersonalities.
#       RecaulkKPI.kext stays free of what writes to the kernel: it never imports mp_rendezvous.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
. tests/helpers/kext.sh
fail=0
bad() { echo "FAIL: $*"; fail=1; }
O="$(dirname "$(tbin x)")"
N=RecaulkPatch
K="$O/n/$N.kext"
# spec: docs/kernel-patch-library.md "Tests" -- kp_build OUT VERSION [SRC NAME]: the library, or a kext that uses it
kp_build() {
  VERSION="$2" KEXT_SRC="${3:-src/kpatch}" KEXT_NAME="${4:-$N}" KEXT_CFLAGS=-Isrc/kpatch sh build/build-kext.sh "$1" > "$1.log" 2>&1 \
    || { echo "FAIL: ${4:-$N} did not build:"; sed 's/^/    | /' "$1.log"; exit 1; }
  rm -rf "${1:?}/tools"   # each build's own copy of the linker, which would travel to the guest
}
if compiling; then
  rm -rf "${O:?}/n" "$O/n1" "$O/again" "$O/kpi" "$O/src" "$O/probe" "$O/probe2" "$O/probe3"
  mkdir -p "$O/again" "$O/src"
  kp_build "$O/n" 20991231.1
  kp_build "$O/again/deeper" 20991231.1
  kp_build "$O/n1" 20991231.2
  bin="$K/Contents/MacOS/$N"
  # platform: mach_header_64 filetype 0xb is MH_KEXT_BUNDLE
  "$OTOOL" -hv "$bin" | grep -q 'KEXTBUNDLE' || bad "the binary is not MH_KEXT_BUNDLE"
  "$NM" -m "$bin" | awk '/ external / && !/private external/ && !/undefined/ { print $NF }' | LC_ALL=C sort -u > "$O/got"
  printf '%s\n' _kmod_info _kp_apply _kp_resolve _kp_restore > "$O/want"
  cmp -s "$O/want" "$O/got" || bad "its exports differ (< missing, > extra): $(diff "$O/want" "$O/got" | grep '^[<>]' | tr '\n' ' ')"
  for f in Contents/Info.plist "Contents/MacOS/$N"; do
    cmp -s "$K/$f" "$O/again/deeper/$N.kext/$f" || bad "$f differs between two builds"
  done
  p="$K/Contents/Info.plist"
  want() { got="$(plist "$p" get "$1" || echo '<absent>')"; [ "$got" = "$2" ] || bad "$1 is '$got', want '$2'"; }
  want CFBundleIdentifier dev.mavergreen.recaulk.patch
  want CFBundleExecutable $N
  want CFBundlePackageType KEXT
  want OSBundleCompatibleVersion 1.0.0
  want CFBundleVersion 9912.31.1
  want CFBundleShortVersionString 20991231.1
  plist "$p" get IOKitPersonalities >/dev/null 2>&1 && bad "it has IOKitPersonalities; a library kext has none"
  : > "$O/available"
  for l in $(plist "$p" get OSBundleLibraries); do
    id="${l%%=*}"
    case "$id" in com.apple.kpi.private) bad "it names $id, which only Apple's kexts may link" ;; com.apple.kpi.*) ;; *) bad "it names $id" ;; esac
    [ "${l#*=}" = 13.0.0 ] || bad "$id is at ${l#*=}, want 13.0.0"
    [ -f "tests/fixtures/kpi-10.9/$id.txt" ] && cat "tests/fixtures/kpi-10.9/$id.txt" >> "$O/available"
  done
  LC_ALL=C sort -u -o "$O/available" "$O/available"
  # spec: docs/kernel-patch-library.md "Tests" -- imports DIR: the names DIR's objects leave undefined. platform: libkmod.a, linked last, supplies _start and _stop
  imports() {
    "$NM" -m "$1"/obj/*.o | awk '!/undefined/ { print $NF }' | LC_ALL=C sort -u > "$O/defined"
    "$NM" -u "$1"/obj/*.o | awk 'NF { print $NF }' | grep -v ':$' | LC_ALL=C sort -u | LC_ALL=C comm -23 - "$O/defined" \
      | grep -vx -e __start -e __stop
  }
  imports "$O/n" > "$O/undefined" || bad "the library imports nothing, so this test checks nothing"
  missing="$(LC_ALL=C comm -23 "$O/undefined" "$O/available" | tr '\n' ' ')"
  [ -z "$missing" ] || bad "imported but no named 10.9 KPI library exports them: $missing"

  kext_build "$O/kpi"
  rm -rf "${O:?}/kpi/tools"
  imports "$O/kpi" > "$O/kpi-undefined" || bad "RecaulkKPI imports nothing, so this test checks nothing"
  ! grep '^_mp_rendezvous' "$O/kpi-undefined" || bad "RecaulkKPI.kext imports what writes to a parked kernel"

  # spec: tests/guest/kpatch-boot.sh -- a second product that takes any library, and a third that needs the newer one
  kp_build "$O/probe" 20991231.1 tests/kext/kpatch-probe RecaulkPatchProbe
  for i in 2 3; do
    cp -R tests/kext/kpatch-probe "$O/src/probe$i"
    for f in "$O/src/probe$i"/*; do
      sed -e "s/kpatch-probe/kpatch-probe$i/g" -e "s/kpatch_probe/kpatch_probe$i/g" -e "s/RecaulkPatchProbe/RecaulkPatchProbe$i/g" "$f" > "$O/src/t"
      if [ "$i" = 3 ]; then sed '/dev.mavergreen.recaulk.patch<\/key>/{n;s/1\.0\.0/9912.31.2/;}' "$O/src/t" > "$f"; else cat "$O/src/t" > "$f"; fi
    done
    kp_build "$O/probe$i" 20991231.1 "$O/src/probe$i" "RecaulkPatchProbe$i"
  done
  need() { plist "$O/$1/$2.kext/Contents/Info.plist" get OSBundleLibraries | tr ' ' '\n' | sed -n 's/^dev.mavergreen.recaulk.patch=//p'; }
  [ "$(need probe2 RecaulkPatchProbe2)" = 1.0.0 ] || bad "the second probe needs '$(need probe2 RecaulkPatchProbe2)', not 1.0.0"
  [ "$(need probe3 RecaulkPatchProbe3)" = 9912.31.2 ] || bad "the third probe needs '$(need probe3 RecaulkPatchProbe3)', not 9912.31.2"
fi
# spec: docs/kernel-patch-library.md "Tests" -- runtime_half ends a build-only run with 0, so what failed above says so first
[ "$fail" = 0 ] || exit 1
runtime_half
# platform: kextutil -n links without loading and needs no root (as tests/kext-link.sh)
out="$(kextutil -n -e -r /System/Library/Extensions -arch x86_64 -k /mach_kernel \
  -a dev.mavergreen.recaulk.patch@0xffffff7f80a00000 -s "$O/n" "$K" 2>&1)" || bad "kxld would not link it: $out"
[ "$fail" = 0 ] && echo "kpatch-build OK"
exit $fail
