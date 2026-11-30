#!/bin/sh
# platform: host-agnostic -- runs the top-level Makefile with clang22 and the release's SDK (tests/helpers/built.sh)
# spec: build/build-tree.sh -- make hands build-tree.sh its variables with their defaults, refuses a bad SDK or ARCHS at once,
#       rebuilds from an empty WORK, builds each arch in WORK/<arch> (issue #36), and make clean removes OUT and WORK
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
D="$(mktemp -d "${TMPDIR:-/tmp}/makefile-inputs.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }
# platform: a make running this test (make test) passes its own variables down through MAKEFLAGS
unset MAKEFLAGS MFLAGS MAKELEVEL MAKEOVERRIDES

# spec: build/build-tree.sh -- `make -n` prints the build-tree.sh run, carrying every default, and builds nothing
ls -a > "$D/before"
"$MAKE" -n > "$D/n.out" 2>&1 || bad "make -n failed: $(cat "$D/n.out")"
ls -a > "$D/after"
cmp -s "$D/before" "$D/after" || bad "make -n wrote into the checkout: $(diff "$D/before" "$D/after" | grep '^>' | tr '\n' ' ')"
line="$(grep 'sh build/build-tree.sh' "$D/n.out" || :)"
[ -n "$line" ] || bad "make -n prints no build-tree.sh run: $(cat "$D/n.out")"
for kv in "CC='clang'" "SDK=''" "AR='ar'" "ARFLAGS='rcs'" "NM='nm'" "ARCHS='x86_64'" \
    "TARGET_FLAGS='-mmacosx-version-min=10.9'" "LIPO='lipo'" "LINK_FLAGS=''" "MP_MAKEFLAGS=''" "REPRO_FLAGS=''" \
    "OBJC_BRIDGE_FLAGS=''" "OUT='out'" "WORK='obj'" "INSTALL_NAME='/usr/local/mavergreen/recaulk/lib/libRecaulkSystem.dylib'"; do
  case " $line " in *" $kv "*) ;; *) bad "make -n's build-tree.sh run does not carry $kv: $line" ;; esac
done
# spec: README.md "Building from a clone" -- make test runs the plain list with make's tree and tools, and leaves the phase
#       to tests/helpers/built.sh
"$MAKE" -n test > "$D/t.out" 2>&1 || bad "make -n test failed: $(cat "$D/t.out")"
line="$(grep 'sh build/run-plain-tests.sh tests/plain-tests.txt$' "$D/t.out" || :)"
[ -n "$line" ] || bad "make -n test prints no run-plain-tests.sh run: $(cat "$D/t.out")"
for kv in "CC='clang'" "CXX='clang++'" "SDK=''" "NM='nm'" "TARGET_FLAGS='-mmacosx-version-min=10.9'" "RECAULK_TREE='out'" \
    "RECAULK_WORK='obj'"; do
  case " $line " in *" $kv "*) ;; *) bad "make -n test's run does not carry $kv: $line" ;; esac
done
case "$line" in *'unset MAVERICKS_ROOT RECAULK_TEST_PHASE;'*) ;; *) bad "make test does not unset RECAULK_TEST_PHASE: $line" ;; esac
grep -q 'sh build/run-plain-tests.sh tests/plain-tests.txt check$' "$D/t.out" \
  && bad "make -n test runs the check section: $(cat "$D/t.out")"
"$MAKE" -n check > "$D/c.out" 2>&1 || bad "make -n check failed: $(cat "$D/c.out")"
grep -q 'sh build/run-plain-tests.sh tests/plain-tests.txt check$' "$D/c.out" \
  || bad "make -n check prints no run of the check section: $(cat "$D/c.out")"

# spec: build/build-tree.sh -- refused LABEL MESSAGE MAKE-ARGS...: make fails within seconds, saying MESSAGE, and leaves no WORK
refused() {
  _r_label="$1"; _r_msg="$2"; shift 2
  _r_start="$(date +%s)"; _r_rc=0
  "$MAKE" "$@" OUT="$D/refused out" WORK="$D/refused work" > "$D/refused.out" 2>&1 || _r_rc=$?
  _r_took=$(($(date +%s) - _r_start))
  [ "$_r_rc" -ne 0 ] || bad "make $_r_label succeeded"
  grep -qxF -- "$_r_msg" "$D/refused.out" || bad "make $_r_label does not say '$_r_msg': $(cat "$D/refused.out")"
  [ "$_r_took" -le 10 ] || bad "make $_r_label took ${_r_took}s to fail"
  [ ! -e "$D/refused work" ] || bad "make $_r_label made WORK before refusing"
}
refused SDK=/nonexistent 'SDK=/nonexistent is not an SDK (no SDKSettings.plist)' SDK=/nonexistent
refused 'ARCHS="x86_64 i386"' 'ARCHS: only x86_64 is built so far (issue #36)' ARCHS="x86_64 i386"

# spec: build/build-tree.sh -- an OUT or WORK holding the checkout is refused before anything is removed. / is checked on
#       the guard alone, which removes nothing; make and make clean are checked in a copy of the Makefile and the two
#       scripts they run, so a guard that let one through would remove only this test's directory
. build/tree-lib.sh
ln -s / "$D/root link"
for d in / "$D/root link" "$MAVERICKS_ROOT" "$MAVERICKS_ROOT/" "$MAVERICKS_ROOT/.."; do
  recaulk_holds_checkout "$d" || bad "recaulk_holds_checkout does not see that $d holds the checkout"
done
for d in "$D" "$MAVERICKS_ROOT/build" "$D/nonexistent"; do
  ! recaulk_holds_checkout "$d" || bad "recaulk_holds_checkout says $d holds the checkout"
done
C="$D/outer dir/clone"
mkdir -p "$C/build"
cp Makefile "$C/"
cp build/build-tree.sh build/tree-lib.sh "$C/build/"
for target in all clean; do
  for v in "WORK=$D/outer dir" "OUT=$D/outer dir" OUT=. WORK=..; do
    _h_rc=0
    (unset MAVERICKS_ROOT; "$MAKE" -C "$C" "$v" "$target") > "$D/holder.out" 2>&1 || _h_rc=$?
    [ "$_h_rc" -ne 0 ] || bad "make $target $v succeeded"
    grep -q 'holds the checkout, which emptying it would delete$' "$D/holder.out" \
      || bad "make $target $v does not refuse an OUT or WORK holding the checkout: $(cat "$D/holder.out")"
    [ -f "$C/Makefile" ] && [ -f "$C/build/build-tree.sh" ] || bad "make $target $v removed the checkout"
  done
done
# spec: Makefile -- a MAVERICKS_ROOT exported from another checkout (build/lib.sh exports one) names neither the tree make
#       builds nor the one its guard protects: the copy's own checkout is still refused as WORK's contents
_h_rc=0
MAVERICKS_ROOT="$PWD" "$MAKE" -C "$C" "WORK=$D/outer dir" clean > "$D/holder.out" 2>&1 || _h_rc=$?
[ "$_h_rc" -ne 0 ] && grep -q 'holds the checkout, which emptying it would delete$' "$D/holder.out" \
  || bad "with another checkout's MAVERICKS_ROOT, make clean does not refuse a WORK holding its own: $(cat "$D/holder.out")"
[ -f "$C/Makefile" ] || bad "with another checkout's MAVERICKS_ROOT, make clean removed its own checkout"

# spec: build/build-tree.sh -- the release's toolchain, as build/build-lib.sh passes it, into an OUT and a WORK holding a space
set -- SDK="$SDK" AR="$AR" ARFLAGS="--format=darwin rcs" NM="$NM" LIPO="$LIPO" TARGET_FLAGS="$TARGET_FLAGS" \
  LINK_FLAGS="-fuse-ld=lld --ld-path=$(recaulk_shq "$CL/bin/ld64.lld")" \
  MP_MAKEFLAGS="ARX=$(recaulk_shq "$(recaulk_shq "$AR")") BUILDSLIBFLAGS=--format=darwin\\ -qs" \
  OUT="$D/out dir" WORK="$D/work dir"
O="$D/out dir"; W1="$D/work dir"
"$MAKE" "$@" CC="$CC" > "$D/first.log" 2>&1 || { tail -30 "$D/first.log"; echo "FAIL: the first make failed"; exit 1; }
for f in lib/librecaulk.a lib/librecaulk-cxxabi-exports.a lib/librecaulk-objc.a lib/libRecaulkSystem.dylib \
    lib/stand-in/libRecaulkAppKit.dylib include/recaulk/sys/cdefs.h share/recaulk/unexported-symbols.txt \
    share/recaulk/objc-providers.json share/sdk-metadata/recipes.json; do
  [ -f "$O/$f" ] || bad "make left no $f in OUT"
done
# spec: https://github.com/Mavergreen/recaulk/issues/36 -- the arch's tree is in WORK/x86_64, and OUT's archive is x86_64 alone
[ -f "$W1/x86_64/librecaulk-dylib.a" ] || bad "make built nothing in WORK/x86_64"
info="$("$LIPO" -info "$O/lib/librecaulk.a" 2>&1)" || bad "lipo -info failed: $info"
case "$info" in
  Non-fat*' x86_64') ;;
  *) bad "lipo -info says '$info', not x86_64 alone" ;;
esac

# spec: build/build-tree.sh -- a second make, with another CC, starts from an emptied WORK: no object older than its start is
#       left for its archives to take
mkdir -p "$D/wrap dir"
{
  echo '#!/bin/sh'
  echo "# platform: host-agnostic -- logs each compile, then runs the first make's compiler"
  printf 'printf "%%s\\n" "$*" >> %s\n' "$(recaulk_shq "$D/cc.log")"
  printf 'exec %s "$@"\n' "$(recaulk_shq "$CC")"
} > "$D/wrap dir/cc"
chmod +x "$D/wrap dir/cc"
touch "$D/second-start"
# platform: HFS+ keeps whole seconds, so an object written in the start's second would look as old as the start
sleep 1
"$MAKE" "$@" CC="$D/wrap dir/cc" > "$D/second.log" 2>&1 || { tail -30 "$D/second.log"; echo "FAIL: the second make failed"; exit 1; }
grep -q -- ' -c ' "$D/cc.log" 2>/dev/null || bad "the second make did not compile through the changed CC"
stale="$(find "$W1" -name '*.o' ! -newer "$D/second-start" | head -5)"
[ -z "$stale" ] || bad "the second make left objects from the first: $stale"

# spec: build/build-tree.sh -- make clean removes OUT and WORK
"$MAKE" OUT="$O" WORK="$W1" clean > "$D/clean.log" 2>&1 || bad "make clean failed: $(cat "$D/clean.log")"
[ ! -e "$O" ] || bad "make clean left OUT"
[ ! -e "$W1" ] || bad "make clean left WORK"

# spec: https://github.com/Mavergreen/recaulk/issues/36 -- the x86_64 trampoline is a template beside gen-trampolines.sh, which holds none inline
[ -f build/trampoline-x86_64.s.in ] || bad "no build/trampoline-x86_64.s.in"
! grep -qE '<<|jmpq|\.section' build/gen-trampolines.sh || bad "build/gen-trampolines.sh still holds an inline template"

[ "$fail" = 0 ] && echo "PASS: makefile-inputs"
exit "$fail"
