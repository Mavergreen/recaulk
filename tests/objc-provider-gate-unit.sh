#!/bin/sh
# platform: host-agnostic -- python3 only; runs build/objc-provider-gate.py's locator on tiny fixtures, no SDK
# spec: build/objc-provider-gate.py -- locates, in a recipe's replacement text, each declaration Recaulk provides, by
#       its enclosing class (a protocol's namesake method is not the class's), applying replacements as
#       recaulk-materialize does (old occurs exactly once)
set -eu
cd "$(dirname "$0")/.."
F=tests/fixtures/objc-gate
python3 -I - "$PWD/build/objc-provider-gate.py" "$F" <<'PY'
import importlib.util, json, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("gate", sys.argv[1])
g = importlib.util.module_from_spec(spec)
spec.loader.exec_module(g)
f = sys.argv[2]
provided = g.load_provided(f + "/providers.json")
recipe = json.load(open(f + "/recipe.json"))["recipes"][0]
header = open(f + "/header.h").read()
decls = g.locate(header, recipe, provided)
by = {d[4]: d for d in decls}
bad = []
def check(name, ok):
    print(("ok " if ok else "FAIL ") + name)
    if not ok:
        bad.append(name)
d = by.get("labelColor")
check("class_property_found", bool(d) and d[2:] == ("NSColor", "+", "labelColor", "__recaulk_objc_activate_color", True))
check("protocol_namesake_not_gated", "accessibilityFrame" not in by)
d = by.get("secondaryLabelColor")
check("availability_is_not_plain", bool(d) and d[6] is False)
d = by.get("timerWithTimeInterval:repeats:block:")
check("multiword_selector", bool(d) and d[2] == "NSTimer" and d[3] == "+")
check("group_of", g.group_of("__recaulk_objc_activate") == "main"
      and g.group_of("__recaulk_objc_activate_graphics_context") == "graphics_context")
dup = dict(recipe, replacements=recipe["replacements"] + [recipe["replacements"][0]])
try:
    g.locate(header, dup, provided)
    check("overlap_is_an_error", False)
except g.GateError:
    check("overlap_is_an_error", True)

# platform: Objective-C -- the small cases below build their header, replacements and provided set inline
def loc(header, reps, prov):
    return g.locate(header, {"id": "t", "replacements": reps}, prov)
def add(old, new):
    return {"old": old, "new": new}
def sels(decls):
    return sorted(d[4] for d in decls)
IF = "@interface C : NSObject\n@end\n"
def in_c(*lines):
    return loc(IF, [add("@interface C : NSObject\n", "@interface C : NSObject\n" + "".join(l + "\n" for l in lines))],
               PROV)
R = "__recaulk_objc_activate_t"
PROV = {("C", k, s): R for k, s in [
    ("-", "a"), ("-", "isB"), ("-", "setC:"), ("-", "setD:"), ("-", "handler"), ("-", "cb"), ("-", "e"),
    ("-", "setE:"), ("-", "dd"), ("+", "f"), ("+", "setF:"), ("-", "kept"), ("-", "fresh"), ("-", "ro"),
    ("-", "setRo:"), ("-", "viaSetter"), ("-", "customSet:"), ("-", "g"), ("-", "setG:")]}
for name, line, plain in [
        ("plain_swift_name", "- (void)a NS_SWIFT_NAME(x());", True),
        ("plain_returns_retained", "- (id)a NS_RETURNS_RETAINED;", True),
        ("plain_other_attribute", "- (void)a __attribute__((unused));", True),
        ("not_plain_availability", "- (void)a __attribute__((availability(macosx,introduced=10.10)));", False),
        ("not_plain_api_available", "- (void)a API_AVAILABLE(macos(10.10));", False),
        ("not_plain_api_deprecated", "- (void)a API_DEPRECATED(\"x\", macos(10.9, 10.12));", False),
        ("not_plain_api_unavailable", "- (void)a API_UNAVAILABLE(ios);", False),
        ("not_plain_ns_available", "- (void)a NS_AVAILABLE_MAC(10_10);", False),
        ("not_plain_ns_deprecated", "- (void)a NS_DEPRECATED_MAC(10_6, 10_9);", False),
        ("not_plain_ns_class_available", "- (void)a NS_CLASS_AVAILABLE(10_10, 8_0);", False)]:
    d = in_c(line)
    check(name, len(d) == 1 and d[0][6] is plain)

check("property_getter", sels(in_c("@property (readonly, getter=isB) BOOL b;")) == ["isB"])
check("property_readwrite_provides_setter",
      sels(in_c("@property (copy) NSString *c;")) == ["setC:"])
check("property_custom_setter", sels(in_c("@property (setter=customSet:, readonly) int viaSetter;")) == ["customSet:", "viaSetter"])
check("property_readonly_no_setter", sels(in_c("@property (readonly) int ro;")) == ["ro"])
check("property_class_setter_kind", [(d[3], d[4]) for d in in_c("@property (class) int f;")] == [("+", "f"), ("+", "setF:")])
check("property_block", sels(in_c("@property (copy) void (^handler)(int);")) == ["handler"])
check("property_function_pointer", sels(in_c("@property (assign) int (*cb)(int);")) == ["cb"])
check("property_getter_keeps_setter_name", sels(in_c("@property (getter=isG) int g;")) == ["setG:"])

kept = "- (void)kept;\n"
d = loc("@interface C : NSObject\n" + kept + "@end\n",
        [add(kept, kept + "- (void)fresh;\n")], PROV)
check("retained_old_text_not_added", sels(d) == ["fresh"])

hdr = "@interface C : NSObject\n/* @end */\n- (void)x;\n@end\n"
d = loc(hdr, [add("- (void)x;\n", "- (void)x;\n- (void)a; // @end\n")], PROV)
check("end_in_comment", sels(d) == ["a"])

hdr = "@interface C : NSObject\n- (void)x;\n@end\n"
d = loc(hdr, [add("- (void)x;\n", "- (void)x;\n/* a comment\n@end\n- (void)a;\n*/\n- (void)fresh;\n")], PROV)
check("end_and_method_in_block_comment", sels(d) == ["fresh"])
for name, mark in [
        ("osx_available_starting", "__OSX_AVAILABLE_STARTING(__MAC_10_10, __IPHONE_NA)"),
        ("osx_available_but_deprecated", "__OSX_AVAILABLE_BUT_DEPRECATED(__MAC_10_6, __MAC_10_9, __IPHONE_NA, __IPHONE_NA)"),
        ("osx_available_general", "__OSX_AVAILABLE(10.10)"),
        ("ios_available", "__IOS_AVAILABLE(8.0)"),
        ("dunder_api_available", "__API_AVAILABLE(macos(10.10))"),
        ("dunder_api_deprecated", "__API_DEPRECATED(\"x\", macos(10.6, 10.9))"),
        ("available_mac_os_x_version", "AVAILABLE_MAC_OS_X_VERSION_10_10_AND_LATER"),
        ("deprecated_attribute", "DEPRECATED_ATTRIBUTE"),
        ("deprecated_in_mac_os_x_version", "DEPRECATED_IN_MAC_OS_X_VERSION_10_9_AND_LATER")]:
    d = in_c("- (void)a " + mark + ";")
    check("not_plain_" + name, len(d) == 1 and d[0][6] is False)

for name, mark in [
        ("osx_available_starting", "__OSX_AVAILABLE_STARTING(__MAC_10_10, __IPHONE_NA)"),
        ("dunder_api_available", "__API_AVAILABLE(macos(10.10))"),
        ("deprecated_attribute", "DEPRECATED_ATTRIBUTE"),
        ("available_mac_os_x_version", "AVAILABLE_MAC_OS_X_VERSION_10_10_AND_LATER")]:
    d = in_c("@property (readonly) int ro " + mark + ";")
    check("property_marker_" + name, len(d) == 1 and d[0][4] == "ro" and d[0][6] is False)

check("namesake_reverse_control",
      loc("@interface NSView : NSObject\n@end\n",
          [add("@interface NSView : NSObject\n", "@interface NSView : NSObject\n- (NSRect)accessibilityFrame;\n")],
          {("NSAccessibility", "-", "accessibilityFrame"): R}) == [])
# platform: Drydock -- the real providers.json has an own-absent group with no class; it provides no declaration
real = g.load_provided("src/objc/providers.json")
check("load_provided_real_file", ("NSColor", "+", "labelColor") in real and real[("NSColor", "+", "labelColor")] == "__recaulk_objc_activate_color")
sys.exit(1 if bad else 0)
PY
