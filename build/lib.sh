#!/bin/sh
# platform: host-agnostic
: "${MAVERICKS_ROOT:=$(cd "$(dirname "${BASH_SOURCE:-$0}")/.." 2>/dev/null && pwd || pwd)}"
# spec: tests/spaced-paths.sh -- MAVERICKS_ROOT is the checkout's physical path, whoever set it: build-lib.sh runs make -C
#       in it, the Makefile unsets it, and build-tree.sh finds the checkout again from make's directory, which the
#       kernel gives physically (macOS's /tmp is a link to /private/tmp). recaulk_repro_flags maps this one root, so a
#       logical root here would leave the physical one in the objc archive and the stand-ins; one root everywhere
#       maps it everywhere
MAVERICKS_ROOT="$(cd "$MAVERICKS_ROOT" && pwd -P)" \
  || { echo "lib.sh: MAVERICKS_ROOT is not a directory" >&2; return 1 2>/dev/null || exit 1; }
export MAVERICKS_ROOT
. "$MAVERICKS_ROOT/build/msc.sh"
. "$SHIPYARD/lib.sh"
. "$MAVERICKS_ROOT/build/tree-lib.sh"

# spec: README.md "Tests" -- the default build directory is named for the checkout's basename, and MAVERICKS_ROOT is
#       physical (above), so a checkout reached through a link gets the directory named for where the link leads,
#       not for the link
recaulk_build_dir() {
  printf '%s\n' "${RECAULK_BUILD:-${MAVERICKS_BUILD_ROOT:-${TMPDIR:-/tmp}/mm-build}/$(basename "$MAVERICKS_ROOT")}"
}

# spec: tests/release-build-seed.sh "key-same-across-shipyard-checkouts" -- recaulk_shipyard_components prints the
#       components directory beside SHIPYARD_SCRIPTS (the pins objc-source-inventory.sh and the fetch scripts read),
#       as an absolute path. The fixture key covers it and SHIPYARD_SCRIPTS whole, by content, through the fixture's
#       "# inputs:" $SHIPYARD_SCRIPTS/** $SHIPYARD_COMPONENTS/**, so a change to any shipyard file the build could
#       reach, however a script names it, makes a new key, and two checkouts of one shipyard make the same one.
#       Returns 1 when there is none: then no key can be made, so nothing is seeded and the fixture is not built.
recaulk_shipyard_components() {
  ( cd "$SHIPYARD_SCRIPTS/../components" 2>/dev/null && pwd )
}

# spec: tests/release-build-seed.sh "build-vars-listed" -- recaulk_build_vars prints, one per line, the name of every
#       environment variable a build could read: each name build/, the Makefile, vendor/ (whose Makefiles the build
#       runs) and shipyard's scripts and components reference, as $NAME or ${NAME...}, make's $(NAME) or ifdef NAME,
#       cmake's $ENV{NAME}, or python's environ and getenv; then those the compiler, linker, make, the dynamic loader,
#       the shells, grep, tar, perl and python read on their own. One grep: a name in a comment or a local variable is
#       matched too, which only seeds less. Returns 1, printing nothing, when there are no components or the grep
#       fails (exit 2: a tree it could not read), or the filter after it fails, so a list it could not make never lets
#       a seed through. Each DIR argument, relative to the checkout, is scanned too (build/test.sh adds tests).
# spec: tests/build-vars-scan.sh -- one ERE of alternatives, not -o with several -e: 10.9's grep 2.5.1 drops a later
#       pattern's match that comes before an earlier pattern's on the same line, and a name it dropped never stops a seed.
#       cmake's $ENV{NAME} is matched whole: the longest match at its "$" wins, and $ENV alone would hide NAME
recaulk_build_vars() {
  _rbv_c="$(recaulk_shipyard_components)" || return 1
  _rbv_s="$(cd "$SHIPYARD_SCRIPTS" && pwd)" || return 1
  _rbv_rc=0
  _rbv_n='[A-Za-z_][A-Za-z0-9_]*'
  _rbv_o="$(cd "$MAVERICKS_ROOT" && grep -rhIoE \
      "\\\$\\{?$_rbv_n|\\\$\\($_rbv_n\\)|\\\$?ENV\\{$_rbv_n|environ(\\.get\\(|\\[)[\"']$_rbv_n|getenv\\([\"']$_rbv_n|ifn?def[[:space:]]+$_rbv_n" \
      build Makefile vendor "$_rbv_s" "$_rbv_c" "$@")" || _rbv_rc=$?
  if [ "$_rbv_rc" -gt 1 ]; then
    echo "recaulk_build_vars: grep exited $_rbv_rc reading build/, Makefile, vendor/, shipyard${1:+ or $*}" >&2
    return 1
  fi
  # spec: tests/release-build-seed.sh "build-vars-listed" -- make's $(NAME) ends in ")", which goes first, so the
  #       strip of everything up to the name's last non-name character leaves the name, not an empty line
  _rbv_v="$(printf '%s\n' "$_rbv_o" | sed -E 's/\)$//; s/^.*[^A-Za-z0-9_]//; /^$/d')" || {
    echo "recaulk_build_vars: sed could not strip the names the scan found" >&2
    return 1
  }
  [ -z "$_rbv_v" ] || printf '%s\n' "$_rbv_v"
  printf '%s\n' LIBRARY_PATH CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH OBJCPLUS_INCLUDE_PATH SDKROOT \
    MACOSX_DEPLOYMENT_TARGET CFLAGS CXXFLAGS LDFLAGS CPPFLAGS CC CXX LD AR MAKEFLAGS MFLAGS GNUMAKEFLAGS MAKEFILES \
    CCC_OVERRIDE_OPTIONS COMPILER_PATH RC_DEBUG_OPTIONS ZERO_AR_DATE DYLD_INSERT_LIBRARIES DYLD_LIBRARY_PATH \
    DYLD_FALLBACK_LIBRARY_PATH DYLD_FRAMEWORK_PATH LD_LIBRARY_PATH LD_PRELOAD PYTHONPATH PYTHONHOME BASH_ENV \
    GREP_OPTIONS TAR_OPTIONS SHELLOPTS BASHOPTS PYTHONUTF8 PYTHONIOENCODING PYTHONUSERBASE PYTHONNOUSERSITE \
    PERL5OPT PERL5LIB POSIXLY_CORRECT
}

# spec: tests/inputs-cover-build.sh header -- recaulk_keyed_tests prints, one per line, each tests/*.sh whose header
#       (its leading comment block) has an "# inputs:" line: the tests run-repo-tests.sh may report CACHED. Returns 1
#       when a test cannot be read, so a list it could not make is never taken as complete.
recaulk_keyed_tests() {
  for _rkt_f in "$MAVERICKS_ROOT"/tests/*.sh; do
    [ -r "$_rkt_f" ] || { echo "recaulk_keyed_tests: cannot read $_rkt_f" >&2; return 1; }
    _rkt_h="$(sed -n '/^#/!q; /^#[[:space:]]*inputs:/p' "$_rkt_f")" || return 1
    [ -z "$_rkt_h" ] || printf 'tests/%s\n' "${_rkt_f##*/}"
  done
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
#         SHIPYARD, SHIPYARD_SCRIPTS, SHIPYARD_COMPONENTS, INPUT_KEY_LIB: which shipyard; the key covers the one they
#           name, by content (msc.sh replaces SHIPYARD with SHIPYARD_SCRIPTS, and recaulk_fixture_env sets
#           SHIPYARD_COMPONENTS from it)
#         MAVERICKS_ROOT, MAVERICKS_BUILD_ROOT, RECAULK_BUILD: which checkout and where it builds; the key covers that
#           checkout, and RECAULK_BUILD set and not empty never seeds
#         SHIPYARD_TEST_DEPTH, MAVERICKS_TEST_JOBS: which tests run-repo-tests.sh runs, and how many at once
#         CI, GITHUB_*, RUNNER_*: the CI runner's account of the run (CI set and not empty turns fixture_lookup off)
#         RECAULK_PASS_CLEAN: build/test.sh's own say on reusing test passes, which it sets or unsets itself whatever
#           its caller had, and which no build reads
#       Every other name recaulk_build_vars prints stops a seed. LANG and LC_* are not here: no build script reads
#       them by name today, and one that starts to stops seeding, as a locale may change what a build sorts.
recaulk_seed_ignored() {
  case "$1" in
    PATH|HOME|XDG_CACHE_HOME|SHIPYARD_CACHE_ROOT|SHIPYARD_REPO_NAME|SHIPYARD_FIXTURE_WAIT|TMPDIR) return 0 ;;
    PWD|OLDPWD|SHLVL|_|SHELL|TERM|USER|LOGNAME) return 0 ;;
    SHIPYARD|SHIPYARD_SCRIPTS|SHIPYARD_COMPONENTS|INPUT_KEY_LIB|MAVERICKS_ROOT|MAVERICKS_BUILD_ROOT|RECAULK_BUILD) return 0 ;;
    SHIPYARD_TEST_DEPTH|MAVERICKS_TEST_JOBS|CI|GITHUB_*|RUNNER_*|RECAULK_PASS_CLEAN) return 0 ;;
  esac
  return 1
}

# spec: tests/release-build-seed.sh "same-key-two-callers" -- recaulk_fixture_env: run before every fixture_path or
#       fixture_lookup, in the same subshell, as "$(recaulk_fixture_env && fixture_path NAME)": a subshell, because it
#       changes the directory and unsets variables its caller may still need. It leaves that subshell where every
#       caller computes one fixture's one key: at the checkout's root (input_key reads the globs from the working
#       directory, and build-lib.sh may be started anywhere); with SHIPYARD_COMPONENTS exported as the components
#       beside SHIPYARD_SCRIPTS (recaulk_shipyard_components), whatever the caller had, and SHIPYARD_KEY_TOOLS empty,
#       since the fixture's "# inputs:" keys shipyard; with INPUT_KEY_LIB naming the library; and with none of the
#       tool variables and SDKROOT input_key keys from its caller: recaulk_tools sets some for a test but not before
#       build-lib.sh's lookup, and the fixture builds with none of them (tests/fixtures/release-build.fixture.sh).
#       Returns 1 when the shipyard in use has no lib/input-key.sh or no components directory.
recaulk_fixture_env() {
  _rfe_lib="${INPUT_KEY_LIB:-$SHIPYARD_SCRIPTS/lib/input-key.sh}"
  [ -r "$_rfe_lib" ] || return 1
  SHIPYARD_COMPONENTS="$(recaulk_shipyard_components)" || return 1
  INPUT_KEY_LIB="$_rfe_lib"
  SHIPYARD_KEY_TOOLS=
  export INPUT_KEY_LIB SHIPYARD_KEY_TOOLS SHIPYARD_COMPONENTS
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
    _rt_cct="$(sh "$SHIPYARD_SCRIPTS/fetch_cctools.sh" "$MAVERICKS_ROOT/components/cctools" "$(recaulk_build_dir)/tools/cctools")" || return 1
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

# spec: tests/pass-clean-env.sh -- recaulk_test_env NAMES: the environment build/test.sh gives every test, in one place
#       so build/pre-release-check.sh gives its four the same. NAMES is the caller's variable names, one per line, read
#       before lib.sh and msc.sh exported their own. Sets and exports RECAULK_BUILD (when unset) and
#       SHIPYARD_COMPONENTS, and RECAULK_PASS_CLEAN only for a caller that set no variable a keyed test may read.
recaulk_test_env() {
  _t_env="$1"
  if [ -z "${RECAULK_BUILD+set}" ]; then
    RECAULK_BUILD="$(recaulk_build_dir)"
    export RECAULK_BUILD
  fi
  # spec: tests/release-build-seed.sh "key-same-across-shipyard-checkouts" -- a test whose "# inputs:" names
  #       $SHIPYARD_COMPONENTS/** keys the shipyard pins beside SHIPYARD_SCRIPTS; with no such directory it stays unset,
  #       and such a test has no key and runs
  if _t_c="$(cd "$SHIPYARD_SCRIPTS/../components" 2>/dev/null && pwd)"; then
    SHIPYARD_COMPONENTS="$_t_c"
    export SHIPYARD_COMPONENTS
  else
    unset SHIPYARD_COMPONENTS
  fi
  # spec: tests/pass-clean-env.sh -- a test's pass key covers its "# inputs:", not the variables it reads, so a pass is
  #       reused only from a caller that set none a keyed test, a test helper, the build or shipyard may read
  #       (build/lib.sh recaulk_build_vars, with tests/helpers and recaulk_keyed_tests scanned too) beyond those
  #       recaulk_seed_ignored names. A test without "# inputs:" runs every time, so what it alone reads cannot make a
  #       reuse wrong, and is not scanned (a locale tests/locale-collation.sh reads stops nothing). Every keyed test
  #       declares $RECAULK_PASS_CLEAN/test.sh: exported here only for such a caller, and unset otherwise (also when
  #       the variables cannot be listed), so the test then has no key and runs. A direct run-repo-tests.sh call
  #       never has it from here, and runs them all.
  _t_stop=
  # platform: word splitting is intended -- one tests/NAME.sh per line, and no test's name holds a space
  if _t_keyed="$(recaulk_keyed_tests)" && _t_vars="$(recaulk_build_vars tests/helpers $_t_keyed)"; then
    for _t_v in $(printf '%s\n' "$_t_vars" | T_ENV="$_t_env" awk '
        BEGIN { n = split(ENVIRON["T_ENV"], e, "\n"); for (i = 1; i <= n; i++) set[e[i]] = 1 }
        set[$0]' | sort -u); do
      recaulk_seed_ignored "$_t_v" || _t_stop="$_t_stop $_t_v"
    done
    for _t_v in $_t_stop; do echo "build/test: not reusing passes: $_t_v is set"; done
  else
    _t_stop=1
    echo "build/test: not reusing passes: cannot list the variables the tests may read"
  fi
  if [ -z "$_t_stop" ]; then
    RECAULK_PASS_CLEAN="$MAVERICKS_ROOT/build"
    export RECAULK_PASS_CLEAN
  else
    unset RECAULK_PASS_CLEAN
  fi
}
