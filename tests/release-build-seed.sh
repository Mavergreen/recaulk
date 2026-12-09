#!/bin/sh
# platform: host-agnostic -- builds the release-build fixture with clang22 and the pinned SDK (build/build-lib.sh)
# spec: README.md "Tests" -- the default build directory is a copy of the release-build fixture for these inputs;
#       build-lib.sh builds as before into one RECAULK_BUILD names, with no build path in its stage; every caller computes
#       one fixture's same key; build/test.sh hands the suite RECAULK_BUILD
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/.."
. build/lib.sh
root="$(pwd)"
d="$(mktemp -d "${TMPDIR:-/tmp}/release-build-seed.XXXXXX")"
trap 'chmod -R u+w "$d" 2>/dev/null; rm -rf "${d:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }
decl=tests/fixtures/release-build.fixture.sh
rel=stage/usr/local/mavergreen/recaulk/lib/librecaulk.a

# spec: tests/release-build-seed.sh header -- this test proves the fixture cache itself, so it reads and writes one:
#       CI turns fixture_lookup off, so its children run with CI empty, and SHIPYARD_NO_CACHE or
#       SHIPYARD_FIXTURE_HONESTY get a cache of the test's own, which nothing it did not build is in
if [ -n "${SHIPYARD_NO_CACHE:-}" ] || [ -n "${SHIPYARD_FIXTURE_HONESTY:-}" ]; then
  SHIPYARD_CACHE_ROOT="$d/cache"
  export SHIPYARD_CACHE_ROOT
fi
unset SHIPYARD_NO_CACHE SHIPYARD_FIXTURE_HONESTY RECAULK_BUILD
CI=
export CI

# spec: tests/release-build-seed.sh header -- nobuild BUILD_ROOT: build-lib.sh from another directory with the default
#       build directory under BUILD_ROOT and no clang, SDK or nmedit, so a run that builds anything fails at once
nobuild() {
  (
    unset MAVERICKS_ROOT
    MAVERICKS_BUILD_ROOT="$1"; CL="$d/no-clang22"; NMEDIT="$d/no-nmedit"; SDK="$d/no-sdk"
    export MAVERICKS_BUILD_ROOT CL NMEDIT SDK
    cd "$d" && sh "$root/build/build-lib.sh"
  )
}

# spec: README.md "Tests" -- same-key-two-callers: build-lib.sh's lookup, from wherever it was started and before its
#       tools are set, and a test's fixture_path, after recaulk_tools and built.sh set CC, NM, SDKROOT and the rest,
#       compute one key
k_build="$( cd / && recaulk_fixture_env && input_key "$decl" )" || k_build=
k_test="$(
  sdk="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
  CC="$(command -v sh)"; CXX="$CC"; AR="$CC"; NM="$CC"; LIPO="$CC"; OTOOL="$CC"; SDKROOT="$sdk"
  export NM LIPO OTOOL SDKROOT
  recaulk_fixture_env && input_key "$decl"
)" || k_test=
if [ -z "$k_build" ] || [ -z "$k_test" ]; then
  bad "same-key-two-callers: no key (from /: '$k_build'; after the tools: '$k_test')"
elif [ "$k_build" != "$k_test" ]; then
  bad "same-key-two-callers: build-lib.sh's key $k_build is not a test's $k_test"
fi

# spec: README.md "Tests" -- test-sh-exports: build/test.sh, RECAULK_BUILD unset, hands the tests this checkout's
#       build directory, and passes its arguments on to run-repo-tests.sh
p="$d/probe-repo"
mkdir -p "$p/tests"
cp -R build "$p/build"
printf '%s\n' '#!/bin/sh' '# platform: host-agnostic' \
  'printf "%s\n" "${RECAULK_BUILD-unset}" > "$(dirname "$0")/../probe.out"' > "$p/tests/probe.sh"
rc=0
( unset RECAULK_BUILD MAVERICKS_ROOT; MAVERICKS_BUILD_ROOT="$d/pb"; MAVERICKS_TEST_JOBS=1
  export MAVERICKS_BUILD_ROOT MAVERICKS_TEST_JOBS
  cd "$d" && sh "$p/build/test.sh" ) > "$d/probe.log" 2>&1 || rc=$?
if [ "$rc" -ne 0 ]; then
  bad "test-sh-exports: build/test.sh exited $rc: $(tail -5 "$d/probe.log")"
elif [ "$(cat "$p/probe.out" 2>/dev/null)" != "$d/pb/probe-repo" ]; then
  bad "test-sh-exports: the test saw RECAULK_BUILD '$(cat "$p/probe.out" 2>/dev/null)', not '$d/pb/probe-repo'"
fi
rc=0
( unset RECAULK_BUILD MAVERICKS_ROOT; sh "$p/build/test.sh" --no-such-option ) > "$d/probe-arg.log" 2>&1 || rc=$?
[ "$rc" -eq 2 ] || bad "test-sh-exports: run-repo-tests.sh did not get build/test.sh's argument (exit $rc, not 2)"

fx="$(recaulk_fixture_env && fixture_path release-build)" || fx=
seeded=
if [ -z "$fx" ]; then
  bad "seeds-fresh: no release-build fixture (recaulk_fixture_env, then fixture_path release-build)"
else
  key="${fx##*/}"
  [ "$key" = "$k_build" ] || bad "same-key-two-callers: fixture_path's key $key is not build-lib.sh's $k_build"

  # spec: README.md "Tests" -- seeds-fresh: a default build directory that does not exist is the fixture's copy,
  #       built by nothing, writable, with the key it came from
  rc=0
  out="$(nobuild "$d/fresh" 2>&1)" || rc=$?
  seeded="$d/fresh/$(basename "$root")"
  k12="$(printf '%s' "$key" | cut -c1-12)"
  case "$out" in
    *"build-lib: seeded from fixture $k12"*) [ "$rc" -eq 0 ] || bad "seeds-fresh: build-lib.sh seeded, then exited $rc" ;;
    *) bad "seeds-fresh: build-lib.sh did not seed (exit $rc): $out"; seeded= ;;
  esac
  if [ -n "$seeded" ]; then
    cmp -s "$fx/$rel" "$seeded/$rel" || bad "seeds-fresh: $rel is not the fixture's"
    [ "$(cat "$seeded/.fixture-key" 2>/dev/null)" = "$key" ] || bad "seeds-fresh: .fixture-key does not hold $key"
    [ -w "$seeded/$rel" ] || bad "seeds-fresh: the seeded $rel is not writable"
    [ -f "$seeded/build-tools.txt" ] || bad "seeds-fresh: no build-tools.txt"
    ls -A "$seeded" | grep '^\.seed\.' && bad "seeds-fresh: the seed's scratch was left behind"
    rc=0
    out="$(nobuild "$d/fresh" 2>&1)" || rc=$?
    case "$out" in
      *"build-lib: already seeded from fixture $k12"*) [ "$rc" -eq 0 ] || bad "seeds-fresh: a current seed exited $rc" ;;
      *) bad "seeds-fresh: a directory already seeded from this key was not kept (exit $rc): $out" ;;
    esac
  fi

  # spec: README.md "Tests" -- stage-names-no-build-dir: nothing in the stage the fixture built names the directory
  #       it was built in, so a seed's stage is the bytes a build anywhere else gives
  hits="$(grep -rlF "$(dirname "$fx")" "$fx/stage" || :)"
  [ -z "$hits" ] || bad "stage-names-no-build-dir: these in the fixture's stage name its build directory: $hits"

  # spec: README.md "Tests" -- reseeds-stale: a default build directory whose .fixture-key is another key, or that has
  #       none, has its stage, work and build-tools.txt replaced by the fixture's; what else it holds stays
  for how in other missing; do
    s="$d/stale-$how/$(basename "$root")"
    mkdir -p "$s/stage" "$s/work" "$s/test-bin"
    : > "$s/stage/STALE"; : > "$s/work/STALE"; echo stale > "$s/build-tools.txt"; : > "$s/test-bin/KEEP"
    if [ "$how" = other ]; then echo 0123456789abcdef > "$s/.fixture-key"; fi
    rc=0
    out="$(nobuild "$d/stale-$how" 2>&1)" || rc=$?
    case "$out" in
      *"build-lib: seeded from fixture $k12"*) [ "$rc" -eq 0 ] || bad "reseeds-stale ($how key): seeded, then exited $rc" ;;
      *) bad "reseeds-stale ($how key): build-lib.sh did not seed (exit $rc): $out" ;;
    esac
    [ ! -e "$s/stage/STALE" ] && [ ! -e "$s/work/STALE" ] || bad "reseeds-stale ($how key): the old stage or work is left"
    cmp -s "$fx/$rel" "$s/$rel" || bad "reseeds-stale ($how key): $rel is not the fixture's"
    cmp -s "$fx/build-tools.txt" "$s/build-tools.txt" || bad "reseeds-stale ($how key): build-tools.txt is not the fixture's"
    [ "$(cat "$s/.fixture-key" 2>/dev/null)" = "$key" ] || bad "reseeds-stale ($how key): .fixture-key does not hold $key"
    [ -e "$s/test-bin/KEEP" ] || bad "reseeds-stale ($how key): test-bin was removed"
  done

  # spec: README.md "Tests" -- explicit-never-seeds: a directory RECAULK_BUILD names is built into, never seeded,
  #       whether it is missing or holds a stale seed
  mkdir -p "$d/named-stale"
  echo 0123456789abcdef > "$d/named-stale/.fixture-key"
  for n in "$d/named-missing" "$d/named-stale"; do
    out="$( RECAULK_BUILD="$n"; export RECAULK_BUILD; nobuild "$d/unused" 2>&1 )" || :
    case "$out" in *"seeded from fixture"*) bad "explicit-never-seeds: build-lib.sh seeded $n, which RECAULK_BUILD names" ;; esac
    [ ! -e "$n/stage/usr" ] || bad "explicit-never-seeds: $n got a stage"
  done
fi

# spec: README.md "Tests" -- rebuild-after-seed: build-lib.sh from a checkout with one changed source, RECAULK_BUILD
#       naming the seeded directory, rebuilds it with that source; nothing in it then names the fixture's directory,
#       and nothing in its stage names its own
if [ -n "$seeded" ]; then
  . tests/helpers/plain-clone.sh
  c="$d/clone"
  if plain_clone "$c" "$d/uncommitted.diff"; then
    probe="recaulk-seed-probe-$$"
    printf '\n__attribute__((used)) static const char recaulk_seed_probe[] = "%s";\n' "$probe" \
      >> "$c/src/backfills/aligned_alloc.c"
    rc=0
    ( unset MAVERICKS_ROOT; RECAULK_BUILD="$seeded"; export RECAULK_BUILD
      sh "$c/build/build-lib.sh" ) > "$d/rebuild.log" 2>&1 || rc=$?
    if [ "$rc" -ne 0 ]; then
      bad "rebuild-after-seed: build-lib.sh into the seeded directory exited $rc: $(tail -20 "$d/rebuild.log")"
    else
      grep -aqF "$probe" "$seeded/$rel" \
        || bad "rebuild-after-seed: $rel lacks the changed src/backfills/aligned_alloc.c's member"
      hits="$(grep -rlF "$(dirname "$fx")" "$seeded" || :)"
      [ -z "$hits" ] || bad "rebuild-after-seed: these name the fixture's directory: $hits"
      hits="$(grep -rlF "$seeded" "$seeded/stage" || :)"
      [ -z "$hits" ] || bad "rebuild-after-seed: these in the stage name the build directory: $hits"
      [ ! -e "$seeded/.fixture-key" ] || bad "rebuild-after-seed: a build left the seed's .fixture-key"
    fi
  else
    bad "rebuild-after-seed: cannot clone the checkout"
  fi
else
  bad "rebuild-after-seed: nothing was seeded to build into"
fi

exit "$fail"
