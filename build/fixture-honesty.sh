#!/bin/sh
# platform: host-agnostic -- the release-build fixture builds with clang22 and the pinned SDK on any host
#   usage: sh build/fixture-honesty.sh SHIPPED_STAGE [SHIPPED_EXPLAIN_FILE]
#          sh build/fixture-honesty.sh --print-key | --print-explain
#          sh build/fixture-honesty.sh --compare-explain SHIPPED_EXPLAIN_FILE THIS_EXPLAIN_FILE
#          Builds the release-build fixture with SHIPYARD_FIXTURE_HONESTY=1, from a copy of this checkout holding only
#          the fixture's declared inputs, and compares that build's stage with SHIPPED_STAGE: every file's bytes, and
#          every entry's type, mode and link target. Exit 0 when they are the same; 1 when the honest build fails
#          (naming its log and printing the log's tail) or when anything differs (naming each entry); 2 on a usage
#          error. SHIPPED_EXPLAIN_FILE holds the input-key lines SHIPPED_STAGE was built under, as --print-explain
#          prints them (input_key_explain; --print-key prints the key they hash to), recorded right after that build;
#          when this run's, recorded right after its own build, differ in any line but those describing the host, it
#          prints the differing lines and exits 1 without comparing the stages.
#          --compare-explain is that comparison alone, of two such files: exit 0 when they agree, 1 when not.
# spec: tests/fixtures/release-build.fixture.sh "# inputs:" -- a local build reuses the cached release-build fixture
#       for as long as the key of its declared inputs holds, so an input it reads but does not declare would let a
#       stale build be reused. A build from the declared inputs alone that gives the stage the release shipped proves
#       the declarations complete. CI's fixture-honesty job (.github/workflows/release.yml) runs this against the build
#       job's stage on every run.
set -eu
usage() {
  echo "usage: sh build/fixture-honesty.sh SHIPPED_STAGE [SHIPPED_EXPLAIN_FILE] | --print-key | --print-explain" >&2
  echo "       sh build/fixture-honesty.sh --compare-explain SHIPPED_EXPLAIN_FILE THIS_EXPLAIN_FILE" >&2
  exit 2
}
MAVERICKS_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$MAVERICKS_ROOT/build/lib.sh"
decl=tests/fixtures/release-build.fixture.sh
# spec: .github/workflows/release.yml fixture-honesty -- the key lines every caller computes for release-build
#       (recaulk_fixture_env). Only lines of input_key_explain's form, "<sha256>  <name>", are taken, so nothing a sourced
#       file prints on stdout can pass for one; none at all is a failure
fixture_explain() {
  _fe="$( (recaulk_fixture_env && input_key_explain "$decl") )" || return 1
  printf '%s\n' "$_fe" | grep -E '^[0-9a-f]{64}  [^ ]' || { echo "fixture-honesty: input_key_explain printed no key line" >&2; return 1; }
}
fixture_key() {
  _fk="$( (recaulk_fixture_env && input_key "$decl") )" || return 1
  printf '%s\n' "$_fk" | grep -Ex '[0-9a-f]{64}' || { echo "fixture-honesty: input_key printed no key" >&2; return 1; }
}
# spec: .github/workflows/release.yml fixture-honesty -- the build job and this one each install shipyard@v1, which can
#       move between them, and a stage built under other inputs would blame the declarations for it, so their key lines
#       must agree. The host: lines (uname -srm and /etc/os-release on Linux, the product version and build on macOS) are
#       not compared: the two jobs run on separate runners, which an image rollout can give different kernels.
#       Each side records its lines right after its build, so both see what that build installed: input_key keys
#       /usr/local/mavergreen/sdk*/mavergreen.plist when present, and the fixture's build fetches that SDK itself.
#       ik_lines_main's other lines that depend on what is installed are keyed from CC, CXX, AR, NM, LIPO, LD, OTOOL,
#       SDKROOT and SHIPYARD_KEY_TOOLS (tool:, pkg:, sdk:$SDKROOT), which recaulk_fixture_env empties on both sides.
#       same_inputs SHIPPED THIS: 0 when the files' key lines agree but for host:, else 1, printing the lines that differ
same_inputs() {
  for _si in "$1" "$2"; do
    [ -r "$_si" ] || { echo "fixture-honesty: cannot read the key lines $_si" >&2; return 2; }
    grep -E '^[0-9a-f]{64}  [^ ]' "$_si" | grep -Ev '^[0-9a-f]{64}  host:' | LC_ALL=C sort -u > "$_si.cmp" || :
    [ -s "$_si.cmp" ] || { echo "fixture-honesty: $_si holds no key line"; rm -f "$1.cmp" "$2.cmp"; return 1; }
  done
  _si_rc=0
  diff "$1.cmp" "$2.cmp" > "$2.diff" || _si_rc=1
  if [ "$_si_rc" = 1 ]; then
    echo "--- key lines that differ (< shipped, > this run):"
    grep '^[<>]' "$2.diff"
    echo "FAIL: inputs differ between jobs (shipyard or an installed SDK moved?); rerun"
  fi
  rm -f "$1.cmp" "$2.cmp" "$2.diff"
  return "$_si_rc"
}
case "${1:-}" in
  --print-key) [ $# -eq 1 ] || usage; fixture_key; exit ;;
  --print-explain) [ $# -eq 1 ] || usage; fixture_explain; exit ;;
  --compare-explain)
    [ $# -eq 3 ] || usage
    _ce="$(mktemp -d "${TMPDIR:-/tmp}/fixture-honesty-compare.XXXXXX")"   # template: 10.9 BSD mktemp requires one
    cp "$2" "$_ce/shipped" 2>/dev/null && cp "$3" "$_ce/this" 2>/dev/null \
      || { rm -rf "$_ce"; echo "fixture-honesty: cannot read $2 or $3" >&2; exit 2; }
    _ce_rc=0; same_inputs "$_ce/shipped" "$_ce/this" || _ce_rc=$?
    rm -rf "$_ce"; exit "$_ce_rc" ;;
  ''|-*) usage ;;
esac
[ $# -le 2 ] || usage
shipped="$(cd "$1" 2>/dev/null && pwd)" || { echo "fixture-honesty: no shipped stage at $1" >&2; exit 2; }
[ -n "$(ls -A "$shipped")" ] || { echo "fixture-honesty: the shipped stage $shipped is empty" >&2; exit 1; }

# spec: shipyard scripts/lib/input-key.sh fixture_path -- under SHIPYARD_FIXTURE_HONESTY it builds in a fresh scratch
#       directory under TMPDIR, never the cache, and leaves it behind (shipyard QUEUE 265); a TMPDIR of this run's own
#       keeps that scratch where this script removes it once the stages match, and keeps it for a look when they do not
scratch="$(mktemp -d "${TMPDIR:-/tmp}/fixture-honesty.XXXXXX")"   # template: 10.9 BSD mktemp requires one
keep=1
trap 'if [ "$keep" = 0 ]; then chmod -R u+w "$scratch" 2>/dev/null; rm -rf "$scratch"; fi' EXIT
trap 'exit 1' HUP INT TERM

if [ $# -eq 2 ]; then
  cp "$2" "$scratch/shipped.explain" 2>/dev/null || { echo "fixture-honesty: cannot read the shipped key lines $2" >&2; exit 2; }
fi

echo "fixture-honesty: building release-build from its declared inputs alone (SHIPYARD_FIXTURE_HONESTY=1)"
# spec: shipyard scripts/lib/input-key.sh fixture_path -- it prints the OUT directory it built, a fresh
#       $TMPDIR/fixture-release-build.*/out here, on stdout, and on a failure the log beside it on stderr; only a line of
#       that form, under this run's scratch, is taken from either, so nothing else a sourced file prints is mistaken for it.
#       scratch_lines NAME FILE: the lines of FILE that are $scratch/fixture-release-build.<anything>/NAME, the scratch
#       compared as a literal prefix (index, not a regular expression)
scratch_lines() {
  awk -v p="$scratch/fixture-release-build." -v n="/$1" '
    index($0, p) == 1 { r = substr($0, length(p) + 1); i = index(r, "/")
      if (i > 1 && substr(r, i) == n) print }' "$2"
}
built=1
(TMPDIR="$scratch"; SHIPYARD_FIXTURE_HONESTY=1; export TMPDIR SHIPYARD_FIXTURE_HONESTY
 recaulk_fixture_env && fixture_path release-build) > "$scratch/fixture.out" 2> "$scratch/fixture.err" || built=0
# spec: tests/fixture-honesty-explain.sh -- a build that failed is said first, with its log's tail, and fails the run
#       whatever the key lines say: "inputs differ; rerun" alone would send a fixture that reads an undeclared input,
#       or is broken, to a rerun that fails the same way. The key-line comparison below still runs, so a failed build
#       under moved inputs says both
if [ "$built" = 0 ]; then
  echo "FAIL: release-build did not build from its declared inputs alone: it reads one it does not declare, or it is broken"
  cat "$scratch/fixture.err"
  scratch_lines log "$scratch/fixture.err" | while IFS= read -r log; do
    if [ -f "$log" ]; then echo "--- the last 40 lines of $log:"; tail -n 40 "$log"; fi
  done
fi
# spec: build/fixture-honesty.sh same_inputs -- this run's key lines, right after its build, failed or not: the
#       comparison runs after the build rather than after a fetch_sdk.sh of its own, so whatever the build installed is
#       there however it installed it, as the build job's were recorded right after build-lib.sh
if [ $# -eq 2 ]; then
  fixture_explain > "$scratch/this.explain" || { echo "FAIL: cannot compute release-build's input key lines"; exit 1; }
  same_inputs "$scratch/shipped.explain" "$scratch/this.explain" || exit 1
  echo "fixture-honesty: this run's inputs are those the shipped stage was built from (host: lines aside)"
fi
[ "$built" = 1 ] || exit 1
fx="$(scratch_lines out "$scratch/fixture.out")"
[ -n "$fx" ] && [ "$(printf '%s\n' "$fx" | wc -l | tr -d ' ')" = 1 ] && [ -d "$fx/stage" ] \
  || { echo "FAIL: fixture_path printed no one honest release-build with a stage: $(cat "$scratch/fixture.out")"; exit 1; }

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
