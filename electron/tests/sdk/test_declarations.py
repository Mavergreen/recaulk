# platform: host-agnostic
# spec: declarations.py -- a declaration that is wrong, unlisted or miscited never passes
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "declarations.py")
SDK = os.path.join(HERE, os.pardir, os.pardir, "sdk")
COMMIT = "0123456789abcdef0123456789abcdef01234567"
VERSION = "9625.2.8.11.9.3"
API = "Source/WebKit/UIProcess/API/Cocoa/"

# WebKit's own form at the commit
UPSTREAM = """/* - (void)notThis; */
#import <WebKit/WKFoundation.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif
NS_ASSUME_NONNULL_BEGIN
@class WKFrame;
typedef NS_ENUM(NSInteger, WKKind) {
    WKKindOne,
    WKKindTwo WK_API_AVAILABLE(macos(11.3), ios(14.5)),
} WK_API_AVAILABLE(macos(10.10), ios(8.0));
WK_EXTERN NSString * const WKThingName WK_API_AVAILABLE(macos(10.11));

WK_SWIFT_UI_ACTOR
@protocol WKThingDelegate <NSObject>
@required
- (void)thingMust:(WKThing *)thing;
@optional
/*! @abstract Says "http://" and // too. */
- (void)thing:(WKThing *)thing ask:(WK_SWIFT_UI_ACTOR void (^)(NSString * _Nullable answer))handler WK_SWIFT_ASYNC(2) WK_API_AVAILABLE(macos(12.0), ios(15.0));
@end

WK_CLASS_AVAILABLE(macos(10.10), ios(8.0))
#if TARGET_OS_IPHONE
@interface WKThing : UIView
#else
@interface WKThing : NSView
#endif
@property (nullable, nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, copy) NSArray<WKFrame *> *frames;
- (nullable WKFrame *)frameAtIndex:(NSInteger)index;
+ (WKThing *)thingNamed:(NSString *)name NS_SWIFT_NAME(thing(name:));
@end
NS_ASSUME_NONNULL_END
"""
UPSTREAM_PRIVATE = """NS_ASSUME_NONNULL_BEGIN
@interface WKThing (WKPrivate)
@property (nonatomic, readonly) pid_t _pid;
- (void)_close;
- (BOOL)_tryClose WK_API_AVAILABLE(macos(10.15.4), ios(13.4));
@end
NS_ASSUME_NONNULL_END
"""
# Aqua WebKit's installed form, rewritten for old SDKs
INSTALLED = (UPSTREAM.replace("@property (nullable, ", "@property (WK_NULLABLE_PROPERTY ")
             .replace("- (nullable WKFrame", "- (WK_NULLABLE WKFrame").replace("NSArray<WKFrame *>", "WK_ARRAY(WKFrame *)"))
OURS = """#import <Cocoa/Cocoa.h>
#pragma clang assume_nonnull begin
@class WKFrame, WKThing;
typedef NS_ENUM(NSInteger, WKKind) {
    WKKindOne,
    WKKindTwo,
};
extern NSString * const WKThingName;

@protocol WKThingDelegate <NSObject>
@required
- (void)thingMust:(WKThing *)thing;
@optional
- (void)thing:(WKThing *)thing ask:(void (^)(NSString * _Nullable answer))handler;
@end

@interface WKThing : NSView
@property (nullable, nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, copy) NSArray *frames;
- (nullable WKFrame *)frameAtIndex:(NSInteger)index;
+ (WKThing *)thingNamed:(NSString *)name;
@end
#pragma clang assume_nonnull end
"""
OURS_PRIVATE = """#import <WebKit/WKThing.h>
#pragma clang assume_nonnull begin
@interface WKThing (WKPrivate)
- (void)_close;
@end
#pragma clang assume_nonnull end
"""
SPI = "| Selector |\n|---|\n| `-[WKThing _close]` | `WKThingPrivate.h` |\n\nIn prose, `-[WKThing _tryClose]`.\n"


def write(path, text):
    if not os.path.isdir(os.path.dirname(path)):
        os.makedirs(os.path.dirname(path))
    with open(path, "w") as f:
        f.write(text)


class Case(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="sdk-declarations.")
        self.addCleanup(shutil.rmtree, self.root)
        self.sdk = os.path.join(self.root, "sdk")
        self.source = os.path.join(self.root, "source")
        self.installed = os.path.join(self.root, "installed")
        self.put(OURS, "WKThing.h")
        self.put(OURS_PRIVATE, "WKThingPrivate.h")
        write(os.path.join(self.sdk, "SPI.md"), SPI)
        write(os.path.join(self.source, API, "WKThing.h"), UPSTREAM)
        write(os.path.join(self.source, API, "WKThingPrivate.h"), UPSTREAM_PRIVATE)
        write(os.path.join(self.installed, "WKThing.h"), INSTALLED)
        self.record()

    def put(self, text, name):
        write(os.path.join(self.sdk, "include", "WebKit", name), text)

    def tool(self, *args):
        p = subprocess.Popen([sys.executable, "-B", SCRIPT] + list(args), stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT)
        out = p.communicate()[0].decode()
        return p.returncode, out

    def record(self):
        status, out = self.tool("record", self.sdk, "--source", self.source, "--commit", COMMIT,
                                "--version", VERSION)
        self.assertEqual(status, 0, out)

    def entries(self):
        with open(os.path.join(self.sdk, "sources.json")) as f:
            return json.load(f)

    def save(self, entries):
        write(os.path.join(self.sdk, "sources.json"), json.dumps(entries))

    def entry(self, entries, name):
        found = [e for e in entries if e["name"] == name]
        self.assertEqual(len(found), 1, name)
        return found[0]

    def passes(self, *args):
        status, out = self.tool("check", self.sdk, *args)
        self.assertEqual(status, 0, out)

    def fails(self, words, *args):
        status, out = self.tool("check", self.sdk, *args)
        self.assertEqual(status, 1, out)
        self.assertIn("FAIL: ", out)
        for word in words:
            self.assertIn(word, out)

    def change(self, old, new, text=OURS, name="WKThing.h"):
        self.assertIn(old, text)
        self.put(text.replace(old, new), name)

    def test_right_declarations_pass_every_check(self):
        self.passes()
        self.passes("--source", self.source)
        self.passes("--installed", self.installed)

    def test_an_entry_has_the_plans_fields_and_the_line_of_the_declaration(self):
        entries = self.entries()
        for e in entries:
            self.assertEqual(sorted(e), ["commit", "header", "line", "name", "sha256"])
        e = self.entry(entries, "+[WKThing thingNamed:]")
        self.assertEqual(e["header"], API + "WKThing.h")
        self.assertIn("thingNamed:", UPSTREAM.splitlines()[e["line"] - 1])
        self.assertIn("NSView", UPSTREAM.splitlines()[self.entry(entries, "@interface WKThing")["line"] - 1])

    def test_a_planted_selector_with_no_entry(self):
        self.change("- (nullable WKFrame *)frameAtIndex", "- (void)planted:(id)x;\n- (nullable WKFrame *)frameAtIndex")
        self.fails(["-[WKThing planted:]", "sources.json"])

    def test_every_kind_of_declaration_needs_an_entry(self):
        for name in ("@interface WKThing", "@protocol WKThingDelegate", "WKKind", "WKThingName", "WKThing.title",
                     "-[WKThingDelegate thingMust:]"):
            self.record()
            entries = self.entries()
            entries.remove(self.entry(entries, name))
            self.save(entries)
            self.fails([name])

    def test_an_entry_for_nothing_we_declare(self):
        self.change("+ (WKThing *)thingNamed:(NSString *)name;\n", "")
        self.fails(["+[WKThing thingNamed:]"])

    def test_two_entries_or_two_declarations_of_one_name(self):
        entries = self.entries()
        self.save(entries + [entries[0]])
        self.fails([entries[0]["name"], "twice"])
        self.record()
        self.put(OURS, "WKOther.h")
        self.fails(["@interface WKThing", "twice"])

    def test_a_declaration_that_differs_needs_no_webkit_to_fail(self):
        for old, new, name in (
                ("(NSInteger)index", "(int)index", "-[WKThing frameAtIndex:]"),
                ("- (nullable WKFrame *)", "- (WKFrame *)", "-[WKThing frameAtIndex:]"),
                ("(nullable, nonatomic, readonly, copy) NSString", "(nullable, nonatomic, copy) NSString", "WKThing.title"),
                ("    WKKindOne,\n    WKKindTwo,", "    WKKindTwo,\n    WKKindOne,", "WKKind"),
                (": NSView", ": NSObject", "@interface WKThing"),
                ("NSString * _Nullable answer", "NSString *answer", "-[WKThingDelegate thing:ask:]"),
                ("@required\n", "@optional\n", "-[WKThingDelegate thingMust:]"),
                ("#pragma clang assume_nonnull begin\n", "", "WKThing.frames")):
            self.change(old, new)
            self.fails([name])

    def test_a_line_without_the_declaration_at_that_commit(self):
        entries = self.entries()
        self.entry(entries, "-[WKThing frameAtIndex:]")["line"] += 1
        self.save(entries)
        self.fails(["-[WKThing frameAtIndex:]", "WKThing.h:"], "--source", self.source)

    def test_a_wrong_declaration_whose_entry_agrees_with_it(self):
        entries = self.entries()
        self.change("(NSInteger)index", "(int)index")
        status, out = self.tool("hash", self.sdk, "-[WKThing frameAtIndex:]")
        self.assertEqual(status, 0, out)
        self.entry(entries, "-[WKThing frameAtIndex:]")["sha256"] = out.strip()
        self.save(entries)
        self.passes()
        self.fails(["-[WKThing frameAtIndex:]"], "--source", self.source)
        self.fails(["-[WKThing frameAtIndex:]"], "--installed", self.installed)

    def test_an_installed_header_that_lacks_or_changes_a_declaration(self):
        path = os.path.join(self.installed, "WKThing.h")
        write(path, INSTALLED.replace("+ (WKThing *)thingNamed:(NSString *)name NS_SWIFT_NAME(thing(name:));\n", ""))
        self.fails(["+[WKThing thingNamed:]"], "--installed", self.installed)
        write(path, INSTALLED.replace("(NSInteger)index", "(NSUInteger)index"))
        self.fails(["-[WKThing frameAtIndex:]"], "--installed", self.installed)

    def test_a_private_selector_that_spi_md_lacks(self):
        self.change("- (void)_close;", "- (void)_close;\n- (BOOL)_tryClose;", OURS_PRIVATE, "WKThingPrivate.h")
        self.record()
        self.fails(["-[WKThing _tryClose]", "SPI.md"])

    def test_a_private_property_is_looked_up_by_its_selector(self):
        self.change("- (void)_close;", "- (void)_close;\n@property (nonatomic, readonly) pid_t _pid;", OURS_PRIVATE,
                    "WKThingPrivate.h")
        self.record()
        self.fails(["-[WKThing _pid]", "SPI.md"])
        write(os.path.join(self.sdk, "SPI.md"), SPI + "| `-[WKThing _pid]` | x |\n")
        self.passes()

    def test_what_the_reader_cannot_read_is_refused(self):
        for planted in ("void planted(void);\n", "#if 1\n#endif\n", "#define X 1\n", "typedef int WKInt;\n"):
            self.change("@interface WKThing :", planted + "@interface WKThing :")
            self.fails(["WKThing.h"])

    def test_the_commit_is_one_full_hash(self):
        for commits in ([COMMIT[:8]], [COMMIT, "f" * 40]):
            entries = self.entries()
            for i, e in enumerate(entries):
                e["commit"] = commits[i % len(commits)]
            self.save(entries)
            self.fails(["commit"])
            self.record()

    def test_nothing_to_check_is_not_a_pass(self):
        shutil.rmtree(os.path.join(self.sdk, "include"))
        self.save([])
        self.fails([])

    def test_a_source_tree_without_the_header(self):
        os.remove(os.path.join(self.source, API, "WKThing.h"))
        self.fails([API + "WKThing.h"], "--source", self.source)

    def test_record_refuses_what_webkit_does_not_declare(self):
        self.change("(NSInteger)index", "(int)index")
        status, out = self.tool("record", self.sdk, "--source", self.source, "--commit", COMMIT,
                                "--version", VERSION)
        self.assertEqual(status, 1, out)
        self.assertIn("-[WKThing frameAtIndex:]", out)

    def webkit_source(self, old, new):
        path = os.path.join(self.sdk, "webkit-source")
        with open(path) as f:
            text = f.read()
        self.assertIn(old, text)
        write(path, text.replace(old, new))

    def test_another_release_pinned_fails_with_no_webkit(self):
        pin = os.path.join(self.root, "version")
        write(pin, "VERSION=%s\nSHA256=x\n" % VERSION)
        self.passes("--pin", pin)
        for text in ("VERSION=9625.2.8.11.9.4\nSHA256=x\n", "SHA256=x\n", "VERSION=%s1\n" % VERSION):
            write(pin, text)
            self.fails([VERSION, "record"], "--pin", pin)

    def test_webkit_source_cites_what_sources_json_does(self):
        self.webkit_source(COMMIT, "f" * 40)
        self.fails(["COMMIT"])
        self.record()
        self.webkit_source("WKThing.h", "WKOther.h")
        self.fails([API + "WKOther.h", API + "WKThing.h"])

    def test_a_source_file_that_is_not_the_recorded_one(self):
        write(os.path.join(self.source, API, "WKThing.h"), UPSTREAM + "// one more line\n")
        self.fails([API + "WKThing.h", "SHA-256"], "--source", self.source)

    def test_a_stub_that_is_not_what_the_headers_declare(self):
        path = os.path.join(self.sdk, "WebKit.tbd")
        with open(path) as f:
            stub = f.read()
        for name in ("[ WKThing ]", "[ _WKThingName ]"):
            self.assertIn(name, stub)
            write(path, stub.replace(name, "[ ]"))
            self.fails(["WebKit.tbd"])
        self.assertNotIn("WKThingDelegate", stub)

    def upstream(self, old, new, text=UPSTREAM):
        self.assertEqual(text.count(old), 1, old)
        write(os.path.join(self.source, API, "WKThing.h"), text.replace(old, new))
        return self.tool("record", self.sdk, "--source", self.source, "--commit", COMMIT, "--version", VERSION)

    def test_a_declaration_that_macos_does_not_have(self):
        method = "- (nullable WKFrame *)frameAtIndex:(NSInteger)index;"
        name = "-[WKThing frameAtIndex:]"
        for old, new, refused, why in (
                (method, method[:-1] + " WK_API_UNAVAILABLE(macos);", name, "unavailable on macOS"),
                (method, method[:-1] + " WK_API_AVAILABLE(ios(16.0)) API_UNAVAILABLE(watchos, macos);", name, "unavailable"),
                ("copy) NSString *title;", "copy) NSString *title WK_API_UNAVAILABLE(macos);", "WKThing.title", "unavailable"),
                ("WKKindTwo WK_API_AVAILABLE(macos(11.3), ios(14.5))", "WKKindTwo WK_API_UNAVAILABLE(macos)", "WKKind",
                 "unavailable"),
                ("WK_CLASS_AVAILABLE(macos(10.10), ios(8.0))", "WK_API_UNAVAILABLE(macos)", name, "unavailable"),
                ("WK_SWIFT_UI_ACTOR\n@protocol", "WK_API_UNAVAILABLE(macos)\n@protocol", "-[WKThingDelegate thingMust:]",
                 "unavailable"),
                (method, "#if TARGET_OS_IPHONE\n" + method + "\n#endif", name, "#if TARGET_OS_IPHONE"),
                (method, "#if !TARGET_OS_IPHONE\n#else\n" + method + "\n#endif", name, "#else"),
                (method, "#if TARGET_OS_OSX\n#elif TARGET_OS_OSX\n" + method + "\n#endif", name, "#elif"),
                (method, "#if TARGET_OS_IOS || (defined(TARGET_OS_VISION) && TARGET_OS_VISION)\n#if TARGET_OS_OSX\n" + method
                 + "\n#endif\n#endif", name, "TARGET_OS_IOS"),
                (method, "#if TARGET_OS_OSX && __MAC_OS_X_VERSION_MIN_REQUIRED >= 150000\n" + method + "\n#endif", name,
                 "150000"),
                (method, "#if ENABLE(SOMETHING)\n" + method + "\n#endif", name, "ENABLE"),
                (method, "#if __has_include(<Some/Thing.h>)\n#else\n" + method + "\n#endif", name, "#else")):
            status, out = self.upstream(old, new)
            self.assertEqual(status, 1, new)
            for word in (refused + " this way", why):
                self.assertIn(word, out)

    def test_a_declaration_that_macos_has_among_others_that_it_lacks(self):
        method = "- (nullable WKFrame *)frameAtIndex:(NSInteger)index;"
        for new in (method[:-1] + " WK_API_UNAVAILABLE(tvos, watchos);",
                    "- (void)no WK_API_UNAVAILABLE(macos);\n" + method + "\n- (void)not WK_API_UNAVAILABLE(macos);",
                    "#if TARGET_OS_IPHONE\n- (void)no;\n#endif\n" + method,
                    "#if TARGET_OS_IPHONE\n#elif TARGET_OS_OSX\n" + method + "\n#endif",
                    "#if TARGET_OS_IPHONE\n#else\n" + method + "\n#endif",
                    "#if ENABLE(X) && TARGET_OS_IPHONE\n#else\n" + method + "\n#endif",
                    "#if !TARGET_OS_TV && !(TARGET_OS_WATCH)\n#ifndef __swift__\n" + method + "\n#endif\n#endif"):
            status, out = self.upstream(method, new)
            self.assertEqual(status, 0, new + out)
        for before in ("WK_API_UNAVAILABLE(macos)\n@interface WKNot : NSObject\n@end\n",
                       "extern int WKNo WK_API_UNAVAILABLE(macos);\n"):
            status, out = self.upstream("WK_CLASS_AVAILABLE(", before + "WK_CLASS_AVAILABLE(")
            self.assertEqual(status, 0, out)

    def test_our_own_header_cannot_say_that_macos_lacks_something(self):
        self.change("(NSInteger)index;", "(NSInteger)index WK_API_UNAVAILABLE(macos);")
        self.fails(["-[WKThing frameAtIndex:]", "unavailable on macOS"])


class Shipped(unittest.TestCase):
    """The same on electron/sdk itself."""

    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="sdk-declarations.")
        self.addCleanup(shutil.rmtree, self.root)
        self.sdk = os.path.join(self.root, "sdk")
        shutil.copytree(SDK, self.sdk)

    def check(self):
        p = subprocess.Popen([sys.executable, "-B", SCRIPT, "check", self.sdk], stdout=subprocess.PIPE)
        return p.communicate()[0].decode(), p.returncode

    def test_a_selector_planted_in_each_header(self):
        self.assertEqual(self.check()[1], 0)
        include = os.path.join(self.sdk, "include", "WebKit")
        planted = 0
        for name in sorted(os.listdir(include)):
            path = os.path.join(include, name)
            with open(path) as f:
                text = f.read()
            if "\n@end" not in text:
                continue
            planted += 1
            write(path, text.replace("\n@end", "\n- (void)planted;\n@end", 1))
            out, status = self.check()
            self.assertEqual(status, 1, name)
            self.assertIn(" planted]", out)
            write(path, text)
        self.assertGreater(planted, 20)

    def test_close_is_the_only_private_selector(self):
        with open(os.path.join(self.sdk, "sources.json")) as f:
            private = [e["name"] for e in json.load(f) if "Private" in e["header"] or "_" in e["name"].split(" ")[-1]]
        self.assertEqual(private, ["@interface WKWebView (WKPrivate)", "-[WKWebView _close]"])


if __name__ == "__main__":
    unittest.main()
