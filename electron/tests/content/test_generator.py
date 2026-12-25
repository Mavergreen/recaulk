# platform: host-agnostic
# spec: electron/content/generate-inventory.py -- the same inputs give the same bytes, on small stand-ins for
#       electron-api.json; tests/electron/content-regenerate.sh repeats it on Electron's own files, with the network
import copy
import hashlib
import json
import os
import random
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
CONTENT = os.path.normpath(os.path.join(HERE, "..", "..", "content"))
sys.path.insert(0, CONTENT)
import contentlib as c  # noqa: E402

GEN = os.path.join(CONTENT, "generate-inventory.py")


def proc(*on):
    return {k: k in on for k in ("main", "renderer", "utility")}


def module(name, on, **k):
    return dict({"name": name, "type": "Module", "process": on, "methods": [], "properties": [], "events": []}, **k)


def klass(name, on, **k):
    return dict({"name": name, "type": "Class", "process": on, "staticMethods": [], "staticProperties": [],
                 "instanceMethods": [], "instanceProperties": [], "instanceEvents": []}, **k)


def names(*n):
    return [{"name": x, "type": "String"} for x in n]


IPC = module("ipcRenderer", proc("renderer"), methods=names("send"))
OLD = [
    module("app", proc("main"), methods=names("quit", "gone"), events=names("ready"), properties=[
        {"name": "dock", "type": "Object", "properties": [{"name": "setIcon", "type": "Function"}]}]),
    IPC,
    klass("Session", proc("main"), instanceEvents=names("will-download")),
    module("session", proc("main"), properties=[{"name": "defaultSession", "type": "Session"}]),
    {"name": "Rectangle", "type": "Structure", "properties": names("x")},
]
# spec: electron-api.json v7.0.0 to v9.4.4 -- each owner is flagged main and renderer, ipcRenderer too
BROKEN = [dict(x, process=proc("main", "renderer")) if "process" in x else x for x in copy.deepcopy(OLD)]
NEW = [
    module("app", proc("main"), methods=names("quit", "late()"), events=names("ready"),
           properties=[{"name": "dock", "type": "Dock"}]),
    klass("Dock", proc("main"), instanceMethods=names("setIcon")),
    IPC,
    klass("Session", proc("main"), instanceEvents=names("will-download")),
    module("session", proc("main"), methods=[{"name": "fromPartition", "returns": {"type": "Session"}}],
           properties=[{"name": "defaultSession", "type": "Session"}]),
]
SUPPLEMENT = {"nested": {"app.dock": {"to": "Dock", "source": "x"}}, "caps": [], "contexts": {}, "members": [],
              "modules": [], "owner_names": {}, "type_names": {}}


def generate(inputs, supplement=SUPPLEMENT, shuffle=None):
    with tempfile.TemporaryDirectory() as d:
        pins = []
        for v, doc in inputs:
            doc = copy.deepcopy(doc)
            if shuffle:
                shuffle.shuffle(doc)
                for x in doc:
                    for l in x.values():
                        if isinstance(l, list):
                            shuffle.shuffle(l)
            b = json.dumps(doc).encode()
            with open(os.path.join(d, v + ".json"), "wb") as f:
                f.write(b)
            pins.append("%s %s\n" % (v, hashlib.sha256(b).hexdigest()))
        for n, t in (("pins", "".join(pins)), ("supplement.json", json.dumps(supplement))):
            with open(os.path.join(d, n), "w") as f:
                f.write(t)
        out = os.path.join(d, "out")
        os.mkdir(out)
        r = subprocess.run([sys.executable, "-B", GEN, "--pins", os.path.join(d, "pins"), "--supplement",
                            os.path.join(d, "supplement.json"), "--inputs", d, "--out", out],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
        if r.returncode:
            return r.stdout
        got = {}
        for n in os.listdir(out):
            with open(os.path.join(out, n), "rb") as f:
                got[n] = f.read()
        return got


class Generator(unittest.TestCase):
    INPUTS = [("6.0.0", OLD), ("7.0.0", BROKEN), ("10.0.0", NEW)]

    def test_union_ranges_contexts_and_aliases(self):
        got = generate(self.INPUTS)
        inv = c.loads_canonical(got["inventory.json"])
        at = {e["id"]: e["electron"] for e in inv["entries"]}
        self.assertEqual(at["api:app.gone"], [["6.0.0", "10.0.0"]])
        self.assertEqual(at["api:app.late"], [["10.0.0", None]])
        self.assertEqual(at["api:Dock#setIcon"], [["6.0.0", None]])
        self.assertEqual(at["event:app.ready"], [["6.0.0", None]])
        self.assertEqual(at["api:ipcRenderer.send@preload"], at["api:ipcRenderer.send@renderer"])
        self.assertNotIn("api:app.quit@main", at)
        self.assertFalse([i for i in at if "Rectangle" in i])
        al = {a["from"]: (a["to"], a["via"]) for a in c.loads_canonical(got["aliases.json"])["aliases"]}
        self.assertEqual(al, {"app.dock": ("Dock", ["property"]), "session.defaultSession": ("Session", ["property"]),
                              "session.fromPartition": ("Session", ["call"])})

    def test_a_gap_is_two_ranges(self):
        got = generate([("6.0.0", OLD), ("10.0.0", NEW), ("11.0.0", OLD)])
        at = {e["id"]: e["electron"] for e in c.loads_canonical(got["inventory.json"])["entries"]}
        self.assertEqual(at["api:app.gone"], [["6.0.0", "10.0.0"], ["11.0.0", None]])

    def test_a_context_can_have_some_of_an_owners_members(self):
        # spec: supplement.json "contexts" -- a process run as Node has only some of Electron's process members
        sup = dict(SUPPLEMENT, contexts={"app": {"source": "x", "add": [
            {"context": "node", "electron": [["10.0.0", None]], "members": ["quit"]}]}})
        at = {e["id"]: e["electron"] for e in c.loads_canonical(generate(self.INPUTS, sup)["inventory.json"])["entries"]}
        self.assertEqual((at["api:app@node"], at["api:app.quit@node"]), ([["10.0.0", None]], [["10.0.0", None]]))
        self.assertEqual(at["api:app.late@main"], [["10.0.0", None]])
        self.assertNotIn("api:app.late@node", at)
        self.assertNotIn("event:app.ready@node", at)
        sup["contexts"]["app"]["add"][0]["members"] = ["noSuch"]
        self.assertIn("noSuch", generate(self.INPUTS, sup))

    def test_same_bytes_whatever_the_input_order(self):
        # spec: the inputs' digests are part of the output's sources, so only the entries can be compared here
        want = generate(self.INPUTS)
        for seed in range(3):
            got = generate(self.INPUTS, shuffle=random.Random(seed))
            for n in want:
                a, b = json.loads(want[n]), json.loads(got[n])
                if n == "inventory.json":
                    del a["sources"], b["sources"]
                self.assertEqual(json.dumps(a), json.dumps(b))
        self.assertEqual(want, generate(self.INPUTS))

    def test_a_wrong_digest_or_missing_input_refuses(self):
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "p"), "w") as f:
                f.write("6.0.0 " + "0" * 64 + "\n")
            for body in (None, b"[]"):
                if body is not None:
                    with open(os.path.join(d, "6.0.0.json"), "wb") as f:
                        f.write(body)
                r = subprocess.run([sys.executable, "-B", GEN, "--pins", os.path.join(d, "p"), "--inputs", d,
                                    "--out", d], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
                self.assertNotEqual(r.returncode, 0)
                self.assertFalse(os.path.exists(os.path.join(d, "inventory.json")))

    def test_an_unknown_shape_refuses(self):
        # spec: a member or type this generator does not know is a question for a person, not a skipped entry
        bad = copy.deepcopy(NEW)
        bad[0]["methods"].append({"name": "not a name"})
        self.assertIn("not a name", generate([("10.0.0", bad)]))
        bad = copy.deepcopy(NEW)
        bad.append({"name": "x", "type": "Widget"})
        self.assertIn("Widget", generate([("10.0.0", bad)]))


if __name__ == "__main__":
    unittest.main()
