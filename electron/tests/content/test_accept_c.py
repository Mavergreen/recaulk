# platform: host-agnostic -- python3, and the accept_cli that tests/electron/accept-c.sh builds, named by ACCEPT_CLI
# spec: electron/content/contentlib.py, electron/content/defaultslib.py -- the reference that the C must agree with
#   usage: ACCEPT_CLI=PROGRAM python3 test_accept_c.py [TestCase...]
#          SHARD=N/M runs that part of the random creations; without it, all of them
import atexit
import collections
import contextlib
import copy
import hashlib
import io
import json
import os
import random
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [os.path.normpath(os.path.join(HERE, "..", "..", "content")), HERE]
import contentlib as c  # noqa: E402
import defaultslib as d  # noqa: E402
import receipts  # noqa: E402
import test_content  # noqa: E402
import test_defaults as t  # noqa: E402
import variant  # noqa: E402

SEED, CREATIONS = 20261225, 20000
TEMP = tempfile.mkdtemp(prefix="accept-c.")
atexit.register(shutil.rmtree, TEMP)


class CLI:
    """The C program, one request at a time."""

    def __init__(self):
        self.p = subprocess.Popen([os.environ["ACCEPT_CLI"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def __call__(self, op, **request):
        self.p.stdin.write(json.dumps(dict(request, op=op)).encode("ascii") + b"\n")
        self.p.stdin.flush()
        line = self.p.stdout.readline()
        if not line:
            raise AssertionError("accept_cli died, %s, at %s %r" % (self.p.wait(), op, repr(request)[:2000]))
        return json.loads(line.decode("utf-8"))

    def json(self, data, canonical=True):
        return self("json", hex=data.hex(), canonical=canonical)

    def close(self):
        self.p.stdin.close()
        self.p.stdout.close()
        if self.p.wait():
            raise AssertionError("accept_cli ended with %d" % self.p.returncode)


class JSON(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cli = CLI()
        cls.addClassCleanup(cls.cli.close)

    def agree(self, data):
        got = self.cli.json(data)
        try:
            c.loads_canonical(data)
        except c.ContentError as e:
            self.assertFalse(got["ok"], (data[:200], str(e)))
        else:
            self.assertTrue(got["ok"], (data[:200], got))
            self.assertEqual(got["text"].encode("utf-8"), data)

    def test_the_content(self):
        for n in c.FILES:
            with open(os.path.join(c.C0, n), "rb") as f:
                self.agree(f.read())

    def test_scheme_privileges_match_wk(self):
        self.assertTrue(self.cli("scheme-wk", item="allowServiceWorkers+corsEnabled+secure+standard+supportFetchAPI")["ok"])
        for refused in (
            None, "", "none", "built-in", "standard", "secure+standard",
            "secure+standard+supportFetchAPI",
            "corsEnabled+secure+standard+supportFetchAPI",
            "allowServiceWorkers+secure+standard+supportFetchAPI",
            "allowServiceWorkers+bypassCSP+corsEnabled+secure+standard+supportFetchAPI",
            "allowServiceWorkers+corsEnabled+secure+standard+stream+supportFetchAPI",
            "standard+secure+corsEnabled+allowServiceWorkers+supportFetchAPI",
            "allowServiceWorkers+corsEnabled+secure+secure+standard+supportFetchAPI",
        ):
            self.assertFalse(self.cli("scheme-wk", item=refused)["ok"], refused)

    def test_canonical_or_refused_as_the_reference_says(self):
        for data in (b"", b" ", b"1", b"-1", b"0", b"-0", b"01", b"1.0", b"1e2", b"+1", b"-", b"1 ", b" 1", b"1,", b"nul", b"null",
                     b"true", b"false", b"True", b"NaN", b"Infinity", b"9007199254740991", b"-9007199254740991",
                     b"9007199254740992", b"99999999999999999999999", b'""', b'"', b'"a', b'"\\"', b'"\\"\\\\"', b'"\\/"', b'"/"',
                     b'"\\n\\r\\t\\b\\f"', b'"\\u000a"', b'"\\u001f"', b'"\\u001F"', b'"\x1f"', b'"\x7f"', b'"\\u0041"', b'"\\x"',
                     b'"\\u12"', b'"\\u00e9"', b'"\xc3\xa9"', b'"\xc3"', b'"\xc0\x80"', b'"\xed\xa0\x80"', b'"\xf4\x90\x80\x80"',
                     b'"\xf0\x9f\x98\x80"', b'"\xf0\x80\x80\x80"', b'"\xe0\x80\x80"', b'"\xff"', b'"\\ud800"', b'"\\ud83d\\ude00"',
                     b'"\\ude00"', b'"\\ud83dx"', b'"\\ud83d\\u0041"', b"[]", b"[1,2]", b"[1, 2]", b"[1,]", b"[,1]", b"[1", b"[", b"]", b"[1}",
                     b"{}", b'{"a":1}', b'{"a":1,"b":2}', b'{"b":1,"a":2}', b'{"a":1,"a":1}', b'{"a":1,"b":0,"a":2}', b'{"a"}',
                     b'{"a":}', b'{a:1}', b'{"a":1,}', b'{"a" :1}', b"{1:2}", b'{"a":1}x', b"\xef\xbb\xbf{}", b"{}\n", b"{}\x00",
                     b'{"":1}', b'{"\xf0\x90\x80\x80":2,"\xee\x80\x80":1}', b'{"\xee\x80\x80":1,"\xf0\x90\x80\x80":2}',
                     b'{"\\n":1,"a":2}', b'{"a":{"b":[{"c":null}]}}'):
            self.agree(data)

    def test_random_values(self):
        r = random.Random(8785)

        def value(depth):
            k = r.randrange(9 if depth else 6)
            if k < 2:
                return r.choice([None, True, False])
            if k < 4:
                return r.choice([0, -1, 7, r.randrange(-2 ** 53 + 1, 2 ** 53)])
            if k < 6:
                return text()
            if k < 7:
                return [value(depth - 1) for _ in range(r.randrange(4))]
            return {text(): value(depth - 1) for _ in range(r.randrange(6))}

        def text():
            return "".join(chr(r.choice([r.randrange(1, 0x80), r.randrange(0x80, 0x900), r.randrange(0xe000, 0x10000),
                                         r.randrange(0x10000, 0x110000)])) for _ in range(r.randrange(5)))
        for _ in range(3000):
            data = c.canonical(value(4))
            self.agree(data)
            broken = bytearray(data)
            broken[r.randrange(len(data))] = r.choice(b'\x00\x1f "\\,:[]{}019aun\x80\xc3\xed\xf0\xff')
            # spec: EHJSON.h -- a NUL is the one thing this reader refuses and the reference takes
            if b"\\u0000" not in broken:
                self.agree(bytes(broken))

    def test_any_form_is_read_when_it_need_not_be_canonical(self):
        for data, want in ((b' { "b" : 1 , "a" : [ 1.25 , -2.5e+3, 0.1 ] } ', '{"a":[1.25,-2.5e+3,0.1],"b":1}'),
                           (b'"\\ud83d\\ude00\\/\\u0041"', '"\U0001f600/A"'), (b"-0", "-0"), (b"9007199254740992", "9007199254740992")):
            self.assertEqual(self.cli.json(data, False), {"ok": True, "text": want})
        for data in (b'{"a":1,"b":2,"a":1}', b'"\\ud800"', b'"\xff"', b"01", b"1.", b".5", b"1e", b"NaN", b"[1 2]", b"1 1", b""):
            self.assertFalse(self.cli.json(data, False)["ok"], data)

    def test_its_own_bounds(self):
        for canonical in (True, False):
            for data, why in ((b"[" * 64 + b"]" * 64, None), (b"[" * 65 + b"]" * 65, "deep"), (b"[" * 1000 + b"]" * 1000, "deep"),
                              (b'{"a":' * 100000, "deep"), (b'"\\u0000"', "NUL"), (b'{"a\\u0000":1}', "NUL")):
                got = self.cli.json(data, canonical)
                self.assertEqual(got["ok"], why is None, data[:20])
                if why:
                    self.assertIn(why, got["why"])

    def test_a_reason_names_the_key_and_is_one_clean_line(self):
        self.assertIn('"twice"', self.cli.json(b'{"twice":1,"twice":2}')["why"])
        got = self.cli.json(('{"' + "\\n" + "\u00e9" * 300 + '":1,"' + "\\n" + "\u00e9" * 300 + '":2}').encode("utf-8"))["why"]
        self.assertNotIn("\n", got)
        for bad in "\x7f\x80\x9f\u200e\u200f\u2028\u202e\u2066\u2069\u061c":
            key = json.dumps("a" + bad + "\u00e9\u2030b", ensure_ascii=False).encode("utf-8")
            got = self.cli.json(b"{" + key + b":1," + key + b":2}")["why"]
            self.assertNotIn(bad, got, ascii(bad))
            self.assertIn("\u00e9\u2030b", got)
        self.assertLess(len(got.encode("utf-8")), 200)



class CannotSay(Exception):
    """A case that the C has no way to be asked, and why. MAY_SKIP has every reason that may be given."""


MAY_SKIP = {
    "a set": "the runtime has one real creation and one state of the app, and never alternatives. A recorded set is compared",
    "a switch that is not text": "EHAcceptSwitch and EHAcceptArgument take text, so the host converts it first",
    "an unknown class": "the C works out the classes the receipt's records use, and takes no names of classes",
    "a later fuse": "I = 1 has none, and the C has no list of them until a content does",
    "a receipt that both readers refuse": "its schema refuses more than the acceptance's reference, and by the same rule in both",
}


def sha(data):
    return hashlib.sha256(data).hexdigest()


class Mirror:
    """Asks the C what a function of the reference was asked, and compares the answers."""

    def __init__(self):
        self.cli, self.directories = CLI(), {}
        self.unchanged = None       # {the ids of what a caller promises not to change: its request}
        self.every_class = copy.deepcopy(variant.BASE["classes.json"])
        for x in self.every_class["classes"]:
            t.enforce(x)
        self.asked, self.skipped = 0, collections.Counter()
        self.references, self.changed = {}, {}      # contents by key, and what was put beside each
        self.key = None             # of the content that is open
        self.wanted = None          # what the reference returned for what is being compared
        self.refusals = collections.Counter()       # the rules by which both refused a receipt

    def ask(self, op, **request):
        self.asked += 1
        return self.cli(op, **request)

    # -- what the reference is given, as the C takes it

    def content(self, exact=False, built_in=True, **changed):
        """Opens the committed content with these files changed."""
        ids = tuple(sorted((n, id(x)) for n, x in changed.items()))
        if self.unchanged is not None and ids in self.unchanged:
            self.key, request = self.unchanged[ids]
            return self.ask("content", **request)
        files = {n.replace("_", "-") + ".json": x for n, x in changed.items()}
        files = {n: x for n, x in files.items() if x is not None and x != variant.BASE[n]}
        if "classes.json" in files and not exact:
            k = files["classes.json"]
            files["classes.json"] = dict(k, classes=sorted(k["classes"], key=lambda x: x["id"]))
        key = self.key = sha(repr(sorted((n, c.canonical(x)) for n, x in files.items())).encode("utf-8"))
        if key not in self.directories:
            where = os.path.join(TEMP, key)
            data = {n: c.canonical(files.get(n, x)) for n, x in variant.BASE.items()}
            m = copy.deepcopy(files.get("content.json", variant.BASE["content.json"]))
            m["files"] = {n: sha(b) for n, b in data.items() if n != "content.json"}
            m["defaults_table"]["sha256"] = m["files"]["defaults-table.json"]
            data["content.json"] = c.canonical(m)
            os.makedirs(where, exist_ok=True)
            for n, b in data.items():
                with open(os.path.join(where, n), "wb") as f:
                    f.write(b)
            self.directories[key] = where
            self.references[key] = dict(variant.BASE, **files)
        request = {"directory": self.directories[key]} if files or built_in is False else {}
        if self.unchanged is not None:
            self.unchanged[ids] = key, request
        return self.ask("content", **request) if files or not built_in else self.cli("content")

    def reference(self):
        """The reference's own of the content that is open."""
        if isinstance(self.references[self.key], dict):
            self.references[self.key] = receipts.p.Content(self.references[self.key])
        return self.references[self.key]

    def same_verdict(self, op, reference, *a, **request):
        """The C's answer to OP, which must have the REFERENCE's verdict on A: both take it, or both refuse by one rule."""
        try:
            why = reference(*a) and None
        except receipts.p.s.Refused as e:
            why = str(e)
        got = self.ask(op, **request)
        assert got["ok"] == (why is None), (op, "the reference: %s" % why, got)
        if why:
            rule = why.split(":")[0]
            assert got["why"].startswith(rule + ": "), (op, "the reference: %s" % why, got)
            self.refusals[rule] += 1
        return got

    @staticmethod
    def app_record(value):
        def record(provenance, value):
            return {"provenance": provenance, "value": value}
        if isinstance(value, d.OneOf):
            raise CannotSay("a set")
        if value is d.UNRESOLVED:
            return record("unresolved", None)
        if value is d.ENFORCED:
            return record("enforced", None)
        if isinstance(value, list):
            known = [i for i in value if i is not d.UNRESOLVED and i is not d.ENFORCED]
            word = "unresolved" if any(i is d.UNRESOLVED for i in value) else "enforced" if len(known) < len(value) else "explicit"
            return record(word, known)
        return record("explicit", value)

    @staticmethod
    def recorded(r):
        """One recorded creation, as the receipt has it."""
        def value(v):
            return sorted(v, key=c.canonical) if isinstance(v, d.OneOf) else None if v is d.UNRESOLVED else v
        return {"kind": r["kind"], "values": {
            n: dict(x, value=value(x["value"])) if isinstance(x, dict) and "value" in x else x for n, x in r["values"].items()}}

    def receipt(self, version, app, creations=()):
        """Has both readers read a whole receipt with these records, and both judge it for a launch."""
        content = self.reference()
        r = receipts.whole(version, {n: self.app_record(v) for n, v in app.items()}, [self.recorded(x) for x in creations],
                           content.table, content.revision, content.files["classes.json"]["classes"][0]["id"])
        data, checksum = receipts.packed(r)
        got = self.same_verdict("receipt", receipts.p.read_receipt, data, checksum, content, hex=data.hex())
        if got["ok"]:
            self.same_verdict("configurations", receipts.p.check_configurations, r, content)
        elif self.wanted is not None:
            raise CannotSay("a receipt that both readers refuse")
        return got

    def compare(self, name, result, *a, **k):
        self.wanted = result
        try:
            getattr(self, name)(result, *a, **k)
        except CannotSay as e:
            self.skipped[e.args[0]] += 1
        finally:
            self.wanted = None

    @staticmethod
    def path(p):
        """The tests' absolute paths, as ones in the payload."""
        return "app" + p

    def given(self, row, prefs, relative=None):
        """{"explicit", "store", "preload"} of preferences as the reference takes them."""
        known = {p["name"]: p for p in row["preferences"]} if row else {}
        out = {"explicit": {}, "store": None, "preload": None}
        for n, v in prefs.items():
            if isinstance(v, d.OneOf) or (isinstance(v, dict) and any(isinstance(x, d.OneOf) for x in v.values())):
                raise CannotSay("a set")
            if v is d.ABSENT:
                continue
            unset = v is None and n in known and known[n]["null"] == "unset"
            if n == "session":
                name = v.get("partition", False) if isinstance(v, dict) else False
                out["store"] = None if unset else "" if name is None else name if isinstance(name, str) else False
            elif n == "preload":
                if unset or (isinstance(v, str) and not v.startswith("/")):
                    out["preload"] = ""
                    continue
                at = (relative or self.path)(v) if isinstance(v, str) else None
                out["preload"] = False if at is None else at
            elif v is d.UNRESOLVED:
                # the runtime has a real value, so what cannot be read is one of a wrong type
                types = known[n]["types"] if n in known else []
                out["explicit"][n] = [x for x, t in ((0, "number"), ("?", "string"), (True, "boolean")) if t not in types][0]
            else:
                out["explicit"][n] = v
        return out

    def creation(self, table, version, kind, prefs, handlers=t.NO_HANDLERS, decided=(), relative=None):
        try:
            row = d.version_row(table, version)
        except c.ContentError:
            row = None
        return dict(self.given(row, prefs, relative), kind=kind, handlers=handlers, decided=sorted(decided), opener=None)

    # -- the reference's functions. RESULT is what it returned, or None where it refused

    def classify(self, result, classes, constraints, preferences, table, version, creation, app):
        opened = self.content(classes=classes, constraints=constraints, preferences=preferences, defaults_table=table)
        if not opened["ok"]:
            assert result is None, opened
            return
        got = self.receipt(version, app)
        if got["ok"]:
            prefs = creation["preferences"]
            if creation["unknown_keys"]:
                prefs = dict(prefs, **{"(unknown)": 0})
            got = self.ask("explain", creation=self.creation(table, version, creation["kind"], prefs, creation["handlers"]))
        if result is None:
            assert not got["ok"], got
            return
        assert got["ok"], got
        outcome, found = result
        said = got["said"]
        assert said["outcome"] == outcome, (result, said)
        if outcome == "supported":
            assert said["class"] == found, (result, said)
        else:
            assert said["class"] is None
            ids = [x["id"] for x in classes["classes"]]
            # of several classes that it misses by as many names, the first one's are said
            if outcome != "unsupported" or ids == sorted(ids):
                assert sorted(set(said["names"]) - {"(unknown)"}) == found, (result, said)

    def same_effective(self, want, said, unread, path=None):
        for n, v in want.items():
            if n == "session":
                continue
            if n == "remote":
                continue
            if n == "partition":
                name = said["partition"]
                got = d.UNRESOLVED if name is None else "default" if not name else "persist" if name.startswith("persist:") else "memory"
            elif n in unread:
                got = d.UNRESOLVED
            else:
                got = said[n]
            if n == "preload" and isinstance(v, str):
                v = (path or self.path)(v)
            assert d.same(got, v), (n, v, got)
        assert set(said) | set(unread) >= set(want) - {"remote", "session"}, (want, said)

    def enforced(self, table):
        return self.content(classes=self.every_class, defaults_table=table)

    def whole_app(self, version, app):
        return dict({n: v for n, v in t.NO_APP.items() if n not in d.APP_RECORDS}, fuses=t.FUSES.get(version, []), **app)

    def effective(self, result, table, version, explicit, app):
        got = self.enforced(table)
        assert got["ok"], got
        got = self.receipt(version, self.whole_app(version, app))
        if got["ok"]:
            got = self.ask("explain", creation=self.creation(table, version, "browser-window", explicit))
        if result is None:
            assert not got["ok"] or got["said"]["outcome"] != "supported", got
            return
        assert got["ok"], got
        self.same_effective(result, got["said"]["effective"], got["said"]["unread"])

    def child(self, result, table, version, opener, features, overrides, app, how="window_open", opener_kind="browser-window",
              decided=None):
        assert self.enforced(table)["ok"]
        got = self.receipt(version, self.whole_app(version, app))
        if got["ok"]:
            row = d.version_row(table, version)
            asked = dict(self.creation(table, version, "window-open", {}), opener={
                "creation": self.creation(table, version, opener_kind, opener),
                "features": self.given(row, dict(features, preload=None))["explicit"],
                "hooks": {n: self.given(row, p) for n, p in overrides.items()}, "link": how == "link_open"})
            got = self.ask("explain", creation=asked)
        if result is None:
            assert not got["ok"], got
            return
        assert got["ok"], got
        assert got["said"]["decided"] == sorted(decided), (decided, got)
        self.same_effective(d.effective(table, version, result, app), got["said"]["effective"], got["said"]["unread"])

    def check_recorded(self, result, classes, constraints, preferences, table, version, creation, app, records, relative, decided=(),
                       applied=(), sandboxed=False, observed=None):
        got = self.content(classes=classes, constraints=constraints, preferences=preferences, defaults_table=table)
        if got["ok"]:
            got = self.receipt(version, app, records)
        if got["ok"] and sandboxed:
            got = self.ask("use", name="enable_sandbox")
        for item in applied:
            if got["ok"]:
                name, _, value = item.partition("=")
                got = self.ask("switch", name=name, value=value)
        if got["ok"]:
            prefs = creation["preferences"]
            if creation["unknown_keys"]:
                prefs = dict(prefs, **{"(unknown)": 0})
            got = self.ask("create", creation=self.creation(table, version, creation["kind"], prefs, creation["handlers"], decided, relative))
        assert got["ok"] == (result is not None), (result, got)
        assert result is not None or got["why"], got
        if result is None:
            return
        assert got["class"] == result, (result, got)
        start = "the receipt does not record "
        assert sorted(got["names"]) == sorted(observed), (observed, got)
        assert sorted(observed) == ([] if not got["why"] else sorted(got["why"][len(start):].split(", "))), (observed, got)
        real = d.effective(table, version, {n: v for n, v in creation["preferences"].items()
                                            if n in {p["name"] for p in d.version_row(table, version)["preferences"]}},
                           dict(app, enable_sandbox=sandboxed or app["enable_sandbox"]))
        self.same_effective(real, got["effective"], [n for n, v in real.items() if v is d.UNRESOLVED], relative)

    def check_app_use(self, result, app, name, item=None):
        self.content()
        # an app of a version that has no fuses, as these have none
        got = self.receipt(t.V9, app)
        assert got["ok"], got
        self.agree(result, self.ask("use", name=name, item=item))

    @staticmethod
    def agree(result, got):
        assert got["ok"] == (result is not None), (result, got)
        assert got["ok"] or got["why"], got

    def using(self, classes, ids):
        """A receipt of a window in each of these classes."""
        own = {"A1-sandboxed": {}, "A2-no-preload": {"preload": None}, "A3-webview-embedder": {"webviewTag": True}}
        if not set(ids) <= set(own):
            raise CannotSay("an unknown class")
        got = self.content(classes=classes)
        return self.receipt(t.PASEO, t.no_app(t.PASEO), [record(**own[i]) for i in ids]) if got["ok"] else got

    def check_switch(self, result, classes, ids, name, value=None):
        if value is not None and not isinstance(value, str):
            raise CannotSay("a switch that is not text")
        got = self.using(classes, ids)
        self.agree(result, self.ask("switch", name=name, value=value) if got["ok"] else got)

    def check_argument(self, result, classes, ids, text):
        if text is not None and not isinstance(text, str):
            raise CannotSay("a switch that is not text")
        got = self.using(classes, ids)
        self.agree(result, self.ask("argument", argument=text) if got["ok"] else got)

    def check_fuses(self, result, version, items):
        if c.LATER_FUSES:
            raise CannotSay("a later fuse")
        table = copy.deepcopy(variant.BASE["defaults-table.json"])
        table["versions"] = table["versions"][-1:]
        table["versions"][0]["electron"] = [[version, None]]
        got = self.content(defaults_table=table)
        assert got["ok"], got
        self.agree(result, self.receipt(version, dict(t.NO_APP, fuses=items)))

    def validate_content(self, result, directory):
        # the C checks less, so it may take what the builder refuses; EHContentOpen is for tests
        got = self.ask("content", directory=directory)
        assert result is None or got["ok"], got

    def validate_classes(self, result, classes, constraints, preferences):
        got = self.content(True, classes=classes, constraints=constraints, preferences=preferences)
        assert result is None or got["ok"], got

    # -- in place of the reference's functions, for as long as a test runs

    @contextlib.contextmanager
    def watching(self):
        inside = []

        def wrap(module, name):
            real = getattr(module, name)

            def both(*a, **k):
                if inside:
                    return real(*a, **k)
                inside.append(name)
                try:
                    if name in ("child", "check_recorded"):
                        key = "decided" if name == "child" else "observed"
                        if k.get(key) is None:
                            k[key] = set()
                    error = None
                    try:
                        result = real(*a, **k)
                    except c.ContentError as e:
                        result, error = None, e
                    self.compare(name, True if result is None and not error else result, *a, **k)
                    if error:
                        raise error
                    return result
                finally:
                    inside.pop()
            return mock.patch.object(module, name, both)
        with contextlib.ExitStack() as all_of_them:
            for module, name in ((d, "classify"), (d, "effective"), (d, "child"), (d, "check_recorded"), (d, "check_app_use"),
                                 (c, "check_switch"), (c, "check_argument"), (c, "check_fuses"), (c, "validate_content"), (c, "validate_classes")):
                all_of_them.enter_context(wrap(module, name))
            yield


def record(kind="browser-window", version=t.PASEO, **values):
    """As Recorded.record in test_defaults.py."""
    r = t.Recorded("record")
    r.setUp()
    return r.record(kind, version, **values)


# Every case of the reference that the C is not asked. A case that is here and is asked fails, and so does one that is not
# here and is not asked.
GUEST = "the runtime's JavaScript works out a guest and its attributes, and the C gets the finished preferences"
TABLES = "it is about ids, aliases, findings and statuses, which are the analyzer's. The acceptance reads neither file"
BUILD = "it is about the content's own text or how a later one may differ, which is its builder's to check"
NOT_IN_C = {
    "test_content": {
        "Arrays.test_the_grammar_gives_the_order_of_every_array": "test_the_built_in_files_are_the_committed_ones: the C takes the same files",
        "Arrays.test_the_schemas_say_the_same": "both read the schemas",
        "Files.test_canonical_and_complete": "JSON.test_the_content reads the same files",
        "Files.test_manifest_digests": "Content.test_the_built_in_files_are_the_committed_ones",
        "Files.test_build_is_what_is_committed": BUILD,
        "Classes.test_a_status_that_got_worse": TABLES,
        "Classes.test_provenance": "test_receipt_c.py's Damaged and Reference",
        "Classes.test_records": BUILD,
        "CxxRuntime.test_an_addon_recorded_as_pure_c": "the loader checks an addon's libraries",
        "CxxRuntime.test_check": "test_receipt_c.py's Launch.test_addons",
        "Revisions.test_an_id_that_informs_never_gets_worse": BUILD,
        "Revisions.test_the_check_can_fail": BUILD,
        "EngineRows.test_a_loss_has_words": BUILD,
        "EngineRows.test_each_row_was_read": BUILD,
        "EngineRows.test_electron_s_defaults_are_taken_without_a_word": BUILD,
        "EngineRows.test_every_class_can_be_made": BUILD,
        "EngineRows.test_every_preference_has_a_row": BUILD,
        "EngineRows.test_what_must_be_stated_is_what_every_class_states": BUILD,
        "Spi.test_private_methods_it_implements": BUILD,
        "Spi.test_table_matches_the_document": BUILD,
    },
    "test_defaults": {
        "Children.test_node_in_worker_is_inherited_only_where_the_source_says": BUILD,
        "Guests.test_an_attribute_that_cannot_be_read_can_be_recorded": GUEST,
        "Guests.test_an_attributes_set_of_values": GUEST,
        "Guests.test_file_url": GUEST,
        "Guests.test_the_hook_rule": GUEST,
        "Guests.test_the_runtime_refuses_an_attribute_recorded_as_absent": GUEST,
        "Matching.test_none_is_three_values": "it calls a helper of the reference; Random has classes with this constraint",
        "Matching.test_one_of": "it calls a helper of the reference; Random has classes with this constraint",
        "Recorded.test_payload_path": "the host resolves a path on the disk, and the C gets one relative to the payload",
        "Validator.test_a_row_stays_on_one_side_of_each_change": BUILD,
        "Validator.test_accepts_the_stand_in": BUILD,
        "Validator.test_refuses": BUILD,
        "Validator.test_the_rows_of_16_to_19_say_what_a_preload_does": BUILD,
    },
}
for whole in ("Aliases", "Findings", "Inventory"):
    NOT_IN_C["test_content"].update(("%s.%s" % (whole, n), TABLES) for n in unittest.defaultTestLoader.getTestCaseNames(getattr(test_content, whole)))


class Reference(unittest.TestCase):
    """Every case of test_content.py and test_defaults.py, with the C beside the reference."""

    def cases(self, module):
        def flat(suite):
            for x in suite:
                if isinstance(x, unittest.TestSuite):
                    yield from flat(x)
                else:
                    yield x
        return flat(unittest.defaultTestLoader.loadTestsFromModule(module))

    def mirrored(self, module):
        m, silent = Mirror(), []
        for case in self.cases(module):
            before = m.asked
            result = unittest.TestResult()
            with m.watching():
                case.run(result)
            for _, trace in result.failures + result.errors:
                with self.subTest(case.id()):
                    self.fail(trace)
            if m.asked == before:
                silent.append(case.id())
        m.cli.close()
        said = {"%s.%s" % (module.__name__, n) for n in NOT_IN_C[module.__name__]}
        self.maxDiff = None
        self.assertEqual(sorted(set(silent) - said), [], "not run in C, and not in NOT_IN_C")
        self.assertEqual(sorted(said - set(silent)), [], "in NOT_IN_C, and run in C")
        self.assertLessEqual(set(m.skipped), set(MAY_SKIP))
        print("%s: %d requests of the C; not asked: %s" % (module.__name__, m.asked, dict(m.skipped)), file=sys.stderr)

    def test_content(self):
        self.mirrored(test_content)

    def test_defaults(self):
        self.mirrored(t)



class Content(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cli = CLI()
        cls.addClassCleanup(cls.cli.close)

    def test_the_built_in_files_are_the_committed_ones(self):
        got = self.cli("embedded")
        with open(os.path.join(c.C0, "content.json"), "rb") as f:
            own = f.read()
        self.assertEqual(got.pop("content.json"), sha(own))
        self.assertEqual(got, json.loads(own.decode("utf-8"))["files"])
        self.assertTrue(self.cli("content")["ok"])

    def test_sha256(self):
        r = random.Random(180)
        for n in list(range(130)) + [1000, 100000]:
            data = bytes(r.randrange(256) for _ in range(n))
            self.assertEqual(self.cli("sha256", hex=data.hex())["why"], sha(data), n)

    def test_versions(self):
        """spec: contentlib.version_key"""
        some = ["0.0.0", "1.0.0", "1.0.0-0", "1.0.0-1", "1.0.0-10", "1.0.0-9", "1.0.0-a", "1.0.0-a.1", "1.0.0-a.1.b", "1.0.0-a-b", "1.0.0--",
                "1.0.0-0a", "1.0.0-A", "9.4.4", "10.0.0", "19.1.9", "20.0.0-beta.2", "20.0.0-beta.12", "20.0.0", "1.2.10", "1.2.9", "1.10.0",
                "99999999999999999999.0.0", "100000000000000000000.0.0", "1.0.0-99999999999999999999", "1.0.0-100000000000000000000",
                "", "1", "1.2", "1.2.3.4", "01.0.0", "1.0.00", "1.0.0-", "1.0.0-01", "1.0.0-a..b", "1.0.0-a.", "1.0.0+x", " 1.0.0", "1.0.0\n",
                "1.0.x", "-1.0.0", "1.0.0-\u00e9"]

        def key(v):
            try:
                return c.version_key(v)
            except c.ContentError:
                return None
        for a in some:
            for b in some:
                x, y, got = key(a), key(b), self.cli("version", a=a, b=b)
                self.assertEqual(got["ok"], x is not None and y is not None, (a, b))
                if got["ok"]:
                    self.assertEqual(got["why"], "<" if x < y else ">" if x > y else "=", (a, b))

    def directory(self, change=lambda files: None):
        """The committed content's files after CHANGE, a function of {name: bytes}, with the digests as they come."""
        files = {}
        for n in c.FILES:
            with open(os.path.join(c.C0, n), "rb") as f:
                files[n] = f.read()
        change(files)
        where = tempfile.mkdtemp(dir=TEMP)
        for n, data in files.items():
            with open(os.path.join(where, n), "wb") as f:
                f.write(data)
        return where

    def refuses(self, why, change):
        got = self.cli("content", directory=self.directory(change))
        self.assertFalse(got["ok"], why)
        self.assertIn(why, got["why"])

    def test_a_content_that_is_not_whole(self):
        self.assertTrue(self.cli("content", directory=self.directory())["ok"])
        self.refuses("a file it does not know, x.json", lambda f: f.update({"x.json": b"{}"}))
        for n in c.FILES:
            self.refuses(n, lambda f: f.pop(n))
            self.refuses(n + ": not", lambda f: f.update({n: f[n] + b"\n"}))
        self.refuses("aliases.json is not the file content.json names", lambda f: f.update({"aliases.json": f["aliases.json"].replace(
            b'"via":["call"]', b'"via":["each"]', 1)}))
        self.refuses("I = 1", lambda f: f.update({"runtime.json": f["runtime.json"].replace(b'"interface":1', b'"interface":2')}))
        self.assertIn("No such file", self.cli("content", directory=TEMP + "/none")["why"])

    def test_a_field_that_the_acceptance_reads_is_never_missing(self):
        """Without any one of them, the content refuses. A missing constraint must not read as one that is met."""
        m, tried = Mirror(), 0
        self.addCleanup(m.cli.close)

        def every(value, path=()):
            if isinstance(value, (dict, list)):
                for k in list(value) if isinstance(value, dict) else [
                        n for n, x in enumerate(value) if n < 1 or (isinstance(x, dict) and x.get("when"))]:
                    if k in ("source", "sources", "webview", "meaning", "stand_in", "worlds"):
                        continue
                    if isinstance(value, dict):
                        yield path + (k,)
                    yield from every(value[k], path + (k,))
        base = {"classes": variant.BASE["classes.json"], "constraints": {k: v for k, v in variant.BASE["constraints.json"].items() if k != "kinds"}}
        base["defaults_table"] = variant.BASE["defaults-table.json"]
        for name, value in base.items():
            for path in every(value):
                changed = copy.deepcopy(variant.BASE[name.replace("_", "-") + ".json"])
                at = changed
                for k in path[:-1]:
                    at = at[k]
                del at[path[-1]]
                got = m.content(True, **{name: changed})
                tried += 1
                self.assertFalse(got["ok"], (name, path))
        self.assertGreater(tried, 130)



class Receipt(unittest.TestCase):
    """Its files, and its text. What is in it is test_receipt_c.py's."""

    def setUp(self):
        self.cli = CLI()
        self.addCleanup(self.cli.close)
        self.assertTrue(self.cli("content")["ok"])
        self.root = receipts.whole(t.PASEO, {n: Mirror.app_record(v) for n, v in t.no_app(t.PASEO).items()}, [
            Mirror.recorded(r) for r in (record(), record(webviewTag=True, partition=d.one_of("x", "persist:y")))])

    def bundle(self, data=None, digest=None):
        """The resources of a new bundle with this receipt."""
        data = c.canonical(self.root) if data is None else data
        resources = os.path.join(tempfile.mkdtemp(dir=TEMP), "Some.app", "Contents", "Resources")
        os.makedirs(os.path.join(resources, "drydock-electron"))
        self.put(resources, "receipt.json", data)
        self.put(resources, "receipt.json.sha256", (sha(data) + "\n").encode("ascii") if digest is None else digest)
        return resources

    @staticmethod
    def put(resources, name, data):
        with open(os.path.join(resources, "drydock-electron", name), "wb") as f:
            f.write(data)

    def refuses(self, why, resources):
        got = self.cli("open", resources=resources)
        self.assertFalse(got["ok"], why)
        self.assertIn(why, got["why"])

    def refused(self, why, data=None):
        got = self.cli("receipt", hex=(c.canonical(self.root) if data is None else data).hex())
        self.assertFalse(got["ok"], why)
        self.assertIn(why, got["why"])

    def test_a_whole_one(self):
        self.assertEqual(self.cli("open", resources=self.bundle()), {"ok": True, "why": ""})
        self.assertEqual(self.cli("receipt", hex=c.canonical(self.root).hex()), {"ok": True, "why": ""})

    def test_its_files(self):
        where = self.bundle()
        for name in ("receipt.json.sha256", "receipt.json"):
            os.remove(os.path.join(where, "drydock-electron", name))
            self.refuses("drydock-electron/%s: No such file" % name, where)
        self.refuses("No such file", os.path.join(os.path.dirname(os.path.dirname(where)), "None.app", "Contents", "Resources"))
        data = c.canonical(self.root)
        right = sha(data).encode("ascii")
        for digest in (b"", right, right[:-1] + b"\n", b"0" * 64 + b"\n", right.upper() + b"\n", right + b" ", right + b"\n\n",
                       b"\n" + right, right + b"  receipt.json\n"):
            self.assertFalse(self.cli("open", resources=self.bundle(data, digest))["ok"], digest)
        self.refuses("receipt.json.sha256 is not the hash of", self.bundle(data, b"0" * 64 + b"\n"))
        self.refuses("receipt.json.sha256 is not the hash of", self.bundle(data, b""))
        self.refuses("receipt.json.sha256 is not the hash of", self.bundle(data + b" ", right + b"\n"))
        self.refuses("it has 0 bytes", self.bundle(b""))

    def test_a_link_is_followed_only_inside_the_bundle(self):
        where = self.bundle()
        at = os.path.join(where, "drydock-electron", "receipt.json")
        os.rename(at, os.path.join(where, "real.json"))
        os.symlink("../real.json", at)
        self.assertTrue(self.cli("open", resources=where)["ok"])
        outside = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(where))), "real.json")
        os.rename(os.path.join(where, "real.json"), outside)
        os.remove(at)
        os.symlink(outside, at)
        self.refuses("a link to a file outside the bundle", where)
        # a name that only starts as the bundle's does is outside it
        beside = os.path.dirname(os.path.dirname(where)) + "-else"
        os.rename(outside, beside)
        os.remove(at)
        os.symlink(beside, at)
        self.refuses("a link to a file outside the bundle", where)
        os.remove(at)
        os.symlink("receipt.json", at)
        self.refuses("receipt.json: ", where)
        # the whole directory
        where, other = self.bundle(), self.bundle()
        shutil.rmtree(os.path.join(where, "drydock-electron"))
        os.symlink(os.path.join(other, "drydock-electron"), os.path.join(where, "drydock-electron"))
        self.refuses("a link to a file outside the bundle", where)
        # the bundle may itself be reached through a link
        link = os.path.join(tempfile.mkdtemp(dir=TEMP), "Link.app")
        os.symlink(os.path.dirname(os.path.dirname(other)), link)
        self.assertTrue(self.cli("open", resources=link + "/Contents/Resources")["ok"])

    def test_contents_or_resources_that_leave_the_bundle(self):
        other = self.bundle()
        app = os.path.dirname(os.path.dirname(other))
        plain = os.path.join(tempfile.mkdtemp(dir=TEMP), "x", "y", "z")
        shutil.copytree(other, plain)

        def linked(contents, resources):
            where = os.path.join(tempfile.mkdtemp(dir=TEMP), "Linked.app")
            os.makedirs(where if contents else os.path.join(where, "Contents"))
            if contents:
                os.symlink(contents, os.path.join(where, "Contents"))
            else:
                os.symlink(resources, os.path.join(where, "Contents", "Resources"))
            return os.path.join(where, "Contents", "Resources")
        for where in (linked(None, other), linked(None, plain), linked(os.path.join(app, "Contents"), None)):
            self.refuses("a link to a file outside the bundle", where)
        # one that stays inside is followed
        os.rename(other, os.path.join(app, "Real"))
        os.symlink("../Real", other)
        self.assertTrue(self.cli("open", resources=other)["ok"])
        for where in ("", "/", "/Contents/Resources", app, app + "/Contents", app + "/Contents/Resources/..", app + "/Contents/../Contents",
                      app + "/Contents/Resources/.", "/tmp/Resources"):
            self.refuses("not a bundle's Contents/Resources", where)

    def executable(self, resources):
        """A new executable of the bundle with these resources."""
        macos = os.path.join(os.path.dirname(resources), "MacOS")
        os.mkdir(macos)
        with open(os.path.join(macos, "z"), "wb"):
            pass
        return os.path.join(macos, "z")

    def test_each_way_to_start_an_app(self):
        """The paths are as _NSGetExecutablePath gives them on 10.9.5 for each start."""
        z = self.executable(self.bundle())
        macos, away = os.path.dirname(z), tempfile.mkdtemp(dir=TEMP)
        os.symlink(z, os.path.join(away, "z"))
        os.symlink(os.path.dirname(os.path.dirname(macos)), os.path.join(away, "Link.app"))
        # Contents linked to another app's is that whole app, its code and its receipt
        os.mkdir(os.path.join(away, "Linked.app"))
        os.symlink(os.path.dirname(macos), os.path.join(away, "Linked.app", "Contents"))
        for start in (z, away + "/z", macos + "/./z", macos + "/../MacOS/z", away + "/Link.app/Contents/MacOS/z",
                      away + "/Linked.app/Contents/MacOS/z"):
            self.assertEqual(self.cli("start", executable=start), {"ok": True, "why": ""}, start)

    def test_a_start_that_is_refused(self):
        def refuses(why, executable):
            got = self.cli("start", executable=executable)
            self.assertFalse(got["ok"], executable)
            self.assertIn(why, got["why"])
        other = self.bundle()
        for name in ("Resources", "drydock-electron"):      # linked out of the bundle, by each way to start it
            where = self.bundle()
            z, out = self.executable(where), where if name == "Resources" else os.path.join(where, name)
            shutil.rmtree(out)
            os.symlink(other if name == "Resources" else os.path.join(other, name), out)
            link = os.path.join(tempfile.mkdtemp(dir=TEMP), "z")
            os.symlink(z, link)
            macos = os.path.dirname(z)
            for start in (z, link, macos + "/./z", macos + "/../MacOS/z"):
                refuses("a link to a file outside the bundle", start)
        refuses("the executable: No such file", z + "-none")
        refuses("the executable: No such file", "")
        for start in ("/", "/bin/sh", os.path.join(other, "drydock-electron", "receipt.json")):
            refuses("not in a bundle's Contents/MacOS", start)
        loose = os.path.join(tempfile.mkdtemp(dir=TEMP), "MacOS")
        shutil.copytree(macos, loose)
        refuses("not a bundle's Contents/Resources", loose + "/z")

    def test_a_bundle_named_in_another_case(self):
        """On a disk that takes any case. A link inside may spell the bundle otherwise than the path it was started by."""
        where = self.bundle()
        shouted = where.replace("Some.app/Contents/Resources", "SOME.APP/CONTENTS/RESOURCES")
        if not os.path.exists(shouted):
            self.skipTest("this disk tells cases apart")
        self.assertTrue(self.cli("open", resources=shouted)["ok"])
        at = os.path.join(where, "drydock-electron", "receipt.json")
        os.rename(at, os.path.join(where, "real.json"))
        os.symlink(os.path.join(shouted, "real.json"), at)
        for path in (where, shouted):
            self.assertEqual(self.cli("open", resources=path), {"ok": True, "why": ""})

    def test_what_is_not_a_file(self):
        for make in (os.mkdir, os.mkfifo):
            where = self.bundle()
            at = os.path.join(where, "drydock-electron", "receipt.json")
            os.remove(at)
            make(at)
            self.refuses("receipt.json: it is not a file", where)

    def test_its_size_and_depth(self):
        where = self.bundle()
        with open(os.path.join(where, "drydock-electron", "receipt.json"), "r+b") as f:
            f.truncate(100 << 20)
        self.refuses("receipt.json: it is longer than", where)
        self.refuses("nested too deep", self.bundle(b"[" * 1000 + b"]" * 1000))
        self.refuses("nested too deep", self.bundle(b'{"interface":' * 1000 + b"1" + b"}" * 1000))

    def test_its_text(self):
        data = c.canonical(self.root)
        self.refused("canonical", data + b"\n")
        self.refused("canonical", json.dumps(self.root).encode("ascii"))
        self.refused('a key appears twice: "interface"', data[:-1] + b',"interface":1}')
        self.refused("something after", data + b"{}")
        for data in (b"null", b"[]", b"1", b'"x"'):
            self.refused("interface: ", data)

    def test_every_truncation(self):
        """Under AddressSanitizer where there is one, and with a guard page after each block on 10.9: accept-c.sh."""
        several = [x["values"]["partition"] for x in self.root["configurations"]["creations"] if x["values"]["partition"]["value"]][0]
        several["value"] = ["persist:y", "x\u00e9\U0001f600\n"]
        self.root["configurations"]["creations"].sort(key=c.canonical)
        data = c.canonical(self.root)
        self.assertTrue(self.cli("receipt", hex=data.hex())["ok"])
        self.assertEqual(self.cli("truncations", hex=data.hex()), {"json": 0, "receipts": 0, "tried": len(data)})

    def test_bytes_that_are_changed(self):
        r, data, took = random.Random(SEED), c.canonical(self.root), 0
        for _ in range(3000):
            broken = bytearray(data)
            for _ in range(r.randrange(1, 4)):
                at, how = r.randrange(len(broken)), r.randrange(3)
                if how == 0:
                    broken[at] = r.randrange(256)
                elif how == 1:
                    del broken[at:at + r.randrange(1, 30)]
                else:
                    broken[at:at] = broken[r.randrange(len(broken)):][:r.randrange(1, 30)]
            text, error = bytes(broken), None
            try:
                receipts.p.read_receipt(text, (sha(text) + "\n").encode("ascii"))
            except receipts.p.s.Refused as e:
                error = str(e)
            got = self.cli("receipt", hex=text.hex())
            took += got["ok"]
            # spec: EHJSON.h -- a NUL is the one thing this reader refuses and the reference takes further
            if b"\\u0000" not in text:
                self.assertEqual((got["ok"], got["why"].split(":")[0]), (error is None, (error or "").split(":")[0]), (error, got))
        self.assertLess(took, 400)


class State(unittest.TestCase):
    """What the C alone has: the shape of a creation, an opener inside it, and what the app has done."""

    def setUp(self):
        self.m = Mirror()
        self.addCleanup(self.m.cli.close)

    def start(self, records, classes=None, version=t.PASEO, **app):
        got = self.m.content(classes=classes or self.m.every_class)
        self.assertTrue(got["ok"], got)
        got = self.m.receipt(version, t.no_app(version, **app), records)
        self.assertTrue(got["ok"], got)

    def creation(self, **changed):
        return dict({"decided": [], "explicit": {}, "handlers": t.NO_HANDLERS, "kind": "browser-window", "opener": None,
                     "preload": "app.asar/p.js", "store": None}, **changed)

    def create(self, **changed):
        return self.m.cli("create", creation=self.creation(**changed))

    def refuses(self, why, **changed):
        got = self.create(**changed)
        self.assertFalse(got["ok"], changed)
        self.assertIn(why, got["why"])
        self.assertEqual((got["class"], got["effective"]), ("", None))
        return got["names"]

    def test_a_creation_of_another_shape(self):
        self.start([record()])
        self.assertEqual(self.create()["class"], "A1-sandboxed")
        whole = self.creation()
        for n in whole:
            got = self.m.cli("create", creation={k: v for k, v in whole.items() if k != n})
            self.assertFalse(got["ok"], n)
            self.assertIn("other fields", got["why"])
        self.refuses("other fields", zNew=1)
        for bad in (None, [], 1, "x", {}):
            self.assertFalse(self.m.cli("create", creation=bad)["ok"], bad)
        for why, bad in (("tray is not a kind", {"kind": "tray"}), ("not a kind", {"kind": None}), ("not an object", {"explicit": []}),
                         ("handlers", {"handlers": {"navigation": False, "permission": False}}),
                         ("permission is not a boolean", {"handlers": dict(t.NO_HANDLERS, permission=None)}),
                         ("decided", {"decided": ["b", "a"]}), ("decided", {"decided": None}), ("store", {"store": 1}), ("store", {"store": True}),
                         ("preload", {"preload": True}), ("session is in explicit", {"explicit": {"session": {}}}),
                         ("preload is in explicit", {"explicit": {"preload": "/x"}}), ("only a window-open", {"opener": {}}),
                         ("neither fromPartition", {"store": False}), ("noSuch", {"explicit": {"noSuch": 1}})):
            if bad == {"store": False}:
                k = copy.deepcopy(self.m.every_class)
                for x in k["classes"]:
                    x["partition"] = {"kind": "any"}
                self.start([record()], k)
            self.refuses(why, **bad)

    def test_a_preload_that_is_not_a_plain_path_of_the_payload(self):
        self.start([record()], session_preloads=True)
        for path in ("/", "/app/p.js", "app", "app/", "app.asar", "app.asar/", "app.asar/../p.js", "app.asar/./p.js", "app.asar//p.js",
                     "app.asar/a/..", "app.asar/p.js/", "other/p.js", "app.asar-x/p.js", "app.asar.unpacked", "../app/p.js"):
            self.refuses("is not a path in the app's payload", preload=path)
        self.refuses("not in the app's payload", preload=False)
        self.refuses("recorded set", preload="app.asar/P.js")
        for path in ("app/.p.js", "app.asar.unpacked/..a/b", "app/a b/\u00e9.js"):
            self.start([record(preload=path)])
            self.assertTrue(self.create(preload=path)["ok"], path)

    def test_a_preload_as_the_disk_names_it(self):
        """platform: HFS+ gives a name back decomposed, and the receipt has it composed"""
        composed, apart = "app.asar/\u00e9/\uac01.js", "app.asar/e\u0301/\u1100\u1161\u11a8.js"
        for value in (composed, d.one_of(composed, "app.asar/p.js")):
            self.start([record(preload=value)])
            for given in (composed, apart):
                self.assertTrue(self.create(preload=given)["ok"], ascii(given))
            # what is another file on a disk that tells cases apart, or another name on any
            for given in ("app.asar/\u00c9/\uac01.js", "app.asar/e/\uac01.js", "app.asar/\u00e9/\uac01\u200c.js", "app/\u00e9/\uac01.js"):
                self.refuses("recorded set", preload=given)

    def test_a_default_never_covers_another_preload_or_store(self):
        r = record(preload=None)
        for n in ("preload", "partition"):
            r["values"][n]["provenance"] = "default(%s)" % t.PASEO
        self.start([r], session_preloads=True)
        self.assertTrue(self.create(preload=None)["ok"])
        self.refuses("recorded set", decided=["preload"])
        self.refuses("recorded set", preload=None, decided=["partition"], explicit={"partition": "x"})
        self.refuses("recorded set", preload=None, decided=["partition"], store="x")

    def test_a_popup_is_worked_out_from_its_opener(self):
        opener = self.creation(explicit={"contextIsolation": True, "sandbox": True}, store="x")
        def popup(features=None, hooks=None, of=opener):
            return dict(kind="window-open", preload=None, opener={"creation": of, "features": features or {}, "hooks": hooks or {}, "link": False})
        self.start([record("window-open", preload=None, partition="x")])
        got = self.create(**popup({"contextIsolation": False, "webSecurity": False}))
        self.assertEqual((got["class"], got["effective"]["contextIsolation"], got["effective"]["webSecurity"], got["effective"]["partition"]),
                         ("A2-no-preload", True, True, "x"))
        # a hook's preload that is not absolute is none, and takes the opener's away where the popup starts with that
        v9 = {"contextIsolation": True, "sandbox": True, "enableRemoteModule": False}
        self.start([record("window-open", t.V9, **v9), record("window-open", t.V9, **dict(v9, preload=None))], version=t.V9)
        for preload, want in ((None, "app.asar/p.js"), ("", None)):
            got = self.create(**popup(of=dict(opener, explicit=v9, store=None), hooks={"new-window": {"explicit": {}, "preload": preload, "store": None}}))
            self.assertTrue(got["ok"], got)
            self.assertEqual(got["effective"]["preload"], want)
        self.start([record("window-open", preload=None, partition="x")])
        # a popup of that popup
        self.assertTrue(self.create(**popup(of=self.creation(**popup())))["ok"])
        # a page may ask for it only where its opener has it, and no class takes such a popup
        self.assertTrue(self.create(**popup({"webviewTag": True}))["ok"])
        self.refuses("webviewTag", **popup({"webviewTag": True}, of=dict(opener, explicit={"webviewTag": True})))
        self.refuses("sandbox", **popup(hooks={"setWindowOpenHandler": {"explicit": {"sandbox": False}, "preload": None, "store": None}}))
        self.refuses("no hook new-window", **popup(hooks={"new-window": {"explicit": {}, "preload": None, "store": None}}))
        self.refuses("a hook has other fields", **popup(hooks={"setWindowOpenHandler": {"explicit": {}}}))
        self.refuses("the opener has a preference that is not known, noSuch", **popup(of=dict(opener, explicit={"noSuch": 1})))
        self.refuses("preferences of its own", **dict(popup(), explicit={"sandbox": True}))
        self.refuses("preferences of its own", **dict(popup(), decided=["sandbox"]))
        for n in ("creation", "features", "hooks", "link"):
            bad = popup()
            del bad["opener"][n]
            self.refuses("only a window-open has an opener", **bad)
            bad["opener"][n] = None
            self.assertFalse(self.create(**bad)["ok"], n)

    def switches(self, *lists):
        k = copy.deepcopy(self.m.every_class)
        for x, values in zip(k["classes"], lists):
            x["app"]["switches"] = {"kind": "subset", "values": values}
        return k

    def test_a_switch_is_checked_against_the_classes_the_receipt_uses(self):
        k = self.switches(["lang"], [], ["lang=en"])
        def lang(*records, value="fr", **app):
            self.start(records, k, **app)
            return self.m.cli("switch", name="lang", value=value)["ok"]
        self.assertTrue(lang(record()))
        self.assertFalse(lang(record(), record(preload=None)))
        self.assertTrue(lang(record(preload=None), session_preloads=True))
        self.assertFalse(lang(record(), record(webviewTag=True)))
        self.assertTrue(lang(record(), record(webviewTag=True), value="en"))
        self.assertFalse(lang(record(webviewTag=d.one_of(True, False))))
        # no record, or one in no class: nothing says that any class is right
        self.assertFalse(lang())
        self.assertFalse(lang(record(sandbox=False)))
        self.assertFalse(lang(record("utility-process")))

    def test_what_was_allowed_counts_at_the_next_creation(self):
        k = self.switches(["lang", "x"], ["lang"], ["lang"])
        for op, asked in (("switch", {"name": "x", "value": None}), ("argument", {"argument": "--x=1"}), ("argument", {"argument": "-x"})):
            self.start([record()], k)
            self.assertTrue(self.m.cli(op, **asked)["ok"])
            self.assertTrue(self.create()["ok"])
            # the class is the real creation's, so one that allows no x does not take it
            self.refuses("unsupported", explicit={"webviewTag": True})
        # and an argument that is no switch does not count
        self.start([record(webviewTag=True)], k)
        self.assertTrue(self.m.cli("argument", argument="x=1")["ok"])
        self.assertTrue(self.create(explicit={"webviewTag": True})["ok"])

    def test_a_class_that_a_creation_turns_out_to_fall_in_joins_the_others(self):
        # the table decided a value that the record has otherwise, as after a corrected default
        k = t.fixture_classes(self.switches(["lang"], ["lang"], ["lang"]))
        k["classes"][-1]["app"]["switches"]["values"] = []
        self.start([record()], k)
        self.assertTrue(self.m.cli("switch", name="lang", value="en")["ok"])
        self.start([record()], k)
        got = self.create(explicit={"nodeIntegrationInSubFrames": True}, decided=["nodeIntegrationInSubFrames"])
        self.assertEqual(got["class"], "A9-test-frames", got)
        got = self.m.cli("switch", name="lang", value="en")
        self.assertFalse(got["ok"])
        self.assertIn("A9-test-frames", got["why"])

    def test_a_refused_switch_does_not_count(self):
        self.start([record()], self.switches(["lang"], [], []))
        for _ in range(2):
            self.assertFalse(self.m.cli("switch", name="no-sandbox", value=None)["ok"])
        self.assertTrue(self.create()["ok"])

    def test_reasons_name_what_was_refused(self):
        self.start([record()])
        for op, asked, name in (("switch", {"name": "no-sandbox", "value": "1"}, "no-sandbox"), ("argument", {"argument": "--no-sandbox"}, "no-sandbox"),
                                ("use", {"name": "scheme_privileges", "item": "bypassCSP"}, "bypassCSP"), ("use", {"name": "remote_package"}, "remote_package"),
                                ("use", {"name": "session_preloads"}, "session_preloads"),
                                ("use", {"name": "session_preloads", "item": "service-worker"}, "service-worker"), ("use", {"name": "other"}, "other")):
            got = self.m.cli(op, **asked)
            self.assertFalse(got["ok"], asked)
            self.assertIn(name, got["why"])
        self.refuses("webSecurity", explicit={"webSecurity": False})
        self.refuses("recorded set", explicit={"webviewTag": True})

    def test_the_names_have_a_list_of_their_own(self):
        r = record()
        del r["values"]["webgl"], r["values"]["images"]
        self.start([r])
        self.assertEqual(self.refuses("unsupported", explicit={"webSecurity": False}), ["allowRunningInsecureContent", "webSecurity"])
        long = {"unknown%03d" % n: 1 for n in range(300)}
        self.assertEqual(self.refuses("unresolved", explicit=long), sorted(long))
        self.assertEqual(sorted(self.create()["names"]), ["images", "webgl"])
        # of the last creation only, and none where no preference is the reason
        self.assertEqual(self.refuses("recorded set", explicit={"webviewTag": True}), [])
        self.assertEqual(self.refuses("tray", kind="tray"), [])

    def test_the_built_in_content_takes_no_creation(self):
        """spec: grammar.md "A class record" -- C = 0 has no fixtures, so no class is enforced."""
        self.assertTrue(self.m.content()["ok"])
        self.assertTrue(self.m.receipt(t.PASEO, t.no_app(t.PASEO), [record()])["ok"])
        self.refuses("unsupported: fixtures")


class Random(unittest.TestCase):
    """Random creations, records and app-wide records, at every version of the table and over several contents."""

    def contents(self):
        base = {n: variant.BASE[n + ".json"] for n in ("classes", "constraints", "preferences", "defaults-table")}

        def classes(change):
            k = copy.deepcopy(base["classes"])
            for x in k["classes"]:
                t.enforce(x)
            change(k["classes"])
            return k

        def loose(ks):
            for x in ks:
                x["app"]["switches"] = {"kind": "subset", "values": ["disable-features=A", "lang"]}
                x["app"]["fuses"] = {"kind": "any"}
                x["app"]["scheme_privileges"] = {"kind": "subset", "values": [t.PASEO_SCHEME, "secure"]}
                x["partition"] = {"kind": "any"}
            ks[1]["app"]["web_contents_created"] = {"kind": "none"}
            ks[1]["handlers"]["permission"] = {"kind": "equals", "value": True}
            ks[0]["creations"].insert(3, "webview")
            t.enforce(ks[0])
            # two that take what Family A's own rules do not
            ks.append(copy.deepcopy(ks[0]))
            ks[-1].update(id="B1-test")
            ks[-1]["preferences"].update(sandbox={"kind": "equals", "value": False}, contextIsolation={"kind": "any"},
                                         webSecurity={"kind": "one-of", "values": [None, True]}, nodeIntegration={"kind": "any"},
                                         nodeIntegrationInWorker={"kind": "none"}, webviewTag={"kind": "any"})
            ks.append(copy.deepcopy(ks[1]))
            ks[-1].update(id="B2-test")
            ks[-1]["preferences"].update(sandbox={"kind": "equals", "value": False}, contextIsolation={"kind": "any"})

        later = copy.deepcopy(base["defaults-table"])
        for row in later["versions"]:
            for p in row["preferences"]:
                if p["name"] == "navigateOnDragDrop":
                    p["default"] = True
        enforced = classes(lambda ks: None)
        return [dict(base, classes=k, table=table) for k, table in (
            (enforced, base["defaults-table"]), (t.fixture_classes(enforced), base["defaults-table"]), (classes(loose), base["defaults-table"]),
            (classes(loose), later))]

    def setUp(self):
        self.kinds = [k for k in c.CREATIONS]
        self.classed = {p["name"]: p["class"] for p in variant.BASE["preferences.json"]["preferences"]}

    @staticmethod
    def relative(path):
        return path[1:] if path.startswith("/app/") or path.startswith("/app.asar/") else None

    def app(self, r, version):
        def some(*items):
            return sorted(x for x in items if not r.randrange(3))
        rare = [False] * 14 + [True] * 5 + [d.UNRESOLVED]
        app = {n: r.choice(rare) for n in ("session_preloads", "enable_sandbox", "web_contents_created", "will_attach_webview")}
        fuses = list(t.FUSES[version])
        if fuses and not r.randrange(12):
            fuses.pop(r.randrange(len(fuses)))
        switches = some("lang=en", "disable-features=A") if not r.randrange(4) else some("lang", "no-sandbox=") if not r.randrange(12) else []
        switches += r.choice([[]] * 14 + [[d.ENFORCED]] * 5 + [[d.UNRESOLVED]])
        return dict(app, fuses=fuses, remote_package=r.choice([False] * 15 + [True, d.UNRESOLVED]), switches=switches,
                    scheme_privileges=some("secure", t.PASEO_SCHEME, "bypassCSP") if not r.randrange(6) else [])

    def values(self, r, row):
        """Preferences that a class would take, but for the few that are changed."""
        out = {"contextIsolation": True, "sandbox": r.randrange(5) > 0, "enableRemoteModule": False}
        if r.randrange(2):
            out["preload"] = r.choice(["/app/p.js", "/app.asar/p.js"])
        if not r.randrange(3):
            out["webviewTag"] = True
        if not r.randrange(4):
            out["partition"] = r.choice(["x", "persist:y", "", None])
        if not r.randrange(8):
            out["session"] = r.choice([{"partition": "x"}, {"partition": "persist:y"}, {"partition": None}, {}, d.UNRESOLVED])
        if not r.randrange(5):
            out["nodeIntegrationInSubFrames"] = True
        if not r.randrange(6):
            out["navigateOnDragDrop"] = r.choice([True, False])
        for _ in range(r.choice([0, 0, 0, 0, 0, 1, 1, 2])):
            p = r.choice(row["preferences"])
            if p["name"] == "session":
                continue
            some = {"boolean": [True, False], "string": ["a", "", "/app/q.js", "/tmp/x.js"], "number": [0, 1, 20], "list": [["a"], []],
                    "object": [{"a": 1}, {}]}
            out[p["name"]] = r.choice([v for k in p["types"] for v in some[k]] * 3 + [d.UNRESOLVED, None])
        for n in list(out):
            if not r.randrange(16):
                del out[n]
        if not r.randrange(60):
            out["noSuchPreference"] = 1
        return out

    def recorded(self, r, kind, version, prefs, content, app, decided):
        """What Drydock would have recorded of this creation, or nearly."""
        row = d.version_row(content["table"], version)
        known = {n: v for n, v in prefs.items() if n in {p["name"] for p in row["preferences"]}}
        eff = d.effective(variant.BASE["defaults-table.json"], version, known, app)
        given = d._explicit(row, known)
        out = {}
        for n, v in eff.items():
            if self.classed.get(n) == "inert" and r.randrange(10) or n in ("session", "remote"):
                continue
            if n == "partition":
                s = given.get("session")
                v = (s.get("partition") if isinstance(s, dict) else None) if s is not None else given.get("partition")
                v = v or ""
            if n == "preload" and isinstance(v, str):
                v = self.relative(v)
            ours = n in given and n not in decided and d.same(given[n], eff[n])
            word = "unresolved" if v is d.UNRESOLVED else "explicit" if ours or n in ("partition", "preload") and v else "default(%s)" % version
            out[n] = {"provenance": word, "value": v}
        for _ in range(r.choice([0, 0, 0, 0, 1, 2])):
            n = r.choice(sorted(out))
            how, v = r.randrange(4), out[n]["value"]
            if how == 0:
                out[n] = {"provenance": "unresolved", "value": d.UNRESOLVED}
            elif how == 1 and isinstance(v, (str, bool)):
                out[n] = {"provenance": "explicit", "value": d.one_of(v, not v if isinstance(v, bool) else "other")}
            elif how == 2:
                out[n] = {"provenance": out[n]["provenance"], "value": not v if isinstance(v, bool) else v}
            elif how == 3:
                del out[n]
        return {"kind": kind if r.randrange(20) else r.choice(self.kinds), "values": out}

    def test_creations(self):
        shard, shards = (int(n) for n in os.environ.get("SHARD", "1/1").split("/"))
        contents, m, found = self.contents(), Mirror(), collections.Counter()
        for x in contents:
            c.check_disjoint(x["classes"]["classes"])
        # most of the reference's time, and the same answer each time
        self.enterContext(mock.patch.object(c, "check_disjoint", lambda classes: None))
        self.addCleanup(m.cli.close)
        m.unchanged = {}
        for n in range(shard - 1, CREATIONS, shards):
            r = random.Random("%d.%d" % (SEED, n))
            version, content = t.ALL[n % 4], r.choice(contents)
            table, row = content["table"], d.version_row(content["table"], t.ALL[n % 4])
            app, prefs, decided = self.app(r, version), self.values(r, row), set()
            kind = r.choice(["browser-window"] * 6 + ["window-open"] * 2 + self.kinds)
            handlers = {h: r.choice([True, False]) for h in t.NO_HANDLERS}
            with self.subTest(n):
                known = {k: v for k, v in prefs.items() if k in {p["name"] for p in row["preferences"]}}
                if kind == "window-open" and not isinstance(known.get("session"), dict):
                    # the page's own preferences come from its opener
                    how, features = r.choice(["window_open", "link_open"]), self.values(r, row)
                    features = {k: v for k, v in features.items() if v is not d.UNRESOLVED and k not in ("session", "preload")}
                    hooks = {h["name"]: {k: v for k, v in self.values(r, row).items() if v is not None}
                             for h in row[how]["handlers"] if r.randrange(2)}
                    records = {k: app[k] for k in d.APP_RECORDS}
                    a = (table, version, known, features, hooks, records, how, r.choice(["browser-window", "webview"]))
                    prefs = d.child(*a, decided=decided)
                    if "noSuchPreference" not in prefs:
                        m.compare("child", prefs, *a, decided=decided)
                        found["popups"] += 1
                try:
                    records = [self.recorded(r, kind, version, prefs, content, app, decided)] if r.randrange(30) else []
                    while records and not r.randrange(3):
                        records.insert(r.randrange(2), self.recorded(r, kind, version, self.values(r, row), content, app, ()))
                except c.ContentError:
                    records = []
                applied = [x for x in ("lang=fr", "disable-features=A") if not r.randrange(10)]
                creation = {"handlers": handlers, "kind": kind, "preferences": prefs, "unknown_keys": not r.randrange(80)}
                a = (content["classes"], content["constraints"], content["preferences"], table, version, creation, app)
                k = dict(decided=decided, applied=applied, sandboxed=not r.randrange(10), observed=set())
                try:
                    got = d.check_recorded(*a, records, self.relative, **k)
                except c.ContentError as e:
                    got = None
                    found["refused: " + (str(e).split(" is ")[1].split(":")[0] if " is " in str(e) else "other")] += 1
                found[got or "refused"] += 1
                self.ask_beside(m, got, a, records, k)
        print("random creations: %s; both readers refuse: %s; not compared further: %s" % (
            dict(sorted(found.items())), dict(m.refusals), dict(m.skipped)), file=sys.stderr)
        total = CREATIONS / shards
        self.assertLess(sum(m.skipped.values()), total / 10)
        self.assertGreater(m.refusals["configurations"], total / 10)
        self.assertGreater(found["refused"], total / 5)
        self.assertGreater(total - found["refused"], total / 10)
        self.assertGreater(found["popups"], total / 20)
        for name in ("A1-sandboxed", "A2-no-preload", "A3-webview-embedder", "A9-test-frames", "B1-test", "B2-test"):
            self.assertGreater(found[name], total / 1500, name)

    def ask_beside(self, m, got, a, records, k):
        """The recorded check, and the class alone as well."""
        m.compare("check_recorded", got, *a, records, self.relative, **k)
        try:
            alone = d.classify(*a)
        except c.ContentError:
            alone = None
        m.compare("classify", alone, *a)


if __name__ == "__main__":
    unittest.main()
