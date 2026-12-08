#!/bin/sh
# platform: host-agnostic
# spec: README.md "Tests" -- a runtime test builds on any host and runs on 10.9; RECAULK_TEST_PHASE says
#       which half (build, run, both) this run does. Unset, both on Darwin 13 and build elsewhere.
if [ -z "${RECAULK_TEST_PHASE:-}" ]; then
  _rel="${RECAULK_FAKE_UNAME_R:-$(uname -r)}"
  if [ "${_rel%%.*}" = 13 ] && { [ -n "${RECAULK_FAKE_UNAME_R:-}" ] || [ "$(uname -s)" = Darwin ]; }; then
    RECAULK_TEST_PHASE=both
  else
    RECAULK_TEST_PHASE=build
  fi
fi
case "$RECAULK_TEST_PHASE" in
  build|run|both) ;;
  *) echo "RECAULK_TEST_PHASE is '$RECAULK_TEST_PHASE': want build, run or both"; exit 1 ;;
esac

ARCHIVE_LIBS=
if [ -n "${RECAULK_TREE:-}" ]; then
  # spec: README.md "Building from a clone" -- make test: RECAULK_TREE is make's OUT and RECAULK_WORK its WORK, and
  #       a test builds with the CC, CXX, SDK, AR, NM, LIPO and TARGET_FLAGS make built with, which the Makefile
  #       hands it; no shipyard, no clang22. Its programs go in WORK, which make clean removes.
  : "${RECAULK_WORK:?make test sets RECAULK_WORK to the WORK make built in}" "${CC:?}" "${CXX:?}" "${AR:?}" "${NM:?}" "${LIPO:?}"
  T="$(cd "$RECAULK_TREE" && pwd -P)"
  [ -f "$T/lib/librecaulk.a" ] || { echo "not built: run make first"; exit 77; }
  B="$(cd "$RECAULK_WORK" && pwd -P)"
  # spec: https://github.com/Mavergreen/recaulk/issues/36 -- build-tree.sh builds each arch in WORK/<arch>
  W="$B/x86_64"
  FLAGS="${TARGET_FLAGS:-}"
  OTOOL="${OTOOL:-otool}"; STRINGS="${STRINGS:-strings}"; INSTALL_NAME_TOOL="${INSTALL_NAME_TOOL:-install_name_tool}"
  : "${MAKE:=make}"
  # platform: 10.9's ld64-241 ignores the LC_LINKER_OPTION of an archive member it loads to resolve a symbol (it honours
  #           a force-loaded member's), so a program linking librecaulk.a with it names what the dispatch members need;
  #           clang22's linker reads each member's own, and there ARCHIVE_LIBS is empty
  ARCHIVE_LIBS="-framework CoreFoundation -lobjc"
  # spec: build/tree-lib.sh -- the build's own helpers (recaulk_archive, macports_version), free of shipyard
  . build/tree-lib.sh
  # platform: an empty SDK is the system's own headers and libraries, as in the build; a contributor's SDKROOT
  #           would name another
  [ -n "${SDK:-}" ] || unset SDKROOT
elif [ "$RECAULK_TEST_PHASE" = run ]; then
  : "${RECAULK_BUILD:?the run phase needs RECAULK_BUILD, the build tree the build phase made}"
  # platform: canonical, so a path dyld reports for a program in it matches the one a test expects
  B="$(cd "$RECAULK_BUILD" && pwd -P)"
else
  . build/lib.sh
  B="$(recaulk_build_dir)"
fi
if [ -z "${RECAULK_TREE:-}" ]; then
# spec: https://github.com/Mavergreen/recaulk/issues/36 -- build-tree.sh builds each arch in WORK/<arch>
W="$B/work/x86_64"
if [ "$RECAULK_TEST_PHASE" = run ] && [ -n "${RECAULK_INSTALLED:-}" ]; then
  T="$RECAULK_INSTALLED"
else
  T="$B/stage/usr/local/mavergreen/recaulk"
fi
[ -f "$T/lib/librecaulk.a" ] || { echo "not built: run sh build/build-lib.sh first"; exit 77; }
if [ "$RECAULK_TEST_PHASE" != run ]; then
  if [ -z "${SDK:-}" ]; then
    SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
  fi
  recaulk_tools
  # platform: clang22's own, beside the llvm-otool recaulk_tools names; Linux has no Apple install_name_tool
  INSTALL_NAME_TOOL="${INSTALL_NAME_TOOL:-$CL/bin/llvm-install-name-tool}"
  FLAGS="$TARGET_FLAGS"
  # platform: make, on a Mac's PATH, may be a wrapper (pkgsrc's bmake); MacPorts' Makefile needs GNU make
  if [ "$(uname -s)" = Darwin ]; then MAKE=/usr/bin/make; else MAKE=make; fi
fi
fi
if [ -n "${SDK:-}" ] && [ "$RECAULK_TEST_PHASE" != run ]; then
  case "$SDK" in /*) ;; *) SDK="$PWD/$SDK" ;; esac
  if [ -d "$SDK" ]; then
    # platform: the SDK path may hold a space, and a test's FLAGS are split into words wherever they are used
    #           ("$CC" $FLAGS, a make's CC, MP_CFLAGS), so the SDK reaches clang whole through SDKROOT: clang's
    #           Darwin driver takes an absolute, existing SDKROOT as -isysroot when no -isysroot is given, and
    #           passes it to the linker as -syslibroot
    SDKROOT="$SDK"
    export SDKROOT
  else
    # platform: clang ignores an SDKROOT that does not exist, and would compile against another SDK unnoticed;
    #           -isysroot naming it fails the compile instead
    FLAGS="$FLAGS -isysroot $SDK"
  fi
fi

compiling() {
  [ "$RECAULK_TEST_PHASE" != run ]
}

# spec: README.md "How to use" -- libRecaulkSystem.dylib is @rpath/libRecaulkSystem.dylib, so a test program linking
#       -lRecaulkSystem adds DYLIB_RPATH, the pkg's lib, where the guest runs it; DYLD_LIBRARY_PATH="$T/lib" finds the
#       staged dylib first wherever the program runs against the stage
DYLIB_RPATH=-Wl,-rpath,/usr/local/mavergreen/recaulk/lib

# spec: README.md "Tests" -- tbin NAME: where this test's program NAME is built, in test-bin/
tbin() {
  _tb_dir="$B/test-bin/$(basename "$0" .sh)"
  if compiling; then mkdir -p "$_tb_dir"; fi
  printf '%s/%s\n' "$_tb_dir" "$1"
}

# platform: a library stock 10.9 lacks would fail only on the guest, as a dyld abort, so check_loads
#           PROG... fails the build half unless each library is the system's, Recaulk's staged one
#           (reached through DYLD_LIBRARY_PATH or DYLIB_RPATH, by its @rpath install name) or beside the program
check_loads() {
  _cl_rc=0
  for _cl_p in "$@"; do
    _cl_bad="$("${OTOOL:-otool}" -L "$_cl_p" | sed 1d | awk '{ print $1 }' | grep -v \
      -e '^/usr/lib/' -e '^/System/Library/' -e '^/usr/local/mavergreen/recaulk/lib/' \
      -e '^@rpath/libRecaulkSystem\.dylib$' \
      -e '^@executable_path/' -e '^@loader_path/')" || :
    if [ -n "$_cl_bad" ]; then
      echo "FAIL: $_cl_p loads what stock 10.9 does not have: $(printf '%s ' $_cl_bad)"
      _cl_rc=1
    fi
  done
  return $_cl_rc
}

# spec: README.md "Tests" -- runtime_half: the build half ends here; what follows runs on 10.9
runtime_half() {
  if [ "$RECAULK_TEST_PHASE" = build ]; then
    echo "$(basename "$0"): built; its runtime half runs on the 10.9 guest"
    exit 0
  fi
  # platform: CI builds on Linux, where a macOS-only test is skipped whole, so the 10.9 guest gets none of its
  #           programs; its runtime half is then not run (SKIP), not failed. It runs wherever one Mac builds and
  #           runs it (RECAULK_TEST_PHASE=both on 10.9). A host-agnostic test's missing program still fails.
  if [ "$RECAULK_TEST_PHASE" = run ] && [ ! -d "$B/test-bin/$(basename "$0" .sh)" ] \
     && sed -n 2p "$0" | grep -q '^# platform: macOS-only'; then
    echo "$(basename "$0"): its macOS-only build half did not run where this run half's programs were built"
    exit 77
  fi
}
