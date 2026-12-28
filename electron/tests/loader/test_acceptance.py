# platform: host-agnostic -- python3, and the acceptance_cli that tests/electron/acceptance.sh builds, which macOS runs
# spec: electron/runtime/host/EHAcceptance.h -- what the host lets an app do, what the app is told, and the line for each
#   usage: PROGRAMS=DIRECTORY python3 test_acceptance.py
import copy
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
TESTS = os.path.dirname(HERE)
sys.path[:0] = [os.path.join(os.path.dirname(TESTS), "content"), os.path.join(TESTS, "content"), HERE]
import receiptlib as p  # noqa: E402
import receipts  # noqa: E402
import test_defaults as t  # noqa: E402
import variant  # noqa: E402
make_content = __import__("make-content")

PROGRAMS = os.environ["PROGRAMS"]
ID = "dev.mavergreen.test.acceptance"
WINDOW, POPUP = [copy.deepcopy(next(x for x in receipts.SAMPLE["configurations"]["creations"] if x["kind"] == k))
                 for k in ("browser-window", "window-open")]
PRELOAD = WINDOW["values"]["preload"]["value"]
HOOK = "setWindowOpenHandler"
A1, A2, A3 = "A1-sandboxed", "A2-no-preload", "A3-webview-embedder"


def recorded(base=WINDOW, lacks=(), cls=None, **values):
    x = copy.deepcopy(base)
    x["class"] = cls or x["class"]
    x["values"].update({n: receipts.record(v) for n, v in values.items()})
    for n in lacks:
        del x["values"][n]
    return x


def asked(**k):
    d = {"kind": "browser-window", "handlers": dict(t.NO_HANDLERS), "explicit": {}, "store": None, "preload": PRELOAD, "decided": [],
         "opener": None}
    d.update(k)
    return d


def popup(opener, hooks=None):
    """OPENER is the number of an accepted creation."""
    return asked(kind="window-open", preload=None, opener={"creation": opener, "features": {}, "hooks": hooks or {}, "link": False})


def hook(**k):
    return dict({"explicit": {}, "store": None, "preload": None}, **k)


def refused(*names, **k):
    return {"kind": "configuration-refused", "creation": k.get("creation", "browser-window"), "reason": k.get("reason", "no-class"),
            "preferences": sorted(names), "attribute": None}


def record(name):
    return {"kind": "record-refused", "record": name}


def error(entry):
    return {"kind": "failure", "entry": entry, "failure": "error"}


def created(cls, creation="browser-window"):
    return {"kind": "configuration-created", "creation": creation, "class": cls}


class Acceptance(unittest.TestCase):
    def setUp(self):
        self.home = os.path.realpath(tempfile.mkdtemp(prefix="ac."))
        self.addCleanup(shutil.rmtree, self.home)
        self.resources = os.path.join(self.home, "Test.app", "Contents", "Resources")
        os.makedirs(os.path.join(self.resources, "app"))
        for x in (os.path.join(self.resources, "app", "p.js"), os.path.join(self.home, "outside.js")):
            with open(x, "w"):
                pass
        self.p = None
        self.addCleanup(self.end)

    def end(self):
        if self.p:
            self.p.stdin.close()
            self.p.stdout.close()
            self.assertEqual(self.p.wait(), 0)
            self.p = None

    def ask(self, op, **request):
        self.p.stdin.write(json.dumps(dict(request, op=op)).encode("ascii") + b"\n")
        self.p.stdin.flush()
        said = json.loads(self.p.stdout.readline())
        if "error" in said:     # every refusal is one that the app can be told
            no = not said["ok"]
            self.assertEqual((bool(said["error"]), bool(said["reason"]), said["domain"]), (no, no, "EHAcceptance" if no else None), said)
        return said

    def begin(self, *creations, **k):
        self.end()
        self.p = subprocess.Popen([os.path.join(PROGRAMS, "acceptance_cli")], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  env={"HOME": self.home})
        app = dict(t.no_app(t.PASEO), **k.pop("app", {}))
        r = receipts.whole(t.PASEO, {n: receipts.record(v) for n, v in app.items()}, creations or [WINDOW], content=1)
        k.setdefault("ok", True)
        want = k.pop("ok")
        said = self.ask("begin", receipt=p.c.canonical(r).decode("utf-8"), id=ID, resources=self.resources, **k)
        self.assertEqual(said["ok"], want, said)

    def with_content(self, change):
        directory = tempfile.mkdtemp(prefix="content.", dir=self.home)
        variant.write(variant.validated(lambda d: (make_content.change(d), change(d))), os.path.join(directory, "c"))
        return os.path.join(directory, "c")

    def lines(self):
        """The events so far, each of which the reference reader takes."""
        self.assertLess(self.ask("finish")["seconds"], 1.5)
        return self.written()

    def written(self):
        name = os.path.join(self.home, "Library", "Logs", ID, "drydock-electron", "observations.jsonl")
        if not os.path.exists(name):
            return []
        with open(name, "rb") as f:
            return [p.read_line(x)["event"] for x in f.read().splitlines(True)]

    def accept(self, creation, **k):
        said = self.ask("create", creation=creation, **k)
        self.assertTrue(said["ok"], said)
        return said

    def refuse(self, creation, *words, **k):
        said = self.ask("create", creation=creation, **k)
        self.assertFalse(said["ok"], said)
        self.assertNotIn("preferences", said)
        for w in words:
            self.assertIn(w, said["error"])
        return said

    def no(self, op, *words, **k):
        said = self.ask(op, **k)
        self.assertFalse(said["ok"], said)
        for w in words:
            self.assertIn(w, said["error"])

    def yes(self, op, **k):
        self.assertTrue(self.ask(op, **k)["ok"])

    # -- it needs both, and of one receipt

    def test_there_is_none_without_a_state_and_its_start(self):
        for k in ("stateless", "startless", "other", "thread"):
            self.begin(ok=False, **{k: True})

    # -- creations

    def test_the_preferences_are_the_librarys_own(self):
        self.begin(recorded(), recorded(partition="x"))
        for x in (asked(), asked(store="x"), asked(explicit={"zoomFactor": 1.25, "minimumFontSize": 7, "accessibleTitle": "\u00e9\U0001f600"}),
                  asked(explicit={"zoomFactor": 0.1, "additionalArguments": ["--a", "b"]})):
            want = self.ask("direct", creation=x)
            self.assertTrue(want["ok"], want)
            got = self.accept(x)["preferences"]
            self.assertEqual(json.dumps(got, sort_keys=True), json.dumps(json.loads(want["effective"]), sort_keys=True))
            self.assertEqual((got["partition"], got["preload"]), (x["store"] or "", PRELOAD))
        self.assertTrue(self.accept(asked(explicit={"zoomFactor": "<third>", "minimumFontSize": 7, "sandbox": True}))["kept"])
        self.assertEqual(self.lines(), [])

    def test_a_creation_is_written_once_it_is_made(self):
        self.begin()
        a = self.accept(asked())["accepted"]
        self.assertEqual(self.lines(), [])
        self.ask("made")
        for _ in range(2):
            self.ask("made", accepted=a)
            self.assertEqual(self.lines(), [created(A1)])

    def test_what_the_receipt_lacks_is_written_with_it(self):
        self.begin(recorded(lacks=("webgl", "images")))
        a = self.accept(asked())["accepted"]
        self.assertEqual(self.lines(), [])
        self.ask("made", accepted=a)
        self.ask("made", accepted=a)
        self.assertEqual(self.lines(), [created(A1), {"kind": "unrecorded", "preferences": ["images", "webgl"]}])

    def test_two_creations_overlap_and_are_made_in_either_order(self):
        for order in ((0, 1), (1, 0)):
            self.begin(recorded(lacks=("webgl",)), recorded(POPUP))
            first = self.accept(asked())
            made = [first, self.accept(popup(first["accepted"]))]
            self.assertEqual([m["preferences"]["preload"] for m in made], [PRELOAD, None])
            before = len(self.lines())
            for i in order:
                self.ask("made", accepted=made[i]["accepted"])
            for i in order:
                self.ask("made", accepted=made[i]["accepted"])
            want = [[created(A1), {"kind": "unrecorded", "preferences": ["webgl"]}], [created(A2, "window-open")]]
            self.assertEqual(self.lines()[before:], want[order[0]] + want[order[1]])

    def test_one_that_is_never_made_leaves_no_line(self):
        self.begin(recorded(), recorded(POPUP))
        a = self.accept(asked())["accepted"]
        self.ask("made", accepted=self.accept(popup(a))["accepted"])
        self.assertEqual(self.lines(), [created(A2, "window-open")])

    def test_what_the_app_changes_afterwards_changes_nothing(self):
        self.begin()
        want = self.ask("direct", creation=asked())["effective"]
        said = self.accept(asked(explicit={"sandbox": True}), change=True)
        for got in (said, self.ask("again", accepted=said["accepted"])):
            self.assertEqual(got["preferences"], json.loads(want))
        self.ask("made", accepted=said["accepted"])
        self.assertEqual(self.lines(), [created(A1)])

    def test_a_window_may_hold_webviews_where_the_receipt_says_so(self):
        self.begin(recorded(cls=A3, webviewTag=True))
        said = self.accept(asked(explicit={"webviewTag": True}))
        self.assertIs(said["preferences"]["webviewTag"], True)
        self.ask("made", accepted=said["accepted"])
        self.refuse(asked(), "weren't found")
        self.assertEqual(self.lines(), [created(A3), refused(reason="not-recorded")])

    def test_a_refusal_names_the_preference(self):
        self.begin()
        for x, words, line in (
                (asked(explicit={"webSecurity": False}), ("browser-window", "allowRunningInsecureContent, webSecurity"),
                 refused("allowRunningInsecureContent", "webSecurity")),
                (asked(explicit={"nodeIntegration": True}), ("nodeIntegration",), refused("nodeIntegration", "sandbox")),
                (asked(explicit={"madeUp": 1}), ("madeUp",), refused()),
                (asked(store=False), ("session",), refused("partition", reason="session")),
                (asked(preload=False), ("preload",), refused("preload", reason="preload")),
                (asked(preload=None), ("weren't found",), refused(reason="not-recorded")),
                (asked(preload="app.asar/other.js"), ("weren't found",), refused(reason="not-recorded")),
                (asked(explicit={"webviewTag": True}), ("weren't found",), refused(reason="not-recorded")),
                (asked(store="x"), ("weren't found",), refused(reason="not-recorded")),
                (asked(store=False, preload=False), ("session",), refused("partition", "preload", reason="session")),
                (asked(store=False, explicit={"webSecurity": False}), ("webSecurity",), None),
                (asked(kind="webview", store=False), ("webview",), None)):
            before = len(self.lines())
            self.refuse(x, *words)
            got = self.lines()[before:]
            self.assertEqual(len(got), 1)
            if line:
                self.assertEqual(got, [line], x)
            else:
                self.assertEqual(got[0]["reason"], "no-class", x)

    def test_no_word_of_the_grammars_own_is_said_to_the_app(self):
        self.begin()
        said = self.refuse(asked(kind="webview", preload=None), "webview")
        for word in ("fixtures", "unsupported", "class", "kind"):
            self.assertNotIn(word, said["error"])

    def test_a_kind_that_is_always_refused(self):
        def change(d):
            d["classes.json"]["always_refused"] = ["webview"]
            for e in d["inventory.json"]["entries"]:
                if e["id"] in p.c.REFUSABLE["webview"]:
                    e["status"] = "unavailable"
        self.begin(directory=self.with_content(change))
        self.refuse(asked(kind="webview", preload=None), "webview")
        self.assertEqual(self.lines(), [refused(creation="webview", reason="always-refused")])

    # -- a class is enforced for a kind only with a fixture each way

    def test_a_class_with_a_fixture_on_one_side_takes_nothing(self):
        for side in ("negative", "positive"):
            def change(d, side=side):
                x = [x for x in d["classes.json"]["classes"] if x["id"] == A1][0]
                x["fixtures"][side] = [f for f in x["fixtures"][side] if "#browser-window" not in f]
            self.begin(directory=self.with_content(change))
            before = len(self.lines())
            said = self.refuse(asked(), "browser-window")
            self.assertNotIn("because of", said["error"])       # "fixtures" would mean nothing to the app's developer
            self.assertEqual(self.lines()[before:], [refused()], side)
        self.begin(directory=self.with_content(lambda d: None))
        self.accept(asked())

    # -- hooks

    def test_a_window_open_handlers_overrides_are_checked(self):
        self.begin(recorded(), recorded(POPUP), recorded(POPUP, cls=A1, preload=PRELOAD))
        a = self.accept(asked())["accepted"]
        self.assertEqual(self.accept(popup(a))["preferences"]["preload"], None)
        self.assertEqual(self.accept(popup(a, {HOOK: hook(preload=PRELOAD)}))["preferences"]["preload"], PRELOAD)
        self.refuse(popup(a, {HOOK: hook(explicit={"nodeIntegration": True})}), "nodeIntegration")
        self.assertEqual(self.lines(), [refused("nodeIntegration", creation="window-open")])

    def test_a_popup_is_judged_by_what_was_accepted_for_its_opener(self):
        self.begin(recorded(), recorded(POPUP), recorded(POPUP, partition="x"), recorded(partition="x"))
        a = self.accept(asked(store="x"), change=True)["accepted"]
        first = self.accept(popup(a))
        self.assertEqual(first["preferences"]["partition"], "x")
        second = self.accept(popup(first["accepted"]))          # and a popup's popup
        self.assertEqual(second["preferences"]["partition"], "x")
        self.assertEqual(self.lines(), [])
        for x in (asked(store="x"), None, "x", {}):             # never what the host says of it
            self.refuse(popup(x), "can't be read")
        self.assertEqual(self.lines(), [])

    def test_popups_of_popups_end_somewhere(self):
        self.begin(recorded(), recorded(POPUP))
        a, n = self.accept(asked())["accepted"], 0
        while n < 100:
            said = self.ask("create", creation=popup(a))
            if not said["ok"]:
                break
            a, n = said["accepted"], n + 1
        print("popups of popups: %d" % n)
        self.assertTrue(20 < n < 100)

    # -- what must not get through

    def test_a_creation_that_cannot_be_read_is_the_hosts_mistake(self):
        self.begin()
        less = asked()
        del less["decided"]
        for x in (None, [], "x", {}, less, asked(more=1), asked(kind=None), asked(kind="window"), asked(handlers={}), asked(explicit=[]),
                  asked(uncarried=[]), asked(uncarried=None), asked(uncarried={"zoomFactor": 7}), asked(uncarried={"zoomFactor": "<lone>"}), asked(store="<nul>"), asked(store="<lone>"), asked(preload="<nul>"),
                  asked(preload="/etc/passwd")):
            self.refuse(x)
        self.assertEqual(self.lines(), [])

    def test_a_value_of_the_apps_that_is_no_json_is_named(self):
        self.begin(recorded(), recorded(POPUP))
        a = self.accept(asked())["accepted"]
        # one that no class could take has a line; one that no class looks at has none, since no reason of the schema's is true
        for name, line in (("webSecurity", refused("allowRunningInsecureContent", "webSecurity")), ("webgl", refused("webgl")), ("zoomFactor", None),
                           ("accessibleTitle", None), ("madeUp", refused()),
                           ("partition", refused("partition"))):
            for value in ("<nan>", "<date>", "<lone>", "<nul>", "<deep>", ["<nan>"], {"a": "<lone>"}, {"<nul>": 1}):
                before = len(self.lines())
                self.refuse(asked(explicit={name: value, "images": True}), "browser-window", name + ", which can't be read")
                self.assertEqual(self.lines()[before:], [line] if line else [], (name, value))
            before = len(self.lines())
            self.refuse(asked(uncarried={name: "a function"}), "browser-window", name + ", which is a function")
            self.assertEqual(self.lines()[before:], [line] if line else [], name)
        before = len(self.lines())
        self.refuse(asked(explicit={"<lone>": 1}), "a name that can't be read")
        self.refuse(asked(explicit={"zoomFactor": "<nan>"}, uncarried={"accessibleTitle": "a Date"}), "accessibleTitle, which is a Date; zoomFactor, which can't be read")
        self.refuse(asked(uncarried={"preload": "a number"}), "preload, which is a number")
        self.refuse(popup(a, {HOOK: hook(uncarried={"nodeIntegration": "a function"})}), "window-open", "nodeIntegration, which is a function")
        self.refuse(popup(a, {HOOK: hook(explicit={"zoomFactor": "<nan>"})}), "zoomFactor")
        self.assertEqual(self.lines()[before:], [refused(), refused("preload", reason="preload"),
                                                 refused("nodeIntegration", creation="window-open")])
        self.accept(asked(uncarried={}))
        self.accept(popup(a, {HOOK: hook(uncarried={})}))

    def test_a_preload_that_is_no_json_has_its_line_in_an_app_with_session_preloads(self):
        self.begin(app={"session_preloads": True})
        self.refuse(asked(preload=False), "preload")
        self.refuse(asked(preload=None, uncarried={"preload": "a function"}), "preload, which is a function")
        self.assertEqual(self.lines(), [refused(reason="preload")] * 2)

    def test_what_the_host_could_not_carry_decides_over_what_it_gives(self):
        self.begin()
        self.refuse(asked(explicit={"nodeIntegration": False}, uncarried={"nodeIntegration": "a function"}), "nodeIntegration, which is a function")
        self.refuse(asked(uncarried={"preload": "a function"}), "preload, which is a function")     # beside a preload that it takes
        self.assertEqual(self.lines(), [refused("nodeIntegration", "sandbox"), refused("preload", reason="preload")])

    def test_the_mark_of_such_a_value_cannot_be_forged(self):
        self.begin()
        for x in ({"uncarried": "a function"}, {"uncarried": {"zoomFactor": "a function"}}):
            self.refuse(asked(explicit=x), "because of: uncarried")
        self.accept(asked(explicit={"zoomFactor": {"uncarried": "a function"}}))
        self.assertEqual(self.lines(), [refused()] * 2)

    def test_a_number_is_not_a_boolean(self):
        self.begin()
        for name, value in (("nodeIntegration", 0), ("nodeIntegration", 0.0), ("sandbox", 1), ("webSecurity", 1.0)):
            self.refuse(asked(explicit={name: value}), name)
        self.accept(asked(explicit={"nodeIntegration": False, "sandbox": True, "webSecurity": True}))

    def test_an_answer_that_cannot_be_read_refuses(self):
        self.begin()
        for x in ("", "[]", "null", "{}", '{"partition":null}', '{"partition":7}', '"persist:x"'):
            self.refuse(asked(), answer=x)
        self.accept(asked())
        self.assertEqual(self.lines(), [])

    def test_a_popups_hook_that_cannot_be_read_refuses(self):
        self.begin(recorded(), recorded(POPUP))
        a = self.accept(asked())["accepted"]
        less = hook()
        del less["explicit"]
        for x in (None, [], "x", 7, {}, less, hook(explicit=None), hook(explicit=[]), hook(uncarried=None), hook(uncarried=[]),
                  hook(uncarried={"sandbox": 7}), hook(uncarried={"sandbox": "<lone>"}), hook(uncarried={"<nul>": "x"})):
            self.refuse(popup(a, {HOOK: x}), "can't be read")
        for x in (None, [], "x"):
            said = popup(a)
            said["opener"]["hooks"] = x
            self.refuse(said, "can't be read")
        self.assertEqual(self.lines(), [])
        self.accept(popup(a, {HOOK: hook()}))

    def test_without_memory_it_refuses(self):
        self.begin(recorded(lacks=("webgl",)), recorded(POPUP))
        a = self.accept(asked())["accepted"]
        plain, opened = {"webSecurity": True}, popup(a, {HOOK: hook(explicit={"webSecurity": True})})
        for x, good in ((asked(explicit=plain), True), (opened, True), (asked(explicit={"webSecurity": False}), False)):
            want = self.accept(x)["preferences"] if good else None
            n, no = 1, 0
            while True:
                said = self.ask("create", creation=x, failing=n)
                if said["ok"]:
                    self.assertEqual(said["preferences"], want)
                no += not said["ok"]
                if said["left"]:
                    break
                n += 1
            self.assertGreater(n, 10)
            self.assertEqual(said["ok"], good)
            self.assertGreater(no, 10)
            # and no line says of a refusal for want of memory that it was the app's
            for e in self.lines():
                self.assertEqual(e, refused("allowRunningInsecureContent", "webSecurity"))
                self.assertFalse(good, e)

    def test_another_thread_gets_nothing(self):
        self.begin(app={"session_preloads": True})
        a = self.accept(asked())["accepted"]
        self.refuse(asked(), thread=True)
        for op, k in (("use", {"name": "enable_sandbox"}), ("preload", {"path": os.path.join(self.resources, "app", "p.js")}),
                      ("partition", {"partition": "x"}), ("path", {}), ("switch", {"name": "x"}), ("argument", {"argument": "x"})):
            self.no(op, thread=True, **k)
        self.ask("made", accepted=a, thread=True)
        self.assertEqual(self.lines(), [])
        self.ask("made", accepted=a)
        self.assertEqual(self.lines(), [created(A1)])

    # -- partitions

    def test_no_persist_partition_and_no_session_from_a_path(self):
        self.begin()
        for x in ("", "x", "Persist:x", "xpersist:"):
            self.yes("partition", partition=x)
        self.assertEqual(self.lines(), [])
        for x in ("persist:", "persist:secret"):
            self.no("partition", "persist:", partition=x)
        self.no("path", "session.fromPath")
        self.assertEqual(self.lines(), [error("cap:partition-persist")] * 2 + [error("api:session.fromPath")])
        for x in (None, 7, "<nul>", "<lone>"):
            self.no("partition", partition=x)
        self.assertEqual(len(self.lines()), 3)

    def test_named_stores_need_a_class_allowing_persist(self):
        def change(d):
            for x in d["classes.json"]["classes"]:
                x["partition"]["allowed"] = ["default", "memory", "persist"]
        directory = self.with_content(change)
        self.begin(recorded(partition="persist:"), directory=directory)
        self.yes("partition", partition="persist:")
        self.assertEqual(self.accept(asked(explicit={"partition": "persist:"}))["preferences"]["partition"], "persist:")
        # Grammar rule 5. A session object carries its own name, even when two spellings share storage.
        self.refuse(asked(store=""))
        previous = self.lines()
        self.begin(recorded(partition=""), directory=directory)
        self.assertEqual(self.accept(asked(store=""))["preferences"]["partition"], "")
        self.begin(recorded(partition="persist:x"), directory=directory)
        self.yes("partition", partition="persist:x")
        for x in (asked(store="persist:x"), asked(explicit={"partition": "persist:x"})):
            self.assertEqual(self.accept(x)["preferences"]["partition"], "persist:x")
        self.assertEqual(self.lines(), previous)

    # -- uses

    def test_a_session_preload(self):
        inside, outside = os.path.join(self.resources, "app", "p.js"), os.path.join(self.home, "outside.js")
        self.begin()
        for kind in (None, "frame"):
            self.no("preload", "session", "preload", path=inside, type=kind)
        self.assertEqual(self.lines(), [record("session_preloads")] * 2)
        self.begin(app={"session_preloads": True})
        for kind in (None, "frame"):
            self.yes("preload", path=inside, type=kind)
        self.assertEqual(len(self.lines()), 2)
        for path in ("app/missing.js", "app/no/such.js", "app/..missing.js", "app/p.js/x"):     # not there, and plainly inside
            self.yes("preload", path=os.path.join(self.resources, path), type=None)
        self.assertEqual(len(self.lines()), 2)
        self.yes("preload", path=outside, type=None)
        self.assertEqual(self.lines()[2:], [{"kind": "outside-preload"}])
        self.yes("preload", path=os.path.join(self.home, "no", "such.js"), type=None)
        self.yes("preload", path=os.path.join(self.resources, "no.js"), type=None)
        self.assertEqual(self.lines()[3:], [{"kind": "outside-preload"}] * 2)
        for kind in ("worker", "", "Frame"):
            self.no("preload", path=inside, type=kind)
        self.assertEqual(self.lines()[5:], [record("session_preloads")] * 3)
        self.no("preload", "service-worker", path=inside, type="service-worker")
        self.assertEqual(self.lines()[8:], [error("cap:service-worker-preload")])
        for path, kind in ((None, None), ("app/p.js", None), ("", None), ("<nul>", None), (7, None), (inside, 7), (inside, "<nul>")):
            self.no("preload", path=path, type=kind)
        self.assertEqual(len(self.lines()), 9)

    def test_a_session_preload_that_may_be_outside_has_its_line(self):
        self.begin(app={"session_preloads": True})
        os.symlink(os.path.join(self.home, "later.js"), os.path.join(self.resources, "app", "nowhere.js"))
        os.symlink(self.home, os.path.join(self.resources, "app", "out"))
        for n, path in enumerate(("app/no/../../../../../outside.js", "app/../../../../later.js", "../../../no/../later.js", "app/no/..",
                                  "../../../no/../Test.app/Contents/Resources/app/missing.js", "app/nowhere.js", "app/out/later.js",
                                  "app/out/no/later.js", "../../../..later.js", "../../../..no/later.js", "app/" + "x" * 300, "app/" + "x/" * 600)):
            self.yes("preload", path=os.path.join(self.resources, path), type=None)
            self.assertEqual(self.lines(), [{"kind": "outside-preload"}] * (n + 1), path)

    def test_a_session_preload_is_judged_again_when_it_is_read(self):
        self.begin(app={"session_preloads": True})
        path = os.path.join(self.resources, "app", "later.js")
        self.yes("preload", path=path, type=None)
        self.assertEqual(self.lines(), [])
        os.symlink(os.path.join(self.home, "outside.js"), path)
        for _ in range(2):
            self.yes("preload", path=path, type=None)
            self.assertEqual(self.lines(), [{"kind": "outside-preload"}])
        self.yes("preload", path=os.path.join(self.home, "outside.js"), type=None)
        self.assertEqual(self.lines(), [{"kind": "outside-preload"}] * 2)

    def test_the_uses(self):
        self.begin()
        self.yes("use", name="enable_sandbox")
        self.no("use", "@electron/remote", name="remote_package")
        self.no("use", "secure", name="scheme_privileges", item="secure")
        self.assertEqual(self.lines(), [record("remote_package"), record("scheme_privileges")])
        for k in ({"name": "session_from_path"}, {"name": None}, {"name": 7}, {"name": "enable_sandbox<nul>"}, {"name": "<nul>"}, {"name": "session_preloads"},
                  {"name": "scheme_privileges", "item": "<date>"}, {"name": "scheme_privileges", "item": "<nul>"}):
            self.no("use", **k)
        self.assertEqual(len(self.lines()), 2)
        self.begin(app={"scheme_privileges": ["secure"], "remote_package": True, "session_preloads": True})
        self.no("use", name="session_preloads")         # it would skip the look at the script
        self.yes("use", name="scheme_privileges", item="secure")
        self.yes("use", name="remote_package")
        self.no("use", name="scheme_privileges", item="secure+standard")

    # -- switches: it says no, and the caller ends the app

    def test_a_switch_is_refused_and_the_process_goes_on(self):
        self.begin()
        self.no("switch", "proxy-server", name="proxy-server", value="x")
        self.no("switch", "lang", name="lang", value=None)
        self.no("argument", "--proxy-server", argument="--proxy-server=x")
        self.yes("argument", argument="hello")
        self.assertEqual(self.lines(), [record("switches")] * 3)
        for k in ({"name": None, "value": "x"}, {"name": 7, "value": "x"}, {"name": "<nul>", "value": "x"}, {"name": "x", "value": 7}, {"name": "x", "value": "<lone>"}):
            self.no("switch", **k)
        for x in (None, 7, "<nul>"):
            self.no("argument", argument=x)
        self.assertEqual(len(self.lines()), 3)

    def test_a_switch_that_the_class_lists(self):
        def change(d):
            for x in d["classes.json"]["classes"]:
                x["app"]["switches"]["values"] = ["lang=de"]
        self.begin(directory=self.with_content(change), app={"switches": ["lang=de"]})
        for n in (1, 2):
            self.no("switch", name="lang", value="de", failing=n)
        self.assertEqual(self.lines(), [])
        self.yes("switch", name="lang", value="de")
        self.yes("argument", argument="--lang=de")
        self.no("switch", name="lang", value="fr")
        self.assertEqual(self.lines(), [record("switches")])

    # -- the end

    def test_the_end_waits_for_the_lines_but_not_for_ever(self):
        self.begin()
        self.ask("block")
        for _ in range(3):
            self.no("switch", name="x", value="y")
        self.assertEqual(self.written(), [])
        seconds = self.ask("finish")["seconds"]
        self.assertTrue(1.8 < seconds < 3, seconds)
        self.ask("unblock")
        self.assertEqual(self.lines(), [record("switches")] * 3)


    # -- what the engine noted

    def test_unattached_webview_is_a_renderer_entry_and_no_creation(self):
        self.begin()
        self.ask("note", kind="entry-used", fields={"entry": "api:WebviewTag@renderer"})
        self.assertEqual(self.lines(), [{"kind": "entry-used", "entry": "api:WebviewTag@renderer", "status": "unverified"}])

    def test_what_the_engine_noted_is_written(self):
        """An entry comes from the app's own world, so it may be any word; and each kind has its own fields."""
        self.begin()
        for kind, fields in (("entry-used", {"entry": "api:app.quit"}), ("entry-used", {"entry": "api:app.focus"}),
                             ("late-message-refused", {"count": 1, "message": "send", "origin": "remote"}),
                             ("sync-unanswered", {"count": 2, "origin": "file"})):
            self.ask("note", kind=kind, fields=fields)
        self.assertEqual(self.lines(), [{"kind": "entry-used", "entry": "api:app.quit", "status": "unavailable"},
                                        {"kind": "entry-used", "entry": "api:app.focus", "status": "unverified"},
                                        {"kind": "late-message-refused", "count": 1, "message": "send", "origin": "remote"},
                                        {"kind": "sync-unanswered", "count": 2, "origin": "file"}])
        for kind, fields in (("entry-used", {"entry": "api:app.getVersion"}), ("entry-used", {"entry": "api:nothing"}), ("entry-used", {"entry": 7}), ("entry-used", {"entry": "<nul>"}),
                             ("entry-used", {}), ("configuration-created", {"creation": "browser-window"}), ("launched", {}), (None, {})):
            self.ask("note", kind=kind, fields=fields)
        self.ask("note", kind="sync-unanswered", fields={"count": 1, "origin": "file"}, thread=True)     # not where the engine tells it
        self.assertEqual(len(self.lines()), 4)

if __name__ == "__main__":
    unittest.main()
