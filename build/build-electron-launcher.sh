#!/bin/sh
# platform: host-agnostic -- clang22 and the pinned 10.9 SDK on any host
# spec: electron/launcher/README.md -- the launcher every converted app carries; nothing ships it yet
#   usage: sh build/build-electron-launcher.sh OUT
#          sh build/build-electron-launcher.sh --test-variant OUT
#          The second is for tests/electron-launcher-test.sh alone: its installed runtime and dialog program are
#          ./installed/runtime.dylib and ./dialog in the current directory, and it waits seconds, not minutes.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
usage() { echo "usage: sh build/build-electron-launcher.sh [--test-variant] OUT" >&2; exit 2; }
variant=
if [ "${1:-}" = --test-variant ]; then variant=1; shift; fi
[ $# -eq 1 ] || usage
case "$1" in -*|'') usage ;; esac
mkdir -p "$(dirname "$1")"
OUT="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
. "$ROOT/build/msc.sh"
env="$(sh "$SHIPYARD_SCRIPTS/cc-env.sh" --sh --arch x86_64 "$ROOT/components/clang22")"
eval "$env"
D="$(mktemp -d "${TMPDIR:-/tmp}/electron-launcher.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
cp "$ROOT/electron/launcher/launcher.c" "$D/"
set --
if [ -n "$variant" ]; then
  cp "$ROOT/electron/tests/launcher/launcher-test-settings.h" "$D/"
  set -- -DRECAULK_LAUNCHER_TEST
fi
# spec: tests/electron-launcher.sh -- the bytes depend on the source, clang22 and the SDK alone: relative names, no debug
#       information, and none of the caller's environment (CPATH, SDKROOT, CCC_OVERRIDE_OPTIONS and the like)
# platform: --no-default-config, or clang22's clang.cfg adds Recaulk's archives and the C++ runtime to the link
# spec: electron/launcher/README.md "What it states" -- SDK 10.11, since WebKit gives a program that states less its older, looser behaviour
# spec: electron/launcher/README.md "Signing" -- the header padding is where convert's signature command goes
cd "$D"
env -i PATH=/usr/bin:/bin "$CC" --no-default-config --target=x86_64-apple-macos10.9 -mmacosx-version-min=10.9 \
  -isysroot "$SDKROOT" -std=c99 -Os -g0 -Wall -Wextra -Werror -pedantic "$@" \
  -fuse-ld=lld "--ld-path=$(dirname "$CC")/ld64.lld" -Wl,-headerpad,0x400 -Wl,-dead_strip -Wl,-x -Wl,-platform_version,macos,10.9,10.11 \
  launcher.c -o launcher
cp launcher "$OUT"
