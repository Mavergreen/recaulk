#!/bin/sh
# platform: host-agnostic -- the release-build fixture builds with clang22 and the pinned SDK on any host
#   usage: sh build/fixture-honesty.sh SHIPPED_STAGE
#          Builds the release-build fixture with SHIPYARD_FIXTURE_HONESTY=1, from a copy of this checkout holding only
#          the fixture's declared inputs, and compares that build's stage with SHIPPED_STAGE byte for byte. Exit 0 when
#          they are the same; 1 when the honest build fails (naming its log and printing the log's tail) or when any
#          file differs or is in one stage alone (naming each); 2 on a usage error.
# spec: tests/fixtures/release-build.fixture.sh "# inputs:" -- a local build reuses the cached release-build fixture
#       for as long as the key of its declared inputs holds, so an input it reads but does not declare would let a
#       stale build be reused. A build from the declared inputs alone that gives the stage the release shipped proves
#       the declarations complete. CI's fixture-honesty job (.github/workflows/release.yml) runs this against the build
#       job's stage on every run.
set -eu
[ $# -eq 1 ] || { echo "usage: sh build/fixture-honesty.sh SHIPPED_STAGE" >&2; exit 2; }
shipped="$(cd "$1" 2>/dev/null && pwd)" || { echo "fixture-honesty: no shipped stage at $1" >&2; exit 2; }
[ -n "$(ls -A "$shipped")" ] || { echo "fixture-honesty: the shipped stage $shipped is empty" >&2; exit 1; }
MAVERICKS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$MAVERICKS_ROOT/build/lib.sh"

# spec: shipyard scripts/lib/input-key.sh fixture_path -- under SHIPYARD_FIXTURE_HONESTY it builds in a fresh scratch
#       directory under TMPDIR, never the cache, and leaves it behind (shipyard QUEUE 265); a TMPDIR of this run's own
#       keeps that scratch where this script removes it once the stages match, and keeps it for a look when they do not
# platform: the scratch path is physical (pwd -P), as build/pre-release-check.sh's is: build-objc.sh names the objc
#           sources by their physical path while recaulk_repro_flags maps MAVERICKS_ROOT's logical one, so through a
#           symlinked TMPDIR (macOS's /tmp) the honest archive would carry a path the shipped one does not
scratch="$(mktemp -d "${TMPDIR:-/tmp}/fixture-honesty.XXXXXX")"   # template: 10.9 BSD mktemp requires one
scratch="$(cd "$scratch" && pwd -P)"
keep=1
trap 'if [ "$keep" = 0 ]; then chmod -R u+w "$scratch" 2>/dev/null; rm -rf "$scratch"; fi' EXIT
trap 'exit 1' HUP INT TERM

echo "fixture-honesty: building release-build from its declared inputs alone (SHIPYARD_FIXTURE_HONESTY=1)"
if ! fx="$(TMPDIR="$scratch"; SHIPYARD_FIXTURE_HONESTY=1; export TMPDIR SHIPYARD_FIXTURE_HONESTY
           { recaulk_fixture_env && fixture_path release-build; } 2> "$scratch/fixture.err")"; then
  echo "FAIL: release-build did not build from its declared inputs alone: it reads one it does not declare, or it is broken"
  cat "$scratch/fixture.err"
  log="$(tail -n 1 "$scratch/fixture.err")"
  if [ -f "$log" ]; then echo "--- the last 40 lines of $log:"; tail -n 40 "$log"; fi
  exit 1
fi
[ -d "$fx/stage" ] || { echo "FAIL: the honest release-build at $fx has no stage"; exit 1; }

# platform: diff -rq names each file that differs and each that is in one tree alone, on GNU diff and 10.9's alike
if diff -rq "$fx/stage" "$shipped" > "$scratch/stage.diff" 2>&1; then
  echo "fixture-honesty: the honest stage is the shipped stage, byte for byte ($(find "$shipped" -type f | wc -l | tr -d ' ') files)"
  keep=0
  exit 0
fi
echo "FAIL: the stage built from release-build's declared inputs alone is not the shipped stage, so the fixture reads an"
echo "      input it does not declare (honest stage: $fx/stage; shipped: $shipped):"
cat "$scratch/stage.diff"
exit 1
