# platform: host-agnostic
# spec: electron/content/grammar.md -- the committed content of I = 1, C = 0 is what the document says it is
import copy
import glob
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", "..", ".."))
CONTENT = os.path.join(ROOT, "electron", "content")
sys.path[:0] = [CONTENT, HERE]
import contentlib as c  # noqa: E402
import receiptlib  # noqa: E402
import variant  # noqa: E402

C0 = os.path.join(CONTENT, "I1-C0")
FILES = ["aliases.json", "classes.json", "constraints.json", "defaults-table.json", "inventory.json",
         "preferences.json", "requirements.json", "runtime.json", "vocabulary.json"]


def read(path):
    with open(path, "rb") as f:
        return f.read()


class Files(unittest.TestCase):
    def test_canonical_and_complete(self):
        self.assertEqual(sorted(os.listdir(C0)), sorted(FILES + ["content.json"]))
        for n in os.listdir(C0):
            d = c.loads_canonical(read(os.path.join(C0, n)))
            self.assertEqual((d["interface"], d["content"]) if n != "defaults-table.json" else (1, 0), (1, 0), n)

    def test_manifest_digests(self):
        m = c.load("content.json")
        self.assertEqual(m["files"], {n: hashlib.sha256(read(os.path.join(C0, n))).hexdigest() for n in FILES})

    def test_build_is_what_is_committed(self):
        r = subprocess.run([sys.executable, "-B", os.path.join(CONTENT, "build-content.py"), "--check"],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_validates(self):
        c.validate_content(C0)

    def variant(self, change):
        return variant.validated(change)

    def test_an_unknown_or_missing_file_refuses(self):
        # spec: grammar.md "The content's files" (Drydock's freeze review of c8ffdab, B1)
        self.variant(lambda d: None)
        for f in (lambda d: d.update({"another.json": {"content": 0, "interface": 1}}), lambda d: d.pop("runtime.json"),
                  lambda d: d.pop("requirements.json"), lambda d: d.pop("vocabulary.json"),
                  lambda d: d["runtime.json"].update(webkit={"floor": "1"})):
            with self.assertRaises(c.ContentError):
                self.variant(f)

    def test_the_requirements_and_the_vocabulary_are_read(self):
        entry = {"name": "a", "world": "main", "parameters": [], "returns": ["undefined"], "implements": ["api:app"], "meaning": "x",
                 "tests": ["recaulk:tests/x.js#a"]}
        self.variant(lambda d: d["vocabulary.json"]["entries"].append(entry))
        for f in (lambda d: d["requirements.json"].update(node=[]), lambda d: d["requirements.json"]["node"][0].update(more=1),
                  lambda d: d["requirements.json"].pop("capabilities"), lambda d: d["requirements.json"].update(webkit={"floor": "1"}),
                  lambda d: d["runtime.json"]["cxx_runtime"].update(product="libcxx30"),
                  lambda d: d["vocabulary.json"]["entries"].append(dict(entry, implements=["api:nothing"])),
                  lambda d: d["vocabulary.json"]["entries"].append(dict(entry, world="page")), lambda d: d["vocabulary.json"].pop("entries")):
            with self.assertRaises(c.ContentError):
                self.variant(f)

    def test_the_interface_and_content_numbers(self):
        # spec: grammar.md "The content's files" (B4)
        numbered = [n for n in FILES + ["content.json"] if n != "defaults-table.json"]
        def every(d, **k):
            for n in numbered:
                d[n].update(k)
        self.variant(lambda d: every(d, content=7))
        for k in (dict(interface=2), dict(interface=True), dict(interface="1"), dict(content=-1), dict(content="x"),
                  dict(content=True), dict(content=None)):
            with self.assertRaises(c.ContentError, msg=repr(k)):
                self.variant(lambda d: every(d, **k))
        for n in numbered:
            for k in (dict(interface=2), dict(interface="banana"), dict(content=7)):
                with self.assertRaises(c.ContentError, msg=(n, k)):
                    self.variant(lambda d: d[n].update(k))

    def test_a_new_record_needs_a_new_interface(self):
        # spec: grammar.md "App-wide records" (B3) -- it would refuse every receipt that already exists
        def add(part, name, kind):
            def change(d):
                d["constraints.json"][part][name] = kind
                for x in d["classes.json"]["classes"]:
                    x[part][name] = {"kind": "any"}
            return change
        def drop(d):
            del d["constraints.json"]["app"]["fuses"]
            for x in d["classes.json"]["classes"]:
                del x["app"]["fuses"]
        for f in (add("app", "proxy", "strings"), add("handlers", "download", "boolean"), drop,
                  lambda d: d["constraints.json"]["app"].update(session_preloads="strings")):
            with self.assertRaises(c.ContentError):
                self.variant(f)


def arrays(value, at):
    """(path, array) for each array in VALUE, as grammar.md's table names them: a constraint by its kind, and a range's pair
    never."""
    if isinstance(value, dict):
        kind = value.get("kind")
        for n, v in value.items():
            named = n in ("allowed", "values") and kind in ("one-of", "partition", "subset")
            yield from arrays(v, "a `%s`'s `%s`" % (kind, n) if named else at + "." + n if at else n)
    elif isinstance(value, list):
        yield at, value
        if at.rpartition(".")[2] != "electron":
            for v in value:
                yield from arrays(v, at + "[]")


def schema_arrays(schema, name=None, at=""):
    """(path, order) for each array that SCHEMA allows, in the same way."""
    t = schema["types"][name or schema["root"]]
    if t["type"] == "object":
        for n, f in t["fields"].items():
            yield from schema_arrays(schema, f["type"], at + "." + n if at else n)
    elif t["type"] == "array":
        yield at, t["order"]
        yield from schema_arrays(schema, t["items"], at + "[]")
    elif t["type"] == "ranges":
        yield at, "version"


class Arrays(unittest.TestCase):
    WORDS = {"code point": "code-point", "JSON text": "json-text", "version": "version", "kept": "kept"}

    def setUp(self):
        with open(os.path.join(CONTENT, "grammar.md"), encoding="utf-8") as f:
            table = f.read().split("<!-- arrays -->")[1].split("<!-- /arrays -->")[0]
        self.said = {}
        for file, name, order in re.findall(r"^\| `([a-z-]+\.json)` \| (.+?) \| ([^|:,]+?)(?:[:,][^|]*)? \|$", table, re.M):
            name = name if name.startswith("a ") else name.strip("`")
            self.assertNotIn((file, name), self.said)
            self.said[file, name] = self.WORDS.get(order) or "by:" + re.fullmatch("by `([a-z]+)`", order)[1]

    def test_the_grammar_gives_the_order_of_every_array(self):
        # spec: 2026-12-26 review of 25d902d, 1 -- a reader written from grammar.md alone refuses what this one does
        for file in c.FILES:
            for at, value in arrays(c.load(file), ""):
                with self.subTest(file, at=at):
                    order = self.said[file, at]
                    keys = [c.version_key(v if isinstance(v, str) else v["electron"][0][0] if isinstance(v, dict) else v[0]) for v in value] \
                        if order == "version" else [c.canonical(v).decode("utf-8") for v in value] if order == "json-text" else \
                        [v[order[3:]] for v in value] if order.startswith("by:") else value if order == "code-point" else []
                    self.assertTrue(all(a < b for a, b in zip(keys, keys[1:])), order)

    def test_the_schemas_say_the_same(self):
        for file, schema in (("requirements.json", receiptlib.REQUIREMENTS), ("vocabulary.json", receiptlib.VOCABULARY)):
            self.assertEqual({at: o for (f, at), o in self.said.items() if f == file}, dict(schema_arrays(schema)))

    def test_no_order_that_is_said_is_left_unchecked(self):
        # the first array of each name that has two elements is turned round
        turned = set()
        for file in set(c.FILES) - {"requirements.json", "vocabulary.json"}:
            first = {}
            for n, (at, value) in enumerate(arrays(variant.BASE[file], "")):
                if len(value) > 1 and self.said[file, at] != "kept":
                    first.setdefault(at, n)
            for at, n in first.items():
                def change(x):
                    [v for _, v in arrays(x[file], "")][n].reverse()
                turned.add((file, at))
                with self.subTest(file, at=at), self.assertRaises(c.ContentError):
                    variant.validated(change)
        self.assertGreater(len(turned), 20)


class Inventory(unittest.TestCase):
    def setUp(self):
        self.inv = c.load("inventory.json")
        self.ids = [e["id"] for e in self.inv["entries"]]
        self.owners = {o["name"]: o for o in self.inv["owners"]}

    def test_sorted_unique_unverified(self):
        c.check_set(self.ids)
        for e in self.inv["entries"]:
            self.assertEqual(sorted(e), ["electron", "failure", "id", "status", "tests"], e["id"])
            self.assertEqual((e["status"], e["failure"], e["tests"]), ("unverified", "error", []), e["id"])
            c.check_ranges(e["electron"])

    def test_the_supplement_gives_every_cap(self):
        # platform: the rest of the inventory needs 480 MB of Electron's files (tests/electron/content-regenerate.sh); this doesn't
        caps = json.loads(read(os.path.join(CONTENT, "supplement.json")).decode())["caps"]
        want = {"cap:" + x["name"] + ("@" + i if i else ""): x["electron"] for x in caps for i in x["contexts"] or [None]}
        self.assertEqual({e["id"]: e["electron"] for e in self.inv["entries"] if e["id"].startswith("cap:")}, want)

    def test_context_is_written_exactly_when_the_owner_has_several(self):
        # spec: grammar.md "Contexts" -- decided for good in C = 0
        for i in self.ids:
            p = c.parse_id(i)
            if p.kind == "cap":
                continue
            o = self.owners[p.owner]
            if len(o["contexts"]) > 1:
                self.assertIsNone(o["bare_context"])
                self.assertIn(p.context, o["contexts"], i)
            else:
                self.assertEqual([o["bare_context"]], o["contexts"])
                self.assertIsNone(p.context, i)

    def test_every_owner_has_a_bare_id_in_each_context(self):
        # spec: grammar.md "Findings" -- a member the content lacks is reported against its owner's own id
        for n, o in self.owners.items():
            for x in o["contexts"]:
                self.assertIn("api:" + n + ("@" + x if len(o["contexts"]) > 1 else ""), self.ids)

    def test_seam_4_and_known_surfaces(self):
        for i in ("api:ipcRenderer.sendSync@preload", "api:ipcRenderer.sendSync@renderer", "cap:renderer-node-integration",
                  "cap:sync-require@preload", "cap:sync-require@renderer", "cap:partition-memory",
                  "cap:partition-persist", "cap:remote-package", "api:inAppPurchase", "api:Dock#setIcon",
                  "api:CommandLine#appendSwitch", "api:TouchBarButton#label", "api:process.versions@preload",
                  "event:WebviewTag#did-attach@renderer", "event:Debugger#message", "api:parentPort.postMessage",
                  "api:MessagePortMain#postMessage@utility", "cap:opaque-electron-use", "cap:default-permission-grant",
                  "api:process.versions@node", "api:process.versions@worker"):
            self.assertIn(i, self.ids)
        for i in ("cap:sync-require", "api:process.chrome@main", "api:webviewTag", "api:process.parentPort@main",
                  "api:process.getCPUUsage@node"):
            self.assertNotIn(i, self.ids)

    def test_ranges_known_from_electrons_source(self):
        at = {e["id"]: e["electron"] for e in self.inv["entries"]}
        # spec: electron v13.6.9 has docs/api/remote.md and v14.0.0 does not
        self.assertEqual(at["api:remote@renderer"], [["4.0.0", "14.0.0"]])
        # spec: electron v6.0.0 docs/api/app.md lists app.dock.setIcon, before docs/api/dock.md existed
        self.assertEqual(at["api:Dock#setIcon"], [["4.0.0", None]])

    def test_releases_and_pins(self):
        rel = self.inv["releases"]
        self.assertEqual(sorted(rel, key=c.version_key), rel)
        pins = [l.split() for l in read(os.path.join(CONTENT, "electron-api.pins")).decode().splitlines()
                if l and not l.startswith("#")]
        self.assertEqual([p[0] for p in pins], rel)
        for p in pins:
            self.assertRegex(p[1], r"\A[0-9a-f]{64}\Z")
        # spec: getpaseo/paseo v0.22.4 packages/desktop/package.json -- "electron": "44.12.2"
        self.assertIn("44.12.2", rel)
        self.assertEqual(self.inv["sources"], {
            n: hashlib.sha256(read(os.path.join(CONTENT, n))).hexdigest()
            for n in ("electron-api.pins", "supplement.json")})


class Aliases(unittest.TestCase):
    def setUp(self):
        inv = c.load("inventory.json")
        self.owners = {o["name"]: o for o in inv["owners"]}
        self.ids = {c.strip_context(e["id"]) for e in inv["entries"]}
        self.doc = c.load("aliases.json")
        self.map = {a["from"]: a for a in self.doc["aliases"]}

    def test_shape(self):
        froms = [a["from"] for a in self.doc["aliases"]]
        c.check_set(froms)
        for a in self.doc["aliases"]:
            self.assertEqual(sorted(a), ["from", "to", "via"])
            self.assertIn("api:" + a["from"], self.ids)
            self.assertIn(a["to"], self.owners)
            self.assertTrue(set(a["via"]) <= {"await", "call", "class", "each", "property"} and a["via"], a)

    def test_drydocks_examples(self):
        for f, t in (("WebContents#debugger", "Debugger"), ("WebContents#session", "Session"),
                     ("session.defaultSession", "Session"), ("app.dock", "Dock"),
                     ("app.commandLine", "CommandLine"), ("BrowserWindow#webContents", "WebContents"),
                     ("process.parentPort", "parentPort"), ("Session#protocol", "protocol"),
                     ("WebContents#ipc", "ipcMain"), ("TouchBar.TouchBarButton", "TouchBarButton")):
            self.assertEqual(self.map[f]["to"], t)

    def test_canonicalize(self):
        inv = c.Inventory(c.load("inventory.json"), self.doc)
        for steps, want in (
                (["app", "dock", "setIcon"], "api:Dock#setIcon"),
                (["BrowserWindow", "#webContents", "session", "clearCache"], "api:Session#clearCache"),
                (["app", "quit"], "api:app.quit")):
            self.assertEqual(inv.canonical_api(steps, "44.12.2", "main"), want)
        # spec: grammar.md "Aliases" -- an inherited member belongs to the nearest class that lists it
        self.assertEqual(inv.canonical_api(["WebContentsView", "#setBounds"], "44.12.2", "main"), "api:View#setBounds")
        self.assertEqual(inv.canonical_api(["BrowserWindow", "#setBounds"], "44.12.2", "main"),
                         "api:BrowserWindow#setBounds")
        self.assertIsNone(inv.canonical_api(["app", "noSuchMember"], "44.12.2", "main"))
        self.assertIsNone(inv.canonical_api(["ipcRenderer", "send"], "44.12.2", "main"))
        self.assertIsNone(inv.canonical_api(["app", "quit"], "3.1.13", "main"))

    def test_candidates(self):
        inv = c.Inventory(c.load("inventory.json"), self.doc)
        got = inv.candidates("event", "did-fail-load", "44.12.2", ["main"])
        self.assertEqual(got, ["event:WebContents#did-fail-load"])
        got = inv.candidates("event", "message", "44.12.2", ["main"])
        c.check_set(got)
        self.assertIn("event:Debugger#message", got)
        self.assertGreater(len(got), 1)
        self.assertEqual(inv.candidates("event", "mavericks-prepare-update", "44.12.2", ["main"]), [])


class Findings(unittest.TestCase):
    """spec: grammar.md "Findings" (N1)"""

    def setUp(self):
        self.inv = c.Inventory(c.load("inventory.json"), c.load("aliases.json"))
        self.ids = {e["id"] for e in c.load("inventory.json")["entries"]}

    def find(self, contexts, **use):
        got = self.inv.findings(use, "44.12.2", contexts)
        for f in got:
            self.assertEqual(("id" in f) + ("candidates" in f), 1)
            for i in c.check_set(f.get("candidates", [f.get("id")])):
                self.assertIn(i, self.ids)
        return got

    def test_known(self):
        self.assertEqual(self.find(["main"], owner="app", member=".quit"), [{"id": "api:app.quit", "resolved": True}])
        self.assertEqual(self.find(["preload", "renderer"], owner="ipcRenderer", member=".send"),
                         [{"id": "api:ipcRenderer.send@" + x, "resolved": True} for x in ("preload", "renderer")])
        self.assertEqual(self.find(["main"], owner="WebContentsView", member="#setBounds"),
                         [{"id": "api:View#setBounds", "resolved": True}])
        self.assertEqual(self.find(["main"], owner="WebContents", event="did-fail-load"),
                         [{"id": "event:WebContents#did-fail-load", "resolved": True}])

    def test_unknown_member(self):
        for use in ({"owner": "app", "member": ".noSuchThing"}, {"owner": "app", "member": None}):
            self.assertEqual(self.find(["main"], **use), [{"id": "api:app", "resolved": False}])
        self.assertEqual(self.find(["main"], owner="ipcRenderer", member=".send"),
                         [{"id": "api:ipcRenderer@preload", "resolved": False}])

    def test_unknown_receiver(self):
        f, = self.find(["main"], owner=None, member="setWindowOpenHandler")
        self.assertEqual(f, {"candidates": ["api:WebContents#setWindowOpenHandler"], "member": "setWindowOpenHandler"})
        f, = self.find(["main"], owner=None, member="loadURL")
        self.assertIn("api:BrowserWindow#loadURL", f["candidates"])
        self.assertIn("api:WebContents#loadURL", f["candidates"])
        self.assertEqual(self.find(["main"], owner=None, member="noSuchMemberAnywhere"), [])
        self.assertEqual(self.find([], owner=None, event="mavericks-prepare-update"), [])

    def test_unknown_context(self):
        f, = self.find([], owner="ipcRenderer", member=".send")
        self.assertEqual(f, {"candidates": ["api:ipcRenderer.send@" + x for x in ("preload", "renderer", "service-worker")],
                             "member": "send"})
        f, = self.find([], owner=None, event="did-fail-load")
        self.assertIn("event:WebContents#did-fail-load", f["candidates"])
        self.assertIn("event:WebviewTag#did-fail-load@renderer", f["candidates"])
        f, = self.find([], owner="ipcRenderer", member=None)
        self.assertEqual(f, {"candidates": ["api:ipcRenderer@" + x for x in ("preload", "renderer", "service-worker")],
                             "member": None})

    def test_known_owner_that_the_version_lacks(self):
        # spec: Drydock's review of ed409dd, R2
        def one(use, version, contexts):
            f, = self.inv.findings(use, version, contexts)
            return f
        for contexts in (["main"], ["main", "preload"], []):
            self.assertEqual(one({"owner": "utilityProcess", "member": ".fork"}, "20.0.0", contexts),
                             {"id": "cap:opaque-electron-use", "member": "fork", "resolved": False})
        self.assertEqual(one({"owner": "remote", "member": ".getCurrentWindow"}, "20.0.0", ["renderer"]),
                         {"id": "cap:opaque-electron-use", "member": "getCurrentWindow", "resolved": False})
        self.assertEqual(one({"owner": "BrowserView", "event": "x"}, "44.12.2", ["main"])["id"], "api:BrowserView")
        self.assertEqual(one({"owner": "UtilityProcess", "event": "exit"}, "20.0.0", ["main"]),
                         {"id": "cap:opaque-electron-use", "event": "exit", "resolved": False})
        self.assertEqual(one({"owner": "noSuchModule", "member": None}, "44.12.2", ["main"]),
                         {"id": "cap:opaque-electron-use", "member": None, "resolved": False})

    def test_a_version_the_content_does_not_cover_refuses(self):
        use = {"owner": "app", "member": ".quit"}
        self.assertEqual(self.inv.findings(use, "45.8.2", ["main"]), [{"id": "api:app.quit", "resolved": True}])
        for v in ("45.8.3", "46.0.0-beta.1", "3.1.13", "4.0.0-beta.1"):
            for u in (use, {"owner": None, "member": "quit"}, {"owner": None, "member": None}):
                with self.assertRaises(c.ContentError, msg=v):
                    self.inv.findings(u, v, ["main"])

    def test_opaque(self):
        for x in ([], ["main"]):
            self.assertEqual(self.find(x, owner=None, member=None), [{"id": "cap:opaque-electron-use", "resolved": False}])


class Classes(unittest.TestCase):
    def test_records(self):
        d = c.load("classes.json")
        self.assertEqual([x["id"] for x in d["classes"]], ["A1-sandboxed", "A2-no-preload", "A3-webview-embedder"])
        self.assertEqual(d["always_refused"], [])
        for x in d["classes"]:
            c.parse_class_id(x["id"])
            c.check_set(x["worlds"])
            self.assertEqual(x["fixtures"], {"negative": [], "positive": []})

    def test_provenance(self):
        # spec: grammar.md "Where a value came from"
        self.assertEqual(c.load("constraints.json")["provenance"], ["default", "enforced", "explicit", "unresolved"])
        for good in ("explicit", "unresolved", "enforced", "default(9.4.4)", "default(45.0.0-beta.1)"):
            c.parse_provenance(good)
        for bad in ("default", "default()", "default(9)", "Enforced", "enforced(9.4.4)", "inherited", "", None):
            with self.assertRaises(c.ContentError, msg=repr(bad)):
                c.parse_provenance(bad)

    def test_unknown_field_or_kind_refuses(self):
        import copy
        kinds = c.load("constraints.json")
        good = c.load("classes.json")
        c.validate_classes(good, kinds, c.load("preferences.json"))
        wide = copy.deepcopy(good)
        for n, x in enumerate(wide["classes"]):
            # spec: grammar.md "Family A" -- only a B class may loosen what every A class fixes (N6)
            x["id"] = "B%d-x" % (n + 1)
            # spec: grammar.md "Constraints" -- one-of takes booleans, strings and null (N14)
            x["preferences"]["sandbox"] = {"kind": "one-of", "values": [False, True]}
        c.validate_classes(wide, kinds, c.load("preferences.json"))
        for f in (lambda d: d["classes"][0].update(extra=1),
                  lambda d: d["classes"][0]["preferences"].update(sandbox={"kind": "maybe"}),
                  lambda d: d["classes"][0]["preferences"].update(spellcheck={"kind": "any"}),
                  lambda d: d["classes"][0]["preferences"].pop("sandbox"),
                  lambda d: d["classes"][0]["app"].pop("switches"),
                  lambda d: d["classes"][0]["partition"].update(allowed=["memory", "default"]),
                  # spec: grammar.md "remote" -- amendment 3 refuses it in every mode, so no class of I = 1 allows it (N16)
                  lambda d: d["classes"][0].update(remote={"kind": "any"}),
                  lambda d: d["classes"][0].update(remote={"kind": "equals", "value": "available"}),
                  lambda d: d["classes"][0].update(creations=[]),
                  lambda d: d["classes"][0].update(creations=["window-open", "browser-window"]),
                  lambda d: d["classes"][0].update(creations=["tray"]),
                  lambda d: d["classes"][0].pop("creations"),
                  lambda d: d["classes"][0]["app"].update(switches={"kind": "equals", "value": True}),
                  lambda d: d["classes"][0]["app"].update(remote_package={"kind": "subset", "values": []}),
                  lambda d: d["classes"][0]["app"].update(scheme_privileges={"kind": "subset", "values": ["built-in"]}),
                  lambda d: d["classes"][0]["app"].update(scheme_privileges={"kind": "subset", "values": ["b+a"]}),
                  lambda d: d["classes"][0]["preferences"].update(sandbox={"kind": "one-of", "values": []}),
                  lambda d: d["classes"][0]["preferences"].update(sandbox={"kind": "one-of", "values": [True, False]}),
                  lambda d: d["classes"].reverse()):
            d = copy.deepcopy(good)
            f(d)
            with self.assertRaises(c.ContentError):
                c.validate_classes(d, kinds, c.load("preferences.json"))


    def test_every_a_class_keeps_a1s_values(self):
        # spec: grammar.md "Family A" (Drydock's freeze review of c8ffdab, N6)
        import copy
        kinds, good, prefs = c.load("constraints.json"), c.load("classes.json"), c.load("preferences.json")
        def a4(x):
            x.update(creations=["webview"], preload=dict(x["preload"], frames="all"))
            x["preferences"]["nodeIntegrationInSubFrames"]["value"] = True
        fixed = ("allowRunningInsecureContent", "contextIsolation", "nodeIntegration", "nodeIntegrationInWorker", "sandbox",
                 "webSecurity")
        bad = [lambda x, n=n: x["preferences"].update({n: {"kind": "any"}}) for n in fixed]
        bad += [lambda x, n=n: x["preferences"][n].update(value=not x["preferences"][n]["value"]) for n in fixed]
        bad += [lambda x: x["preferences"].update(sandbox={"kind": "subset", "values": []}),
                lambda x: x["preferences"].update(webviewTag={"kind": "any"}),
                lambda x: x["preferences"].update(nodeIntegrationInSubFrames={"kind": "any"}),
                lambda x: x["preload"].update(surface="node"), lambda x: x["preload"].update(frames="all"),
                lambda x: x["preferences"]["nodeIntegrationInSubFrames"].update(value=True),
                lambda x: x.update(worlds=["page+preload"]), lambda x: x.update(worlds=["page"]),
                lambda x: x["app"].update(remote_package={"kind": "any"})]
        def run(f, family="A"):
            d = copy.deepcopy(good)
            d["classes"] = d["classes"][:1]
            f(d["classes"][0])
            d["classes"][0]["id"] = family + "1-x"
            c.validate_classes(d, kinds, prefs)
        run(lambda x: None)
        run(a4)
        for n, f in enumerate(bad):
            with self.assertRaises(c.ContentError, msg=n):
                run(f)
        # spec: grammar.md "Family A" -- a process has no page, so no world of one
        def process(x):
            x.update(creations=["utility-process"], preload=None, worlds=[])
        def both(x):
            x.update(creations=["browser-window", "utility-process"], preload=None, worlds=[])
        run(process)
        with self.assertRaises(c.ContentError):
            run(both)
        run(bad[0], "B")
        # a constraint that no preference's value can be compared with crashed the matcher, whatever the family
        with self.assertRaises(c.ContentError):
            run(bad[2 * len(fixed)], "B")

    def test_a_kind_is_enforced_by_its_own_fixtures(self):
        # spec: grammar.md "A class record" (N1)
        import copy
        kinds, good, prefs = c.load("constraints.json"), c.load("classes.json"), c.load("preferences.json")
        a1 = copy.deepcopy(good["classes"][0])
        a1["fixtures"] = {"negative": ["recaulk:t#browser-window", "recaulk:t#window-open-x"],
                          "positive": ["recaulk:t#browser-window-a", "recaulk:t#web-contents-view"]}
        self.assertEqual([k for k in c.CREATIONS if c.enforces(a1, k)], ["browser-window"])
        for test, ok in (("recaulk:t#browser-window", True), ("drydock:t/a.js#window-open-tag@sha256:" + "0" * 64, True),
                         ("recaulk:t#n", False), ("recaulk:t#webview", False), ("recaulk:t#browser-windows", False)):
            d = copy.deepcopy(good)
            d["classes"][0]["fixtures"]["positive"] = [test]
            if ok:
                c.validate_classes(d, kinds, prefs)
            else:
                with self.assertRaises(c.ContentError, msg=test):
                    c.validate_classes(d, kinds, prefs)

    def test_a_status_that_got_worse(self):
        # spec: grammar.md "The inventory" (N5)
        order = ["full", "partial", "unverified", "unavailable", None]
        for n, a in enumerate(order):
            for m, b in enumerate(order):
                self.assertIs(c.got_worse(a, b), m > n, (a, b))
        with self.assertRaises(c.ContentError):
            c.got_worse("full", "fine")


class EngineRows(unittest.TestCase):
    """WKWebView's engine says what becomes of every preference: electron/runtime/host/EHWKPreferences.m"""
    # name -> (what it takes, or None for any value; what goes without a word; what is lost otherwise)
    SOURCE = read(os.path.join(ROOT, "electron", "runtime", "host", "EHWKPreferences.m")).decode("utf-8")
    FOUND = re.findall(r'^    \{"(\w+)", (?:NULL|"([^"]*)"), "([^"]*)", "([^"]*)"\},', SOURCE, re.M)
    ROWS = {name: (takes.split() or None, quiet.split(), loss) for name, takes, quiet, loss in FOUND}
    CONTENTS = sorted(glob.glob(os.path.join(CONTENT, "I1-C*")))

    @staticmethod
    def among(value, texts):
        text = "'%s'" % value if isinstance(value, str) else json.dumps(value)
        return text in texts or (isinstance(value, str) and "string" in texts) or \
            (not isinstance(value, bool) and isinstance(value, (int, float)) and value > 0 and "positive" in texts)

    def loaded(self, name):
        return [json.loads(read(os.path.join(d, name)).decode("utf-8")) for d in self.CONTENTS]

    def test_each_row_was_read(self):
        table = self.SOURCE.split("kRows[] = {")[1].split("\n};")[0]
        self.assertEqual(len(self.FOUND), len(re.findall(r'\{\s*"', table)))
        self.assertEqual(len(self.ROWS), len(self.FOUND), "a name has two rows")

    def test_every_preference_has_a_row(self):
        self.assertTrue(self.CONTENTS)
        for d in self.loaded("preferences.json"):
            self.assertEqual({p["name"]: p["class"] == "inert" for p in d["preferences"]},
                             {name: row[0] is None for name, row in self.ROWS.items()}, d["content"])

    def test_every_class_can_be_made(self):
        for d in self.loaded("classes.json"):
            for each in d["classes"]:
                for name, rule in each["preferences"].items():
                    self.assertEqual(rule["kind"], "equals", (each["id"], name))
                    self.assertTrue(self.among(rule["value"], self.ROWS[name][0]), (each["id"], name, rule["value"]))

    def test_what_must_be_stated_is_what_every_class_states(self):
        stated = re.search(r'kStated = @"([^"]*)"', self.SOURCE).group(1).split()
        for d in self.loaded("classes.json"):
            for each in d["classes"]:
                self.assertEqual(sorted(stated + ["webviewTag"]), sorted(each["preferences"]), each["id"])

    def test_electron_s_defaults_are_taken_without_a_word(self):
        classed = {p["name"]: p["class"] for d in self.loaded("preferences.json") for p in d["preferences"]}
        spoken = set()
        for d in self.loaded("defaults-table.json"):
            for version in d["versions"]:
                values = {p["name"]: p["default"] for p in version["preferences"]}
                values["sandbox"] = True    # as every class has it
                for rule in version["after_defaults"]:
                    if all(values[i["name"]] in i["in"] for i in rule["if"]):
                        values.update(rule["set"])
                for name, value in values.items():
                    if classed[name] == "constrained":
                        continue
                    takes, quiet, loss = self.ROWS[name]
                    self.assertTrue(takes is None or self.among(value, takes), (version["electron"], name, value))
                    if not self.among(value, quiet):
                        spoken.add(name)
        self.assertEqual(spoken, {"enableWebSQL"})

    def test_a_loss_has_words(self):
        for name, (takes, quiet, loss) in self.ROWS.items():
            if takes is not None and set(takes) - set(quiet):
                self.assertTrue(loss, name)


class CxxRuntime(unittest.TestCase):
    def test_check(self):
        # spec: grammar.md "The C++ runtime" -- the same product, at least the release the addon needs
        need = c.load("runtime.json")["cxx_runtime"]
        self.assertEqual(need, {"min_version": "22.1.8-mavericks.50", "product": "libcxx22"})
        for v in ("22.1.8-mavericks.50", "22.1.8-mavericks.100", "22.1.10-mavericks.1"):
            c.check_cxx_runtime(need, {"product": "libcxx22", "version": v})
        own = {"product": "libcxx22", "version": "22.1.8-mavericks.50"}
        for bad, have in ((need, dict(own, version="22.1.8-mavericks.9")), (need, dict(own, product="libcxx23")),
                          (dict(need, extra=1), own), ({"product": "system"}, own), ({"product": "libcxx22"}, own),
                          (dict(need, min_version="22.1.8"), own), (dict(need, min_version="22.1-mavericks.50"), own),
                          (dict(need, min_version="22.1.8.1-mavericks.50"), own)):
            with self.assertRaises(c.ContentError, msg=repr((bad, have))):
                c.check_cxx_runtime(bad, have)

    def test_an_addon_recorded_as_pure_c(self):
        # spec: grammar.md "The C++ runtime" -- the load commands of the addon and of the payload's libraries it loads
        need = c.load("runtime.json")["cxx_runtime"]
        plain = ["/usr/lib/libSystem.B.dylib", "@rpath/libfoo.dylib", "/usr/lib/libc.dylib", "@rpath/mylibc++.dylib"]
        c.check_addon_links(None, plain)
        for lib in ("/usr/lib/libc++.1.dylib", "/usr/lib/libc++abi.dylib", "@rpath/libc++abi.1.dylib",
                    "@loader_path/../lib/libc++.1.dylib", "/usr/lib/libstdc++.6.dylib", "libstdc++.6.0.9.dylib"):
            with self.assertRaisesRegex(c.ContentError, "no cxx_runtime", msg=lib):
                c.check_addon_links(None, plain + [lib])
            c.check_addon_links(need, plain + [lib])


def first(d):
    """D as C = 1 could be."""
    test = "recaulk:tests/x.js#a"
    status = {e["id"]: e for e in d["inventory.json"]["entries"]}
    status["api:app.quit"]["status"], status["api:app.focus"]["status"] = "unavailable", "full"
    d["inventory.json"]["entries"].append(dict(status["cap:node-minor"], id="cap:made-up"))
    d["inventory.json"]["entries"].sort(key=lambda e: e["id"])
    d["requirements.json"].update(
        capabilities=[{"meaning": "x", "name": "made-up", "test": test}],
        node=[dict(d["requirements.json"]["node"][0], floor="24.30.0-mavericks.1", napi=11),
              {"cxx_runtime": {"min_version": "30.1.0-mavericks.2", "product": "libcxx30"}, "floor": "26.1.0-mavericks.1", "modules": 147,
               "napi": 11}],
        presentations=[{"chrome": None, "electron": [["44.12.2", "44.12.3"]], "reason": "x", "test": test}])
    d["vocabulary.json"]["entries"].append({
        "implements": ["api:shell.openExternal@main"], "meaning": "x", "name": "open-url",
        "parameters": [{"name": "url", "types": ["string"]}, {"name": "options", "types": ["object", "undefined"]}],
        "returns": ["promise"], "tests": [test], "world": "main"})


def second(d):
    """C = 2 on that."""
    d["vocabulary.json"]["entries"][0]["withdrawn"] = 2


class Revisions(unittest.TestCase):
    def ids(self, d):
        """The inventory's ids and the classes' (N3)."""
        return {e["id"] for e in c.load("inventory.json", d)["entries"]}, {
            x["id"] for x in c.load("classes.json", d)["classes"]}

    def test_the_committed_contents(self):
        # spec: grammar.md "Ids are never removed", "The schemas" -- each of them whole, each step, and the export lists
        c.validate_all(CONTENT)

    def tree(self, *changes, lists=None):
        """The contents after each of CHANGES, one on the other, and the lists of what their Nodes export; checked whole."""
        with tempfile.TemporaryDirectory() as t:
            shutil.copytree(C0, os.path.join(t, "I1-C0"))
            now, floors = variant.BASE, {n["floor"] for n in variant.BASE["requirements.json"]["node"]}
            for n, change in enumerate(changes, 1):
                now = copy.deepcopy(now)
                for name in set(now) - {"defaults-table.json"}:
                    now[name]["content"] = n
                change(now)
                variant.write(now, os.path.join(t, "I1-C%d" % n))
                nodes = now.get("requirements.json", {}).get("node", [])
                floors |= {x["floor"] for x in nodes if isinstance(x, dict) and "floor" in x}
            os.mkdir(os.path.join(t, "node-exports"))
            for floor in floors if lists is None else lists:
                with open(os.path.join(t, "node-exports", floor + ".txt"), "w") as f:
                    f.write("_napi_create_function\n")
            c.validate_all(t)

    def test_a_later_content(self):
        # spec: 2026-12-26 review of 25d902d, 2 -- made up: C = 1 raises the floor, and adds a second major, an entry, a
        #       capability, a presentation and an id. A status gets worse, and one better. C = 2 withdraws the entry
        old, new = "24.24.0-mavericks.15", ["24.30.0-mavericks.1", "26.1.0-mavericks.1"]
        self.tree()
        self.tree(first)
        self.tree(first, second)
        for lists in ([old], [old, new[0]], new, [old] + new + ["24.31.0-mavericks.1"]):
            with self.subTest(lists), self.assertRaisesRegex(c.ContentError, "node-exports"):
                self.tree(first, lists=lists)

    def test_an_old_receipt_with_the_later_contents(self):
        # made up: a C = 0 receipt that relied on app.quit, whose status is worse at C = 1. The sample relied on neither change
        with open(os.path.join(HERE, "sample-receipt.json"), encoding="utf-8") as f:
            sample = json.load(f)
        relied = copy.deepcopy(sample)
        relied["findings"].append(dict([x for x in sample["findings"] if x.get("id") == "cap:window-open"][0], id="api:app.quit"))
        relied["findings"].sort(key=c.canonical)
        files = copy.deepcopy(variant.BASE)
        for n, change in enumerate((first, second), 1):
            for name in set(files) - {"defaults-table.json"}:
                files[name]["content"] = n
            change(files)
            content = receiptlib.Content(files)
            for r, worse in ((sample, []), (relied, [("api:app.quit", "unverified", "unavailable")])):
                data = c.canonical(r)
                receiptlib.read_receipt(data, (hashlib.sha256(data).hexdigest() + "\n").encode(), content)
                self.assertEqual(receiptlib.check_statuses(r, content), worse)
                self.assertEqual(receiptlib.check_withdrawn(r, content), [])
            with self.assertRaisesRegex(receiptlib.s.Refused, "^statuses: .*api:app.quit"):
                receiptlib.check_statuses(dict(relied, mode="strict"), content)
            called = dict(sample, adaptations=[{"entry": "open-url"}])
            self.assertEqual(receiptlib.check_withdrawn(called, content), ["open-url"] if n == 2 else [])

    def test_a_later_content_that_is_broken(self):
        def entry(d, ident):
            return [e for e in d["inventory.json"]["entries"] if e["id"] == ident][0]

        def owner(d, name):
            return [o for o in d["inventory.json"]["owners"] if o["name"] == name][0]
        # an owner may come to more contexts, and keep its bare one
        self.tree(lambda d: (first(d), owner(d, "powerMonitor").update(contexts=["main", "utility"])))
        broken = {
            "aliases.json": [lambda d: d["aliases.json"]["aliases"][0].update(via=["jump"])],
            "classes.json": [lambda d: d["classes.json"]["classes"][0]["creations"].reverse(), lambda d: d["classes.json"]["classes"].pop()],
            "constraints.json": [lambda d: d["constraints.json"]["provenance"].pop()],
            "content.json": [lambda d: d["content.json"].update(content=2), lambda d: d["content.json"].update(more=1)],
            "defaults-table.json": [lambda d: d["defaults-table.json"].update(format=2)],
            "inventory.json": [lambda d: d["inventory.json"]["entries"].remove(entry(d, "api:app.quit")),
                               lambda d: entry(d, "cap:node-minor").update(status="unavailable"),
                               lambda d: owner(d, "ipcMain").update(bare_context="utility", contexts=["main", "utility"])],
            "preferences.json": [lambda d: d["preferences.json"]["preferences"][0].update({"class": "other"})],
            "requirements.json": [lambda d: d["requirements.json"]["node"].pop(0), lambda d: d["requirements.json"]["node"][0].update(napi=9)],
            "runtime.json": [lambda d: d["runtime.json"].clear(), lambda d: d["runtime.json"]["cxx_runtime"].update(product="libcxx30")],
            "vocabulary.json": [lambda d: d["vocabulary.json"]["entries"][0].update(world="page"),
                                lambda d: d["vocabulary.json"]["entries"][0].update(withdrawn=2)],
        }
        self.assertEqual(set(broken), set(c.FILES))
        for file, changes in broken.items():
            for n, change in enumerate(changes):
                with self.subTest(file, n=n), self.assertRaises(c.ContentError):
                    self.tree(lambda d: (first(d), change(d)))
            with self.subTest(file, gone=True), self.assertRaises(c.ContentError):
                self.tree(lambda d: (first(d), d.pop(file)))
        for change in (lambda d: d["vocabulary.json"]["entries"].clear(), lambda d: d["vocabulary.json"]["entries"][0].update(meaning="y"),
                       lambda d: d["requirements.json"]["capabilities"].clear(),
                       lambda d: d["requirements.json"]["node"].pop(), lambda d: d["requirements.json"]["node"][0].update(modules=138)):
            with self.assertRaisesRegex(c.ContentError, "kept: "):
                self.tree(first, lambda d: (second(d), change(d)))

    def test_an_id_that_informs_never_gets_worse(self):
        # spec: grammar.md "Ids" -- a strict app would be refused for something that no runtime can lack
        old = c.load("inventory.json")

        def changed(ident, **more):
            new = copy.deepcopy(old)
            [e.update(more) for e in new["entries"] if e["id"] == ident]
            return new
        c.check_next_inventory(old, old)
        for ident in c.INFORMING:
            c.check_next_inventory(old, changed(ident, status="full"))
            for more in ({"status": "unavailable"}, {"electron": [["4.0.0", "45.0.0"]]}):
                with self.subTest(ident, more=more), self.assertRaisesRegex(c.ContentError, ident):
                    c.check_next_inventory(old, changed(ident, **more))
        c.check_next_inventory(old, changed("cap:service-worker-preload", status="unavailable"))
        with self.assertRaises(c.ContentError):
            c.check_next_inventory(old, dict(old, entries=[e for e in old["entries"] if e["id"] != "cap:node-minor"]))

    def test_the_check_can_fail(self):
        c.check_superset({"api:app"}, {"api:app", "api:app.quit"})
        with self.assertRaises(c.ContentError):
            c.check_superset({"api:app", "cap:sync-require"}, {"api:app", "cap:sync-require@preload"})
        inventory, classes = self.ids(C0)
        self.assertIn("api:app", inventory)
        with self.assertRaises(c.ContentError):
            c.check_superset(classes, classes - {"A1-sandboxed"})


class Spi(unittest.TestCase):
    def test_table_matches_the_document(self):
        # spec: electron/sdk/SPI.md -- spi.json is its machine-readable half (F18), and its evidence is committed (F17)
        sdk = os.path.join(ROOT, "electron", "sdk")
        d = c.loads_canonical(read(os.path.join(sdk, "spi.json")))
        with open(os.path.join(sdk, "SPI.md"), encoding="utf-8") as f:
            text = f.read()
        c.check_set([s["selector"] for s in d["selectors"]])
        self.assertEqual((d["format"], d["absent"]), (1, "unknown"))
        lines = {}
        for l in read(os.path.join(sdk, "evidence", "SHA256SUMS")).decode().splitlines():
            sha, n = l.split()
            b = read(os.path.join(sdk, "evidence", n))
            self.assertEqual(hashlib.sha256(b).hexdigest(), sha, n)
            lines[n] = b.decode().splitlines()
        self.assertEqual(len(lines), 5)
        for s in d["selectors"]:
            self.assertEqual(sorted(s), ["declared_in", "evidence", "selector", "use", "visibility"])
            self.assertIn(s["visibility"], ("public", "spi"))
            self.assertIn(s["use"], ("fallback", "probe-only", "runtime"))
            self.assertIn(s["selector"], text)
            if s["visibility"] == "spi":
                self.assertTrue(s["evidence"], s["selector"])
            for e in s["evidence"]:
                n, _, line = e.partition(":")
                got = json.loads(lines[n][int(line) - 1].split("ELECTRON-PROBE ", 1)[1])
                if s["selector"] == "-[WKWebView _webProcessIdentifier]" and got["mode"] in ("session", "sandbox"):
                    continue
                self.assertIn(s["selector"], json.dumps(got), e)

    def test_private_methods_it_implements(self):
        # spec: electron/sdk/SPI.md, Implemented, never called -- each private method that the runtime's own classes have
        with open(os.path.join(ROOT, "electron", "sdk", "SPI.md"), encoding="utf-8") as f:
            part = f.read().split("## Implemented, never called", 1)[1].split("\n## ", 1)[0]
        host = os.path.join(ROOT, "electron", "runtime", "host")
        have = set()
        for n in sorted(os.listdir(host)):
            if n.startswith("EHWK") and n.endswith(".m"):
                with open(os.path.join(host, n), encoding="utf-8") as f:
                    for m in re.findall(r"^[-+] \([^)\n]*\)(_\w*:[^{;]*)\{", f.read(), re.M):
                        have.add("".join(re.findall(r"(\w+:)\(", m)))
        self.assertEqual(have, set(re.findall(r"-\[\w+ (_[\w:]+)\]", part)))


if __name__ == "__main__":
    unittest.main()
