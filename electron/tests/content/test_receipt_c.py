# platform: host-agnostic -- python3, and the accept_cli that tests/electron/accept-c.sh builds, named by ACCEPT_CLI
# spec: electron/content/receiptlib.py -- the C reads a receipt, and judges it at launch, with the
#       verdict and the rule of the reference: over the reference's own fixtures, over receipts with random damage, and over
#       random popups and guests
#   usage: ACCEPT_CLI=PROGRAM python3 test_receipt_c.py [TestCase...]
#          SHARD=N/M runs that part of the random receipts; without it, all of them
#          SMALL_CLI names a build with small limits, for Limits
import ast
import collections
import contextlib
import copy
import itertools
import json
import os
import random
import re
import sys
import unicodedata
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE]
import test_accept_c as a  # noqa: E402
import receipts  # noqa: E402
import test_receipt as tr  # noqa: E402
import test_node_and_vocabulary as tn  # noqa: E402
import variant  # noqa: E402

p, c, d, s = receipts.p, receipts.c, receipts.d, receipts.p.s
SEED, DAMAGED, POPUPS, EDITS, NODES = 20261226, 12000, 2000, 12000, 6000
packed = receipts.packed


def readable(receipt):
    """RECEIPT, with each value that a test left unresolved as a receipt has it."""
    r = copy.deepcopy(receipt)
    for x in r["configurations"]["creations"]:
        x["values"] = {n: {"provenance": "unresolved", "value": None} if v["value"] is d.UNRESOLVED else v for n, v in x["values"].items()}
    return r


# spec: EHNames.h, EHNameSame -- the names in these tests whose NFC is the same and that the C tells apart, each with one that it
# may as well be: it has another NFC, and nothing else is different for a reader
TOLD_APART = {("\U0002f800", "\u4e3d"): "\U0002f7fd"}


class Beside(a.Mirror):
    """The C beside the functions of receiptlib.py. Each is given what the reference was, and its verdict is compared."""

    def __init__(self):
        super().__init__()
        self.opened, self.told, self.unread, self.preferences = {}, collections.Counter(), [], collections.Counter()
        self.beside = {}            # what was last put beside the content of each directory

    @staticmethod
    def files(content):
        """CONTENT's files, by the names that Mirror.content takes. The reference takes C from one file, and the C reader wants it
        in each."""
        return {n[:-5].replace("-", "_"): dict(x, content=content.revision) if "content" in x else x for n, x in content.files.items()}

    def open(self, content, requirements=None):
        """Opens the same content in C, with the capabilities and the vocabulary that CONTENT, a reference's, has."""
        requirements = dict(requirements or content.files["requirements.json"], content=content.revision)
        own = {x["name"]: x for x in requirements["capabilities"]}
        requirements["capabilities"] = [own.get(n) or {"meaning": "x", "name": n, "test": "recaulk:tests/x.js#capability"}
                                        for n in sorted(content.known.sets["capability"] | set(own))]
        vocabulary = {"content": content.revision, "entries": [content.entries[n] for n in sorted(content.entries)], "interface": 1}
        if id(content) in self.opened:
            _, self.key = self.opened[id(content)]
            got = self.ask("content", directory=self.directories[self.key])
        else:
            got = self.content(True, built_in=False, **self.files(content))
        if not got["ok"]:
            # one that a test only made to be read beside
            with contextlib.suppress(c.ContentError):
                variant.validated(lambda new: new.update(content.files))
                raise AssertionError(got)
            self.skipped["a content that its builder refuses"] += 1
            return False
        self.opened[id(content)] = content, self.key        # it is kept, so that no other gets its id
        put = c.canonical([requirements, vocabulary])
        if self.beside.get(self.key) != put:
            got = self.ask("beside", requirements=requirements, vocabulary=vocabulary)
            assert got["ok"], got
            self.beside[self.key] = put
        return True

    def read(self, receipt):
        """Whether the C has RECEIPT, a value, open. The tests judge some that no reader takes."""
        if readable(receipt) != receipt:
            self.skipped["judged, though it has a value that no JSON has"] += 1
            return False
        data, checksum = packed(receipt)
        got = self.ask("receipt", hex=data.hex())
        if not got["ok"]:
            self.skipped["judged, though both readers refuse it"] += 1
            self.unread.append(got["why"])
            try:
                p.read_receipt(data, checksum, self.now)
            except s.Refused:
                return False
            raise AssertionError(got)
        return True

    def ask_read_receipt(self, data, checksum, content=p.CONTENT, schema=p.RECEIPT):
        if schema is not p.RECEIPT:
            self.skipped["a schema with other limits"] += 1
            return None
        if not self.open(content):
            return None
        if checksum == (a.sha(data) + "\n").encode("ascii"):
            return self.ask("receipt", hex=data.hex())
        resources = os.path.join(a.tempfile.mkdtemp(dir=a.TEMP), "Some.app", "Contents", "Resources")
        os.makedirs(os.path.join(resources, "drydock-electron"))
        for name, text in (("receipt.json", data), ("receipt.json.sha256", checksum)):
            with open(os.path.join(resources, "drydock-electron", name), "wb") as f:
                f.write(text)
        return self.ask("open", resources=resources)

    def ask_check_configurations(self, r, content=p.CONTENT):
        """No edit or capability has a part in the rule, so one that CONTENT doesn't have goes."""
        self.now = content
        if any(x["entry"] not in content.entries for x in r["adaptations"]):
            r = dict(r, adaptations=[], findings=[f for f in r["findings"] if f["outcome"] != "will-adapt"],
                     requirements=dict(r["requirements"], capabilities=[]))
        return self.ask("configurations") if self.open(content) and self.read(r) else None

    def ask_check_presented(self, r, requirements, real):
        self.now = p.CONTENT
        self.open(p.CONTENT, requirements)
        return self.ask("presented", node=real.get("process.versions.node"), osRelease=real.get("os.release"),
                        systemVersion=real.get("process.getSystemVersion")) if self.read(r) else None

    def ask_check_node(self, r, real):
        return self.ask("node", node=real.get("process.versions.node")) if self.judged(r, p.CONTENT) else None

    def judged(self, r, content):
        """Whether the C has R open, for a launch rule that no output, load_before, note or order of R has a part in. The tests change those
        with less care than a reader takes them."""
        r = copy.deepcopy(r)
        there = {f["path"]: f for f in r["files"]["outputs"]}
        for x in r["requirements"]["node"]:
            there.setdefault(x["path"], dict(there[receipts.MAIN], path=x["path"], state="copied"))
        r["files"]["outputs"] = [there[n] for n in sorted(there)]
        for f in r["findings"]:
            f["note"] = f["note"] or "x"
        for x in (r["findings"], r["adaptations"]):
            x.sort(key=c.canonical)
        r["requirements"]["node"].sort(key=lambda x: x["path"])
        addons = {x["path"] for x in r["requirements"]["node"]}
        r["files"]["load_before"] = [x for x in r["files"]["load_before"] if x["addon"] in addons]
        self.now = content
        return self.open(content) and self.read(r)

    def ask_check_statuses(self, r, content=p.CONTENT):
        return self.ask("statuses") if self.judged(r, content) else None

    def ask_check_withdrawn(self, r, content=p.CONTENT):
        """The rule looks at the names of the entries alone, so each edit gets a place of its own, and a finding, and C is 0."""
        r = dict(copy.deepcopy(r), content=0)
        r["findings"] = [dict(f, content=0) for f in r["findings"] if f["outcome"] != "will-adapt"]
        for n, x in enumerate(r["adaptations"]):
            x["original"] = x["output"] = {"start": 10 ** 6 + 20 * n, "end": 10 ** 6 + 20 * n + 9}
            r["findings"].append({"id": content.entries[x["entry"]]["implements"][0], "outcome": "will-adapt", "status": "unverified", "content": 0,
                                  "note": None, "places": [dict(x["original"], path=x["path"])]})
        return self.ask("withdrawn") if self.judged(r, content) else None

    @staticmethod
    def node(major, embedding, library):
        """A Node that is installed, as the loader reads it: a library whose plist isn't right couldn't be read."""
        plist = library if isinstance(library, dict) else {}
        product, version = [plist.get(n) if isinstance(plist.get(n), str) else None for n in ("product", "version")]
        return {"major": major, "embedding": None if embedding is None else json.dumps(embedding).encode("ascii").hex(), "product": product, "version": version}

    def ask_check_installed(self, node, embedding, library):
        self.open(p.CONTENT, dict(p.CONTENT.files["requirements.json"], node=[node]))
        return self.ask("installed", installed=[self.node(p.major(node), embedding, library)])

    def ask_choose_node(self, nodes, r, installed):
        if not self.judged(r, p.CONTENT):
            return None
        self.open(p.CONTENT, dict(p.CONTENT.files["requirements.json"], node=sorted(nodes, key=c.canonical)))
        return self.ask("chosen", installed=[self.node(n, *x) for n, x in installed.items()])

    def whole(self, content, name, data):
        """Opens CONTENT with DATA, bytes, as its file NAME. The content's own number is in the others."""
        files = dict({n: c.canonical(x) for n, x in variant.BASE.items()}, **{
            n.replace("_", "-") + ".json": c.canonical(x) for n, x in self.files(content).items()})
        files[name] = data
        m = json.loads(files.pop("content.json"))
        m["files"] = {n: a.sha(b) for n, b in files.items()}
        m["defaults_table"]["sha256"] = m["files"]["defaults-table.json"]
        where = a.tempfile.mkdtemp(dir=a.TEMP)
        for n, b in dict(files, **{"content.json": c.canonical(m)}).items():
            with open(os.path.join(where, n), "wb") as f:
                f.write(b)
        got = self.ask("content", directory=where)
        # the C names the file first, and says less of what every file of the content has
        got["why"] = got["why"].partition(": ")[2] if got["why"].startswith(name + ": ") else got["why"]
        return got

    def ask_read_requirements(self, x, content=p.CONTENT):
        return self.whole(content, "requirements.json", c.canonical(x))

    def ask_read_vocabulary(self, data, content=p.CONTENT):
        return self.whole(content, "vocabulary.json", data)

    @contextlib.contextmanager
    def watching(self):
        """In place of the reference's functions, for as long as a test runs."""
        inside = []

        def wrap(name):
            real, ask = getattr(p, name), getattr(self, "ask_" + name)

            def both(*args, **more):
                if inside:
                    return real(*args, **more)
                inside.append(name)
                try:
                    result = error = None
                    try:
                        result = real(*args, **more)
                    except (s.Refused, c.ContentError) as e:
                        error = e
                    got = ask(*args, **more)
                    if got is not None:
                        self.same(name, result, self.known(*(args + (p.CONTENT,))[:3], error) if name == "read_receipt" else error, got)
                    if error:
                        raise error
                    return result
                finally:
                    inside.pop()
            return mock.patch.object(p, name, both)
        with contextlib.ExitStack() as every:
            for name in WATCHED:
                every.enter_context(wrap(name))
            yield

    def known(self, data, checksum, content, error):
        """What the C should say of a receipt of which the reference says ERROR: that, or what the reference says of it with the
        stand-in for a name of TOLD_APART. Only a receipt that has both names of a pair is looked at so."""
        for (x, y), other in TOLD_APART.items():
            if not (str(error).startswith("paths: one path is spelled ") and x.encode() in data and y.encode() in data):
                continue
            renamed = data.replace(x.encode(), other.encode())
            try:
                p.read_receipt(renamed, (a.sha(renamed) + "\n").encode("ascii") if checksum == (a.sha(data) + "\n").encode("ascii") else checksum, content)
                now = None
            except s.Refused as e:
                now = e
            if str(now) != str(error):
                self.told[ascii(x)] += 1
                return now
        return error

    def same(self, name, result, error, got):
        assert got["ok"] == (error is None), (name, "the reference: %s" % error, got)
        if error:
            rule = str(error).split(":")[0] if isinstance(error, s.Refused) else "file"
            # the C looks at a content file's own numbers first, whatever else is wrong with it
            own = name.startswith("read_") and re.match(r"(requirements|vocabulary)\.json is not of I = ", got["why"])
            if not own and (name not in ("read_requirements", "read_vocabulary") or rule in ("nodes", "entries", "worlds", "shape")):
                assert got["why"].startswith(rule + ": "), (name, "the reference: %s" % error, got)
            self.refusals[rule] += 1
            if name == "check_configurations":
                named = re.fullmatch(r"configurations: a ([a-z-]+) at .* is [a-z]+: (\[.*\])", str(error))
                assert got["kind"] == named[1] if named else got["kind"], (name, "the reference: %s" % error, got)
                if named:
                    known = {x["name"] for x in self.now.files["preferences.json"]["preferences"]}
                    assert got["preferences"] == [n for n in ast.literal_eval(named[2]) if n in known], (name, "the reference: %s" % error, got)
                    self.preferences[len(got["preferences"])] += 1
        elif name == "check_configurations":
            assert got["kind"] is got["preferences"] is None, got
        elif name == "check_node":
            assert got["differs"] == result, (result, got)
        elif name == "check_withdrawn":
            assert got["names"] == result, (result, got)
        elif name == "check_statuses":
            assert [(x["entry"], x["before"], x["now"]) for x in got["worse"]] == result, (result, got)
        elif name == "choose_node":
            assert got["major"] == p.major(result), (result, got)
        self.agreed = getattr(self, "agreed", 0) + 1


# The functions of receiptlib.py that the C has
WATCHED = ("read_receipt", "check_configurations", "check_presented", "check_node", "check_statuses", "check_withdrawn", "check_installed",
           "choose_node", "read_requirements", "read_vocabulary")


class Reference(unittest.TestCase):
    def test_the_cases_of_the_schemas(self):
        """Every case of test_receipt.py and test_node_and_vocabulary.py, with the C beside the reference."""
        m, silent = Beside(), []

        def flat(suite):
            for x in suite:
                yield from flat(x) if isinstance(x, unittest.TestSuite) else (x,)
        for case in [x for module in (tr, tn) for x in flat(unittest.defaultTestLoader.loadTestsFromModule(module))]:
            before, result = m.asked, unittest.TestResult()
            with m.watching():
                case.run(result)
            for _, trace in result.failures + result.errors:
                with self.subTest(case.id()):
                    self.fail(trace)
            if m.asked == before:
                silent.append(case.id().partition(".")[2])
        m.cli.close()
        print("test_receipt and test_node_and_vocabulary: %d requests of the C; same verdicts: %d; refusals: %s; not asked: %s; cases without the C: %s" % (
            m.asked, m.agreed, dict(m.refusals), dict(m.skipped), silent), file=sys.stderr)
        self.assertGreater(m.agreed, 400)
        # a comparison that is passed over only because no reader takes the receipt would hide a rule that nothing holds
        self.assertEqual(m.unread, [])
        self.assertEqual(m.told, {"'\\U0002f800'": 14}, "told apart")
        rules = {x["id"] for f in (p.RECEIPT, p.REQUIREMENTS, p.VOCABULARY) for x in f["rules"] if x["when"] == "reading"} | {
            "configurations", "presented", "node", "statuses", "withdrawn", "installed", "chosen"}
        self.assertEqual(set(m.refusals), rules, "a rule that never refused in both")


def walk(value, where=()):
    """Each (holder, key) of VALUE."""
    for n in list(value) if isinstance(value, dict) else range(len(value)) if isinstance(value, list) else ():
        yield value, n
        yield from walk(value[n])


class Damaged(unittest.TestCase):
    """Whole receipts that were changed in one place or some."""

    def setUp(self):
        if self._testMethodName not in ("test_random_damage", "test_random_links") and os.environ.get("SHARD", "1/1").split("/")[0] != "1":
            self.skipTest("the first part has it")
        self.m, self.content = Beside(), tr.with_vocabulary()
        self.addCleanup(self.m.cli.close)
        self.found = collections.Counter()

    def both(self, r):
        data, checksum = packed(r)
        error = None
        try:
            p.read_receipt(data, checksum, self.content)
        except s.Refused as e:
            error = e
        try:
            self.m.same("read", None, self.m.known(data, checksum, self.content, error), self.m.ask_read_receipt(data, checksum, self.content))
        except AssertionError as e:
            self.fail("%s\n%s" % (e, data.decode("utf-8")[:200]))
        self.found[str(error).split(":")[0] if error else "taken"] += 1
        return error is None

    def test_every_field(self):
        """Each field in turn is missing, of another type, null, or beside a field that is not known."""
        whole = tr.whole()
        self.assertTrue(self.both(whole))
        for n in range(len(list(walk(whole)))):
            for how in ("missing", "null", "strange", "more"):
                r = copy.deepcopy(whole)
                holder, key = list(walk(r))[n]
                if how == "missing":
                    del holder[key]
                elif how == "more":
                    if not isinstance(holder[key], dict):
                        continue
                    holder[key]["strange"] = 1
                else:
                    holder[key] = None if how == "null" else {"strange": 1}
                with self.subTest(n, how=how, key=key):
                    self.both(r)
        print("every field: %s" % dict(self.found), file=sys.stderr)
        self.assertGreater(self.found["shape"], 1400)

    def damage(self, r, rng):
        places = list(walk(r))
        holder, key = rng.choice(places)
        v, how = holder[key], rng.randrange(8)
        if how == 7 and rng.randrange(4) or how == 3 and isinstance(holder, dict) and rng.randrange(4):
            how = 0         # the shape refuses nearly every one of these
        alike = [h[k] for h, k in places if type(h[k]) is type(v) and (not isinstance(key, str) or k == key or rng.randrange(6) == 0)]
        if how < 3:
            holder[key] = copy.deepcopy(rng.choice(alike))
        elif how == 3:
            del holder[key]
        elif how == 4 and isinstance(v, str):
            at = rng.randrange(len(v) + 1)
            holder[key] = v[:at] + rng.choice(["/", ".", "..", "-", "0", "A", "\u00e9", "\u200c", "=", ":", "../"]) + v[at + rng.randrange(2):]
        elif how == 4 and isinstance(v, int) and not isinstance(v, bool):
            holder[key] = v + rng.choice([-1, 1, 5, -v, 2 ** 40])
        elif how == 5 and isinstance(holder, list):
            holder.insert(rng.randrange(len(holder) + 1), copy.deepcopy(rng.choice(holder)))
        elif how == 6 and isinstance(v, str):
            holder[key] = v.swapcase()
        else:
            holder[key] = rng.choice([None, True, False, 0, 1, "", "x", [], {}, "app.asar/preload.js", receipts.MAIN])

    @staticmethod
    def sort(r):
        """In the schema's order, where that can be told, so that damage goes further than the shape."""
        with contextlib.suppress(Exception):
            for x in (r["adaptations"], r["findings"], r["configurations"]["creations"]):
                x.sort(key=c.canonical)
            r["files"]["outputs"].sort(key=lambda f: f["path"])

    def test_a_guests_attributes(self):
        """spec: defaultslib.check_guest_attributes -- each value beside each provenance, of one of each kind"""
        for name in ("plugins", "partition", "webpreferences"):
            for value in (None, True, False, "", "x", [None, "x"], ["", "x"], [True, None], [False, True], ["x", "y"]):
                for word in ("explicit", "unresolved", "enforced", "default(%s)" % tr.VERSION):
                    r = tr.whole()
                    guest = [x for x in r["configurations"]["creations"] if x["kind"] == "webview"][0]
                    guest["attributes"][name] = {"provenance": word, "value": sorted(value, key=c.canonical) if isinstance(value, list) else value}
                    self.sort(r)
                    with self.subTest(name, value=value, word=word):
                        self.both(r)
        self.assertGreater(self.found["records"], 5)
        self.assertGreater(self.found["taken"], 8)

    def test_a_popup_that_the_handler_denies(self):
        """spec: Drydock's amendment 11 -- it has no record, and a finding on cap:window-open whose note says what was judged"""
        r = copy.deepcopy(receipts.SAMPLE)
        r["mode"] = "strict"
        r["configurations"]["creations"] = [x for x in r["configurations"]["creations"] if x["kind"] != "window-open"]
        for f in r["findings"]:
            f["note"] = f["note"] or "x"
        told = [f for f in r["findings"] if "id" in f][0]
        r["findings"].append(dict(told, id="cap:window-open", outcome="unsupported", status="full", note="The handler denies it."))
        self.sort(r)
        self.assertTrue(self.both(r))
        content = tr.later(tr.enforced)
        self.assertEqual(p.check_configurations(r, content), None)
        self.assertEqual(self.m.ask_check_configurations(r, content), {"ok": True, "why": "", "kind": None, "preferences": None})
        [f for f in r["findings"] if f["note"] == "The handler denies it."][0]["note"] = None
        self.sort(r)
        self.assertFalse(self.both(r))

    def test_an_item_given_twice(self):
        whole, tried = tr.whole(), 0
        for n, (holder, key) in enumerate(list(walk(whole))):
            if isinstance(holder[key], list) and holder[key]:
                r = copy.deepcopy(whole)
                there, _ = list(walk(r))[n]
                there[key].insert(0, copy.deepcopy(there[key][0]))
                tried += 1
                with self.subTest(key, n=n):
                    self.assertEqual(self.both(r), key == "images")     # an order that means something
        self.assertGreater(tried, 15)

    def test_a_place_with_nothing_in_it(self):
        r = tr.whole()
        place = [f for f in r["findings"] if f["places"]][0]["places"][0]
        place["end"] = place["start"]
        self.sort(r)
        self.assertFalse(self.both(r))
        self.assertEqual(self.found, {"ranges": 1})

    def test_a_preload_is_compared_as_recorded(self):
        """spec: grammar.md "The recorded set", rule 4 -- though its provenance is a default, and though C is later"""
        def only(files):
            tr.enforced(files)
            for x in files["classes.json"]["classes"]:
                x["fixtures"] = x["fixtures"] if x["id"] == "A2-no-preload" else {"negative": [], "positive": []}
        content = tr.later(only)
        for runtime in (content, tr.next_content(content)):
            for kind in ("browser-window", "window-open"):
                for value in (None, "app.asar/preload.js"):
                    r = copy.deepcopy(receipts.SAMPLE)
                    r["configurations"]["creations"] = [x for x in r["configurations"]["creations"] if x["kind"] == kind]
                    r["configurations"]["creations"][0]["values"]["preload"] = {"provenance": "default(%s)" % tr.VERSION, "value": value}
                    error = None
                    try:
                        p.check_configurations(r, runtime)
                    except s.Refused as e:
                        error = e
                    with self.subTest(kind, value=value):
                        self.m.same("check_configurations", None, error, self.m.ask_check_configurations(r, runtime))
                        self.assertEqual(error is None, value is None)

    def outputs(self, *paths, **originals):
        """The sample, with these files more in its payload."""
        r = copy.deepcopy(receipts.SAMPLE)
        main = [f for f in r["files"]["outputs"] if f["path"] == receipts.MAIN][0]
        for x in paths:
            r["files"]["outputs"].append(dict(main, path=tr.RES + x, **originals))
        self.sort(r)
        return r

    def test_a_directory_is_spelled_in_one_way(self):
        """spec: receipt-schema.json, rule paths -- names in an ASAR tell cases apart, and the disk doesn't"""
        for paths, fine in ((("app.asar/Lib/a.js", "app.asar/Lib/b.js"), True), (("app.asar/Lib/a.js", "app.asar/lib/b.js"), False),
                            (("app.asar/lib/a.js", "app.asar/LIB/b.js", "app.asar/lib/c.js"), False), (("App.asar/x.js",), False),
                            (("app.asar/\u00e9/a.js", "app.asar/\u00e9/b.js"), True), (("app.asar/\u00e9/a.js", "app.asar/e\u0301/b.js"), False),
                            (("app.asar/z/a/b/c.js", "app.asar/z/A/b/d.js"), False), (("app.asar/z/a/b/c.js", "app.asar/z/a/B/d/e.js"), False),
                            (("app.asar/l\u200cib/a.js", "app.asar/lib/b.js"), False), (("app.asar/lib/a.js", "app.asar/lib2/b.js"), True),
                            (("app.asar/lib/A.js", "app.asar/lib/b/a.js"), True), (("app.asar/ss/a.js", "app.asar/\u00df/b.js"), True)):
            with self.subTest(paths):
                self.assertEqual(self.both(self.outputs(*paths)), fine)
        # an original is as the ASAR has it
        self.assertTrue(self.both(self.outputs("app.asar/lib/a.js", original=tr.RES + "APP.asar/LIB/a.js")))

    def lists(self, kind="browser-window", provenance="explicit", handlers=0, flags=(), partitions=0):
        """The sample, whose creation of KIND may have any of these values."""
        r = copy.deepcopy(receipts.SAMPLE)
        x = [x for x in r["configurations"]["creations"] if x["kind"] == kind][0]
        for n in sorted(x["handlers"])[:handlers]:
            x["handlers"][n] = {"provenance": "explicit", "value": [False, True]}
        for n in flags:
            x["values"][n] = {"provenance": provenance, "value": [False, True]}
        if partitions:
            x["values"]["partition"] = {"provenance": "explicit", "value": ["p%04d" % n for n in range(partitions)]}
        self.sort(r)
        return r

    def test_how_many_combinations_a_record_may_have(self):
        """spec: receipt-schema.json, rule records"""
        types = {x["name"]: x["types"] for x in d.version_row(p.CONTENT.table, tr.VERSION)["preferences"]}
        flags = sorted(n for n, x in types.items() if x == ["boolean"])
        self.assertGreater(len(flags), 13)
        for kind in ("browser-window", "window-open"):
            for given, fine in (({"partitions": 4096}, True), ({"partitions": 4097}, False), ({"flags": flags[:12]}, True), ({"flags": flags[:13]}, False),
                                ({"flags": flags[:9], "handlers": 3}, True), ({"flags": flags[:9], "handlers": 3, "partitions": 2}, False),
                                ({"handlers": 3, "partitions": 512}, True), ({"handlers": 3, "partitions": 513}, False)):
                with self.subTest(kind, given=given):
                    self.found.clear()
                    self.assertEqual(self.both(self.lists(kind, **given)), fine)
                    self.assertEqual(dict(self.found), {"taken" if fine else "records": 1})
        # a value that is a default is never several, so no window's defaults come to a number of combinations
        self.found.clear()
        self.assertFalse(self.both(self.lists(provenance="default(%s)" % tr.VERSION, flags=flags[:13])))
        self.assertEqual(self.found, {"provenance": 1})

    def test_as_many_combinations_as_a_record_may_have_are_judged_at_launch(self):
        content = tr.later(tr.every_kind)
        r = self.lists(partitions=4096)
        p.read_receipt(*packed(r), content)
        p.check_configurations(r, content)
        self.assertEqual(self.m.ask_check_configurations(r, content), {"ok": True, "why": "", "kind": None, "preferences": None})

    def test_a_chain_of_links(self):
        """platform: MAXSYMLINKS is 32 on 10.9 (sys/param.h)"""
        for n, fine in ((32, True), (33, False)):
            r = copy.deepcopy(receipts.SAMPLE)
            r["files"]["outputs"] += [{"path": tr.RES + "zz/%02d" % i, "state": "linked", "target": "%02d" % (i + 1) if i + 1 < n else "../app.asar"}
                                      for i in range(n)]
            self.sort(r)
            with self.subTest(n):
                self.assertEqual(self.both(r), fine)

    def test_an_edit_in_a_source_that_another_is_in(self):
        for start, end, fine in ((50, 60, False), (12, 14, False), (100, 110, True), (0, 5, False)):
            r = tr.whole()
            one = r["configurations"]["creations"][0]
            r["configurations"]["creations"] = [dict(copy.deepcopy(one), source={"path": receipts.MAIN, "start": x, "end": y})
                                                for x, y in ((0, 100), (10, 20))]
            r["adaptations"][0].update(original={"start": start, "end": end}, output={"start": 0, "end": 9})
            [f.update(places=[{"path": receipts.MAIN, "start": start, "end": end}]) for f in r["findings"] if f["outcome"] == "will-adapt"]
            self.sort(r)
            self.found.clear()
            with self.subTest(start):
                self.assertEqual(self.both(r), fine)
                self.assertEqual(dict(self.found), {"taken" if fine else "ranges": 1})

    def test_random_links(self):
        """Payloads with links, some to each other, and preloads by every way in: what the runtime would name them."""
        main = [f for f in receipts.SAMPLE["files"]["outputs"] if f["path"] == receipts.MAIN][0]
        names = ["a", "A", "b", "\u00e9", "e\u0301", "app.asar", "App.asar", "app.asar.unpacked", "app"]
        shard, shards = (int(n) for n in os.environ.get("SHARD", "1/1").split("/"))
        taken = [0, 0]
        # the later ones have names that are the same in NFC, and that HFS+ has as two or the C tells apart
        pairs = ["K", "\u212a", "\u2260", "=\u0338", "\U0002f800", "\u4e3d", "k"]
        others = names[:2] + names[5:] + pairs
        for n in range(shard - 1, 6000, shards):
            rng = random.Random("%d.%d" % (SEED, n))
            if n >= 3000:
                names = others
            r = copy.deepcopy(receipts.SAMPLE)
            r["files"]["outputs"] = [f for f in r["files"]["outputs"] if f["state"] != "directory"]
            preload = rng.choice(["app", "app.asar", "app.asar", "app.asar.unpacked", "App.asar"])
            for _ in range(rng.randrange(1, 3)):
                preload += "/" + rng.choice(names)
            files, links = set(), {}
            for _ in range(rng.randrange(1, 4)):
                files.add("/".join(rng.choice(names) for _ in range(rng.randrange(1, 4))))
            for _ in range(rng.randrange(1, 4)):
                at = "/".join(rng.choice(names) for _ in range(rng.randrange(1, 3)))
                target = [rng.choice(names) for _ in range(rng.randrange(1, 3))]
                links[at] = "/".join([".."] * rng.choice([0, 0, 1, 2]) + rng.choice([[], [], ["Resources"], ["."]]) + target)
            if rng.randrange(2):        # a file that the preload is likely to lead to
                files.add("/".join([rng.choice(list(links.values()) + ["app.asar"]).lstrip("./"), preload.split("/")[-1]]).lstrip("/"))
            # a path that is under another, or is there twice, is nearly always refused, and other tests have those
            for x in sorted(files | set(links)):
                key = p.hfsnames.fold_path(x)
                at = [p.hfsnames.fold_path(f["path"][len(tr.RES):]) for f in r["files"]["outputs"] if f["path"].startswith(tr.RES)]
                if any(key[:len(i)] == i or i[:len(key)] == key for i in at) and rng.randrange(20):
                    continue
                # and so is a directory that is spelled in two ways
                spelled = x.split("/")
                for count in range(1, len(spelled) + 1) if rng.randrange(20) else ():
                    for f in r["files"]["outputs"]:
                        there = f["path"].split("/")[2:2 + count]
                        if f["path"].startswith(tr.RES) and any([key(i) for i in there] == [key(i) for i in spelled[:count]] for key in (
                                p.hfsnames.fold, lambda i: unicodedata.normalize("NFC", i))):
                            spelled[:count] = there
                path = tr.RES + "/".join(spelled)
                r["files"]["outputs"].append({"path": path, "state": "linked", "target": links[x]} if x in links else dict(main, path=path))
            for x in r["configurations"]["creations"]:
                x["values"]["preload"] = {"provenance": "explicit", "value": preload}
            self.sort(r)
            with self.subTest(n, preload=preload, links=links, files=sorted(files)):
                taken[n >= 3000] += self.both(r)
        print("random links: %s; told apart: %s" % (dict(self.found), dict(self.m.told)), file=sys.stderr)
        self.assertGreater(min(taken), 40 // shards)

    def test_names_between_two_that_are_the_same_in_nfc(self):
        """Characters that sort before "/" don't come between a file and what would be under it"""
        for names in (("K", "K!", "\u212a/a"), ("\u212a", "K !", "K-/a", "K./a", "K/a"), ("K/z", "K!/z", "K0/z", "\u212a/a")):
            r = copy.deepcopy(receipts.SAMPLE)
            main = [f for f in r["files"]["outputs"] if f["path"] == receipts.MAIN][0]
            r["files"]["outputs"] += [dict(main, path=tr.RES + n) for n in names]
            self.sort(r)
            self.found.clear()
            with self.subTest(names):
                self.assertFalse(self.both(r))
                self.assertEqual(self.found, {"paths": 1})

    def test_receipts_that_the_c_takes_alone(self):
        """A payload whose names the C tells apart: a folder, a link and a file of each, in both ways"""
        for (x, y), n in itertools.product(TOLD_APART, range(3)):
            r = copy.deepcopy(receipts.SAMPLE)
            main = [f for f in r["files"]["outputs"] if f["path"] == receipts.MAIN][0]
            r["files"]["outputs"] += [dict(main, path=tr.RES + "%s/a" % x if n == 0 else tr.RES + x), {"path": tr.RES + y, "state": "linked", "target": "app.asar"}
                                      if n == 1 else dict(main, path=tr.RES + "%s/b" % y)]
            self.sort(r)
            self.assertFalse(self.both(r))
        self.assertEqual(set(self.m.told.values()), {3})

    def test_random_damage(self):
        shard, shards = (int(n) for n in os.environ.get("SHARD", "1/1").split("/"))
        wholes = [tr.whole(), receipts.SAMPLE]
        for n in range(shard - 1, DAMAGED, shards):
            rng = random.Random("%d.%d" % (SEED, n))
            r = copy.deepcopy(rng.choice(wholes))
            for _ in range(rng.choice([1, 1, 1, 2, 3])):
                with contextlib.suppress(IndexError):
                    self.damage(r, rng)
            if rng.randrange(8):
                self.sort(r)
            with self.subTest(n):
                self.both(r)
        print("random receipts: %s" % dict(sorted(self.found.items())), file=sys.stderr)
        for rule in ("taken", "shape", "paths", "provenance", "records"):
            self.assertGreater(self.found[rule], DAMAGED / shards / 400, rule)


class Popups(unittest.TestCase):
    """spec: the schema's rule configurations -- random popups and guests, whose records are read and judged by both."""

    def test_random(self):
        shard, shards = (int(n) for n in os.environ.get("SHARD", "1/1").split("/"))
        m, launched, was = Beside(), collections.Counter(), p.check_configurations

        def judged(content, version, kind, prefs, decided, receipt):
            # every one that can be read, and not only those that a creation accepts
            error, given = None, readable(receipt)
            try:
                p.read_receipt(*packed(given), content)
            except s.Refused:
                return real(content, version, kind, prefs, decided, receipt)
            try:
                was(given, content)
            except s.Refused as e:
                error = e
            m.same("check_configurations", None, error, m.ask_check_configurations(given, content))
            launched["%s %s" % (kind, "refused" if error else "taken")] += 1
            return real(content, version, kind, prefs, decided, receipt)
        real = tr.accepts

        def newer(content, rng):
            changed = tr.corrected(content, rng)
            for n in c.FILES:
                if n != "defaults-table.json":
                    changed.files[n]["content"] = 1
            return p.Content(changed.files)
        with mock.patch.object(tr, "accepts", judged), m.watching():
            for change in (None, newer):
                tr.popups_and_guests(random.Random("%d.%d" % (SEED, shard)), POPUPS // shards, change)
        m.cli.close()
        print("random popups and guests: %s" % dict(launched), file=sys.stderr)
        for word in ("taken", "refused"):
            for kind in ("webview", "window-open"):
                self.assertGreater(launched["%s %s" % (kind, word)], POPUPS / shards / 40, (kind, word))


class Parts(unittest.TestCase):
    def setUp(self):
        self.m = Beside()
        self.addCleanup(self.m.cli.close)

    def test_names(self):
        """spec: hfsnames.py -- the same units, for every character and for random names"""
        def same(name):
            self.assertEqual(self.m.cli("fold", name=name), list(p.hfsnames.fold(name)), ascii(name))
        for x in tr.fixture("hfs-names-cases.json")["cases"]:
            same(x["a"])
            same(x["b"])
        for start in range(1, 0x10000, 32):
            chars = [chr(u) for u in range(start, start + 32) if not 0xD800 <= u < 0xE000 and u != ord("/") and u < 0x10000]
            same("x".join(chars))
        table = p.load("hfs-names.json")
        marks = [chr(u) for x in table["combining"] for r in [[int(i, 16) for i in x.split("-")]] for u in range(r[0], r[-1] + 1)]
        letters = [chr(int(k, 16)) for k in table["decompose"]] + list("aeAE\u00df\uac00\ud7a3\uffff\ufffe\U0001f600\U00010400\u200c")
        rng = random.Random(SEED)
        for _ in range(5000):
            same("".join(rng.choice(rng.choice([letters, marks, marks])) for _ in range(rng.randrange(1, 9))))

    def same_name(self, x, y):
        return self.m.cli("same-name", a=x, b=y)["ok"]

    def test_the_table_of_what_hfs_leaves_whole(self):
        """spec: make-nfc-names.py -- it is what Unicode has now"""
        where = {}
        with open(os.path.join(tr.ELECTRON, "runtime", "content", "make-nfc-names.py"), encoding="ascii") as f:
            exec(compile(f.read(), f.name, "exec"), where)
        with open(os.path.join(tr.ELECTRON, "runtime", "content", "nfc-names.json"), encoding="ascii") as f:
            table = json.load(f)["decompose"]
        # platform: a Python whose Unicode is older lacks its latest characters, and what Unicode says of one never changes
        known = {k: v for k, v in table.items() if unicodedata.category(chr(int(k, 16))) != "Cn"}
        self.assertEqual(known, where["left_whole"](p.load("hfs-names.json")), "run electron/runtime/content/make-nfc-names.py")
        self.assertGreater(len(known), 500)

    def test_one_name_is_one_nfc(self):
        """spec: receipt-schema.json, rule creations -- every character by itself, and before a mark, beside each that it could be"""
        tried = 0
        for u in range(1, 0x10000):
            x = chr(u)
            others = {unicodedata.normalize(form, x) for form in ("NFC", "NFD", "NFKC", "NFKD")} | {x.lower(), x.upper()}
            if 0xD800 <= u < 0xE000 or others == {x}:
                continue
            for y in others:
                for tail in ("", "\u0301"):
                    tried += 1
                    want = unicodedata.normalize("NFC", x + tail) == unicodedata.normalize("NFC", y + tail)
                    self.assertEqual(self.same_name(x + tail, y + tail), want, ascii((x, y, tail)))
        self.assertGreater(tried, 40000)

    def test_random_names_are_one_by_their_nfc(self):
        """What is left is told apart, and only that: marks that HFS+'s table lacks, in two orders, and characters outside the BMP that
        come apart"""
        rng, found, hfs = random.Random(SEED), collections.Counter(), p.hfsnames.read(p.load("hfs-names.json"))
        marks = [chr(u) for u in range(1, 0x10000) if unicodedata.combining(chr(u))]
        letters = [chr(u) for u in range(1, 0x10000) if not 0xD800 <= u < 0xE000 and unicodedata.normalize("NFD", chr(u)) != chr(u)]

        def odd(name):
            return any(ord(x) > 0xFFFF and unicodedata.normalize("NFD", x) != x for x in name) or any(
                unicodedata.combining(x) != hfs["class"].get(ord(x), 0) or (unicodedata.combining(x) and ord(x) not in hfs["combining"])
                for x in unicodedata.normalize("NFD", name))
        for _ in range(20000):
            x = "".join(rng.choice(rng.choice([letters, letters, marks, "aK=/", "\U0001f600\U0002f800\U0001d15e"] if rng.randrange(3) == 0 else [letters, marks, "aK=/"]))
                        for _ in range(rng.randrange(1, 7)))
            y = unicodedata.normalize(rng.choice(["NFC", "NFD"]), x)
            if rng.randrange(3) == 0:
                n = rng.randrange(len(y))
                y = y[:n] + rng.choice(letters + marks) + y[n + 1:]
            elif rng.randrange(2):
                n = rng.randrange(len(y))
                y = y[:n] + y[n:n + 2][::-1] + y[n + 2:]
            want, got = unicodedata.normalize("NFC", x) == unicodedata.normalize("NFC", y), self.same_name(x, y)
            found[want, got, want and (odd(x) or odd(y))] += 1
            self.assertFalse(got and not want, ascii((x, y)))
            self.assertTrue(got or not want or odd(x) or odd(y), ascii((x, y)))
        self.assertGreater(min(found[True, True, False], found[False, False, False], found[True, False, True]), 100, found)

    def test_names_that_are_not_utf_8(self):
        """A disk that isn't a Mac's can give these. Each wrong byte stands for itself, and nothing past the name is read."""
        def units(data):
            return self.m.cli("fold", hex=data.hex())
        whole = "\u00e9\uac01\U0001f600".encode()
        for n in range(1, len(whole) + 1):
            good = whole[:n].decode("utf-8", "ignore")
            self.assertEqual(units(whole[:n]), list(p.hfsnames.fold(good)) + [0xDC00 | b for b in whole[len(good.encode()):n]], n)
        for bad in (b"\xff", b"\x80", b"\xc0\xaf", b"\xe0\x80\xaf", b"\xed\xa0\x80", b"\xf4\x90\x80\x80", b"\xf0\x80\x80\xaf"):
            self.assertEqual(units(b"x" + bad), [ord("x")] + [0xDC00 | b for b in bad], bad)

    def test_patterns(self):
        """Each pattern of the schemas, over strings near those that it takes."""
        rng, taken = random.Random(SEED), 0
        texts = sorted({holder[key] for r in (tr.whole(), tr.presenting((tr.EXACT, "1.2"))) for holder, key in walk(r) if isinstance(holder[key], str)} |
                       {"", "a", "A-b", "1.2", "01.2", "a=b", "=", "x=off", "a+b", "built-in", "9625.2.8", "9625.02", "1.2.3-mavericks.4",
                        "1.2.3-beta.1", "2026-12-25T23:59:60Z", "default(1)", "\u00e9", "a/b", "v24", "24.24.0", "0644", "0755"})
        texts = [x for x in texts if len(x) < 200]
        for schema in (p.RECEIPT, p.REQUIREMENTS, p.VOCABULARY, p.OBSERVATION):
            for name, x in schema["types"].items():
                if "pattern" not in x:
                    continue
                own = [i for i in texts if re.fullmatch(x["pattern"].encode(), i.encode())]
                for n in range(400):
                    text = rng.choice(own if own and n % 4 else texts)
                    for _ in range(rng.randrange(3)):
                        at = rng.randrange(len(text) + 1)
                        text = text[:at] + rng.choice(["", "", ".", "-", "0", "1", "a", "Z", "=", "+", "\u00e9", ":", "\n"]) + text[at + rng.randrange(2):]
                    want = bool(re.fullmatch(x["pattern"].encode(), text.encode()))
                    taken += want
                    self.assertEqual(self.m.cli("matches", pattern=x["pattern"], text=text)["ok"], want, (name, x["pattern"], text))
        self.assertGreater(taken, 500)

    def test_a_content_that_constrains_what_no_receipt_records(self):
        """spec: Drydock's amendment 10, B"""
        for name in ("additionalArguments", "zoomFactor", "offscreen", "autoplayPolicy"):
            for word in ("constrained", "isolation"):
                files = copy.deepcopy(variant.BASE["preferences.json"])
                for x in files["preferences"]:
                    if x["name"] == name:
                        x["class"] = word
                classes = copy.deepcopy(variant.BASE["classes.json"])
                for x in classes["classes"] if word == "constrained" else ():
                    x["preferences"][name] = {"kind": "any"}
                got = self.m.content(True, classes=classes, preferences=files)
                self.assertEqual(got["ok"], name == "autoplayPolicy", (name, word, got))
                if not got["ok"]:
                    self.assertIn("defaults-table.json's row", got["why"])


class Edits(unittest.TestCase):
    """Receipts with edits, which no content has an entry for yet."""

    def setUp(self):
        self.m = Beside()
        self.addCleanup(self.m.cli.close)

    def test_every_id_in_every_world(self):
        self.m.open(p.CONTENT)
        tried = collections.Counter()
        for i in sorted(p.CONTENT.known.sets["inventory-id"]):
            for world in p.CONTEXT_OF:
                want = p.fits(i, world, p.CONTENT)
                tried[want] += 1
                self.assertEqual(self.m.cli("fits", id=i, world=world)["ok"], want, (i, world))
        self.assertGreater(min(tried.values()), 1000)

    IDS = ["api:BrowserWindow#setVibrancy", "api:app", "api:app.quit", "api:ipcRenderer@preload", "api:parentPort", "api:webFrame@renderer",
           "api:webFrame@preload", "cap:window-open", "cap:sync-require@preload", "event:app.ready"]

    def content(self, rng, revision):
        """One with some entries, for any world, some of them withdrawn."""
        entries = []
        for n in range(4):
            e = tn.entry("e%d" % n, world=rng.choice(["main", "main", "main", "page", "preload"]), implements=sorted(rng.sample(self.IDS, rng.randrange(1, 5))))
            if rng.randrange(4) == 0:
                e["withdrawn"] = rng.randrange(1, 4)
            entries.append(e)
        return p.Content(tn.of(revision), vocabulary=tn.vocabulary(*entries, content=revision))

    def edited(self, rng, content):
        """The sample with some edits, and findings of their uses and of others near them. Most are right."""
        r, own = copy.deepcopy(receipts.SAMPLE), rng.randrange(content.revision + 1)
        other = receipts.RES + "app.asar/preload.js"
        r.update(content=own, mode=rng.choice(["strict", "no-strict"]))
        r["configurations"]["creations"] = r["configurations"]["creations"][:1]
        r["configurations"]["creations"][0]["source"] = {"path": receipts.MAIN, "start": 5000, "end": 5010}
        r["findings"], r["adaptations"], at = [], [], 0

        def finding(ids, outcome, path, start, end):
            f = {"outcome": outcome, "content": own, "note": "x", "places": [{"path": path, "start": start, "end": end}]}
            if len(ids) > 1:
                return dict(f, candidates=sorted(ids), member=None)
            return dict(f, id=ids[0], status=rng.choice(["full", "partial"] if outcome == "supported" else list(c.STATUSES)))

        def near(v, odds=12):
            return v + (rng.choice([-1, 1]) if rng.randrange(odds) == 0 else 0)
        for n in range(rng.randrange(1, 5)):
            path, start = rng.choice([receipts.MAIN, receipts.MAIN, other]), at + rng.randrange(1, 9) * 10
            at = end = start + rng.randrange(1, 9) * 10
            good = [e for e in content.entries.values() if e.get("withdrawn", own + 1) > own]
            e = rng.choice(good if good and rng.randrange(20) else list(content.entries.values()))
            r["adaptations"].append({
                "path": path, "original": {"start": start, "end": end if rng.randrange(60) else start}, "entry": e["name"], "precondition": "x", "postcondition": "x",
                "output": {"start": start, "end": end if rng.randrange(60) else start}, "world": e["world"] if rng.randrange(40) else "main"})
            for i in rng.sample(e["implements"], min(len(e["implements"]), rng.choice([1, 1, 2]))) if rng.randrange(30) else []:
                r["findings"].append(finding([i] if rng.randrange(30) else [rng.choice(self.IDS)], "will-adapt" if rng.randrange(40) else "unresolved", path, near(start, 60), near(end, 60)))
            for _ in range(rng.choice([0, 0, 1, 2])):
                first, last = sorted(rng.sample([start - 5, start, start + 3, end - 4, end, end + 5], 2))
                fine = [i for i in self.IDS if p.fits(i, e["world"], content)]
                ids = rng.sample(fine if fine and rng.randrange(5) else self.IDS, 1)
                if rng.randrange(4) == 0:
                    ids = sorted(set(ids) | set(rng.sample(fine or self.IDS, 1)))
                outcome = rng.choice(["supported", "unsupported", "unresolved"]) if rng.randrange(40) else "will-adapt"
                if last > first and (rng.randrange(8) == 0 or (first >= start and last <= end) or (first <= start and last >= end) or last <= start or first >= end):
                    r["findings"].append(finding(ids, "unresolved" if len(ids) > 1 else outcome, path, first, last))
        r["findings"] = list({c.canonical(f): f for f in r["findings"]}.values())
        for f in r["files"]["outputs"]:
            if f["path"] in {x["path"] for x in r["adaptations"]}:
                f["state"] = "adapted"
        Damaged.sort(r)
        return r

    def test_random(self):
        shard, shards = (int(n) for n in os.environ.get("SHARD", "1/1").split("/"))
        rng, found, launched = random.Random("%d-%d" % (SEED, shard)), collections.Counter(), collections.Counter()
        for n in range(EDITS // shards):
            if n % 50 == 0:
                content = self.content(rng, rng.randrange(4))
                later = copy.deepcopy(content.files)
                for e in later["inventory.json"]["entries"]:
                    if e["id"] in self.IDS or rng.randrange(9) == 0:
                        e["status"] = rng.choice(c.STATUSES)
                        if rng.randrange(6) == 0:
                            e["electron"] = [["1.0.0", "1.0.1"]]
                entries = [dict(e, **({"withdrawn": rng.randrange(1, content.revision + 1)} if content.revision and rng.randrange(3) == 0 else {}))
                           for e in content.entries.values()]
                later = p.Content(later, vocabulary=dict(tn.vocabulary(*entries, content=content.revision)))
            r = self.edited(rng, content)
            data, error = packed(r), None
            try:
                p.read_receipt(*data, content)
            except s.Refused as e:
                error = e
            found[str(error).split(":")[0] if error else "taken"] += 1
            with self.subTest(n):
                self.m.same("read", None, error, self.m.ask_read_receipt(*data, content))
                if error:
                    continue
                for name in ("check_statuses", "check_withdrawn"):
                    result = error = None
                    try:
                        result = getattr(p, name)(r, later)
                    except s.Refused as e:
                        error = e
                    got = getattr(self.m, "ask_" + name)(r, later)
                    if got is None:         # neither reader takes it: a withdrawal that the first content hadn't
                        continue
                    launched[name, "refused" if error else "got worse" if result else "fine"] += 1
                    self.m.same(name, result, error, got)
        print("random edits: %s; at launch: %s" % (dict(found), {"%s, %s" % k: v for k, v in sorted(launched.items())}), file=sys.stderr)
        self.assertGreater(found["taken"], EDITS // shards // 6)
        self.assertGreater(found["vocabulary"], EDITS // shards // 6)
        self.assertEqual(len(launched), 6)
        self.assertGreater(min(launched.values()), 40 // shards)

    def test_an_entry_withdrawn_or_a_status_worse_is_said_once(self):
        """What the reference's own cases have in a receipt that no reader takes, or not at all"""
        path, r = receipts.MAIN, tn.edited()
        r["mode"] = "strict"
        for n, name in enumerate(("show", "set-vibrancy")):
            start = 400 + 100 * n
            r["adaptations"].append(dict(r["adaptations"][0], original={"start": start, "end": start + 9}, output={"start": start + 90, "end": start + 99}, entry=name))
            r["findings"].append(dict([f for f in r["findings"] if f["outcome"] == "will-adapt"][0], places=[{"path": path, "start": start, "end": start + 9}]))
        ident = "api:app.quit"
        told = {"id": ident, "outcome": "unresolved", "content": 0, "note": "x"}
        r["findings"] += [dict(told, status=x, places=[{"path": path, "start": 900 + n, "end": 950}]) for n, x in enumerate(("partial", "full", "full", "unverified"))]
        files = tn.of(3)
        [e.update(status="unavailable") for e in files["inventory.json"]["entries"] if e["id"] == ident]
        now = tn.content([tn.entry("set-vibrancy", withdrawn=1), tn.entry("show", withdrawn=3), tn.entry("unused", withdrawn=2)], files)
        for mode, last in (("strict", now), ("strict", tn.content([tn.entry("set-vibrancy", withdrawn=3), tn.entry("show", withdrawn=1)], files)), ("no-strict", now)):
            r["mode"] = mode
            got = self.m.ask_check_withdrawn(r, last)
            self.assertEqual((got["ok"], got["names"]), (mode != "strict", ["set-vibrancy", "show"]))
            if mode == "strict":
                self.assertIn("C = 3 or later", got["why"])
            got = self.m.ask_check_statuses(r, now)
            self.assertEqual([x["before"] for x in got["worse"]], ["full", "partial", "unverified"])
            self.assertEqual([(i, b, n) for i, b, n in p.check_statuses(dict(r, mode="no-strict"), now)], [(x["entry"], x["before"], x["now"]) for x in got["worse"]])


class Nodes(unittest.TestCase):
    """spec: requirements-schema.json, rules installed and chosen"""

    def setUp(self):
        self.m = Beside()
        self.addCleanup(self.m.cli.close)

    def test_random(self):
        rng, found, words = random.Random(SEED), collections.Counter(), collections.Counter()
        libraries = [None] + [{"product": x, "version": v} for x in ("libcxx22", "libcxx30", "system") for v in (
            "22.1.8-mavericks.50", "22.1.8-mavericks.9", "22.2.0-mavericks.1", "30.1.0-mavericks.2", "30.1.0-mavericks.10", "22.1.8", None)]
        for n in range(NODES):
            nodes = rng.choice([tn.NODE, tn.BOTH, tn.BOTH, [tn.NODE26]])
            installed = {}
            for major, embedding in ((24, tn.EMBEDDING), (26, tn.EMBEDDING26)):
                if rng.randrange(6) == 0:
                    continue
                x, library = copy.deepcopy(embedding), dict(tn.LIBRARIES[embedding["cxx_runtime"]["product"]])
                if rng.randrange(3) == 0:
                    key = rng.choice(sorted(x))
                    x[key] = rng.choice([None, 0, 1, 137, 138, 147, 9, 10, 11, 12, True, 1.0, "", "x", "24.24.0", "26.1.0", "24.25.0-mavericks.1", "24.24.0-mavericks.16",
                                         "26.1.0-mavericks.0", "24.24.0-mavericks.015", [], ["x"], [""], {}, {"product": "libcxx22", "min_version": "22.1.8-mavericks.9"},
                                         {"product": "libcxx30", "min_version": "30.1.0-mavericks.3", "more": 1}])
                elif rng.randrange(6) == 0:
                    x["release"], x["node_version"] = rng.choice([("%d.99.0-mavericks.1" % major, "%d.99.0" % major), ("%d.0.0-mavericks.1" % major, "%d.0.0" % major)])
                elif rng.randrange(12) == 0:
                    x = rng.choice([None, [], 1, "x", {}])
                if rng.randrange(6) == 0:
                    library = rng.choice(libraries)
                installed[major] = x, library
            addons = [dict(rng.choice([{"napi": rng.choice([1, 8, 10, 11, 12])}, {"napi": 8}, {"modules": rng.choice([137, 137, 147, 138])}]), **rng.choice([
                {}, {}, {}, {"cxx_runtime": rng.choice([tn.EMBEDDING["cxx_runtime"], tn.CXX30, {"product": "system"}])}])) for _ in range(rng.choice([0, 1, 1, 2, 3]))]
            r = tn.receipt(recorded=rng.choice(["24", "24", "26", "22", "24.24.0", "2"]), mode=rng.choice(["strict", "no-strict"]), addons=addons)
            refused = False
            with self.subTest(n), self.m.watching():
                for item in nodes:
                    if p.major(item) in installed:
                        with contextlib.suppress(s.Refused):
                            p.check_installed(item, *installed[p.major(item)])
                            found["installed"] += 1
                try:
                    found["chosen %d" % p.major(p.choose_node(nodes, r, installed))] += 1
                except s.Refused:
                    found["none chosen"] += 1
                    refused = True
            if refused:
                with self.subTest(n):
                    want = self.word(nodes, r, installed)
                    self.assertEqual(self.m.ask_choose_node(nodes, r, installed)["requirement"], want)
                    words[want] += 1
        print("random nodes: %s; words: %s; both refuse: %s" % (dict(found), dict(words), dict(self.m.refusals)), file=sys.stderr)
        self.assertEqual(set(words), set(self.WORDS))
        self.assertGreater(min(words.values()), NODES // 50)
        self.assertGreater(min(found.values()), NODES // 12)
        self.assertGreater(min(self.m.refusals.values()), NODES // 12)
        self.assertEqual(self.m.skipped, {})

    def test_the_rest_of_a_nodes_facts(self):
        """What no case of the reference's has"""
        library = tn.LIBRARIES["libcxx22"]
        with self.m.watching():
            for release, version, fine in (("25.0.0-mavericks.1", "25.0.0", False), ("23.99.0-mavericks.1", "23.99.0", False), ("240.0.0-mavericks.1", "240.0.0", False),
                                           ("24.24.0-mavericks.15", "24.24.0", True)):
                with self.subTest(release):
                    try:
                        p.check_installed(tn.NODE[0], dict(tn.EMBEDDING, release=release, node_version=version), library)
                        self.assertTrue(fine)
                    except s.Refused:
                        self.assertFalse(fine)
            # the lowest major needn't be the first
            older = dict(tn.CXX30, product="libcxx20", min_version="20.1.0-mavericks.1")
            for node24, fine in ((tn.NODE[0], True), (dict(tn.NODE[0], cxx_runtime=dict(older, product="libcxx21")), False)):
                x = dict(tr.requirements(), node=sorted([node24, dict(tn.NODE26, cxx_runtime=older)], key=c.canonical))
                self.assertEqual(p.major(x["node"][0]), 26)
                try:
                    p.read_requirements(x)
                    self.assertTrue(fine)
                except s.Refused as e:
                    self.assertFalse(fine, e)

    def test_references_to_tests(self):
        good, bad, digest = 0, 0, "@sha256:" + "0f" * 32
        parts = (("recaulk", "drydock", "other", ""), ("a.js", "a/b-c_1.js", "...", ".a", ".", "..", "a/..", "a/./b", "./a", "a//b", "/a", "a/", ""),
                 ("x", "x-1", "x--1", "-x", "x-", "X", ""), ("", digest, digest[:-1], digest + "0", digest.upper(), digest.replace("f", "F"), "@sha1:0f", "@"))
        for x in itertools.product(*parts):
            if sum(i not in own[:2] for i, own in zip(x, parts)) > 1:
                continue        # one thing wrong at a time
            ref = "%s:%s#%s%s" % x
            data = c.canonical(tn.vocabulary(tn.entry("x", tests=[ref])))
            try:
                p.read_vocabulary(data)
                want = True
            except s.Refused:
                want = False
            got = self.m.ask_read_vocabulary(data)
            self.assertEqual(got["ok"], want, (ref, got))
            good, bad = good + want, bad + (not want)
        self.assertEqual(good, 16)
        self.assertGreater(bad, 100)

    @staticmethod
    def lacking(node, r, installed):
        """What keeps R's app from NODE, by the reference: a number, the higher the nearer it is to running, and 3 for nothing"""
        if p.major(node) not in installed:
            return 0
        embedding, library = installed[p.major(node)]
        try:
            p.check_installed(node, embedding, {"product": embedding["cxx_runtime"]["product"], "version": embedding["cxx_runtime"]["min_version"]})
        except (s.Refused, TypeError, KeyError):
            return 0
        numbers = dict(r, requirements=dict(r["requirements"], node=[{k: v for k, v in a.items() if k != "cxx_runtime"} for a in r["requirements"]["node"]]))
        if p.addons_lack(numbers, embedding["module_version"], embedding["napi_version"], None):
            return 1
        try:
            p.check_installed(node, embedding, library)
        except s.Refused:
            return 2
        return 2 if p.addons_lack(r, embedding["module_version"], embedding["napi_version"], embedding["cxx_runtime"]["product"]) else 3

    WORDS = ("node", "addon", "cxx-runtime")

    def word(self, nodes, r, installed):
        """The word for the observation, of an app that no Node will do for"""
        own = r["environment"]["process.versions.node"].split(".")[0]
        nearest = max([self.lacking(n, r, installed) for n in nodes if r["mode"] != "strict" or str(p.major(n)) == own], default=0)
        return self.WORDS[nearest]

    def test_which_word_a_refusal_gives(self):
        """spec: observation-schema.json, requirement-refused -- `node`, `addon` or `cxx-runtime`, and of two Nodes the word of the
        one that is nearer to running the app"""
        own, other = tn.LIBRARIES["libcxx22"], tn.LIBRARIES["libcxx30"]
        old = dict(own, version="22.1.8-mavericks.9")
        system = {"cxx_runtime": {"product": "system"}}
        good24, good26 = (tn.EMBEDDING, own), (tn.EMBEDDING26, other)
        arm = dict(tn.EMBEDDING, arch="arm64"), own
        numbers, module, product, both = {"napi": 99}, {"modules": 138}, dict(system, napi=1), dict(system, napi=99)
        fine = {"napi": 8}
        counted = collections.Counter()
        for mode, recorded, addons, installed, want in (
                # one Node
                ("no-strict", "24", [fine], {}, "node"),
                ("no-strict", "24", [numbers], {24: (None, own)}, "node"),
                ("no-strict", "24", [product], {24: arm}, "node"),
                ("no-strict", "24", [numbers], {24: good24}, "addon"),
                ("no-strict", "24", [module], {24: good24}, "addon"),
                ("no-strict", "24", [both], {24: good24}, "addon"),
                ("no-strict", "24", [product, numbers], {24: good24}, "addon"),
                ("no-strict", "24", [fine, product], {24: good24}, "cxx-runtime"),
                # its own library, by the files
                ("no-strict", "24", [], {24: (tn.EMBEDDING, old)}, "cxx-runtime"),
                ("no-strict", "24", [fine], {24: (tn.EMBEDDING, None)}, "cxx-runtime"),
                ("no-strict", "24", [numbers], {24: (tn.EMBEDDING, old)}, "addon"),
                ("no-strict", "24", [fine], {24: (arm[0], old)}, "node"),
                # two, that lack different things
                ("no-strict", "24", [module], {24: arm, 26: good26}, "addon"),
                ("no-strict", "24", [fine], {24: arm, 26: (tn.EMBEDDING26, None)}, "cxx-runtime"),
                ("no-strict", "24", [product], {24: arm, 26: good26}, "cxx-runtime"),
                ("no-strict", "24", [dict(system, modules=137)], {24: good24, 26: good26}, "cxx-runtime"),
                ("no-strict", "26", [dict(system, modules=147)], {24: good24, 26: good26}, "cxx-runtime"),
                ("no-strict", "22", [{"modules": 127}], {24: good24, 26: good26}, "addon"),
                # a strict app has its own major alone, so what keeps it from another isn't said
                ("strict", "24", [module], {26: good26}, "node"),
                ("strict", "24", [product], {24: arm, 26: good26}, "node"),
                ("strict", "24", [module], {24: good24, 26: (tn.EMBEDDING26, None)}, "addon"),
                ("strict", "24", [fine], {26: good26}, "node"),
                ("strict", "26", [{"modules": 137}], {24: (tn.EMBEDDING, old), 26: good26}, "addon"),
                ("strict", "22", [product], {24: good24, 26: good26}, "node")):
            with self.subTest(mode=mode, recorded=recorded, addons=addons, installed=sorted(installed), want=want):
                r = tn.receipt(recorded=recorded, mode=mode, addons=addons)
                got = self.m.ask_choose_node(tn.BOTH, r, installed)
                self.assertEqual((got["ok"], got["requirement"]), (False, want), got)
                self.assertEqual(self.word(tn.BOTH, r, installed), want, "the reference")
                counted[want] += 1
        self.assertEqual(counted, {"node": 8, "addon": 9, "cxx-runtime": 7})
        # each part says which Node it is of
        got = self.m.ask_choose_node(tn.BOTH, tn.receipt(addons=[module]), {24: good24, 26: good26})
        self.assertRegex(got["why"], "node24 won't do, because [^;]*0.node needs .*; node26 won't do, because [^;]*0.node needs ")

    def test_which_of_the_installed_is_looked_at(self):
        library = tn.LIBRARIES["libcxx22"]
        # of two with one major, the first is the one; and one that the content doesn't list isn't looked at
        self.assertTrue(self.m.judged(tn.receipt(), p.CONTENT))
        good, bad = self.m.node(24, tn.EMBEDDING, library), self.m.node(24, None, None)
        for installed, want in (([good, bad], True), ([bad, good], False), ([self.m.node(22, None, None), good], True), ([self.m.node(2, tn.EMBEDDING, library)], False)):
            self.assertEqual(self.m.ask("chosen", installed=installed)["ok"], want)
        self.assertRegex(self.m.ask("installed", installed=[self.m.node(22, tn.EMBEDDING, library)])["why"], "^installed: .*no Node 22")


class Disk(unittest.TestCase):
    """A file on this machine's disk, whatever that does to names, beside the receipt's name for it."""
    COMPOSED, APART = "\u00e9", "e\u0301"

    def setUp(self):
        self.m = Beside()
        self.addCleanup(self.m.cli.close)
        self.contents = os.path.join(a.tempfile.mkdtemp(dir=a.TEMP), "A.app", "Contents")
        self.resources = os.path.join(self.contents, "Resources")
        self.file("Resources/app.asar", self.COMPOSED, "p.js")

    def file(self, *names):
        f = os.path.join(self.contents, *names)
        os.makedirs(os.path.dirname(f), exist_ok=True)
        with open(f, "w"):
            pass
        return f

    def path(self, path, origin="payload", resources=None):
        got = self.m.cli("path", **{"from": origin, "path": path, "resources": resources or self.resources})
        self.assertEqual(got["ok"], got["why"] != "")
        return got["why"] or None

    def same(self, x, y):
        return self.m.cli("same-name", a=x, b=y)["ok"]

    def test_a_directory_with_an_accent(self):
        """platform: HFS+ keeps a name decomposed, and gives it back so; the receipt has it composed"""
        recorded = "app.asar/%s/p.js" % self.COMPOSED
        got = self.path(os.path.join(self.resources, "app.asar", self.COMPOSED, "p.js"))
        self.assertTrue(self.same(got, recorded), ascii(got))
        self.assertTrue(self.same(self.path(self.contents + "/Resources/" + recorded, "bundle"), "Contents/Resources/" + recorded))
        if sys.platform == "darwin" and os.listdir(os.path.join(self.resources, "app.asar")) == [self.APART]:
            self.assertEqual(got, "app.asar/%s/p.js" % self.APART)
            for asked in ("app.asar/%s/p.js" % self.APART, "APP.asar/%s/P.js" % self.COMPOSED.upper()):
                self.assertEqual(self.path(os.path.join(self.resources, asked)), got, ascii(asked))
        # and a creation with it is the recorded one
        r = copy.deepcopy(receipts.SAMPLE)
        main = [f for f in r["files"]["outputs"] if f["path"] == receipts.MAIN][0]
        r["files"]["outputs"].append(dict(main, path=tr.RES + recorded))
        window = [x for x in r["configurations"]["creations"] if x["kind"] == "browser-window"][0]
        window["values"]["preload"] = {"provenance": "explicit", "value": recorded}
        Damaged.sort(r)
        self.assertTrue(self.m.open(tr.later(tr.every_kind)))
        self.assertEqual(self.m.ask("receipt", hex=packed(r)[0].hex()), {"ok": True, "why": ""})
        creation = {"decided": [], "explicit": {n: v["value"] for n, v in window["values"].items() if n not in ("partition", "preload") and
                                                v["provenance"] == "explicit"},
                    "handlers": {n: v["value"] for n, v in window["handlers"].items()}, "kind": "browser-window", "opener": None,
                    "preload": got, "store": window["values"]["partition"]["value"]}
        took = self.m.ask("create", creation=creation)
        self.assertTrue(took["ok"], took)
        self.assertIn("recorded set", self.m.ask("create", creation=dict(creation, preload="app.asar/e/p.js"))["why"])
        # spec: receipt-schema.json, rule paths -- the receipt has the characters of its file, and a creation compares in NFC. K
        # and U+212A are two files on HFS+, and one name: EHNames.h says why
        for composed, other in (("\u00e9", "e\u0301"), ("K", "\u212a"), ("\ud55c", "\u1112\u1161\u11ab")):
            for output in (composed, other):
                for asked in (composed, other):
                    path = "app.asar/%s/p.js" % output
                    mine = copy.deepcopy(r)
                    [f.update(path=tr.RES + path) for f in mine["files"]["outputs"] if f["path"] == tr.RES + recorded]
                    [x["values"]["preload"].update(value=path) for x in mine["configurations"]["creations"] if x["values"].get("preload", {}).get("value") == recorded]
                    Damaged.sort(mine)
                    with self.subTest(output=output, asked=asked):
                        self.assertEqual(self.m.ask("receipt", hex=packed(mine)[0].hex()), {"ok": True, "why": ""})
                        took = self.m.ask("create", creation=dict(creation, preload="app.asar/%s/p.js" % asked))["ok"]
                        self.assertTrue(took)

    def test_marks_in_two_orders_on_this_disk(self):
        """platform: HFS+ keeps two files here, though the NFC is the same, and gives the first back with its marks in a third order"""
        for x, y in (("a\u0344\u0323", "a\u0323\u0308\u0301"), ("a\u0300\u0f73", "a\u0f71\u0f72\u0300")):
            for name in (x, y):
                file = self.file("Resources/app.asar", name + ".js")
                self.addCleanup(os.remove, file)        # the name that the disk gives back doesn't find it
                got = self.path(file)
                for spelled in (x, y):
                    self.assertTrue(self.same(got, "app.asar/%s.js" % spelled), ascii((got, spelled)))

    def test_names_that_the_reader_takes_as_two_are_two_at_a_creation(self):
        """spec: EHNames.h, EHNameSame -- so that no file passes for another, also where the names have one NFC, which the reference
        refuses. Two files, and one file in two folders"""
        self.assertTrue(self.m.open(tr.later(tr.every_kind)))
        rng, found = random.Random(SEED), collections.Counter()
        marks = [chr(u) for u in range(0x300, 0x10000) if unicodedata.combining(chr(u))]
        main = [f for f in receipts.SAMPLE["files"]["outputs"] if f["path"] == receipts.MAIN][0]

        table = p.hfsnames.read(p.load("hfs-names.json"))

        def on_the_disk(name):
            """As HFS+ gives NAME back"""
            return b"".join(u.to_bytes(2, "little") for u in p.hfsnames.stored(name, table)).decode("utf-16-le")

        def check(x, y, form):
            paths = ["app.asar/" + i % j for i, j in zip(form, (x, y))]
            same = self.same(*paths)
            for one, two in itertools.product(paths, paths):
                self.assertEqual(self.same(on_the_disk(one), two), one == two or same, (ascii(paths), ascii(one)))
            found["one to the C" if same else "two, with one NFC" if unicodedata.normalize("NFC", paths[0]) == unicodedata.normalize("NFC", paths[1]) else "two"] += 1
            for own, other in (paths, paths[::-1]):
                r = copy.deepcopy(receipts.SAMPLE)
                r["files"]["outputs"] += [dict(main, path=tr.RES + i) for i in paths]
                window = [i for i in r["configurations"]["creations"] if i["kind"] == "browser-window"][0]
                window["values"]["preload"] = {"provenance": "explicit", "value": own}
                creation = {"decided": [], "explicit": {n: v["value"] for n, v in window["values"].items() if n not in ("partition", "preload") and
                                                        v["provenance"] == "explicit"},
                            "handlers": {n: v["value"] for n, v in window["handlers"].items()}, "kind": "browser-window", "opener": None,
                            "store": window["values"]["partition"]["value"]}
                Damaged.sort(r)
                took = self.m.ask("receipt", hex=packed(r)[0].hex())
                folded = p.hfsnames.fold_path(paths[0]) == p.hfsnames.fold_path(paths[1])
                self.assertEqual(took["ok"], not same and not folded, (ascii(paths), took))
                if not took["ok"]:
                    self.assertTrue(took["why"].startswith("paths: "), took)
                    continue
                self.assertFalse(same, ascii(paths))
                found["taken"] += 1
                for asked in (own, on_the_disk(own)):
                    self.assertTrue(self.m.ask("create", creation=dict(creation, preload=asked))["ok"], ascii(asked))
                for asked in (other, on_the_disk(other)):
                    self.assertIn("recorded set", self.m.ask("create", creation=dict(creation, preload=asked))["why"], (ascii(paths), ascii(asked)))
        forms = [("%s.js", "%s.js"), ("%s/p.js", "%s/p.js"), ("x/%s/p.js", "x/%s/p.js")]
        for x, y in list(TOLD_APART) + [("K", "\u212a"), ("k", "\u212a"), ("\u2260", "=\u0338"), ("\u00e9", "e\u0301")]:
            for form in forms:
                check(x, y, form)
        for x, y in (("a\u0344\u0323", "a\u0323\u0308\u0301"), ("a\u0301\u0323\U0001f600", "a\u0323\u0301\U0001f600"), ("a\u0300\u0f73", "a\u0f71\u0f72\u0300")):
            for form in forms:
                check(x, y, form)       # in orders that HFS+ keeps apart
        self.assertEqual(found["two, with one NFC"], 3)
        for _ in range(3000):
            x = "".join(rng.choice(rng.choice([marks, marks, "aeK=", "\u00e9\u212a\u2260\uf900\uc338", "\U0002f800\U0001d15e\U0001f600\u4e3d"]))
                        for _ in range(rng.randrange(1, 6)))
            y = unicodedata.normalize(rng.choice(["NFC", "NFD"]), x)
            if rng.randrange(2):
                n = rng.randrange(len(y))
                y = y[:n] + y[n:n + 2][::-1] + y[n + 2:]
            if x != y:
                check(x, y, rng.choice(forms))
        print("random names of two files: %s" % dict(found), file=sys.stderr)
        self.assertGreater(min(found.values()), 200)

    def test_the_references_own_cases(self):
        """spec: test_receipt.py, test_the_first_root_whose_directory_holds_the_preload and every other that asks payload_path of
        a real disk -- what the C reads and what it finds, both"""
        real, asked = d.payload_path, []

        def both(path, directory, roots, *resolve):
            want = real(path, directory, roots, *resolve)
            if not resolve:
                got = self.path(path, resources=directory)
                asked.append(want)
                self.assertTrue(got is want is None or self.same(got, want), (path, got, want))
            return want
        names = ("test_the_first_root_whose_directory_holds_the_preload", "test_a_directory_is_spelled_in_one_way", "test_a_payload_with_two_names")
        for name in names:
            result, before = unittest.TestResult(), self.m.asked
            with mock.patch.object(d, "payload_path", both), self.m.watching():
                tr.Receipt(name).run(result)
            self.assertEqual([x for _, x in result.failures + result.errors], [], name)
            self.assertGreater(self.m.asked, before + 5, name)
        self.assertGreater(len([x for x in asked if x]), 100)

    def test_as_the_reference_has_it(self):
        """spec: defaultslib.payload_path -- links, "..", and two roots that are one"""
        self.file("Resources", "app", "in", "q.js")
        self.file("Resources", "app.asar.unpacked", "x.node")
        self.file("Resources", "apple", "p.js")
        self.file("Frameworks", "F", "f")
        os.symlink("../app/in", os.path.join(self.resources, "app.asar", "link"))
        os.symlink("../../Frameworks", os.path.join(self.resources, "app", "out"))
        for asked in ("app/in/q.js", "app/in/../in/./q.js", "app.asar/link/q.js", "app.asar.unpacked/x.node", "app/out/F/f", "apple/p.js",
                      "app.asar/../app/in/q.js", "app", "app/in"):
            full = os.path.join(self.resources, asked)
            self.assertEqual(self.path(full), d.payload_path(full, self.resources, p.ROOTS), asked)
        self.assertEqual(self.path(self.resources + "/app/out/F/f", "bundle"), "Contents/Frameworks/F/f")
        self.assertEqual(self.path(self.resources + "/app.asar/link/q.js", "bundle"), "Contents/Resources/app/in/q.js")
        for asked in (self.resources + "/app/none.js", os.path.relpath(self.resources + "/app/in/q.js"), "", "/", "/usr/lib"):
            for origin in ("payload", "bundle"):
                self.assertIsNone(self.path(asked, origin), asked)
        other = os.path.join(os.path.dirname(self.contents), "Other")
        os.mkdir(other)
        for r in ("app", "app.asar"):
            os.symlink(os.path.join(self.resources, "app"), os.path.join(other, r))
            self.assertEqual(self.path(self.resources + "/app/in/q.js", resources=other), "app/in/q.js")

    def test_resources_by_another_name(self):
        """The receipt always says Contents/Resources."""
        os.rename(self.resources, os.path.join(self.contents, "Stuff"))
        os.symlink("Stuff", self.resources)
        self.file("Info", "x")
        self.assertEqual(self.path(self.contents + "/Stuff/app.asar/%s/p.js" % self.COMPOSED, "bundle").split("/")[:3], ["Contents", "Resources", "app.asar"])
        self.assertEqual(self.path(self.contents + "/Info/x", "bundle"), "Contents/Info/x")

    def test_names_that_differ_in_spelling_alone(self):
        """spec: hfsnames.py, stored"""
        table = p.hfsnames.read(p.load("hfs-names.json"))
        rng = random.Random(SEED)
        composed = [chr(int(k, 16)) for k in p.load("hfs-names.json")["decompose"]] + [chr(u) for u in range(0xAC00, 0xD7A4, 97)]

        def stored(name):
            units = p.hfsnames.stored(name, table)
            return b"".join(u.to_bytes(2, "little") for u in units).decode("utf-16-le", "surrogatepass")
        for x in composed + ["".join(rng.choice(composed + list("aeAE/x")) for _ in range(5)) for _ in range(500)]:
            x = unicodedata.normalize("NFC", x)         # as a receipt has it
            self.assertTrue(self.same(x, stored(x)), ascii(x))
            self.assertEqual(self.same(x, x.lower()), x == unicodedata.normalize("NFC", x.lower()), ascii(x))
        for x, y in (("a", "A"), ("a", "a\u200c"), ("\u00e9", "e"), ("a", ""), ("\u00e9/a", "\u00e9a")):
            self.assertFalse(self.same(x, y))
        self.assertTrue(self.same("", ""))


class Launch(unittest.TestCase):
    """The launch rules, over more than the reference's own cases."""

    def setUp(self):
        self.m, self.r = Beside(), copy.deepcopy(receipts.SAMPLE)
        self.addCleanup(self.m.cli.close)
        self.m.open(p.CONTENT)

    def put(self):
        self.r["findings"].sort(key=c.canonical)
        got = self.m.ask("receipt", hex=packed(self.r)[0].hex())
        self.assertTrue(got["ok"], got)

    def test_the_kind_of_the_creation_that_no_class_takes(self):
        """spec: observation-schema.json, configuration-refused -- it needs the kind. The first that is refused, by the receipt's order"""
        content = tr.later(tr.every_kind)
        kinds = {x["kind"] for x in self.r["configurations"]["creations"]}
        self.assertGreater(len(kinds), 1)
        self.assertEqual(self.m.ask_check_configurations(self.r, content), {"ok": True, "why": "", "kind": None, "preferences": None})
        for refused in [{i} for i in sorted(kinds)] + [kinds]:
            def without(files):
                tr.every_kind(files)
                for x in files["classes.json"]["classes"]:
                    x["creations"] = [k for k in x["creations"] if k not in refused]
                tr.enforced(files)
            now = tr.later(without)
            first = [x["kind"] for x in self.r["configurations"]["creations"] if x["kind"] in refused][0]
            got = self.m.ask_check_configurations(self.r, now)
            self.assertEqual((got["ok"], got["kind"], got["preferences"]), (False, first, []), got)
            self.assertIn("a %s at " % first, got["why"])

    def test_the_preferences_that_it_was_refused_for(self):
        """spec: observation-schema.json, configuration-refused -- a line with the kind and the list as they are is one that it takes"""
        r = [x for x in self.r["configurations"]["creations"] if x["kind"] == "browser-window"][0]
        self.r["configurations"]["creations"], values = [r], r["values"]
        content, lines = tr.later(tr.every_kind), 0
        # without webSecurity, allowRunningInsecureContent is on unless it is given
        for change, want in (({"webSecurity": False}, ["allowRunningInsecureContent", "webSecurity"]),
                             ({"webSecurity": False, "allowRunningInsecureContent": False}, ["webSecurity"]),
                             ({"allowRunningInsecureContent": True, "webSecurity": [False, True]}, ["allowRunningInsecureContent", "webSecurity"]),
                             ({"nodeIntegration": [False, True], "webSecurity": False},
                              ["allowRunningInsecureContent", "nodeIntegration", "sandbox", "webSecurity"]),
                             # what can't be told is named only where nothing is refused: in one combination, and in another one
                             ({"experimentalFeatures": None}, ["experimentalFeatures"]),
                             ({"allowRunningInsecureContent": False, "experimentalFeatures": None, "webSecurity": False}, ["webSecurity"]),
                             ({"allowRunningInsecureContent": False, "experimentalFeatures": None, "webSecurity": [False, True]}, ["webSecurity"])):
            r["values"] = dict(values, **{n: {"provenance": "unresolved" if v is None else "explicit", "value": v} for n, v in change.items()})
            with self.subTest(change), self.m.watching():
                try:
                    p.check_configurations(self.r, content)
                    self.fail("it was taken")
                except s.Refused:
                    pass
                got = self.m.ask("configurations")
                self.assertEqual(got["preferences"], want)
                line = tr.line({"kind": "configuration-refused", "creation": got["kind"], "reason": "no-class", "preferences": got["preferences"], "attribute": None})
                p.read_line(c.canonical(line) + b"\n", content)
                lines += 1
        self.assertEqual(lines, 7)

    def test_both_floors(self):
        self.r["requirements"]["webkit"] = "9625.2.8.11.10"
        self.put()
        self.assertEqual(self.m.cli("floors")["why"], "9625.2.8.11.10 " + tr.requirements()["webkit"]["floor"])

    def test_statuses(self):
        """spec: contentlib.got_worse, over each status that a receipt can have and each that the content can"""
        inventory = variant.BASE["inventory.json"]
        entry = [x for x in inventory["entries"] if c.in_ranges(x["electron"], tr.VERSION)][0]
        told = [f for f in self.r["findings"] if "id" in f][0]
        for before in c.STATUSES:
            for now in c.STATUSES + (None,):
                changed = copy.deepcopy(inventory)
                own = [x for x in changed["entries"] if x["id"] == entry["id"]][0]
                own["status"] = now or "full"
                if now is None:
                    own["electron"] = [["1.0.0", "1.0.1"]]
                for mode in ("strict", "no-strict"):
                    self.r["mode"] = mode
                    one = dict(told, id=entry["id"], outcome="unresolved", status=before, note="x")
                    self.r["findings"] = [one, dict(one, note="y")]
                    opened = self.m.content(True, inventory=changed)
                    self.assertTrue(opened["ok"], opened)
                    self.put()
                    got, worse = self.m.cli("statuses"), c.got_worse(before, now)
                    self.assertEqual(got["worse"], [{"before": before, "entry": entry["id"], "now": now}] if worse else [])
                    self.assertEqual(got["ok"], not worse or mode != "strict", (before, now, mode))
                    if not got["ok"]:
                        self.assertRegex(got["why"], "^statuses: .*" + re.escape(entry["id"]))

    def test_a_finding_with_candidates_has_no_status(self):
        self.r["findings"] = [f for f in self.r["findings"] if "candidates" in f]
        self.assertTrue(self.r["findings"])
        self.put()
        self.assertEqual(self.m.cli("statuses"), {"ok": True, "why": "", "worse": []})

    def addon(self, **asked):
        return self.m.cli("addons", **dict({"modules": 137, "napi": 10, "product": "libcxx22", "version": "22.1.8-mavericks.3"}, **asked))

    def test_addons(self):
        addon = self.r["requirements"]["node"][0]
        path = addon["path"]

        def needs(cxx=None, **what):
            self.r["requirements"]["node"] = [dict({"path": path}, **(dict(what, cxx_runtime=cxx) if cxx else what))]
            self.put()
        for napi, fine in ((9, False), (10, True), (11, True)):
            needs(napi=10)
            self.assertEqual(self.addon(napi=napi)["ok"], fine, napi)
        for modules, fine in ((136, False), (137, True), (138, False)):
            needs(modules=137)
            self.assertEqual(self.addon(modules=modules)["ok"], fine, modules)
        refused = 0
        for required in ({"product": "system"}, {"product": "libcxx22", "min_version": "22.1.8-mavericks.2"},
                         {"product": "libcxx22", "min_version": "22.1.8-mavericks.10"}, {"product": "libcxx22", "min_version": "22.2.0-mavericks.1"}):
            needs(required, napi=1)
            for product, version in (("system", None), ("libcxx22", "22.1.8-mavericks.3"), ("libcxx22", "22.1.8-mavericks.10"),
                                     ("libcxx22", "23.0.0-mavericks.1"), ("libcxx23", "23.0.0-mavericks.1"), ("libcxx22", "22.1.9")):
                try:
                    c.check_cxx_runtime(required, {"product": product, "version": version})
                    want = True
                except c.ContentError:
                    want = False
                got = self.addon(product=product, version=version)
                self.assertEqual(got["ok"], want, (required, product, version, got))
                refused += not want
                if not want:
                    self.assertIn(path, got["why"])
        self.assertGreater(refused, 10)
        self.assertRegex(self.addon(product=None, version=None)["why"], "^addons: ")

    def test_what_the_addons_lack(self):
        """spec: observation-schema.json, requirement-refused -- one word for all of them: `addon` if a Node of other numbers is
        needed for any, wherever it is in the list, and `cxx-runtime` if another C++ library is all that is"""
        def on(product, *least):
            return {"napi": 1, "cxx_runtime": dict({"product": product}, **{"min_version": v for v in least})}
        paths = [x["path"] for x in self.r["requirements"]["node"]]
        self.assertEqual(len(paths), 3)

        def put(needs):
            """NEEDS, in the receipt's order, and then addons that every Node will do for"""
            self.r["requirements"]["node"] = [dict(n, path=x) for n, x in zip(needs + [{"napi": 1}] * 3, paths)]
            self.put()
        fine, newer, other = on("libcxx22", "22.1.8-mavericks.2"), on("libcxx22", "22.1.8-mavericks.60"), on("system")
        numbers, module, both = {"napi": 11}, {"modules": 136}, dict(on("system"), napi=11)
        words = collections.Counter()
        for needs, want, at in (([], None, None), ([fine], None, None), ([newer], "cxx-runtime", 0), ([fine, other], "cxx-runtime", 1),
                                ([numbers], "addon", 0), ([module], "addon", 0), ([both], "addon", 0),
                                ([newer, numbers], "addon", 1), ([other, fine, module], "addon", 2), ([numbers, newer], "addon", 0)):
            with self.subTest(needs):
                put(needs)
                got = self.addon()
                self.assertEqual((got["ok"], got["requirement"]), (want is None, want), got)
                self.assertEqual([i for i, x in enumerate(paths) if x in got["why"]], [] if at is None else [at], got)
                words[want] += 1
        self.assertEqual(words, {None: 2, "cxx-runtime": 2, "addon": 6})
        # the files' library would do, and the one that dyld took is older
        put([newer])
        self.assertEqual(self.addon(version="22.1.8-mavericks.60")["requirement"], None)
        self.assertEqual(self.addon(version="22.1.8-mavericks.55")["requirement"], "cxx-runtime")


class Limits(unittest.TestCase):
    """spec: receipt-schema.json, limits -- what is over one is refused. The product's own would need 400 MB, so this is a
    build with 1,000,000 bytes and 30,000 values, whose depth is the product's."""

    BYTES, VALUES = 1000000, 30000

    def setUp(self):
        if "SMALL_CLI" not in os.environ:
            self.skipTest("no SMALL_CLI")
        with mock.patch.dict(os.environ, ACCEPT_CLI=os.environ["SMALL_CLI"]):
            self.cli = a.CLI()
        self.addCleanup(self.cli.close)
        self.assertTrue(self.cli("content")["ok"])
        self.schema = dict(p.RECEIPT, limits=dict(p.RECEIPT["limits"], bytes=self.BYTES, values=self.VALUES))

    def verdict(self, data):
        # from a file, because the request is JSON too, within the same limits
        resources = os.path.join(a.tempfile.mkdtemp(dir=a.TEMP), "Some.app", "Contents", "Resources")
        os.makedirs(os.path.join(resources, "drydock-electron"))
        for name, text in (("receipt.json", data), ("receipt.json.sha256", (a.sha(data) + "\n").encode("ascii"))):
            with open(os.path.join(resources, "drydock-electron", name), "wb") as f:
                f.write(text)
        got, error = self.cli("open", resources=resources), None
        try:
            p.read_receipt(data, (a.sha(data) + "\n").encode("ascii"), p.CONTENT, self.schema)
        except s.Refused as e:
            error = str(e)
        self.assertEqual(got["ok"], error is None, (got, error))
        self.assertEqual(got["why"].split(":")[0], (error or "").split(":")[0], (got, error))
        return got["why"]

    def filled(self, size):
        """The sample, made SIZE bytes long by the notes of its findings."""
        r = copy.deepcopy(receipts.SAMPLE)
        told = [f for f in r["findings"] if "id" in f][0]
        r["findings"] = [dict(told, note="%05d" % n + "x" * 400) for n in range(900)]
        while True:
            room = size - len(c.canonical(r))
            if room <= 0:
                break
            for f in r["findings"]:
                more = min(room, 1000 - len(f["note"]))
                f["note"] += "x" * more
                room -= more
            if room:
                r["findings"].append(dict(told, note="%05d" % len(r["findings"]) + "x"))
                r["findings"][-1]["note"] = "%05d" % (len(r["findings"]) - 1)
        data = c.canonical(r)
        self.assertEqual(len(data), size)
        return data

    def test_bytes(self):
        self.assertEqual(self.verdict(self.filled(self.BYTES)), "")
        self.assertRegex(self.verdict(self.filled(self.BYTES + 1)), "^file: ")

    def test_values(self):
        def count(value):
            return 1 + sum(count(v) for v in (value.values() if isinstance(value, dict) else value if isinstance(value, list) else ()))

        def filled(more):
            """The sample with this many values more: three for each file that was removed, and one for each switch."""
            r = copy.deepcopy(receipts.SAMPLE)
            r["files"]["removed"] = [{"path": "Contents/r/%05d" % i, "reason": "x"} for i in range(more // 3)]
            r["configurations"]["app"]["switches"]["value"] = ["a=1", "a=2"][:more % 3]
            return c.canonical(r)
        own = count(json.loads(filled(0).decode("utf-8")))
        for more in range(3):
            self.assertEqual(count(json.loads(filled(self.VALUES - own - more).decode("utf-8"))), self.VALUES - more)
            self.assertEqual(self.verdict(filled(self.VALUES - own - more)), "")
            self.assertRegex(self.verdict(filled(self.VALUES - own + 1 + more)), "^file: .*values")

    def test_depth(self):
        for n in (64, 65, 1000):
            self.assertRegex(self.verdict(b"[" * n + b"]" * n), "^(file|interface): ")

    def test_values_as_json(self):
        for canonical in (True, False):
            self.assertTrue(self.cli.json(b"[" + b"0," * (self.VALUES - 2) + b"0]", canonical)["ok"])
            got = self.cli.json(b"[" + b"0," * (self.VALUES - 1) + b"0]", canonical)
            self.assertFalse(got["ok"])
            self.assertIn("values", got["why"])


if __name__ == "__main__":
    unittest.main()
