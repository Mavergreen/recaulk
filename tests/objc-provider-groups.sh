#!/bin/sh
# platform: macOS-only -- Drydock's strict Objective-C analyzer (drydock-objc analyze) runs on macOS only; elsewhere this skips
# spec: README.md "Objective-C methods" -- objc-providers.json is schema 2, and Recaulk's pinned Drydock (0.8.0 or
#       later) credits each group (the class methods, NSView's and NSCell's accessibility, NSViewController's
#       lifecycle, NSView's menu events, NSStatusItem's button, NSApplication's window walk, NSTouch's type, the
#       JavaFX groups (appearance, reduce transparency, NSWindow's title, toolbar style, drag and tabbing,
#       CAOpenGLLayer's colorspace, the newer NSColors, the workspace opens), and the accessibility bridge a consumer
#       calls on its own class) whole: a consumer
#       linked as `drydock-objc link-args` says, with build evidence, has every member's send provided and every group
#       active. Nothing built here is executed.
# inputs: tests/objc-provider-groups.sh tests/helpers/built.sh tests/c/objc_group_consumer.m build/** components/**
# inputs: $RECAULK_BUILD/stage/** $RECAULK_BUILD/build-tools.txt $SHIPYARD_SCRIPTS/** $SHIPYARD_COMPONENTS/**
# inputs: $RECAULK_PASS_CLEAN/test.sh
set -eu
cd "$(dirname "$0")/.."
RECAULK_TEST_PHASE=build
. tests/helpers/built.sh
[ "$(uname -s)" = Darwin ] || { echo "SKIP: the strict analyzer runs on macOS only"; exit 77; }
fail=0
bad() { echo "FAIL: $*"; fail=1; }
d="$(mktemp -d "${TMPDIR:-/tmp}/objc-provider-groups.XXXXXX")"
d="$(cd "$d" && pwd -P)"
[ -n "${RECAULK_KEEP:-}" ] || trap 'rm -rf "$d"' EXIT
mkdir "$d/root" "$d/src"
# spec: README.md "Objective-C methods" -- Recaulk's own Drydock pin, fetched as shipyard fetches its pin (as
#       tests/strict-guard-consumer.sh does), with that Drydock's reference set: a release credits its groups with the
#       Drydock it adopted; consumers verify with shipyard's pin, which catches up
mkdir "$d/pin"
printf 'v%s\n' "$(tr -d ' \t\n' < components/drydock/version)" > "$d/pin/version"
DRYDOCK="$(sh "$SHIPYARD_SCRIPTS/fetch_drydock.sh" "$d/pin" | tail -1)"
REF="$DRYDOCK/share/drydock/objc/reference"
X="$DRYDOCK/bin/drydock-objc"
GIDS="recaulk.nstimer.block-timers.v1 recaulk.nscolor.label-colors.v1 recaulk.nsgraphicscontext.cgcontext.v1 recaulk.nsgraphicscontext.graphics-port.v1
recaulk.nstextfield.factories.v1
recaulk.nsbutton.factories.v1
recaulk.nsimageview.factories.v1
recaulk.nsview.accessibility.v1 recaulk.nscell.accessibility.v1 recaulk.nsviewcontroller.lifecycle.v1 recaulk.nsview.menu-events.v1
recaulk.nsstatusitem.button.v1 recaulk.nsapplication.enumerate-windows.v1 recaulk.nstouch.type.v1
recaulk.nsapplication.effective-appearance.v1 recaulk.nsworkspace.reduce-transparency.v1 recaulk.nswindow.title-visibility.v1 recaulk.nswindow.toolbar-style.v1 recaulk.nswindow.window-drag.v1 recaulk.nswindow.automatic-tabbing.v1 recaulk.caopengllayer.colorspace.v1 recaulk.nscolor.system-colors.v1 recaulk.nscolor.system-teal.v1 recaulk.nscolor.find-highlight.v1 recaulk.nscolor.content-colors.v1 recaulk.nscolor.system-indigo.v1 recaulk.nscolor.hsb.v1 recaulk.nsworkspace.open-configuration.v1"
set --
for g in $GIDS; do set -- "$@" --provider "$g"; done
"$X" link-args --prefix "$T" --link-map "$d/root/consumer.map" "$@" > "$d/args" 2> "$d/err" \
  || { echo "FAIL: link-args refused the groups: $(cat "$d/err")"; exit 1; }
set --
while IFS= read -r l; do set -- "$@" "$l"; done < "$d/args"
cp tests/c/objc_group_consumer.m "$d/src/"
"$CC" $FLAGS -fno-objc-arc -fblocks -O1 -isystem "$T/include/recaulk" "$d/src/objc_group_consumer.m" "$@" -o "$d/root/consumer"
"$X" evidence --artifact "$d/root/consumer" --prestrip "$d/root/consumer" --source-root "$d/src" \
  --link-map "$d/root/consumer.map" --provider-prefix "$T" --references "$REF" --output "$d/evidence.json" 2> "$d/err" \
  || { echo "FAIL: drydock-objc evidence: $(cat "$d/err")"; exit 1; }
rc=0
# spec: tests/objc-source-receipt.sh -- as a consumer's guard does (shipyard assert_binary_compatible.sh), the analysis
#       closes the provider bodies' own sends from the stage's source receipt
"$X" analyze --artifact "$d/root/consumer" --root "$d/root" --references "$REF" --report "$d/report" --mode strict \
  --build-evidence "$d/evidence.json" --provider-prefix "$T" --source-receipt "$T/share/recaulk/objc-source.receipt" \
  2> "$d/err" || rc=$?
# platform: the consumer sends no -[NSTouch type]: no 10.9 API returns an NSTouch-typed object (touches come in an
#   NSSet), so the analyzer could not close the receiver; the touch group is checked active, and its send at run time
#   by tests/objc-statusitem-windows-touch.sh
# spec: README.md "Objective-C methods" -- each group member the consumer's own main sends is provided; the bridge IMPs'
#       sends of the same selectors take their own verdicts (guarded, floor-supported), which the open-send check covers
for sel in scheduledTimerWithTimeInterval:repeats:block: timerWithTimeInterval:repeats:block: labelColor linkColor \
  labelWithString: wrappingLabelWithString: labelWithAttributedString: textFieldWithString: \
  buttonWithTitle:target:action: buttonWithImage:target:action: buttonWithTitle:image:target:action: checkboxWithTitle:target:action: radioButtonWithTitle:target:action: \
  imageViewWithImage: \
  graphicsContextWithCGContext:flipped: CGContext setAccessibilityLabel: accessibilityLabel setAccessibilityRole: \
  accessibilityRole setAccessibilityChildren: accessibilityChildren setAccessibilitySelectedTextRange: \
  accessibilitySelectedTextRange accessibilityFrame willOpenMenu:withEvent: didCloseMenu:withEvent: \
  viewDidLoad viewWillAppear viewDidAppear viewWillDisappear viewDidDisappear viewWillLayout viewDidLayout button \
  enumerateWindowsWithOptions:usingBlock: \
  effectiveAppearance accessibilityDisplayShouldReduceTransparency titleVisibility setTitleVisibility: toolbarStyle \
  setToolbarStyle: performWindowDragWithEvent: allowsAutomaticWindowTabbing setAllowsAutomaticWindowTabbing: \
  secondaryLabelColor tertiaryLabelColor quaternaryLabelColor placeholderTextColor systemBlueColor systemBrownColor \
  systemGrayColor systemGreenColor systemOrangeColor systemPinkColor systemPurpleColor systemRedColor \
  systemYellowColor systemTealColor findHighlightColor unemphasizedSelectedTextColor \
  unemphasizedSelectedTextBackgroundColor unemphasizedSelectedContentBackgroundColor selectedContentBackgroundColor \
  separatorColor alternatingContentBackgroundColors controlAccentColor systemIndigoColor colorWithColorSpace:hue:saturation:brightness:alpha: \
  openApplicationAtURL:configuration:completionHandler: \
  openURLs:withApplicationAtURL:configuration:completionHandler: openURL:configuration:completionHandler:; do
  v=$(grep "\"selector\": \"$sel\"" "$d/report" | grep '"function": "_main"' | sed -n 's/.*"verdict": "\([^"]*\)".*/\1/p' | sort -u | tr '\n' ' ')
  [ "$v" = "provided " ] || bad "$sel is '${v:-no finding}', not provided (analyze exit $rc)"
done
for g in $GIDS; do
  grep "\"$g\"" "$d/report" | grep -q '"status": "active"' || bad "group $g is not reported active"
done
# spec: README.md "Objective-C methods" -- the accessibility bridge is an own-absent group, rooted by the consumer's
#       own call rather than link-args: active, with each IMP's one super send excused by its own fallback record
B=recaulk.accessibility.bridge.v1
grep "\"$B\"" "$d/report" | grep -q '"status": "active"' || bad "group $B is not reported active"
python3 -I -c 'import json,sys
r=json.load(open(sys.argv[1]))
def walk(o):
    if isinstance(o,dict):
        for k,v in o.items():
            if k=="unused_super_fallbacks" and v: print(json.dumps(v)); sys.exit(1)
            walk(v)
    elif isinstance(o,list):
        for v in o: walk(v)
walk(r)' "$d/report" > "$d/unused" || bad "the bridge has unused super_fallbacks records: $(cat "$d/unused")"
# spec: README.md "Objective-C methods" -- the only open sends left are the providers' own bodies', which strict
#       never exempts, so strict passes exactly when none is left
if grep -Eq '"verdict": "(unsupported|unresolved)"' "$d/report"; then [ "$rc" = 1 ] || bad "analyze exit $rc with open sends, not 1"
else [ "$rc" = 0 ] || bad "analyze exit $rc with every send closed"; fi
if grep -q '"code": ' "$d/report"; then bad "the analysis reports errors:"; grep '"code": ' "$d/report" | head -10; fi
[ "$fail" = 0 ] || { tail -5 "$d/err"; exit 1; }
echo "objc-provider-groups OK"
