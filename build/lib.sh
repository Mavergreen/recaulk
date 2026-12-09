#!/bin/sh
# platform: host-agnostic
: "${MAVERICKS_ROOT:=$(cd "$(dirname "${BASH_SOURCE:-$0}")/.." 2>/dev/null && pwd || pwd)}"
export MAVERICKS_ROOT
. "$MAVERICKS_ROOT/build/msc.sh"
. "$SHIPYARD/lib.sh"
. "$MAVERICKS_ROOT/build/tree-lib.sh"

recaulk_build_dir() {
  printf '%s\n' "${RECAULK_BUILD:-${MAVERICKS_BUILD_ROOT:-${TMPDIR:-/tmp}/mm-build}/$(basename "$MAVERICKS_ROOT")}"
}

# spec: tests/release-build-seed.sh "key-changes-with-shipyard-registry" -- recaulk_shipyard_trees prints the two
#       shipyard trees a build runs from, one per line: SHIPYARD_SCRIPTS and the components directory beside it (the
#       pins objc-source-inventory.sh and the fetch scripts read). The fixture key covers both whole, by content, so
#       a change to any shipyard file the build could reach, however a script names it, makes a new key. Returns 1
#       when either is missing: then no key can be made, so nothing is seeded and the fixture is not built.
recaulk_shipyard_trees() {
  _rst_s="$(cd "$SHIPYARD_SCRIPTS" 2>/dev/null && pwd)" || return 1
  _rst_c="$(cd "$_rst_s/../components" 2>/dev/null && pwd)" || return 1
  printf '%s\n%s\n' "$_rst_s" "$_rst_c"
}

# spec: tests/release-build-seed.sh "override-never-seeds" -- recaulk_build_vars prints, one per line, the name of every
#       environment variable a build could read: each name build/, the Makefile, vendor/ (whose Makefiles the build
#       runs) and the shipyard trees (recaulk_shipyard_trees) reference, as $NAME or ${NAME...}, make's $(NAME) or
#       ifdef NAME, cmake's $ENV{NAME}, or python's environ and getenv; then those the compiler, linker, make, the
#       dynamic loader and python read on their own. One grep: a name in a comment or a local variable is matched
#       too, which only seeds less. Returns 1 when there are no shipyard trees.
recaulk_build_vars() {
  _rbv_t="$(recaulk_shipyard_trees)" || return 1
  _rbv_s="$(printf '%s\n' "$_rbv_t" | sed -n 1p)"
  _rbv_c="$(printf '%s\n' "$_rbv_t" | sed -n 2p)"
  ( cd "$MAVERICKS_ROOT" && grep -rhIoE \
      -e '\$\{?[A-Za-z_][A-Za-z0-9_]*' -e '\$\([A-Za-z_][A-Za-z0-9_]*\)' -e 'ENV\{[A-Za-z_][A-Za-z0-9_]*' \
      -e "environ(\.get\(|\[)[\"'][A-Za-z_][A-Za-z0-9_]*" -e "getenv\([\"'][A-Za-z_][A-Za-z0-9_]*" \
      -e 'ifn?def[[:space:]]+[A-Za-z_][A-Za-z0-9_]*' \
      build Makefile vendor "$_rbv_s" "$_rbv_c" ) | sed -E 's/^.*[^A-Za-z0-9_]//' || return 1
  printf '%s\n' LIBRARY_PATH CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH OBJCPLUS_INCLUDE_PATH SDKROOT \
    MACOSX_DEPLOYMENT_TARGET CFLAGS CXXFLAGS LDFLAGS CPPFLAGS CC CXX LD AR MAKEFLAGS MFLAGS GNUMAKEFLAGS MAKEFILES \
    CCC_OVERRIDE_OPTIONS COMPILER_PATH RC_DEBUG_OPTIONS ZERO_AR_DATE DYLD_INSERT_LIBRARIES DYLD_LIBRARY_PATH \
    DYLD_FALLBACK_LIBRARY_PATH DYLD_FRAMEWORK_PATH LD_LIBRARY_PATH LD_PRELOAD PYTHONPATH PYTHONHOME BASH_ENV
}

# spec: tests/release-build-seed.sh "plain-shell-seeds" -- recaulk_seed_ignored NAME: 0 for a variable build-lib.sh still
#       seeds with set, though the build may reference it, each for its reason:
#         PATH: finds sh, make, tar, curl and python3; the compilers, cctools and the SDK are fetched pins, not found
#           on it (the fixture builds with the caller's PATH too)
#         HOME, XDG_CACHE_HOME: where the fetch caches of those pins live (the fixture gets both)
#         SHIPYARD_CACHE_ROOT, SHIPYARD_REPO_NAME, SHIPYARD_FIXTURE_WAIT: where the fixture cache is and how long its
#           lock is waited for
#         TMPDIR: scratch
#         PWD, OLDPWD, SHLVL, _, SHELL, TERM, USER, LOGNAME: the shell's own bookkeeping, and who is at it
#         SHIPYARD, SHIPYARD_SCRIPTS, INPUT_KEY_LIB: which shipyard; the key covers the one they name, by content
#           (msc.sh replaces SHIPYARD with SHIPYARD_SCRIPTS)
#         MAVERICKS_ROOT, MAVERICKS_BUILD_ROOT, RECAULK_BUILD: which checkout and where it builds; the key covers that
#           checkout, and RECAULK_BUILD set and not empty never seeds
#         SHIPYARD_TEST_DEPTH, MAVERICKS_TEST_JOBS: which tests run-repo-tests.sh runs, and how many at once
#         CI, GITHUB_*, RUNNER_*: the CI runner's account of the run (CI set and not empty turns fixture_lookup off)
#       Every other name recaulk_build_vars prints stops a seed. LANG and LC_* are not here: no build script reads
#       them by name today, and one that starts to stops seeding, as a locale may change what a build sorts.
recaulk_seed_ignored() {
  case "$1" in
    PATH|HOME|XDG_CACHE_HOME|SHIPYARD_CACHE_ROOT|SHIPYARD_REPO_NAME|SHIPYARD_FIXTURE_WAIT|TMPDIR) return 0 ;;
    PWD|OLDPWD|SHLVL|_|SHELL|TERM|USER|LOGNAME) return 0 ;;
    SHIPYARD|SHIPYARD_SCRIPTS|INPUT_KEY_LIB|MAVERICKS_ROOT|MAVERICKS_BUILD_ROOT|RECAULK_BUILD) return 0 ;;
    SHIPYARD_TEST_DEPTH|MAVERICKS_TEST_JOBS|CI|GITHUB_*|RUNNER_*) return 0 ;;
  esac
  return 1
}

# spec: tests/release-build-seed.sh "same-key-two-callers" -- recaulk_fixture_env: run before every fixture_path or
#       fixture_lookup, in the same subshell, as "$(recaulk_fixture_env && fixture_path NAME)": a subshell, because it
#       changes the directory and unsets variables its caller may still need. It leaves that subshell where every
#       caller computes one fixture's one key: at the checkout's root (input_key reads the globs from the working
#       directory, and build-lib.sh may be started anywhere); keying both shipyard trees (recaulk_shipyard_trees)
#       whole through SHIPYARD_KEY_TOOLS; with INPUT_KEY_LIB naming the library; and with none of the tool variables
#       and SDKROOT input_key keys from its caller: recaulk_tools sets some for a test but not before build-lib.sh's
#       lookup, and the fixture builds with none of them (tests/fixtures/release-build.fixture.sh). Returns 1 when
#       the shipyard in use has no lib/input-key.sh or no components directory.
recaulk_fixture_env() {
  _rfe_lib="${INPUT_KEY_LIB:-$SHIPYARD_SCRIPTS/lib/input-key.sh}"
  [ -r "$_rfe_lib" ] || return 1
  _rfe_t="$(recaulk_shipyard_trees)" || return 1
  INPUT_KEY_LIB="$_rfe_lib"
  SHIPYARD_KEY_TOOLS="$(printf '%s\n' "$_rfe_t" | tr '\n' ' ')"
  export INPUT_KEY_LIB SHIPYARD_KEY_TOOLS
  unset CC CXX AR NM LIPO LD OTOOL SDKROOT
  cd "$MAVERICKS_ROOT" || return 1
  . "$INPUT_KEY_LIB"
}

recaulk_tools() {
  CL="${CL:-$(sh "$MAVERICKS_ROOT/build/fetch-clang22.sh")}" || return 1
  CC="$CL/bin/clang"; CXX="$CL/bin/clang++"; AR="$CL/bin/llvm-ar"
  NM="${NM:-$CL/bin/llvm-nm}"; OTOOL="${OTOOL:-$CL/bin/llvm-otool}"
  LIPO="${LIPO:-$CL/bin/llvm-lipo}"; STRINGS="${STRINGS:-$CL/bin/llvm-strings}"
  # spec: build/tree-lib.sh recaulk_hide_internal -- llvm has no nmedit, so the pinned cctools gives it on every host
  if [ -z "${NMEDIT:-}" ]; then
    _rt_cct="$(sh "$MAVERICKS_ROOT/build/fetch-cctools.sh" "$(recaulk_build_dir)/tools")" || return 1
    NMEDIT="$_rt_cct/bin/nmedit"
  fi
  TARGET_FLAGS="--no-default-config --target=x86_64-apple-macos10.9 -mmacosx-version-min=10.9"
  ARFLAGS="--format=darwin rcs"
  export CL NM NMEDIT OTOOL LIPO STRINGS
}

# spec: tests/objc-archive-reproducible.sh -- recaulk_repro_flags WORKDIR... prints, as sh words, the prefix maps that
#       make librecaulk-objc.a the same bytes from any checkout and work directory and name each source by the
#       relative label the source receipt records (the checkout, each WORKDIR, then SDK)
recaulk_repro_flags() {
  printf '%s' "-ffile-prefix-map=$(recaulk_shq "$MAVERICKS_ROOT/")="
  for _rf_d in "$@"; do printf ' %s' "-ffile-prefix-map=$(recaulk_shq "$_rf_d/")="; done
  printf ' %s\n' "-ffile-prefix-map=$(recaulk_shq "$SDK")=$(recaulk_shq "$(basename "$SDK")") -fdebug-compilation-dir=."
}
