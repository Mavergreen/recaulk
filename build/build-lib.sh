#!/bin/sh
# platform: host-agnostic
# spec: build/build-tree.sh header -- the release build is a clone's make with clang22, the pinned SDK and the
#       release's flags, then its release-only steps: the recipes' validation, build-tools.txt and the objc receipt
set -eu
SELF="$(cd "$(dirname "$0")" && pwd)"
. "$SELF/lib.sh"

B="$(recaulk_build_dir)"
T="$B/stage/usr/local/mavergreen/recaulk"
W="$B/work"
if [ -z "${SDK:-}" ]; then
  SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
fi
recaulk_tools
# platform: the make on a Mac's PATH may be a wrapper (pkgsrc's bmake); the Makefile and MacPorts' need GNU make
if [ "$(uname -s)" = Darwin ]; then MAKE=/usr/bin/make; else MAKE=make; fi

# spec: build/build-tree.sh -- make refuses a non-empty OUT or WORK without its .recaulk-tree marker, and a build tree
#       from before the marker has neither; this build owns $B, so it empties both itself
rm -rf "${B:?}/stage" "${W:?}"
# spec: build/build-tree.sh header -- each value is one make argument; LINK_FLAGS, MP_MAKEFLAGS and REPRO_FLAGS
#       are sh words, so a path in one is single-quoted (ARX twice: MacPorts' Makefile hands it to sh again);
#       build-tree.sh builds x86_64 in $W/x86_64, whose objc and stand-in work directories the prefix maps name
# spec: tests/release-build-seed.sh "stage-names-no-build-dir" -- a Mach-O linked from objects built with -g keeps each
#       object's path in its debug map (OSO), and those are under $W; -oso_prefix makes them relative to it, so no
#       binary the stage carries names the build directory
"$MAKE" -C "$MAVERICKS_ROOT" OUT="$T" WORK="$W" CC="$CC" SDK="$SDK" AR="$AR" ARFLAGS="--format=darwin rcs" NM="$NM" \
  NMEDIT="$NMEDIT" LIPO="$LIPO" TARGET_FLAGS="$TARGET_FLAGS" \
  LINK_FLAGS="-fuse-ld=lld --ld-path=$(recaulk_shq "$CL/bin/ld64.lld") -Wl,-oso_prefix,$(recaulk_shq "$W/")" \
  MP_MAKEFLAGS="ARX=$(recaulk_shq "$(recaulk_shq "$AR")") BUILDSLIBFLAGS=--format=darwin\\ -qs" \
  REPRO_FLAGS="$(recaulk_repro_flags "$W/x86_64/objc-companion" "$W/x86_64/standins")" \
  OBJC_BRIDGE_FLAGS="-mllvm -enable-tail-merge=false -mllvm -sink-common-insts=false" 1>&2
# spec: build/build-tree.sh -- the marker is make's bookkeeping, not part of the installed tree, so the stage drops it
rm -f "$T/.recaulk-tree"

# spec: README.md "Profiles" -- the staged recipes, and profiles.json, pass shipyard-cmake's validation before they ship
rm -rf "$W/sdk-metadata-validated"
sh "$SELF/stage-sdk-metadata.sh" "$T/share/sdk-metadata" "$W/sdk-metadata-validated"

printf "build-make=%s\n" "$("$MAKE" --version | sed -n 1p)" > "$B/build-tools.txt"

# spec: tests/objc-source-receipt.sh -- every shipping stage carries the receipt of the prepared source
sh "$SELF/build-objc.sh" "$T" "$W/x86_64/objc-companion" --receipt 1>&2

printf '%s\n' "$B"
