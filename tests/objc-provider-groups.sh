#!/bin/sh
# platform: host-agnostic
# spec: README.md "Objective-C methods" -- objc-providers.json is schema 2, and Recaulk's pinned Drydock (0.8.0 or
#       later) credits each group whole: a consumer linked as `drydock-objc link-args` says, with every group
#       src/objc/providers.json declares (legacy_providers included) and every other activation root in
#       librecaulk-objc.a (the application delegate's), with build evidence, has every member's send provided and every
#       group active. Nothing built here is executed.
# spec: shipyard QUEUE 334, 2026-12-21 -- strict is what a consumer's guard runs, so every send in Recaulk's own code is closed:
#       none is unresolved or unsupported unless tests/objc-strict-exceptions names it, with the Drydock item that
#       retires it and its revisit trigger. Recaulk 20261220.1 shipped open sends a consumer's guard refused
#       (codex-cli issue 52) while this test accepted them.
# inputs: tests/objc-provider-groups.sh tests/helpers/built.sh tests/c/objc_group_consumer.m build/** components/** tests/objc-strict-exceptions src/objc/providers.json
# inputs: $RECAULK_BUILD/stage/** $RECAULK_BUILD/build-tools.txt $SHIPYARD_SCRIPTS/** $SHIPYARD_COMPONENTS/**
# inputs: $RECAULK_PASS_CLEAN/test.sh
set -eu
cd "$(dirname "$0")/.."
RECAULK_TEST_PHASE=build
. tests/helpers/built.sh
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
# spec: src/objc/providers.json -- every group it declares, so a new one is checked the day it lands; the bridge is
#       own-absent, rooted by the consumer's own call rather than link-args
GIDS="$(python3 -I -c 'import json,sys
d=json.load(open(sys.argv[1]))
print(" ".join(p["provider_id"] for k in ("legacy_providers","providers") for p in d[k] if p["provider_id"]!="recaulk.accessibility.bridge.v1"))' src/objc/providers.json)"
set --
for g in $GIDS; do set -- "$@" --provider "$g"; done
"$X" link-args --prefix "$T" --link-map "$d/root/consumer.map" "$@" > "$d/args" 2> "$d/err" \
  || { echo "FAIL: link-args refused the groups: $(cat "$d/err")"; exit 1; }
set --
while IFS= read -r l; do set -- "$@" "$l"; done < "$d/args"
# spec: README.md "Objective-C methods" -- a root that adds no method (the application delegate's) is no group, so
#       link-args names none: every activation root the archive defines is linked, so its code is analyzed too
roots="$("$NM" -g -j --defined-only "$T/lib/librecaulk-objc.a")" || { echo "FAIL: $NM cannot read librecaulk-objc.a"; exit 1; }
roots="$(printf '%s\n' "$roots" | grep '^___recaulk_objc_activate' | sort -u)"
[ -n "$roots" ] || { echo "FAIL: librecaulk-objc.a defines no ___recaulk_objc_activate root"; exit 1; }
for r in $roots; do
  grep -qx -- "-Wl,-u,$r" "$d/args" || set -- "$@" "-Wl,-u,$r"
done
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
  graphicsContextWithCGContext:flipped: CGContext safeAreaInsets setAccessibilityLabel: accessibilityLabel setAccessibilityRole: \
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
# spec: shipyard QUEUE 334, 2026-12-21 -- no open send in Recaulk's own code (an atom the link map places from a librecaulk
#       archive) but one tests/objc-strict-exceptions names; an exception nothing matches is stale and fails too
python3 -I - "$d/report" "$d/root/consumer.map" tests/objc-strict-exceptions > "$d/open" <<'PY' || bad "open sends in Recaulk's code:$(printf '\n'; cat "$d/open")"
import fnmatch, json, re, sys
report, linkmap, exceptions = sys.argv[1:4]
objs, syms, in_syms = {}, [], False
for line in open(linkmap, errors="replace"):
    if line.startswith("# Symbols:"): in_syms = True; continue
    if line.startswith("# Dead Stripped"): break
    m = re.match(r"\[\s*(\d+)\]\s+(.*)$", line.rstrip("\n"))
    if m and not in_syms: objs[int(m.group(1))] = m.group(2)
    m = re.match(r"0x([0-9A-Fa-f]+)\s+0x([0-9A-Fa-f]+)\s+\[\s*(\d+)\]\s+(\S.*)$", line.rstrip("\n"))
    if m and in_syms: syms.append((int(m.group(1), 16), int(m.group(2), 16), int(m.group(3))))
if not syms: print("the link map places no symbols"); sys.exit(1)
def ours(site):
    for start, size, o in syms:
        if start <= site < start + size: return "/librecaulk" in objs.get(o, "")
    return False
rules = []
for n, line in enumerate(open(exceptions), 1):
    if not line.strip() or line.startswith("#"): continue
    m = re.match(r"(\S+) (\S+): (.+; drydock: .+; revisit: .+)$", line.rstrip("\n"))
    if not m: print(f"{exceptions}:{n}: want 'FUNCTION SELECTOR: reason; drydock: item; revisit: trigger'"); sys.exit(1)
    rules.append([m.group(1), m.group(2), n, 0])
bad = []
for f in json.load(open(report))["findings"]:
    if f["verdict"] not in ("unresolved", "unsupported") or not ours(int(f["site"], 16)): continue
    fn, sel = f.get("function") or "-", f.get("selector") or "-"
    hit = [r for r in rules if fnmatch.fnmatchcase(fn, r[0]) and fnmatch.fnmatchcase(sel, r[1])]
    for r in hit: r[3] += 1
    if not hit: bad.append(f"{f['site']} {fn} {sel}: {f['verdict']}: {(f.get('proof') or '')[:160]}")
for r in rules:
    if not r[3]: bad.append(f"{exceptions}:{r[2]}: {r[0]} {r[1]} excuses nothing: remove it")
print("\n".join(bad))
sys.exit(1 if bad else 0)
PY
if grep -q '"code": ' "$d/report"; then bad "the analysis reports errors:"; grep '"code": ' "$d/report" | head -10; fi
[ "$fail" = 0 ] || { tail -5 "$d/err"; exit 1; }
echo "objc-provider-groups OK"
