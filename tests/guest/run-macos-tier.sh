#!/bin/sh
# platform: macOS-only -- runs on the 10.9 guest (release.yml's on-mavericks-macos-tier), with the toolchain
#   tests/guest/install-macos-tier.sh installed and no command-line tools
#   usage: RECAULK_BUILD=DIR sh tests/guest/run-macos-tier.sh
#          Runs each macOS-only test named below, each with SHIPYARD_TEST_DEPTH=full and SHIPYARD_FIXTURE_HONESTY=1, and
#          exits 0 only if every one passes. A skip (77) fails the tier: a test that skipped checked nothing.
# spec: .superpowers/specs/2026-12-08-suite-speed-design.md "Where the release run is" -- every macOS-only test that needs
#       only the family toolchain packages (clang22, the pinned SDKs, shipyard, drydock, python315) and what 10.9 ships
#       runs here, in the release run, at full depth and honestly. tests/macos-only-placement.sh holds that every other
#       macOS-only test is in build/pre-release-check.sh's list or named there with the reason it can run in neither.
# spec: build/pre-release-check.sh -- a test that needs Apple's command-line tools (make, git, xcrun, /usr/bin/clang,
#       ld64, nm, otool) runs there, on the 10.9 box: the guest image has no command-line tools (maintainer,
#       2026-12-07). Each moves here when the family's Developer Tools for Mavericks ship (maintainer, 2026-12-08).
# spec: README.md "Tests" -- each test gets the environment build/test.sh gives it (recaulk_test_env), but is run
#       directly, as build/pre-release-check.sh runs its own: run-repo-tests.sh has no filter, and running the whole suite
#       for these would run the host-agnostic tests again, which the build job already ran
set -eu
# spec: tests/pass-clean-env.sh -- the names the caller set, read before lib.sh and msc.sh export their own
_t_env="$(env | sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p')"
# platform: lib.sh finds the checkout from BASH_SOURCE, else from $0, which under dash is this script, two levels down
MAVERICKS_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
. "$MAVERICKS_ROOT/build/lib.sh"
cd "$MAVERICKS_ROOT"
recaulk_test_env "$_t_env"
tdir="${RECAULK_MACOS_TIER_TESTS:-$MAVERICKS_ROOT/tests}"
names="sdk-metadata-compile objc-provider-gate objc-provider-audit objc-provider-groups strict-guard-consumer
swift-appkit-availability swift-appkit-facts swift-foundation-facts share-bundle-link objc-workspace-report-safety
fetch-drydock locale-collation"
n=0
for t in $names; do
  [ -f "$tdir/$t.sh" ] || { echo "run-macos-tier: no $tdir/$t.sh"; exit 1; }
  n=$((n + 1))
done

# spec: build/pre-release-check.sh -- a TMPDIR of the run's own, which it removes, and only that
work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/macos-tier.XXXXXX")" && pwd -P)"
trap 'chmod -R u+rwX "$work" 2>/dev/null; rm -rf "${work:?}"' EXIT
trap 'exit 130' INT HUP
trap 'exit 143' TERM
mkdir "$work/tmp"
TMPDIR="$work/tmp"
SHIPYARD_TEST_DEPTH=full
SHIPYARD_FIXTURE_HONESTY=1
export TMPDIR SHIPYARD_TEST_DEPTH SHIPYARD_FIXTURE_HONESTY

bad=0
start="$(date +%s)"
for t in $names; do
  t0="$(date +%s)"
  rc=0
  sh "$tdir/$t.sh" > "$work/$t.log" 2>&1 < /dev/null || rc=$?
  secs=$(( $(date +%s) - t0 ))
  case "$rc" in
    0) word=PASS ;;
    77) word=SKIP; bad=$((bad + 1)) ;;
    *) word=FAIL; bad=$((bad + 1)) ;;
  esac
  printf '%s %s (%ss)\n' "$word" "$t" "$secs"
  # platform: tail -n 200 is the one spelling both BSD and GNU tail take; CI keeps nothing else of a failure here
  [ "$word" = PASS ] || sed 's/^/    /' "$work/$t.log" | tail -n 200
done
total=$(( $(date +%s) - start ))
if [ "$bad" = 0 ]; then
  echo "run-macos-tier: all $n passed, none skipped (${total}s)"
else
  echo "run-macos-tier: $bad of $n did not pass (${total}s)"
  exit 1
fi
