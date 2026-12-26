# platform: host-agnostic
# spec: electron/content/grammar.md "Inventory ids", "Classes", "Test ids", "Versions and ranges"
import os
import re
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
CONTENT = os.path.normpath(os.path.join(HERE, "..", "..", "content"))
sys.path.insert(0, CONTENT)
import contentlib as c  # noqa: E402

ACCEPT = [
    "api:app", "api:app.quit", "api:BrowserWindow", "api:BrowserWindow.fromId", "api:BrowserWindow#loadURL",
    "api:WebContents#findInPage", "api:Dock#setIcon", "api:Session#clearCache",
    "api:ipcRenderer.sendSync@preload", "api:contextBridge.exposeInMainWorld@service-worker",
    "api:process.versions@preload", "api:net.fetch@utility", "api:process.noAsar@node", "api:process.noAsar@worker",
    "event:app.ready", "event:app.window-all-closed", "event:WebContents#did-fail-load",
    "event:Debugger#message", "event:BrowserWindow#closed",
    "cap:partition-memory", "cap:sync-require@preload", "cap:sync-require@renderer",
]
# spec: .superpowers/drydock-grammar-a619db2-review.md F1 -- one surface, one spelling
REJECT_F1 = [
    "api:WebContents#session.clearCache", "api:BrowserWindow#webContents.session.clearCache",
    "event:WebContents#debugger.message", "event:BrowserWindow#webContents.debugger.message",
    "api:app.dock.setIcon", "event:app#ready", "event:BrowserWindow.closed", "event:A#b#did-x",
]
REJECT = REJECT_F1 + [
    "", "api:", "api:app.", "api:app#quit", "api:app..quit", "api:.quit", "api:App-x", "api:app.quit@", "api:app.quit@page",
    "api:app.quit@Main", "api:app.quit@main@main", "API:app", "Api:app", "event:app", "event:WebContents",
    "event:app.Ready", "event:app.-ready", "event:app.ready-", "event:app.a--b", "event:process.uncaughtException",
    "cap:Partition", "cap:", "cap:a_b", "api:app.quit ", " api:app", "api:app.quit\n", "api:\u00e4pp", "api:1app",
    "api:app.1x", "api:app." + "a" * 121,
]


class InventoryIds(unittest.TestCase):
    def test_accepts(self):
        for i in ACCEPT:
            self.assertEqual(c.format_id(c.parse_id(i)), i)

    def test_rejects(self):
        for i in REJECT:
            with self.assertRaises(c.ContentError, msg=repr(i)):
                c.parse_id(i)

    def test_length_limit_is_128_bytes(self):
        self.assertTrue(c.parse_id("api:app." + "a" * 120))

    def test_parts(self):
        p = c.parse_id("event:WebContents#did-fail-load")
        self.assertEqual((p.kind, p.owner, p.sep, p.name, p.context),
                         ("event", "WebContents", "#", "did-fail-load", None))
        p = c.parse_id("api:net.fetch@utility")
        self.assertEqual((p.kind, p.owner, p.sep, p.name, p.context), ("api", "net", ".", "fetch", "utility"))


class OtherIds(unittest.TestCase):
    def test_class_ids(self):
        for i in ("A1-sandboxed", "A2-no-preload", "B1-x", "A10-a-b2"):
            c.parse_class_id(i)
        for i in ("A-app", "A0-x", "A01-x", "C1-x", "a1-x", "A1", "A1-", "A1-X", "A1-a--b", "A1-x\n"):
            with self.assertRaises(c.ContentError, msg=repr(i)):
                c.parse_class_id(i)

    def test_test_refs(self):
        sha = "sha256:" + "0a" * 32
        for i in ("recaulk:electron/tests/isolation/bridge.js#page-cannot-post", "drydock:tests/electron/a.sh#x",
                  "recaulk:a/b_c-d.e#x-1@" + sha):
            c.parse_test_ref(i)
        for i in ("recaulk:#x", "recaulk:a", "other:a#x", "recaulk:/a#x", "recaulk:a//b#x", "recaulk:a/../b#x",
                  "recaulk:./a#x", "recaulk:a#X", "recaulk:a#x@sha256:00", "recaulk:a#x@" + sha.upper(),
                  "recaulk:a b#x", "recaulk:a#x\n"):
            with self.assertRaises(c.ContentError, msg=repr(i)):
                c.parse_test_ref(i)


class Versions(unittest.TestCase):
    def test_semver_precedence(self):
        # spec: semver.org 2.0.0 item 11 -- its own example of prerelease precedence
        order = ["1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2", "1.0.0-beta.11",
                 "1.0.0-rc.1", "1.0.0", "1.0.1", "1.2.0", "1.10.0", "9.0.0", "10.0.0"]
        keys = [c.version_key(v) for v in order]
        self.assertEqual(sorted(reversed(keys)), keys)
        self.assertEqual(len(set(keys)), len(keys))

    def test_rejects(self):
        for v in ("28", "28.0", "v28.0.0", "28.0.0.0", "028.0.0", "28.0.0-", "28.0.0-beta..3", "28.0.0-beta.03",
                  "28.0.0+b", "28.0.0\n", "", None, 28):
            with self.assertRaises(c.ContentError, msg=repr(v)):
                c.version_key(v)

    def test_ranges(self):
        r = c.check_ranges([["27.3.0", "28.0.0"], ["28.2.0", None]])
        for v, want in (("27.2.4", False), ("27.3.0", True), ("28.0.0-beta.3", True), ("28.0.0", False),
                        ("28.1.4", False), ("28.2.0", True), ("45.8.2", True)):
            self.assertEqual(c.in_ranges(r, v), want, v)
        for bad in ([], [["2.0.0", "1.0.0"]], [["1.0.0", "1.0.0"]], [["1.0.0", None], ["2.0.0", None]],
                    [["2.0.0", "3.0.0"], ["1.0.0", "1.5.0"]], [["1.0.0", "2.0.0"], ["2.0.0", None]], [["1.0.0"]]):
            with self.assertRaises(c.ContentError, msg=repr(bad)):
                c.check_ranges(bad)


class Canonical(unittest.TestCase):
    def test_round_trip(self):
        self.assertEqual(c.canonical({"b": [1, True, None], "a": "\u00e9\n\u001f/"}),
                         b'{"a":"\xc3\xa9\\n\\u001f/","b":[1,true,null]}')
        self.assertEqual(c.loads_canonical(b'{"a":1}'), {"a": 1})

    def test_keys_sort_by_utf16(self):
        # spec: RFC 8785 3.2.3 -- keys sort by UTF-16 code units, so U+10000 comes before U+E000
        self.assertEqual(c.canonical({"\ue000": 1, "\U00010000": 2}),
                         '{"\U00010000":2,"\ue000":1}'.encode("utf-8"))

    def test_refuses(self):
        for b in (b'{"a":1}\n', b'{"a": 1}', b'{"b":1,"a":2}', b'{"a":1,"a":1}', b'{"a":1.5}', b'{"a":1e3}',
                  b'\xef\xbb\xbf{}', b'{"a":"\\u0041"}', b'{"a":NaN}', b'{"a":9007199254740992}', b'\xff'):
            with self.assertRaises(c.ContentError, msg=repr(b)):
                c.loads_canonical(b)
        with self.assertRaises(c.ContentError):
            c.canonical({"a": 1.0})

    def test_sets(self):
        self.assertEqual(c.check_set(["a", "b"]), ["a", "b"])
        for bad in (["b", "a"], ["a", "a"]):
            with self.assertRaises(c.ContentError):
                c.check_set(bad)

    def test_json_sets(self):
        # spec: grammar.md "Arrays" -- values that are not all strings sort by their canonical JSON text (N12, N14)
        for good in ([], [False, None, True], ["a", False, None, True], ["a b", "a"], [1, 10, 2]):
            c.check_json_set(good)
        for bad in ([True, False], [True, True], ["a", "a b"], [False, "a"], "a"):
            with self.assertRaises(c.ContentError, msg=repr(bad)):
                c.check_json_set(bad)


class Document(unittest.TestCase):
    """The document's own examples, read out of it."""

    def setUp(self):
        with open(os.path.join(CONTENT, "grammar.md"), encoding="utf-8") as f:
            self.text = f.read()
        self.rejected = self.text.split("<!-- rejected -->")[1].split("<!-- /rejected -->")[0]
        self.defined = {e["id"] for e in c.load("inventory.json")["entries"]}

    @staticmethod
    def ids(text):
        return [m for m in re.findall(r"`((?:api|event|cap):[^`\s<>\u2026\"]+)`", text) if m not in ("api:", "event:", "cap:")]

    def test_rejected_spellings(self):
        # spec: grammar.md "Spellings that are refused" -- column 1 is refused, column 2 is what to write
        rows = re.findall(r"^\| `([^`]+)` \| (grammar|content) \| (?:`([^`]+)`|none)", self.rejected, re.M)
        self.assertEqual({r[0] for r in rows} & set(REJECT_F1), set(REJECT_F1) - {"event:A#b#did-x"})
        for bad, by, good in rows:
            if by == "grammar":
                with self.assertRaises(c.ContentError, msg=bad):
                    c.parse_id(bad)
            else:
                c.parse_id(bad)
                self.assertNotIn(bad, self.defined)
            if good:
                self.assertIn(good, self.defined)

    def section(self, title):
        return " ".join(self.text.split("### %s\n" % title)[1].split("\n#")[0].split())

    def test_what_a_receipt_leaves_out(self):
        # spec: Drydock's amendment 5, revision 8, Part C (T1)
        text = self.section("Kinds that are always refused")
        self.assertNotIn("recorded in full", text)
        for x in ("stays out of the receipt's recorded set", "`did-attach-webview`", "`did-create-window`", "`fromId`"):
            self.assertIn(x, text)

    def test_what_enforced_is_for(self):
        # spec: Drydock's amendment 5, revision 8, Parts B, D and E (T2)
        text = self.section("Where a value came from")
        for x in ("Parts B, D and E", "\"Popups whose features cannot be read\""):
            self.assertIn(x, text)
        self.assertIn("`link_open`", self.section("Popups whose features cannot be read"))

    def test_the_runtime_checks_a_switchs_name_and_value(self):
        # spec: Drydock's amendment 5, revision 8, Part D (U2, U3)
        text = self.section("Switches whose names cannot be read")
        for x in ("checks each switch's name and its value", "`String(value)`", "`undefined`", "`enforced`, with a finding"):
            self.assertIn(x, text)

    def test_what_may_grow_within_the_interface(self):
        # spec: grammar.md "What I = 1 freezes" (Drydock's freeze review of c8ffdab, B1 and N2)
        import defaultslib as d
        text = self.text.split("## What `I = 1` freezes\n")[1].split("\n## ")[0]
        grow = text.split("may grow")[1]
        names = re.findall(r"`([A-Z][A-Z_0-9]{3,})`", grow)
        self.assertGreaterEqual(set(names), {"ALWAYS_INHERITED", "CHANGES", "GUEST_ATTRIBUTES", "REFUSABLE", "STRICT_TRUE",
                                             "VALUED_SWITCHES"})
        for n in names:
            self.assertTrue(hasattr(c, n) or hasattr(d, n), n)
        for x in ("WebKit floor", "adaptation vocabulary", "receipt", "observation"):
            self.assertIn(x, text)
        self.assertNotIn("both classes", self.text)
        self.assertIn("gives a preload at the app's version", " ".join(self.text.split()))

    def test_what_runtime_json_says_of_two_nodes(self):
        self.assertIn("With two Nodes, `runtime.json` is about the one with the lowest major alone", self.text)
        self.assertNotRegex(self.text, "(?i)\\b(provisional|draft)\\b")

    def test_the_recorded_sets_words(self):
        # spec: Drydock's re-review of eb03d34, the clauses that are text only
        text = self.section("The recorded set")
        for x in ("the receipt's app-wide record, and not the state at that moment", "spelled as in the converted payload",
                  "the first of these, by code point, whose directory holds the file, however deep"):
            self.assertIn(x, text)
        self.assertIn("needs a new `format` and a new `I`", " ".join(self.text.split()))

    def test_the_words_of_the_ff01274_review(self):
        # spec: Drydock's re-review of ff01274 -- the clauses that no code shows
        text = self.section("The recorded set")
        for x in ("refuses, at the call,", "`check_app_use` is the reference", "It fails safe"):
            self.assertIn(x, text)
        came = self.section("Where a value came from")
        self.assertNotIn("A set has it if any of its values does", came)
        self.assertNotIn("each preference then has a set", came)
        for x in ("set on its opener", "Each combination has a record of its own"):
            self.assertIn(x, came)
        opened = self.text.split("\n## Open\n")[1]
        self.assertIn("`session: null`", opened)
        self.assertIn('`"persist:"`', opened)

    def test_the_words_of_the_2c03f3d_review(self):
        # spec: Drydock's re-review of 2c03f3d -- the clauses that no code shows, and the lists that code has too
        import defaultslib as d
        text = self.section("The recorded set")
        self.assertIn(", ".join("`%s`" % n for n in d.MUST_RECORD), text)
        self.assertNotIn("this check does not refuse it", text)
        for x in ("and those applied so far", "or the app has called it", "with an observation"):
            self.assertIn(x, text)
        records = self.section("App-wide records")
        for x in ("does not identify the script", "No app-wide record is a set of alternatives", "outside the payload"):
            self.assertIn(x, records)
        fuses = self.section("Fuses")
        for name, since in c.FUSES.items():
            self.assertIn("| `%s` | %s |" % (name, since), fuses)
        self.assertIn("linked in statically", " ".join(self.text.split()))

    def test_counts(self):
        inv = c.load("inventory.json")
        for n, text in ((len(inv["entries"]), "whole surface (F3):** %d entries at `C = 0`"), (len(inv["releases"]), "**The releases:** at `C = 0`, %d of"),
                        (sum(len(e["electron"]) > 1 for e in inv["entries"]), "`C = 0`, %d entries have more than one"),
                        (len(c.load("preferences.json")["preferences"]), "lists all `webPreferences` names in those releases, %d at `C = 0`")):
            self.assertIn(text % n, self.text)

    def test_what_a_later_content_can_change(self):
        # spec: 2026-12-26 re-review of a2086ef, 1 to 3 -- the text is frozen for I = 1, and the content is not
        for said in ("At `C = 0` neither is enforced", "which the runtime doesn't have at `C = 0`", "At `C = 0`, one with `type: 'service-worker'`",
                     "At `C = 0` every class refuses `nodeIntegrationInWorker`", "At `C = 0`, A1 and A2 list the four",
                     "no two elements have the same key", "only a rule of its file can say which order is right",
                     "names are compared as the same in NFC"):
            self.assertIn(said, self.text)
        for gone in ("enforced yet", "is always refused (", "brings them to NFC", "refuses it for its order alone"):
            self.assertNotIn(gone, self.text)

    def test_every_other_example_is_defined(self):
        found = self.ids(self.text.replace(self.rejected, ""))
        self.assertGreater(len(found), 15)
        for i in found:
            c.parse_id(i)
            self.assertIn(i, self.defined)


if __name__ == "__main__":
    unittest.main()
