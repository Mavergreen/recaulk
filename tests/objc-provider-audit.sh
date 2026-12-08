#!/bin/sh
# platform: macOS-only -- its runtime half runs a program on 10.9 (RECAULK_TEST_PHASE); the rest reads the
#   pinned 10.9 SDK's headers and the build's stage, and builds that program with clang22 against the SDK
# spec: the objc-provider-gate design's "Audit" -- the providers the recipes are gated from (src/objc/providers.json)
#       are the ones the build ships (share/recaulk/objc-providers.json); every Objective-C method or property a
#       profile member or a lineage's newest recipe adds, that the raw 10.9 SDK's class lacks, is gated,
#       availability-marked, listed in sdk-metadata/objc-declared-for-overriding.txt or objc-implemented-by-10.9.txt,
#       or a stand-in class's; a plain, unprovided one fails, named. The lists and the provided set are disjoint,
#       and on 10.9 every objc-implemented-by-10.9.txt entry's class has the method, without librecaulk-objc.a.
set -eu
cd "$(dirname "$0")/.."
# platform: the run half (RECAULK_TEST_PHASE=run, the CI guest) has no shipyard and needs none; only compiling does
[ "${RECAULK_TEST_PHASE:-}" = run ] || . build/msc.sh
. tests/helpers/built.sh
fail=0
bad() { echo "FAIL: $*"; fail=1; }
IMPL=sdk-metadata/objc-implemented-by-10.9.txt
# spec: sdk-metadata/objc-implemented-by-10.9.txt -- its entries as CLASS KIND SELECTOR words
entries() { grep -v '^#' "$1" | awk -F '\t' 'NF { print $1, $2, $3 }'; }
if compiling; then
M="$T/share/recaulk/objc-providers.json"
[ -f "$M" ] || { echo "FAIL: the stage has no share/recaulk/objc-providers.json"; exit 1; }
d="$(mktemp -d "${TMPDIR:-/tmp}/objc-provider-audit.XXXXXX")"
trap 'rm -rf "$d"' EXIT
audit() {
  python3 -I build/objc-provider-gate.py --audit --sdk "$SDK" --providers src/objc/providers.json \
    --profiles sdk-metadata/profiles.json --overriding "${OVR:-sdk-metadata/objc-declared-for-overriding.txt}" \
    --implemented "${IMP:-$IMPL}" --standins build/standins.txt "$@"
}

echo "== source_matches_built"
# spec: src/objc/providers.json (schema 2) -- (class, kind, selector, root) for each legacy provider and each
#       method of each provider; a provider naming no class (the accessibility bridge) counts as class '*'
python3 -I - src/objc/providers.json "$M" >"$d/a" 2>&1 <<'PY' || bad "source_matches_built: $(cat "$d/a")"
import json, sys
def keys(path):
    with open(path) as f:
        d = json.load(f)
    out = {(p['class'], p['method_kind'], p['selector'], p['activation_root']) for p in d.get('legacy_providers', [])}
    for p in d.get('providers', []):
        for c in p.get('classes') or [p.get('class', '*')]:
            out |= {(c, m['kind'], m['selector'], p['activation_root']) for m in p['methods']}
    return out
src, built = keys(sys.argv[1]), keys(sys.argv[2])
for k in sorted(src - built):
    print('only in source: %s %s %s %s' % k)
for k in sorted(built - src):
    print('only in built: %s %s %s %s' % k)
sys.exit(1 if src != built or not src else 0)
PY

echo "== recipes_classified"
audit --recipes sdk-metadata/recipes.json >"$d/b" 2>&1 \
  || { bad "recipes_classified: unclassified declarations:"; cat "$d/b"; }

# spec: sdk-metadata/recipes.json -- fixture RECIPE_ID HEADER OLD NEW writes a recipes file of one recipe, its one
#       replacement OLD -> NEW
fixture() {
  python3 -I - "$@" >"$d/r.json" <<'PY'
import json, sys
rid, header, old, new = sys.argv[1:5]
print(json.dumps({'schema': 1, 'recipes': [{'id': rid, 'header': header, 'sha256': '', 'aliases': [],
                                            'replacements': [{'old': old, 'new': new}]}]}))
PY
}
AK=System/Library/Frameworks/AppKit.framework/Versions/C/Headers

echo "== plain_unprovided_fails"
fixture audit-probe-v1 "$AK/NSColor.h" '+ (NSColor *)blackColor;' \
  "$(printf '+ (NSColor *)blackColor;\n+ (id)recaulkAuditProbe;')"
if audit --recipes "$d/r.json" --ids audit-probe-v1 >"$d/c" 2>&1; then
  bad "plain_unprovided_fails: a plain, unprovided +[NSColor recaulkAuditProbe] passed the audit"
else
  grep -qx 'NSColor + recaulkAuditProbe audit-probe-v1' "$d/c" \
    || { bad "plain_unprovided_fails: not named"; cat "$d/c"; }
fi

ROLE='APPKIT_EXTERN NSString *const NSAccessibilitySortButtonRole	NS_DEPRECATED_MAC(10_4, 10_6);'
echo "== standin_is_classified"
fixture audit-standin-v1 "$AK/NSAccessibility.h" "$ROLE" \
  "$(printf '%s\n@interface NSAccessibilityElement : NSObject\n- (void)recaulkAuditStandinProbe;\n@end' "$ROLE")"
audit --recipes "$d/r.json" --ids audit-standin-v1 >"$d/d" 2>&1 \
  || { bad "standin_is_classified: a stand-in class's plain declaration failed the audit"; cat "$d/d"; }

echo "== non_standin_fails"
fixture audit-nonstandin-v1 "$AK/NSAccessibility.h" "$ROLE" \
  "$(printf '%s\n@protocol NSAccessibilityElement <NSObject>\n- (void)recaulkAuditStandinProbe;\n@end' "$ROLE")"
if audit --recipes "$d/r.json" --ids audit-nonstandin-v1 >"$d/e" 2>&1; then
  bad "non_standin_fails: the stand-in class's namesake protocol passed as the stand-in"
else
  grep -qx 'NSAccessibilityElement - recaulkAuditStandinProbe audit-nonstandin-v1' "$d/e" \
    || { bad "non_standin_fails: not named"; cat "$d/e"; }
fi

echo "== fixture_cases"
# spec: build/objc-provider-gate.py audit() -- each case is a recipe on NSColor.h that adds text after +blackColor
#       (inside NSColor's @interface), audited with appkit-accessibility-v4 (whose role protocols an adoption names);
#       the expected output is its CLASS KIND SELECTOR lines. A marker counts only at macOS 10.10 or later (a
#       deprecation version is not an introduction); the line before an @interface marks it only when it is a marker
#       alone; a block a trailing macro follows still opens; a statement outside any block is unclassified (class ?); a
#       recipe-added adoption adds each method (required or optional) its protocols declare to the class; a selector
#       only another 10.9 class declares (NSView's alphaValue) is new to NSColor; a method added to, or an adoption
#       added to, a protocol 10.9 classes conform to is added to those classes; a new class's superclass (and a
#       superclass type argument, even NSString *) is read from the recipe.
python3 -I - "$SDK" sdk-metadata/recipes.json "$d" >"$d/cases" 2>&1 <<'PY' || { bad "fixture_cases:"; cat "$d/cases"; }
import json, subprocess, sys
sdk, recipes, d = sys.argv[1:4]
AK = 'System/Library/Frameworks/AppKit.framework/Versions/C/Headers/'
old = '+ (NSColor *)blackColor;'
reopen = '\n@interface NSColor (RecaulkReopen)'
cases = {
    'unrelated_class_alphavalue': ('\n- (CGFloat)alphaValue;', ['NSColor - alphaValue']),
    'own_inherited_retain': ('\n- (id)retain;', []),
    'api_avail_109': ('\n+ (id)recaulkP1 API_AVAILABLE(macos(10.9));', ['NSColor + recaulkP1']),
    'ns_avail_mac_109': ('\n+ (id)recaulkP2 NS_AVAILABLE_MAC(10_9);', ['NSColor + recaulkP2']),
    'ns_avail_109_ios': ('\n+ (id)recaulkP3 NS_AVAILABLE(10_9, 7_0);', ['NSColor + recaulkP3']),
    # spec: the design's "Audit" -- gated means carrying the gate word of the provided declaration's own group
    'gate_own_group': ('\n+ (NSColor *)labelColor __RECAULK_OBJC_GATE_color;', []),
    'gate_other_group': ('\n+ (NSColor *)labelColor __RECAULK_OBJC_GATE_main;', ['NSColor + labelColor']),
    # spec: the design's "Audit" -- every spelling of introduced-after-10.9 or unavailable-on-macOS is marked; at 10.9 not
    'ns_deprecated_mac_1010': ('\n+ (id)recaulkS1 NS_DEPRECATED_MAC(10_10, 10_12);', []),
    'ns_deprecated_mac_109': ('\n+ (id)recaulkS2 NS_DEPRECATED_MAC(10_9, 10_12);', ['NSColor + recaulkS2']),
    'ns_available_mac_na': ('\n+ (id)recaulkS3 NS_AVAILABLE_MAC(NA);', []),
    'osx_available_1010': ('\n+ (id)recaulkS4 __OSX_AVAILABLE(10.10);', []),
    'osx_available_109': ('\n+ (id)recaulkS5 __OSX_AVAILABLE(10.9);', ['NSColor + recaulkS5']),
    'osx_unavailable': ('\n+ (id)recaulkS6 __OSX_UNAVAILABLE;', []),
    'api_avail_1010': ('\n+ (id)recaulkP4 API_AVAILABLE(macos(10.10));', []),
    'osx_but_deprecated_1010': ('\n+ (id)recaulkP5 __OSX_AVAILABLE_BUT_DEPRECATED(__MAC_10_0, __MAC_10_10, '
                                '__IPHONE_NA, __IPHONE_NA);', ['NSColor + recaulkP5']),
    'osx_starting_1010': ('\n+ (id)recaulkP13 __OSX_AVAILABLE_STARTING(__MAC_10_10, __IPHONE_8_0);', []),
    'avail_ios_only': ('\n+ (id)recaulkP6 API_AVAILABLE(ios(8.0));', ['NSColor + recaulkP6']),
    'proto_trailing_attr': ('\n@end\n@protocol RecaulkProbeP <NSObject> NS_SWIFT_NAME(Probe)\n- (void)recaulkP7;\n@end'
                            + reopen, ['RecaulkProbeP - recaulkP7']),
    'proto_noattr': ('\n@end\n@protocol RecaulkProbeQ <NSObject>\n- (void)recaulkP8;\n@end' + reopen,
                     ['RecaulkProbeQ - recaulkP8']),
    'unenclosed': ('\n@end\n- (void)recaulkP10;' + reopen, ['? - recaulkP10']),
    'adopt_role_proto_cat': ('\n@end\n@interface NSColor (RecaulkAdopt) <NSAccessibilityButton>\n@end' + reopen,
                             ['NSColor - accessibilityFrame', 'NSColor - accessibilityLabel',
                              'NSColor - accessibilityParent', 'NSColor - accessibilityPerformPress',
                              'NSColor - accessibilityIdentifier', 'NSColor - isAccessibilityFocused']),
    'adopt_role_proto_standin': ('\n@end\n@interface NSAccessibilityElement (RecaulkAdopt) '
                                 '<NSAccessibilityButton>\n@end' + reopen, []),
    'ns_class_avail_109_block': ('\n@end\nNS_CLASS_AVAILABLE(10_9, 7_0)\n@interface RecaulkNew109 : NSObject\n'
                                 '- (void)recaulkP9;\n@end' + reopen, ['RecaulkNew109 - recaulkP9']),
    'ns_class_avail_1010_block': ('\n@end\nNS_CLASS_AVAILABLE(10_10, 8_0)\n@interface RecaulkNew1010 : NSObject\n'
                                  '- (void)recaulkP12;\n@end' + reopen, []),
    'prev_line_unrelated_marker': ('\n@end\nAPPKIT_EXTERN NSString *const RecaulkK NS_AVAILABLE_MAC(10_10);\n'
                                   '@interface NSColor (RecaulkB)\n+ (id)recaulkP11;', ['NSColor + recaulkP11']),
    'adopt_optional': ('\n@end\n@protocol RecaulkOptP <NSObject>\n@optional\n- (void)recaulkOpt1 '
                       '__attribute__((availability(macosx,introduced=10.10)));\n- (void)recaulkOpt2;\n@end\n'
                       '@interface NSColor (RecaulkAdoptO) <RecaulkOptP>\n@end' + reopen,
                       ['RecaulkOptP - recaulkOpt2', 'NSColor - recaulkOpt2']),
    'adopt_optional_delegate': ('\n@end\n@interface NSColor (RecaulkAdoptD) <NSControlTextEditingDelegate>\n@end'
                                + reopen,
                                ['NSColor - control:didFailToFormatString:errorDescription:',
                                 'NSColor - control:didFailToValidatePartialString:errorDescription:',
                                 'NSColor - control:isValidObject:', 'NSColor - control:textShouldBeginEditing:',
                                 'NSColor - control:textShouldEndEditing:', 'NSColor - control:textView:completions:'
                                 'forPartialWordRange:indexOfSelectedItem:', 'NSColor - control:textView:'
                                 'doCommandBySelector:']),
    'generic_plus_proto': ('\n@end\n@interface RecaulkGen<ObjectType> : NSObject <NSAccessibilityButton>\n'
                           '- (void)recaulkG1;\n@end' + reopen,
                           ['RecaulkGen - recaulkG1', 'RecaulkGen - accessibilityFrame',
                            'RecaulkGen - accessibilityLabel',
                            'RecaulkGen - accessibilityParent', 'RecaulkGen - accessibilityPerformPress',
                            'RecaulkGen - accessibilityIdentifier', 'RecaulkGen - isAccessibilityFocused']),
    'generic_super_args_and_proto': ('\n@end\n@interface RecaulkGen3<ObjectType> : NSArray<ObjectType> '
                                     '<NSAccessibilityButton>\n@end' + reopen,
                                     ['RecaulkGen3 - accessibilityFrame', 'RecaulkGen3 - accessibilityLabel',
                                      'RecaulkGen3 - accessibilityParent', 'RecaulkGen3 - accessibilityPerformPress',
                                      'RecaulkGen3 - accessibilityIdentifier', 'RecaulkGen3 - isAccessibilityFocused']),
    'concrete_super_typearg': ('\n@end\n@interface RecaulkGen4 : NSArray<NSString *>\n@end' + reopen, []),
    'proto_adopts_proto': {'header': 'NSUserInterfaceItemIdentification.h',
                           'old': '@protocol NSUserInterfaceItemIdentification',
                           'new': '@protocol NSUserInterfaceItemIdentification <NSAccessibilityButton>',
                           'contains': ['NSView - accessibilityPerformPress', 'NSView - accessibilityLabel'],
                           'absent': 'NSColor'},
    'proto_adds_method': {'header': 'NSUserInterfaceItemIdentification.h',
                          'old': '@protocol NSUserInterfaceItemIdentification',
                          'new': '@protocol NSUserInterfaceItemIdentification\n@optional\n- (void)recaulkPA1;\n'
                                 '@required',
                          'contains': ['NSView - recaulkPA1', 'NSUserInterfaceItemIdentification - recaulkPA1'],
                          'absent': 'NSColor'},
}
with open(recipes) as f:
    data = json.load(f)
# spec: a case is (text added after +blackColor, exact expected lines), or a dict naming another AppKit header's
#       old and new text, lines the output must contain, and a class (a known non-conformer) it must not name
for name, c in list(cases.items()):
    if not isinstance(c, dict):
        cases[name] = c = {'header': 'NSColor.h', 'old': old, 'new': old + c[0], 'want': c[1]}
    data['recipes'].append({'id': name + '-v1', 'header': AK + c['header'], 'sha256': '', 'aliases': [],
                            'replacements': [{'old': c['old'], 'new': c['new']}]})
with open(d + '/cases.json', 'w') as f:
    json.dump(data, f)
bad = 0
for name, c in cases.items():
    want = c.get('want')
    p = subprocess.run([sys.executable, '-I', 'build/objc-provider-gate.py', '--audit', '--sdk', sdk,
                        '--providers', 'src/objc/providers.json', '--recipes', d + '/cases.json',
                        '--profiles', 'sdk-metadata/profiles.json',
                        '--overriding', 'sdk-metadata/objc-declared-for-overriding.txt',
                        '--implemented', 'sdk-metadata/objc-implemented-by-10.9.txt',
                        '--standins', 'build/standins.txt', '--ids', name + '-v1', 'appkit-accessibility-v4',
                        'appkit-control-v4'],
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
    got = sorted(' '.join(l.split()[:3]) for l in p.stdout.splitlines() if l.endswith(' ' + name + '-v1'))
    if want is None:
        ok = p.returncode == 1 and set(c['contains']) <= set(got) and \
            not any(l.split()[0] == c['absent'] for l in got)
        want = c['contains']
    else:
        ok = got == sorted(want) and p.returncode == (1 if want else 0) and \
            all(l.endswith(' ' + name + '-v1') for l in p.stdout.splitlines())
    if not ok:
        print('%s: want %s (rc %d), got rc %d:\n%s' % (name, want, 1 if want else 0, p.returncode, p.stdout))
        bad = 1
sys.exit(bad)
PY

echo "== overriding_conformed_protocol"
{ cat sdk-metadata/objc-declared-for-overriding.txt; printf 'NSCopying\t-\trecaulkCopyProbe\tx\n'; } >"$d/ovp.txt"
if OVR="$d/ovp.txt" audit --recipes sdk-metadata/recipes.json >"$d/o" 2>&1; then
  bad "overriding_conformed_protocol: an entry on a protocol 10.9 classes conform to passed"
else
  grep -q 'NSCopying - recaulkCopyProbe: NSCopying is a protocol 10.9 classes conform to' "$d/o" \
    || bad "overriding_conformed_protocol: $(cat "$d/o")"
fi

echo "== stale_entry"
{ cat sdk-metadata/objc-declared-for-overriding.txt; printf 'NSColor\t-\trecaulkStale\tno recipe declares it\n'; } \
  >"$d/objc-declared-for-overriding.txt"
if OVR="$d/objc-declared-for-overriding.txt" audit --recipes sdk-metadata/recipes.json >"$d/s" 2>&1; then
  bad "stale_entry: a listed entry no recipe declares passed"
else
  grep -qx 'NSColor - recaulkStale stale:objc-declared-for-overriding.txt' "$d/s" || bad "stale_entry: $(cat "$d/s")"
fi

echo "== marked"
python3 -I build/objc-provider-gate.py --marked --sdk "$SDK" --providers src/objc/providers.json \
  --recipes sdk-metadata/recipes.json --profiles sdk-metadata/profiles.json >"$d/m" 2>&1 \
  || bad "marked: $(head -4 "$d/m")"
grep -q '^NSColor + secondaryLabelColor ' "$d/m" || bad "marked: no NSColor + secondaryLabelColor"
if grep -q '^NSColor + labelColor ' "$d/m"; then bad "marked: lists the provided labelColor"; fi

echo "== lists_disjoint"
grep -v '^#' "$IMPL" | head -1 >"$d/dup.txt"
cat sdk-metadata/objc-declared-for-overriding.txt "$d/dup.txt" >"$d/ovr.txt"
if OVR="$d/ovr.txt" audit --recipes sdk-metadata/recipes.json >"$d/f" 2>&1; then
  bad "lists_disjoint: an entry in both lists passed"
else
  grep -q 'is both declared for overriding and implemented by 10.9' "$d/f" || bad "lists_disjoint: $(cat "$d/f")"
fi
printf 'NSColor\t+\tlabelColor\tprovided\n' >"$d/prov.txt"
if IMP="$d/prov.txt" audit --recipes sdk-metadata/recipes.json >"$d/g" 2>&1; then
  bad "lists_disjoint: a provided declaration listed as implemented by 10.9 passed"
else
  grep -q 'NSColor + labelColor is both implemented by 10.9 and provided' "$d/g" || bad "lists_disjoint: $(cat "$d/g")"
fi

for c in /usr/local/mavergreen/clang22/bin/clang /usr/local/mavergreen/clang22-cross/bin/clang; do
  [ -x "$c" ] && CLANG22=$c && break
done
[ -n "${CLANG22:-}" ] || { echo "FAIL: no installed clang22"; exit 1; }
# platform: Foundation and AppKit only, never librecaulk-objc.a, so a Recaulk provider cannot make an entry pass
"$CLANG22" --no-default-config -arch x86_64 -mmacosx-version-min=10.9 -Wall -Werror -isysroot "$SDK" \
  tests/c/objc_implemented_by_109.c -framework Foundation -framework AppKit -lobjc -o "$(tbin implemented)" \
  2>"$d/e" \
  || { bad "implemented_by_10.9: does not build: $(head -4 "$d/e")"; }
check_loads "$(tbin implemented)" || fail=1
[ "$fail" = 0 ] || exit 1
fi
runtime_half

echo "== implemented_by_10.9"
[ -n "$(entries "$IMPL")" ] || { echo "FAIL: implemented_by_10.9: $IMPL lists nothing"; exit 1; }
# platform: the check sees the process's classes, so a method injected into it (a MIP bundle, say) would pass as
#   10.9's own; the CI guest loads none
# shellcheck disable=SC2046
out="$("$(tbin implemented)" $(entries "$IMPL"))" \
  || { echo "FAIL: implemented_by_10.9: 10.9 lacks a listed method:"; echo "$out"; exit 1; }
# platform: the negative control -- a selector 10.9 lacks is named, so the check above can fail
for k in - +; do
  if out="$("$(tbin implemented)" NSProcessInfo "$k" recaulkAuditProbe)"; then
    echo "FAIL: implemented_by_10.9: NSProcessInfo $k recaulkAuditProbe was found"; exit 1
  fi
  [ "$out" = "missing: NSProcessInfo $k recaulkAuditProbe" ] \
    || { echo "FAIL: implemented_by_10.9: control said: $out"; exit 1; }
done
[ "$fail" = 0 ] && echo "objc-provider-audit: ok"
exit "$fail"
