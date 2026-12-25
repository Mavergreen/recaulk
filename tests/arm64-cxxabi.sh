#!/bin/sh
# platform: macOS-only -- runs plain arm64 programs natively on Apple Silicon, which only a Mac on macOS 11 or later is
# spec: src/arm64/cxxabi_init_primary_exception.cpp -- the arm64 back-fill, called by its own name so a macOS that has
#       the function still runs Recaulk's body: the reference count's steps, the destructor's one run, the caught
#       exceptions and uncaught_exceptions() left as they were (inside handlers and while unwinding too), the header
#       compared field by field with the running system's own, and the mutants each check must catch, each in a
#       child process of its own. tests/cxx/arm64_cxxabi.cpp prints what it measured as FACT lines.
# spec: README.md "arm64" -- UNVERIFIED: macOS 11, 12, 13 and 14 arm64, the only systems where this body runs in earnest,
#       have never run it; every run so far is on a later macOS. Revisit the first time the family has an arm64 host or
#       VM on macOS 11 to 14.
set -eu
cd "$(dirname "$0")/.."
. build/lib.sh
recaulk_tools
. tests/helpers/native-arch.sh
[ "$arch" = arm64 ] || { echo "SKIP: an arm64 program runs only on Apple Silicon, and this Mac is $arch"; exit 77; }
B="${RECAULK_BUILD:-$(recaulk_build_dir)}"
A="$B/stage/usr/local/mavergreen/recaulk/lib/librecaulk-arm64.a"
[ -f "$A" ] || { echo "not built: run sh build/build-lib.sh first ($A)"; exit 77; }
SRC=src/arm64/cxxabi_init_primary_exception.cpp
MAPS="$B/work/arm64/maps/static"
[ -s "$MAPS/recaulk-cxxabi_init_primary_exception.map" ] \
  || { echo "FAIL: $MAPS has no map for $SRC, so a mutant cannot be renamed as the build renames it"; exit 1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/arm64-cxxabi.XXXXXX")"
trap 'rm -rf "$D"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }
cxx() { oracle_cc -std=c++17 -nostdinc++ -isystem "$SDK/usr/include/c++/v1" "$@"; }
link() { oracle_cc -fuse-ld=lld --ld-path="$CL/bin/ld64.lld" "$@" -lc++ -lc++abi; }

oracle_cc -Wall -c tests/cxx/arm64_cxxabi_trace.c -o "$D/trace.o"
cxx -Wall -c tests/cxx/arm64_cxxabi.cpp -o "$D/main.o"
link "$D/main.o" "$D/trace.o" "$A" -o "$D/cxxabi" \
  || { echo "FAIL: the checks do not link against librecaulk-arm64.a"; exit 1; }
"$OTOOL" -hv "$D/cxxabi" | grep -q 'ARM64 *ALL' || bad "the checks did not build as a plain arm64 program: $("$OTOOL" -hv "$D/cxxabi" | sed -n '$p')"
out="$("$D/cxxabi" 2>&1)" && rc=0 || rc=$?
printf '%s\n' "$out"
[ "$rc" = 0 ] || bad "the checks against librecaulk-arm64.a exited $rc"

# spec: src/arm64/cxxabi_init_primary_exception.cpp -- mutant NAME CHECK SED-ARGS...: the source changed by sed SED-ARGS,
#       compiled and renamed as build/build-arm64.sh does, linked in place of the archive's member, must fail CHECK. The program runs in
#       a child of its own, and prints each line before the next check, so a mutant that later crashes still says which
#       check caught it.
mutant() {
  _m_n="$1"; _m_c="$2"; shift 2
  mkdir -p "$D/$_m_n"
  sed "$@" "$SRC" > "$D/$_m_n/src.cpp"
  set -- "$_m_n" "$_m_c"
  if cmp -s "$SRC" "$D/$1/src.cpp"; then bad "mutant $1 changes nothing: its sed no longer matches $SRC"; return 0; fi
  case "$2" in differential-*)
    if printf '%s\n' "$out" | grep -q 'no differential$'; then
      echo "not run: mutant $1, which only $2 catches, and this macOS has no __cxa_init_primary_exception to compare with"
      return 0
    fi
  esac
  o="$D/$1/recaulk-cxxabi_init_primary_exception.o"
  RECAULK_RENAME_MAPS="$MAPS" sh build/cc-rename.sh "$CC" $OFLAGS -isysroot "$SDK" -Os -fPIC -fexceptions -std=c++11 \
    -nostdinc++ -isystem "$SDK/usr/include/c++/v1" -c "$D/$1/src.cpp" -o "$o" \
    || { bad "mutant $1 does not compile"; return 0; }
  link "$D/main.o" "$D/trace.o" "$o" "$A" -o "$D/$1/cxxabi" || { bad "mutant $1 does not link"; return 0; }
  mo="$("$D/$1/cxxabi" 2>&1)" && mrc=0 || mrc=$?
  if [ "$mrc" = 0 ]; then
    bad "mutant $1 passed every check"
  elif printf '%s\n' "$mo" | grep -q "^FAIL $2:"; then
    echo "caught mutant $1: FAIL $2 (exit $mrc)"
  else
    bad "mutant $1 exited $mrc, but $2 did not fail: $(printf '%s\n' "$mo" | grep '^FAIL' | head -3 | tr '\n' ' ')"
  fi
}
mutant wrong-refcount-offset recaulk-refcount-0 's/^  h->referenceCount = 0;$/  reinterpret_cast<size_t *>(h)[2] = 0;/'
mutant returns-object recaulk-returns-header 's/^  return h;$/  return object;/'
mutant no-refcount-reset recaulk-refcount-0 '/^  h->referenceCount = 0;$/d'
mutant released-not-dropped recaulk-not-destroyed \
  -e 's/^void \*__cxa_current_primary_exception(void) throw();$/& void __cxa_decrement_exception_refcount(void *) throw();/' \
  -e 's/^  h->referenceCount = 0;$/  __cxa_decrement_exception_refcount(object);/'
mutant next-left-set differential-header-in-handler '/^  h->nextException = 0;$/d'
# spec: tests/cxx/arm64_cxxabi.cpp "plain-arm64-unsigned" -- a plain arm64 process's libc++abi neither signs nor
#       authenticates the header's pointers, so a hand-written destructor cannot crash it; a header written by hand,
#       as the x86_64 back-fill writes it, is caught by the differential instead
mutant hand-written-header differential-header \
  's/^    __cxa_throw(object, tinfo, dest);$/    h->exceptionType = tinfo; h->exceptionDestructor = dest; h->exception_class = 0x434C4E47432B2B00ULL;/'
[ "$fail" = 0 ] && echo "arm64-cxxabi OK"
exit $fail
