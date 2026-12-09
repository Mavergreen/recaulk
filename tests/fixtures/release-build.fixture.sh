#!/bin/sh
# platform: host-agnostic -- builds with clang22 and the pinned SDK on any host (build/build-lib.sh)
#   usage: sh tests/fixtures/release-build.fixture.sh SRC OUT -- run from SRC by shipyard's fixture_path release-build
#          (after build/lib.sh's recaulk_fixture_env); OUT becomes the release build directory build/build-lib.sh
#          makes, which a fresh default build directory is seeded from
# inputs: src/** build/** sdk-metadata/** vendor/** components/** INGREDIENTS.md Makefile
# spec: build/lib.sh recaulk_fixture_env -- the fetch_sdk.sh this build calls, and the pin files it sources, are keyed
#       through SHIPYARD_KEY_TOOLS: they are outside the checkout, where no "# inputs:" glob reaches
set -eu
# spec: build/lib.sh -- MAVERICKS_ROOT, inherited, would build the caller's checkout instead of SRC
MAVERICKS_ROOT="$(cd "$1" && pwd)"
export MAVERICKS_ROOT
. build/lib.sh
# spec: build/lib.sh recaulk_build_overrides -- the fixture is published under the pinned key, so it is always the
#       pinned build, whatever the caller set
unset $(recaulk_build_overrides)
RECAULK_BUILD="$2" sh build/build-lib.sh
