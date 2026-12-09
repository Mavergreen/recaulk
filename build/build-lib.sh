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
#       these inputs whenever the fixture cache holds one and the directory is not already that seed (its
#       .fixture-key names another key or none, or its stage is gone): a directory build-lib.sh built always
#       rebuilds from empty, so a seed undoes nothing. Its stage, work and build-tools.txt are replaced by writable
#       copies of the fixture's, and .fixture-key, written last, names the key. RECAULK_BUILD set never seeds, and
#       neither does a shipyard without fixture_lookup: both build as before.
# spec: tests/release-build-seed.sh "override-never-seeds" -- the fixture is the pinned build, so a caller's override
#       (build/lib.sh recaulk_build_overrides), which this build honours, means a build, and says so
_bl_over=
for _bl_v in $(recaulk_build_overrides); do
  eval "_bl_val=\${$_bl_v:-}"
  if [ -n "$_bl_val" ]; then _bl_over="$_bl_over $_bl_v"; fi
done
if [ -z "${RECAULK_BUILD:-}" ] && [ -n "$_bl_over" ]; then
  for _bl_v in $_bl_over; do echo "build-lib: not seeding: $_bl_v is set" >&2; done
elif [ -z "${RECAULK_BUILD:-}" ] \
    && _bl_fx="$(recaulk_fixture_env 2>/dev/null && command -v fixture_lookup >/dev/null && fixture_lookup release-build)"; then
  _bl_key="${_bl_fx##*/}"
  _bl_k12="$(printf '%s' "$_bl_key" | cut -c1-12)"
  mkdir -p "$B"
  # spec: tests/release-build-seed.sh "seed-lock" -- one seed at a time holds $B/.seed.lock, a symlink to its pid made
  #       in one step, so no lock is ever without a holder. A lock that names no pid, or a pid gone from this host, is
  #       broken only under the break mutex $B/.seed.lock.brk (stale after a minute, as shipyard's fixture lock's
  #       .tmp.brk): its holder reads the lock again, and only if it is still that dead lock moves it aside and
  #       removes it. A holder's exit is the only other removal, so a waiter killed while waiting leaves the lock
  #       alone; the state is read again once the lock is held.
  recaulk_seed_lock_dead() {
    case "$1" in
      ''|*[!0-9]*) return 0 ;;
      *) ! kill -0 "$1" 2>/dev/null ;;
    esac
  }
  _bl_lock="$B/.seed.lock"
  _bl_brk="$_bl_lock.brk"
  _bl_seed=
  _bl_waited=0
  # platform: ln -s onto an existing directory makes the link inside it and succeeds, so it runs only on no lock at all
  until [ ! -e "$_bl_lock" ] && [ ! -L "$_bl_lock" ] && ln -s "$$" "$_bl_lock" 2>/dev/null; do
    _bl_pid="$(readlink "$_bl_lock" 2>/dev/null)" || _bl_pid=
    if { [ -e "$_bl_lock" ] || [ -L "$_bl_lock" ]; } && recaulk_seed_lock_dead "$_bl_pid"; then
      if [ -d "$_bl_brk" ] && [ -n "$(find "$_bl_brk" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then
        rmdir "$_bl_brk" 2>/dev/null || :
      fi
      if mkdir "$_bl_brk" 2>/dev/null; then
        _bl_now="$(readlink "$_bl_lock" 2>/dev/null)" || _bl_now=
        if { [ -e "$_bl_lock" ] || [ -L "$_bl_lock" ]; } && [ "$_bl_now" = "$_bl_pid" ] \
            && recaulk_seed_lock_dead "$_bl_now" && mv "$_bl_lock" "$_bl_lock.dead.$$" 2>/dev/null; then
          rm -rf "$_bl_lock.dead.$$"
        fi
        rmdir "$_bl_brk"
        continue
      fi
    fi
    if [ "$_bl_waited" -ge 600 ]; then
      echo "build-lib: $_bl_lock is held by ${_bl_pid:-an unknown holder} after 600s; if no build-lib.sh is seeding $B, remove $_bl_lock (and $_bl_brk) and run it again" >&2
      exit 1
    fi
    sleep 1
    _bl_waited=$((_bl_waited + 1))
  done
  trap 'if [ -n "$_bl_seed" ]; then chmod -R u+w "$_bl_seed" 2>/dev/null; rm -rf "$_bl_seed"; fi
        if [ "$(readlink "$_bl_lock" 2>/dev/null)" = "$$" ]; then rm -f "$_bl_lock"; fi' EXIT
  if [ "$(cat "$B/.fixture-key" 2>/dev/null)" = "$_bl_key" ] && [ -d "$B/stage" ]; then
    echo "build-lib: already seeded from fixture $_bl_k12" >&2
    printf '%s\n' "$B"
    exit 0
  fi
  # spec: tests/release-build-seed.sh "seeds-fresh" -- a seed interrupted before it could clean up left its scratch
  for _bl_old in "$B"/.seed.*; do
    case "$_bl_old" in "$_bl_lock"|"$_bl_lock".*|"$B/.seed.*") ;; *) chmod -R u+w "$_bl_old" 2>/dev/null; rm -rf "$_bl_old" ;; esac
  done
  _bl_seed="$(mktemp -d "$B/.seed.XXXXXX")"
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
  LINK_FLAGS="-fuse-ld=lld --ld-path=$(recaulk_shq "$CL/bin/ld64.lld") -Xlinker -oso_prefix -Xlinker $(recaulk_shq "$W/")" \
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
