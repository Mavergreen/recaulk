#!/bin/sh
# platform: host-agnostic -- builds the release-build fixture with clang22 and the pinned SDK (build/build-lib.sh)
# spec: README.md "Tests" -- the default build directory is a copy of the release-build fixture for these inputs;
#       build-lib.sh builds as before into one RECAULK_BUILD names or while a variable the build reads is set, and
#       the stage names no build path; every caller computes one fixture's same key, which covers all of shipyard;
#       the fixture builds in a clean environment; build/test.sh hands the suite RECAULK_BUILD
# inputs: src/** build/** sdk-metadata/** vendor/** components/** INGREDIENTS.md Makefile
# inputs: tests/release-build-seed.sh tests/fixtures/release-build.fixture.sh $SHIPYARD_SCRIPTS/** $SHIPYARD_COMPONENTS/**
# inputs: $RECAULK_PASS_CLEAN/test.sh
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
#       CI turns fixture_lookup off, so its children run with no CI, against a cache of the test's own so that
#       nothing from another CI run is reused; SHIPYARD_NO_CACHE and SHIPYARD_FIXTURE_HONESTY get one too
if [ -n "${CI:-}" ] || [ -n "${SHIPYARD_NO_CACHE:-}" ] || [ -n "${SHIPYARD_FIXTURE_HONESTY:-}" ]; then
  SHIPYARD_CACHE_ROOT="$d/cache"
  export SHIPYARD_CACHE_ROOT
fi
unset SHIPYARD_NO_CACHE SHIPYARD_FIXTURE_HONESTY RECAULK_BUILD CI

# spec: tests/release-build-seed.sh header -- seedexec BUILD_ROOT [NAME=VALUE...]: become build-lib.sh, started from
#       another directory, with the default build directory under BUILD_ROOT, in an environment holding only what
#       any shell has (PATH, HOME, TMPDIR), the shipyard and caches this test uses, and the NAME=VALUEs: a variable
#       the caller of this test set would stop every seed. seedrun is the same in a subshell.
seedexec() {
  _sr_root=$1; shift
  cd "$d" && exec env -i PATH="$PATH" HOME="$HOME" ${TMPDIR+"TMPDIR=$TMPDIR"} SHIPYARD_SCRIPTS="$SHIPYARD_SCRIPTS" \
    ${SHIPYARD_CACHE_ROOT+"SHIPYARD_CACHE_ROOT=$SHIPYARD_CACHE_ROOT"} ${XDG_CACHE_HOME+"XDG_CACHE_HOME=$XDG_CACHE_HOME"} \
    MAVERICKS_BUILD_ROOT="$_sr_root" "$@" sh "$root/build/build-lib.sh"
}
seedrun() { ( seedexec "$@" ); }
# spec: tests/release-build-seed.sh header -- failrun BUILD_ROOT [NAME=VALUE...]: seedrun with an SDK that does not
#       exist, so a run that builds fails at once, before make compiles anything
failrun() {
  _fr_root=$1; shift
  seedrun "$_fr_root" SDK="$d/no-sdk" NMEDIT="$nmedit" "$@"
}
# spec: tests/release-build-seed.sh header -- the pinned nmedit, fetched once, so no failrun fetches cctools again
nmedit="$(sh "$SHIPYARD_SCRIPTS/fetch_cctools.sh" components/cctools "$d/cctools")/bin/nmedit"
# spec: tests/release-build-seed.sh header -- built_since DIR STAMP: files under DIR's stage and work newer than STAMP;
#       a seed keeps the fixture's mtimes, so a run that built leaves some
built_since() {
  find "$1/stage" "$1/work" -type f -newer "$2" 2>/dev/null | sed -n 1,3p
}
# spec: tests/release-build-seed.sh header -- await_waiting LOG: 0 once the build-lib.sh logging to LOG says it is
#       waiting for the seed lock, 1 if it has not within 60 s
await_waiting() {
  _aw=0
  until grep -q 'build-lib: waiting for ' "$1" 2>/dev/null; do
    [ "$_aw" -lt 60 ] || return 1
    sleep 1; _aw=$((_aw + 1))
  done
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

# spec: README.md "Tests" -- key-changes-with-shipyard-registry: the fixture key covers shipyard's scripts and the
#       components beside them whole, by content, so a change to any file there makes a new key, however a script
#       names it: product-name.sh reads its registry as "$(cd "$(dirname "$0")" && pwd)/product-names"
# spec: README.md "Tests" -- key-same-across-shipyard-checkouts: the key names shipyard's files relative to
#       $SHIPYARD_SCRIPTS and $SHIPYARD_COMPONENTS, so two copies of one shipyard at different paths give one key
for c in one two; do
  mkdir -p "$d/shipyard-$c/at"
  cp -R "$SHIPYARD_SCRIPTS" "$d/shipyard-$c/at/scripts"
  cp -R "$SHIPYARD_SCRIPTS/../components" "$d/shipyard-$c/at/components"
done
sykey() { ( SHIPYARD_SCRIPTS="$1/scripts"; unset INPUT_KEY_LIB; recaulk_fixture_env && input_key "$decl" ) || :; }
sy="$d/shipyard-two/at"
k_one="$(sykey "$d/shipyard-one/at")"
k_sy="$(sykey "$sy")"
if [ -z "$k_one" ] || [ "$k_one" != "$k_sy" ]; then
  bad "key-same-across-shipyard-checkouts: two copies of one shipyard gave '$k_one' and '$k_sy'"
fi
# spec: README.md "Tests" -- key-same-across-shipyard-checkouts: with no SHIPYARD_COMPONENTS there is no key, so
#       nothing seeds and no fixture is built
k_nocomp="$( recaulk_fixture_env && unset SHIPYARD_COMPONENTS && input_key "$decl" 2>/dev/null )" || k_nocomp=
[ -z "$k_nocomp" ] || bad "key-same-across-shipyard-checkouts: with SHIPYARD_COMPONENTS unset the key is $k_nocomp"
printf '%s\n' 'recaulk-key-probe' >> "$sy/scripts/product-names"
k_names="$(sykey "$sy")"
printf '%s\n' 'recaulk-key-probe' >> "$sy/components/objc-receipt-clang/version"
k_pins="$(sykey "$sy")"
if [ -z "$k_sy" ] || [ -z "$k_names" ] || [ -z "$k_pins" ]; then
  bad "key-changes-with-shipyard-registry: no key from a copy of shipyard ('$k_sy', '$k_names', '$k_pins')"
else
  [ "$k_names" != "$k_sy" ] || bad "key-changes-with-shipyard-registry: editing scripts/product-names left the key $k_sy"
  [ "$k_pins" != "$k_names" ] || bad "key-changes-with-shipyard-registry: editing components/objc-receipt-clang left the key"
fi

# spec: README.md "Tests" -- build-vars-listed: recaulk_build_vars prints names only, a make $(NAME) among them, and
#       fails, printing nothing, when its grep cannot read the tree
vars="$(recaulk_build_vars)" || bad "build-vars-listed: recaulk_build_vars failed"
! printf '%s\n' "$vars" | grep -q '^$' || bad "build-vars-listed: recaulk_build_vars printed an empty line"
for v in OPT XCFLAGS; do
  printf '%s\n' "$vars" | grep -qx "$v" || bad "build-vars-listed: the Makefiles' \$($v) is not listed"
done
stub="$d/grep-stub"
mkdir "$stub"
printf '%s\n' '#!/bin/sh' 'case "$1" in -rhIoE) echo "grep: stub read error" >&2; exit 2 ;; esac' \
  "exec $(command -v grep) \"\$@\"" > "$stub/grep"
chmod +x "$stub/grep"
rc=0
vars="$( PATH="$stub:$PATH"; recaulk_build_vars 2>/dev/null )" || rc=$?
[ "$rc" -ne 0 ] || bad "build-vars-listed: recaulk_build_vars succeeded though its grep failed"
[ -z "$vars" ] || bad "build-vars-listed: with its grep failing, recaulk_build_vars still printed names"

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

# spec: README.md "Tests" -- fixture-ignores-overrides: the fixture script runs its build with no variable from its
#       caller but those it names, so what it publishes under the key of its inputs is the build of those inputs,
#       whatever the caller set and whatever reads it. It runs here on a copy of build/ whose build-lib.sh only
#       records the names in the environment it was handed.
f="$d/fixture-src"
mkdir -p "$f/tests/fixtures"
cp -R build "$f/build"
cp "$decl" "$f/$decl"
printf '%s\n' '#!/bin/sh' 'env | sed -n "s/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p" > "$RECAULK_BUILD/handed"' \
  > "$f/build/build-lib.sh"
mkdir "$f/out"
probes="MAVERGREEN_PRODUCT_NAMES MAVERGREEN_HOST_ARCH LIBRARY_PATH SDK CC RECAULK_UNLISTED_PROBE"
rc=0
( for v in $probes; do eval "$v=/nonexistent"; export "$v"; done
  unset MAVERICKS_ROOT; cd "$f" && sh "$decl" "$f" "$f/out" ) > "$d/fixture-src.log" 2>&1 || rc=$?
if [ "$rc" -ne 0 ] || [ ! -f "$f/out/handed" ]; then
  bad "fixture-ignores-overrides: the fixture script failed (exit $rc): $(tail -5 "$d/fixture-src.log")"
else
  for v in $probes; do
    ! grep -qx "$v" "$f/out/handed" || bad "fixture-ignores-overrides: the fixture's build was handed $v"
  done
  for v in MAVERICKS_ROOT RECAULK_BUILD SHIPYARD_SCRIPTS PATH; do
    grep -qx "$v" "$f/out/handed" || bad "fixture-ignores-overrides: the fixture's build was not handed $v"
  done
fi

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

# spec: README.md "Tests" -- plain-shell-seeds: what an ordinary shell, a CI runner and run-repo-tests.sh set, though
#       the build references some of it, does not stop a seed (build/lib.sh recaulk_seed_ignored)
for how in shell ci; do
  case "$how" in
    shell) set -- TERM=xterm-256color SHELL=/bin/zsh USER=probe LOGNAME=probe PWD="$d" OLDPWD=/ SHLVL=2 _=/usr/bin/env ;;
    ci) set -- CI= GITHUB_ACTIONS=true GITHUB_WORKSPACE="$d" RUNNER_TEMP="$d" RUNNER_OS=macOS \
          INPUT_KEY_LIB="$SHIPYARD_SCRIPTS/lib/input-key.sh" SHIPYARD_TEST_DEPTH=full MAVERICKS_TEST_JOBS=4 ;;
  esac
  rc=0
  out="$(seedrun "$d/plain-$how" "$@" 2>&1)" || rc=$?
  case "$out" in
    *"build-lib: seeded from fixture $k12"*) [ "$rc" -eq 0 ] || bad "plain-shell-seeds ($how): seeded, then exited $rc" ;;
    *) bad "plain-shell-seeds ($how): build-lib.sh did not seed (exit $rc): $out" ;;
  esac
done
set --

# spec: README.md "Tests" -- stage-names-no-build-dir: nothing in the stage the fixture built names the directory it
#       was built in, so a seed's stage is the bytes a build anywhere else gives
hits="$(grep -rlF "$(dirname "$fx")" "$fx/stage" || :)"
[ -z "$hits" ] || bad "stage-names-no-build-dir: these in the fixture's stage name its build directory: $hits"

# spec: README.md "Tests" -- reseeds-stale: a default build directory whose .fixture-key is another key, or that has
#       none, has its stage, work and build-tools.txt replaced by the fixture's, and an interrupted seed's scratch
#       (a .seed.* directory, or a dead lock a breaker moved aside) removed; test-bin stays
for how in other missing; do
  s="$d/stale-$how/$name"
  mkdir -p "$s/stage" "$s/work" "$s/test-bin" "$s/.seed.interrupted" "$s/.seed.lock.dead.99999"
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
  [ ! -e "$s/.seed.lock.dead.99999" ] || bad "reseeds-stale ($how key): a dead lock moved aside is left"
done

# spec: README.md "Tests" -- explicit-never-seeds: a directory RECAULK_BUILD names is built into, never seeded,
#       whether it is missing or holds a stale seed
mkdir -p "$d/named-stale"
echo 0123456789abcdef > "$d/named-stale/.fixture-key"
for n in "$d/named-missing" "$d/named-stale"; do
  out="$(failrun "$d/unused" RECAULK_BUILD="$n" 2>&1)" || :
  case "$out" in *"seeded from fixture"*) bad "explicit-never-seeds: build-lib.sh seeded $n, which RECAULK_BUILD names" ;; esac
  [ ! -e "$n/stage/usr" ] || bad "explicit-never-seeds: $n got a stage"
done

# spec: README.md "Tests" -- override-never-seeds: a variable the build reads (build/lib.sh recaulk_build_vars) that is
#       not one an ordinary shell sets, whether a Recaulk script, a shipyard script or the compiler reads it, builds
#       with it, never seeds the fixture, and says which; failrun's SDK makes each such build fail at once
for v in MAVERGREEN_PRODUCT_NAMES MAVERGREEN_PRODUCT_PROVISIONERS MAVERGREEN_HOST_ARCH LIBRARY_PATH MAVERGREEN_RELEASES \
    SOURCE_DATE_EPOCH CFLAGS MAVERICKS_SDK_URL CL OPT XCFLAGS; do
  out="$(failrun "$d/over-$v" "$v=$d/no-$v" 2>&1)" || :
  case "$out" in *"seeded from fixture"*) bad "override-never-seeds: build-lib.sh seeded with $v set" ;; esac
  case "$out" in *"build-lib: not seeding: $v is set"*) ;;
    *) bad "override-never-seeds: build-lib.sh did not say that $v stops the seed: $out" ;; esac
  [ ! -e "$d/over-$v/$name/.fixture-key" ] || bad "override-never-seeds: $v set, yet a .fixture-key was written"
done
# spec: README.md "Tests" -- override-never-seeds: when the variables the build may read cannot be listed, it builds,
#       and says why; while fixture_lookup is off (CI) there is no seed to stop, so no variable is named
out="$(failrun "$d/over-grep" PATH="$stub:$PATH" 2>&1)" || :
case "$out" in *"seeded from fixture"*) bad "override-never-seeds: build-lib.sh seeded though its variables could not be listed" ;; esac
case "$out" in *"build-lib: not seeding: cannot list"*) ;;
  *) bad "override-never-seeds: build-lib.sh did not say it could not list the variables: $out" ;; esac
out="$(failrun "$d/over-ci" CI=1 LIBRARY_PATH="$d/no-lib" 2>&1)" || :
case "$out" in *"not seeding"*) bad "override-never-seeds: with fixture_lookup off, build-lib.sh still named variables: $out" ;; esac

# spec: README.md "Tests" -- rebuild-after-seed: build-lib.sh with RECAULK_BUILD naming a seeded directory rebuilds it
#       from empty: before its build starts, the seed's .fixture-key and stage are gone. That a rebuilt stage names
#       no build directory is stage-names-no-build-dir's proof, on the fixture's own build.
if failrun "$d/unused" RECAULK_BUILD="$seeded" > "$d/rebuild.log" 2>&1; then
  bad "rebuild-after-seed: a build with no SDK succeeded"
fi
[ ! -e "$seeded/.fixture-key" ] || bad "rebuild-after-seed: a build into the seed left its .fixture-key"
[ ! -e "$seeded/$rel" ] || bad "rebuild-after-seed: a build into the seed left its stage"

# spec: README.md "Tests" -- seed-lock: a lock naming no live holder (a symlink to no pid, a dead pid, a directory older
#       than the 600 s wait, or one whose break mutex a dead breaker left a minute ago) is reclaimed; a waiter killed
#       once it says it is waiting, on a live holder's lock or a directory lock younger than the wait, leaves that
#       lock; two or three waiters on one dead lock give one seed
sh -c : & dead=$!
wait "$dead" || :
for how in old-dir dangling dead stale-brk; do
  l="$d/lock-$how/$name"
  mkdir -p "$l"
  case "$how" in
    old-dir) mkdir "$l/.seed.lock"; touch -t 200001010000 "$l/.seed.lock" ;;
    dangling) ln -s no-such-pid "$l/.seed.lock" ;;
    dead) ln -s "$dead" "$l/.seed.lock" ;;
    stale-brk) ln -s "$dead" "$l/.seed.lock"; mkdir "$l/.seed.lock.brk"; touch -t 200001010000 "$l/.seed.lock.brk" ;;
  esac
  out="$(seedrun "$d/lock-$how" 2>&1)" || :
  case "$out" in *"build-lib: seeded from fixture $k12"*) ;; *) bad "seed-lock ($how): not reclaimed: $out" ;; esac
  [ ! -e "$l/.seed.lock" ] && [ ! -L "$l/.seed.lock" ] || bad "seed-lock ($how): the seed left a lock"
  [ -z "$(ls -A "$l" | grep '^\.seed\.lock\.' || :)" ] || bad "seed-lock ($how): a break mutex or a moved-aside lock is left"
done
sleep 120 & holder=$!
for how in live new-dir; do
  l="$d/lock-$how/$name"
  mkdir -p "$l"
  case "$how" in
    live) ln -s "$holder" "$l/.seed.lock" ;;
    new-dir) mkdir "$l/.seed.lock" ;;
  esac
  ( seedexec "$d/lock-$how" ) > "$d/lock-$how.log" 2>&1 &
  waiter=$!
  await_waiting "$d/lock-$how.log" \
    || bad "seed-lock (killed waiter, $how): build-lib.sh never said it was waiting: $(tail -3 "$d/lock-$how.log")"
  kill "$waiter" 2>/dev/null || :
  wait "$waiter" 2>/dev/null || :
  case "$how" in
    live) [ "$(readlink "$l/.seed.lock" 2>/dev/null)" = "$holder" ] || bad "seed-lock (killed waiter, $how): the holder's lock is gone" ;;
    new-dir) [ -d "$l/.seed.lock" ] && [ ! -L "$l/.seed.lock" ] || bad "seed-lock (killed waiter, $how): the directory lock is gone" ;;
  esac
  [ ! -e "$l/.fixture-key" ] || bad "seed-lock (killed waiter, $how): it seeded while the lock was held"
done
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
