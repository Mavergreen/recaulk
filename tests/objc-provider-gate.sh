#!/bin/sh
# platform: macOS-only -- its runtime half runs the macro_archive program on 10.9 (RECAULK_TEST_PHASE); the rest
#   materializes a view and compiles with clang22 against the pinned 10.9 SDK
# spec: README.md "Objective-C methods" -- a declaration librecaulk-objc.a provides is unavailable to a compile that has
#       not opted its group in (RECAULK_OBJC_PROVIDER_<group> or RECAULK_OBJC_PROVIDERS); an opted-in header
#       references the group's root, so a link without the archive fails, and a link with it defines the root.
#       RECAULK_SDK_METADATA names another sdk-metadata directory (the pre-gate data, to see this test fail).
set -eu
cd "$(dirname "$0")/.."
# platform: the run half (RECAULK_TEST_PHASE=run, the CI guest) has no shipyard and needs none; only compiling does
[ "${RECAULK_TEST_PHASE:-}" = run ] || . build/msc.sh
. tests/helpers/built.sh
A="$T/lib/librecaulk-objc.a"
fail=0
bad() { echo "FAIL: $*"; fail=1; }
if compiling; then
  [ -f "$A" ] || { echo "FAIL: the stage has no lib/librecaulk-objc.a"; exit 1; }
  META="${RECAULK_SDK_METADATA:-$PWD/sdk-metadata}"
  SC="$(command -v shipyard-cmake || echo /usr/local/mavergreen/bin/shipyard-cmake)"
  for c in /usr/local/mavergreen/clang22/bin/clang /usr/local/mavergreen/clang22-cross/bin/clang; do
    [ -x "$c" ] && CLANG22=$c && break
  done
  [ -n "${CLANG22:-}" ] || { echo "FAIL: no installed clang22"; exit 1; }
  NM="$(dirname "$CLANG22")/llvm-nm"
  d="$(mktemp -d "${TMPDIR:-/tmp}/objc-provider-gate.XXXXXX")"
  trap 'rm -rf "$d"' EXIT
  sel=$(python3 -c 'import json, sys; print(";".join(json.load(open(sys.argv[1] + "/profiles.json"))["profiles"]["swift-appkit"]["recipes"]))' "$META")
  ov=$("$SC" -DMODULES="$(dirname "$SHIPYARD_SCRIPTS")" -DSDK="$SDK" -DRECIPES="$META/recipes.json" -DIDS="$sel" \
         -DOUT="$d/view" -P tests/fixtures/sdk-metadata-materialize.cmake 2>&1) \
    || { echo "FAIL: the swift-appkit profile does not materialize: $ov"; exit 1; }
  ov=$(printf '%s\n' "$ov" | tail -1)
  SRC=tests/c/objc_provider_gate.m
  # platform: the SDK path may hold a space, so it reaches clang as one argument
  cc() { "$CLANG22" --no-default-config -arch x86_64 -mmacosx-version-min=10.9 -fno-objc-arc -fblocks -Wall -Werror \
           -isysroot "$SDK" -ivfsoverlay "$ov" "$@"; }
  COLOR_MSG='Recaulk provides this on 10.9 in librecaulk-objc.a: define RECAULK_OBJC_PROVIDER_color and link librecaulk-objc.a with -Wl,-u,___recaulk_objc_activate_color'
  VC_MSG='Recaulk provides this on 10.9 in librecaulk-objc.a: define RECAULK_OBJC_PROVIDER_viewcontroller and link librecaulk-objc.a with -Wl,-u,___recaulk_objc_activate_viewcontroller'
  MENU_MSG='Recaulk provides this on 10.9 in librecaulk-objc.a: define RECAULK_OBJC_PROVIDER_view_menu and link librecaulk-objc.a with -Wl,-u,___recaulk_objc_activate_view_menu'
  MAIN_MSG='Recaulk provides this on 10.9 in librecaulk-objc.a: define RECAULK_OBJC_PROVIDER_main and link librecaulk-objc.a with -Wl,-u,___recaulk_objc_activate'
  TIMER_MSG='Recaulk provides this on 10.9 in librecaulk-objc.a: define RECAULK_OBJC_PROVIDER_timer and link librecaulk-objc.a with -Wl,-u,___recaulk_objc_activate_timer'
  # platform: lld names the undefined root with one leading underscore less than ld64 does (the Mach-O name is the C
  #   name with one more), so the check matches the tail both print
  # platform: a defined root shows in nm as T (or t); the unmangled name has the Mach-O underscore
  defined() { "$NM" "$1" | grep -Eq " [Tt] $2\$"; }
  referenced() { "$NM" "$1" | grep -Eq " [Uu] $2\$"; }

  echo "== no_macro_call"
  if cc -x objective-c -c -DCASE_color "$SRC" -o "$d/n.o" 2>"$d/n.err"; then bad "no_macro_call: a provided call compiled with no opt-in"
  else grep -qF "$COLOR_MSG" "$d/n.err" || { bad "no_macro_call: stderr lacks the color message"; head -6 "$d/n.err"; }; fi

  echo "== include_only"
  cc -x objective-c -DCASE_include_only "$SRC" -framework AppKit -o "$d/inc" 2>"$d/e" || { bad "include_only: $(head -4 "$d/e")"; }

  echo "== two_headers"
  cc -x objective-c -c -DCASE_two_headers -DRECAULK_OBJC_PROVIDERS "$SRC" -o "$d/two.o" 2>"$d/e" \
    || { bad "two_headers: does not compile cleanly under -Wall -Werror"; head -6 "$d/e"; }

  echo "== macro_no_archive"
  if cc -x objective-c -DCASE_color -DRECAULK_OBJC_PROVIDER_color "$SRC" -framework AppKit -o "$d/na" 2>"$d/e"; then
    bad "macro_no_archive: linked without the archive"
  else grep -q 'undefined.*__recaulk_objc_activate_color' "$d/e" || { bad "macro_no_archive: no undefined root named"; head -6 "$d/e"; }; fi

  echo "== macro_archive"
  cc -x objective-c -DCASE_color -DRECAULK_OBJC_PROVIDER_color "$SRC" -x none "$A" -framework AppKit -o "$d/ma" 2>"$d/e" \
    && defined "$d/ma" ___recaulk_objc_activate_color || { bad "macro_archive: does not link with the color root defined"; head -6 "$d/e"; }

  echo "== per_group"
  if cc -x objective-c -c -DCASE_timer -DRECAULK_OBJC_PROVIDER_color "$SRC" -o "$d/t.o" 2>"$d/e"; then
    bad "per_group: a timer call compiled with only the color group opted in"
  else grep -qF "$TIMER_MSG" "$d/e" || { bad "per_group: stderr lacks the timer message"; head -6 "$d/e"; }; fi
  cc -x objective-c -c -DCASE_color -DRECAULK_OBJC_PROVIDER_color "$SRC" -o "$d/pg.o" 2>"$d/e" || bad "per_group: color-only unit does not compile"
  referenced "$d/pg.o" ___recaulk_objc_activate_color || bad "per_group: the color-only object lacks the color root"
  if "$NM" "$d/pg.o" | grep -q 'recaulk_objc_activate_timer'; then bad "per_group: the color-only object references the timer root"; fi

  echo "== modules"
  if cc -x objective-c -fmodules -Wno-deprecated-module-dot-map -fmodules-cache-path="$d/mc" -DCASE_color -DRECAULK_OBJC_PROVIDER_color "$SRC" \
       -framework AppKit -o "$d/mod" 2>"$d/e"; then bad "modules: -fmodules linked without the archive"
  else grep -q 'undefined.*__recaulk_objc_activate_color' "$d/e" || { bad "modules: no undefined root named"; head -6 "$d/e"; }; fi

  echo "== lto"
  cc -x objective-c -flto -DCASE_color -DRECAULK_OBJC_PROVIDER_color "$SRC" -x none "$A" -framework AppKit -o "$d/lto" 2>"$d/e" \
    && defined "$d/lto" ___recaulk_objc_activate_color || { bad "lto: -flto drops the color root"; head -6 "$d/e"; }

  echo "== objcxx"
  cc -x objective-c++ -DCASE_color -DRECAULK_OBJC_PROVIDER_color "$SRC" -x none "$A" -framework AppKit -o "$d/xx" 2>"$d/e" \
    && defined "$d/xx" ___recaulk_objc_activate_color || { bad "objcxx: the C++ unit does not link with the unmangled root"; head -6 "$d/e"; }

  echo "== swift_macro"
  cc -x objective-c -c -D__swift__=60000 -DCASE_color -DRECAULK_OBJC_PROVIDERS "$SRC" -o "$d/sw.o" 2>"$d/e" \
    || { bad "swift_macro: does not compile"; head -6 "$d/e"; }
  "$NM" "$d/sw.o" >"$d/sw.nm" && [ -s "$d/sw.nm" ] || bad "swift_macro: nm fails or lists nothing"
  if grep -q 'recaulk_objc_activate' "$d/sw.nm"; then bad "swift_macro: the object references a root"; fi
  # platform: the positive control -- the same unit without __swift__ does reference the root, so the check above can fail
  cc -x objective-c -c -DCASE_color -DRECAULK_OBJC_PROVIDERS "$SRC" -o "$d/sw-ctl.o" 2>"$d/e" \
    || { bad "swift_macro: the control does not compile"; head -6 "$d/e"; }
  referenced "$d/sw-ctl.o" ___recaulk_objc_activate_color || bad "swift_macro: without __swift__ the object lacks the color root"

  echo "== unguarded_availability"
  if cc -x objective-c -c -Werror=unguarded-availability -DCASE_unguarded "$SRC" -o "$d/ug.o" 2>"$d/e"; then
    bad "unguarded_availability: an unguarded secondaryLabelColor compiled"
  else grep -q "secondaryLabelColor.*Wunguarded-availability" "$d/e" || { bad "unguarded_availability: failed for another reason"; head -6 "$d/e"; }; fi

  # spec: README.md "Objective-C methods" -- swift's AppKit asks: a send of each new provided member is gated in its
  #       own group, and opting that group in compiles it; an override needs no opt-in, its super send included
  for g in viewcontroller:viewcontroller:VC_MSG view_menu:view_menu:MENU_MSG line_break:main:MAIN_MSG; do
    case=${g%%:*} rest=${g#*:}
    grp=${rest%%:*}
    eval "msg=\$${rest#*:}"
    echo "== ${case}_gate"
    if cc -x objective-c -c -DCASE_$case "$SRC" -o "$d/$case.o" 2>"$d/e"; then bad "${case}_gate: compiled with no opt-in"
    else grep -qF "$msg" "$d/e" || { bad "${case}_gate: stderr lacks the $grp message"; head -6 "$d/e"; }; fi
    cc -x objective-c -c -DCASE_$case -DRECAULK_OBJC_PROVIDER_$grp "$SRC" -o "$d/$case-in.o" 2>"$d/e" \
      || bad "${case}_gate: does not compile with RECAULK_OBJC_PROVIDER_$grp: $(head -4 "$d/e")"
  done
  echo "== override_only"
  cc -x objective-c -c -DCASE_override_only "$SRC" -o "$d/oo.o" 2>"$d/e" || bad "override_only: $(head -4 "$d/e")"

  # platform: the runtime half's program, on the 10.9 stage
  cc -x objective-c -DCASE_runtime -DRECAULK_OBJC_PROVIDER_color "$SRC" -x none "$A" -framework AppKit -o "$(tbin color-label)" 2>"$d/e" \
    || { bad "runtime: does not link"; head -6 "$d/e"; }
  [ "$fail" -eq 0 ] || exit 1
fi
runtime_half
out="$("$(tbin color-label)")" || { echo "FAIL: runtime: $out"; exit 1; }
[ "$out" = "labelColor equals controlTextColor" ] || { echo "FAIL: runtime: $out"; exit 1; }
echo "objc-provider-gate OK"
