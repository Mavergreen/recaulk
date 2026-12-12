#!/bin/sh
# platform: host-agnostic -- compiles against the 10.9 SDK
# spec: README.md "Declarations" -- <zlib.h> and <zconf.h> define zlib 1.2.7's z_const (const under ZLIB_CONST,
#       else empty) and z_crc_t over 10.9's zlib 1.2.5, which has neither, and leave a zlib that has them alone
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
d="$(mktemp -d "${TMPDIR:-/tmp}/zlib-const.XXXXXX")"
trap 'rm -rf "$d"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }
# spec: libssh2 1.11's src/comp.c, which Rust's libssh2-sys 0.3.4 bundles: it casts through z_const after <zlib.h>
cat > "$d/ssh2.c" <<'C'
#include <zlib.h>
z_const Bytef *in(const char *src) { return (z_const Bytef *)src; }
const z_crc_t *table(void) { return get_crc_table(); }
C
# spec: README.md "Declarations" -- under ZLIB_CONST z_const is const: this compiles only then
cat > "$d/const.c" <<'C'
#include <zlib.h>
z_const Bytef *keep(const Bytef *p) { return p; }
C
# spec: README.md "Declarations" -- without ZLIB_CONST z_const is empty: this compiles only then
cat > "$d/empty.c" <<'C'
#include <zlib.h>
void put(z_const Bytef *p) { *p = 0; }
C
cat > "$d/zconf-only.c" <<'C'
#include <zconf.h>
z_const char *name(char *p) { return p; }
z_crc_t zero(void) { return 0; }
C
# spec: README.md "Declarations" -- a zlib that already defines them (a bundled copy) is left alone
mkdir "$d/newer"
cat > "$d/newer/zconf.h" <<'C'
#ifndef ZCONF_H
#define ZCONF_H
#if defined(ZLIB_CONST) && !defined(z_const)
#  define z_const const
#else
#  define z_const
#endif
typedef unsigned int z_crc_t;
#endif
C
cat > "$d/newer.c" <<'C'
#include <zconf.h>
z_crc_t four(void) { return sizeof(z_crc_t) == sizeof(unsigned int) ? 4 : 0; }
C
# spec: README.md "How to use" -- clang.cfg names Recaulk's headers with -isystem, so a consumer's -pedantic never
#       sees their #include_next
cc() { f="$1"; shift; "$CC" $FLAGS -arch x86_64 -Wall -Werror -pedantic -isystem "$T/include/recaulk" "$@" -c "$d/$f" -o "$d/out.o" 2> "$d/err"; }
for std in -std=c89 -std=c99 -std=c11; do
  cc ssh2.c "$std" || bad "$std: libssh2's z_const cast and a z_crc_t table do not compile: $(head -1 "$d/err")"
  cc ssh2.c "$std" -DZLIB_CONST || bad "$std -DZLIB_CONST: libssh2's z_const cast does not compile: $(head -1 "$d/err")"
  cc const.c "$std" -DZLIB_CONST || bad "$std: under ZLIB_CONST, z_const is not const: $(head -1 "$d/err")"
  ! cc const.c "$std" || bad "$std: without ZLIB_CONST, z_const is const, not empty"
  cc empty.c "$std" || bad "$std: without ZLIB_CONST, z_const is not empty: $(head -1 "$d/err")"
  cc zconf-only.c "$std" || bad "$std: <zconf.h> alone lacks z_const or z_crc_t: $(head -1 "$d/err")"
  cc newer.c "$std" -isystem "$d/newer" || bad "$std: a zconf.h that defines them is not left alone: $(head -1 "$d/err")"
done
exit $fail
