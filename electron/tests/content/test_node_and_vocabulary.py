# platform: host-agnostic -- python3 and its standard library
# spec: electron/content/schemas/requirements-schema.json, its node; vocabulary-schema.json -- each field and each rule can
#       refuse
import copy
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import test_receipt as t  # noqa: E402

p, s, c = t.p, t.s, t.c
RES = t.RES
NODE = t.requirements()["node"]
# platform: share/node/embedding.json of nodejs-24.24.0-mavericks.15.pkg, SHA-256 3e9f4073...c862d0d1, read 2026-12-26
EMBEDDING = {
    "schema": 1, "release": "24.24.0-mavericks.15", "node_version": "24.24.0", "module_version": 137, "napi_version": 10,
    "arch": "x86_64", "min_macos": "10.9", "dylib": "lib/libnode.137.dylib", "install_name": "@rpath/libnode.137.dylib",
    "startup_snapshot": "lib/node/startup.blob", "headers": "include/node",
    "cxx_runtime": {"product": "libcxx22", "min_version": "22.1.8-mavericks.50"},
    "defines": ["_DARWIN_USE_64_BIT_INODE=1", "_LIBCPP_DISABLE_AVAILABILITY"],
    "cxxflags": ["-std=c++20", "-fno-aligned-new", "-faligned-allocation"]}
# made up: a Node that a later content could add, on another C++ runtime
CXX30 = {"product": "libcxx30", "min_version": "30.1.0-mavericks.2"}
NODE26 = {"cxx_runtime": CXX30, "floor": "26.1.0-mavericks.1", "modules": 147, "napi": 11}
EMBEDDING26 = dict(EMBEDDING, release="26.1.0-mavericks.1", node_version="26.1.0", module_version=147, napi_version=11, cxx_runtime=CXX30)
BOTH = [NODE[0], NODE26]
# what a prefix's mavergreen.plist says of the C++ library that a libnode leads to, as grammar.md "The C++ runtime" has it
LIBRARIES = {"libcxx22": {"product": "libcxx22", "version": "22.1.8-mavericks.50"}, "libcxx30": {"product": "libcxx30", "version": "30.1.0-mavericks.2"}}


def check_installed(node, embedding, library=LIBRARIES["libcxx22"]):
    p.check_installed(node, embedding, library)


def choose_node(nodes, r, embeddings):
    return p.choose_node(nodes, r, {n: (x, LIBRARIES[x["cxx_runtime"]["product"]] if x else None) for n, x in embeddings.items()})


SINCE = {"cap:cxx-runtime-relinked": "4.0.0", "cap:node-addon-lookup": "4.0.0", "cap:node-major": "4.0.0", "cap:node-minor": "4.0.0",
         "cap:service-worker-preload": "35.0.0"}


def receipt(original="24.23.0", recorded="24", mode="no-strict", addons=({"napi": 8}, {"modules": 137})):
    r = copy.deepcopy(t.SAMPLE)
    r["input"]["electron"]["node"], r["environment"]["process.versions.node"], r["mode"] = original, recorded, mode
    r["requirements"]["node"] = [dict(a, path=RES + "%d.node" % n) for n, a in enumerate(addons)]
    return r


class Node(unittest.TestCase):
    def test_the_product_names_the_release_that_was_measured(self):
        self.assertEqual(NODE, [{"cxx_runtime": EMBEDDING["cxx_runtime"], "floor": EMBEDDING["release"],
                                 "modules": EMBEDDING["module_version"], "napi": EMBEDDING["napi_version"]}])
        own = p.CONTENT.files["runtime.json"]["cxx_runtime"]
        self.assertEqual(own, EMBEDDING["cxx_runtime"], "the content's C++ runtime is not the one that this Node takes")
        check_installed(NODE[0], EMBEDDING)

    def test_every_field(self):
        def file(*items):
            return dict(t.requirements(), node=sorted(items, key=c.canonical))
        p.read_requirements(file(*BOTH))
        one = NODE[0]
        for items in ([], [one, one], [one, dict(one, modules=138)], [one, dict(NODE26, modules=137)], [dict(one, more=1)], [24],
                      [dict(one, floor="24.24.0")], [dict(one, floor="24.24.0-mavericks.015")], [dict(one, modules="137")],
                      [dict(one, napi=0)], [dict(one, modules=True)], [dict(one, cxx_runtime="libcxx22")],
                      [dict(one, cxx_runtime={"product": "libcxx22"})], [dict(one, cxx_runtime={"product": "system"})],
                      [dict(one, cxx_runtime=dict(CXX30, min_version="30.1.0"))], [dict(one, cxx_runtime=dict(CXX30, more=1))],
                      # runtime.json's is none of theirs
                      [dict(one, cxx_runtime=CXX30)], [NODE26],
                      # it is that of the lowest major
                      [dict(one, cxx_runtime=CXX30), dict(NODE26, cxx_runtime=one["cxx_runtime"])],
                      [one, dict(NODE26, cxx_runtime=dict(CXX30, product="system"))]) + tuple(
                          [{n: v for n, v in one.items() if n != gone}] for gone in one):
            with self.subTest(items), self.assertRaises(s.Refused):
                p.read_requirements(dict(t.requirements(), node=items))
        with self.assertRaises(s.Refused):
            p.read_requirements({n: v for n, v in t.requirements().items() if n != "node"})

    def test_what_is_installed(self):
        for change in ({"release": "24.24.0-mavericks.16"}, {"release": "24.25.0-mavericks.1", "node_version": "24.25.0"}, {"napi_version": 11},
                       {"cxx_runtime": {"product": "libcxx22", "min_version": "22.1.8-mavericks.9"}},
                       # spec: mavergreen-nodejs README.md "Embedding libnode" at e25849d -- a reader ignores a key it doesn't know
                       {"a_new_fact": [1]}, {"cxx_runtime": dict(EMBEDDING["cxx_runtime"], a_new_fact=1)}):
            with self.subTest(change):
                check_installed(NODE[0], dict(EMBEDDING, **change))
        for change in ({"release": "24.24.0-mavericks.9"}, {"release": "24.23.0-mavericks.99"}, {"release": "26.1.0-mavericks.1"},
                       {"module_version": 138}, {"module_version": 136}, {"napi_version": 9}, {"schema": 2}, {"release": "24.24.0"},
                       {"cxx_runtime": CXX30}, {"arch": "arm64"}, {"node_version": "24.23.0"}, {"node_version": "24.24"},
                       {"schema": 2, "a_new_fact": 1}):
            with self.subTest(change), self.assertRaisesRegex(s.Refused, "^installed: .*24.24.0-mavericks.15"):
                check_installed(NODE[0], dict(EMBEDDING, **change))
        with self.assertRaisesRegex(s.Refused, "^installed: .*schema 2, .*reads 1"):
            check_installed(NODE[0], dict(EMBEDDING, schema=2))
        with self.assertRaisesRegex(s.Refused, "^installed: .*libcxx30"):
            check_installed(NODE[0], dict(EMBEDDING, cxx_runtime=CXX30))
        # platform: node24 24.24.0-mavericks.11, on this 10.9.5 Mac on 2026-12-26, has no embedding.json and no libnode
        with self.assertRaisesRegex(s.Refused, "^installed: .*node24 24.24.0-mavericks.15 or later"):
            check_installed(NODE[0], None)

    def test_the_cxx_runtime_that_is_installed(self):
        cxx, later = LIBRARIES["libcxx22"], dict(EMBEDDING, cxx_runtime={"product": "libcxx22", "min_version": "22.1.9-mavericks.1"})
        for embedding, version in ((EMBEDDING, "22.1.8-mavericks.51"), (EMBEDDING, "22.2.0-mavericks.1"), (later, "22.1.9-mavericks.1")):
            check_installed(NODE[0], embedding, dict(cxx, version=version))
        for embedding, library in ((EMBEDDING, dict(cxx, version="22.1.8-mavericks.9")), (later, cxx), (EMBEDDING, LIBRARIES["libcxx30"]),
                                   (EMBEDDING, None), (EMBEDDING, dict(cxx, version=None)), (EMBEDDING, dict(cxx, version="22.1.8")),
                                   (EMBEDDING, {"product": "libcxx22"}), (EMBEDDING, dict(cxx, product=1)), (EMBEDDING, "libcxx22")):
            with self.subTest(library), self.assertRaisesRegex(
                    s.Refused, "^installed: node24 needs libcxx22 %s or later" % embedding["cxx_runtime"]["min_version"]) as e:
                check_installed(NODE[0], embedding, library)
            self.assertNotIn("addon", str(e.exception))

    def test_the_rule_installed_names_every_key_and_its_type(self):
        says = [x["says"] for x in p.REQUIREMENTS["rules"] if x["id"] == "installed"][0]
        self.assertEqual(set(p.EMBEDDING_KEYS), set(EMBEDDING))
        for kind, wanted in ((int, "whole numbers above 0"), (str, "strings that aren't empty"), ([str], "arrays of such strings")):
            names = [n for n, k in p.EMBEDDING_KEYS.items() if k == kind]
            self.assertIn("%s and %s, %s" % (", ".join(names[:-1]), names[-1], wanted), says)
        self.assertIn("cxx_runtime, an object with two such strings, product and min_version", says)

    def test_an_embedding_that_is_malformed(self):
        wrong = {int: (None, True, "1", 1.0, [], 0, -1), str: (None, 1, True, [], {}, ""), list: (None, "x", {}, [1], [None]),
                 dict: (None, "libcxx22", [], {})}
        for name, value in EMBEDDING.items():
            for bad in wrong[type(value)] + ("gone",):
                x = dict(EMBEDDING, **{name: bad})
                if bad == "gone":
                    del x[name]
                with self.subTest(name, bad=bad), self.assertRaisesRegex(s.Refused, "^installed: .*%s.*24.24.0-mavericks.15" % name):
                    check_installed(NODE[0], x)
        for name in EMBEDDING["cxx_runtime"]:
            for bad in (None, 1, "", "x y"):
                with self.subTest(name, bad=bad), self.assertRaisesRegex(s.Refused, "^installed: .*%s" % name):
                    check_installed(NODE[0], dict(EMBEDDING, cxx_runtime=dict(EMBEDDING["cxx_runtime"], **{name: bad})))
            with self.subTest(name), self.assertRaisesRegex(s.Refused, "^installed: .*%s" % name):
                check_installed(NODE[0], dict(EMBEDDING, cxx_runtime={n: v for n, v in EMBEDDING["cxx_runtime"].items() if n != name}))
        for bad in ([], "x", 1, True, {}):
            with self.subTest(bad), self.assertRaisesRegex(s.Refused, "^installed: "):
                check_installed(NODE[0], bad)

    def test_a_later_content_keeps_each_major(self):
        def of(*items):
            return {"node": list(items)}
        one, raised = NODE[0], dict(NODE[0], floor="24.31.0-mavericks.2")
        for new in (of(one), of(*BOTH), of(raised), of(dict(raised, napi=11)), of(dict(raised, modules=138)), of(dict(raised, cxx_runtime=CXX30))):
            with self.subTest(new):
                p.check_next_node(of(one), new)
        p.check_next_node(of(*BOTH), of(raised, NODE26))
        for old, new, says in ((of(*BOTH), of(one), "node26"), (of(one), of(NODE26), "node24"),
                               (of(raised), of(one), "24.31.0"), (of(one), of(dict(raised, napi=9)), "napi"),
                               (of(one), of(dict(one, napi=11)), "napi"), (of(one), of(dict(one, modules=138)), "modules"),
                               (of(one), of(dict(one, cxx_runtime=CXX30)), "cxx_runtime")):
            with self.subTest(new), self.assertRaisesRegex(s.Refused, "^kept: .*" + says):
                p.check_next_node(old, new)
        # a major leaves only as the maintainer decided, and what stays is still judged
        p.check_next_node(of(*BOTH), of(NODE26), {24})
        for old, new, left, says in ((of(*BOTH), of(NODE26), {26}, "node24"), (of(*BOTH), of(dict(NODE26, napi=10)), {24}, "napi")):
            with self.subTest(left), self.assertRaisesRegex(s.Refused, "^kept: .*" + says):
                p.check_next_node(old, new, left)
        with self.assertRaisesRegex(s.Refused, "^chosen: .*takes no Node 24"):
            choose_node([NODE26], receipt(mode="strict", addons=()), {24: EMBEDDING, 26: EMBEDDING26})

    def test_a_later_content_keeps_each_capability(self):
        def of(*items):
            return dict(t.requirements(), capabilities=[dict({"meaning": "x", "test": "recaulk:tests/x.js#a"}, **i) for i in items])
        a, b = {"name": "a"}, {"name": "b"}
        for old, new in ((of(), of(a)), (of(a), of(a)), (of(a), of(a, b)), (of(b), of(a, b)), (of(a), of(dict(a, test="recaulk:tests/y.js#b")))):
            p.check_next_requirements(old, new)
        for old, new, says in ((of(a), of(), "a is gone"), (of(a, b), of(b), "a is gone"), (of(a), of(dict(a, meaning="y")), "a has another meaning")):
            with self.subTest(new=new), self.assertRaisesRegex(s.Refused, "^kept: .*" + says):
                p.check_next_requirements(old, new)
        with self.assertRaisesRegex(s.Refused, "^kept: node24"):
            p.check_next_requirements(of(), dict(of(), node=[NODE26]))
        says = [x["says"] for x in p.REQUIREMENTS["rules"] if x["id"] == "kept"][0]
        self.assertIn("every capability of an earlier one, with the same meaning", says)
        self.assertIn("only its test may change, and the new one still covers the whole meaning.", says)

    def test_the_findings_that_the_rules_ask_for(self):
        # spec: electron/content/grammar.md "Ids" -- C = 0 has an id for each
        at = {e["id"]: e["electron"] for e in p.CONTENT.files["inventory.json"]["entries"]}
        self.assertEqual({n: at[n] for n in SINCE}, {n: [[since, None]] for n, since in SINCE.items()})
        self.assertEqual(set(c.INFORMING), set(SINCE) - {"cap:service-worker-preload"})
        rules = " ".join(x["says"] + x["wrong"] for x in p.REQUIREMENTS["rules"])
        for name in ("cap:node-major", "cap:node-minor", "cap:node-addon-lookup", "cap:cxx-runtime-relinked"):
            self.assertIn(name, rules)
        for name in SINCE:
            r = copy.deepcopy(t.SAMPLE)
            r["findings"].append({"id": name, "outcome": "unresolved", "status": "unverified", "content": 0, "places": [], "note": "x"})
            r["findings"].sort(key=c.canonical)
            with self.subTest(name):
                p.read_receipt(*t.packed(r))

    def test_a_library_that_the_runtime_was_not_built_for(self):
        rule = [x for x in p.REQUIREMENTS["rules"] if x["id"] == "bound"][0]
        self.assertEqual((rule["by"], rule["when"]), (["runtime"], "launch"))
        for word in ("before any of the app's code", "either mode", "by name", "RTLD_NOW", "UNVERIFIED", "amendment 13, A",
                     "recorded decision of the maintainer", "not installed"):
            self.assertIn(word, rule["says"] + rule["wrong"])
        self.assertNotIn("a list", rule["says"])

    def test_what_imports_says(self):
        says = [x for x in p.REQUIREMENTS["rules"] if x["id"] == "imports"][0]["says"]
        for word in ("import table", "x86_64 slice", "dlsym", "flat namespace", "uv_", "node_api_module_get_api_version_v1", "node-exports", "cap:node-addon-lookup", "weak"):
            self.assertIn(word, says)

    def test_the_node_that_an_app_is_converted_for(self):
        for nodes, original, strict, major in ((NODE, "24.23.0", True, 24), (NODE, "24.30.1", True, 24), (NODE, "22.9.0", False, 24),
                                               (BOTH, "24.23.0", True, 24), (BOTH, "26.0.0", True, 26), (BOTH, "22.9.0", False, 26),
                                               (NODE, "26.0.0", False, 24)):
            with self.subTest(original=original, nodes=len(nodes)):
                self.assertEqual(p.major(p.node_for(nodes, original, strict)), major)
        for nodes, original in ((NODE, "22.9.0"), (NODE, "26.0.0"), (NODE, "2.4.0"), (BOTH, "25.0.0")):
            with self.subTest(original), self.assertRaisesRegex(s.Refused, "^converted: .*%s" % original):
                p.node_for(nodes, original, True)

    def test_what_an_addon_needs(self):
        for addons, fine in (((), True), (({"napi": 10}, {"modules": 137}), True), (({"napi": 11},), False),
                             (({"napi": 1}, {"modules": 136}), False), (({"modules": 149},), False)):
            with self.subTest(addons):
                self.assertEqual(not p.addons_lack(receipt(addons=addons), 137, 10, "libcxx22"), fine)
        for cxx, fine in ((EMBEDDING["cxx_runtime"], True), (CXX30, False), ({"product": "system"}, False)):
            with self.subTest(cxx):
                self.assertEqual(not p.addons_lack(receipt(addons=({"napi": 8, "cxx_runtime": cxx},)), 137, 10, "libcxx22"), fine)

    def test_the_node_that_an_app_runs_on(self):
        installed = {24: EMBEDDING, 26: EMBEDDING26}
        napi, both = ({"napi": 8},), ({"napi": 8}, {"modules": 137})
        later = dict(EMBEDDING, release="24.31.0-mavericks.2", node_version="24.31.0", napi_version=11)
        for why, nodes, there, r, major in (
                ("the usual one", NODE, {24: EMBEDDING}, receipt(), 24),
                ("an update that keeps the major", NODE, {24: later}, receipt(mode="strict"), 24),
                ("a second major", BOTH, installed, receipt(mode="strict"), 24),
                ("a second major, and no strict", BOTH, installed, receipt(addons=napi), 24),
                ("the new major alone, N-API only", BOTH, {26: EMBEDDING26}, receipt(addons=napi), 26),
                ("a content without the old one, N-API only", [NODE26], installed, receipt(addons=napi), 26),
                ("converted for the new one", BOTH, installed, receipt("26.0.0", "26", "strict", ({"modules": 147},)), 26),
                ("a 24 on another C++ runtime, N-API only", BOTH, {24: dict(EMBEDDING, cxx_runtime=CXX30), 26: EMBEDDING26},
                 receipt(addons=napi), 26),
                ("a floor that was raised, N-API only", [dict(NODE[0], floor="24.31.0-mavericks.2"), NODE26], installed,
                 receipt(addons=napi), 26),
                ("an N-API that only the installed one has", NODE, {24: later}, receipt(addons=({"napi": 11},)), 24)):
            with self.subTest(why):
                self.assertEqual(p.major(choose_node(nodes, r, there)), major)
        raised = dict(EMBEDDING, module_version=138, dylib="lib/libnode.138.dylib", install_name="@rpath/libnode.138.dylib")
        for why, nodes, there, r, says in (
                ("none installed", NODE, {}, receipt(), "node24 24.24.0-mavericks.15 or later"),
                ("too old", NODE, {24: None}, receipt(), "node24 24.24.0-mavericks.15 or later"),
                ("a file that lacks a fact", NODE, {24: {n: v for n, v in EMBEDDING.items() if n != "napi_version"}}, receipt(), "napi_version"),
                ("the new major alone, and an addon on the old C++ runtime", BOTH, {26: EMBEDDING26},
                 receipt(addons=({"napi": 8, "cxx_runtime": EMBEDDING["cxx_runtime"]},)), "0.node needs the C\\+\\+ runtime libcxx22"),
                ("the ABI raised, addon or none", NODE, {24: raised}, receipt(addons=()), "138"),
                ("the new major alone, strict", BOTH, {26: EMBEDDING26}, receipt(mode="strict", addons=napi), "node24"),
                ("the new major alone, and an addon of the old", BOTH, {26: EMBEDDING26}, receipt(addons=both), "1.node"),
                ("a content without the old one, strict", [NODE26], installed, receipt(mode="strict", addons=napi), "24"),
                ("an N-API that it lacks", NODE, {24: EMBEDDING}, receipt(addons=({"napi": 11},)), "0.node")):
            with self.subTest(why), self.assertRaisesRegex(s.Refused, "^chosen: .*" + says):
                choose_node(nodes, r, there)


def entry(name_, **more):
    return dict({"name": name_, "world": "main", "parameters": [{"name": "window", "types": ["object"]}], "returns": ["undefined"],
                 "implements": ["api:BrowserWindow#setVibrancy"], "meaning": "x", "tests": ["recaulk:tests/x.js#%s" % name_]}, **more)


ENTRIES = [entry("open-guest", world="page", implements=["api:WebviewTag#loadURL@renderer"], returns=["promise"]), entry("set-vibrancy")]


def vocabulary(*entries, content=0):
    return {"content": content, "entries": list(entries), "interface": 1}


def read(x, files=None):
    return p.read_vocabulary(c.canonical(x), p.Content(files or p.CONTENT.files))


def content(entries=ENTRIES, files=None):
    return p.Content(files or p.CONTENT.files, vocabulary=vocabulary(*entries))


def of(number):
    """The committed content, as if it were C = NUMBER."""
    files = copy.deepcopy(p.CONTENT.files)
    [files[n].update(content=number) for n in c.FILES if n != "defaults-table.json"]
    return files


LATER = of(1)
INVENTORY = c.Inventory(p.CONTENT.files["inventory.json"], p.CONTENT.files["aliases.json"])


def measured(use, contexts, outcome, start, end):
    """The findings of the sample's receipt for USE at START to END of its main.js, as grammar.md "Findings" gives them. OUTCOME
    is of one that names its entry; any other is unresolved."""
    return [{"id": f["id"], "outcome": outcome if f["resolved"] else "unresolved", "status": "unverified", "content": 0, "note": None,
             "places": [{"path": RES + "app.asar/main.js", "start": start, "end": end}]} for f in INVENTORY.findings(use, t.VERSION, contexts)]


USE = (300, 320)


def edited(name="set-vibrancy", world="main", ident="api:BrowserWindow#setVibrancy", use=USE):
    """The sample with one edit: the use of IDENT at USE in its main.js, which calls NAME."""
    r = copy.deepcopy(t.SAMPLE)
    path = RES + "app.asar/main.js"
    site = {"path": path, "start": use[0], "end": use[1]}
    r["adaptations"] = [{"path": path, "original": {"start": use[0], "end": use[1]}, "output": {"start": use[0], "end": use[1] + 60},
                         "entry": name, "world": world, "precondition": "x", "postcondition": "x"}]
    r["findings"].append({"id": ident, "outcome": "will-adapt", "status": "unverified", "content": 0, "places": [site], "note": None})
    r["findings"].sort(key=c.canonical)
    [f.update(state="adapted") for f in r["files"]["outputs"] if f["path"] == path]
    return r


class Vocabulary(unittest.TestCase):
    def test_the_product_has_none(self):
        # spec: interfaces design, seam 7 -- it starts empty. The bytes are those that Drydock proposed
        with open(os.path.join(c.C0, "vocabulary.json"), "rb") as f:
            data = f.read()
        self.assertEqual(data, b'{"content":0,"entries":[],"interface":1}')
        self.assertEqual(p.read_vocabulary(data)["entries"], [])
        self.assertEqual(p.CONTENT.known.sets["vocabulary"], set())

    def test_every_field(self):
        full = vocabulary(entry("set-vibrancy", withdrawn=1), entry("show"), content=1)
        read(full, LATER)
        shape = t.Shape()
        self.assertEqual(shape.reached(p.VOCABULARY, [full], p.CONTENT.known), set(p.VOCABULARY["types"]))
        shape.each_field_refuses(p.VOCABULARY, full, p.CONTENT.known)

    def test_each_rule_refuses(self):
        one = {"name": "a", "types": ["string"]}
        cases = {
            "file": [vocabulary(content=1), dict(vocabulary(), content=1, entries=ENTRIES[1:])],
            "interface": [dict(vocabulary(), interface=2)],
            "shape": [vocabulary(*ENTRIES[::-1]), vocabulary(ENTRIES[0], ENTRIES[0])] + [vocabulary(entry("a", **x)) for x in (
                {"name": "2fa"}, {"name": "A"}, {"name": "a_b"}, {"name": "a--b"}, {"name": "__proto__"}, {"world": "preload-isolated"}, {"world": "renderer"},
                {"parameters": [dict(one, types=[])]}, {"parameters": [dict(one, types=["string", "null"])]}, {"parameters": [dict(one, types=["symbol"])]},
                {"parameters": [dict(one, name="a b")]}, {"parameters": [dict(one, name="p%d" % n) for n in range(17)]}, {"returns": []},
                {"returns": "string"}, {"implements": []}, {"implements": ["api:nothing"]}, {"tests": []}, {"tests": ["drydock:tests/x.js#a"]}, {"meaning": ""},
                {"withdrawn": 0}, {"withdrawn": None}, {"withdrawn": True}, {"withdrawn": "1"},
                {"implements": ["api:BrowserWindow#setVibrancy", "api:BrowserWindow#close"]})],
            "entries": [vocabulary(entry("a", **x)) for x in (
                {"world": "page"}, {"world": "preload"}, {"implements": ["api:WebviewTag#loadURL@renderer"]},
                {"implements": ["api:ipcRenderer#invoke@service-worker"] if "api:ipcRenderer#invoke@service-worker" in
                 p.CONTENT.known.sets["inventory-id"] else ["api:ipcRenderer.invoke@service-worker"], "world": "preload"},
                {"parameters": [one, one]}, {"tests": ["recaulk:tests/../x.js#a"]}, {"withdrawn": 1})],
            "worlds": [vocabulary(ENTRIES[0]), vocabulary(*ENTRIES),
                       vocabulary(entry("a", world="preload", implements=["api:webFrame@preload"]))],
        }
        for rule, files in cases.items():
            for n, x in enumerate(files):
                with self.subTest(rule=rule, case=n), self.assertRaisesRegex(s.Refused, "^%s: " % rule):
                    read(x)
        self.assertEqual(set(cases), {r["id"] for r in p.VOCABULARY["rules"] if r["when"] == "reading"})
        for bad in (b"", b"{}", b'{"content": 0,"entries":[],"interface":1}', b'{"content":0,"entries":[],"interface":1}\n'):
            with self.subTest(bad), self.assertRaises(s.Refused):
                p.read_vocabulary(bad)

    def test_each_context_fits_its_world(self):
        for world, ident, fits in (("main", "api:app", True), ("main", "api:shell.openExternal@main", True), ("preload", "api:webFrame@preload", True),
                                   ("page", "api:webFrame@renderer", True), ("preload", "api:webFrame@renderer", False),
                                   ("page", "api:webFrame@preload", False), ("main", "api:parentPort", False), ("main", "cap:window-open", True),
                                   ("page", "cap:window-open", True), ("page", "cap:sync-require@preload", False), ("main", "api:process@node", False),
                                   ("main", "api:process@worker", False)):
            with self.subTest(world, ident=ident):
                self.assertEqual(p.fits(ident, world, p.CONTENT), fits)

    def test_a_later_content(self):
        old = vocabulary(*ENTRIES)
        more = vocabulary(entry("a"), *ENTRIES, content=1)
        for new in (old, more, vocabulary(ENTRIES[0], entry("set-vibrancy", tests=["recaulk:tests/y.js#b"]), content=1)):
            p.check_next_vocabulary(old, new)
        for change in ({"world": "preload"}, {"parameters": []}, {"returns": ["boolean", "undefined"]}, {"meaning": "y"},
                       {"implements": ["api:BrowserWindow", "api:BrowserWindow#setVibrancy"]},
                       {"parameters": [{"name": "window", "types": ["null", "object"]}]}):
            with self.subTest(change), self.assertRaisesRegex(s.Refused, "^kept: .*set-vibrancy"):
                p.check_next_vocabulary(old, vocabulary(ENTRIES[0], entry("set-vibrancy", **change), content=1))
        with self.assertRaisesRegex(s.Refused, "^kept: .*set-vibrancy"):
            p.check_next_vocabulary(old, vocabulary(ENTRIES[0], content=1))

    def test_an_entry_that_is_withdrawn(self):
        good, gone = entry("set-vibrancy"), entry("set-vibrancy", withdrawn=2)
        for old, new in ((vocabulary(good), vocabulary(gone, content=2)), (vocabulary(good, content=1), vocabulary(gone, content=2)),
                         (vocabulary(good), vocabulary(gone, content=5)), (vocabulary(gone, content=2), vocabulary(gone, content=3)),
                         (vocabulary(), vocabulary(gone, content=3))):
            p.check_next_vocabulary(old, new)
        for old, new in ((vocabulary(gone, content=2), vocabulary(good, content=3)),
                         (vocabulary(gone, content=2), vocabulary(entry("set-vibrancy", withdrawn=3), content=3)),
                         (vocabulary(good, content=2), vocabulary(gone, content=3)),
                         (vocabulary(good, content=3), vocabulary(gone, content=4)),
                         (vocabulary(good), vocabulary(entry("set-vibrancy", withdrawn=2, meaning="y"), content=2))):
            with self.subTest(old=old["content"], new=new), self.assertRaisesRegex(s.Refused, "^kept: .*set-vibrancy"):
                p.check_next_vocabulary(old, new)
        for number, fine in ((1, False), (2, True), (3, True)):
            with self.subTest(number):
                if fine:
                    read(vocabulary(gone, content=number), of(number))
                else:
                    with self.assertRaisesRegex(s.Refused, "^entries: .*set-vibrancy"):
                        read(vocabulary(gone, content=number), of(number))

    def test_a_receipt_that_names_a_withdrawn_entry(self):
        gone = [ENTRIES[0], entry("set-vibrancy", withdrawn=2)]
        for number, mode, names in ((1, "strict", None), (1, "no-strict", ["set-vibrancy"])):
            r = edited()
            r.update(content=number, mode=mode)
            for f in r["findings"]:
                # the API's status says nothing of the entry: it was the worst when the app was converted, and still is
                f.update(content=number, note="x", **({"status": "unavailable"} if f["outcome"] == "will-adapt" else {}))
            r["findings"].sort(key=c.canonical)
            for now in (2, 3):
                k = content(gone, of(now))
                self.takes(r, k)
                with self.subTest(number=number, mode=mode, now=now):
                    if names is None:
                        with self.assertRaisesRegex(s.Refused, "^withdrawn: .*set-vibrancy"):
                            p.check_withdrawn(r, k)
                    else:
                        self.assertEqual(p.check_withdrawn(r, k), names)
            self.assertEqual(p.check_withdrawn(r, content()), [])
            # conversion never writes one, so a receipt of that content or a later one is refused whole, in either mode
            for number_ in (2, 3):
                r.update(content=number_)
                [f.update(content=number_) for f in r["findings"]]
                self.refused("vocabulary", r, content(gone, of(3)))
        r = edited()
        r["mode"] = "strict"
        self.assertEqual(p.check_withdrawn(r, content([entry("a", withdrawn=1), entry("set-vibrancy")], LATER)), [])

    def test_the_line_of_a_withdrawn_entry(self):
        good = {"kind": "adaptation-withdrawn", "entry": "set-vibrancy", "refused": False}
        k = content()
        for e in (good, dict(good, refused=True)):
            p.read_line(c.canonical(t.line(e)) + b"\n", k)
        for change in ({"entry": "unheard-of"}, {"entry": None}, {"refused": None}, {"count": 1}):
            with self.subTest(change), self.assertRaisesRegex(s.Refused, "^shape: "):
                p.read_line(c.canonical(t.line(dict(good, **change))) + b"\n", k)
        # a report with an older content than the runtime's keeps the line, and says that the name is unknown to it
        unknown = set()
        newer = c.canonical(dict(t.line(dict(good, entry="new-one")), runtime={"build": "20261225.1", "interface": 1, "content": 1}))
        p.read_line(newer + b"\n", k, unknown=unknown)
        self.assertEqual(unknown, {"new-one"})

    def takes(self, r, k=None):
        return p.read_receipt(*t.packed(r), k or content())

    def test_a_receipt_with_an_edit(self):
        self.takes(edited())
        in_page = edited("open-guest", "page", "api:WebviewTag#loadURL@renderer", (600, 620))
        self.takes(in_page)
        # beside another use, around one, and inside one: one end may be the same
        for ident, start, end in (("api:parentPort", 290, 300), ("api:parentPort", 320, 330), ("api:app", 305, 310), ("api:app", 290, 330),
                                  ("api:app", 300, 310), ("api:app", 310, 320), ("api:app", 290, 320), ("api:app", 300, 330)):
            r = edited()
            r["findings"].append({"id": ident, "outcome": "unsupported", "status": "unverified", "content": 0, "note": None,
                                  "places": [{"path": RES + "app.asar/main.js", "start": start, "end": end}]})
            r["findings"].sort(key=c.canonical)
            self.takes(r)

    def refused(self, rule, r, k=None):
        r["findings"].sort(key=c.canonical)
        r["adaptations"].sort(key=c.canonical)
        with self.assertRaisesRegex(s.Refused, "^%s: " % rule):
            self.takes(r, k)

    def test_a_use_that_its_own_code_does_not_have(self):
        # spec: grammar.md "Findings", rule 2 -- in a file that runs in main alone, these name an id of another context
        for use, ident in (({"owner": "ipcRenderer", "member": ".send"}, "api:ipcRenderer@preload"),
                           ({"owner": "parentPort", "member": ".postMessage"}, "api:parentPort"),
                           ({"owner": "parentPort", "event": "message"}, "api:parentPort"),
                           ({"owner": "webFrame", "member": None}, "api:webFrame@preload")):
            for start, end in ((290, 330), (305, 310)):
                more = measured(use, ["main"], "unsupported", start, end)
                self.assertEqual([(f["id"], f["outcome"]) for f in more], [(ident, "unresolved")])
                r = edited()
                r["findings"] = sorted(r["findings"] + more, key=c.canonical)
                with self.subTest(ident, start=start):
                    self.takes(r)
                for change in ({"outcome": "unsupported"}, {"outcome": "supported", "status": "full"}):
                    r = edited()
                    r["findings"] += [dict(f, **change) for f in more]
                    with self.subTest(ident, start=start, change=change):
                        self.refused("vocabulary", r)
        # what names a member, or how a preload loads its modules, is of code that runs there
        for ident in ("api:parentPort.postMessage", "event:parentPort.message", "api:ipcRenderer.send@preload", "cap:sync-require@preload"):
            for start, end in ((290, 330), (305, 310)):
                r = edited()
                r["findings"].append({"id": ident, "outcome": "unresolved", "status": "unverified", "content": 0, "note": "x",
                                      "places": [{"path": RES + "app.asar/main.js", "start": start, "end": end}]})
                with self.subTest(ident, start=start):
                    self.refused("vocabulary", r)

    def test_an_edit_in_a_file_that_runs_elsewhere_too(self):
        # what the uses around it say can't show this, but what is said of the edited use itself does
        use = {"owner": "BrowserWindow", "member": "#setVibrancy"}
        for more in ("utility", "preload", "renderer", "service-worker", "node", "worker"):
            for contexts in (["main", more], [more]):
                r = edited()
                r["findings"] = [f for f in r["findings"] if f["outcome"] != "will-adapt"] + measured(use, contexts, "will-adapt", *USE)
                r["findings"] += measured({"owner": "parentPort", "member": ".on"}, ["main"], "unsupported", 305, 310)
                with self.subTest(contexts):
                    self.refused("vocabulary", r)

    def test_what_only_the_rule_edits_stops(self):
        # an owner alone, and a cap: with no context, are the same id in each world, so a finding of another one can't show
        for ident in ("api:BrowserWindow", "cap:window-open"):
            r = edited(ident=ident)
            r["findings"] += measured({"owner": "ipcRenderer", "member": ".send"}, ["main"], "unsupported", 305, 310)
            r["findings"].sort(key=c.canonical)
            self.takes(r, content([entry("set-vibrancy", implements=[ident])]))
        says = [x for x in p.RECEIPT["rules"] if x["id"] == "vocabulary"][0]["says"]
        self.assertIn("implements an owner alone, or a cap: with no context", says)

    def test_every_use_shows_each_context_of_its_file(self):
        count = 0
        for i in p.CONTENT.files["inventory.json"]["entries"]:
            x = c.parse_id(i["id"])
            if x.kind == "cap" or not x.name or not c.in_ranges(i["electron"], t.VERSION) or not p.fits(i["id"], "main", p.CONTENT):
                continue
            use = {"owner": x.owner, "event": x.name} if x.kind == "event" else {"owner": x.owner, "member": x.sep + x.name}
            self.assertEqual(INVENTORY.findings(use, t.VERSION, ["main"]), [{"id": i["id"], "resolved": True}])
            for other in set(c.CONTEXTS) - {"main"}:
                self.assertNotIn(i["id"], [f["id"] for f in INVENTORY.findings(use, t.VERSION, [other])])
            count += 1
        self.assertGreater(count, 1000)

    def test_each_step_is_on_the_whole_range(self):
        # spec: grammar.md "One surface, one spelling" -- app.dock.setIcon(...) uses both
        steps = ["api:Dock#setIcon", "api:app.dock"]
        k = content([entry("set-dock-icon", implements=steps)])

        def dock(start, end):
            r = edited("set-dock-icon", ident=steps[0])
            r["findings"].append(dict([f for f in r["findings"] if f["outcome"] == "will-adapt"][0], id=steps[1],
                                      places=[{"path": RES + "app.asar/main.js", "start": start, "end": end}]))
            r["findings"].sort(key=c.canonical)
            return r
        self.takes(dock(*USE), k)
        self.refused("vocabulary", dock(300, 308), k)
        self.refused("vocabulary", dock(*USE), content([entry("set-dock-icon", implements=steps[:1])]))
        for rule in ("vocabulary", "edits"):
            self.assertIn("step", [x for x in p.RECEIPT["rules"] if x["id"] == rule][0]["says"])

    def test_a_status_that_got_worse(self):
        def now(ident, status):
            files = of(1)
            for e in files["inventory.json"]["entries"]:
                if e["id"] == "api:app.quit":
                    e["status"] = "full"
                if e["id"] == ident:
                    e.update({"electron": [["4.0.0", "5.0.0"]]} if status is None else {"status": status})
            return files
        r = edited()
        r["mode"] = "strict"
        r["findings"].append({"id": "api:app.quit", "outcome": "supported", "status": "full", "content": 0, "note": None,
                              "places": [{"path": RES + "app.asar/main.js", "start": 700, "end": 710}]})
        r["findings"].append({"candidates": ["api:BrowserWindow#close", "api:BrowserWindow#setVibrancy"], "content": 0, "member": None,
                              "outcome": "unresolved", "note": "x", "places": [{"path": RES + "app.asar/main.js", "start": 800, "end": 810}]})
        r["findings"].sort(key=c.canonical)
        for f in r["findings"]:
            f["note"] = "x"
        self.takes(r)
        for status in ("full", "partial", "unverified", "unavailable", None):
            # the app calls the entry, and not the API
            self.assertEqual(p.check_statuses(r, content(files=now("api:BrowserWindow#setVibrancy", status))), [])
            k = content(files=now("api:app.quit", status))
            if status == "full":
                self.assertEqual(p.check_statuses(r, k), [])
                continue
            with self.subTest(status), self.assertRaisesRegex(s.Refused, "^statuses: .*api:app.quit"):
                p.check_statuses(r, k)
            self.assertEqual(p.check_statuses(dict(r, mode="no-strict"), k), [("api:app.quit", "full", status)])
        # the same API, used elsewhere without the edit, still counts
        plain = copy.deepcopy(r)
        plain["findings"].append({"id": "api:BrowserWindow#setVibrancy", "outcome": "unresolved", "status": "unverified", "content": 0,
                                  "note": "x", "places": [{"path": RES + "app.asar/main.js", "start": 900, "end": 910}]})
        plain["findings"].sort(key=c.canonical)
        self.takes(plain)
        # spec: interfaces design, line 260 -- a status that the receipt relied on. A strict app doesn't need what is unsupported
        spare = copy.deepcopy(plain)
        [f.update(outcome="unsupported") for f in spare["findings"] if f["outcome"] == "unresolved" and "id" in f]
        spare["findings"].sort(key=c.canonical)
        self.takes(spare)
        for mode in ("strict", "no-strict"):
            self.assertEqual(p.check_statuses(dict(spare, mode=mode), content(files=now("api:BrowserWindow#setVibrancy", "unavailable"))), [])
        with self.assertRaisesRegex(s.Refused, "^statuses: .*setVibrancy"):
            p.check_statuses(plain, content(files=now("api:BrowserWindow#setVibrancy", "unavailable")))
        # and the entry itself is judged by its own mark, whatever the API's status does
        gone = p.Content(now("api:BrowserWindow#setVibrancy", "unavailable"), vocabulary=vocabulary(entry("set-vibrancy", withdrawn=1), content=1))
        self.assertEqual(p.check_statuses(r, gone), [])
        with self.assertRaisesRegex(s.Refused, "^withdrawn: .*set-vibrancy"):
            p.check_withdrawn(r, gone)

    def test_what_a_withdrawn_entry_asks_for(self):
        r = edited()
        r["mode"] = "strict"
        for number in (1, 3):
            with self.subTest(number), self.assertRaisesRegex(s.Refused, "content is C = %d or later" % number):
                p.check_withdrawn(r, content([entry("set-vibrancy", withdrawn=number)], of(4)))
        # platform: made up -- two entries, withdrawn at different times, need the later
        r["adaptations"].append(dict(r["adaptations"][0], entry="show"))
        with self.assertRaisesRegex(s.Refused, "set-vibrancy, show.*content is C = 3 or later"):
            p.check_withdrawn(r, content([entry("set-vibrancy", withdrawn=1), entry("show", withdrawn=3)], of(4)))

    def test_a_receipt_with_a_bad_edit(self):
        def adapted(r):
            return [f for f in r["findings"] if f["outcome"] == "will-adapt"][0]
        self.refused("shape", edited(), p.CONTENT)
        self.refused("shape", edited("unheard-of"))
        self.refused("vocabulary", edited(world="preload"))
        self.refused("vocabulary", edited("open-guest", "page"))
        self.refused("vocabulary", edited(ident="api:BrowserWindow#close"))
        for change in (lambda r: r["findings"].remove(adapted(r)), lambda r: adapted(r).update(outcome="unsupported"),
                       lambda r: r["adaptations"].clear() or [f.update(state="copied") for f in r["files"]["outputs"] if f["state"] == "adapted"],
                       lambda r: adapted(r).update(places=[]),
                       lambda r: adapted(r)["places"][0].update(end=319), lambda r: adapted(r)["places"][0].update(path=RES + "app.asar/preload.js"),
                       lambda r: adapted(r)["places"].append(dict(adapted(r)["places"][0], start=400, end=410)),
                       lambda r: r["adaptations"][0]["output"].update(end=300),
                       lambda r: r["adaptations"][0]["original"].update(end=300),
                       # something else is said of what the edit replaces
                       lambda r: r["findings"].append(dict(adapted(r), outcome="unsupported")),
                       lambda r: r["findings"].append(dict(adapted(r), outcome="supported", status="full")),
                       lambda r: r["findings"].append(dict(adapted(r), id="api:BrowserWindow#close", outcome="unsupported")),
                       lambda r: r["findings"].append(dict(adapted(r), id="api:BrowserWindow#close")),
                       lambda r: r["findings"].append({"candidates": ["api:BrowserWindow#close", "api:BrowserWindow#setVibrancy"], "content": 0,
                                                       "member": None, "outcome": "unresolved", "places": adapted(r)["places"], "note": None}),
                       # a use that crosses an edge of the edit
                       lambda r: r["findings"].append(dict(adapted(r), id="api:app", outcome="unsupported",
                                                           places=[dict(adapted(r)["places"][0], start=310, end=330)])),
                       lambda r: r["findings"].append(dict(adapted(r), id="api:app", outcome="unsupported",
                                                           places=[dict(adapted(r)["places"][0], start=290, end=310)])),
                       # a use inside that needs an edit of its own
                       lambda r: r["findings"].append(dict(adapted(r), places=[dict(adapted(r)["places"][0], start=305, end=310)])),
                       # the same bytes run in a utility process as well, where there is no entry
                       lambda r: r["findings"].append(dict(adapted(r), id="api:parentPort", outcome="unsupported")),
                       lambda r: r["findings"].append(dict(adapted(r), id="api:parentPort", outcome="unsupported",
                                                           places=[dict(adapted(r)["places"][0], start=319, end=400)])),
                       lambda r: r["findings"].append(dict(adapted(r), id="api:parentPort", outcome="unsupported",
                                                           places=[dict(adapted(r)["places"][0], start=290, end=330)])),
                       lambda r: r["findings"].append({"candidates": ["api:net.fetch@main", "api:net.fetch@utility"], "content": 0,
                                                       "member": "fetch", "outcome": "unresolved", "places": adapted(r)["places"],
                                                       "note": None}),
                       lambda r: r["findings"].append({"candidates": ["api:net.fetch@main", "api:net.fetch@utility"], "content": 0,
                                                       "member": "fetch", "outcome": "unresolved", "note": None,
                                                       "places": [dict(adapted(r)["places"][0], start=305, end=310)]}),
                       lambda r: r["findings"].append({"candidates": ["api:ipcRenderer.send@preload", "api:ipcRenderer.send@renderer"], "content": 0,
                                                       "member": "send", "outcome": "unresolved", "places": adapted(r)["places"],
                                                       "note": None})):
            r = edited()
            change(r)
            with self.subTest(r["findings"]):
                self.refused("vocabulary", r)


class Written(unittest.TestCase):
    def test_the_identifiers_that_the_loader_takes(self):
        # spec: EHIsBundleId and its test in electron/tests/loader/run.py at 93f30dc
        for bad in (None, "", ".", "..", "a/b", "../a", "a..b", ".a", "a.", "a b", "\u00e9", "caf\u00e9.x", "a" * 256):
            r = copy.deepcopy(t.SAMPLE)
            r["input"]["bundle"]["identifier"] = bad
            with self.subTest(bad), self.assertRaisesRegex(s.Refused, "^shape: "):
                p.read_receipt(*t.packed(r))
        for good in ("a_b.C-9", "a", "-", "a" * 255):
            r = copy.deepcopy(t.SAMPLE)
            r["input"]["bundle"]["identifier"] = good
            p.read_receipt(*t.packed(r))
        rule = [x for x in p.RECEIPT["rules"] if x["id"] == "written"][0]
        for word in ("CFBundleIdentifier of the type bundle-id", "makes up none for it, unless a later decision of the maintainer says so", "amendment 14"):
            self.assertIn(word, rule["says"])
        self.assertEqual(rule["wrong"], "Conversion refuses, and says why.")

    def test_what_is_no_switch(self):
        says = [x for x in p.OBSERVATION["rules"] if x["id"] == "switches"][0]["says"]
        for word in ("-psn_", "-NS", "-Apple", "--", "judged by itself"):
            self.assertIn(word, says)
        # else -NSFoo --proxy-server=x would hide a switch that protects
        self.assertNotIn("value", says)

    def test_the_duties_of_conversion(self):
        rule = [x for x in p.RECEIPT["rules"] if x["id"] == "edits"][0]
        self.assertEqual((rule["by"], rule["when"]), (["drydock"], "writing"))
        for word in ("utility process", "worker", "a?.b(c)", "spread", "assignment", "globalThis", "string", "comment", "withdrawn", "unchanged"):
            self.assertIn(word, rule["says"])


if __name__ == "__main__":
    unittest.main()
