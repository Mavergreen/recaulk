#!/bin/sh
# platform: host-agnostic
#   usage: build-objc-tree.sh STAGE_PREFIX WORK_DIR ARCH ROLE
#          builds the separate Objective-C provider archive and stages lib/librecaulk-objc.a and
#          share/recaulk/objc-providers.json. CC, TARGET_FLAGS (selecting ARCH), SDK (empty: the system's),
#          AR, ARFLAGS, NM, LIPO, REPRO_FLAGS and OBJC_BRIDGE_FLAGS come from the environment: build-tree.sh's,
#          or build-objc.sh's, which adds the source receipt. ROLE is shipping or native-test-only.
set -eu
umask 022
SELF=$(CDPATH= cd -- "$(dirname "$0")" && pwd -P)
. "$SELF/tree-lib.sh"
ROOT=$MAVERICKS_ROOT
[ "$#" = 4 ] || { sed -n 3,7p "$0" >&2; exit 2; }
T=$1; W=$2; arch=$3; role=$4
case "$T:$W" in /*:/*) ;; *) echo 'build-objc-tree: absolute stage/work paths required' >&2; exit 2 ;; esac
: "${CC:?}" "${TARGET_FLAGS:?}" "${SDK?}" "${AR:?}" "${ARFLAGS:?}" "${NM:?}" "${NMEDIT:?}" "${LIPO:?}"
: "${REPRO_FLAGS=}" "${OBJC_BRIDGE_FLAGS=}"
RECAULK_TREE_BUILD=1
export CC TARGET_FLAGS SDK LIPO NM NMEDIT RECAULK_TREE_BUILD
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH SDKROOT MACOSX_DEPLOYMENT_TARGET CCC_OVERRIDE_OPTIONS
# platform: an empty SDK is the system's own headers on 10.9, which carry no SDKSettings.plist; the manifest
#           records the system's version file in its place
if [ -n "$SDK" ]; then settings="$SDK/SDKSettings.plist"; else settings=/System/Library/CoreServices/SystemVersion.plist; fi
mkdir -p "$W/objects" "$W/generated" "$T/lib" "$T/share/recaulk"
# spec: tests/objc-source-receipt.sh -- the compiler identity is --version's first line; the rest names InstalledDir
#       and the config file, which would put the install path into a relocatable archive
"$CC" --version | sed -n 1p > "$W/compiler.txt"
printf 'SDK=%s\n' "$SDK" > "$W/sdk.txt"
G="$SELF/objc-provider-manifest.sh"; D="$ROOT/src/objc/providers.json"
sh "$G" header "$D" "$W/generated/providers-generated.h"
# spec: tests/objc-archive-reproducible.sh -- the release's REPRO_FLAGS prefix maps make every checkout and work
#       directory build the same bytes, and name each source by the relative label source-inputs.txt records (the
#       receipt's labels)
# spec: tests/objc-source-receipt.sh -- -g keeps each member's line table, which the source receipt maps sends through
for f in workspace workspace-events workspace-recents voiceover reduce-motion control control-only window tablecolumn register register-common pin-self locale string register-foundation timer color graphics-context graphics-port image-view-factories screen-safe-area button-factories text-field-factories accessibility-frame view-menu viewcontroller status-item application-windows touch appearance reduce-transparency window-title window-toolbar-style window-drag window-tabbing opengl-layer color-system color-teal color-find color-content color-indigo color-hsb workspace-open application-delegate \
    accessibility-common accessibility-view accessibility-cell accessibility-bridge; do
  fold=
  # spec: tests/objc-accessibility-bridge.sh -- Drydock maps each send of a bridge IMP to its receipt send by source
  #       line, and a call site that tail merging or sinking shares among several sends has none; so the bridge alone
  #       is built with OBJC_BRIDGE_FLAGS, both off in the release (the maintainer, 2026-11-26), its source unchanged
  [ "$f" != accessibility-bridge ] || fold=$OBJC_BRIDGE_FLAGS
  recaulk_with "$fold $REPRO_FLAGS" recaulk_cc -fno-objc-arc -Os -g -fPIC -Wall -Wno-deprecated-declarations \
    -I"$W/generated" -c "$ROOT/src/objc/$f.m" -o "$W/objects/$f.o"
done
recaulk_archive "$W/librecaulk-objc.a" "$W/objects/workspace.o" "$W/objects/workspace-events.o" \
  "$W/objects/workspace-recents.o" "$W/objects/voiceover.o" "$W/objects/reduce-motion.o" "$W/objects/control.o" "$W/objects/control-only.o" "$W/objects/window.o" "$W/objects/tablecolumn.o" "$W/objects/register.o" "$W/objects/register-common.o" "$W/objects/pin-self.o" \
  "$W/objects/locale.o" "$W/objects/string.o" "$W/objects/register-foundation.o" "$W/objects/timer.o" "$W/objects/color.o" \
  "$W/objects/graphics-context.o" "$W/objects/graphics-port.o" "$W/objects/screen-safe-area.o" "$W/objects/image-view-factories.o" "$W/objects/button-factories.o" "$W/objects/text-field-factories.o" "$W/objects/accessibility-frame.o" "$W/objects/view-menu.o" "$W/objects/viewcontroller.o" "$W/objects/status-item.o" "$W/objects/application-windows.o" "$W/objects/touch.o" "$W/objects/appearance.o" "$W/objects/reduce-transparency.o" "$W/objects/window-title.o" "$W/objects/window-toolbar-style.o" "$W/objects/window-drag.o" "$W/objects/window-tabbing.o" "$W/objects/opengl-layer.o" "$W/objects/color-system.o" "$W/objects/color-teal.o" "$W/objects/color-find.o" "$W/objects/color-content.o" "$W/objects/color-indigo.o" "$W/objects/color-hsb.o" "$W/objects/workspace-open.o" "$W/objects/application-delegate.o" "$W/objects/accessibility-common.o" "$W/objects/accessibility-view.o" \
  "$W/objects/accessibility-cell.o" "$W/objects/accessibility-bridge.o"
recaulk_hide_internal "$W/librecaulk-objc.a"
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
(cd "$ROOT" && sha256 src/objc/workspace.m src/objc/workspace-events.m src/objc/workspace-recents.m \
  src/objc/voiceover.m src/objc/reduce-motion.m src/objc/control.m src/objc/control-only.m src/objc/window.m src/objc/tablecolumn.m src/objc/register.m src/objc/register-common.m src/objc/register-common.h src/objc/pin-self.h src/objc/pin-self.m src/objc/locale.m src/objc/string.m \
  src/objc/register-foundation.m src/objc/foundation-private.h src/objc/timer.m src/objc/color.m src/objc/graphics-context.m src/objc/graphics-port.m src/objc/screen-safe-area.m src/objc/image-view-factories.m src/objc/button-factories.m src/objc/text-field-factories.m src/objc/accessibility-frame.m src/objc/view-menu.m src/objc/viewcontroller.m src/objc/status-item.m src/objc/application-windows.m src/objc/touch.m src/objc/appearance.m src/objc/reduce-transparency.m src/objc/window-title.m src/objc/window-toolbar-style.m src/objc/window-drag.m src/objc/window-tabbing.m src/objc/opengl-layer.m src/objc/color-system.m src/objc/color-teal.m src/objc/color-find.m src/objc/color-content.m src/objc/color-indigo.m src/objc/color-hsb.m src/objc/workspace-open.m src/objc/application-delegate.m \
  src/objc/accessibility-common.m src/objc/accessibility-view.m src/objc/accessibility-cell.m src/objc/accessibility-bridge.m src/objc/accessibility-map.h src/objc/workspace-private.h src/objc/providers.json build/build-objc-tree.sh \
  build/objc-provider-manifest.sh) > "$W/source-inputs.txt" || exit 1
(cd "$W" && sha256 generated/providers-generated.h) >> "$W/source-inputs.txt" || exit 1
sh "$G" manifest "$D" "$W/librecaulk-objc.a" "$W/objc-providers.json" "$arch" "$role" \
  "$settings" "$W/compiler.txt" "$W/source-inputs.txt"
# spec: tests/objc-provider-symbols.sh -- a declared implementation the analyzer could not resolve fails the build,
#       before anything reaches the stage
sh "$SELF/check-objc-impls.sh" "$W/objc-providers.json" "$W/librecaulk-objc.a"
cp "$W/librecaulk-objc.a" "$T/lib/librecaulk-objc.a"
cp "$W/objc-providers.json" "$T/share/recaulk/objc-providers.json"
