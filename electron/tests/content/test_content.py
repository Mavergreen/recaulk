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
                  "api:MessagePortMain#postMessage@utility"):
            self.assertIn(i, self.ids)
        for i in ("cap:sync-require", "api:process.chrome@main", "api:webviewTag", "api:process.parentPort@main"):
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
        got = inv.candidates("did-fail-load", "44.12.2", ["main"])
        self.assertEqual(got, ["event:WebContents#did-fail-load"])
        got = inv.candidates("message", "44.12.2", ["main"])
        c.check_set(got)
        self.assertIn("event:Debugger#message", got)
        self.assertGreater(len(got), 1)
        self.assertEqual(inv.candidates("mavericks-prepare-update", "44.12.2", ["main"]), [])


class Classes(unittest.TestCase):
    def test_records(self):
        d = c.load("classes.json")
        self.assertEqual([x["id"] for x in d["classes"]], ["A1-sandboxed", "A2-no-preload"])
        for x in d["classes"]:
            c.parse_class_id(x["id"])
            c.check_set(x["worlds"])
            self.assertEqual(x["fixtures"], {"negative": [], "positive": []})

    def test_unknown_field_or_kind_refuses(self):
        import copy
        kinds = c.load("constraints.json")
        good = c.load("classes.json")
        c.validate_classes(good, kinds, c.load("preferences.json"))
        for f in (lambda d: d["classes"][0].update(extra=1),
                  lambda d: d["classes"][0]["preferences"].update(sandbox={"kind": "maybe"}),
                  lambda d: d["classes"][0]["preferences"].update(spellcheck={"kind": "any"}),
                  lambda d: d["classes"][0]["preferences"].pop("sandbox"),
                  lambda d: d["classes"][0]["app"].pop("switches"),
                  lambda d: d["classes"][0]["partition"].update(allowed=["memory", "default"]),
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
                          (dict(need, min_version="22.1.8"), own)):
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
