# platform: host-agnostic
# spec: electron/content/grammar.md -- the committed content of I = 1, C = 0 is what the document says it is
import glob
import hashlib
import json
import os
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", "..", ".."))
CONTENT = os.path.join(ROOT, "electron", "content")
sys.path.insert(0, CONTENT)
import contentlib as c  # noqa: E402

C0 = os.path.join(CONTENT, "I1-C0")
FILES = ["aliases.json", "classes.json", "constraints.json", "defaults-table.json", "inventory.json",
         "preferences.json", "runtime.json"]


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
        for x in wide["classes"]:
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


class Revisions(unittest.TestCase):
    def ids(self, d):
        with open(os.path.join(d, "inventory.json"), "rb") as f:
            return {e["id"] for e in c.loads_canonical(f.read())["entries"]}

    def test_each_content_keeps_every_earlier_id(self):
        # spec: grammar.md "Ids are never removed" -- a receipt that names an id must stay readable
        by = {}
        for d in glob.glob(os.path.join(CONTENT, "I*-C*")):
            i, n = os.path.basename(d)[1:].split("-C")
            by.setdefault(int(i), []).append((int(n), d))
        self.assertIn(1, by)
        for dirs in by.values():
            dirs.sort()
            for (_, a), (_, b) in zip(dirs, dirs[1:]):
                c.check_superset(self.ids(a), self.ids(b))

    def test_the_check_can_fail(self):
        c.check_superset({"api:app"}, {"api:app", "api:app.quit"})
        with self.assertRaises(c.ContentError):
            c.check_superset({"api:app", "cap:sync-require"}, {"api:app", "cap:sync-require@preload"})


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


if __name__ == "__main__":
    unittest.main()
