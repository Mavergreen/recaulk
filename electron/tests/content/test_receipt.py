# platform: host-agnostic -- python3 and its standard library, and grep
# spec: electron/content/grammar.md "The schemas" -- they agree with the content, and each rule and each field can refuse
import copy
import hashlib
import json
import os
import random
import re
import subprocess
import sys
import tempfile
import unicodedata
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ELECTRON = os.path.normpath(os.path.join(HERE, "..", ".."))
sys.path[:0] = [os.path.join(ELECTRON, "content"), HERE]
import receiptlib as p  # noqa: E402
import hfsnames  # noqa: E402
import schemalib as s  # noqa: E402
import variant  # noqa: E402

c, d = p.c, p.d


def fixture(name):
    with open(os.path.join(HERE, name), encoding="utf-8") as f:
        return json.load(f)


def requirements():
    return copy.deepcopy(p.CONTENT.files["requirements.json"])


SAMPLE = fixture("sample-receipt.json")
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


def adapted_findings(r):
    """R, with a finding of just what its adaptations replace."""
    r["findings"] = [f for f in r["findings"] if f["outcome"] != "will-adapt"]
    places = [dict(a["original"], path=a["path"]) for a in r["adaptations"]]
    r["findings"].append({"id": "api:app", "outcome": "will-adapt", "status": "unverified", "content": 0, "note": None,
                          "places": sorted(places, key=c.canonical)})
    r["findings"].sort(key=c.canonical)


def whole():
    """The sample, and one of everything that no receipt can hold under C = 0, so every type is reached."""
    r = copy.deepcopy(SAMPLE)
    site = {"path": RES + "app.asar/index.html", "start": 10, "end": 90}
    guest = copy.deepcopy([x for x in r["configurations"]["creations"] if x["kind"] == "browser-window"][0])
    names = d.guest_attributes(p.CONTENT.table, VERSION)
    guest["values"]["preload"] = {"provenance": "explicit", "value": None}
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
    adapted_findings(r)
    for f in r["files"]["outputs"]:
        if f["path"] == RES + "app.asar/main.js":
            f["state"] = "adapted"
    r["requirements"]["capabilities"] = ["test-capability"]
    r["exceptions"] = [{"id": "api:app", "inputs": [SHA], "reason": "x", "review": "x"}]
    return r


def with_vocabulary():
    """This content, if it had the vocabulary and the capability that whole() names."""
    item = {"name": "test-capability", "meaning": "x", "test": "recaulk:tests/x.js#capability"}
    entry = {"name": "test-entry", "world": "main", "parameters": [], "returns": ["undefined"], "implements": ["api:app"],
             "meaning": "x", "tests": ["recaulk:tests/x.js#entry"]}
    return p.Content(variant.BASE, dict(requirements(), capabilities=[item]),
                     {"content": 0, "entries": [entry], "interface": 1})


def recorded(content, version, kind, prefs, decided, app, unread=()):
    """The receipt of an app with one creation, whose preferences are PREFS."""
    row, r = d.version_row(content.table, version), copy.deepcopy(SAMPLE)
    r["input"]["electron"]["version"] = r["environment"]["process.versions.electron"] = version
    fuses = [i for i in r["input"]["fuses"] if c.version_key(c.FUSES[i.split("=")[0]]) <= c.version_key(version)]
    r["input"]["fuses"] = r["configurations"]["app"]["fuses"]["value"] = fuses
    for n, v in app.items():
        r["configurations"]["app"][n] = {"provenance": "unresolved", "value": None} if v is d.UNRESOLVED else {
            "provenance": "explicit", "value": v}
    explicit = d._explicit(row, prefs)
    real, values = d._values(row, explicit, app), {}
    for x in row["preferences"]:
        n = x["name"]
        if n == "session" or not set(x["types"]) <= {"boolean", "string"}:
            continue
        v = real[n] or "" if n == "partition" else real[n][len("/A/"):] if n == "preload" and real[n] else real[n]
        table = n not in explicit or n in decided or not d.same(real[n], explicit[n])
        values[n] = {"provenance": "default(%s)" % version if table else "explicit", "value": v}
        if n in unread:
            values[n] = {"provenance": "unresolved", "value": None}
    one = dict(copy.deepcopy(SAMPLE["configurations"]["creations"][0]), kind=kind, values=values)
    if kind == "webview":
        one["attributes"] = {n: {"provenance": "enforced", "value": None} for n in d.guest_attributes(content.table, version)}
    r["configurations"]["creations"] = [one]
    return r


def accepts(content, version, kind, prefs, decided, receipt):
    """The class in which the reference's creation accepts it, or None."""
    f, (app, records) = content.files, p.records(receipt)
    creation = {"handlers": {n: False for n in c.RECORDS["handlers"]}, "kind": kind, "preferences": prefs, "unknown_keys": False}
    try:
        return d.check_recorded(f["classes.json"], f["constraints.json"], f["preferences.json"], content.table, version, creation,
                                app, records, lambda name: name[len("/A/"):], decided=decided)
    except c.ContentError:
        return None


def every_kind(files):
    """The A classes for every kind but a utility process, any store included, and so enforced."""
    for x in files["classes.json"]["classes"]:
        x["creations"] = [k for k in c.CREATIONS if k != "utility-process"]
        x["partition"] = {"kind": "any"}
    enforced(files)


def next_content(content, change=lambda files: None):
    """The next C after CONTENT, with CHANGE."""
    files = copy.deepcopy(content.files)
    files["content.json"]["content"] += 1
    change(files)
    return p.Content(files)


def corrected(content, rng):
    """The next C, which corrects a default or two of each version."""
    files = copy.deepcopy(next_content(content).files)
    for row in files["defaults-table.json"]["versions"]:
        for x in rng.sample([x for x in row["preferences"] if x["types"] == ["boolean"]], 2):
            x.update(default=not x["default"], when=[])
    return p.Content(files)


def popups_and_guests(rng, count, change=None):
    """({(version, kind): how many a creation accepted}, [those of them that a launch refuses], [those that only a launch
    accepts]) of COUNT random ones. With CHANGE, the runtime's content is not the one that the app was converted with."""
    contents = [later(enforced), later(every_kind)]
    safe = dict(c.FAMILY_A, enableRemoteModule=False, webviewTag=False)
    accepted, refused = {(v["electron"][0][0], k): 0 for v in contents[0].table["versions"] for k in ("webview", "window-open")}, []
    let = []

    def some(row, odds):
        out = {}
        for x in row["preferences"]:
            n = x["name"]
            if n == "session" or rng.random() > odds:
                continue
            if n == "preload":
                out[n] = "/A/app.asar/preload.js"
            elif n == "partition":
                out[n] = rng.choice(["", "a", "persist:a"])
            elif x["types"] == ["boolean"]:
                out[n] = safe[n] if n in safe and rng.random() < 0.95 else rng.random() < 0.5
        return out
    for n in range(count):
        if change and n % 50 == 0:
            changed = [change(x, rng) for x in contents]
        which = rng.randrange(2)
        content, now = contents[which], changed[which] if change else contents[which]
        row = rng.choice(content.table["versions"])
        version, kind = row["electron"][0][0], rng.choice(["webview", "webview", "window-open"])
        app = {n: rng.choice([False, False, True, d.UNRESOLVED]) for n in ("enable_sandbox", "session_preloads")}
        opener = some(row, 0.3)
        if rng.random() < 0.8:
            opener.update((n, v) for n, v in safe.items() if n in {x["name"] for x in row["preferences"]} and rng.random() < 0.9)

        def made(table, make, *args, **more):
            by = set()
            out = make(table, version, opener, *args, app, decided=by, **more)
            return (out if isinstance(out, dict) else out[0]), by
        if kind == "window-open":
            how = rng.choice(["window_open", "link_open"])
            hooks = {h["name"]: some(row, 0.15) for h in row[how]["handlers"] if h["preferences"] and rng.random() < 0.6}
            features = some(row, 0.1) if how == "window_open" else {}
            args, more, make = (features, hooks), {"how": how}, d.child
        else:
            given = {a["name"]: "" if a["value"] != "text" else "b" for a in row["webview"]["attributes"]
                     if a["value"] in ("flag", "inverted-flag", "text") and rng.random() < 0.1}
            args, more, make = (dict(given, webpreferences=some(row, 0.1)), [some(row, 0.2)]), {}, d.guest
        (prefs, decided), (really, by) = made(content.table, make, *args, **more), made(now.table, make, *args, **more)
        unread = [n for n in ("partition", "preload") if rng.random() < 0.1]
        r = recorded(content, version, kind, prefs, decided, app, unread)
        fine = accepts(now, version, kind, really, by, r) is not None
        accepted[version, kind] += fine
        try:
            if fine:
                p.read_receipt(*packed(r), now)
            p.check_configurations(r, now)
            if not fine:
                let.append((version, kind, prefs, really, app))
        except s.Refused as e:
            if fine:
                refused.append((version, kind, prefs, really, app, str(e)))
    return accepted, refused, let


def walk(value, where=()):
    yield where, value
    for n, v in value.items() if isinstance(value, dict) else enumerate(value) if isinstance(value, list) else ():
        yield from walk(v, where + (n,))


def at(value, where):
    for n in where:
        value = value[n]
    return value


class Files(unittest.TestCase):
    def test_the_numbers_of_the_requirements(self):
        p.read_requirements(requirements())
        for rule, change in (("interface", {"interface": 2}), ("interface", {"interface": True}), ("file", {"content": 1}), ("shape", {"content": -1}),
                             ("shape", {"status": "provisional"})):
            with self.subTest(change), self.assertRaisesRegex(s.Refused, "^%s: " % rule):
                p.read_requirements(dict(requirements(), **change))
        self.assertLessEqual({"file", "interface", "nodes", "shape"}, {x["id"] for x in p.REQUIREMENTS["rules"]})

    def test_the_floor_is_a_webkit_that_a_guest_run_measured(self):
        x = p.read_requirements(requirements())
        with open(os.path.join(ELECTRON, "content", "webkit-order.json")) as f:
            order = json.load(f)
        evidence = {v["version"]: v["evidence"] for v in order["versions"]}
        self.assertRegex(evidence[x["webkit"]["floor"]], "^Recaulk run [0-9]+")
        self.assertEqual(SAMPLE["requirements"]["webkit"], x["webkit"]["floor"], "the sample has another floor")
        own = p.RECEIPT["types"]["webkit-version"]
        for text in [v["version"] for v in order["versions"]] + [u["version"] for u in order["unknown"]] + ["9625.2.8junk"]:
            self.assertEqual(bool(re.fullmatch(own["pattern"], text)), bool(re.search(order["order"]["form"], text)), text)
        self.assertEqual(p.REQUIREMENTS["types"]["webkit-version"], own)

    def test_the_order_of_webkit_versions(self):
        # spec: grammar.md "The schemas" -- webkit-order.json's list, oldest first, and what it says is unknown
        with open(os.path.join(ELECTRON, "content", "webkit-order.json")) as f:
            order = json.load(f)
        known = [v["version"] for v in order["versions"]]
        for texts in (known, ["9625.2.8", "9625.2.8.0", "9625.2.8.0.1", "9625.2.9", "9625.2.10", "9625.2.%d" % 2 ** 64, "9626.0"],
                      ["9625.%s" % ("9" * 5000), "9625.1%s" % ("0" * 5000)]):
            keys = [c.webkit_key(v) for v in texts]
            self.assertTrue(all(a < b for a, b in zip(keys, keys[1:])))
        for text in [u["version"] for u in order["unknown"]] + ["9625.2.8junk", "9625.", "9625.2\n", None]:
            with self.subTest(text), self.assertRaises(c.ContentError):
                c.webkit_key(text)
        with open(os.path.join(ELECTRON, "content", "grammar.md"), encoding="utf-8") as f:
            self.assertIn("A longer version that starts with all of a shorter one is newer", f.read())

    def test_there_is_one_copy(self):
        # spec: electron/content/grammar.md "The schemas" -- the stage branches have them there still, as they were before they
        #       were agreed. A merge brings that back with no conflict
        for gone in ("runtime-support/provisional", "tests/provisional"):
            self.assertFalse(os.path.exists(os.path.join(ELECTRON, gone)), "delete electron/" + gone)

    def test_no_schema_says_what_is_true_only_for_now(self):
        # spec: 2026-12-26 review of 25d902d, 3 and 5 -- its words are closed for I = 1, and the content's are not
        def texts(x):
            return [x] if isinstance(x, str) else [t for v in (x.values() if isinstance(x, dict) else x if isinstance(x, list) else ())
                                                   for t in texts(v)]
        for schema in (p.RECEIPT, p.OBSERVATION, p.REQUIREMENTS, p.VOCABULARY):
            for text in texts(schema):
                # node24's promise isn't on its main branch: that sentence goes when it is
                text = text.replace("which isn't on its main branch yet", "").replace("null if none is yet", "")
                self.assertNotRegex(text, "(?i)\\b(yet|today|so far|for now|provisional|draft)\\b")
                self.assertNotRegex(text, "\\brecaulk_|\\bEH[A-Z]", "a C function")
        says = " ".join(texts(p.RECEIPT) + texts(p.VOCABULARY))
        self.assertGreaterEqual(says.count("At C = 0"), 5)

    def test_the_product_presents_nothing_yet(self):
        # spec: 2026-12-25 review of task 4B, Important 2 -- only the test build of guest run C has a list with something in it
        self.assertEqual(requirements()["presentations"], [], "a shipped runtime would accept converted apps")

    def test_patterns_mean_the_same_to_the_c_library(self):
        # platform: POSIX regcomp and Python's re are different languages; grep -E uses the first
        for schema, document in ((p.RECEIPT, whole()), (p.OBSERVATION, None), (p.REQUIREMENTS, presenting((EXACT, "1.2"))), (p.VOCABULARY, None)):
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


EXACT = [[VERSION, "44.12.3"]]


def presenting(*pairs):
    """The requirements of a test build that presents these (ranges of Electron, Chrome) versions."""
    items = [{"electron": e, "chrome": v, "reason": "the original's own", "test": "recaulk:tests/x.js#versions"} for e, v in pairs]
    return dict(requirements(), presentations=sorted(items, key=c.canonical))


class Requirements(unittest.TestCase):
    CHROME = SAMPLE["environment"]["process.versions.chrome"]
    REAL = {"process.versions.node": "24.24.0", "os.release": "13.4.0", "process.getSystemVersion": "10.9.5"}

    def test_every_field(self):
        x = presenting((EXACT, self.CHROME), ([["28.3.3", "28.3.4"], ["44.0.0", None]], None))
        x["capabilities"] = [{"name": "test-capability", "meaning": "x", "test": "recaulk:tests/x.js#capability"}]
        p.read_requirements(x)
        shape = Shape()
        self.assertEqual(shape.reached(p.REQUIREMENTS, [x], p.CONTENT.known), set(p.REQUIREMENTS["types"]))
        shape.each_field_refuses(p.REQUIREMENTS, x, p.CONTENT.known)
        for change in ({"test": "somewhere"}, {"test": "drydock:tests/x.js#versions"}, {"reason": ""}, {"electron": "44.12.2"}, {"electron": []},
                       {"electron": [["44.12.2"]]}, {"electron": [["44.12.2", "44.12.2"]]}, {"electron": [["44", None]]},
                       {"electron": [["1.0.0", None], ["2.0.0", None]]}, {"electron": [[1, 2]]},
                       {"electron": [["%d.0.0" % n, "%d.1.0" % n] for n in range(101)]}, {"chrome": "x"}):
            bad = presenting((EXACT, self.CHROME))
            bad["presentations"][0].update(change)
            with self.subTest(change), self.assertRaises(s.Refused):
                p.read_requirements(bad)

    def test_capabilities(self):
        # spec: Drydock's review of 5926e59, H1 -- a later C can define one, and then a receipt may name it
        self.assertEqual(requirements()["capabilities"], [])
        good = {"name": "a-b", "meaning": "x", "test": "recaulk:tests/x.js#a"}
        for items, fine in (([good], True), ([good, good], False), ([dict(good, name="A")], False), ([dict(good, test="x")], False),
                            ([dict(good, test="recaulk:tests/../x.js#a")], False), (["a-b"], False)):
            x = dict(requirements(), capabilities=items)
            with self.subTest(items):
                if fine:
                    self.assertEqual(p.Content(variant.BASE, p.read_requirements(x)).known.sets["capability"], {"a-b"})
                else:
                    with self.assertRaises((s.Refused, c.ContentError)):
                        p.read_requirements(x)

    def test_what_is_presented(self):
        ours = presenting((EXACT, self.CHROME))
        for good in (ours, presenting((EXACT, None)), presenting(([["1.0.0", "2.0.0"], ["44.0.0", None]], self.CHROME)),
                     presenting((EXACT, "1.2.3.4"), (EXACT, self.CHROME))):
            p.check_presented(SAMPLE, good, self.REAL)
        for needs in (requirements(), presenting((EXACT, "1.2.3.4")), presenting(([["28.3.3", "28.3.4"]], None)),
                             presenting(([["44.0.0", VERSION]], None)), presenting((EXACT, "1.2.3.4"), ([["28.3.3", "28.3.4"]], self.CHROME))):
            with self.assertRaisesRegex(s.Refused, "^presented: "):
                p.check_presented(SAMPLE, needs, self.REAL)
        for name in self.REAL:
            for real in ({n: v for n, v in self.REAL.items() if n != name}, dict(self.REAL, **{name: None})):
                with self.subTest(name, real=real), self.assertRaisesRegex(s.Refused, "^presented: "):
                    p.check_presented(SAMPLE, ours, real)
        for name, value, good in (("process.versions.node", "24", True), ("process.versions.node", "24.24.0", True),
                                  ("process.versions.node", "24.2", False),
                                  ("process.versions.node", "24.24.0.1", False),
                                  ("os.release", "12", False), ("process.getSystemVersion", "10.9.4", False)):
            r = copy.deepcopy(SAMPLE)
            r["environment"][name] = value
            with self.subTest(name, value=value):
                if good:
                    p.check_presented(r, ours, self.REAL)
                else:
                    with self.assertRaisesRegex(s.Refused, "^presented: "):
                        p.check_presented(r, ours, self.REAL)


    def test_another_major_of_node(self):
        # spec: Drydock's amendment 10, A -- the running one is the original's and the one the app was converted for, or strict
        #       refuses, and no-strict starts and says so
        ours = presenting((EXACT, self.CHROME))
        for original, recorded_, real, differs in (
                ("24.23.0", "24", "24.24.0", False), ("22.9.0", "24", "24.24.0", True), ("24.23.0", "24", "26.0.0", True),
                ("26.0.0", "24", "26.1.0", True), ("2.4.0", "24", "24.24.0", True), ("24.23.0", "24.24.0", "26.0.0", True)):
            r = copy.deepcopy(SAMPLE)
            r["input"]["electron"]["node"] = original
            r["environment"]["process.versions.node"] = recorded_
            measured = dict(self.REAL, **{"process.versions.node": real})
            with self.subTest(original=original, recorded=recorded_, real=real):
                p.check_presented(r, ours, measured)
                self.assertIs(p.check_node(r, measured), differs)
                r["mode"] = "strict"
                if differs:
                    with self.assertRaisesRegex(s.Refused, "^node: .*%s" % re.escape(real)):
                        p.check_node(r, measured)
                else:
                    self.assertIs(p.check_node(r, measured), False)
        for real in ({}, {"process.versions.node": None}, {"process.versions.node": "v24.0.0"}, {"process.versions.node": ""}):
            with self.subTest(real), self.assertRaisesRegex(s.Refused, "^node: "):
                p.check_node(SAMPLE, real)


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
        self.assertEqual(self.reached(p.OBSERVATION, lines, with_vocabulary().known), set(p.OBSERVATION["types"]))
        for x in lines:
            self.each_field_refuses(p.OBSERVATION, x, with_vocabulary().known)

    def test_the_schemas_fit_the_limits(self):
        def depth(schema, name):
            t = schema["types"][name]
            inner = [f["type"] for f in t["fields"].values()] if t["type"] == "object" else list(t["of"].values()) if \
                t["type"] == "choice" else [t["then"], t["else"]] if t["type"] == "either" else \
                [t["items"]] if t["type"] == "array" else [t["values"]] if t["type"] == "map" else []
            return (t["type"] not in ("choice", "either")) + max([depth(schema, i) for i in inner] or [0])
        for x in (p.RECEIPT, p.OBSERVATION, p.REQUIREMENTS, p.VOCABULARY):
            self.assertLess(depth(x, x["root"]), x["limits"]["depth"])


class Receipt(unittest.TestCase):
    def refused(self, rule, receipt, content=None):
        with self.assertRaises(s.Refused) as e:
            p.read_receipt(*packed(receipt), content or p.CONTENT)
        self.assertTrue(str(e.exception).startswith(rule + ": "), "%s, not %s" % (e.exception, rule))

    def test_the_sample_is_accepted(self):
        with open(os.path.join(HERE, "sample-receipt.json"), "rb") as f:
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

    def test_configurations(self):
        # spec: Drydock's design:159-163 and its review of 5926e59, B1 -- before any app code runs
        content = later(enforced)
        p.check_configurations(SAMPLE, content)
        with self.assertRaisesRegex(s.Refused, "^configurations: "):
            p.check_configurations(SAMPLE)

        def make(kind=None, name=None, value=None, provenance="explicit", app=None, handler=None):
            r = copy.deepcopy(SAMPLE)
            for x in r["configurations"]["creations"]:
                if x["kind"] == kind and name:
                    x["values"][name] = {"provenance": provenance, "value": value}
                if handler:
                    x["handlers"]["navigation"] = handler
            r["configurations"]["app"].update(app or {})
            return p.read_receipt(*packed(r), content)
        own = "default(%s)" % VERSION
        for bad in ([("browser-window", "sandbox", False)], [("browser-window", "sandbox", None, "unresolved")],
                    [("browser-window", "sandbox", [False, True])], [("browser-window", "nodeIntegration", True)],
                    [("browser-window", "partition", "persist:a")], [("browser-window", "partition", "persist:a", own)],
                    [("browser-window", "preload", ["app.asar/preload.js", None])],
                    [("browser-window", "plugins", True)], [("window-open", "plugins", True)], [("window-open", "sandbox", False)],
                    [("window-open", "sandbox", None, "unresolved")], [("window-open", "partition", "persist:a", own)],
                    [(None, None, None, None, {"remote_package": {"provenance": "explicit", "value": True}})],
                    [(None, None, None, None, {"remote_package": {"provenance": "unresolved", "value": None}})],
                    [(None, None, None, None, {"switches": {"provenance": "explicit", "value": ["x=1"]}})]):
            with self.subTest(bad), self.assertRaisesRegex(s.Refused, "^configurations: "):
                p.check_configurations(make(*bad[0]), content)
        # a window's defaults are worked out again, and those of an older receipt's popup are left to the creation
        new = next_content(content)
        for args in (("window-open", "sandbox", False, own), ("window-open", "plugins", True, own)):
            with self.subTest(args), self.assertRaisesRegex(s.Refused, "^configurations: "):
                p.check_configurations(make(*args), content)
            p.check_configurations(make(*args), new)
        for args in (("window-open", "sandbox", False), ("window-open", "partition", "persist:a", own)):
            with self.subTest(args), self.assertRaisesRegex(s.Refused, "^configurations: "):
                p.check_configurations(make(*args), new)
        for good in ([("browser-window", "sandbox", False, own)], [("window-open", "partition", "a", own)],
                     [("window-open", "preload", "app.asar/preload.js", own)], [("browser-window", "partition", ["a", "b"])],
                     [("browser-window", "preload", ["app.asar/main.js", "app.asar/preload.js"])],
                     [(None, None, None, None, None, {"provenance": "unresolved", "value": None})]):
            with self.subTest(good):
                for args in good:
                    p.check_configurations(make(*args), content)

    def test_a_payload_with_two_names(self):
        # spec: electron/content/grammar.md "The recorded set", rule 6 -- of two roots that are one directory, the first is written
        content = later(enforced)
        f = content.files

        def make(preload, *links):
            r = copy.deepcopy(SAMPLE)
            r["files"]["outputs"] += [{"path": RES + n, "state": "linked", "target": t} for n, t in links]
            r["files"]["outputs"].sort(key=lambda f: f["path"])
            r["configurations"]["creations"][0]["values"]["preload"]["value"] = preload
            return r
        link = ("app", "app.asar")
        r = make("app/preload.js", link)
        p.read_receipt(*packed(r), content)
        p.check_configurations(r, content)
        app, records = p.records(r)

        with tempfile.TemporaryDirectory() as directory:
            os.mkdir(os.path.join(directory, "app.asar"))
            os.symlink("app.asar", os.path.join(directory, "app"))
            made = os.path.join(directory, "app.asar", "preload.js")
            open(made, "x").close()
            for given in (made, os.path.join(directory, "app", "preload.js")):
                creation = {"handlers": {n: False for n in c.RECORDS["handlers"]}, "kind": "browser-window",
                            "preferences": {"preload": given}, "unknown_keys": False}
                self.assertEqual(d.check_recorded(
                    f["classes.json"], f["constraints.json"], f["preferences.json"], content.table, VERSION, creation, app, records,
                    lambda name: d.payload_path(name, directory, p.ROOTS)), "A1-sandboxed")
        for bad in (make("app/preload.js"), make("app.asar/preload.js", link), make("app/gone.js", link),
                    make("app/Preload.js", link), make("app/preload.js", ("app", "../../../app.asar")),
                    make("app/preload.js", ("app", "/app.asar")), make("app/preload.js", ("app", "app")),
                    make("app/preload.js", ("app", "gone")), make("app.asar/x.js", ("app.asar/x.js", "preload.js")),
                    make("app/link", link), make("app.asar/node_modules/pty/pty.node", ("app", "app.asar/node_modules"))):
            with self.subTest(bad["configurations"]["creations"][0]["values"]["preload"]), \
                    self.assertRaisesRegex(s.Refused, "^(paths|shape): "):
                p.read_receipt(*packed(bad), content)
        p.read_receipt(*packed(make("app/pty/pty.node", ("app", "app.asar/node_modules"))), content)
        # spec: 2026-12-26 re-review of 561749e, Minor 1 -- a link may spell its target in another letter case than the disk
        for target in ("App.Asar", "../Resources/APP.asar"):
            p.read_receipt(*packed(make("app/preload.js", ("app", target))), content)
            for v in ("app.asar/preload.js", "App.Asar/preload.js", "app/Preload.js"):
                self.refused("paths", make(v, ("app", target)), content)
        for name in ("source", "place"):
            r = make("app/preload.js", link)
            (r["configurations"]["creations"][0]["source"] if name == "source" else r["findings"][0]["places"][0])[
                "path"] = RES + "app/main.js"
            r["configurations"]["creations"].sort(key=c.canonical)
            r["findings"].sort(key=c.canonical)
            self.refused("paths", r, content)

    def test_launch_refuses_nothing_that_a_creation_accepts(self):
        for change in (None, corrected):
            accepted, refused, let = popups_and_guests(random.Random(1), 700, change)
            with self.subTest(change):
                self.assertGreater(min(accepted.values()), 0, accepted)
                self.assertEqual(refused, [])
                # spec: 2026-12-26 Drydock's re-review of 561749e, question 1 -- only a later content can have corrected one
                self.assertEqual(bool(let), change is not None)

    def test_a_popup_whose_opener_and_handler_both_decide(self):
        # spec: 2026-12-26 re-review of 2b60ae1, Important 2 -- left out, the opener's sandbox makes the handler's value odd
        content = later(enforced)
        opener = {"sandbox": True, "contextIsolation": True, "enableRemoteModule": False}
        app = {"enable_sandbox": False, "session_preloads": False}
        decided = set()
        prefs = d.child(content.table, "9.4.4", opener, {}, {"new-window": {"nativeWindowOpen": True}}, app, decided=decided)
        r = recorded(content, "9.4.4", "window-open", prefs, decided, app)
        self.assertEqual(accepts(content, "9.4.4", "window-open", prefs, decided, r), "A2-no-preload")
        p.check_configurations(r, content)
        # a later content that corrects a default of another preference
        def correct(files):
            for x in d.version_row(files["defaults-table.json"], "9.4.4")["preferences"]:
                if x["name"] == "webgl":
                    x["default"] = False
        new = next_content(content, correct)
        self.assertEqual(accepts(new, "9.4.4", "window-open", prefs, decided, r), "A2-no-preload")
        p.check_configurations(r, new)

    def test_a_popup_with_its_openers_preload(self):
        def only(files):
            enforced(files)
            for x in files["classes.json"]["classes"]:
                x["fixtures"] = x["fixtures"] if x["id"] == "A2-no-preload" else {"negative": [], "positive": []}
        content, r = later(only), copy.deepcopy(SAMPLE)
        r["configurations"]["creations"] = [x for x in r["configurations"]["creations"] if x["kind"] == "window-open"]
        p.check_configurations(r, content)
        r["configurations"]["creations"][0]["values"]["preload"]["value"] = "app.asar/preload.js"
        with self.assertRaisesRegex(s.Refused, "^configurations: a window-open"):
            p.check_configurations(r, content)

    def test_a_guest_is_judged_like_a_popup(self):
        def guests(files):
            enforced(files)
            for x in files["classes.json"]["classes"]:
                if x["id"] == "A3-webview-embedder":
                    x["creations"] = sorted(x["creations"] + ["webview"])
                    enforced(files)
        r = whole()
        r["configurations"]["app"] = copy.deepcopy(SAMPLE["configurations"]["app"])
        with self.assertRaisesRegex(s.Refused, "^configurations: a webview"):
            p.check_configurations(r, later(enforced))
        content = later(guests)
        guest = [x for x in r["configurations"]["creations"] if x["kind"] == "webview"][0]
        guest["values"]["preload"]["value"] = "app.asar/preload.js"
        guest["values"]["webviewTag"]["value"] = True
        p.check_configurations(r, content)
        guest["values"]["sandbox"]["value"] = False
        with self.assertRaisesRegex(s.Refused, "^configurations: a webview"):
            p.check_configurations(r, content)
        p.check_configurations(r, next_content(content))
        guest["values"]["sandbox"]["provenance"] = "explicit"
        with self.assertRaisesRegex(s.Refused, "^configurations: a webview"):
            p.check_configurations(r, next_content(content))

    def test_an_old_app_with_every_default(self):
        """At 9.4.4 a window has the remote module and no isolation, and nobody said so in the app."""
        content, version = later(enforced), "9.4.4"
        row = d.version_row(content.table, version)
        values = {n: {"provenance": "default(%s)" % version, "value": v} for n, v in d.effective(
            content.table, version, {}, {"enable_sandbox": False, "session_preloads": False}).items() if n in {
                x["name"] for x in row["preferences"] if set(x["types"]) <= {"boolean", "string"}}}
        values["partition"]["value"] = ""
        r = copy.deepcopy(SAMPLE)
        r["input"]["electron"]["version"] = r["environment"]["process.versions.electron"] = version
        r["input"]["fuses"] = [i for i in r["input"]["fuses"] if c.version_key(c.FUSES[i.split("=")[0]]) <= c.version_key(version)]
        r["configurations"]["app"]["fuses"]["value"] = r["input"]["fuses"]
        for x in r["configurations"]["creations"]:
            x["values"] = copy.deepcopy(values)
        p.read_receipt(*packed(r), content)
        with self.assertRaisesRegex(s.Refused, "^configurations: a browser-window.*"):
            p.check_configurations(r, content)
        r["configurations"]["creations"] = [x for x in r["configurations"]["creations"] if x["kind"] == "window-open"]
        with self.assertRaisesRegex(s.Refused, "^configurations: a window-open.*"):
            p.check_configurations(r, content)
        p.check_configurations(r, next_content(content))
        r["configurations"]["creations"][0]["values"]["enableRemoteModule"] = {"provenance": "explicit", "value": True}
        with self.assertRaisesRegex(s.Refused, "^configurations: a window-open.*"):
            p.check_configurations(r, next_content(content))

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

    def test_no_unrecorded_preference_is_compared(self):
        # spec: Drydock's amendment 10, B -- within I = 1
        for name, word in [(n, w) for n in ("additionalArguments", "zoomFactor", "offscreen", "autoplayPolicy")
                           for w in ("constrained", "isolation")]:
            files = copy.deepcopy(variant.BASE)
            for x in files["preferences.json"]["preferences"]:
                if x["name"] == name:
                    x["class"] = word
            with self.subTest(name, word=word):
                if name == "autoplayPolicy":
                    p.Content(files)
                else:
                    with self.assertRaisesRegex(c.ContentError, name):
                        p.Content(files)

    def test_a_popup_that_nobody_could_read(self):
        # spec: Drydock's amendment 10, C -- a finding on cap:window-open, and no record that is enforced
        self.assertIn("cap:window-open", [f.get("id") for f in SAMPLE["findings"] if f["outcome"] == "unresolved" and f["note"]])
        for kind in ("browser-window", "window-open"):
            for value in (None, True):
                r = copy.deepcopy(SAMPLE)
                for x in r["configurations"]["creations"]:
                    if x["kind"] == kind:
                        x["values"]["sandbox"] = {"provenance": "enforced", "value": value}
                self.refused("shape", r)

    def test_a_popup_that_is_always_denied(self):
        # spec: Drydock's amendment 11, C -- no record, and a finding that names the site. One that opens all the same refuses
        content, r = later(enforced), copy.deepcopy(SAMPLE)
        denied = [x for x in r["configurations"]["creations"] if x["kind"] == "window-open"][0]
        r["configurations"]["creations"].remove(denied)
        told = [f for f in r["findings"] if f.get("id") == "cap:window-open"][0]
        self.assertTrue(told["note"] and denied["source"] in told["places"])
        p.check_configurations(p.read_receipt(*packed(r), content), content)
        self.assertEqual(accepts(content, VERSION, "window-open", {}, set(), SAMPLE), "A2-no-preload")
        self.assertIsNone(accepts(content, VERSION, "window-open", {}, set(), r))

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
        for links in ({"d": "../../MacOS", "l": "d/Sample"}, {"l": "../../MacOS/../Info.plist"}, {"l": "../.."}, {"l": "gone/x"},
                      # U+212A isn't the link K on a disk, though it is in NFC
                      {"K": "../../MacOS", "l": "\u212a/../../etc"}):
            with self.subTest(links):
                p.read_receipt(*packed(linked(**links)))
        for links in ({"l": "../../../x"}, {"l": "../../.."}, {"d": "../app.asar/node_modules/pty", "l": "d/../../../../../x"},
                      {"d": "../../MacOS", "l": "d/../../etc"}, {"D": "../../MacOS", "l": "d/../../etc"},
                      {"\u00c9": "../../MacOS", "l": "e\u0301/../../etc"}, {"D": "../../MacOS", "d": "../app.asar"},
                      {"DRYDOCK": "gone", "drydock": "gone"}, {"a": "b", "b": "a"}, {"a": "a"}, {"a": "a/x"}):
            with self.subTest(links):
                self.refused("paths", linked(**links))

    def test_names_that_a_disk_takes_as_one(self):
        cases = fixture("hfs-names-cases.json")["cases"]
        for x in cases:
            with self.subTest(x):
                self.assertEqual(hfsnames.fold(x["a"]) == hfsnames.fold(x["b"]), x["one"])
                r = copy.deepcopy(SAMPLE)
                r["files"]["outputs"] += [{"path": RES + x[n], "state": "linked", "target": "app.asar"} for n in "ab"]
                r["files"]["outputs"].sort(key=lambda f: f["path"])
                if x["one"] or len({unicodedata.normalize("NFC", x[n]) for n in "ab"}) == 1:
                    self.refused("paths", r)
                else:
                    p.read_receipt(*packed(r))

    def test_the_cases_are_right_of_this_disk(self):
        with tempfile.TemporaryDirectory() as directory:
            # platform: only 10.9's kernel on HFS+ is what the table says it is
            device = subprocess.run(["df", directory], stdout=subprocess.PIPE).stdout.decode().splitlines()[-1].split()[0]
            mounts = subprocess.run(["mount"], stdout=subprocess.PIPE).stdout.decode().splitlines()
            if os.uname().sysname != "Darwin" or not os.uname().release.startswith("13.") or \
                    not any(m.startswith(device + " ") and "(hfs" in m for m in mounts):
                self.skipTest("not 10.9 with HFS+")
            for x in fixture("hfs-names-cases.json")["cases"]:
                made = os.path.join(directory, x["a"])
                open(made, "x").close()
                with self.subTest(x):
                    self.assertEqual(os.path.exists(os.path.join(directory, x["b"])), x["one"])
                os.unlink(made)

    def test_directories_and_originals(self):
        r = copy.deepcopy(SAMPLE)
        self.assertIn("directory", {f["state"] for f in r["files"]["outputs"]})
        for f in r["files"]["outputs"]:
            if f["path"] == RES + "app.asar/preload.js":
                f["original"] = RES + "app-x64.asar/preload.js"
        p.read_receipt(*packed(r))
        for f in r["files"]["outputs"]:
            if f["state"] in ("directory", "linked", "replaced"):
                bad = copy.deepcopy(r)
                [i for i in bad["files"]["outputs"] if i["path"] == f["path"]][0]["original"] = "Contents/x"
                self.refused("shape", bad)

    def test_paths_that_a_mac_takes_as_one(self):
        for path in (RES + "app.asar/MAIN.js", RES + "app.asar/LINK/x", RES + "Drydock-Electron/Receipt.json"):
            r = copy.deepcopy(SAMPLE)
            r["files"]["outputs"].append({"path": path, "state": "copied", "sha256": SHA, "mode": "0644"})
            r["files"]["outputs"].sort(key=lambda f: f["path"])
            with self.subTest(path):
                self.refused("paths", r)

    def test_the_first_root_whose_directory_holds_the_preload(self):
        # spec: 2026-12-26 re-review of 69de1c5, 1 -- one root may lead to a directory inside another. A disk gives the same
        inside, deeper = "app.asar/lib/k.js", "app.asar/lib/z/k.js"
        for links, file, wanted in (({"app": "app.asar/lib"}, inside, "app/k.js"), ({"app": "app.asar/lib"}, deeper, "app/z/k.js"),
                                    ({"app": "app.asar/other"}, inside, inside), ({"app.asar.unpacked": "app.asar/lib"}, inside, inside),
                                    ({"app": "app.asar/lib/z", "app.asar.unpacked": "app.asar/lib"}, deeper, "app/k.js"),
                                    ({"app": "app.asar/lib/z", "app.asar.unpacked": "app.asar/lib"}, inside, inside),
                                    ({"app": "app.asar/lib", "app.asar.unpacked": "app.asar/lib/z"}, deeper, "app/z/k.js"),
                                    ({"app": "app.asar.unpacked", "app.asar.unpacked": "app.asar/lib"}, inside, "app/k.js"),
                                    ({"app": "app.asar/here", "app.asar/here": "lib"}, inside, "app/k.js")):
            files = [inside, deeper, "app.asar/other/x.js"]
            for spelled in sorted({r + "/" + rest for r in p.ROOTS for rest in ("k.js", "z/k.js", "lib/k.js", "lib/z/k.js", "here/k.js")}):
                r = copy.deepcopy(SAMPLE)
                r["files"]["outputs"] += [{"path": RES + n, "state": "linked", "target": to} for n, to in links.items()]
                r["files"]["outputs"] += [{"path": RES + n, "state": "copied", "sha256": SHA, "mode": "0644"} for n in files]
                r["files"]["outputs"].sort(key=lambda f: f["path"])
                r["configurations"]["creations"][0]["values"]["preload"] = {"provenance": "explicit", "value": spelled}
                r["configurations"]["creations"].sort(key=c.canonical)
                with tempfile.TemporaryDirectory() as t:
                    for n in files:
                        os.makedirs(os.path.dirname(os.path.join(t, n)), exist_ok=True)
                        open(os.path.join(t, n), "x").close()
                    for n, to in links.items():
                        os.symlink(to, os.path.join(t, n))
                    self.assertEqual(d.payload_path(os.path.join(t, file), t, p.ROOTS), wanted)
                    leads = os.path.realpath(os.path.join(t, spelled)) == os.path.realpath(os.path.join(t, file))
                with self.subTest(links, file=file, spelled=spelled):
                    if spelled == wanted:
                        p.read_receipt(*packed(r))
                    elif leads:
                        self.refused("paths", r)
        says = [x["says"] for x in p.RECEIPT["rules"] if x["id"] == "paths"][0]
        self.assertIn("the first of these, by code point, whose directory holds the file, however deep", says)

    def test_a_directory_is_spelled_in_one_way(self):
        def holding(*names, preload=None):
            r = copy.deepcopy(SAMPLE)
            r["files"]["outputs"] += [{"path": RES + n, "state": "copied", "sha256": SHA, "mode": "0644"} for n in names]
            r["files"]["outputs"].sort(key=lambda f: f["path"])
            if preload:
                r["configurations"]["creations"][0]["values"]["preload"] = {"provenance": "explicit", "value": preload}
                r["configurations"]["creations"].sort(key=c.canonical)
            return r
        for names in (("app.asar/Lib/a.js", "app.asar/lib/b.js"), ("app.asar/lib/a.js", "app.asar/Lib/b.js"),
                      ("app.asar/x/Lib/y/a.js", "app.asar/x/lib/z/b.js"), ("app.asar/\u00e9/a.js", "app.asar/e\u0301/b.js"),
                      ("App.asar/a.js",), ("app.asar/Lib/a.js", "app.asar/lib/b.js", "app.asar/Lib/c.js")):
            with self.subTest(names):
                self.refused("paths", holding(*names))
        for names in (("app.asar/lib/a.js", "app.asar/lib/b.js"), ("app.asar/Lib/a.js", "app.asar/x/lib/b.js"),
                      ("app.asar/Lib/a.js", "app.asar.unpacked/lib/b.js")):
            with self.subTest(names):
                p.read_receipt(*packed(holding(*names)))
        # an original keeps the ASAR's own spelling
        r = holding("app.asar/lib/a.js", "app.asar/lib/b.js")
        for f in r["files"]["outputs"]:
            if f["path"] == RES + "app.asar/lib/b.js":
                f["original"] = RES + "app.asar/Lib/b.js"
        p.read_receipt(*packed(r))

        # spec: 2026-12-26 re-review of the C reader, 1 -- a reader compares the characters as they are, and converts nothing
        for composed, other in (("\u00e9", "e\u0301"), ("K", "\u212a"), ("\ud55c", "\u1112\u1161\u11ab")):
            for output in (composed, other):
                for preload in (composed, other):
                    r = holding("app.asar/%s/p.js" % output, preload="app.asar/%s/p.js" % preload)
                    with self.subTest(output=output, preload=preload):
                        if output == preload:
                            p.read_receipt(*packed(r))
                        else:
                            self.refused("paths", r)
        says = [x["says"] for x in p.RECEIPT["rules"] if x["id"] == "paths"][0]
        self.assertIn("the same characters, with nothing converted", says)

    def test_no_two_outputs_are_the_same_in_nfc(self):
        # spec: grammar.md "The recorded set", rule 6 -- at a creation they would be one name, though HFS+ has two files
        def holding(*outputs, preload="app.asar/preload.js"):
            r = copy.deepcopy(SAMPLE)
            for n, target in outputs:
                r["files"]["outputs"].append(dict({"path": RES + n}, **(
                    {"state": "linked", "target": target} if target else {"state": "copied", "sha256": SHA, "mode": "0644"})))
            r["files"]["outputs"].sort(key=lambda f: f["path"])
            r["configurations"]["creations"][0]["values"]["preload"] = {"provenance": "explicit", "value": preload}
            r["configurations"]["creations"].sort(key=c.canonical)
            return r
        for a, b, one in (("K", "\u212a", False), ("\u2260", "=\u0338", False), ("\u00e9", "e\u0301", True),
                          ("\U0002f800", "\u4e3d", False)):
            self.assertEqual(hfsnames.fold(a) == hfsnames.fold(b), one)
            for a, b in ((a, b), (b, a)):
                for outputs in ([(a + ".js", None), (b + ".js", None)],                 # two files
                                [("%s/p.js" % a, None), ("%s/p.js" % b, None)],         # the same file in two folders
                                [("%s/a.js" % a, None), ("%s/b.js" % b, None)],         # only the folders are the same
                                [("x/%s/y/a.js" % a, None), ("x/%s/z/b.js" % b, None)],
                                [(a, "preload.js"), (b, None)],                         # a link and a file
                                [(a, "node_modules"), (b + "/p.js", None)],             # a link and a folder
                                [(a, None), (b + "/p.js", None)]):                      # a file and a folder
                    with self.subTest(outputs):
                        self.refused("paths", holding(*[("app.asar/" + n, target) for n, target in outputs]))
            for names in (("%s/a.js" % a, "%s/b.js" % a), ("%s/a.js" % a, "x/%s/a.js" % b)):
                with self.subTest(names):
                    p.read_receipt(*packed(holding(*[("app.asar/" + n, None) for n in names])))

        # k and U+212A are neither one name on a disk nor the same in NFC, so a creation must not take one for the other
        content, kelvin = later(enforced), "app.asar/\u212a.js"
        for recorded_as, taken in (("app.asar/k.js", {"app.asar/k.js"}), (kelvin, {kelvin, "app.asar/K.js"})):
            r = holding(("app.asar/k.js", None), (kelvin, None), preload=recorded_as)
            p.read_receipt(*packed(r))
            for given in ("app.asar/k.js", "app.asar/K.js", kelvin):
                with self.subTest(recorded=recorded_as, given=given):
                    got = accepts(content, VERSION, "browser-window", {"preload": "/A/" + given}, set(), r)
                    self.assertEqual(got is not None, given in taken)

        says = [x["says"] for x in p.RECEIPT["rules"] if x["id"] == "paths"][0]
        for word in ("one name on a Mac's disk, or the same in NFC", "of another, or are the same in NFC, for any n"):
            self.assertIn(word, says)

    def test_the_combinations_of_one_record(self):
        flags = [x["name"] for x in d.version_row(p.CONTENT.table, VERSION)["preferences"] if x["types"] == ["boolean"]]

        def lists(kind, flagged, partitions=1, handlers=0, word="explicit"):
            r = whole()
            x = [x for x in r["configurations"]["creations"] if x["kind"] == kind][0]
            for n in flags[:flagged]:
                x["values"][n] = {"provenance": word, "value": [False, True]}
            for n in sorted(x["handlers"])[:handlers]:
                x["handlers"][n] = {"provenance": "explicit", "value": [False, True]}
            if partitions > 1:
                x["values"]["partition"] = {"provenance": "explicit", "value": sorted("p%d" % i for i in range(partitions))}
            r["configurations"]["creations"].sort(key=c.canonical)
            return r
        for kind in ("browser-window", "webview", "window-open"):
            for fine in ((12, 1), (9, 1, 3), (0, 4096), (1, 2048), (4, 32, 3)):
                with self.subTest(kind, fine=fine):
                    p.read_receipt(*packed(lists(kind, *fine)), with_vocabulary())
            for bad in ((13, 1), (10, 1, 3), (0, 4097), (1, 2049), (12, 2), (4, 33, 3)):
                with self.subTest(kind, bad=bad):
                    self.refused("records", lists(kind, *bad), with_vocabulary())
        # several values are always explicit, so a window's defaults alone can't get there: another rule refuses them first
        self.refused("provenance", lists("browser-window", 13, word="default(%s)" % VERSION), with_vocabulary())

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
        def noted(r):
            r["mode"] = "strict"
            [f.update(note="x") for f in r["findings"]]

        def edits(r, *pairs):
            one = r["adaptations"][0]
            r["adaptations"] = sorted((dict(one, original=dict(start=a[0], end=a[1]), output=dict(start=b[0], end=b[1])) for a, b in pairs),
                                      key=c.canonical)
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
                           lambda r: r["configurations"]["app"].update(switches={"provenance": "explicit", "value": ["lang", "x="]}),
                           lambda r: guest(r)["attributes"].update(plugins={"provenance": "enforced", "value": True}),
                           lambda r: guest(r)["attributes"].update(plugins={"provenance": "explicit", "value": None})],
            "records": [lambda r, n=n, v=v: site(r)["values"].update({n: {"provenance": w, "value": v}}) for w in (
                            "explicit", "default(%s)" % VERSION) for n, v in (
                            ("sandbox", "yes"), ("sandbox", None), ("webgl", None), ("partition", None), ("partition", True),
                            ("preload", False), ("enableBlinkFeatures", True))] + [
                        lambda r: site(r)["values"].update(sandbox={"provenance": "explicit", "value": ["yes", True]}),
                        lambda r: site(r)["values"].pop("sandbox"), lambda r: guest(r)["attributes"].pop("plugins"),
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
                      lambda r: output(r, addon).update(path=p.RECEIPT_PATH),
                      lambda r: site(r)["source"].update(path=RES + "app.asar/INDEX.html"),
                      lambda r: site(r)["source"].update(path=RES + "app.asar/nowhere.js"),
                      lambda r: site(r)["source"].update(path=RES + "app.asar/link"),
                      lambda r: site(r)["source"].update(path=RES + "de.lproj"),
                      lambda r: (site(r)["source"].update(path=RES + "app/index.html"), r["files"]["outputs"].append(
                          {"path": RES + "app", "state": "linked", "target": "app.asar"})),
                      lambda r: r["findings"][0]["places"][0].update(path=RES + "app.asar/MAIN.js"),
                      lambda r: r["files"]["outputs"].append(dict(output(r, addon), path=RES + "de.lproj/x")),
                      lambda r: (r["files"]["outputs"].append(dict(output(r, addon), path=RES + "other/x.js")),
                                 site(r)["values"].update(preload={"provenance": "explicit", "value": "other/x.js"})),
                      lambda r: output(r, RES + "app.asar/preload.js").update(original=RES + "app.asar/preload.js")] + [
                      lambda r, v=v: site(r)["values"].update(preload={"provenance": "explicit", "value": v}) for v in (
                          "/etc/passwd", "../x.js", "app.asar/gone.js", "app.asar/Preload.js", "app.asar/link", "de.lproj", "",
                          ["app.asar/gone.js", "app.asar/preload.js"])],
            "ranges": [lambda r: site(r)["source"].update(start=9, end=8), lambda r: site(r)["source"].update(start=9, end=9),
                       lambda r: r["adaptations"][0]["output"].update(start=9, end=8),
                       lambda r: (site(r)["source"].update(path=RES + "app.asar/main.js", start=3, end=9)),
                       lambda r: edits(r, ((0, 4), (0, 9)), ((3, 6), (9, 12))), lambda r: edits(r, ((0, 4), (0, 9)), ((4, 6), (8, 12))),
                       lambda r: edits(r, ((0, 4), (0, 9)), ((2, 2), (9, 12))), lambda r: edits(r, ((0, 4), (4, 6)), ((4, 8), (0, 4))),
                       lambda r: edits(r, ((0, 9), (0, 9)), ((2, 3), (9, 9)), ((9, 10), (9, 10))),
                       lambda r: (site(r)["source"].update(path=RES + "app.asar/main.js", start=0, end=9),
                                  r["adaptations"][0]["original"].update(start=4, end=4))],
            "support": [lambda r: [f for f in r["findings"] if "id" in f][0].update(outcome="supported"),
                        lambda r: [f for f in r["findings"] if "id" in f][0].update(outcome="supported", status="unavailable"),
                        lambda r: (noted(r), [f for f in r["findings"] if "candidates" in f][0].update(note=None)),
                        lambda r: (noted(r), [f for f in r["findings"] if f["outcome"] == "unsupported"][0].update(note=None))],
            "vocabulary": [lambda r: r["adaptations"][0].update(world="page"), lambda r: r["adaptations"][0]["output"].update(end=0),
                           lambda r: r["adaptations"][0]["original"].update(end=5)],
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

    def test_edits_beside_each_other_are_fine(self):
        for pairs in ((((0, 4), (0, 9)), ((4, 6), (9, 10))), (((3, 4), (4, 6)), ((4, 9), (6, 9)))):
            r = whole()
            one = r["adaptations"][0]
            r["adaptations"] = sorted((dict(one, original=dict(start=a[0], end=a[1]), output=dict(start=b[0], end=b[1]))
                                       for a, b in pairs), key=c.canonical)
            adapted_findings(r)
            p.read_receipt(*packed(r), with_vocabulary())

    def test_what_may_be_null(self):
        r = whole()
        r["input"]["bundle"]["version"] = None
        r["mode"] = "strict"
        for f in r["findings"]:
            if f["outcome"] in ("unresolved", "unsupported"):
                f["note"] = "x"
        r["findings"].sort(key=c.canonical)
        p.read_receipt(*packed(r), with_vocabulary())
        r["input"]["electron"]["node"] = None
        self.refused("shape", r)

    def test_an_edit_beside_a_record_is_fine(self):
        for edit, start, end in (((0, 4), 4, 9), ((0, 4), 5, 9), ((9, 12), 4, 9)):
            r = whole()
            r["adaptations"][0]["original"] = dict(zip(("start", "end"), edit))
            adapted_findings(r)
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
    {"kind": "entry-used", "entry": "api:app", "status": None},
    {"kind": "failure", "entry": "cap:opaque-electron-use", "failure": "error"},
    {"kind": "failure", "entry": "api:crashReporter.addExtraParameter@main", "failure": "ignored"},
    {"kind": "launch-switches", "count": 1, "refused": True},
    {"kind": "adaptation-withdrawn", "entry": "test-entry", "refused": True},
    {"kind": "launch-switches", "count": 2, "refused": False},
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
    "requirement-refused": [{"requirement": "Contents/Resources/a.node"}, {"addon": 2}],
    "status-worse": [{"now": "full"}, {"now": "partial"}, {"before": None}],
    "entry-used": [{"status": "full"}, {"entry": "api:app.noSuchThing"}],
    "failure": [{"failure": "degrade"}, {"text": "Error: x"}],
    "sync-unanswered": [{"count": 0}, {"channel": "save"}, {"origin": "https://example.com"}],
    "late-message-refused": [{"message": "save-document"}, {"count": -1}, {"channel": "save"}],
    "lines-dropped": [{"count": 0}, {"count": True}],
    "adaptation-withdrawn": [{"entry": "unheard-of"}, {"entry": "api:app"}, {"refused": None}, {"note": "x"}],
    "launch-switches": [{"count": 0}, {"refused": None}, {"switch": "proxy-server"}, {"value": "x"}],
    "outside-preload": [{"path": "/Users/someone/p.js"}],
    "launched": [{"mode": "utility"}, {"cxx_runtime": "22"}, {"snapshot": None}, {"node_major_differs": 1},
                 {"libnode": "/usr/local/mavergreen/node24/lib/libnode.137.dylib"}],
    "unclean-end": [{"signal": 9}, {"pid": 1}],
    "unrecorded": [{"fuses": ["RunAsNode"]}, {"fuses": [], "preferences": []}, {"preferences": []}],
}


class Observation(unittest.TestCase):
    def read(self, value, **more):
        return p.read_line(c.canonical(value) + b"\n", with_vocabulary(), **more)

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
        unknown = set()
        self.read(new, unknown=unknown)
        self.assertEqual(unknown, {"api:app.somethingNew"})
        old = set()
        self.read(line(GOOD[0]), unknown=old)
        self.assertEqual(old, set())
        new["event"]["entry"] = "not an id"
        self.refused(new)

    def test_a_line_holds_only_what_it_may(self):
        # spec: Drydock's amendment 10, D -- digests, times, versions, counts, and names from the schema or the content;
        #       and amendment 11, D, a true or false
        types = p.OBSERVATION["types"]
        free = {n for n, t in types.items() if t["type"] in ("string", "integer", "scalar", "path", "ranges")}
        self.assertEqual(free, {"sha256", "time", "version-text", "product-release", "interface", "revision", "modules-version", "count"})
        for n in ("sha256", "time", "version-text", "product-release"):
            for text in ("a page's title", "/Users/someone", "https://example.com", "channel:save", "example.com", "save-file"):
                self.assertIsNone(re.fullmatch(types[n]["pattern"], text), "%s takes %s" % (n, text))

    def test_the_longest_line_is_within_its_limit(self):
        names = sorted(p.CONTENT.known.sets["preference"])
        n = len(c.canonical(line(dict(REFUSAL, preferences=names), webkit="9" * 64,
                                 node={"version": "9" * 64, "modules": 99999}))) + 1
        self.assertLess(n, p.OBSERVATION["limits"]["bytes"])
        with self.assertRaisesRegex(s.Refused, "^file: "):
            self.read(line(GOOD[0], webkit="9" * p.OBSERVATION["limits"]["bytes"]))


if __name__ == "__main__":
    unittest.main()
