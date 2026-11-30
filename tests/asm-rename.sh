#!/bin/sh
# platform: host-agnostic -- the renamer is awk over text; the compile checks use clang22 when one is
#           cached or fetchable, else a system clang, else say so and skip only that half
# spec: build/asm-rename.sh, build/cc-rename.sh -- renaming in a compiler's assembly, not in Mach-O
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/.."
fx=tests/fixtures/asm-rename
tmp="$(mktemp -d "${TMPDIR:-/tmp}/asm-rename.XXXXXX")"
trap 'rm -rf "${tmp:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }

for f in build/asm-rename.sh build/cc-rename.sh; do
  [ -f "$f" ] || { bad "$f is missing"; }
done
[ "$fail" = 0 ] || exit 1

sh build/asm-rename.sh "$fx/map.txt" "$fx/x86_64.s" "$tmp/x86_64.s" || bad "x86_64 rename failed"
cmp -s "$tmp/x86_64.s" "$fx/x86_64.expected.s" || { bad "x86_64 output differs"; diff "$fx/x86_64.expected.s" "$tmp/x86_64.s" || true; }

sh build/asm-rename.sh "$fx/map-i386.txt" "$fx/i386.s" "$tmp/i386.s" || bad "i386 rename failed"
cmp -s "$tmp/i386.s" "$fx/i386.expected.s" || { bad "i386 output differs"; diff "$fx/i386.expected.s" "$tmp/i386.s" || true; }

rc=0
sh build/asm-rename.sh "$fx/map-collide.txt" "$fx/collide.s" "$tmp/collide.s" 2> "$tmp/err" || rc=$?
[ "$rc" = 1 ] || bad "a NEW the input defines exited $rc, not 1"
grep -q '_bar' "$tmp/err" && grep -q '_foo' "$tmp/err" || bad "the collision message does not name both symbols: $(cat "$tmp/err")"

for c in comm set ref; do
  rc=0
  sh build/asm-rename.sh "$fx/map-i386.txt" "$fx/$c.s" "$tmp/$c.out" 2> "$tmp/err" || rc=$?
  [ "$rc" = 1 ] || bad "$c.s uses a NEW and exited $rc, not 1"
  grep -q '___recaulk_impl_foo' "$tmp/err" && grep -q '_foo' "$tmp/err" || bad "the $c.s message does not name both symbols: $(cat "$tmp/err")"
done

# platform: a map or input path may hold a space, as a checkout's may
mkdir "$tmp/a b"
cp "$fx/map.txt" "$tmp/a b/map.txt"; cp "$fx/x86_64.s" "$tmp/a b/in.s"
sh build/asm-rename.sh "$tmp/a b/map.txt" "$tmp/a b/in.s" "$tmp/a b/out.s" || bad "paths with spaces failed"
cmp -s "$tmp/a b/out.s" "$fx/x86_64.expected.s" || bad "paths with spaces gave different output"

# platform: pick a compiler for the compile-level half: clang22 if fetchable, else a system clang
cc=""
if [ -z "${RECAULK_ASM_RENAME_CC:-}" ]; then
  if [ -n "${SHIPYARD_SCRIPTS:-}" ] && p="$(sh build/fetch-clang22.sh 2>/dev/null)" && [ -x "$p/bin/clang" ]; then
    cc="$p/bin/clang"
  elif command -v clang > /dev/null 2>&1; then
    cc="$(command -v clang)"
  fi
else
  cc="$RECAULK_ASM_RENAME_CC"
fi
if [ -z "$cc" ]; then
  echo "note: no compiler found, so the cc-rename.sh compile checks did not run"
else
  # platform: the object's symbols come from nm; llvm-nm sits beside clang22, else the system's
  nm="nm"; [ -x "$(dirname "$cc")/llvm-nm" ] && nm="$(dirname "$cc")/llvm-nm"
  arch=""; flags=""
  case "$(uname -s)" in Darwin) arch="-arch x86_64" ;; *) flags="--target=x86_64-apple-macosx10.9" ;; esac
  mkdir "$tmp/s p/" 2>/dev/null || true
  mkdir "$tmp/maps" "$tmp/o u t"
  printf 'int foo(int a) { return a + 1; }\nint bar(int a) { return foo(a); }\n' > "$tmp/s p/f.c"
  printf '_foo ___recaulk_impl_foo\n' > "$tmp/maps/f.map"
  printf '#define PRE 1\n' > "$tmp/s p/pre.h"
  # shellcheck disable=SC2086
  RECAULK_RENAME_MAPS="$tmp/maps" sh build/cc-rename.sh "$cc" $arch $flags -O1 -DX=1 -MMD -MT x -include "$tmp/s p/pre.h" -c "$tmp/s p/f.c" -o "$tmp/o u t/f.o" \
    || bad "cc-rename.sh failed on a mapped file"
  syms="$("$nm" -g "$tmp/o u t/f.o" 2>&1)"
  case "$syms" in *"T ___recaulk_impl_foo"*) ;; *) bad "___recaulk_impl_foo is not defined: $syms" ;; esac
  case "$syms" in *" _foo"*|*"T _foo"*) bad "_foo is still in the object: $syms" ;; esac
  # spec: build/cc-rename.sh -- a file with no map is byte-identical to a direct compile
  cp "$tmp/s p/f.c" "$tmp/s p/g.c"
  # shellcheck disable=SC2086
  RECAULK_RENAME_MAPS="$tmp/maps" sh build/cc-rename.sh "$cc" $arch $flags -O1 -c "$tmp/s p/g.c" -o "$tmp/o u t/g1.o" || bad "unmapped wrapper compile failed"
  # shellcheck disable=SC2086
  "$cc" $arch $flags -O1 -c "$tmp/s p/g.c" -o "$tmp/o u t/g2.o" || bad "direct compile failed"
  cmp -s "$tmp/o u t/g1.o" "$tmp/o u t/g2.o" || bad "an unmapped file differs from a direct compile"
  # platform: Apple clang 6 refuses -g when assembling, so a mapped -g compile must still work
  printf 'int foo(int a) { return a + 1; }\n' > "$tmp/s p/h.c"
  printf '_foo ___recaulk_impl_foo\n' > "$tmp/maps/h.map"
  # shellcheck disable=SC2086
  RECAULK_RENAME_MAPS="$tmp/maps" sh build/cc-rename.sh "$cc" $arch $flags -g -O1 -c "$tmp/s p/h.c" -o "$tmp/o u t/h.o" || bad "a mapped -g compile failed"
  # platform: a spaced output directory escapes in a dependency target (o\ u\ t/h.o), as a direct compile writes it
  # shellcheck disable=SC2086
  RECAULK_RENAME_MAPS="$tmp/maps" sh build/cc-rename.sh "$cc" $arch $flags -MMD -c "$tmp/s p/h.c" -o "$tmp/o u t/h.o" || bad "a mapped -MMD compile failed"
  # shellcheck disable=SC2086
  "$cc" $arch $flags -MMD -c "$tmp/s p/h.c" -o "$tmp/o u t/h2.o" || bad "direct -MMD compile failed"
  [ "$(sed 's/h2\.o/h.o/' "$tmp/o u t/h2.d")" = "$(cat "$tmp/o u t/h.d")" ] || bad "the dependency file differs from a direct compile's: $(cat "$tmp/o u t/h.d")"
  # spec: build/cc-rename.sh -- a map that cannot be applied fails loudly
  cp "$fx/x86_64.s" "$tmp/s p/k.s"; printf '_foo ___recaulk_impl_foo\n' > "$tmp/maps/k.map"
  rc=0
  # shellcheck disable=SC2086
  RECAULK_RENAME_MAPS="$tmp/maps" sh build/cc-rename.sh "$cc" $arch $flags -c "$tmp/s p/k.s" -o "$tmp/o u t/k.o" 2> "$tmp/err" || rc=$?
  [ "$rc" != 0 ] || bad "a mapped .s source was compiled unrenamed"
  # spec: build/cc-rename.sh -- a cold function keeps its cold flag (n_desc 0x400, which ld64 uses to place it
  #       last) under its new name; a compiler that sets no such flag (Apple clang 6) has nothing to keep
  printf '%s\n' '__attribute__((cold, noinline)) int chill(int a) { return a * 7; }' 'int warm(int a) { return chill(a) + 1; }' > "$tmp/s p/cold.c"
  printf '_chill ___recaulk_impl_chill\n' > "$tmp/maps/cold.map"
  # shellcheck disable=SC2086
  "$cc" $arch $flags -Os -c "$tmp/s p/cold.c" -o "$tmp/o u t/cold-direct.o" || bad "a direct compile of cold.c failed"
  # platform: nm -x prints n_desc as its fourth field in cctools' nm and llvm-nm alike; 10.9's nm -m shows no cold flag
  if "$nm" -x "$tmp/o u t/cold-direct.o" | awk '$NF == "_chill" && substr($4, 2, 1) ~ /[4567cdefCDEF]/ { f = 1 } END { exit !f }'; then
    # shellcheck disable=SC2086
    RECAULK_RENAME_MAPS="$tmp/maps" sh build/cc-rename.sh "$cc" $arch $flags -Os -c "$tmp/s p/cold.c" -o "$tmp/o u t/cold.o" \
      || bad "cc-rename.sh failed on a cold function"
    "$nm" -x "$tmp/o u t/cold.o" | awk '$NF == "___recaulk_impl_chill" && substr($4, 2, 1) ~ /[4567cdefCDEF]/ { f = 1 } END { exit !f }' \
      || bad "___recaulk_impl_chill lost the cold flag _chill has in a direct compile: $("$nm" -x "$tmp/o u t/cold.o" 2>&1 | tr '\n' ' ')"
    ls "$tmp/o u t" | grep -q 'rename' && bad "a temporary was left beside the object: $(ls "$tmp/o u t" | tr '\n' ' ')"
  else
    echo "note: $cc sets no cold flag on a cold function, so the cold-flag check did not run"
  fi
  # spec: build/cc-rename.sh -- a call with no object name passes through
  # shellcheck disable=SC2086
  RECAULK_RENAME_MAPS="$tmp/maps" sh build/cc-rename.sh "$cc" --version > /dev/null || bad "a call with no -o did not pass through"
  [ -s "$tmp/o u t/f.d" ] && grep -q 'f\.c' "$tmp/o u t/f.d" || bad "the dependency file is not beside the object"
  ls "$tmp/o u t" | grep -q '\.s$' && bad "a temporary .s was left beside the object"
fi

[ "$fail" = 0 ] || exit 1
echo "PASS: asm-rename"
