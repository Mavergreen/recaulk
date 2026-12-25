#!/bin/sh
# platform: host-agnostic
# spec: build/build-tree.sh -- the helpers the library build needs, free of shipyard and clang22, so `make` runs on a bare
#       10.9 with the system's command-line tools; build/lib.sh sources this and adds the release's
: "${MAVERICKS_ROOT:=$(cd "$(dirname "${BASH_SOURCE:-$0}")/.." 2>/dev/null && pwd || pwd)}"
export MAVERICKS_ROOT

macports_pin() {
  _mp_value="$(sed -n "s/^$1=//p" "$MAVERICKS_ROOT/components/macports-legacy-support/version")"
  [ -n "$_mp_value" ] || { echo "macports_pin: no $1 in components/macports-legacy-support/version" >&2; exit 1; }
  printf '%s\n' "$_mp_value"
}

macports_version() {
  _mp_ref="$(macports_pin REF)" || exit 1
  printf '%s\n' "${_mp_ref#v}"
}

# spec: tests/makefile-inputs.sh -- recaulk_holds_checkout DIR: DIR is the checkout or a directory holding it (/
#       holds everything), so emptying or removing it would delete the checkout; a DIR that is not a directory holds
#       nothing, and one this cannot resolve counts as holding it
recaulk_holds_checkout() {
  [ -d "$1" ] || return 1
  _hc_d="$(cd "$1" && pwd -P)" || return 0
  _hc_r="$(cd "$MAVERICKS_ROOT" && pwd -P)" || return 0
  case "$_hc_r/" in "${_hc_d%/}"/*) return 0 ;; esac
  return 1
}

# platform: the SDK path may hold a space, so it goes to clang as one argument, never through a flags string;
#           an empty SDK is the system's own headers and libraries, so no -isysroot
recaulk_cc() {
  if [ -n "${SDK:-}" ]; then
    "$CC" $TARGET_FLAGS -isysroot "$SDK" "$@"
  else
    "$CC" $TARGET_FLAGS "$@"
  fi
}

# spec: src/dlsym/system_dlsym_default.c -- recaulk_resolve_cc OBJECT [RENAME-MAPS] compiles src/forward/resolve.c, the
#       trampolines' resolver: build/gen-trampolines.sh's for the dylib, and build/build-tree.sh's for librecaulk.a
#       through build/cc-rename.sh with RENAME-MAPS, so the two objects differ only by the rename
recaulk_resolve_cc() {
  _rc_maps="${2:-}"
  set -- -Os -fPIC -Wall -c "$MAVERICKS_ROOT/src/forward/resolve.c" -o "$1"
  [ -z "${SDK:-}" ] || set -- -isysroot "$SDK" "$@"
  if [ -n "$_rc_maps" ]; then
    RECAULK_RENAME_MAPS="$_rc_maps" sh "$MAVERICKS_ROOT/build/cc-rename.sh" "$CC" $TARGET_FLAGS "$@"
  else
    "$CC" $TARGET_FLAGS "$@"
  fi
}

# platform: make hands CC, CFLAGS and the like to sh, which splits them into words, so a path in one (the
#           checkout's or the build tree's, which may hold a space) goes in as one shell word: this prints
#           its argument single-quoted for sh
recaulk_shq() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# platform: LINK_FLAGS, REPRO_FLAGS and the like are sh words, as make's are, so a path in one (which may hold a
#           space) is quoted there; recaulk_with WORDS CMD ARGS... runs CMD ARGS... followed by WORDS' words
recaulk_with() {
  _rw_words="$1"; shift
  eval "set -- \"\$@\" $_rw_words"
  "$@"
}

recaulk_archive() {
  _ra_out="$1"; shift
  rm -f "$_ra_out"
  "$AR" $ARFLAGS "$_ra_out" "$@"
}

# spec: README.md "How to use" -- recaulk_hide_internal ARCHIVE makes every ___recaulk_ name ARCHIVE defines a private
#       external: it still binds across the members one link loads, but leaves no consumer's dylib or program as an
#       export (tests/internal-names-hidden.sh). NMEDIT is cctools' nmedit, which edits an archive in place;
#       ZERO_AR_DATE keeps its member dates zero, as llvm-ar --format=darwin writes them; a common ___recaulk_ name
#       is left to cc-rename.sh, which writes it private, as nmedit cannot
recaulk_hide_internal() {
  _hi_a="$1"
  _hi_l="$_hi_a.internal-names"
  # platform: nm heads each member's symbols with the archive's path, and one holding a space would pass NF >= 3,
  #           so it reads the archive from the archive's own directory
  (cd "$(dirname "$_hi_a")" && "$NM" -gU "$(basename "$_hi_a")") \
    | awk 'NF >= 3 && $(NF - 1) != "C" && $NF ~ /^___recaulk_/ { print $NF }' | LC_ALL=C sort -u > "$_hi_l"
  if [ -s "$_hi_l" ]; then
    ZERO_AR_DATE=1 "$NMEDIT" -p -R "$_hi_l" "$_hi_a" \
      || { echo "recaulk_hide_internal: $NMEDIT could not hide $_hi_a's ___recaulk_ names" >&2; rm -f "$_hi_l"; exit 1; }
  fi
  rm -f "$_hi_l"
  _hi_left="$( (cd "$(dirname "$_hi_a")" && "$NM" -m "$(basename "$_hi_a")") \
    | awk '/ external ___recaulk_/ && !/private external/ && !/non-external/ && !/\(undefined\)/ { print $NF }' \
    | LC_ALL=C sort -u | tr '\n' ' ')"
  [ -z "$_hi_left" ] || { echo "recaulk_hide_internal: $_hi_a still exports $_hi_left" >&2; exit 1; }
}
