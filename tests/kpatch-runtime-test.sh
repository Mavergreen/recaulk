#!/bin/sh
# platform: host-agnostic -- builds RecaulkPatch.kext and a kext that patches the kernel through it; loads them only where asked, on a disposable 10.9.5 guest of its own (RECAULK_KPATCH_GUEST)
# spec: docs/kernel-patch-library.md -- on a running 13F1911: a plan of one site and one of two are applied, seen in the
#       kernel's bytes and in what the kernel does, and restored, 100 times under load; a kext unloads once its plans are
#       restored, and stays, working, when a changed byte refuses that; the library unloads only when nobody uses it; a
#       clash names the owner; and the rules a product keeps, kept and broken. It changes the running kernel, and ends with a kext
#       and a plan nothing can remove, so its guest is thrown away. The ordinary guest run passes over it, by line 2.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
fail=0
bad() { echo "FAIL: $*"; fail=1; }
O="$(dirname "$(tbin x)")"
# build DIR SRC NAME [CFLAGS]
build() {
  rm -rf "${O:?}/$1"
  VERSION=20991231.1 KEXT_SRC="$2" KEXT_NAME="$3" KEXT_CFLAGS="-Isrc/kpatch${4:+ $4}" sh build/build-kext.sh "$O/$1" > "$O/$1.log" 2>&1 \
    || { echo "FAIL: $1 did not build:"; sed 's/^/    | /' "$O/$1.log"; exit 1; }
  rm -rf "${O:?}/$1/tools"   # each build's own copy of the linker, which would travel to the guest
}
if compiling; then
  build lib src/kpatch RecaulkPatch
  U=tests/kext/kpatch-user
  build user $U RecaulkPatchUser
  build failstart $U RecaulkPatchUser -DUSER_FAIL_START
  build failafter $U RecaulkPatchUser -DUSER_FAIL_AFTER
  build atstart $U RecaulkPatchUser -DUSER_APPLY_AT_START
  build never $U RecaulkPatchUser -DUSER_LEAVE=KP_NEVER
  rm -rf "${O:?}/src2"; mkdir "$O/src2"
  for f in user.c plans.h Info.plist.in; do
    sed -e 's/kpatch-user/kpatch-user2/g' -e 's/kpatch_user/kpatch_user2/g' -e 's/RecaulkPatchUser/RecaulkPatchUser2/g' "$U/$f" > "$O/src2/$f"
  done
  build user2 "$O/src2" RecaulkPatchUser2
  "$CC" $FLAGS -arch x86_64 -Wall -Wextra -Werror tests/c/kpatch_trigger.c -o "$(tbin trigger)"
  check_loads "$(tbin trigger)"
fi
runtime_half
[ "${RECAULK_KEXT_LOAD:-}" = 1 ] || { echo "kpatch-runtime-test: patches the kernel, so runs only where RECAULK_KEXT_LOAD=1 (a disposable guest)"; exit 77; }
[ "$(sysctl -n kern.osversion)" = 13F1911 ] || { echo "FAIL: this is $(sysctl -n kern.osversion), and the plans are 13F1911's"; exit 1; }
sudo -n true || { echo "FAIL: loading kexts needs root, and sudo asks for a password"; exit 1; }
LIB=dev.mavergreen.recaulk.patch
ID=dev.mavergreen.recaulk.test.kpatch-user
d="$(mktemp -d "${TMPDIR:-/tmp}/kpatch-runtime.XXXXXX")"
cleanup() { rm -f "$d/load"; wait; sudo -n rm -rf "${d:?}"; }
trap cleanup EXIT
# platform: kextd refuses a kext not owned by root, so each is copied root:wheel first
for k in lib/RecaulkPatch user/RecaulkPatchUser failstart/RecaulkPatchUser failafter/RecaulkPatchUser atstart/RecaulkPatchUser \
  never/RecaulkPatchUser user2/RecaulkPatchUser2; do
  mkdir -p "$d/${k%/*}"
  sudo -n cp -R "$O/$k.kext" "$d/${k%/*}/"
  sudo -n chown -R root:wheel "$d/$k.kext"
done
loaded() { kextstat -l | awk -v id="$1" '$6 == id { f = 1 } END { exit !f }'; }
load() { sudo -n kextload -d "$d/lib/RecaulkPatch.kext" "$d/$1.kext" > "$d/load.log" 2>&1; }
unload() { sudo -n kextunload -b "$1" > "$d/unload.log" 2>&1; }
S=debug.recaulk_kpatch_user
now() { A="$(sysctl -n "$S")" || A=; }
word() { printf '%s\n' "$A" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
# act WORD: the kext does it, and A is its answer; again for up to 5 s while a CPU is missing, as a product would
act() {
  _i=0
  while :; do
    sudo -n sysctl -w "$S=$1" > /dev/null || { bad "the kext did not take '$1'"; A=; return; }
    now
    [ "$(word state)" = 3 ] && [ "$_i" -lt 50 ] || break
    _i=$((_i + 1)); retries=$((retries + 1)); sleep 0.1
  done
}
retries=0
# is WHAT ERR STATE: the answer's errno and state, src/kpatch/kpatch.h's numbers
is() { [ "$(word err) $(word state)" = "$2 $3" ] || bad "$1: want err=$2 state=$3, got: $A"; }
# bytes WHAT STOCK|NEW STOCK|NEW: the kernel's bytes at the first plan's site, and at the second's two
bytes() {
  case "$2" in stock) _a=5f ;; *) _a=4f ;; esac
  case "$3" in stock) _c="bcb5c5ff 4531e4" ;; *) _c="bc86c6ff 41b409" ;; esac
  [ "$(word attach) $(word call) $(word result)" = "$_a $_c" ] || bad "$1: want the kernel's bytes to be $_a $_c, got: $A"
}
# does WHAT N: what the kernel does with an event added already triggered
does() { _t="$("$(tbin trigger)")" || _t=failed; [ "$_t" = "$2" ] || bad "$1: want an added trigger delivered: $2, got: $_t"; }

! loaded dev.mavergreen.ringbuoy || { echo "FAIL: Ringbuoy is loaded, and it has these bytes already"; exit 1; }
! loaded $LIB || unload $LIB || { echo "FAIL: another RecaulkPatch.kext is loaded, and in use"; exit 1; }
does "stock" 0

# a start that fails before it applies leaves nothing, and frees the library
! load failstart/RecaulkPatchUser || bad "the kext whose start fails loaded"
! loaded $ID || bad "the kext whose start failed is still loaded"
loaded $LIB || bad "the library was not loaded for it: $(cat "$d/load.log")"
unload $LIB || bad "the library would not unload after it: $(cat "$d/unload.log")"

load user/RecaulkPatchUser || { echo "FAIL: the kext did not load: $(cat "$d/load.log")"; sudo -n dmesg | tail -20; exit 1; }
now; bytes "before anything" stock stock
act restore0; is "restoring what was never applied" 22 0
act apply0; is "one site applied" 0 1; bytes "one site applied" new stock; does "one site applied" 1
act apply1; is "two sites applied" 0 1; bytes "two sites applied" new new
act apply0; is "applied twice" 16 5
[ "${A#*why=}" = "clashes with kpatch-user/attach" ] || bad "a clash with itself says: $A"
! unload $LIB || bad "the library unloaded under a kext that uses it"

# a second product that wants the same bytes is told whose they are, and changes nothing
load user2/RecaulkPatchUser2 || bad "the second kext did not load: $(cat "$d/load.log")"
S=debug.recaulk_kpatch_user2
act apply1; is "the second product" 16 5; bytes "the second product" new new
[ "${A#*why=}" = "clashes with kpatch-user/restart" ] || bad "the clash does not name the first product's plan: $A"
S=debug.recaulk_kpatch_user
act restore1; is "two sites restored" 0 6; bytes "two sites restored" new stock
S=debug.recaulk_kpatch_user2
act apply1; is "the second product, once the first gave way" 0 1; bytes "the second product, once the first gave way" new new
unload ${ID}2 || bad "the second kext would not unload: $(cat "$d/unload.log")"
S=debug.recaulk_kpatch_user
now; bytes "the second kext unloaded" new stock
act restore0; is "one site restored" 0 6; bytes "one site restored" stock stock; does "one site restored" 0

# a byte changed behind the library's back: not applied; or, once applied, not restored, and the kext stays and works
act flip; act apply1; is "a changed byte" 3 4; bytes "a changed byte" stock stock
[ "$(word site)" = 0 ] || bad "the changed byte is in site 0, but it says: $A"
act flip; act apply1; is "the byte put back" 0 1
act flip; act restore1; is "restoring over a changed byte" 3 4; bytes "restoring over a changed byte" stock new
! unload $ID || bad "the kext unloaded with a plan it could not restore"
if loaded $ID; then
  act apply0; is "after a refused unload" 0 1; does "after a refused unload" 1
  act flip
fi
unload $ID || bad "the kext would not unload once the byte was back: $(cat "$d/unload.log")"
does "unloaded" 0

# a later plan refused does not fail a start that has applied one
load atstart/RecaulkPatchUser || bad "the kext that applies in its start did not load: $(cat "$d/load.log")"
now; is "a bad plan after a good one" 22 0; bytes "a bad plan after a good one" new stock; does "applied at start" 1
unload $ID || bad "the kext that applies in its start would not unload: $(cat "$d/unload.log")"
does "unloaded again" 0
unload $LIB || bad "the library would not unload with nobody using it: $(cat "$d/unload.log")"

# 100 times, while programs start and files are copied
: > "$d/load"
for i in 1 2 3; do ( while [ -e "$d/load" ]; do /usr/bin/true; done ) & done
( while [ -e "$d/load" ]; do cp /mach_kernel "$d/copy"; cat "$d/copy" > /dev/null; done ) &
load user/RecaulkPatchUser || bad "the kext did not load under load: $(cat "$d/load.log")"
i=0
while [ "$i" -lt 100 ] && [ "$fail" = 0 ]; do
  i=$((i + 1))
  act apply0; is "round $i" 0 1; act apply1; is "round $i" 0 1; bytes "round $i" new new; does "round $i" 1
  act restore1; is "round $i" 0 6; act restore0; is "round $i" 0 6; bytes "round $i" stock stock; does "round $i" 0
done
unload $ID || bad "the kext would not unload after $i rounds: $(cat "$d/unload.log")"
rm -f "$d/load"; wait
echo "kpatch-runtime-test: $i rounds under load, $retries retries for a missing CPU"

# last, what only a restart ends. A product that breaks the rule and fails its start after applying: its plan stays, owned
! load failafter/RecaulkPatchUser || bad "the kext that fails after applying loaded"
! loaded $ID || bad "the kext that failed after applying is still loaded"
does "a plan left behind" 1
! unload $LIB || bad "the library unloaded, and forgot a plan the kernel still holds"
load never/RecaulkPatchUser || bad "the kext that never leaves did not load: $(cat "$d/load.log")"
act apply0; is "over a plan left behind" 16 5
[ "${A#*why=}" = "clashes with kpatch-user/attach" ] || bad "a clash with a plan left behind does not name its owner: $A"
act apply1; is "a plan that never leaves" 0 1
act restore1; is "restoring a plan that never leaves" 22 0; bytes "restoring a plan that never leaves" new new
! unload $ID || bad "a kext whose plan never leaves unloaded"
loaded $ID || bad "a kext whose plan never leaves is gone"
[ "$fail" = 0 ] && echo "kpatch-runtime OK"
exit $fail
