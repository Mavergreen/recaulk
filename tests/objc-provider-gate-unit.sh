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
        ("plain_api_deprecated", "- (void)a API_DEPRECATED(\"x\", macos(10.9, 10.12));", True),
        ("plain_api_unavailable_ios", "- (void)a API_UNAVAILABLE(ios);", True),
        ("not_plain_api_unavailable_macos", "- (void)a API_UNAVAILABLE(macos);", False),
        ("not_plain_ns_available", "- (void)a NS_AVAILABLE_MAC(10_10);", False),
        ("plain_ns_deprecated", "- (void)a NS_DEPRECATED_MAC(10_6, 10_9);", True),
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
for name, mark, marked in [
        ("osx_available_starting", "__OSX_AVAILABLE_STARTING(__MAC_10_10, __IPHONE_NA)", True),
        ("osx_available_but_deprecated", "__OSX_AVAILABLE_BUT_DEPRECATED(__MAC_10_6, __MAC_10_9, __IPHONE_NA, __IPHONE_NA)", False),
        ("osx_available_general", "__OSX_AVAILABLE(10.10)", True),
        ("ios_available", "__IOS_AVAILABLE(8.0)", False),
        ("dunder_api_available", "__API_AVAILABLE(macos(10.10))", True),
        ("dunder_api_deprecated", "__API_DEPRECATED(\"x\", macos(10.6, 10.9))", False),
        ("available_mac_os_x_version", "AVAILABLE_MAC_OS_X_VERSION_10_10_AND_LATER", True),
        ("deprecated_attribute", "DEPRECATED_ATTRIBUTE", False),
        ("deprecated_in_mac_os_x_version", "DEPRECATED_IN_MAC_OS_X_VERSION_10_9_AND_LATER", False)]:
    d = in_c("- (void)a " + mark + ";")
    check(("not_plain_" if marked else "plain_") + name, len(d) == 1 and d[0][6] is (not marked))

# spec: the design's "Audit" -- "marked" has one definition, post109_marked: the locator's plain and the audit agree, so
#       a provided declaration whose only marker is a 10.9-or-earlier availability, a deprecation, or another
#       platform's availability is gated, not left plain-looking and unmarked
for name, mark in [("ns_available_10_9", "NS_AVAILABLE_MAC(10_9)"),
                   ("ns_deprecated_only", "NS_DEPRECATED_MAC(10_6, 10_9)"),
                   ("deprecated_attribute_only", "DEPRECATED_ATTRIBUTE"),
                   ("api_available_ios_only", "API_AVAILABLE(ios(8.0))")]:
    d = in_c("- (void)a " + mark + ";")
    gated_new = g.gate(IF, {"id": "t", "replacements": [add("@interface C : NSObject\n", "@interface C : NSObject\n- (void)a " + mark + ";\n")]}, PROV)
    check("gated_" + name, len(d) == 1 and d[0][6] is True and "- (void)a " + mark + " __RECAULK_OBJC_GATE_t;" in gated_new["replacements"][0]["new"])

# spec: the design's "Audit" -- every spelling clang treats as introduced after 10.9, or unavailable on macOS, is marked
#       (a deprecation macro's first argument is the introduction); an introduction at 10.9 or earlier is not
for name, mark, marked in [
        ("ns_deprecated_mac_1010", "NS_DEPRECATED_MAC(10_10, 10_12)", True),
        ("ns_deprecated_mac_1010_msg", "NS_DEPRECATED_MAC(10_10, 10_12, \"use b\")", True),
        ("ns_deprecated_1010", "NS_DEPRECATED(10_10, 10_12, 2_0, 8_0)", True),
        ("ns_class_deprecated_1010", "NS_CLASS_DEPRECATED(10_10, 10_12, 2_0, 8_0)", True),
        ("ns_class_deprecated_mac_1010", "NS_CLASS_DEPRECATED_MAC(10_11, 10_12)", True),
        ("ns_available_mac_na", "NS_AVAILABLE_MAC(NA)", True),
        ("ns_deprecated_mac_na", "NS_DEPRECATED_MAC(NA, NA)", True),
        ("ns_deprecated_na", "NS_DEPRECATED(NA, NA, 2_0, 8_0)", True),
        ("ns_available_na", "NS_AVAILABLE(NA, 8_0)", True),
        ("ns_class_available_na", "NS_CLASS_AVAILABLE(NA, 8_0)", True),
        ("osx_available_1010", "__OSX_AVAILABLE(10.10)", True),
        ("osx_available_mac_1010", "__OSX_AVAILABLE(__MAC_10_10)", True),
        ("osx_unavailable", "__OSX_UNAVAILABLE", True),
        ("api_available_macos_1010", "API_AVAILABLE(macos(10.10))", True),
        ("dunder_api_unavailable_macos", "__API_UNAVAILABLE(macos)", True),
        ("api_unavailable_macos", "API_UNAVAILABLE(macos)", True),
        ("ns_unavailable", "NS_UNAVAILABLE", True),
        ("ns_deprecated_mac_109", "NS_DEPRECATED_MAC(10_9, 10_12)", False),
        ("ns_deprecated_mac_100", "NS_DEPRECATED_MAC(10_0, 10_9)", False),
        ("ns_deprecated_109", "NS_DEPRECATED(10_9, 10_12, 2_0, 8_0)", False),
        ("ns_class_deprecated_109", "NS_CLASS_DEPRECATED(10_9, 10_12, 2_0, 8_0)", False),
        ("ns_available_mac_109", "NS_AVAILABLE_MAC(10_9)", False),
        ("ns_available_109_ios", "NS_AVAILABLE(10_9, 7_0)", False),
        ("osx_available_109", "__OSX_AVAILABLE(10.9)", False),
        ("osx_available_mac_109", "__OSX_AVAILABLE(__MAC_10_9)", False),
        ("api_available_macos_109", "API_AVAILABLE(macos(10.9))", False),
        ("api_unavailable_ios", "API_UNAVAILABLE(ios)", False),
        ("ns_deprecated_ios", "NS_DEPRECATED_IOS(2_0, 8_0)", False)]:
    d = in_c("- (void)a " + mark + ";")
    check(("spelling_marked_" if marked else "spelling_plain_") + name, len(d) == 1 and d[0][6] is (not marked))

# a provided declaration inside an @interface marked at 10.10 or later is marked, as the audit counts it
for name, head, marked in [("block_marker_alone_on_line", "NS_CLASS_AVAILABLE(10_10, 8_0)\n@interface C : NSObject\n", True),
                           ("block_marker_on_interface_line", "@interface C : NSObject NS_CLASS_AVAILABLE(10_10, 8_0)\n", True),
                           ("block_marker_109_is_not_marked", "NS_CLASS_AVAILABLE(10_9, 8_0)\n@interface C : NSObject\n", False),
                           ("block_marker_unrelated_line_before", "- (void)q NS_AVAILABLE_MAC(10_10);\n@interface C : NSObject\n", False)]:
    d = loc("@interface C : NSObject\n@end\n", [add("@interface C : NSObject\n", head + "- (void)a;\n")], PROV)
    check(name, len(d) == 1 and d[0][6] is (not marked))

for name, mark in [
        ("osx_available_starting", "__OSX_AVAILABLE_STARTING(__MAC_10_10, __IPHONE_NA)"),
        ("dunder_api_available", "__API_AVAILABLE(macos(10.10))"),
        ("available_mac_os_x_version", "AVAILABLE_MAC_OS_X_VERSION_10_10_AND_LATER")]:
    d = in_c("@property (readonly) int ro " + mark + ";")
    check("property_marker_" + name, len(d) == 1 and d[0][4] == "ro" and d[0][6] is False)

check("namesake_reverse_control",
      loc("@interface NSView : NSObject\n@end\n",
          [add("@interface NSView : NSObject\n", "@interface NSView : NSObject\n- (NSRect)accessibilityFrame;\n")],
          {("NSAccessibility", "-", "accessibilityFrame"): R}) == [])
# spec: the design's "Gating a declaration" and "Referencing the roots" -- a plain provided declaration gets the
#       group's gate macro before its semicolon; the first replacement carries, per group, the guarded gate
#       definition and the guarded root reference; availability-marked declarations are untouched; gating twice
#       changes nothing
def prelude(group, root):
    return ("#ifndef __RECAULK_OBJC_GATE_%(g)s\n"
            "#if !defined(RECAULK_OBJC_PROVIDER_%(g)s) && !defined(RECAULK_OBJC_PROVIDERS)\n"
            "#define __RECAULK_OBJC_GATE_%(g)s __attribute__((unavailable( \\\n"
            "  \"Recaulk provides this on 10.9 in librecaulk-objc.a: define RECAULK_OBJC_PROVIDER_%(g)s and link \" \\\n"
            "  \"librecaulk-objc.a with -Wl,-u,_%(r)s\")))\n"
            "#else\n"
            "#define __RECAULK_OBJC_GATE_%(g)s\n"
            "#endif\n"
            "#endif\n"
            "#if (defined(RECAULK_OBJC_PROVIDER_%(g)s) || defined(RECAULK_OBJC_PROVIDERS)) && !defined(__RECAULK_OBJC_ROOT_%(g)s) && !defined(__swift__)\n"
            "#define __RECAULK_OBJC_ROOT_%(g)s\n"
            "#ifdef __cplusplus\n"
            "extern \"C\" {\n"
            "#endif\n"
            "extern void %(r)s(void);\n"
            "#ifdef __cplusplus\n"
            "}\n"
            "#endif\n"
            "static void (*const __recaulk_objc_root_%(g)s)(void) __attribute__((used)) = %(r)s;\n"
            "#endif\n") % {"g": group, "r": root}
gated = g.gate(header, recipe, provided)
new0 = gated["replacements"][0]["new"]
check("gate_marks_plain", "*labelColor __RECAULK_OBJC_GATE_color;\n" in new0
      and new0.startswith(prelude("color", "__recaulk_objc_activate_color")))
check("gate_message_verbatim", "\"Recaulk provides this on 10.9 in librecaulk-objc.a: define RECAULK_OBJC_PROVIDER_color and link \" \\\n"
      "  \"librecaulk-objc.a with -Wl,-u,___recaulk_objc_activate_color\")))\n" in new0
      and "Recaulk provides this on 10.9 in librecaulk-objc.a: define RECAULK_OBJC_PROVIDER_color and link "
          "librecaulk-objc.a with -Wl,-u,___recaulk_objc_activate_color" in new0.replace("\" \\\n  \"", ""))
check("gate_root_has_c_linkage", "#ifdef __cplusplus\nextern \"C\" {\n#endif\nextern void __recaulk_objc_activate_color(void);\n#ifdef __cplusplus\n}\n#endif\n" in new0)
check("gate_skips_marked", "secondaryLabelColor __attribute__((availability(macosx,introduced=10.10)));\n" in new0
      and "secondaryLabelColor __RECAULK" not in new0)
check("gate_idempotent", g.gate(header, gated, provided) == gated)
check("gate_leaves_old_and_other_keys", [r["old"] for r in gated["replacements"]] == [r["old"] for r in recipe["replacements"]]
      and gated["id"] == recipe["id"] and gated["header"] == recipe["header"])
check("gate_one_prelude_per_group", new0.count("#define __RECAULK_OBJC_GATE_color ") == 1
      and sum(r["new"].count("#define __RECAULK_OBJC_GATE_timer ") for r in gated["replacements"]) == 1
      and "timerWithTimeInterval:(NSTimeInterval)i repeats:(BOOL)r block:(void (^)(NSTimer *))b __RECAULK_OBJC_GATE_timer;" in gated["replacements"][2]["new"])

P2 = {("C", "-", "a"): "__recaulk_objc_activate", ("C", "+", "b:extra:"): "__recaulk_objc_activate_color"}
h2 = "@interface C : NSObject\n@end\n"
r2 = {"id": "t", "replacements": [add("@interface C : NSObject\n", "@interface C : NSObject\n- (void)a;\n+ (void)b:(int)x\n    extra:(int)y;\n")]}
g2 = g.gate(h2, r2, P2)["replacements"][0]["new"]
check("gate_two_groups", g2.count("#define __RECAULK_OBJC_GATE_main\n") == 1 and g2.count("#define __RECAULK_OBJC_GATE_color\n") == 1
      and g2.count("extern void __recaulk_objc_activate(void);") == 1 and g2.count("extern void __recaulk_objc_activate_color(void);") == 1
      and "-Wl,-u,___recaulk_objc_activate\")))" in g2 and "RECAULK_OBJC_PROVIDER_main" in g2
      and "- (void)a __RECAULK_OBJC_GATE_main;\n" in g2 and "extra:(int)y __RECAULK_OBJC_GATE_color;\n" in g2)

# the getter and setter of a readwrite property are one declaration line: gated once
P3 = {("C", "-", "c"): "__recaulk_objc_activate_color", ("C", "-", "setC:"): "__recaulk_objc_activate_color"}
r3 = {"id": "t", "replacements": [add("@interface C : NSObject\n", "@interface C : NSObject\n@property (copy) NSString *c;\n")]}
g3 = g.gate(h2, r3, P3)["replacements"][0]["new"]
check("gate_dedupes_property_accessors", g3.count("*c __RECAULK_OBJC_GATE_color;") == 1 and g3.count("__RECAULK_OBJC_GATE_color;") == 1)

# a recipe with nothing to gate is returned as it was, with no prelude
r4 = {"id": "t", "replacements": [add("@interface C : NSObject\n", "@interface C : NSObject\n- (void)zzz;\n")]}
check("gate_nothing_to_gate", g.gate(h2, r4, P2) == r4)

# a recipe whose declarations are all gated already, but which lacks its prelude, still gets one (and is then idempotent)
r4b = {"id": "t", "replacements": [add("@interface C : NSObject\n", "@interface C : NSObject\n- (void)a __RECAULK_OBJC_GATE_main;\n")]}
g4b = g.gate(h2, r4b, P2)
check("gate_pregated_without_prelude_gets_one", g4b != r4b and g4b["replacements"][0]["new"].startswith("#ifndef __RECAULK_OBJC_GATE_main")
      and g4b["replacements"][0]["new"].count("__RECAULK_OBJC_GATE_main;") == 1 and g.gate(h2, g4b, P2) == g4b)

# the earliest replacement carries the prelude; inside an @interface (an extern is not valid there) its old text
# widens back to the @interface line, and the widened recipe still applies
h5 = "@interface C : NSObject\n- (void)x;\n@end\n@interface D : NSObject\n@end\n"
r5 = {"id": "t", "replacements": [add("@interface D : NSObject\n", "@interface D : NSObject\n"), add("- (void)x;\n", "- (void)x;\n- (void)a;\n")]}
g5 = g.gate(h5, r5, P2)["replacements"]
check("gate_prelude_widens_inside_block", g5[1]["old"] == "@interface C : NSObject\n- (void)x;\n" and g5[0] == r5["replacements"][0]
      and g5[1]["new"].startswith("#ifndef __RECAULK_OBJC_GATE_main") and g5[1]["new"].endswith("@interface C : NSObject\n- (void)x;\n- (void)a __RECAULK_OBJC_GATE_main;\n")
      and g.apply(h5, {"id": "t", "replacements": g5})[0].count("@interface C") == 1
      and g.gate(h5, {"id": "t", "replacements": g5}, P2) == {"id": "t", "replacements": g5})

# the roots are file-scope: an earliest replacement inside an enum body, or inside an #if that closes before the
# gated declaration, cannot carry them
def gate_error(h, reps):
    try:
        g.gate(h, {"id": "scope-v1", "replacements": reps}, P2)
        return None
    except g.GateError as e:
        return str(e)
h6 = "enum {\n  A,\n};\n@interface C : NSObject\n- (void)x;\n@end\n"
e6 = gate_error(h6, [add("  A,\n", "  A,\n  B,\n"), add("- (void)x;\n", "- (void)x;\n- (void)a;\n")])
check("gate_error_inside_braces", e6 is not None and "scope-v1" in e6)
h7 = "#if FOO\n- (void)y;\n#endif\n@interface C : NSObject\n- (void)x;\n@end\n"
e7 = gate_error(h7, [add("- (void)y;\n", "- (void)y;\n- (void)z;\n"), add("- (void)x;\n", "- (void)x;\n- (void)a;\n")])
check("gate_error_inside_if", e7 is not None and "scope-v1" in e7)
h8 = "#if FOO\n#endif\n@interface C : NSObject\n- (void)x;\n@end\n"
check("gate_ok_after_closed_if", gate_error(h8, [add("- (void)x;\n", "- (void)x;\n- (void)a;\n")]) is None)

h9 = "#ifndef NSFOO_H\n#define NSFOO_H\n@interface C : NSObject\n- (void)x;\n@end\n#endif\n"
r9 = [add("- (void)x;\n", "- (void)x;\n- (void)a;\n")]
check("gate_ok_inside_include_guard", gate_error(h9, r9) is None)
check("gate_ok_inside_objc2_if", gate_error("#if __OBJC2__\n@interface C : NSObject\n- (void)x;\n@end\n#endif\n", r9) is None)
h10 = "#if FOO\n- (void)y;\n#else\n- (void)w;\n#endif\n@interface C : NSObject\n- (void)x;\n@end\n"
e10 = gate_error(h10, [add("- (void)y;\n", "- (void)y;\n- (void)z;\n"), add("- (void)x;\n", "- (void)x;\n- (void)a;\n")])
check("gate_error_if_closes_before_gated", e10 is not None and "scope-v1" in e10)
h11 = "#if FOO\n@interface C : NSObject\n- (void)x;\n@end\n#else\n@interface C : NSObject\n- (void)q;\n@end\n#endif\n"
e11 = gate_error(h11, [add("- (void)x;\n", "- (void)x;\n- (void)a;\n"), add("- (void)q;\n", "- (void)q;\n- (void)a;\n")])
check("gate_error_else_before_gated", e11 is not None and "scope-v1" in e11)

# platform: Drydock -- the real providers.json has an own-absent group with no class; it provides no declaration
real = g.load_provided("src/objc/providers.json")
check("load_provided_real_file", ("NSColor", "+", "labelColor") in real and real[("NSColor", "+", "labelColor")] == "__recaulk_objc_activate_color")

# the CLI: rewrites the named recipes as v-next entries and prints old -> new
import os, subprocess, tempfile
td = tempfile.mkdtemp()
os.makedirs(td + "/sdk")
open(td + "/sdk/header.h", "w").write(header)
cr = dict(recipe, id="fixture-v1")
json.dump({"schema": 1, "recipes": [cr]}, open(td + "/recipes.json", "w"))
cli = [sys.executable, "-I", sys.argv[1], "--sdk", td + "/sdk", "--providers", f + "/providers.json", "--recipes", td + "/recipes.json"]
run = subprocess.run(cli + ["--ids", "fixture-v1"], capture_output=True, text=True)
after = json.load(open(td + "/recipes.json"))["recipes"]
check("cli_appends_v_next", run.returncode == 0 and run.stdout == "fixture-v1 -> fixture-v2\n" and [r["id"] for r in after] == ["fixture-v1", "fixture-v2"]
      and after[0] == cr and after[1]["replacements"] == gated["replacements"])
run = subprocess.run(cli + ["--ids", "fixture-v2"], capture_output=True, text=True)
check("cli_already_gated_is_a_no_op", run.returncode == 0 and run.stdout == "" and len(json.load(open(td + "/recipes.json"))["recipes"]) == 2)
# a no-op run leaves recipes.json as it was, byte for byte and not even rewritten
os.utime(td + "/recipes.json", (1, 1))
run = subprocess.run(cli + ["--ids", "fixture-v2"], capture_output=True, text=True)
check("cli_no_op_does_not_rewrite", run.returncode == 0 and os.stat(td + "/recipes.json").st_mtime == 1)
run = subprocess.run(cli + ["--ids", "nope-v1"], capture_output=True, text=True)
check("cli_unknown_id_fails", run.returncode == 1 and run.stderr.startswith("objc-provider-gate: ") and run.stdout == "")
sys.exit(1 if bad else 0)
PY
