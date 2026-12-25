#!/bin/sh
# platform: host-agnostic
#   usage: make [VARIABLE=value...]   The Makefile runs this with its variables in the environment.
#          make clean                 runs it with --clean, OUT and WORK in the environment: removes WORK, and from
#                                     OUT only what a build writes there (out_paths)
#          Builds Recaulk's library tree into OUT, its intermediate files in WORK/<arch>, with CC, SDK (empty: the
#          system's), AR and ARFLAGS, NM, NMEDIT, LIPO, TARGET_FLAGS, LINK_FLAGS, MP_MAKEFLAGS, REPRO_FLAGS,
#          OBJC_BRIDGE_FLAGS and INSTALL_NAME. Needs no shipyard; build/build-lib.sh runs it through make, for the
#          release, with clang22 and the pinned SDK.
set -eu
SELF="$(cd "$(dirname "$0")" && pwd)"
# platform: a make other than GNU make (pkgsrc's bmake, first on a PATH) cannot expand the Makefile's $(call ...), so
#           every variable arrives empty; say which make to run rather than which variable is unset
if [ "${1:-}" = --clean ]; then _bt_need="OUT WORK"; else _bt_need="CC AR ARFLAGS NM NMEDIT LIPO MAKE OUT WORK INSTALL_NAME"; fi
for _bt_v in $_bt_need; do
  eval "_bt_val=\${$_bt_v:-}"
  [ -n "$_bt_val" ] || { echo 'build-tree: make handed over empty variables: run GNU make (on 10.9, /usr/bin/make)' >&2; exit 1; }
done
. "$SELF/tree-lib.sh"
# spec: tests/makefile-inputs.sh -- refuse_holder DIR...: stops, before anything is removed, if a DIR holds the checkout
refuse_holder() {
  for _rh_d in "$@"; do
    ! recaulk_holds_checkout "$_rh_d" || { echo "build-tree: $_rh_d holds the checkout, which emptying it would delete" >&2; exit 1; }
  done
}
# spec: tests/makefile-inputs.sh -- MARK is the file make writes into OUT and WORK. refuse_unmarked DIR...: stops, before
#       anything is removed, if a DIR is not empty and lacks MARK, since make did not make it (OUT=/opt/pkg,
#       WORK=~/Desktop); an absent or empty DIR is make's to fill
MARK=.recaulk-tree
refuse_unmarked() {
  for _ru_d in "$@"; do
    [ -d "$_ru_d" ] && [ ! -f "$_ru_d/$MARK" ] && [ -n "$(ls -A "$_ru_d")" ] || continue
    echo "build-tree: $_ru_d is not empty and has no $MARK, so make did not make it: refusing to remove anything in it" >&2
    exit 1
  done
}
# spec: tests/makefile-inputs.sh -- refuse_nondir NAME=DIR...: stops if a DIR exists and is not a directory, which the
#       removals below would delete (a WORK) or fail on after removing other things
refuse_nondir() {
  for _rn_v in "$@"; do
    _rn_d="${_rn_v#*=}"
    { [ -e "$_rn_d" ] || [ -L "$_rn_d" ]; } && [ ! -d "$_rn_d" ] || continue
    echo "build-tree: $_rn_v exists and is not a directory: refusing to remove it" >&2
    exit 1
  done
}
# platform: physical PATH: PATH with its longest existing prefix resolved (pwd -P), so a symlink or /tmp and
#           /private/tmp cannot hide that two paths name one directory; the part that does not exist yet stays as given
physical() {
  _ph_p="$1"; _ph_s=""
  while [ ! -d "$_ph_p" ]; do
    _ph_s="/$(basename "$_ph_p")$_ph_s"
    _ph_p="$(dirname "$_ph_p")"
  done
  printf '%s%s\n' "$(cd "$_ph_p" && pwd -P)" "$_ph_s"
}
# spec: tests/makefile-inputs.sh -- refuse_overlap: stops if OUT is WORK or inside it, since every build empties WORK
#       and README "Building from a clone" says anything else in OUT stays; WORK inside OUT is allowed
refuse_overlap() {
  _ro_o="$(physical "$OUT")"; _ro_w="$(physical "$WORK")"
  case "${_ro_o%/}/" in "${_ro_w%/}"/*)
    echo "build-tree: OUT=$OUT is WORK=$WORK or inside it, and every build empties WORK: refusing" >&2
    exit 1 ;;
  esac
}
# spec: README.md "Building from a clone" -- out_paths: the paths a build writes in OUT, relative to it, which the
#       next build and make clean remove; nothing else in OUT is make's. The copy into OUT below holds to this list.
out_paths() {
  echo lib/librecaulk.a lib/librecaulk-libsystem.a lib/librecaulk-rest.a lib/librecaulk-objc.a lib/librecaulk-cxxabi-exports.a lib/libRecaulkSystem.dylib \
    lib/libRecaulkObjC.dylib lib/stand-in \
    lib/librecaulk-dlsym.a include/recaulk share/recaulk share/sdk-metadata bin/recaulk-config
}
# platform: rm_out_paths removes out_paths from OUT, then each directory they leave empty
rm_out_paths() {
  for _ro_p in $(out_paths); do
    rm -rf "${OUT:?}/$_ro_p"
  done
  for _ro_d in lib include share bin; do
    [ ! -d "$OUT/$_ro_d" ] || rmdir "$OUT/$_ro_d" 2>/dev/null || :
  done
}
if [ "${1:-}" = --clean ]; then
  refuse_nondir OUT="$OUT" WORK="$WORK"
  refuse_holder "$OUT" "$WORK"
  refuse_overlap
  refuse_unmarked "$OUT" "$WORK"
  rm -rf "${WORK:?}"
  if [ -d "$OUT" ]; then
    rm_out_paths
    rm -f "${OUT:?}/$MARK"
    rmdir "$OUT" 2>/dev/null || :
  fi
  exit 0
fi
: "${ARCHS?}" "${SDK?}" "${TARGET_FLAGS?}" "${LINK_FLAGS?}" "${MP_MAKEFLAGS?}" "${REPRO_FLAGS?}" "${OBJC_BRIDGE_FLAGS?}"

# spec: https://github.com/Mavergreen/recaulk/issues/36 -- the pipeline is per arch, but only x86_64 is built so far
[ "$(printf '%s' $ARCHS)" = x86_64 ] || { echo 'ARCHS: only x86_64 is built so far (issue #36)' >&2; exit 1; }
[ -z "$SDK" ] || [ -f "$SDK/SDKSettings.plist" ] || { echo "SDK=$SDK is not an SDK (no SDKSettings.plist)" >&2; exit 1; }

# platform: OUT and WORK may be relative to the checkout, make's directory; an absolute one is kept as given, since
#           the release's REPRO_FLAGS name paths under it as written
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
case "$WORK" in /*) ;; *) WORK="$PWD/$WORK" ;; esac
refuse_nondir OUT="$OUT" WORK="$WORK"
refuse_holder "$OUT" "$WORK"
refuse_overlap
refuse_unmarked "$OUT" "$WORK"

# platform: make passes its command-line variables to a sub-make through MAKEFLAGS, which would hand MacPorts'
#           Makefile this build's OUT, ARFLAGS and the rest; and a contributor's include paths or deployment target
#           would change what clang compiles
unset MAKEFLAGS MFLAGS MAKELEVEL MAKEOVERRIDES
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH SDKROOT MACOSX_DEPLOYMENT_TARGET CCC_OVERRIDE_OPTIONS
RECAULK_TREE_BUILD=1
export CC SDK AR ARFLAGS NM NMEDIT LIPO REPRO_FLAGS OBJC_BRIDGE_FLAGS RECAULK_TREE_BUILD

# spec: tests/makefile-inputs.sh -- every build starts from an empty WORK, so no object of an earlier build (another CC, another
#       SDK) reaches an archive; OUT loses only what this build writes there. Each gets MARK, so the next build and
#       make clean know them as make's.
rm -rf "${WORK:?}"
mkdir -p "$WORK" "$OUT"
: > "$WORK/$MARK"
rm_out_paths
: > "$OUT/$MARK"
ROOT="$MAVERICKS_ROOT"
BASE_TARGET_FLAGS="$TARGET_FLAGS"
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

# spec: https://github.com/Mavergreen/recaulk/issues/36 -- build_arch ARCH builds one arch's tree in $WORK/ARCH, its installed layout in $WORK/ARCH/stage
build_arch() {
RECAULK_ARCH="$1"
W="$WORK/$RECAULK_ARCH"
T="$W/stage"
TARGET_FLAGS="$BASE_TARGET_FLAGS -arch $RECAULK_ARCH"
export RECAULK_ARCH TARGET_FLAGS
# platform: mpflags is shell words, for make and apsl-notices.sh, which hand it to sh; the SDK path in it is
#           single-quoted, since it may hold a space. MacPorts' Makefile adds -arch from its ARCHS.
mpflags="$BASE_TARGET_FLAGS"
[ -z "$SDK" ] || mpflags="$mpflags -isysroot $(recaulk_shq "$SDK")"

mkdir -p "$T/lib" "$T/include/recaulk"
# spec: README.md "Profiles" -- the recipes, and profiles.json when there is one, ship as they are; the release build
#       validates the staged copies (build/build-lib.sh)
mkdir -p "$T/share/sdk-metadata"
cp "$ROOT/sdk-metadata/recipes.json" "$T/share/sdk-metadata/recipes.json"
[ ! -f "$ROOT/sdk-metadata/profiles.json" ] || cp "$ROOT/sdk-metadata/profiles.json" "$T/share/sdk-metadata/profiles.json"
chmod 755 "$T/share/sdk-metadata"
chmod 644 "$T/share/sdk-metadata"/*.json
# spec: vendor/macports-legacy-support is the build's only MacPorts input; MacPorts' Makefile writes bin/ and lib/
#       into a fresh copy, never into vendor/
src="$W/macports-legacy-support-$(macports_version)"
rm -rf "${src:?}"
cp -R "$ROOT/vendor/macports-legacy-support" "$src"

# platform: MacPorts' Makefile names its make targets after BUILDDIR and BUILDLIBDIR, which no quoting keeps
#           whole, so each pass's objects and archive go to $W/mp/<pass> through a path relative to $src, free of
#           the space $W may hold
#           (mp_slib PASS CC-WORDS RENAME-MAPS [MAKE-ARGS...]; an empty RENAME-MAPS renames nothing)
mp_slib() {
  _mp_pass="$1"; _mp_cc="$2"; _mp_maps="$3"; shift 3
  rm -rf "${W:?}/mp/$_mp_pass"
  # spec: build/build-lib.sh -- MP_MAKEFLAGS is sh words, more arguments for MacPorts' Makefile (the release's archiver)
  eval "set -- \"\$@\" $MP_MAKEFLAGS"
  # platform: MacPorts' Makefile compiles and runs a probe program to choose TESTARCHS unless it is given
  RECAULK_RENAME_MAPS="$_mp_maps" "$MAKE" -C "$src" "$@" CC="$_mp_cc" ARCHS="$RECAULK_ARCH" \
    TESTARCHS="$RECAULK_ARCH" CFLAGS="$mpflags" LDFLAGS="$mpflags" \
    BUILDDIR="../mp/$_mp_pass/bin" BUILDLIBDIR="../mp/$_mp_pass/lib" slib 1>&2
}
# spec: README.md "Licences" -- pass 1 builds MacPorts' members as they are, to read their symbols; pass 2 builds
#       them again, renamed, with their notices
mp_slib pass1 "$(recaulk_shq "$CC")" ""
mp1="$W/mp/pass1/lib/libMacportsLegacySupport.a"
apsl="$(AR="$AR" CC="$CC" MP_CFLAGS="$mpflags" MP_ARCH="$RECAULK_ARCH" MP_ARCHIVE="$mp1" sh "$SELF/apsl-notices.sh" "$src" "$W/apsl")"

rm -rf "$W/mp-headers" "$src/_recaulk_mp_headers"
# platform: MacPorts' Makefile names make targets after DESTDIR, which no quoting keeps whole, so the headers
#           go to a directory relative to $src, free of the space its absolute path may hold, and then to $W
"$MAKE" -C "$src" PREFIX=/ DESTDIR=_recaulk_mp_headers TESTARCHS="$RECAULK_ARCH" install-headers 1>&2
mv "$src/_recaulk_mp_headers" "$W/mp-headers"
# spec: README.md requires the pinned MacPorts source to remain unmodified.
# platform: MacPorts headers adapt declarations to the target SDK; wrappers must follow them.
mp="$W/mp-headers/include/LegacySupport"
cp -R "$mp/." "$T/include/recaulk/"
# spec: build/macports-headers-excluded.txt -- MacPorts wrappers that do nothing here are not staged; a name MacPorts
#       does not install is an error
for h in $(grep -v '^#' "$SELF/macports-headers-excluded.txt" | awk 'NF { print $1 }'); do
  [ -f "$T/include/recaulk/$h" ] || { echo "build-tree: build/macports-headers-excluded.txt names $h, which MacPorts does not install" >&2; exit 1; }
  rm "$T/include/recaulk/$h"
  # platform: a directory left empty goes too, so no bundle-shaped directory (CarbonCore.framework) is installed
  _ex_d="$(dirname "$h")"
  while [ "$_ex_d" != . ] && [ -z "$(ls -A "$T/include/recaulk/$_ex_d")" ]; do
    rmdir "$T/include/recaulk/$_ex_d"
    _ex_d="$(dirname "$_ex_d")"
  done
done
rm -rf "$W/own-include"
cp -R "$ROOT/src/include" "$W/own-include"
for h in $(cd "$ROOT/src/include" && find . -type f | sed 's|^\./||'); do
  [ -f "$mp/$h" ] || continue
  mv "$T/include/recaulk/$h" "$T/include/recaulk/$(dirname "$h")/_recaulk_macports_$(basename "$h")"
  rm "$W/own-include/$h"
done
cp -R "$ROOT/src/include/." "$T/include/recaulk/"

sh "$SELF/member-link-options.sh" map "$SDK" > "$W/link-options.map"
rm -rf "${W:?}/link-options"
mkdir -p "$W/link-options"
# spec: README.md "How to use" -- own_cc SOURCE OBJECT RENAME-MAPS compiles one of Recaulk's own members; a
#       back-fill with link options (its $W/link-options header) includes them
own_cc() {
  _oc_h="$W/link-options/$(basename "$1" .c).h"
  [ "$(basename "$(dirname "$1")")" = backfills ] || _oc_h=/nonexistent
  set -- "$1" "$2" "$3" -Os -fPIC -Wall -Wno-deprecated-declarations -D__RECAULK_SOURCE__ \
    -I"$W/own-include" -I"$ROOT/src" -I"$src/include" -c "$1" -o "$2"
  _oc_maps="$3"; shift 3
  [ ! -s "$_oc_h" ] || set -- "$@" -include "$_oc_h"
  [ -z "$SDK" ] || set -- -isysroot "$SDK" "$@"
  RECAULK_RENAME_MAPS="$_oc_maps" sh "$SELF/cc-rename.sh" "$CC" $TARGET_FLAGS "$@"
}
for dir in backfills overrides; do
  rm -rf "${W:?}/$dir"
  mkdir -p "$W/$dir"
  rm -f "$W/librecaulk-$dir.a"
  for c in "$ROOT/src/$dir"/*.c; do
    o="$W/$dir/recaulk-$(basename "$c" .c).o"
    own_cc "$c" "$o" ""
    # spec: README.md "How to use" -- a member carries the frameworks and libraries it needs; measured from the
    #       compiled object, then compiled again with them
    [ "$dir" = backfills ] || continue
    h="$W/link-options/$(basename "$c" .c).h"
    sh "$SELF/member-link-options.sh" header "$W/link-options.map" "$o" > "$h"
    [ ! -s "$h" ] || own_cc "$c" "$o" ""
  done
  recaulk_archive "$W/librecaulk-$dir.a" "$W/$dir"/recaulk-*.o
done
# spec: README.md "C++ exceptions" -- the pointer catch vtables, public, for libcxx22's
#       libc++abi.1.dylib to export; librecaulk.a keeps them hidden.
mkdir -p "$W/cxxabi-exports" "$T/lib"
recaulk_cc -Os -fPIC -Wall -DRECAULK_CXXABI_EXPORTS \
  -c "$ROOT/src/backfills/cxxabi_pointer_catch.c" -o "$W/cxxabi-exports/recaulk-cxxabi_pointer_catch.o"
recaulk_archive "$T/lib/librecaulk-cxxabi-exports.a" "$W/cxxabi-exports/recaulk-cxxabi_pointer_catch.o"

F="$W/forward"
rm -rf "$F"
mkdir -p "$F"
sh "$SELF/forward-set.sh" "$SDK" "$mp1" "$W/librecaulk-backfills.a" > "$F/symbols.txt"
# spec: build/macports-superseded.txt -- mp_members ARCHIVE DIR extracts MacPorts' ARCHIVE to DIR as mp-<member>,
#       less the members Recaulk's own replace
mp_members() {
  dups="$("$AR" -t "$1" | grep -v '^__\.SYMDEF' | LC_ALL=C sort | uniq -d | tr '\n' ' ')"
  [ -z "$dups" ] || { echo "build-tree: $1 has members sharing a name, which ar -x would overwrite: $dups" >&2; exit 1; }
  mkdir -p "$2"
  (cd "$2" && "$AR" -x "$1") || exit 1
  rm -f "$2"/__.SYMDEF*
  # spec: build/macports-superseded.txt -- members of Recaulk's own replace these; a name not in the archive is an error
  for m in $(grep -v '^#' "$SELF/macports-superseded.txt" | awk 'NF { print $1 }'); do
    [ -f "$2/$m" ] || { echo "build-tree: build/macports-superseded.txt names $m, which MacPorts' archive lacks" >&2; exit 1; }
    rm -f "$2/$m"
  done
  for m in "$2"/*.o; do
    mv "$m" "$2/mp-$(basename "$m")"
  done
}
mp_members "$mp1" "$F/mp"
# spec: build/rename-maps.sh -- the renames read from pass 1's members, named as the archives name them, so
#       build/image-local-shadows.txt's member names match; each pass-2 compile applies its object's map
M="$W/maps"
rm -rf "${M:?}"
sh "$SELF/rename-maps.sh" "$F/symbols.txt" "$M" "$F/mp"/mp-*.o "$W/backfills"/recaulk-*.o
# spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md section 2 "Recaulk's own lookups bypass the fallback" --
#       in librecaulk.a every member that calls dlsym calls ___recaulk_system_dlsym instead, so the dlsym override never
#       answers Recaulk's own RTLD_NEXT lookups; read from pass 1's objects, added to the static maps only, so
#       libRecaulkSystem.dylib is built as before
for o in "$F/mp"/mp-*.o "$W/backfills"/recaulk-*.o; do
  "$NM" -u "$o" | grep -qxF _dlsym || continue
  echo "_dlsym ___recaulk_system_dlsym" >> "$M/static/$(basename "$o" .o).map"
done
for v in dylib static; do
  # platform: MacPorts' Makefile names its objects <member>.o, so its maps drop the mp- prefix
  mkdir -p "$M/mp-$v"
  for m in "$M/$v"/mp-*.map; do
    [ -f "$m" ] || continue
    b="$(basename "$m")"
    cp "$m" "$M/mp-$v/${b#mp-}"
  done
  mp_slib "$v" "$(recaulk_shq sh) $(recaulk_shq "$SELF/cc-rename.sh") $(recaulk_shq "$CC")" "$M/mp-$v" \
    -f Makefile -f "$W/apsl/notices.mk"
  for stem in $apsl; do
    "$NM" "$W/mp/$v/bin/$stem.o" | grep -q ' s _recaulk_apsl_notice$' \
      || { echo "build-tree: MacPorts' $stem.o ($v) was built without its APSL notice; did its Makefile's object path change?" >&2; exit 1; }
  done
  mp_members "$W/mp/$v/lib/libMacportsLegacySupport.a" "$F/mp-$v"
  mkdir -p "$F/bf-$v"
  for c in "$ROOT/src/backfills"/*.c; do
    own_cc "$c" "$F/bf-$v/recaulk-$(basename "$c" .c).o" "$M/$v"
  done
done
sh "$SELF/gen-trampolines.sh" "$F/symbols.txt" "$F"
# spec: src/dlsym/system_dlsym_default.c -- the weak ___recaulk_system_dlsym, librecaulk.a's only member left calling
#       _dlsym, so it is compiled with no map
rm -rf "${W:?}/dlsym"
mkdir -p "$W/dlsym"
own_cc "$ROOT/src/dlsym/system_dlsym_default.c" "$W/dlsym/recaulk-system_dlsym_default.o" ""
# spec: src/dlsym/dlsym.c -- the dlsym override and the strong ___recaulk_system_dlsym, librecaulk-dlsym.a's: compiled
#       with no map, outside rename-maps.sh and the _dlsym rename above, which would rename its own definition
own_cc "$ROOT/src/dlsym/dlsym.c" "$W/dlsym/recaulk-dlsym.o" ""
# spec: tests/parity.sh -- libRecaulkSystem.dylib keeps exporting MacPorts' private names, as libSystemWrapper.dylib does
recaulk_archive "$W/librecaulk-dylib.a" "$F/mp-dylib"/mp-*.o "$F/bf-dylib"/recaulk-*.o "$F"/fwd-*.o
# spec: build/image-local-backfills.txt -- in librecaulk.a those back-fills' trampolines are hidden, as the fixes they
#       need are; gen-trampolines.sh numbered fwd-<i> by the non-empty lines of symbols.txt
grep -v '^#' "$SELF/image-local-backfills.txt" | awk 'NF { print $1 }' > "$W/image-local-backfills"
rm -rf "$F/static"
mkdir -p "$F/static"
# spec: src/dlsym/system_dlsym_default.c -- librecaulk.a's trampolines resolve through ___recaulk_system_dlsym, so its
#       fwd-resolve.o is build/tree-lib.sh recaulk_resolve_cc's compile of resolve.c, renamed; the dylib keeps
#       build/gen-trampolines.sh's, the same compile unrenamed
rm -rf "${M:?}/fwd-static"
mkdir -p "$M/fwd-static"
echo "_dlsym ___recaulk_system_dlsym" > "$M/fwd-static/fwd-resolve.map"
recaulk_resolve_cc "$F/static/fwd-resolve.o" "$M/fwd-static"
i=0
while IFS= read -r sym; do
  [ -n "$sym" ] || continue
  i=$((i + 1))
  if grep -qxF -- "$sym" "$W/image-local-backfills"; then
    awk -v s="$sym" '{ print } $1 == ".globl" && $2 == "\"" s "\"" { print "\t.private_extern\t\"" s "\"" }' \
      "$F/fwd-$i.s" > "$F/static/fwd-$i.s"
    grep -q '\.private_extern.*"'"$sym"'"$' "$F/static/fwd-$i.s" \
      || { echo "build-tree: fwd-$i.s does not define $sym as gen-trampolines.sh writes it" >&2; exit 1; }
    recaulk_cc -c "$F/static/fwd-$i.s" -o "$F/static/fwd-$i.o"
  else
    cp "$F/fwd-$i.o" "$F/static/"
  fi
done < "$F/symbols.txt"
while IFS= read -r sym; do
  grep -qxF -- "$sym" "$F/symbols.txt" \
    || { echo "build-tree: build/image-local-backfills.txt lists $sym, which the forwarding layer does not carry" >&2; exit 1; }
done < "$W/image-local-backfills"
recaulk_archive "$T/lib/librecaulk.a" "$F/mp-static"/mp-*.o "$F/bf-static"/recaulk-*.o "$F/static"/fwd-*.o \
  "$W/dlsym/recaulk-system_dlsym_default.o"
recaulk_hide_internal "$T/lib/librecaulk.a"

. "$SELF/duplicates.sh"
dups="$(duplicate_report "$W/librecaulk-dylib.a" "$W/librecaulk-overrides.a")"
[ -z "$dups" ] || {
  printf '%s\n' "$dups" >&2
  echo "build-tree: rule 2 (README): a symbol is defined twice, so libRecaulkSystem.dylib would not link" >&2
  exit 1
}

# spec: build/header-entries.txt -- the dylib keeps Recaulk's ___recaulk_ names private but these, which a program
#       built against Recaulk's headers references
grep -v '^#' "$ROOT/build/header-entries.txt" | awk 'NF' | LC_ALL=C sort > "$W/header-entries"
"$NM" -gU "$W/librecaulk-dylib.a" "$W/librecaulk-overrides.a" | awk '{ print $NF }' | grep '^___recaulk_' \
  | LC_ALL=C sort -u | LC_ALL=C comm -23 - "$W/header-entries" > "$W/unexported"
# spec: build/build-lib.sh -- LINK_FLAGS chooses the linker (the release's is clang22's ld64.lld); INSTALL_NAME stays
#       @rpath/libRecaulkSystem.dylib by default, so the pkg and the standalone archive ship the same dylib
recaulk_with "$LINK_FLAGS" recaulk_cc -dynamiclib -o "$T/lib/libRecaulkSystem.dylib" \
  -Wl,-reexport_library,/usr/lib/libSystem.B.dylib \
  -Wl,-force_load,"$W/librecaulk-dylib.a" -Wl,-force_load,"$W/librecaulk-overrides.a" \
  -Wl,-unexported_symbols_list,"$W/unexported" \
  -install_name "$INSTALL_NAME" \
  -compatibility_version 1.0.0 -current_version 1356.0.0 \
  -framework CoreFoundation -framework Security -framework CoreVideo \
  -framework CoreGraphics -framework CoreServices -lobjc -lc++abi

mkdir -p "$T/share/recaulk"
# spec: README.md "How to use" -- every global librecaulk.a defines, for a dylib's -Wl,-unexported_symbols_list
# platform: nm heads each member's symbols with the archive's path, and one holding a space would pass NF >= 3, so it
#           reads the archive from the archive's own directory
(cd "$T/lib" && "$NM" -gU librecaulk.a) | awk 'NF >= 3 { print $NF }' | LC_ALL=C sort -u > "$T/share/recaulk/unexported-symbols.txt"
# spec: README.md "How to use" -- the system exports a member shadows inside its image, for a consumer that
#       links a subset of the archive
cp "$SELF/image-local-shadows.txt" "$T/share/recaulk/image-local-shadows.txt"
# spec: README.md "Fixes to functions 10.9 has" -- every global librecaulk.a defines that 10.9 already exports, for a
#       product's check that no binary imports one from the system instead
. "$SELF/sdk-exports.sh"
sdk_exports "$SDK" > "$W/sdk-exports.txt"
{
  echo '# <member> <symbol>: librecaulk.a defines <symbol>, which 10.9 already exports'
  # platform: nm -A prefixes each line with the archive path as given, which may hold a space; from its own
  #           directory that prefix is librecaulk.a, so $1 is the archive and member
  (cd "$T/lib" && "$NM" -gU -m -A librecaulk.a) \
    | awk '$NF !~ /\.eh$/ { m = $1; sub(/^.*\.a:/, "", m); sub(/:$/, "", m); print m, $NF }' \
    | while read -r m s; do grep -qxF -- "$s" "$W/sdk-exports.txt" && echo "$m $s"; done | LC_ALL=C sort -u
} > "$T/share/recaulk/system-overrides.txt"
# spec: README.md "The libSystem pair" -- librecaulk-libsystem.a holds the members of librecaulk.a that define a name
#       10.9's libSystem exports, librecaulk-rest.a every other member, byte for byte and in librecaulk.a's order, so the
#       two hold exactly its members and none twice; libsystem-overrides.txt lists the names those members define
sdk_libsystem_exports "$SDK" > "$W/libsystem-exports.txt"
LP="$W/libsystem-pair"
rm -rf "$LP"
mkdir -p "$LP/members"
(cd "$T/lib" && "$NM" -gU -A librecaulk.a) \
  | awk 'NF >= 3 { m = $1; sub(/^.*\.a:/, "", m); sub(/:$/, "", m); print m, $NF }' \
  | awk 'NR == FNR { sys[$1] = 1; next } ($2 in sys) { print }' "$W/libsystem-exports.txt" - | LC_ALL=C sort -u > "$LP/overrides"
awk '{ print $2 }' "$LP/overrides" | LC_ALL=C sort -u > "$T/share/recaulk/libsystem-overrides.txt"
grep -qx '_pthread_get_stacksize_np' "$T/share/recaulk/libsystem-overrides.txt" \
  || { echo "build-tree: no librecaulk.a member overrides libSystem's pthread_get_stacksize_np, the reason the pair exists" >&2; exit 1; }
(cd "$T/lib" && "$AR" -t librecaulk.a) | grep -v '^__\.SYMDEF' > "$LP/order"
dups="$(LC_ALL=C sort "$LP/order" | uniq -d | tr '\n' ' ')"
[ -z "$dups" ] || { echo "build-tree: librecaulk.a has members sharing a name, which ar -x would overwrite: $dups" >&2; exit 1; }
(cd "$LP/members" && "$AR" -x "$T/lib/librecaulk.a") || exit 1
awk '{ print $1 }' "$LP/overrides" | LC_ALL=C sort -u > "$LP/libsystem-members"
awk 'NR == FNR { ls[$1] = 1; next } ($1 in ls) { print }' "$LP/libsystem-members" "$LP/order" > "$LP/libsystem-order"
awk 'NR == FNR { ls[$1] = 1; next } !($1 in ls) { print }' "$LP/libsystem-members" "$LP/order" > "$LP/rest-order"
rm -f "$T/lib/librecaulk-libsystem.a" "$T/lib/librecaulk-rest.a"
(cd "$LP/members" && xargs "$AR" $ARFLAGS "$T/lib/librecaulk-libsystem.a" < "$LP/libsystem-order") || exit 1
(cd "$LP/members" && xargs "$AR" $ARFLAGS "$T/lib/librecaulk-rest.a" < "$LP/rest-order") || exit 1
# spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md section 3 -- the names dlsym answers, by the framework
#       group of the member that defines each, for the dlsym override's opt-in groups
NM="$NM" AR="$AR" sh "$SELF/dlsym-backfills.sh" "$SELF/declarations.txt" "$SELF/image-local-backfills.txt" \
  "$T/share/recaulk/system-overrides.txt" "$W/link-options" "$T/lib/librecaulk.a" "$W/link-options.map" \
  > "$T/share/recaulk/dlsym-backfills.txt"
# spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md section 1 (revised 2026-12-09) -- librecaulk-dlsym.a:
#       the dlsym override and a member per group, its table generated from the list just published, so the two
#       cannot disagree; compiled as a consumer compiles (Recaulk's installed headers, without __RECAULK_SOURCE__), so
#       each address is the one a call through those headers reaches; its own archive, since any link with an
#       undefined _dlsym would take the override from librecaulk.a; hidden like every ___recaulk_ name
# spec: build/dlsym-groups.sh header -- a name a header defines static inline compiles to a local copy in the group's
#       object; those are found and the groups generated again with them referred to by name, and none may be left
#       (dlsym_groups INLINE)
# platform: the SDK's own headers can define a back-fill inline under some compilers: 10.9's clang (a plain build, make)
#           sees libkern/OSAtomic.h define OSAtomicIncrement32, OSAtomicDecrement32 and their Barrier forms inline,
#           which clang22 does not. Recaulk's own headers define none (os/log.h declares its functions).
dlsym_groups() {
  rm -rf "${W:?}/dlsym-groups"
  mkdir -p "$W/dlsym-groups"
  for g in $(sh "$SELF/dlsym-groups.sh" "$T/share/recaulk/dlsym-backfills.txt" "$SELF/declarations.txt" "$W/dlsym-groups" "$1"); do
    recaulk_cc -Os -fPIC -Wall -Wno-deprecated-declarations -isystem "$T/include/recaulk" \
      -c "$W/dlsym-groups/dlsym_$g.c" -o "$W/dlsym-groups/dlsym-$g.o"
  done
  "$NM" -m "$W/dlsym-groups"/dlsym-*.o | awk '/\(__TEXT,__text\) non-external _/ { s = $NF; sub(/^_/, "", s); print s }' \
    | LC_ALL=C sort -u > "$W/dlsym-groups.local"
  awk '$0 !~ /^#/ { print $2 }' "$T/share/recaulk/dlsym-backfills.txt" | LC_ALL=C sort | LC_ALL=C comm -12 - "$W/dlsym-groups.local"
}
dlsym_groups /dev/null > "$W/dlsym-inline-names"
if [ -s "$W/dlsym-inline-names" ]; then
  left="$(dlsym_groups "$W/dlsym-inline-names" | tr '\n' ' ')"
  [ -z "$left" ] || { echo "build-tree: dlsym group tables still hold header copies of: $left" >&2; exit 1; }
fi
recaulk_archive "$T/lib/librecaulk-dlsym.a" "$W/dlsym/recaulk-dlsym.o" "$W/dlsym-groups"/dlsym-*.o
recaulk_hide_internal "$T/lib/librecaulk-dlsym.a"
{
  printf '# artifact\tmember\tlicence\tcovered-files\tcopyright\tsource-urls\tnotice\n'
  for a in librecaulk.a libRecaulkSystem.dylib; do
    sed "s/^/$a$(printf '\t')/" "$W/apsl/rows.tsv"
  done
} > "$T/share/recaulk/notices.tsv"

sh "$SELF/build-objc-tree.sh" "$T" "$W/objc-companion" "$RECAULK_ARCH" shipping 1>&2

# spec: README.md "Stand-in classes" -- libRecaulkAppKit.dylib (lib/stand-in/) from build/standins.txt: each class a
#       shim under its own name, which re-parents itself onto the AppKit class it stands in for where AppKit has it,
#       or installs a stand-in; an app's subclasses bind each shim two-level and load this dylib strongly
SW="$W/standins"
LIB=libRecaulkAppKit.dylib
rm -rf "${SW:?}"
mkdir -p "$SW/objects" "$T/lib/stand-in"
"$CC" --version > "$SW/compiler.txt"
printf 'SDK=%s\n' "$SDK" > "$SW/sdk.txt"
: > "$SW/source-inputs"
grep -v '^#' "$ROOT/build/standins.txt" | awk 'NF' | while read -r mine _; do
  [ -f "$ROOT/src/standins/$mine.m" ] || { echo "build-tree: build/standins.txt names $mine, with no src/standins/$mine.m" >&2; exit 1; }
  # spec: tests/objc-archive-reproducible.sh -- the same REPRO_FLAGS as librecaulk-objc.a, for the same bytes anywhere
  recaulk_with "$REPRO_FLAGS" recaulk_cc -fobjc-arc -Os -g -fPIC -Wall -Werror -Wno-deprecated-declarations \
    -I"$ROOT/src/objc" -c "$ROOT/src/standins/$mine.m" -o "$SW/objects/$mine.o"
  echo "src/standins/$mine.m" >> "$SW/source-inputs"
done
[ $? -eq 0 ] || exit 1
# spec: README.md "Stand-in classes" -- an app finds it by @rpath in its own Frameworks. Drydock names each stand-in
#       method by its implementation's local symbol, so nothing here strips them.
recaulk_with "$LINK_FLAGS" recaulk_cc -dynamiclib -fobjc-arc \
  -o "$T/lib/stand-in/$LIB" "$SW"/objects/*.o \
  -install_name "@rpath/$LIB" -compatibility_version 1.0.0 -current_version 1.0.0 \
  -framework AppKit -framework Foundation -lobjc
(cd "$ROOT" && sha256 $(cat "$SW/source-inputs") src/objc/accessibility-map.h build/standins.txt build/build-tree.sh) \
  > "$SW/source-inputs.txt" || exit 1
(cd "$T" && sha256 "lib/stand-in/$LIB") > "$SW/products.txt" || exit 1

# spec: README.md "libRecaulkObjC.dylib" -- the run-time form of librecaulk-objc.a: every activation root it holds
#       (the groups' and the legacy providers'; the accessibility bridge is a consumer's own call), so loading the
#       dylib activates every group, each adding only what its class lacks; the later frameworks' C and data names and
#       stand-in classes (src/objc-dylib), each stand-in exported also under the class it stands in for
#       (build/objc-dylib-aliases.txt); and libRecaulkSystem.dylib and libRecaulkAppKit.dylib re-exported, found
#       beside it, so one install name gives a rewritten binary all three
OW="$W/objc-dylib"
rm -rf "${OW:?}"
mkdir -p "$OW/objects"
for f in frameworks standins; do
  recaulk_with "$REPRO_FLAGS" recaulk_cc -fno-objc-arc -fblocks -Os -g -fPIC -Wall -Werror -Wno-deprecated-declarations \
    -c "$ROOT/src/objc-dylib/$f.m" -o "$OW/objects/$f.o"
done
(cd "$T/lib" && "$NM" -gU librecaulk-objc.a) | awk 'NF >= 3 && $NF ~ /^___recaulk_objc_activate/ { print "-Wl,-u," $NF }' \
  | LC_ALL=C sort -u > "$OW/roots"
[ -s "$OW/roots" ] || { echo "build-tree: librecaulk-objc.a has no activation roots for libRecaulkObjC.dylib" >&2; exit 1; }
grep -v '^#' "$ROOT/build/objc-dylib-aliases.txt" | awk 'NF' | while read -r mine theirs; do
  for k in CLASS METACLASS; do printf '%s\n' "-Wl,-alias,_OBJC_${k}_\$_$mine,_OBJC_${k}_\$_$theirs"; done
done > "$OW/aliases"
# spec: README.md "libRecaulkObjC.dylib" -- the dylib exports every activation root, so a gate's root reference binds
#       to it with -lRecaulkObjC alone and pulls no group's member into the program a second time: it links a copy of
#       librecaulk-objc.a's members whose ___recaulk_ names are hidden, as recaulk_hide_internal hides them, all but
#       the roots
recaulk_archive "$OW/librecaulk-objc-roots.a" "$W/objc-companion/objects"/*.o
(cd "$OW" && "$NM" -gU librecaulk-objc-roots.a) \
  | awk 'NF >= 3 && $NF ~ /^___recaulk_/ && $NF !~ /^___recaulk_objc_activate/ { print $NF }' | LC_ALL=C sort -u \
  > "$OW/internal-names"
ZERO_AR_DATE=1 "$NMEDIT" -p -R "$OW/internal-names" "$OW/librecaulk-objc-roots.a" \
  || { echo "build-tree: $NMEDIT could not hide the dylib archive's internal names" >&2; exit 1; }
# shellcheck disable=SC2046
recaulk_with "$LINK_FLAGS" recaulk_cc -dynamiclib -fno-objc-arc \
  -o "$T/lib/libRecaulkObjC.dylib" "$OW"/objects/*.o "$OW/librecaulk-objc-roots.a" $(cat "$OW/roots" "$OW/aliases") \
  -Wl,-u,_NSAccessibilityFrameInView \
  -Wl,-reexport_library,"$T/lib/libRecaulkSystem.dylib" -Wl,-reexport_library,"$T/lib/stand-in/$LIB" \
  -Wl,-rpath,@loader_path/. -Wl,-rpath,@loader_path/stand-in \
  -install_name @rpath/libRecaulkObjC.dylib -compatibility_version 1.0.0 -current_version 1.0.0 \
  -framework AppKit -framework Carbon -framework QuartzCore -framework Foundation -lobjc
}

for a in $ARCHS; do
  build_arch "$a"
done

# spec: https://github.com/Mavergreen/recaulk/issues/36 -- OUT is the arches' trees combined: each binary one file of every arch, the rest the first's
set -- $ARCHS
first="$WORK/$1/stage"
mkdir -p "$OUT/include" "$OUT/share"
cp -R "$first/include/recaulk" "$OUT/include/"
cp -R "$first/share/recaulk" "$first/share/sdk-metadata" "$OUT/share/"
(cd "$first" && find lib -type f) | while IFS= read -r f; do
  case " $(out_paths) " in *" $f "*|*" $(dirname "$f") "*) ;;
    *) echo "build-tree: the build wrote $f, which out_paths does not list, so make clean would leave it" >&2; exit 1 ;;
  esac
  mkdir -p "$OUT/$(dirname "$f")"
  if [ $# = 1 ]; then
    # platform: lipo -create wraps even one slice in a fat header, which would change the release's bytes and the
    #           objc manifest's archive digest, so one arch's file is copied as it is
    cp "$first/$f" "$OUT/$f"
  else
    _li=""
    for a in "$@"; do _li="$_li $(recaulk_shq "$WORK/$a/stage/$f")"; done
    eval "\"\$LIPO\" -create $_li -output \"\$OUT/\$f\""
  fi
done
[ $? -eq 0 ] || exit 1

# spec: README.md "How to use" -- bin/recaulk-config prints the flags for the tree it sits in, and share/recaulk/version
#       is its --version: unknown for every build, whether or not the checkout holds a VERSION (the release writes one
#       before it builds). The stage is the release-build fixture's, the build of its declared inputs alone
#       (build/fixture-honesty.sh), so it reads no undeclared file; package-pkg.sh and package-linux-tarball.sh stamp
#       the release's version into what ships (tests/makefile-inputs.sh)
mkdir -p "$OUT/bin"
cp "$SELF/recaulk-config.sh" "$OUT/bin/recaulk-config"
chmod 755 "$OUT/bin/recaulk-config"
printf '%s\n' unknown > "$OUT/share/recaulk/version"
chmod 644 "$OUT/share/recaulk/version"
