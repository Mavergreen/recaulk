#!/bin/sh
# platform: macOS-only -- its tests need 10.9 with the command-line tools and skip (77) elsewhere, which fails this check
#   usage: sh build/pre-release-check.sh
#          Runs sh build/build-lib.sh first, in the caller's environment, into the release build directory the tests
#          then read (incremental, and seeded from the release-build fixture where it can be), so the release side
#          of plain-build-parity, recaulk-config and system-linker is this tree and not whatever that directory last
#          held; a failed build fails the check before any test runs. Then runs tests/plain-build.sh, plain-build-parity.sh, recaulk-config.sh, system-linker.sh,
#          dlsym-link-ld64.sh and objc-workspace-reference-root.sh, each with SHIPYARD_NO_CACHE=1 SHIPYARD_FIXTURE_HONESTY=1, and exits 0 only
#          if every one passes.
# spec: README.md "Releasing" -- CI cannot run these (they need the command-line tools' make, git, /usr/bin/clang or
#       ld64, which its 10.9 guest, tests/guest/run-macos-tier.sh, does not have), and shipyard's
#       cut-release.sh has no preflight hook, so the owner runs this on the 10.9 box before every cut-release.
#       A skip counts as a failure: a check that skipped checked nothing.
# spec: README.md "Tests" -- each test gets the environment build/test.sh gives it (recaulk_test_env), but is run
#       directly: run-repo-tests.sh has no filter, and the whole suite is not the check
set -eu
# spec: tests/pass-clean-env.sh -- the names the caller set, read before lib.sh and msc.sh export their own
_t_env="$(env | sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p')"
SELF="$(cd "$(dirname "$0")" && pwd)"
# spec: tests/pre-release-check-test.sh -- the build runs before lib.sh is sourced and before the RECAULK_BUILD,
#       TMPDIR and SHIPYARD_* settings below, so build-lib.sh sees the caller's environment alone and seeds as it
#       would for the caller; it builds into recaulk_build_dir, which recaulk_test_env then hands the tests.
#       RECAULK_PRE_RELEASE_BUILD_LIB names the build script, for the test's stub
echo "pre-release-check: building the release build first (sh build/build-lib.sh)"
sh "${RECAULK_PRE_RELEASE_BUILD_LIB:-$SELF/build-lib.sh}" \
  || { echo "pre-release-check: build/build-lib.sh failed; do not cut-release"; exit 1; }
. "$SELF/lib.sh"
cd "$MAVERICKS_ROOT"
recaulk_test_env "$_t_env"
# spec: tests/pre-release-check-test.sh -- RECAULK_PRE_RELEASE_TESTS names the directory holding the tests, for
#       the test's stubs
tdir="${RECAULK_PRE_RELEASE_TESTS:-$MAVERICKS_ROOT/tests}"
names="plain-build plain-build-parity recaulk-config system-linker dlsym-link-ld64 objc-workspace-reference-root"
count=0
for n in $names; do
  [ -f "$tdir/$n.sh" ] || { echo "pre-release-check: no $tdir/$n.sh"; exit 1; }
  count=$((count + 1))
done

# spec: README.md "Releasing" -- a fixture built with SHIPYARD_NO_CACHE or SHIPYARD_FIXTURE_HONESTY goes into a fresh
#       $TMPDIR/fixture-NAME.XXXXXX that nothing removes (about 56 MB for plain-make-spaced; shipyard QUEUE 265). The
#       tests print only the fixture's out/ directory inside it, so the check cannot name it afterwards; it gives the
#       run a TMPDIR of its own, made here, and removes that, and only that, at the end. RECAULK_BUILD is settled by
#       recaulk_test_env above, from the caller's TMPDIR, so the build the tests read does not move.
work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/pre-release-check.XXXXXX")" && pwd -P)"
trap 'chmod -R u+rwX "$work" 2>/dev/null; rm -rf "${work:?}"' EXIT
# platform: dash runs no EXIT trap on a signal, so each one exits, and the EXIT trap then cleans up
trap 'exit 130' INT HUP
trap 'exit 143' TERM
mkdir "$work/tmp"
TMPDIR="$work/tmp"
SHIPYARD_NO_CACHE=1
SHIPYARD_FIXTURE_HONESTY=1
export TMPDIR SHIPYARD_NO_CACHE SHIPYARD_FIXTURE_HONESTY

bad=0
start="$(date +%s)"
for n in $names; do
  t0="$(date +%s)"
  rc=0
  sh "$tdir/$n.sh" > "$work/$n.log" 2>&1 || rc=$?
  secs=$(( $(date +%s) - t0 ))
  case "$rc" in
    0) word=PASS ;;
    77) word=SKIP; bad=$((bad + 1)) ;;
    *) word=FAIL; bad=$((bad + 1)) ;;
  esac
  printf '%s %s (%ss)\n' "$word" "$n" "$secs"
  # platform: tail -n 20 is the one spelling both BSD and GNU tail take
  [ "$word" = PASS ] || sed 's/^/    /' "$work/$n.log" | tail -n 20
done
total=$(( $(date +%s) - start ))
if [ "$bad" = 0 ]; then
  echo "pre-release-check: all $count passed, none skipped (${total}s)"
else
  echo "pre-release-check: $bad of $count did not pass (${total}s); do not cut-release"
  exit 1
fi
