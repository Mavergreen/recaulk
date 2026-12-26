# platform: host-agnostic -- python3 and its standard library, and grep
# spec: electron/runtime-support/provisional/receipt-schema.json, observation-schema.json, requirements.json -- PROVISIONAL:
#       what is proposed to Drydock agrees with the frozen content, and each rule and field can refuse
import copy
import hashlib
import json
import os
import re
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ELECTRON = os.path.normpath(os.path.join(HERE, "..", ".."))
sys.path[:0] = [os.path.join(ELECTRON, "runtime-support", "provisional"), os.path.join(ELECTRON, "tests", "content")]
import provisional as p  # noqa: E402
import schemalib as s  # noqa: E402
import variant  # noqa: E402

c, d = p.c, p.d
SAMPLE = p.load("sample-receipt.json")
VERSION = SAMPLE["input"]["electron"]["version"]
RES = "Contents/Resources/"
SHA = "ab" * 32


def packed(receipt):
    data = c.canonical(receipt)
    return data, (hashlib.sha256(data).hexdigest() + "\n").encode()


def later(change):
    """A later C, validated whole."""
    return p.Content(variant.validated(change))


def enforced(new):
    """The committed classes, each with fixtures for every kind that it covers."""
    for x in new["classes.json"]["classes"]:
        for side in ("negative", "positive"):
            x["fixtures"][side] = ["recaulk:tests/x.js#%s-%s" % (k, side) for k in sorted(x["creations"])]


def whole():
    """The sample, and one of everything that no receipt can hold under C = 0, so every type is reached."""
    r = copy.deepcopy(SAMPLE)
    site = {"path": RES + "app.asar/index.html", "start": 10, "end": 90}
    guest = copy.deepcopy([x for x in r["configurations"]["creations"] if x["kind"] == "browser-window"][0])
    names = d.guest_attributes(p.CONTENT.table, VERSION)
    guest.update(kind="webview", source=site, attributes={n: {"provenance": "enforced", "value": None} for n in names})
    guest["attributes"]["partition"] = {"provenance": "explicit", "value": ["a", None][::-1]}
    guest["attributes"]["partition"]["value"].sort(key=lambda v: c.canonical(v))
    guest["attributes"]["plugins"] = {"provenance": "explicit", "value": True}
    r["configurations"]["creations"].append(guest)
    r["configurations"]["creations"].sort(key=c.canonical)
    r["configurations"]["app"]["switches"] = {"provenance": "enforced", "value": ["lang=en"]}
    r["configurations"]["app"]["scheme_privileges"]["value"] = ["secure+standard"]
    r["adaptations"] = [{"path": RES + "app.asar/main.js", "original": {"start": 0, "end": 4}, "output": {"start": 0, "end": 9},
                         "entry": "test-entry", "world": "main", "precondition": "x", "postcondition": "x"}]
    for f in r["files"]["outputs"]:
        if f["path"] == RES + "app.asar/main.js":
            f["state"] = "adapted"
    r["requirements"]["capabilities"] = ["test-capability"]
    r["exceptions"] = [{"id": "api:app", "inputs": [SHA], "reason": "x", "review": "x"}]
    return r


def with_vocabulary():
    """This content, if it had the vocabulary and the capability that whole() names."""
    k = p.Content(variant.BASE)
    k.known.sets.update(vocabulary={"test-entry"}, capability={"test-capability"})
    return k


def walk(value, where=()):
    yield where, value
    for n, v in value.items() if isinstance(value, dict) else enumerate(value) if isinstance(value, list) else ():
        yield from walk(v, where + (n,))


def at(value, where):
    for n in where:
        value = value[n]
    return value


class Files(unittest.TestCase):
    def test_nothing_joins_the_frozen_content(self):
        self.assertEqual(sorted(os.listdir(c.C0)), sorted(c.FILES))
        frozen = {"interface": 1, "content": 0}
        self.assertEqual({k: p.CONTENT.files["content.json"][k] for k in frozen}, frozen)

    def test_each_file_says_that_it_is_provisional(self):
        for n in ("requirements.json", "requirements-schema.json", "receipt-schema.json", "observation-schema.json"):
            self.assertEqual(p.load(n)["status"], "provisional", n)

    def test_the_floor_is_a_webkit_that_a_guest_run_measured(self):
        x = p.read_requirements(p.load("requirements.json"))
        with open(os.path.join(ELECTRON, "content", "webkit-order.json")) as f:
            order = json.load(f)
        evidence = {v["version"]: v["evidence"] for v in order["versions"]}
        self.assertRegex(evidence[x["webkit"]["floor"]], "^Recaulk run [0-9]+")
        self.assertEqual(SAMPLE["requirements"]["webkit"], x["webkit"]["floor"], "the sample has another floor")
        own = p.RECEIPT["types"]["webkit-version"]
        for text in [v["version"] for v in order["versions"]] + [u["version"] for u in order["unknown"]] + ["9625.2.8junk"]:
            self.assertEqual(bool(re.fullmatch(own["pattern"], text)), bool(re.search(order["order"]["form"], text)), text)
        self.assertEqual(p.REQUIREMENTS["types"]["webkit-version"], own)

    def test_the_product_presents_nothing_yet(self):
        # spec: 2026-12-25 review of task 4B, Important 2 -- only the test build of guest run C has a list with something in it
        self.assertEqual(p.load("requirements.json")["presentations"], [], "a shipped runtime would accept converted apps")

    def test_patterns_mean_the_same_to_the_c_library(self):
        # platform: POSIX regcomp and Python's re are different languages; grep -E uses the first
        for schema, document in ((p.RECEIPT, whole()), (p.OBSERVATION, None), (p.REQUIREMENTS, presenting((VERSION, "1.2")))):
            strings = {v for _, v in walk(document) if isinstance(v, str)} | {
                "", "a", "A-b", "1.2", "01.2", "a..b", "a=b", "=", "x=off", "a+b", "built-in", "9625.2.8", "9625.02", "1.2.3-mavericks.4",
                "1.2.3-beta.1", "2026-12-25T23:59:60Z", "2026-13-25T00:00:00Z", SHA, SHA + "0", "default(1)", "\u00e9", "a/b", "/a"}
            strings = sorted(v for v in strings if "\n" not in v)
            for name, t in schema["types"].items():
                if "pattern" not in t:
                    continue
                got = subprocess.run(["grep", "-n", "-x", "-E", "-e", t["pattern"]], env=dict(os.environ, LC_ALL="C"),
                                     input="\n".join(strings).encode() + b"\n", stdout=subprocess.PIPE).stdout
                theirs = {int(line.split(b":")[0]) - 1 for line in got.splitlines()}
                ours = {i for i, v in enumerate(strings) if re.fullmatch(t["pattern"].encode(), v.encode())}
                self.assertEqual(ours, theirs, "%s: %s" % (name, t["pattern"]))


def presenting(*pairs):
    """The requirements of a test build that presents these (Electron, Chrome) versions."""
    items = [{"electron": e, "chrome": v, "reason": "the original's own", "test": "recaulk:tests/x.js#versions"} for e, v in pairs]
    return dict(p.load("requirements.json"), presentations=sorted(items, key=c.canonical))


class Requirements(unittest.TestCase):
    CHROME = SAMPLE["environment"]["process.versions.chrome"]
    REAL = {"process.versions.node": "24.24.0", "os.release": "13.4.0", "process.getSystemVersion": "10.9.5"}

    def test_every_field(self):
        x = presenting((VERSION, self.CHROME), (VERSION, "1.2.3.4"))
        p.read_requirements(x)
        shape = Shape()
        self.assertEqual(shape.reached(p.REQUIREMENTS, [x], p.CONTENT.known), set(p.REQUIREMENTS["types"]))
        shape.each_field_refuses(p.REQUIREMENTS, x, p.CONTENT.known)
        for change in ({"test": "somewhere"}, {"test": "drydock:tests/x.js#versions"}, {"reason": ""}, {"electron": "44"}, {"chrome": "x"}):
            bad = presenting((VERSION, self.CHROME))
            bad["presentations"][0].update(change)
            with self.subTest(change), self.assertRaises(s.Refused):
                p.read_requirements(bad)

    def test_what_is_presented(self):
        ours = presenting((VERSION, self.CHROME))
        p.check_presented(SAMPLE, ours, self.REAL)
        for requirements in (p.load("requirements.json"), presenting((VERSION, "1.2.3.4")), presenting(("28.3.3", self.CHROME))):
            with self.assertRaisesRegex(s.Refused, "^presented: "):
                p.check_presented(SAMPLE, requirements, self.REAL)
        for name in self.REAL:
            for real in ({n: v for n, v in self.REAL.items() if n != name}, dict(self.REAL, **{name: None})):
                with self.subTest(name, real=real), self.assertRaisesRegex(s.Refused, "^presented: "):
                    p.check_presented(SAMPLE, ours, real)
        for name, value, good in (("process.versions.node", "24", True), ("process.versions.node", "24.24.0", True),
                                  ("process.versions.node", "2", False), ("process.versions.node", "24.2", False),
                                  ("process.versions.node", "24.24.0.1", False), ("process.versions.node", "22", False),
                                  ("os.release", "12", False), ("process.getSystemVersion", "10.9.4", False)):
            r = copy.deepcopy(SAMPLE)
            r["environment"][name] = value
            with self.subTest(name, value=value):
                if good:
                    p.check_presented(r, ours, self.REAL)
                else:
                    with self.assertRaisesRegex(s.Refused, "^presented: "):
                        p.check_presented(r, ours, self.REAL)


class Frozen(unittest.TestCase):
    """spec: electron/content/grammar.md -- the lists it closes for I = 1 are written once more in the schema"""
    def fields(self, name):
        return p.RECEIPT["types"][name]["fields"]

    def test_records(self):
        typed = {"flag-record": "boolean", "fuses-record": "strings", "privileges-record": "strings", "switches-record": "strings",
                 "handler": "boolean"}
        for name, records in (("app-records", c.RECORDS["app"]), ("handler-records", c.RECORDS["handlers"])):
            self.assertEqual({n: typed[f["type"]] for n, f in self.fields(name).items()}, records)
            self.assertTrue(all(f["required"] for f in self.fields(name).values()))

    def test_words(self):
        types = p.RECEIPT["types"]
        self.assertEqual(sorted(types["creation"]["of"]), sorted(c.CREATIONS))
        self.assertEqual(types["status"]["of"], sorted(c.STATUSES))
        self.assertEqual(p.OBSERVATION["types"]["status"]["of"], sorted(c.STATUSES))
        words = set(types["attribute-word"]["of"]) | set(types["switches-word"]["of"]) | set(types["read-word"]["of"])
        self.assertEqual(sorted(words | {"default"}), sorted(c.PROVENANCE))

    def test_every_setting_that_a_receipt_must_hold_can_be_written(self):
        can = set(p.RECEIPT["types"]["setting-value"]["of"])
        classes = {x["name"]: x["class"] for x in p.CONTENT.files["preferences.json"]["preferences"]}
        for row in p.CONTENT.table["versions"]:
            for x in row["preferences"]:
                if classes[x["name"]] != "inert" and x["name"] != "session":
                    self.assertLessEqual(set(x["types"]), can, x["name"])


class Shape(unittest.TestCase):
    def reached(self, schema, documents, known):
        """The types that checking DOCUMENTS uses."""
        seen, was = set(), s.check

        def spy(schema_, value, known_, newer=False, name=None, where=""):
            seen.add(name or schema_["root"])
            return was(schema_, value, known_, newer, name, where)
        s.check = spy
        try:
            for x in documents:
                spy(schema, x, known)
        finally:
            s.check = was
        return seen

    def each_field_refuses(self, schema, document, known):
        s.check(schema, document, known)
        optional = {n for t in schema["types"].values() for n, f in t.get("fields", {}).items() if not f["required"]}
        tried = 0
        for where, value in walk(document):
            bad = copy.deepcopy(document)
            wrong = [("another type", lambda x, n: x.__setitem__(n, {"strange": 1.5}))]
            if where and isinstance(where[-1], str) and not {"values", "attributes"} & set(where[-2:-1]) and \
                    where[-1] not in optional:
                wrong.append(("missing", lambda x, n: x.__delitem__(n)))
            for what, spoil in wrong if where else ():
                bad = copy.deepcopy(document)
                spoil(at(bad, where[:-1]), where[-1])
                with self.assertRaises(s.Refused, msg="%s: %s" % (what, where)):
                    s.check(schema, bad, known)
                tried += 1
            if isinstance(value, dict):
                bad = copy.deepcopy(document)
                at(bad, where)["strange"] = 1
                with self.assertRaises(s.Refused, msg="unknown field in %s" % (where,)):
                    s.check(schema, bad, known)
                tried += 1
        return tried

    def test_every_field_of_the_receipt(self):
        known = with_vocabulary().known
        self.assertEqual(self.reached(p.RECEIPT, [whole()], known), set(p.RECEIPT["types"]), "a type that no test reaches")
        self.assertGreater(self.each_field_refuses(p.RECEIPT, whole(), known), 1000)

    def test_every_field_of_the_observation(self):
        lines = [line(e) for e in GOOD]
        self.assertEqual(self.reached(p.OBSERVATION, lines, p.CONTENT.known), set(p.OBSERVATION["types"]))
        for x in lines:
            self.each_field_refuses(p.OBSERVATION, x, p.CONTENT.known)

    def test_the_schemas_fit_the_limits(self):
        def depth(schema, name):
            t = schema["types"][name]
            inner = [f["type"] for f in t["fields"].values()] if t["type"] == "object" else list(t["of"].values()) if \
                t["type"] == "choice" else [t["then"], t["else"]] if t["type"] == "either" else \
                [t["items"]] if t["type"] == "array" else [t["values"]] if t["type"] == "map" else []
            return (t["type"] not in ("choice", "either")) + max([depth(schema, i) for i in inner] or [0])
        for x in (p.RECEIPT, p.OBSERVATION, p.REQUIREMENTS):
            self.assertLess(depth(x, x["root"]), x["limits"]["depth"])


class Receipt(unittest.TestCase):
    def refused(self, rule, receipt, content=None):
        with self.assertRaises(s.Refused) as e:
            p.read_receipt(*packed(receipt), content or p.CONTENT)
        self.assertTrue(str(e.exception).startswith(rule + ": "), "%s, not %s" % (e.exception, rule))

    def test_the_sample_is_accepted(self):
        with open(os.path.join(p.HERE, "sample-receipt.json"), "rb") as f:
            data = f.read()
        self.assertEqual(p.read_receipt(data, packed(SAMPLE)[1]), SAMPLE)
        p.read_receipt(*packed(whole()), with_vocabulary())

    def test_its_records_are_what_the_reference_takes(self):
        # spec: electron/content/defaultslib.py check_recorded -- the receipt's JSON becomes the reference's records with
        #       nothing added, and the reference accepts the sample's windows against them once a class is enforced
        content = later(enforced)
        app, records = p.records(SAMPLE)
        f = content.files
        given = {"browser-window": {"preload": "/A/app.asar/preload.js"}, "window-open": {}}
        creations = SAMPLE["configurations"]["creations"]
        self.assertEqual({x["kind"] for x in creations}, set(given))
        for x in creations:
            def judge(prefs):
                return d.check_recorded(
                    f["classes.json"], f["constraints.json"], f["preferences.json"], content.table, VERSION,
                    {"handlers": {n: False for n in c.RECORDS["handlers"]}, "kind": x["kind"], "preferences": prefs,
                     "unknown_keys": False}, app, records, lambda name: name[len("/A/"):])
            self.assertEqual(judge(given[x["kind"]]), x["class"])
            with self.assertRaises(c.ContentError):
                judge(dict(given[x["kind"]], plugins=True))

    def test_the_sample_records_every_name_that_is_compared(self):
        row = {x["name"]: x["types"] for x in d.version_row(p.CONTENT.table, VERSION)["preferences"]}
        compared = {x["name"] for x in p.CONTENT.files["preferences.json"]["preferences"] if x["class"] != "inert"} - {"session"}
        for x in SAMPLE["configurations"]["creations"]:
            self.assertEqual(set(x["values"]), compared & set(row))

    def test_a_list_is_never_taken_for_several_values(self):
        for name, value, rule in (("additionalArguments", ["--a", "--b"], "records"), ("additionalArguments", ["--a"], "shape"),
                                  ("defaultFontFamily", {"standard": "Times"}, "shape"), ("defaultFontSize", 16, "shape"),
                                  ("zoomFactor", None, "records"), ("zoomFactor", "1.5", "records"), ("offscreen", True, "records"),
                                  ("offscreen", {}, "shape")):
            r = copy.deepcopy(SAMPLE)
            r["configurations"]["creations"][0]["values"][name] = {"provenance": "explicit", "value": value}
            with self.subTest(name, value=value):
                self.refused(rule, r)
        r = copy.deepcopy(SAMPLE)
        r["configurations"]["creations"][0]["values"]["autoplayPolicy"] = {"provenance": "explicit", "value": ["a", "b"]}
        p.read_receipt(*packed(r))

    def test_a_finding_can_tell_of_a_preference_that_is_not_recorded(self):
        r = copy.deepcopy(SAMPLE)
        told = copy.deepcopy([f for f in r["findings"] if f.get("id") == "api:BrowserWindow"][0])
        for name in ("additionalArguments", "zoomFactor"):
            r["findings"].append(dict(told, note=name))
        r["findings"].sort(key=c.canonical)
        p.read_receipt(*packed(r))

    def test_a_frozen_name_that_is_inert_by_now_may_be_missing(self):
        files = copy.deepcopy(variant.BASE)
        for x in files["preferences.json"]["preferences"]:
            if x["name"] == "sandbox":
                x["class"] = "inert"
        r = copy.deepcopy(SAMPLE)
        r["configurations"]["creations"][0]["values"].pop("sandbox")
        self.refused("records", r)
        p.read_receipt(*packed(r), p.Content(files))

    def test_links_are_followed_as_a_disk_does(self):
        def linked(**links):
            r = copy.deepcopy(SAMPLE)
            r["files"]["outputs"] += [{"path": RES + "zz/" + n, "state": "linked", "target": t} for n, t in links.items()]
            r["files"]["outputs"].sort(key=lambda f: f["path"])
            return r
        for links in ({"d": "../../MacOS", "l": "d/Sample"}, {"l": "../../MacOS/../Info.plist"}, {"l": "../.."}, {"l": "gone/x"}):
            with self.subTest(links):
                p.read_receipt(*packed(linked(**links)))
        for links in ({"l": "../../../x"}, {"l": "../../.."}, {"d": "../app.asar/node_modules/pty", "l": "d/../../../../../x"},
                      {"d": "../../MacOS", "l": "d/../../etc"}, {"D": "../../MacOS", "l": "d/../../etc"},
                      {"\u00c9": "../../MacOS", "l": "e\u0301/../../etc"}, {"D": "../../MacOS", "d": "../app.asar"},
                      {"DRYDOCK": "gone", "drydock": "gone"}, {"a": "b", "b": "a"}, {"a": "a"}, {"a": "a/x"}):
            with self.subTest(links):
                self.refused("paths", linked(**links))

    def test_paths_that_a_mac_takes_as_one(self):
        for path in (RES + "app.asar/MAIN.js", RES + "app.asar/LINK/x", RES + "Drydock-Electron/Receipt.json"):
            r = copy.deepcopy(SAMPLE)
            r["files"]["outputs"].append({"path": path, "state": "copied", "sha256": SHA, "mode": "0644"})
            r["files"]["outputs"].sort(key=lambda f: f["path"])
            with self.subTest(path):
                self.refused("paths", r)

    def test_the_class_decides_nothing(self):
        r = copy.deepcopy(SAMPLE)
        r["configurations"]["creations"][0]["class"] = "A3-webview-embedder"
        self.assertEqual(p.records(r), p.records(SAMPLE))

    def test_unresolved_and_several_values_reach_the_reference(self):
        r = whole()
        x = r["configurations"]["creations"][0]
        x["values"]["partition"] = {"provenance": "unresolved", "value": None}
        x["values"]["sandbox"] = {"provenance": "explicit", "value": [False, True]}
        r["configurations"]["app"]["session_preloads"] = {"provenance": "unresolved", "value": None}
        app, records = p.records(r)
        self.assertIs(app["session_preloads"], d.UNRESOLVED)
        self.assertIn(d.ENFORCED, app["switches"])
        self.assertIs(records[0]["values"]["partition"]["value"], d.UNRESOLVED)
        self.assertEqual(records[0]["values"]["sandbox"]["value"], d.one_of(False, True))

    def test_each_rule_refuses(self):
        def change(f):
            def make():
                r = whole()
                f(r)
                return r
            return make

        def output(r, name):
            return [f for f in r["files"]["outputs"] if f["path"] == name][0]

        def site(r):
            return r["configurations"]["creations"][0]

        def guest(r):
            return [x for x in r["configurations"]["creations"] if x["kind"] == "webview"][0]
        addon = SAMPLE["requirements"]["node"][0]["path"]
        cases = {
            "interface": [lambda r: r.update(interface=2, more=1), lambda r: r.pop("interface"), lambda r: r.update(interface=True),
                          lambda r: r.update(interface="1")],
            "content": [lambda r: r.update(content=1), lambda r: r["findings"][0].update(content=1),
                        lambda r: (r.update(content=1), [f.update(content=1) for f in r["findings"]])],
            "shape": [lambda r: r.update(more=1), lambda r: r.pop("content"), lambda r: r.update(content=True), lambda r: r.pop("mode"), lambda r: r.update(mode="lax"),
                      lambda r: r["requirements"].update(webkit="9625"),
                      lambda r: r["requirements"].update(capabilities=["unheard-of"]),
                      lambda r: r["adaptations"][0].update(entry="unheard-of"),
                      lambda r: r["exceptions"][0].update(id="api:nothing"),
                      lambda r: site(r)["values"].update(session={"provenance": "explicit", "value": None}),
                      lambda r: r["files"]["outputs"].reverse()],
            "fuses": [lambda r: r["input"]["fuses"].pop(), lambda r: r["configurations"]["app"]["fuses"]["value"].pop(),
                      lambda r: (r["input"]["fuses"].pop(), r["configurations"]["app"]["fuses"]["value"].pop())],
            "environment": [lambda r: r["environment"].update({"process.versions.electron": "28.3.3"})],
            "provenance": [lambda r: site(r)["values"].update(sandbox={"provenance": "default(28.3.3)", "value": True}),
                           lambda r: site(r)["values"].update(sandbox={"provenance": "unresolved", "value": True}),
                           lambda r: site(r)["values"].update(sandbox={"provenance": "default(%s)" % VERSION, "value": [False, True]}),
                           lambda r: site(r)["handlers"].update(navigation={"provenance": "explicit", "value": None}),
                           lambda r: site(r)["handlers"].update(navigation={"provenance": "unresolved", "value": True}),
                           lambda r: r["configurations"]["app"].update(enable_sandbox={"provenance": "unresolved", "value": False}),
                           lambda r: guest(r)["attributes"].update(plugins={"provenance": "enforced", "value": True}),
                           lambda r: guest(r)["attributes"].update(plugins={"provenance": "explicit", "value": None})],
            "records": [lambda r: site(r)["values"].pop("sandbox"), lambda r: guest(r)["attributes"].pop("plugins"),
                        lambda r: guest(r)["attributes"].update(plugins={"provenance": "explicit", "value": "yes"}),
                        lambda r: guest(r)["attributes"].update(enableremotemodule={"provenance": "enforced", "value": None}),
                        lambda r: r["configurations"]["app"]["scheme_privileges"].update(value=["standard+secure"])],
            "paths": [lambda r: r["entry"].update(main="gone.js"), lambda r: r["input"]["bundle"].update(executable="Other"),
                      lambda r: r["files"]["outputs"].remove(output(r, addon)),
                      lambda r: r["requirements"].update(node=[]),
                      lambda r: r["files"]["load_before"][0].update(images=["Contents/none.dylib"]),
                      lambda r: output(r, RES + "app.asar/main.js").update(state="copied"),
                      lambda r: r["files"]["outputs"].insert(0, dict(output(r, addon), path=RES + "app.asar/link/x")),
                      lambda r: output(r, RES + "app.asar/link").update(target="../../../../x"),
                      lambda r: output(r, RES + "app.asar/link").update(target="../../.."),
                      lambda r: output(r, addon).update(path=p.RECEIPT_PATH)],
            "ranges": [lambda r: site(r)["source"].update(start=9, end=8), lambda r: site(r)["source"].update(start=9, end=9),
                       lambda r: r["adaptations"][0]["output"].update(start=9, end=8),
                       lambda r: (site(r)["source"].update(path=RES + "app.asar/main.js", start=3, end=9)),
                       lambda r: (site(r)["source"].update(path=RES + "app.asar/main.js", start=0, end=9),
                                  r["adaptations"][0]["original"].update(start=4, end=4))],
            "names": [lambda r: r["findings"][0].update(event="a", member="b"),
                      lambda r: [f for f in r["findings"] if "candidates" in f][0].pop("member")],
        }
        for rule, changes in cases.items():
            for n, f in enumerate(changes):
                r = change(f)()
                for sort in (r["files"]["outputs"] if rule == "paths" else [],):
                    sort.sort(key=lambda x: x["path"])
                if isinstance(r.get("configurations"), dict):
                    r["configurations"]["creations"].sort(key=c.canonical)
                if isinstance(r.get("findings"), list):
                    r["findings"].sort(key=c.canonical)
                with self.subTest(rule=rule, case=n):
                    self.refused(rule, r, with_vocabulary())
        reading = {r["id"] for r in p.RECEIPT["rules"] if r["when"] == "reading"}
        self.assertEqual(set(cases) | {"file"}, reading, "a rule that no case covers")

    def test_the_content_of_an_older_receipt(self):
        r = copy.deepcopy(SAMPLE)
        new = later(lambda files: [files[n].update(content=2) for n in c.FILES if n != "defaults-table.json"])
        p.read_receipt(*packed(r), new)
        r["content"] = 1
        self.refused("content", r, new)
        for f in r["findings"]:
            f["content"] = 1
        r["findings"].sort(key=c.canonical)
        p.read_receipt(*packed(r), new)
        with self.assertRaisesRegex(s.Refused, "^content: .*C = 1.*C = 0"):
            p.read_receipt(*packed(r))

    def test_an_edit_beside_a_record_is_fine(self):
        for edit, start, end in (((0, 4), 4, 9), ((0, 4), 5, 9), ((9, 12), 4, 9), ((9, 9), 4, 9), ((4, 4), 4, 9)):
            r = whole()
            r["adaptations"][0]["original"] = dict(zip(("start", "end"), edit))
            r["configurations"]["creations"][0]["source"].update(path=RES + "app.asar/main.js", start=start, end=end)
            r["configurations"]["creations"].sort(key=c.canonical)
            p.read_receipt(*packed(r), with_vocabulary())

    def test_the_file(self):
        data, sha = packed(SAMPLE)
        loose = json.dumps(SAMPLE).encode()
        twice = data.replace(b'{"adaptations":', b'{"mode":"strict","adaptations":', 1)
        deep = b"[" * 100000 + b"]" * 100000
        for why, a, b in (("no checksum", data, b""), ("no newline", data, sha.strip()), ("upper case", data, sha.upper()),
                          ("two newlines", data, sha + b"\n"), ("another file's", data + b" ", sha), ("empty", b"", sha)):
            with self.subTest(why), self.assertRaisesRegex(s.Refused, "^file: "):
                p.read_receipt(a, b)
        for why, a in (("not canonical", loose), ("a key twice", twice), ("a newline at the end", data + b"\n"), ("nested", deep),
                       ("not UTF-8", b'"\xff"'), ("a lone surrogate", b'"\\ud800"'), ("a float", b"1.5"), ("cut", data[:-1])):
            with self.subTest(why), self.assertRaisesRegex(s.Refused, "^file: "):
                p.read_receipt(a, (hashlib.sha256(a).hexdigest() + "\n").encode())
        small = dict(p.RECEIPT, limits=dict(p.RECEIPT["limits"], bytes=len(data) - 1))
        with self.assertRaisesRegex(s.Refused, "^file: "):
            p.read_receipt(data, sha, schema=small)
        for limit, n in (("depth", 3), ("values", 50)):
            with self.subTest(limit), self.assertRaisesRegex(s.Refused, "^file: "):
                p.read_receipt(data, sha, schema=dict(p.RECEIPT, limits=dict(p.RECEIPT["limits"], **{limit: n})))


def line(event, **more):
    return dict({"time": "2026-12-25T21:04:05Z", "receipt": SHA, "runtime": {"build": "20261225.1", "interface": 1, "content": 0},
                 "webkit": "9625.2.8.11.9.3", "node": {"version": "24.24.0", "modules": 137}, "mip": False, "event": event}, **more)


REFUSAL = {"kind": "configuration-refused", "creation": "webview", "reason": "attribute", "preferences": [], "attribute": "plugins"}
WORSE = {"kind": "status-worse", "entry": "api:app", "before": "partial", "now": "unverified", "refused": True}
GOOD = [
    {"kind": "configuration-created", "creation": "browser-window", "class": "A1-sandboxed"},
    REFUSAL,
    dict(REFUSAL, reason="no-class", preferences=["nodeIntegration", "sandbox"], attribute=None),
    {"kind": "record-refused", "record": "switches"},
    {"kind": "requirement-refused", "requirement": "webkit"},
    WORSE, dict(WORSE, now=None, refused=False),
    {"kind": "entry-used", "entry": "api:WebContents#findInPage", "status": "partial"},
    {"kind": "failure", "entry": "cap:opaque-electron-use", "failure": "error"},
    {"kind": "sync-unanswered", "count": 1, "origin": "app"},
    {"kind": "late-message-refused", "count": 3, "message": "invoke", "origin": "remote"},
    {"kind": "lines-dropped", "count": 12},
    {"kind": "outside-preload"},
    {"kind": "launched", "mode": "app", "cxx_runtime": "22.1.8-mavericks.51", "snapshot": True, "node_major_differs": False},
    {"kind": "launched", "mode": "node", "cxx_runtime": None, "snapshot": False, "node_major_differs": True},
    {"kind": "unclean-end"},
    {"kind": "unrecorded", "fuses": ["run_as_node"]},
    {"kind": "unrecorded", "preferences": ["webgl"]},
]
BAD = {
    "configuration-created": [{"class": "A9-none"}, {"creation": "window"}],
    "configuration-refused": [{"preferences": ["mySecret"]}, {"preferences": ["sandbox", "nodeIntegration"]},
                              {"attribute": "data-user"}, {"reason": "the page said so"}],
    "record-refused": [{"record": "proxy-server"}, {"switch": "proxy-server=x"}],
    "requirement-refused": [{"requirement": "Contents/Resources/a.node"}],
    "status-worse": [{"now": "full"}, {"now": "partial"}, {"before": None}],
    "entry-used": [{"status": "full"}, {"entry": "api:app.noSuchThing"}],
    "failure": [{"failure": "degrade"}, {"text": "Error: x"}],
    "sync-unanswered": [{"count": 0}, {"channel": "save"}, {"origin": "https://example.com"}],
    "late-message-refused": [{"message": "save-document"}, {"count": -1}, {"channel": "save"}],
    "lines-dropped": [{"count": 0}, {"count": True}],
    "outside-preload": [{"path": "/Users/someone/p.js"}],
    "launched": [{"mode": "utility"}, {"cxx_runtime": "22"}, {"snapshot": None}, {"node_major_differs": 1},
                 {"libnode": "/usr/local/mavergreen/node24/lib/libnode.137.dylib"}],
    "unclean-end": [{"signal": 9}, {"pid": 1}],
    "unrecorded": [{"fuses": ["RunAsNode"]}, {"fuses": [], "preferences": []}, {"preferences": []}],
}


class Observation(unittest.TestCase):
    def read(self, value, **more):
        return p.read_line(c.canonical(value) + b"\n", **more)

    def refused(self, value, rule="shape", **more):
        with self.assertRaisesRegex(s.Refused, "^%s: " % rule):
            self.read(value, **more)

    def test_each_event_has_good_and_bad_lines(self):
        kinds = set(p.OBSERVATION["types"]["event"]["of"])
        self.assertEqual({e["kind"] for e in GOOD}, kinds)
        self.assertEqual(set(BAD), kinds)
        for e in GOOD:
            with self.subTest(e):
                self.read(line(e))
                self.refused(line(dict(e, more=1)))
        for kind, changes in BAD.items():
            good = [e for e in GOOD if e["kind"] == kind][0]
            for change in changes:
                rule = "worse" if kind == "status-worse" and change.get("now") else "shape"
                with self.subTest(kind, change=change):
                    self.refused(line(dict(good, **change)), rule)

    def test_the_line(self):
        for more in ({"webkit": None}, {"node": None}, {"mip": None}, {"webkit": "615.1.1+"}):
            self.read(line(GOOD[0], **more))
        for more in ({"time": "2026-12-25"}, {"time": None}, {"receipt": None}, {"receipt": "x"}, {"mip": 0}, {"webkit": "a b"},
                     {"url": "https://example.com"}, {"event": {"kind": "page-text"}}, {"event": {}}):
            with self.subTest(more):
                self.refused(dict(line(GOOD[0]), **more))
        self.refused(line(GOOD[0], runtime={"build": "1", "interface": 2, "content": 0}), "interface")
        good = c.canonical(line(GOOD[0]))
        for data in (good, good + b"x", good + b"\n\n", good[:50], good[:50] + b"\n", b"\n", b"", b" " + good + b"\n"):
            with self.subTest(data), self.assertRaisesRegex(s.Refused, "^file: "):
                p.read_line(data)

    def test_a_line_of_a_later_content(self):
        new = line({"kind": "entry-used", "entry": "api:app.somethingNew", "status": "partial"},
                   runtime={"build": "1", "interface": 1, "content": 1})
        self.read(new)
        new["event"]["entry"] = "not an id"
        self.refused(new)

    def test_the_longest_line_is_within_its_limit(self):
        names = sorted(p.CONTENT.known.sets["preference"])
        n = len(c.canonical(line(dict(REFUSAL, preferences=names), webkit="9" * 64,
                                 node={"version": "9" * 64, "modules": 99999}))) + 1
        self.assertLess(n, p.OBSERVATION["limits"]["bytes"])
        with self.assertRaisesRegex(s.Refused, "^file: "):
            self.read(line(GOOD[0], webkit="9" * p.OBSERVATION["limits"]["bytes"]))


if __name__ == "__main__":
    unittest.main()
