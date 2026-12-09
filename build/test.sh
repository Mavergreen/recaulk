#!/bin/sh
# platform: host-agnostic
#   usage: sh build/test.sh [run-repo-tests.sh arguments]
#          The local suite: shipyard's run-repo-tests.sh, run from this checkout, with RECAULK_BUILD naming this
#          checkout's build directory (recaulk_build_dir) when it is unset. Set and empty stays empty.
# spec: README.md "Tests" -- a test whose "# inputs:" names $RECAULK_BUILD/... has no key while RECAULK_BUILD is unset,
#       so the documented suite command names the build every test reads
set -eu
SELF="$(cd "$(dirname "$0")" && pwd)"
. "$SELF/lib.sh"
if [ -z "${RECAULK_BUILD+set}" ]; then
  RECAULK_BUILD="$(recaulk_build_dir)"
  export RECAULK_BUILD
fi
# spec: run-repo-tests.sh header -- it runs the tests/*.sh of its working directory, so it starts in this checkout
cd "$MAVERICKS_ROOT"
exec sh "$SHIPYARD_SCRIPTS/run-repo-tests.sh" "$@"
