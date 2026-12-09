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
#       so it is the build of those inputs alone: build/fixture-exec.sh runs build-lib.sh with SRC as MAVERICKS_ROOT,
#       OUT as RECAULK_BUILD, and only the caller variables it names
src="$(cd "$1" && pwd)"
exec sh "$src/build/fixture-exec.sh" "$src" RECAULK_BUILD="$2" sh "$src/build/build-lib.sh"
