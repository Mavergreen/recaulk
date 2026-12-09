#!/bin/sh
# platform: host-agnostic -- builds the release-build fixture with clang22 and the pinned SDK (build/build-lib.sh)
# spec: README.md "Tests" -- the default build directory is a copy of the release-build fixture for these inputs;
#       build-lib.sh builds as before into one RECAULK_BUILD names or with a tool or SDK override, and the stage
#       names no build path; every caller computes one fixture's same key; build/test.sh hands the suite RECAULK_BUILD
# inputs: src/** build/** sdk-metadata/** vendor/** components/** INGREDIENTS.md Makefile
# inputs: tests/release-build-seed.sh tests/fixtures/release-build.fixture.sh $SHIPYARD_SCRIPTS/**
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/.."
. build/lib.sh
root="$(pwd)"
name="$(basename "$root")"
d="$(mktemp -d "${TMPDIR:-/tmp}/release-build-seed.XXXXXX")"
trap 'chmod -R u+w "$d" 2>/dev/null; rm -rf "${d:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }
decl=tests/fixtures/release-build.fixture.sh
rel=stage/usr/local/mavergreen/recaulk/lib/librecaulk.a

# spec: tests/release-build-seed.sh header -- this test proves the fixture cache itself, so it reads and writes one.
#       CI turns fixture_lookup off, so its children run with CI empty, against a cache of the test's own so that
#       nothing from another CI run is reused; SHIPYARD_NO_CACHE and SHIPYARD_FIXTURE_HONESTY get one too
if [ -n "${CI:-}" ] || [ -n "${SHIPYARD_NO_CACHE:-}" ] || [ -n "${SHIPYARD_FIXTURE_HONESTY:-}" ]; then
  SHIPYARD_CACHE_ROOT="$d/cache"
  export SHIPYARD_CACHE_ROOT
fi
unset SHIPYARD_NO_CACHE SHIPYARD_FIXTURE_HONESTY RECAULK_BUILD
CI=
export CI
# spec: build/lib.sh recaulk_build_overrides -- a caller's override would stop every seed below
unset $(recaulk_build_overrides)

# spec: tests/release-build-seed.sh header -- seedrun BUILD_ROOT: build-lib.sh, started from another directory, with
#       the default build directory under BUILD_ROOT
seedrun() {
  ( unset MAVERICKS_ROOT; MAVERICKS_BUILD_ROOT="$1"; export MAVERICKS_BUILD_ROOT
    cd "$d" && sh "$root/build/build-lib.sh" )
}
# spec: tests/release-build-seed.sh header -- failrun BUILD_ROOT: seedrun with an SDK that does not exist, so a run that
#       builds fails at once, before make compiles anything
failrun() {
  ( SDK="$d/no-sdk"; NMEDIT="${NMEDIT:-$nmedit}"; export SDK NMEDIT; seedrun "$1" )
}
# spec: tests/release-build-seed.sh header -- the pinned nmedit, fetched once, so no failrun fetches cctools again
nmedit="$(sh build/fetch-cctools.sh "$d/cctools")/bin/nmedit"
# spec: tests/release-build-seed.sh header -- built_since DIR STAMP: files under DIR's stage and work newer than STAMP;
#       a seed keeps the fixture's mtimes, so a run that built leaves some
built_since() {
  find "$1/stage" "$1/work" -type f -newer "$2" 2>/dev/null | sed -n 1,3p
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

# spec: README.md "Tests" -- key-covers-shipyard-calls: every shipyard file build/ or the Makefile names
#       ($SHIPYARD_SCRIPTS/x, $SHIPYARD/x, $(SHIPYARD_SCRIPTS)/x), and every file those name in turn as $HERE/x,
#       $SELF/x or $S/x (a sibling script, a pin, or ../components/<pin directory>), is in the fixture key's
#       SHIPYARD_KEY_TOOLS, unless build/lib.sh's recaulk_shipyard_unkeyed names it
keyed=" $( recaulk_fixture_env && for t in $SHIPYARD_KEY_TOOLS; do printf '%s ' "${t#"$SHIPYARD_SCRIPTS"/}"; done ) "
unkeyed=" $(recaulk_shipyard_unkeyed 2>/dev/null || :) "
q="$(grep -rohE '(\$\{?SHIPYARD(_SCRIPTS)?\}?|\$\(SHIPYARD_SCRIPTS\))/[A-Za-z0-9_./-]+' build Makefile \
  | sed -E 's|^[^/]*/||' | sort -u)"
seen=
while [ -n "$q" ]; do
  set -- $q; f=$1; shift; q="$*"
  case "$seen $unkeyed" in *" $f "*) continue ;; esac
  seen="$seen $f "
  [ -f "$SHIPYARD_SCRIPTS/$f" ] || continue
  for r in $(grep -oE '\$\{?(HERE|SELF|S)\}?/[A-Za-z0-9_./-]+' "$SHIPYARD_SCRIPTS/$f" | sed -E 's|^[^/]*/||' | sort -u); do
    q="$q $r"
  done
done
missing=
for f in $seen; do
  case "$keyed" in *" $f "*) ;; *) missing="$missing $f" ;; esac
done
[ -z "$missing" ] || bad "key-covers-shipyard-calls: the build reaches these shipyard files, which the key misses:$missing"

# spec: README.md "Tests" -- test-sh-exports: build/test.sh, RECAULK_BUILD unset, hands the tests this checkout's
#       build directory; set and empty, it stays empty; and it passes its arguments on to run-repo-tests.sh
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
rm -f "$p/probe.out"
rc=0
( unset MAVERICKS_ROOT; RECAULK_BUILD=; MAVERICKS_BUILD_ROOT="$d/pb"; MAVERICKS_TEST_JOBS=1
  export RECAULK_BUILD MAVERICKS_BUILD_ROOT MAVERICKS_TEST_JOBS
  cd "$d" && sh "$p/build/test.sh" ) > "$d/probe-empty.log" 2>&1 || rc=$?
if [ "$rc" -ne 0 ]; then
  bad "test-sh-exports: build/test.sh with RECAULK_BUILD empty exited $rc: $(tail -5 "$d/probe-empty.log")"
elif [ ! -f "$p/probe.out" ] || [ -n "$(cat "$p/probe.out")" ]; then
  bad "test-sh-exports: RECAULK_BUILD set and empty reached the test as '$(cat "$p/probe.out" 2>/dev/null)'"
fi
rc=0
( unset RECAULK_BUILD MAVERICKS_ROOT; sh "$p/build/test.sh" --no-such-option ) > "$d/probe-arg.log" 2>&1 || rc=$?
[ "$rc" -eq 2 ] || bad "test-sh-exports: run-repo-tests.sh did not get build/test.sh's argument (exit $rc, not 2)"

fx="$(recaulk_fixture_env && fixture_path release-build)" || fx=
if [ -z "$fx" ]; then
  bad "seeds-fresh: no release-build fixture (recaulk_fixture_env, then fixture_path release-build)"
  exit 1
fi
key="${fx##*/}"
k12="$(printf '%s' "$key" | cut -c1-12)"
[ "$key" = "$k_build" ] || bad "same-key-two-callers: fixture_path's key $key is not build-lib.sh's $k_build"

# spec: README.md "Tests" -- seeds-fresh: a default build directory that does not exist is the fixture's copy, built
#       by nothing, writable, with the key it came from; one already seeded from the key is kept, unless its stage is
#       gone; and two seeds at once give one seed
: > "$d/stamp"
rc=0
out="$(seedrun "$d/fresh" 2>&1)" || rc=$?
seeded="$d/fresh/$name"
case "$out" in
  *"build-lib: seeded from fixture $k12"*) [ "$rc" -eq 0 ] || bad "seeds-fresh: build-lib.sh seeded, then exited $rc" ;;
  *) bad "seeds-fresh: build-lib.sh did not seed (exit $rc): $out" ;;
esac
cmp -s "$fx/$rel" "$seeded/$rel" || bad "seeds-fresh: $rel is not the fixture's"
[ "$(cat "$seeded/.fixture-key" 2>/dev/null)" = "$key" ] || bad "seeds-fresh: .fixture-key does not hold $key"
[ -w "$seeded/$rel" ] || bad "seeds-fresh: the seeded $rel is not writable"
cmp -s "$fx/build-tools.txt" "$seeded/build-tools.txt" || bad "seeds-fresh: build-tools.txt is not the fixture's"
built="$(built_since "$seeded" "$d/stamp")"
[ -z "$built" ] || bad "seeds-fresh: build-lib.sh built these: $built"
left="$(ls -A "$seeded" | grep '^\.seed\.' || :)"
[ -z "$left" ] || bad "seeds-fresh: the seed left $left behind"
rc=0
out="$(seedrun "$d/fresh" 2>&1)" || rc=$?
case "$out" in
  *"build-lib: already seeded from fixture $k12"*) [ "$rc" -eq 0 ] || bad "seeds-fresh: a current seed exited $rc" ;;
  *) bad "seeds-fresh: a directory already seeded from this key was not kept (exit $rc): $out" ;;
esac
mv "$seeded/stage" "$d/moved-stage"
out="$(seedrun "$d/fresh" 2>&1)" || :
case "$out" in *"build-lib: seeded from fixture $k12"*) ;; *) bad "seeds-fresh: a seed whose stage is gone was not reseeded: $out" ;; esac
cmp -s "$fx/$rel" "$seeded/$rel" || bad "seeds-fresh: the reseeded $rel is not the fixture's"
seedrun "$d/both" > "$d/both-1.log" 2>&1 &
seedrun "$d/both" > "$d/both-2.log" 2>&1 || :
wait || :
[ ! -e "$d/both/$name/stage/stage" ] && [ ! -e "$d/both/$name/work/work" ] \
  || bad "seeds-fresh: two seeds at once nested stage or work"
cmp -s "$fx/$rel" "$d/both/$name/$rel" || bad "seeds-fresh: after two seeds at once, $rel is not the fixture's"

# spec: README.md "Tests" -- stage-names-no-build-dir: nothing in the stage the fixture built names the directory it
#       was built in, so a seed's stage is the bytes a build anywhere else gives
hits="$(grep -rlF "$(dirname "$fx")" "$fx/stage" || :)"
[ -z "$hits" ] || bad "stage-names-no-build-dir: these in the fixture's stage name its build directory: $hits"

# spec: README.md "Tests" -- reseeds-stale: a default build directory whose .fixture-key is another key, or that has
#       none, has its stage, work and build-tools.txt replaced by the fixture's, and an interrupted seed's scratch
#       removed; test-bin stays
for how in other missing; do
  s="$d/stale-$how/$name"
  mkdir -p "$s/stage" "$s/work" "$s/test-bin" "$s/.seed.interrupted"
  : > "$s/stage/STALE"; : > "$s/work/STALE"; echo stale > "$s/build-tools.txt"; : > "$s/test-bin/KEEP"
  if [ "$how" = other ]; then echo 0123456789abcdef > "$s/.fixture-key"; fi
  rc=0
  out="$(seedrun "$d/stale-$how" 2>&1)" || rc=$?
  case "$out" in
    *"build-lib: seeded from fixture $k12"*) [ "$rc" -eq 0 ] || bad "reseeds-stale ($how key): seeded, then exited $rc" ;;
    *) bad "reseeds-stale ($how key): build-lib.sh did not seed (exit $rc): $out" ;;
  esac
  [ ! -e "$s/stage/STALE" ] && [ ! -e "$s/work/STALE" ] || bad "reseeds-stale ($how key): the old stage or work is left"
  cmp -s "$fx/$rel" "$s/$rel" || bad "reseeds-stale ($how key): $rel is not the fixture's"
  cmp -s "$fx/build-tools.txt" "$s/build-tools.txt" || bad "reseeds-stale ($how key): build-tools.txt is not the fixture's"
  [ "$(cat "$s/.fixture-key" 2>/dev/null)" = "$key" ] || bad "reseeds-stale ($how key): .fixture-key does not hold $key"
  [ -e "$s/test-bin/KEEP" ] || bad "reseeds-stale ($how key): test-bin was removed"
  [ ! -e "$s/.seed.interrupted" ] || bad "reseeds-stale ($how key): an interrupted seed's scratch is left"
done

# spec: README.md "Tests" -- explicit-never-seeds: a directory RECAULK_BUILD names is built into, never seeded,
#       whether it is missing or holds a stale seed
mkdir -p "$d/named-stale"
echo 0123456789abcdef > "$d/named-stale/.fixture-key"
for n in "$d/named-missing" "$d/named-stale"; do
  out="$( RECAULK_BUILD="$n"; export RECAULK_BUILD; failrun "$d/unused" 2>&1 )" || :
  case "$out" in *"seeded from fixture"*) bad "explicit-never-seeds: build-lib.sh seeded $n, which RECAULK_BUILD names" ;; esac
  [ ! -e "$n/stage/usr" ] || bad "explicit-never-seeds: $n got a stage"
done

# spec: README.md "Tests" -- override-never-seeds: each override build-lib.sh honours (build/lib.sh
#       recaulk_build_overrides) builds with it, never seeds the pinned fixture, and says which; failrun's SDK makes
#       each such build fail at once
for v in $(recaulk_build_overrides); do
  out="$( eval "$v=\"\$d/no-$v\""; export "$v"; failrun "$d/over-$v" 2>&1 )" || :
  case "$out" in *"seeded from fixture"*) bad "override-never-seeds: build-lib.sh seeded with $v set" ;; esac
  case "$out" in *"build-lib: not seeding: $v is set"*) ;;
    *) bad "override-never-seeds: build-lib.sh did not say that $v stops the seed: $out" ;; esac
  [ ! -e "$d/over-$v/$name/.fixture-key" ] || bad "override-never-seeds: $v set, yet a .fixture-key was written"
done

# spec: README.md "Tests" -- rebuild-after-seed: build-lib.sh with RECAULK_BUILD naming a seeded directory rebuilds it
#       from empty: before its build starts, the seed's .fixture-key and stage are gone. That a rebuilt stage names
#       no build directory is stage-names-no-build-dir's proof, on the fixture's own build.
if ( RECAULK_BUILD="$seeded"; export RECAULK_BUILD; failrun "$d/unused" ) > "$d/rebuild.log" 2>&1; then
  bad "rebuild-after-seed: a build with no SDK succeeded"
fi
[ ! -e "$seeded/.fixture-key" ] || bad "rebuild-after-seed: a build into the seed left its .fixture-key"
[ ! -e "$seeded/$rel" ] || bad "rebuild-after-seed: a build into the seed left its stage"

# spec: README.md "Tests" -- fixture-ignores-overrides: the fixture script clears every override before it builds, so
#       what it publishes under the pinned key is the pinned build. It runs here on a copy of build/ whose
#       build-lib.sh only records the overrides it was handed.
f="$d/fixture-src"
mkdir -p "$f/tests/fixtures"
cp -R build "$f/build"
cp "$decl" "$f/$decl"
printf '%s\n' '#!/bin/sh' 'for v in $(. build/lib.sh; recaulk_build_overrides); do' \
  '  eval "[ -z \"\${$v+set}\" ]" || echo "$v"' 'done > "$RECAULK_BUILD/handed"' > "$f/build/build-lib.sh"
mkdir "$f/out"
rc=0
( for v in $(recaulk_build_overrides); do eval "$v=\"\$d/bogus-$v\""; export "$v"; done
  MAVERICKS_SDK_URL=https://invalid.example/no-sdk.tar.gz
  unset MAVERICKS_ROOT; cd "$f" && sh "$decl" "$f" "$f/out" ) > "$d/fixture-src.log" 2>&1 || rc=$?
if [ "$rc" -ne 0 ] || [ ! -f "$f/out/handed" ]; then
  bad "fixture-ignores-overrides: the fixture script failed (exit $rc): $(tail -5 "$d/fixture-src.log")"
elif [ -s "$f/out/handed" ]; then
  bad "fixture-ignores-overrides: the fixture's build was handed $(tr '\n' ' ' < "$f/out/handed")"
fi

# spec: README.md "Tests" -- seed-lock: a lock naming no live holder (an empty directory, a symlink to no pid, a dead
#       pid, or one whose break mutex a dead breaker left a minute ago) is reclaimed; a waiter killed while waiting leaves
#       a live holder's lock; two or three waiters on one dead lock give one seed
sh -c : & dead=$!
wait "$dead" || :
for how in dir dangling dead stale-brk; do
  l="$d/lock-$how/$name"
  mkdir -p "$l"
  case "$how" in
    dir) mkdir "$l/.seed.lock" ;;
    dangling) ln -s no-such-pid "$l/.seed.lock" ;;
    dead) ln -s "$dead" "$l/.seed.lock" ;;
    stale-brk) ln -s "$dead" "$l/.seed.lock"; mkdir "$l/.seed.lock.brk"; touch -t 200001010000 "$l/.seed.lock.brk" ;;
  esac
  out="$(seedrun "$d/lock-$how" 2>&1)" || :
  case "$out" in *"build-lib: seeded from fixture $k12"*) ;; *) bad "seed-lock ($how): not reclaimed: $out" ;; esac
  [ ! -e "$l/.seed.lock" ] && [ ! -L "$l/.seed.lock" ] || bad "seed-lock ($how): the seed left a lock"
done
sleep 120 & holder=$!
l="$d/lock-live/$name"
mkdir -p "$l"
ln -s "$holder" "$l/.seed.lock"
( unset MAVERICKS_ROOT; MAVERICKS_BUILD_ROOT="$d/lock-live"; export MAVERICKS_BUILD_ROOT
  cd "$d" && exec sh "$root/build/build-lib.sh" ) > "$d/lock-live.log" 2>&1 &
waiter=$!
sleep 6
kill "$waiter" 2>/dev/null || :
wait "$waiter" 2>/dev/null || :
[ "$(readlink "$l/.seed.lock" 2>/dev/null)" = "$holder" ] || bad "seed-lock (killed waiter): the holder's lock is gone"
[ ! -e "$l/.fixture-key" ] || bad "seed-lock (killed waiter): it seeded while the lock was held"
kill "$holder" 2>/dev/null || :
wait "$holder" 2>/dev/null || :
for w in 2 3; do
  l="$d/lock-$w/$name"
  mkdir -p "$l"
  ln -s "$dead" "$l/.seed.lock"
  i=1
  while [ "$i" -lt "$w" ]; do
    seedrun "$d/lock-$w" > "$d/lock-$w-$i.log" 2>&1 &
    i=$((i + 1))
  done
  seedrun "$d/lock-$w" > "$d/lock-$w-$w.log" 2>&1 || :
  wait || :
  [ ! -e "$l/stage/stage" ] && [ ! -e "$l/work/work" ] || bad "seed-lock ($w waiters): stage or work nested"
  cmp -s "$fx/$rel" "$l/$rel" || bad "seed-lock ($w waiters): $rel is not the fixture's"
  [ "$(cat "$l/.fixture-key" 2>/dev/null)" = "$key" ] || bad "seed-lock ($w waiters): .fixture-key does not hold $key"
  n="$(cat "$d/lock-$w"-*.log | grep -c "build-lib: seeded from fixture" || :)"
  [ "$n" -eq 1 ] || bad "seed-lock ($w waiters): $n seeds, not one"
  [ ! -e "$l/.seed.lock" ] && [ ! -L "$l/.seed.lock" ] && [ ! -e "$l/.seed.lock.brk" ] \
    || bad "seed-lock ($w waiters): a lock or break mutex is left"
done

exit "$fail"
