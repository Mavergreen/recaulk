#!/bin/sh
# platform: host-agnostic -- the release-build fixture builds with clang22 and the pinned SDK on any host
#   usage: sh build/fixture-honesty.sh SHIPPED_STAGE [SHIPPED_KEY_FILE]
#          sh build/fixture-honesty.sh --print-key
#          Builds the release-build fixture with SHIPYARD_FIXTURE_HONESTY=1, from a copy of this checkout holding only
#          the fixture's declared inputs, and compares that build's stage with SHIPPED_STAGE: every file's bytes, and
#          every entry's type, mode and link target. Exit 0 when they are the same; 1 when the honest build fails
#          (naming its log and printing the log's tail) or when anything differs (naming each entry); 2 on a usage
#          error. SHIPPED_KEY_FILE holds the input key SHIPPED_STAGE was built under, as --print-key prints it for
#          this checkout and shipyard; when it is not this run's key, nothing is built and it exits 1.
# spec: tests/fixtures/release-build.fixture.sh "# inputs:" -- a local build reuses the cached release-build fixture
#       for as long as the key of its declared inputs holds, so an input it reads but does not declare would let a
#       stale build be reused. A build from the declared inputs alone that gives the stage the release shipped proves
#       the declarations complete. CI's fixture-honesty job (.github/workflows/release.yml) runs this against the build
#       job's stage on every run.
set -eu
usage() { echo "usage: sh build/fixture-honesty.sh SHIPPED_STAGE [SHIPPED_KEY_FILE] | --print-key" >&2; exit 2; }
MAVERICKS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$MAVERICKS_ROOT/build/lib.sh"
decl=tests/fixtures/release-build.fixture.sh
# spec: .github/workflows/release.yml fixture-honesty -- the key every caller computes for release-build (recaulk_fixture_env)
fixture_key() ( recaulk_fixture_env && input_key "$decl" )
case "${1:-}" in
  --print-key) [ $# -eq 1 ] || usage; fixture_key; exit ;;
  ''|-*) usage ;;
esac
[ $# -le 2 ] || usage
shipped="$(cd "$1" 2>/dev/null && pwd)" || { echo "fixture-honesty: no shipped stage at $1" >&2; exit 2; }
[ -n "$(ls -A "$shipped")" ] || { echo "fixture-honesty: the shipped stage $shipped is empty" >&2; exit 1; }
# spec: .github/workflows/release.yml fixture-honesty -- the build job and this one each install shipyard@v1, which can
#       move between them; a stage built under other inputs would blame the declarations for it, so the keys must agree
if [ $# -eq 2 ]; then
  want="$(cat "$2" 2>/dev/null)" || { echo "fixture-honesty: cannot read the shipped key $2" >&2; exit 2; }
  have="$(fixture_key)" || { echo "FAIL: cannot compute release-build's input key"; exit 1; }
  [ -n "$want" ] && [ "$want" = "$have" ] || {
    echo "FAIL: inputs differ between jobs (shipyard moved?); rerun -- shipped under key ${want:-<none>}, this run's is $have"
    exit 1
  }
fi

# spec: shipyard scripts/lib/input-key.sh fixture_path -- under SHIPYARD_FIXTURE_HONESTY it builds in a fresh scratch
#       directory under TMPDIR, never the cache, and leaves it behind (shipyard QUEUE 265); a TMPDIR of this run's own
#       keeps that scratch where this script removes it once the stages match, and keeps it for a look when they do not
scratch="$(mktemp -d "${TMPDIR:-/tmp}/fixture-honesty.XXXXXX")"   # template: 10.9 BSD mktemp requires one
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
[ -n "$fx" ] && [ -d "$fx/stage" ] || { echo "FAIL: the honest release-build${fx:+ at $fx} has no stage"; exit 1; }

# spec: build/fixture-honesty.sh usage -- entries LISTS DIR: one sorted line per entry under DIR, its type and mode
#       (ls -ld's first ten characters) and path, with " -> TARGET" for a symbolic link; no owner, size or date
# platform: ls -ld's first ten characters are type and mode on BSD and GNU ls alike; an eleventh (@, + or .) marks
#           extended attributes, ACLs or an SELinux context, which differ by host, so it is cut
entries() (
  cd "$1" && find . | LC_ALL=C sort | while IFS= read -r p; do
    l="$(ls -ld "$p")"
    t=; [ ! -h "$p" ] || t=" -> ${l#* -> }"
    printf '%s %s%s\n' "$(printf '%s\n' "$l" | cut -c1-10)" "$p" "$t"
  done
)
entries "$fx/stage" > "$scratch/honest.entries"
entries "$shipped" > "$scratch/shipped.entries"
ok=1
diff "$scratch/honest.entries" "$scratch/shipped.entries" > "$scratch/entries.diff" 2>&1 || ok=0
# platform: diff -rq names each file whose bytes differ and each that is in one tree alone, on GNU diff and 10.9's alike
diff -rq "$fx/stage" "$shipped" > "$scratch/stage.diff" 2>&1 || ok=0
if [ "$ok" = 1 ]; then
  echo "fixture-honesty: the honest stage is the shipped stage, byte for byte, mode for mode ($(wc -l < "$scratch/shipped.entries" | tr -d ' ') entries)"
  keep=0
  exit 0
fi
echo "FAIL: the stage built from release-build's declared inputs alone is not the shipped stage, so the fixture reads an"
echo "      input it does not declare (honest stage: $fx/stage; shipped: $shipped):"
if [ -s "$scratch/entries.diff" ]; then echo "--- types, modes or link targets (< honest, > shipped):"; cat "$scratch/entries.diff"; fi
if [ -s "$scratch/stage.diff" ]; then echo "--- contents:"; cat "$scratch/stage.diff"; fi
exit 1
