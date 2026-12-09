#!/bin/sh
# platform: host-agnostic -- builds with clang22 and the pinned SDK on any host (build/build-lib.sh)
#   usage: sh tests/fixtures/release-build.fixture.sh SRC OUT -- run from SRC by shipyard's fixture_path release-build
#          (after build/lib.sh's recaulk_fixture_env); OUT becomes the release build directory build/build-lib.sh
#          makes, which a fresh default build directory is seeded from
# inputs: src/** build/** sdk-metadata/** vendor/** components/** INGREDIENTS.md Makefile
# inputs: $SHIPYARD_SCRIPTS/** $SHIPYARD_COMPONENTS/**
# spec: build/lib.sh recaulk_shipyard_components -- shipyard's scripts and the components beside them, which this
#       build runs, are keyed whole and by content, named relative to those variables, so two checkouts of one
#       shipyard give one key; recaulk_fixture_env sets SHIPYARD_COMPONENTS, and without it there is no key
set -eu
# spec: tests/release-build-seed.sh "fixture-ignores-overrides" -- the fixture is published under the key of its inputs,
#       so it is the build of those inputs alone: build-lib.sh runs under env -i, handed SRC as MAVERICKS_ROOT (an
#       inherited one would build the caller's checkout), OUT as RECAULK_BUILD, and of the caller's variables only
#       these, each for its reason:
#         PATH: finds sh, make, tar, curl and python3; the compilers, cctools and the SDK are fetched pins
#         HOME: where shipyard's fetch caches of those pins live unless XDG_CACHE_HOME says
#         XDG_CACHE_HOME: where the rest of those caches live, so the fixture does not fetch them all again
#         TMPDIR: fixture_path's scratch directory for this build
#         USER, LOGNAME: who runs it, for a tool that asks; no built byte holds either
#         SHIPYARD_SCRIPTS: the shipyard the key covered; without it msc.sh would ask shipyard-cmake, which may
#           find another
#         SHIPYARD_CACHE_ROOT: the fixture cache this build was asked for from
#       Any other, whatever its name and whatever reads it, never reaches the build.
src="$(cd "$1" && pwd)"
set -- MAVERICKS_ROOT="$src" RECAULK_BUILD="$2"
for v in PATH HOME XDG_CACHE_HOME TMPDIR USER LOGNAME SHIPYARD_SCRIPTS SHIPYARD_CACHE_ROOT; do
  if eval "[ -n \"\${$v+set}\" ]"; then eval "set -- \"\$@\" \"$v=\$$v\""; fi
done
exec env -i "$@" sh "$src/build/build-lib.sh"
