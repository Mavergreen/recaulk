#!/bin/sh
# platform: host-agnostic
#   usage: sh build/test.sh [run-repo-tests.sh arguments]
#          The local suite: shipyard's run-repo-tests.sh, run from this checkout, with RECAULK_BUILD naming this
#          checkout's build directory (recaulk_build_dir) when it is unset. Set and empty stays empty.
# spec: README.md "Tests" -- a test whose "# inputs:" names $RECAULK_BUILD/... has no key while RECAULK_BUILD is unset,
#       so the documented suite command names the build every test reads
set -eu
# spec: tests/pass-clean-env.sh -- the names the caller set, read before lib.sh and msc.sh export their own
_t_env="$(env | sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p')"
SELF="$(cd "$(dirname "$0")" && pwd)"
. "$SELF/lib.sh"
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
# spec: run-repo-tests.sh header -- it runs the tests/*.sh of its working directory, so it starts in this checkout
cd "$MAVERICKS_ROOT"
exec sh "$SHIPYARD_SCRIPTS/run-repo-tests.sh" "$@"
