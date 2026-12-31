#!/bin/sh
# platform: host-agnostic
#   usage: build-objc.sh STAGE_PREFIX WORK_DIR [--native-test | --receipt]
#          builds the separate Objective-C provider archive with clang22 (build-objc-tree.sh) and stages
#          lib/librecaulk-objc.a and share/recaulk/objc-providers.json, plus share/recaulk/objc-source.receipt for a
#          shipping stage. --native-test builds for this Mac's own arch instead. --receipt writes only the receipt,
#          for a WORK_DIR build-tree.sh has built (the release build, build/build-lib.sh).
set -eu
umask 022
SELF=$(CDPATH= cd -- "$(dirname "$0")" && pwd -P)
. "$SELF/lib.sh"
ROOT=$MAVERICKS_ROOT
[ "$#" = 2 ] || [ "$#" = 3 ] || { sed -n 3,7p "$0" >&2; exit 2; }
T=$1; W=$2
case "$T:$W" in /*:/*) ;; *) echo 'build-objc: absolute stage/work paths required' >&2; exit 2 ;; esac
arch=x86_64; floor=10.9; role=shipping; build=1
if [ "$#" = 3 ]; then
  case "$3" in
    --native-test)
      case "$(uname -s):$(uname -m)" in
        Darwin:arm64) arch=arm64; floor=11.0 ;;
        Darwin:x86_64) ;;
        *) echo 'build-objc: --native-test builds for the Mac it runs on' >&2; exit 2 ;;
      esac
      role=native-test-only ;;
    --receipt) build= ;;
    *) exit 2 ;;
  esac
fi
if [ -n "$build" ]; then
  [ -n "${SDK:-}" ] || SDK=$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh" --arch "$arch")
  [ -f "$SDK/SDKSettings.plist" ] || { echo "build-objc: $SDK is not an SDK" >&2; exit 1; }
  recaulk_tools
  TARGET_FLAGS="--no-default-config --target=$arch-apple-macos$floor -mmacosx-version-min=$floor -arch $arch"
  REPRO_FLAGS="$(recaulk_repro_flags "$W")"
  OBJC_BRIDGE_FLAGS="-mllvm -enable-tail-merge=false -mllvm -sink-common-insts=false"
  export CC TARGET_FLAGS SDK AR ARFLAGS NM NMEDIT LIPO REPRO_FLAGS OBJC_BRIDGE_FLAGS
  sh "$SELF/build-objc-tree.sh" "$T" "$W" "$arch" "$role"
fi
rm -f "$W/objc-source.receipt"
# spec: tests/objc-source-receipt.sh -- every shipping stage carries the receipt. shipyard's objc-source-inventory.sh
#   (v1.0.727 and later) runs on Linux and a Mac and fetches its own pinned clang22 unless given one.
if [ "$role" = shipping ]; then
  [ -f "$SHIPYARD_SCRIPTS/objc-source-inventory.sh" ] ||
    { echo "build-objc: $SHIPYARD_SCRIPTS has no objc-source-inventory.sh to write the source receipt (shipyard v1.0.727+)" >&2; exit 1; }
  set --
  [ -z "${MAVERICKS_OBJC_CLANG_PREFIX:-}" ] || set -- --clang-prefix "$MAVERICKS_OBJC_CLANG_PREFIX"
  sh "$SHIPYARD_SCRIPTS/objc-source-inventory.sh" "$@" --inputs "$W/source-inputs.txt" \
    --root "$ROOT" --root "$W" --unit src/objc/workspace.m --unit src/objc/workspace-events.m \
    --unit src/objc/workspace-recents.m --unit src/objc/voiceover.m --unit src/objc/reduce-motion.m --unit src/objc/control.m --unit src/objc/control-only.m --unit src/objc/window.m --unit src/objc/tablecolumn.m --unit src/objc/register.m --unit src/objc/register-common.m --unit src/objc/pin-self.m \
    --unit src/objc/locale.m --unit src/objc/string.m --unit src/objc/register-foundation.m \
    --unit src/objc/timer.m --unit src/objc/color.m --unit src/objc/graphics-context.m --unit src/objc/graphics-port.m --unit src/objc/screen-safe-area.m --unit src/objc/image-view-factories.m --unit src/objc/button-factories.m --unit src/objc/text-field-factories.m --unit src/objc/accessibility-frame.m --unit src/objc/view-menu.m --unit src/objc/viewcontroller.m --unit src/objc/status-item.m --unit src/objc/application-windows.m --unit src/objc/touch.m --unit src/objc/appearance.m --unit src/objc/reduce-transparency.m --unit src/objc/window-title.m --unit src/objc/window-toolbar-style.m --unit src/objc/window-drag.m --unit src/objc/window-tabbing.m --unit src/objc/opengl-layer.m --unit src/objc/color-system.m --unit src/objc/color-teal.m --unit src/objc/color-find.m --unit src/objc/color-content.m --unit src/objc/color-indigo.m --unit src/objc/color-hsb.m --unit src/objc/workspace-open.m --unit src/objc/application-delegate.m \
    --unit src/objc/accessibility-common.m --unit src/objc/accessibility-view.m --unit src/objc/accessibility-cell.m --unit src/objc/accessibility-bridge.m \
    --include generated \
    --output "$W/objc-source.receipt"
fi
if [ -f "$W/objc-source.receipt" ]; then cp "$W/objc-source.receipt" "$T/share/recaulk/objc-source.receipt"
else rm -f "$T/share/recaulk/objc-source.receipt"; fi
printf '%s\n' "$T"
