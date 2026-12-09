#!/bin/sh
# platform: host-agnostic -- builds with clang22 and the pinned SDK on any host (build/build-lib.sh)
#   usage: sh tests/fixtures/release-spaced.fixture.sh SRC OUT -- run from SRC by shipyard's fixture_path release-spaced
#          (after build/lib.sh's recaulk_fixture_env); "OUT/build dir" becomes the release build directory
#          build/build-lib.sh makes, built from SRC reached through a symbolic link and with the pinned SDK reached
#          through a path holding a space, for tests/spaced-paths.sh to compare with the release-build fixture;
#          OUT/build-roots.txt names the checkout as the build was handed it (the link) and as it is (SRC, physical)
# inputs: src/** build/** sdk-metadata/** vendor/** components/** INGREDIENTS.md Makefile
# inputs: $SHIPYARD_SCRIPTS/** $SHIPYARD_COMPONENTS/**
# spec: tests/fixtures/release-build.fixture.sh header -- the same inputs as release-build, keyed the same way: this
#       is that build from other paths
set -eu
src="$(cd "$1" && pwd)"
t="$(mktemp -d "${TMPDIR:-/tmp}/release-spaced.XXXXXX")"
trap 'rm -rf "${t:?}"' EXIT
# spec: tests/release-build-seed.sh "fixture-ignores-overrides" -- the SDK is asked for and the build run as
#       release-build's are, through build/fixture-exec.sh, so no caller variable changes what is published; the SDK
#       link lives only for the build, outside OUT, so the fixture holds no path to this host's SDK cache
sdk="$(sh "$src/build/fixture-exec.sh" "$src" sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
# spec: build/lib.sh recaulk_repro_flags -- the objc archive's debug info names each SDK header by the SDK
#       directory's own name (MacOSX10.9.sdk), not its path, so the link keeps that name: only the space in "sdk dir"
#       differs from release-build, and the two stages can be compared byte for byte
mkdir -p "$t/sdk dir"
ln -s "$sdk" "$t/sdk dir/$(basename "$sdk")"
# spec: build/lib.sh MAVERICKS_ROOT -- a checkout reached through a symbolic link (macOS's /tmp is one) builds the
#       stage a physical path gives: the link is handed to build-lib.sh as MAVERICKS_ROOT, the last assignment env(1)
#       sees, so lib.sh's own canonicalisation is what is tested, and tests/spaced-paths.sh greps the stage for both
ln -s "$src" "$t/src link"
printf '%s\n' "$t/src link" "$(cd "$src" && pwd -P)" > "$2/build-roots.txt"
sh "$src/build/fixture-exec.sh" "$src" MAVERICKS_ROOT="$t/src link" SDK="$t/sdk dir/$(basename "$sdk")" \
  RECAULK_BUILD="$2/build dir" sh "$t/src link/build/build-lib.sh"
