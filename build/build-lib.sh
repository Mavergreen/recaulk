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
# spec: README.md "Tests" -- with RECAULK_BUILD unset, the default build directory is the release-build fixture for
#       these inputs whenever the fixture cache holds one and the directory's .fixture-key is not that fixture's key
#       (missing included: a directory build-lib.sh built always rebuilds from empty, so a seed undoes nothing). Its
#       stage, work and build-tools.txt are replaced by writable copies of the fixture's, and .fixture-key, written
#       last, names the key; one that already does is kept as it is. RECAULK_BUILD set never seeds, and neither
#       does a shipyard without fixture_lookup: both build as before.
if [ -z "${RECAULK_BUILD:-}" ] \
    && _bl_fx="$(recaulk_fixture_env 2>/dev/null && command -v fixture_lookup >/dev/null && fixture_lookup release-build)"; then
  _bl_key="${_bl_fx##*/}"
  _bl_k12="$(printf '%s' "$_bl_key" | cut -c1-12)"
  if [ "$(cat "$B/.fixture-key" 2>/dev/null)" = "$_bl_key" ]; then
    echo "build-lib: already seeded from fixture $_bl_k12" >&2
    printf '%s\n' "$B"
    exit 0
  fi
  mkdir -p "$B"
  _bl_seed="$(mktemp -d "$B/.seed.XXXXXX")"
  trap 'chmod -R u+w "$_bl_seed" 2>/dev/null; rm -rf "$_bl_seed"' EXIT
  cp -pR "$_bl_fx/stage" "$_bl_fx/work" "$_bl_fx/build-tools.txt" "$_bl_seed/"
  chmod -R u+w "$_bl_seed"
  # spec: README.md "Tests" -- each entry is swapped by rename within $B, the old one moved aside first; until the
  #       key is written the directory is not a seed, so an interrupted swap is reseeded next time
  rm -f "$B/.fixture-key"
  mkdir "$_bl_seed/old"
  for _bl_e in stage work build-tools.txt; do
    if [ -e "$B/$_bl_e" ]; then mv "$B/$_bl_e" "$_bl_seed/old/"; fi
    mv "$_bl_seed/$_bl_e" "$B/$_bl_e"
  done
  printf '%s\n' "$_bl_key" > "$B/.fixture-key"
  chmod -R u+w "$_bl_seed"
  rm -rf "$_bl_seed"
  trap - EXIT
  echo "build-lib: seeded from fixture $_bl_k12" >&2
  printf '%s\n' "$B"
  exit 0
fi
if [ -z "${SDK:-}" ]; then
  SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
fi
recaulk_tools
# platform: the make on a Mac's PATH may be a wrapper (pkgsrc's bmake); the Makefile and MacPorts' need GNU make
if [ "$(uname -s)" = Darwin ]; then MAKE=/usr/bin/make; else MAKE=make; fi

# spec: build/build-tree.sh -- make refuses a non-empty OUT or WORK without its .recaulk-tree marker, and a build tree
#       from before the marker has neither; this build owns $B, so it empties both itself
rm -rf "${B:?}/stage" "${W:?}"
# spec: tests/release-build-seed.sh "rebuild-after-seed" -- a seeded directory this build rebuilds no longer holds
#       the fixture its .fixture-key names
rm -f "$B/.fixture-key"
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
