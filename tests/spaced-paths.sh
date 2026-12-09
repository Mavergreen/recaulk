#!/bin/sh
# platform: host-agnostic -- builds librecaulk.a and reads it with clang22's llvm-ar
# spec: README.md "Tests" -- a build from a build tree and an SDK whose paths hold a space gives the same
#       members as one from space-free paths (PR #31): no member name is an archive path, and no member is missing;
#       and its stage is the same bytes. The two builds are the release-spaced and release-build fixtures.
# inputs: src/** build/** sdk-metadata/** vendor/** components/** INGREDIENTS.md Makefile
# inputs: tests/spaced-paths.sh tests/fixtures/release-build.fixture.sh tests/fixtures/release-spaced.fixture.sh $SHIPYARD_SCRIPTS/** $SHIPYARD_COMPONENTS/**
# inputs: $RECAULK_PASS_CLEAN/test.sh
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/.."
. build/lib.sh

d="$(mktemp -d "${TMPDIR:-/tmp}/spaced-paths.XXXXXX")"
trap 'rm -rf "${d:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }

recaulk_tools

# spec: tests/fixtures/release-spaced.fixture.sh header -- the same inputs built twice: into "build dir" with the SDK
#       reached through "sdk dir" under its own name, and into release-build's space-free directory with the SDK's own path
fx_sp="$(recaulk_fixture_env && fixture_path release-spaced)" \
  || { echo "FAIL: build-lib.sh failed with a space in the build tree and the SDK path (fixture release-spaced)"; exit 1; }
fx_pl="$(recaulk_fixture_env && fixture_path release-build)" \
  || { echo "FAIL: build-lib.sh failed with space-free paths (fixture release-build)"; exit 1; }

rel=stage/usr/local/mavergreen/recaulk
sp="$fx_sp/build dir/$rel"
pl="$fx_pl/$rel"
[ -d "$sp" ] || { echo "FAIL: no stage at $sp"; exit 1; }

# spec: tests/spaced-paths.sh header -- every member name is a bare mp-/recaulk- name, never a path
while read -r m s; do
  case "$m" in \#*|'') continue ;; esac
  case "$m" in
    mp-*|recaulk-*) case "$m" in */*|*' '*) bad "system-overrides.txt member '$m' holds a path" ;; esac ;;
    *) bad "system-overrides.txt member '$m' (for $s) is not mp-* or recaulk-*" ;;
  esac
done < "$sp/share/recaulk/system-overrides.txt"
[ "$(grep -vc '^#' "$sp/share/recaulk/system-overrides.txt")" -gt 0 ] \
  || bad "system-overrides.txt lists no member, so what it names was not read"

"$AR" t "$sp/lib/librecaulk.a" > "$d/spaced.members"
"$AR" t "$pl/lib/librecaulk.a" > "$d/plain.members"
[ -s "$d/plain.members" ] || bad "the space-free librecaulk.a has no members"
cmp -s "$d/spaced.members" "$d/plain.members" \
  || { bad "librecaulk.a members differ between a spaced and a space-free build"; diff "$d/plain.members" "$d/spaced.members" | head -20; }
cmp -s "$sp/share/recaulk/system-overrides.txt" "$pl/share/recaulk/system-overrides.txt" \
  || bad "system-overrides.txt differs between a spaced and a space-free build"

# spec: README.md "Tests" -- a CC or RECAULK_RENAME_MAPS value split at a space would leave every object unrenamed:
#       the spaced build's librecaulk.a must still define impl-renamed text symbols (the forwarding members only reference them)
"$NM" -g "$sp/lib/librecaulk.a" 2>/dev/null \
  | awk '$2 == "T" && $3 ~ /^___recaulk_impl_/ && $3 !~ /\.eh$/ { f = 1 } END { exit !f }' \
  || bad "the spaced build's librecaulk.a defines no ___recaulk_impl_ text symbol, so its objects were not renamed"

# spec: tests/fixtures/release-spaced.fixture.sh header -- built through a symbolic link to its checkout, the stage names
#       the checkout by neither the link nor the path it leads to
[ "$(wc -l < "$fx_sp/build-roots.txt" 2>/dev/null | tr -d ' ')" = 2 ] || bad "release-spaced recorded no build-roots.txt"
while IFS= read -r r; do
  [ -n "$r" ] || continue
  hits="$(grep -rlF "$r" "$fx_sp/build dir/stage" || :)"
  [ -z "$hits" ] || bad "the stage built through a linked checkout names $r in: $hits"
done < "$fx_sp/build-roots.txt"

# spec: tests/release-build-seed.sh "stage-names-no-build-dir" -- no stage file names its build directory or SDK path,
#       so a spaced build's stage is the same bytes, file for file, as a space-free one's
if ! diff -r "$fx_pl/stage" "$fx_sp/build dir/stage" > "$d/stage.diff" 2>&1; then
  bad "the stage differs between a spaced and a space-free build"
  head -20 "$d/stage.diff"
fi

[ "$fail" = 0 ] && echo "PASS: spaced-paths"
exit "$fail"
