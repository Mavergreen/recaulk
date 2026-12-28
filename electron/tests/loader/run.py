# platform: host-agnostic -- python3; Observations runs the observe_cli of tests/electron/loader.sh on any host, and Loader
#           starts x86_64 programs of 10.9 there alone
# spec: electron/runtime/loader/loader.h, EHObserve.h -- what the loader refuses, before the core is opened, and what may
#       be written of an app. The dialog here is a file (dialog.c): loader.sh checks that before it runs this
#   usage: PROGRAMS=DIRECTORY python3 run.py Observations|Loader
import calendar
import copy
import fcntl
import hashlib
import json
import os
import plistlib
import random
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
TESTS = os.path.dirname(HERE)
ELECTRON = os.path.dirname(TESTS)
sys.path[:0] = [os.path.join(ELECTRON, "content"), os.path.join(TESTS, "content")]
import receiptlib as p  # noqa: E402
import receipts  # noqa: E402
import test_defaults as t  # noqa: E402
import test_node as tn  # noqa: E402
import test_receipt as tr  # noqa: E402

c = p.c
# at C = 0 no line can name an entry of the vocabulary
GOOD = [e for e in tr.GOOD if e["kind"] != "adaptation-withdrawn"]

PROGRAMS = os.environ["PROGRAMS"]
ID = "dev.mavergreen.test.loader"
FLOOR = p.CONTENT.files["requirements.json"]["webkit"]["floor"]
CXX = "22.1.8-mavericks.51"
REAL_WEBKIT = "/System/Library/Frameworks/WebKit.framework/Versions/A/Resources/Info.plist"
RUN = {"id": ID, "receipt": "ab" * 32, "build": "20261225.1", "webkit": FLOOR, "node": None, "modules": 0, "mip": None}


class Base(unittest.TestCase):
    def setUp(self):
        self.home = os.path.realpath(tempfile.mkdtemp(prefix="ld."))
        self.addCleanup(shutil.rmtree, self.home)
        self.logs = os.path.join(self.home, "Library", "Logs", ID, "drydock-electron")
        self.file = os.path.join(self.logs, "observations.jsonl")

    def lines(self, old=""):
        """Every line of the file, each of which the reference reader takes."""
        if not os.path.exists(self.file + old):
            return []
        with open(self.file + old, "rb") as f:
            return [p.read_line(x) for x in f.read().splitlines(True)]

    def events(self, old=""):
        return [x["event"] for x in self.lines(old)]


class Observations(Base):
    def setUp(self):
        Base.setUp(self)
        self.p = subprocess.Popen([os.path.join(PROGRAMS, "observe_cli")], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  env={"HOME": self.home})
        self.addCleanup(self.end)

    def end(self):
        self.p.stdin.close()
        self.p.stdout.close()
        self.assertEqual(self.p.wait(), 0)

    def ask(self, op, **request):
        self.p.stdin.write(json.dumps(dict(request, op=op)).encode("ascii") + b"\n")
        self.p.stdin.flush()
        return int(self.p.stdout.readline())

    def event(self, kind, run=(), **event):
        return self.ask("event", **dict(RUN, event=dict(event, kind=kind), **dict(run)))

    def ok(self):
        self.assertEqual(self.event("sync-unanswered", count=1, origin="file"), 0)

    def dropped(self):
        return [e["count"] for e in self.events() if e["kind"] == "lines-dropped"]

    # -- the schema

    def test_it_takes_what_the_reference_takes(self):
        r = random.Random(20261225)
        values = [None, True, 0, 1, -1, 2 ** 53 - 1, "", "x", "file", "webkit", "error", "a\nb", "sandbox", "session", "zz", [], ["sandbox"],
                  ["webSecurity", "sandbox"], ["sandbox", "sandbox"], {}, {"kind": "outside-preload"}, "run_as_node", "webpreferences",
                  "browser-window", "switches", "\u00e9", "9625.1"]
        taken = refused = 0

        def spots(x, at=()):
            for k in list(x) if isinstance(x, dict) else range(len(x)):
                yield at + (k,)
                if isinstance(x[k], (dict, list)):
                    for s in spots(x[k], at + (k,)):
                        yield s
        cases = [tr.line(e) for e in GOOD]
        for good in list(cases):
            for where in spots(good):
                for value in values + ["gone", "more"]:
                    bad = copy.deepcopy(good)
                    x = bad
                    for k in where[:-1]:
                        x = x[k]
                    if value == "gone":
                        del x[where[-1]]
                    elif value == "more" and isinstance(x, dict):
                        x["more"] = 1
                    else:
                        x[where[-1]] = copy.deepcopy(value)
                    cases.append(bad)
        cases = cases[:len(GOOD)] + r.sample(cases[len(GOOD):], 6000)
        for x in cases:
            try:
                p._shape(p.OBSERVATION, x, p.CONTENT)
                want = 1
            except p.s.Refused:
                want = 0
            self.assertEqual(self.ask("fits", line=x), want, x)
            taken, refused = taken + want, refused + 1 - want
        self.assertGreater(taken, 100)
        self.assertGreater(refused, 3000)

    def test_a_line_of_every_kind_is_written_as_it_is(self):
        for e in GOOD:
            self.assertEqual(self.ask("observe", id=ID, line=tr.line(e)), 0, e)
        self.assertEqual(self.lines(), [tr.line(e) for e in GOOD])

    def test_a_line_that_does_not_fit_is_dropped_and_counted(self):
        bad = [tr.line({"kind": "failure", "entry": "api:app", "failure": "https://example.com/"}),
               tr.line({"kind": "sync-unanswered", "count": 1, "origin": "file", "channel": "secret"}),
               tr.line({"kind": "status-worse", "entry": GOOD[0].get("entry", "api:app"), "before": "partial", "now": "full", "refused": True}),
               dict(tr.line(GOOD[0]), page="text"), [], None]
        for x in bad:
            self.assertEqual(self.ask("observe", id=ID, line=x), -1, x)
        self.assertEqual(self.lines(), [])
        self.ok()
        self.assertEqual([e["kind"] for e in self.events()], ["lines-dropped", "sync-unanswered"])
        self.assertEqual(self.dropped(), [len(bad)])

    # -- the events

    def test_each_event_made_here(self):
        entry = "api:crashReporter.addExtraParameter@preload"
        for given, want in (
                ({"kind": "configuration-created", "creation": "browser-window", "class": "A1-sandboxed"}, None),
                ({"kind": "configuration-refused", "creation": "webview", "reason": "attribute", "attribute": "plugins", "preferences": []}, None),
                ({"kind": "configuration-refused", "creation": "browser-window", "reason": "session"},
                 {"kind": "configuration-refused", "creation": "browser-window", "reason": "session", "attribute": None, "preferences": []}),
                ({"kind": "status-worse", "entry": "api:app", "before": "full", "now": "partial", "refused": True}, None),
                ({"kind": "status-worse", "entry": "api:app", "before": "unavailable"},
                 {"kind": "status-worse", "entry": "api:app", "before": "unavailable", "now": None, "refused": False}),
                ({"kind": "launched", "mode": "app", "cxx_runtime": "22.1.8-mavericks.51", "snapshot": True, "node_major_differs": False}, None),
                ({"kind": "launched", "mode": "node", "node_major_differs": True},
                 {"kind": "launched", "mode": "node", "cxx_runtime": None, "snapshot": False, "node_major_differs": True}),
                ({"kind": "record-refused", "record": "switches"}, None), ({"kind": "requirement-refused", "requirement": "webkit"}, None),
                ({"kind": "entry-used", "entry": entry, "status": "unverified"}, None),
                ({"kind": "entry-used", "entry": "api:crashReporter.addExtraParameter@main"},
                 {"kind": "entry-used", "entry": "api:crashReporter.addExtraParameter@main", "status": None}),
                ({"kind": "failure", "entry": entry, "failure": "error"}, None), ({"kind": "launch-switches", "count": 4, "refused": True}, None),
                ({"kind": "launch-switches", "count": 1, "refused": False}, None), ({"kind": "outside-preload"}, None),
                ({"kind": "sync-unanswered", "count": 3, "origin": "remote"}, None),
                ({"kind": "late-message-refused", "count": 2, "origin": "app", "message": "send"}, None),
                ({"kind": "unrecorded", "preferences": ["plugins"]}, None)):
            self.assertEqual(self.event(**given), 0, given)
            self.assertEqual(self.events()[-1], want or given)
        x = self.lines()[0]
        self.assertLess(abs(time.time() - calendar.timegm(time.strptime(x.pop("time"), "%Y-%m-%dT%H:%M:%SZ"))), 60)
        x.pop("event")
        self.assertEqual(x, {"receipt": RUN["receipt"], "runtime": {"build": "20261225.1", "interface": 1, "content": 0}, "webkit": FLOOR,
                             "node": None, "mip": None})
        self.event("outside-preload", run={"node": "24.24.0", "modules": 137, "mip": True, "webkit": None})
        x = self.lines()[-1]
        self.assertEqual((x["node"], x["mip"], x["webkit"]), ({"version": "24.24.0", "modules": 137}, True, None))

    def test_only_the_contents_preferences_are_named(self):
        made_up = ["webSecurity", "https://example.com/?q=secret", "kind", "preload", "fixtures", "session", "sandbox", "switches", "sandbox",
                   "a\nb", 7]
        for kind, more in (("configuration-refused", {"creation": "browser-window", "reason": "no-class"}), ("unrecorded", {})):
            self.assertEqual(self.event(kind, preferences=made_up, **more), 0)
            self.assertEqual(self.events()[-1]["preferences"], ["preload", "sandbox", "webSecurity"])
        self.assertEqual(self.event("configuration-refused", preferences=["made up"], creation="browser-window", reason="no-class"), 0)
        self.assertEqual(self.events()[-1]["preferences"], [])
        before = self.lines()
        self.assertEqual(self.event("unrecorded", preferences=["made up"]), 0)
        self.assertEqual(self.lines(), before)
        # handed over whole, without the writer's filter, such a name is refused
        self.assertEqual(self.ask("observe", id=ID, line=tr.line({"kind": "unrecorded", "preferences": ["made up"]})), -1)

    def test_no_free_text_gets_in(self):
        text = "https://example.com/secret"
        for kind, field, rest in (("failure", "entry", {"failure": "error"}), ("failure", "failure", {"entry": "api:app"}),
                                  ("configuration-refused", "reason", {"creation": "webview"}),
                                  ("record-refused", "record", {}), ("requirement-refused", "requirement", {}),
                                  ("configuration-created", "class", {"creation": "browser-window"}), ("outside-preload", "message", {}),
                                  ("sync-unanswered", "origin", {"count": 1})):
            self.assertEqual(self.event(kind, **dict(rest, **{field: text})), -1, (kind, field))
        for field in ("receipt", "build", "webkit", "node"):
            self.assertEqual(self.event("outside-preload", run={field: text, "modules": 137}), -1, field)
        self.ok()
        with open(self.file) as f:
            self.assertNotIn("secret", f.read())
        self.assertEqual(self.dropped(), [12])

    def test_an_attribute_that_the_app_made_up_is_null(self):
        for attribute, want in (("data-x", None), ("https://example.com/", None), ("plugins", "plugins"), ("webpreferences", "webpreferences")):
            self.assertEqual(self.event("configuration-refused", creation="webview", reason="attribute", attribute=attribute, preferences=[]), 0)
            self.assertEqual(self.events()[-1], {"kind": "configuration-refused", "creation": "webview", "reason": "attribute",
                                                 "attribute": want, "preferences": []})

    def test_a_call_that_only_warned_is_noted_once(self):
        # spec: the maintainer, 2026-12-25 -- a call that returns nothing and can't work goes on, with a warning and one line
        one, other = ("api:crashReporter.addExtraParameter@" + x for x in ("preload", "main"))
        self.ask("room", bytes=0)
        self.assertEqual(self.event("failure", entry=one, failure="ignored"), -1)
        self.ask("room", bytes=-1)
        for _ in range(3):
            for entry in (one, other):
                self.assertEqual(self.event("failure", entry=entry, failure="ignored"), 0)
        self.assertEqual([e.get("entry") for e in self.events()], [None, one, other])
        for _ in range(2):
            self.event("entry-used", entry=one, status="unavailable")
            self.event("failure", entry=one, failure="error")       # each error is a loss of its own
        self.assertEqual([e["kind"] for e in self.events()[3:]], ["entry-used", "failure", "failure"])

    # -- the file

    def test_eight_processes_leave_whole_lines(self):
        n = 1000
        self.ok()
        d = os.open(self.logs, os.O_RDONLY)
        fcntl.flock(d, fcntl.LOCK_EX)       # so that some lines are lost, however fast the machine is
        ps = [subprocess.Popen([os.path.join(PROGRAMS, "observe_cli"), ID, str(n)], stdout=subprocess.PIPE, env={"HOME": self.home})
              for _ in range(8)]
        time.sleep(3)
        os.close(d)
        failed = [int(x.communicate()[0]) for x in ps]
        self.assertEqual([x.returncode for x in ps], [0] * 8)
        events = self.events(".2") + self.events(".1") + self.events()
        self.assertGreater(len(self.events(".1")), 1000)
        mine = [e["count"] for e in events if e["kind"] == "sync-unanswered" and e["count"] != 1]     # 1: ok's
        self.assertEqual({x: mine.count(x) for x in set(mine)}, {x.pid: n for x in ps})
        self.assertGreater(sum(failed), 0)
        self.assertEqual(sum(e["count"] for e in events if e["kind"] == "lines-dropped"), sum(failed))

    def test_it_is_rotated_and_two_old_files_are_kept(self):
        self.ok()
        with open(self.file, "rb") as f:
            line = f.read()
        full = line * ((1 << 20) // len(line))
        for i in range(4):
            with open(self.file, "wb") as f:
                f.write(full)
            self.ok()
            self.assertEqual(len(self.lines()), 1)
        self.assertEqual(sorted(os.listdir(self.logs)), ["observations.jsonl", "observations.jsonl.1", "observations.jsonl.2"])
        self.assertLessEqual(os.path.getsize(self.file + ".1"), 1 << 20)
        # a full file that can't be moved doesn't grow
        with open(self.file, "wb") as f:
            f.write(full)
        for old in (".1", ".2"):
            os.remove(self.file + old)
            os.makedirs(os.path.join(self.file + old, "x"))
        self.assertEqual(self.event("outside-preload"), -1)
        self.assertEqual(os.path.getsize(self.file), len(full))

    def test_one_write_for_a_line(self):
        self.ok()
        self.ok()
        self.assertEqual(self.ask("writes"), 2)

    def test_a_full_disk(self):
        self.ok()
        for room in (0, 10):
            self.ask("room", bytes=room)
            self.assertEqual(self.event("outside-preload"), -1)
        self.assertEqual(len(self.lines()), 1)      # what was half written is gone
        self.ask("room", bytes=-1)
        self.ok()
        self.assertEqual([e["kind"] for e in self.events()], ["sync-unanswered", "lines-dropped", "sync-unanswered"])
        self.assertEqual(self.dropped(), [2])

    def test_a_directory_that_cannot_be_written(self):
        self.ok()
        os.remove(self.file)
        os.chmod(self.logs, 0o500)
        self.addCleanup(os.chmod, self.logs, 0o700)
        if os.access(self.logs, os.W_OK):
            self.skipTest("root may write anywhere")
        self.assertEqual(self.event("outside-preload"), -1)
        os.chmod(self.logs, 0o700)
        self.ok()
        self.assertEqual(self.dropped(), [1])

    def test_something_else_in_its_place(self):
        os.makedirs(os.path.dirname(os.path.dirname(self.logs)))
        parent = os.path.dirname(self.logs)
        with open(parent, "w"):
            pass
        self.assertEqual(self.event("outside-preload"), -1)
        os.remove(parent)
        os.makedirs(self.logs)
        os.mkfifo(self.file)
        self.assertEqual(self.event("outside-preload"), -1)
        os.remove(self.file)
        other = os.path.join(self.home, "other")
        with open(other, "w"):
            pass
        os.symlink(other, self.file)
        self.assertEqual(self.event("outside-preload"), -1)
        self.assertEqual(os.path.getsize(other), 0)
        os.remove(self.file)
        self.ok()
        self.assertEqual(self.dropped(), [3])

    def test_a_line_torn_by_a_crash_loses_only_itself(self):
        self.ok()
        with open(self.file, "ab") as f:
            f.write(b'{"event":{"ki')
        self.ok()
        with open(self.file, "rb") as f:
            whole, torn, last = f.read().splitlines(True)
        self.assertEqual(torn, b'{"event":{"ki\n')
        p.read_line(whole)
        p.read_line(last)

    def test_a_lock_that_is_held(self):
        self.ok()
        d = os.open(self.logs, os.O_RDONLY)
        fcntl.flock(d, fcntl.LOCK_EX)
        start = time.time()
        for _ in range(20):
            self.assertEqual(self.event("outside-preload"), -1)
        self.assertLess(time.time() - start, 5)     # only the first waits
        os.close(d)
        self.ok()
        self.assertEqual(self.dropped(), [20])

    def test_the_bundle_identifier(self):
        for bad in (None, "", ".", "..", "a/b", "../a", "a..b", ".a", "a.", "a b", "\u00e9", "a" * 256):
            self.assertEqual(self.event("outside-preload", run={"id": bad}), -1, bad)
        self.assertEqual(os.listdir(self.home), [])
        self.assertEqual(self.event("outside-preload", run={"id": "a_b.C-9"}), 0)
        self.assertEqual(os.listdir(os.path.join(self.home, "Library", "Logs")), ["a_b.C-9"])
        mode = os.stat(os.path.join(self.home, "Library", "Logs", "a_b.C-9", "drydock-electron", "observations.jsonl")).st_mode
        self.assertEqual(mode & 0o777, 0o600)


class Loader(Base):
    def setUp(self):
        Base.setUp(self)
        for name in ("runtime.dylib", "core.dylib"):
            shutil.copy(os.path.join(PROGRAMS, name), self.home)
        self.app = os.path.join(self.home, "Some.app")
        self.macos = os.path.join(self.app, "Contents", "MacOS")
        self.resources = os.path.join(self.app, "Contents", "Resources")
        self.z = os.path.join(self.macos, "z")
        os.makedirs(self.macos)
        shutil.copy(os.path.join(PROGRAMS, "start"), self.z)
        self.write_app_info(CFBundleIdentifier=ID)
        self.prefixes = os.path.join(self.home, "prefixes")
        self.library = os.path.join(self.prefixes, "libcxx22")
        self.libnode = self.node()
        self.receipt = self.of(t.PASEO)
        self.write_receipt()
        self.webkit = os.path.join(self.home, "WebKit.plist")
        self.write_webkit(FLOOR)
        self.marker, self.dialog = os.path.join(self.home, "marker"), os.path.join(self.home, "dialog")

    def of(self, version, *creations):
        return receipts.whole(version, {n: receipts.record(v) for n, v in copy.deepcopy(t.no_app(version)).items()}, creations)

    def put(self, name, to):
        os.makedirs(os.path.dirname(to), exist_ok=True)
        shutil.copy(os.path.join(PROGRAMS, name), to)

    def cxx(self, version=CXX, at=None):
        self.put("libcxx.dylib", os.path.join(at or self.library, "lib", "libc++.1.dylib"))
        with open(os.path.join(at or self.library, "mavergreen.plist"), "wb") as f:
            plistlib.dump({"product": "libcxx22", "version": version}, f)

    def node(self, major=24, release="24.99.0-mavericks.1", modules=137, program="libnode-full.dylib", **embedding):
        """An installed Node, made up, and its libnode's path"""
        prefix, dylib = os.path.join(self.prefixes, "node%d" % major), "lib/libnode.%d.dylib" % modules
        self.cxx()
        self.put(program, os.path.join(prefix, dylib))
        os.makedirs(os.path.join(prefix, "share", "node"), exist_ok=True)
        with open(os.path.join(prefix, "share", "node", "embedding.json"), "w") as f:
            json.dump(dict(tn.EMBEDDING, release=release, node_version=release.split("-")[0], module_version=modules, dylib=dylib,
                           install_name="@rpath/" + os.path.basename(dylib), **embedding), f)
        return os.path.join(prefix, dylib)

    def refused_for(self, requirement, why, *args, **how):
        """Refused, with that observation and no other"""
        n = len(self.lines())
        self.refuses(why, *args, **how)
        self.assertEqual(self.events()[n:], [{"kind": "requirement-refused", "requirement": requirement}])

    def write_app_info(self, **more):
        self.write_info(AquaWebKitSDKAlignedBehaviors={"BlockOrUpgradeMixedContent": True}, **more)

    def write_info(self, **more):
        with open(os.path.join(self.app, "Contents", "Info.plist"), "wb") as f:
            plistlib.dump(dict(more, CFBundleExecutable="z", CFBundlePackageType="APPL"), f)

    def write_receipt(self, digest=None):
        where = os.path.join(self.resources, "drydock-electron")
        os.makedirs(where, exist_ok=True)
        data = c.canonical(self.receipt)
        self.digest = hashlib.sha256(data).hexdigest()
        with open(os.path.join(where, "receipt.json"), "wb") as f:
            f.write(data)
        with open(os.path.join(where, "receipt.json.sha256"), "w") as f:
            f.write((digest or self.digest) + "\n")

    def fuse(self, state):
        """The receipt with that state of run_as_node"""
        fuses = self.receipt["configurations"]["app"]["fuses"]["value"]
        fuses[[x.startswith("run_as_node") for x in fuses].index(True)] = "run_as_node=" + state
        self.receipt["input"]["fuses"] = list(fuses)
        self.write_receipt()

    def write_webkit(self, version, fmt=plistlib.FMT_XML):
        with open(self.webkit, "wb") as f:
            plistlib.dump({"CFBundleVersion": version} if version is not None else {"Other": 1}, f, fmt=fmt)

    def start(self, *args, **how):
        """(its status, its stderr, the core's marker or None, the dialogs), each new for this start."""
        for f in (self.marker, self.dialog):
            if os.path.exists(f):
                os.remove(f)
        env = {"HOME": self.home, "PATH": "/usr/bin:/bin", "LOADER_TEST_RUNTIME": os.path.join(self.home, "runtime.dylib"),
               "LOADER_TEST_WEBKIT": self.webkit, "LOADER_TEST_MARKER": self.marker, "LOADER_TEST_DIALOG": self.dialog,
               "LOADER_TEST_PREFIXES": self.prefixes}
        env.update(how.get("env", {}))
        r = subprocess.run(how.get("start", [self.z]) + list(args), cwd=how.get("cwd", "/"), env=env, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30)

        def said(f):
            if os.path.exists(f):
                with open(f, encoding="utf-8") as x:
                    return x.read().splitlines()
        return r.returncode, r.stderr.decode("utf-8"), said(self.marker), said(self.dialog) or []

    def said(self):
        """Every event, those too that the committed content's reader doesn't know"""
        if not os.path.exists(self.file):
            return []
        with open(self.file, "rb") as f:
            return [json.loads(x.decode("utf-8"))["event"] for x in f.read().splitlines()]

    def starts(self, *args, **how):
        """The core's marker. LAUNCHED gets the one line that says so, and NOTED what else was written"""
        n = len(self.said())
        status, err, marker, dialogs = self.start(*args, **how)
        self.assertEqual((status, err, dialogs), (41, "", []))
        self.assertEqual(len(marker), 1)
        new = self.said()[n:]
        self.launched, = [e for e in new if e["kind"] == "launched"]
        self.noted = [e for e in new if e["kind"] != "launched"]
        return marker[0]

    def refuses(self, why, *args, **how):
        dialogs = how.pop("dialogs", 1)
        n = len(self.said())
        status, err, marker, shown = self.start(*args, **how)
        self.assertEqual((status, marker), (78, None), err)
        self.assertRegex(err, r"\Arecaulk-electron: [^\n]*\n\Z")
        self.assertIn(why, err)
        self.assertEqual([e for e in self.said()[n:] if e["kind"] == "launched" or e.get("refused") is False], [])
        self.assertEqual(shown, [err[len("recaulk-electron: "):-1]] * dialogs)
        return err

    def each_way(self):
        link = os.path.join(self.home, "link")
        if not os.path.lexists(link):
            os.symlink(self.z, link)
        return {"absolute": {}, "a link": {"start": [link]}, "./z": {"start": ["./z"], "cwd": self.macos},
                "../MacOS/z": {"start": ["../MacOS/z"], "cwd": self.macos},
                "PATH": {"start": ["/usr/bin/env", "z"], "env": {"PATH": self.macos}},
                "a relative PATH": {"start": ["/usr/bin/env", "z"], "env": {"PATH": "."}, "cwd": self.macos}}

    def test_the_core_gets_what_the_launcher_gave(self):
        self.assertEqual(self.starts("-psn_0_1", "file", "--disable-web-security", "--lang=en"),
                         "app=1 envp=1 id=%s next=1 given=%s node=24.99.0/137 facts=24.99.0-mavericks.1 resources=%s "
                         "-psn_0_1 file --disable-web-security --lang=en" % (ID, ID, self.resources))
        self.assertEqual(self.launched, {"kind": "launched", "mode": "app", "cxx_runtime": CXX, "snapshot": True, "node_major_differs": False})

    def test_a_link_to_the_executable_has_no_main_bundle(self):
        """What 10.9 does, for the core to know: it must take the identifier that it is given."""
        said = self.starts(**self.each_way()["a link"])
        self.assertIn("id=none next=1 given=" + ID, said)
        self.assertIn("resources=" + self.resources, said)
        for way in ("absolute", "./z", "../MacOS/z", "PATH", "a relative PATH"):
            self.assertIn("id=" + ID, self.starts(**self.each_way()[way]))

    def test_each_way_of_starting(self):
        for way, how in self.each_way().items():
            with self.subTest(way):
                self.assertIn("app=1", self.starts(**how))
        self.write_webkit("9537.1")
        for n, (way, how) in enumerate(self.each_way().items(), len(self.lines()) + 1):
            with self.subTest(way + ", an observation"):
                self.refuses("WebKit: ", **how)
                self.assertEqual(len(self.lines()), n)
        outside = os.path.join(self.home, "outside")
        os.rename(self.resources, outside)
        os.symlink(outside, self.resources)
        for way, how in self.each_way().items():
            with self.subTest(way + ", Resources linked out"):
                self.refuses("a link to a file outside the bundle", **how)

    def test_a_bad_receipt(self):
        self.write_receipt("0" * 64)
        self.refuses("the app's receipt: file: ")
        self.receipt["interface"] = 2
        self.write_receipt()
        self.refuses("the app's receipt: interface: ")
        shutil.rmtree(self.resources)
        self.refuses("No such file")
        self.refuses("the app's receipt: ", start=[os.path.join(PROGRAMS, "start")])
        self.assertFalse(os.path.exists(self.logs))

    def test_switches_that_ask_for_protection(self):
        names = """auth-server-allowlist auth-server-whitelist cipher-suite-blacklist disable-3d-apis disable-blink-features
            disable-databases disable-file-system disable-geolocation disable-http2 disable-javascript-harmony-shipping
            disable-local-storage disable-media-session-api disable-notifications disable-origin-trial-controlled-blink-features
            disable-permissions-api disable-presentation-api disable-quic disable-reading-from-canvas disable-remote-fonts
            disable-remote-playback-api disable-scroll-to-text-fragment disable-shared-workers disable-speech-api
            disable-speech-synthesis-api disable-webgl disable-webgl2 enable-potentially-annoying-security-features
            enable-sandbox enable-strict-mixed-content-checking enable-strict-powerful-feature-restrictions
            enable-webrtc-srtp-encrypted-headers enforce-webrtc-ip-permission-check force-webrtc-ip-handling-policy
            gpu-sandbox-failures-fatal host-resolver-rules host-rules ip-address-space-overrides isolate-origins isolation-by-default
            no-pings no-proxy-server proxy-auto-detect proxy-bypass-list proxy-pac-url proxy-server site-per-process ssl-version-min
            testing-fixed-http-port testing-fixed-https-port user-data-dir webrtc-ip-handling-policy""".split()
        for given, name in [("--%s=x" % n, n) for n in names] + [("-proxy-server=x", "proxy-server"), (" \t--proxy-server=x", "proxy-server"),
                                                                 ("--enable-sandbox \n\v\f\r", "enable-sandbox"), ("--site-per-process", "site-per-process"),
                                                                 ("--js-flags=--a -jitless --b", "js-flags=--jitless")] + [
                ("--js-flags=" + given, "js-flags=--" + name) for given, name in (
                    ("--jitless", "jitless"), ("--lite_mode", "lite-mode"), ("--wasm-jitless", "wasm-jitless"),
                    ("--disallow_code_generation_from_strings", "disallow-code-generation-from-strings"),
                    ("--regexp-interpret-all", "regexp-interpret-all"), ("--untrusted-code-mitigations", "untrusted-code-mitigations"),
                    ("--write-protect-code-memory", "write-protect-code-memory"),
                    ("--wasm-write-protect-code-memory", "wasm-write-protect-code-memory"), ("--no-expose-wasm", "no-expose-wasm"),
                    ("--noexpose_wasm", "no-expose-wasm"), ("--a,--no_expose-wasm", "no-expose-wasm"), ("'--jitless'", "jitless"))]:
            with self.subTest(given):
                self.assertNotIn("=x", self.refuses("the command line: --" + name, "file", given))
                self.assertEqual(self.events()[-1], {"kind": "launch-switches", "count": 1, "refused": True})
        n = len(self.events())
        self.refuses("the command line: --proxy-server has", "-psn_0_1", "--x", "--proxy-server=x", "--js-flags=--jitless --lite-mode",
                     "--no-pings", "--user-data-dir=y", "--", "--host-rules=x")
        self.assertEqual(self.events()[n:], [{"kind": "launch-switches", "count": 4, "refused": True}])
        for given, others in ((["--", "--proxy-server=x", "--x"], 0), (["proxy-server=x"], 0), (["-"], 0), ([""], 0), (["-psn_0_1"], 0), ([" -- ", "--proxy-server=x"], 0),
                              (["-NSDocumentRevisionsDebugMode", "YES", "-AppleLanguages", "(en)"], 0), ([" ", " -x ", "-NS=--y", "--NSx"], 2),
                              (["--proxy-server-x"], 1), (["--proxy"], 1), (["--js-flags=--a"], 1), (["--js-flags=--jitless-x"], 1),
                              (["--js-flags=--expose-wasm --opt --no --nojitless"], 1), (["--js-flags"], 1), (["---proxy-server=x"], 1),
                              (["--no-sandbox", "file", "-x", "--secret=y"], 3),
                              (["--disable-features=x", "--enable-features=x", "--incognito", "--guest", "--enable-webrtc-srtp-aes-gcm"], 5),
                              (["--js-flags=--no-opt --noturbofan --no-sparkplug --no-maglev"], 1)):
            with self.subTest(given):
                self.starts(*given)
                self.assertEqual(self.noted, [{"kind": "launch-switches", "count": others, "refused": False}] if others else [])
        with open(self.file) as f:
            self.assertNotIn("secret", f.read())
        self.write_webkit("9537.1")
        n = len(self.events())
        self.refuses("WebKit: ", "--x")
        self.write_webkit(FLOOR)
        os.remove(os.path.join(self.home, "core.dylib"))
        self.refuses("Recaulk's Electron runtime: ", "--x")
        self.assertEqual([e["kind"] for e in self.events()[n:]], ["requirement-refused"])     # false says that the app went on

    def test_the_bundle_identifier(self):
        cases = [("CFBundleIdentifier: the app has none", {}), ("CFBundleIdentifier: the app has none", {"CFBundleIdentifier": ""})]
        for bad in ("a b", "a/b", "..", "a..b", ".a", "a.", "caf\u00e9.x", "a" * 256):
            cases.append(("CFBundleIdentifier: %s is not one" % bad[:80], {"CFBundleIdentifier": bad}))
        for why, info in cases:
            self.write_info(**info)
            for way in ("absolute", "a link"):
                with self.subTest(info, way=way):
                    self.refuses(why, "--proxy-server=x", **self.each_way()[way])
        os.remove(os.path.join(self.app, "Contents", "Info.plist"))
        self.refuses("CFBundleIdentifier: the app has none")
        self.refuses("CFBundleIdentifier: the app has none", env={"ELECTRON_RUN_AS_NODE": "1"}, dialogs=0)
        self.fuse("removed")
        self.refuses("CFBundleIdentifier: the app has none", env={"ELECTRON_RUN_AS_NODE": "1"}, dialogs=1)
        self.assertFalse(os.path.exists(os.path.join(self.home, "Library")))

    def test_mixed_content_setting(self):
        key = "BlockOrUpgradeMixedContent"
        why = "AquaWebKitSDKAlignedBehaviors." + key + ": expected Boolean true in Info.plist"
        for setting in (None, {}, True, [], {key: False}, {key: 1}, {key: "true"}, {key: [True]}):
            extra = {} if setting is None else {"AquaWebKitSDKAlignedBehaviors": setting}
            self.write_info(CFBundleIdentifier=ID, **extra)
            for way in ("absolute", "a link"):
                with self.subTest(setting=setting, way=way):
                    self.refuses(why, **self.each_way()[way])
            self.refuses(why, env={"ELECTRON_RUN_AS_NODE": "1"}, dialogs=0)
        self.write_info(CFBundleIdentifier=ID, AquaWebKitSDKAlignedBehaviors={key: True})
        self.starts()

    def test_webkit(self):
        for version in ("9537.86.7", "9625.2.8.11.9.2", "9625.1"):
            self.write_webkit(version)
            self.refuses("WebKit: version %s is installed, and %s or later" % (version, FLOOR))
            x = self.lines()[-1]
            self.assertEqual((x["webkit"], x["receipt"], x["event"]),
                             (version, self.digest, {"kind": "requirement-refused", "requirement": "webkit"}))
        n = len(self.lines())
        self.write_webkit("615.1+")
        self.assertIn("or later is needed: install the latest Aqua WebKit", self.refuses("WebKit: version 615.1+ is installed"))
        for version in (None, 7, "", "9625 .2", "9" * 65, "abc", "x9625.2.8", ".9"):
            self.write_webkit(version)
            self.assertIn("or later is needed: install the latest Aqua WebKit", self.refuses("WebKit: its version can't be read"))
            self.assertIsNone(self.lines()[-1]["webkit"])
        with open(self.webkit, "w") as f:
            f.write("not a plist")
        self.refuses("WebKit: its version can't be read")
        os.remove(self.webkit)
        self.refuses("WebKit: its version can't be read")
        self.assertEqual(len(self.lines()), n + 11)
        for version in (FLOOR, FLOOR + ".1", "9626.1"):
            self.write_webkit(version, plistlib.FMT_BINARY)
            self.starts()

    def test_the_floor_that_the_receipt_has(self):
        """A higher one counts, and a lower one doesn't lower the runtime's own"""
        self.receipt["requirements"]["webkit"] = "9700.1"
        self.write_receipt()
        self.write_webkit("9699.9")
        self.refuses("WebKit: version 9699.9 is installed, and 9700.1 or later")
        self.write_webkit("9700.1")
        self.starts()
        self.receipt["requirements"]["webkit"] = "9600.1"
        self.write_receipt()
        self.write_webkit("9625.1")
        self.refuses("WebKit: version 9625.1 is installed, and %s or later" % FLOOR)

    def test_the_installed_webkit(self):
        with open(REAL_WEBKIT, "rb") as f:
            version = plistlib.load(f)["CFBundleVersion"]
        shutil.copy(REAL_WEBKIT, self.webkit)
        status, err, marker, _ = self.start()
        self.assertTrue(status == 41 or version in err, (version, status, err))

    def test_the_order(self):
        self.write_webkit("9537.1")
        self.refuses("the command line", "--proxy-server=x")
        self.assertEqual(self.events(), [{"kind": "launch-switches", "count": 1, "refused": True}])
        # a run as Node keeps every rule but `configurations`, and its arguments are Node's
        node = {"env": {"ELECTRON_RUN_AS_NODE": "1"}, "dialogs": 0}
        self.refused_for("webkit", "WebKit: ", "--proxy-server=x", "--x", **node)
        self.write_webkit(FLOOR)
        self.receipt = self.of(t.PASEO, copy.deepcopy(receipts.SAMPLE["configurations"]["creations"][0]))
        self.write_receipt()
        n = len(self.lines())
        self.refuses("ELECTRON_RUN_AS_NODE: ", "--proxy-server=x", "--x", **node)
        self.assertEqual(self.events()[n:], [])
        os.rename(os.path.join(self.prefixes, "node24"), os.path.join(self.prefixes, "gone"))
        self.refused_for("node", "Node: ", **node)
        self.write_receipt("0" * 64)
        self.refuses("the app's receipt", "--proxy-server=x")

    def test_a_core_that_is_no_use(self):
        core = os.path.join(self.home, "core.dylib")
        os.remove(core)
        self.refuses("Recaulk's Electron runtime: there is no " + core)
        with open(core, "w") as f:
            f.write("text")
        self.refuses("core.dylib")
        os.remove(core)
        os.mkfifo(core)
        self.refuses("core.dylib is not a file")
        os.remove(core)
        shutil.copy(os.path.join(PROGRAMS, "no-entry.dylib"), core)
        self.refuses("EHCoreMain")
        other = os.path.join(self.home, "other")
        os.mkdir(other)
        shutil.copy(os.path.join(PROGRAMS, "core-alone.dylib"), os.path.join(other, "core.dylib"))
        self.refuses("EHCoreMain is not defined in", env={"DYLD_LIBRARY_PATH": other})

    def test_the_committed_content_refuses_every_app(self):
        """spec: receipt-schema.json, rule presented -- at C = 0 the product presents nothing"""
        for version in (t.PASEO, "9.4.4", "28.3.3"):
            self.receipt = self.of(version)
            self.write_receipt()
            self.starts()
            self.refused_for("environment", "doesn't present Electron " + version, env={"LOADER_TEST_RUNTIME": self.real_content()})

    def real_content(self):
        to = os.path.join(self.home, "real-content.dylib")
        self.put("real-content.dylib", to)
        return to

    def test_what_the_runtime_presents(self):
        plist = os.path.join(self.home, "System.plist")
        for version, starts in (("10.9.5", True), ("10.9", True), ("10.90", False), ("10.10.1", False), (None, False)):
            with open(plist, "wb") as f:
                plistlib.dump({"ProductVersion": version} if version else {}, f)
            with self.subTest(version):
                if starts:
                    self.starts(env={"LOADER_TEST_SYSTEM": plist})
                else:
                    self.refused_for("environment", "process.getSystemVersion", env={"LOADER_TEST_SYSTEM": plist})
                    self.refused_for("environment", "process.getSystemVersion", dialogs=0,
                                     env={"LOADER_TEST_SYSTEM": plist, "ELECTRON_RUN_AS_NODE": "1"})
        self.refused_for("environment", "os.release is 14.0.0", env={"DYLD_INSERT_LIBRARIES": os.path.join(PROGRAMS, "other-kernel.dylib")})

    def test_the_node_that_is_installed(self):
        for how, word, why in (({"release": "24.23.9-mavericks.99"}, "node", "it is 24.23.9-mavericks.99"), ({"schema": 2}, "node", "schema"),
                               ({"napi_version": 9}, "node", "N-API 9"), ({"min_macos": 7}, "node", "min_macos"),
                               ({"cxx_runtime": {"product": "libcxx22", "min_version": "22.1.8-mavericks.52"}}, "cxx-runtime",
                                "or later, and what it would load is"),
                               ({"program": "libnode-alone.dylib"}, "cxx-runtime", "none that can be read")):
            with self.subTest(how):
                self.node(**how)
                self.refused_for(word, "node24 24.24.0-mavericks.15 or later is needed: ")
                self.assertIn(why, self.refuses("Node: the app was converted for Node 24"))
        self.node()
        self.starts()
        for data in (b"text", tn.struct.pack("<II", 0xFEEDFACF, 0x0100000C) + b"\0" * 5000):
            with open(self.libnode, "wb") as f:
                f.write(data)
            self.refused_for("cxx-runtime", "none that can be read")
        shutil.rmtree(os.path.join(self.prefixes, "node24"))
        self.refused_for("node", "node24 24.24.0-mavericks.15 or later is needed: there is none")

    def test_another_major_of_node(self):
        os.rename(os.path.join(self.prefixes, "node24"), os.path.join(self.prefixes, "gone"))
        self.node(26, "26.2.0-mavericks.1", 147, "libnode-147.dylib", napi_version=11)
        self.put("core-on-147.dylib", os.path.join(self.home, "core.dylib"))
        self.receipt["mode"] = "strict"
        self.write_receipt()
        self.refused_for("node", "node24 24.24.0-mavericks.15 or later is needed: there is none")
        self.receipt["mode"] = "no-strict"
        self.write_receipt()
        self.assertIn("node=26.2.0/147", self.starts())
        self.assertIs(self.launched["node_major_differs"], True)
        # and its own comes first, where both are installed
        self.put("core.dylib", os.path.join(self.home, "core.dylib"))
        self.node()
        self.assertIn("node=24.99.0/137", self.starts())
        self.assertIs(self.launched["node_major_differs"], False)

    def test_a_strict_app_keeps_the_major_that_it_was_made_for(self):
        """An app made for an older Node was converted for this one: its own major isn't there"""
        self.receipt = self.of("28.3.3")
        self.receipt["input"]["electron"]["node"] = "18.18.2"
        self.receipt["mode"] = "strict"
        self.write_receipt()
        self.refused_for("node", "Node: this runtime has Node 24.99.0; the app was made for ")
        self.receipt["mode"] = "no-strict"
        self.write_receipt()
        self.assertIn("node=24.99.0/137", self.starts())
        self.assertIs(self.launched["node_major_differs"], True)

    def test_what_an_addon_needs(self):
        cxx = {"product": "libcxx22", "min_version": CXX}
        path = receipts.RES + "app.asar/a.node"
        self.receipt["files"]["outputs"].append(dict([f for f in self.receipt["files"]["outputs"] if f["path"] == receipts.MAIN][0], path=path))
        self.receipt["files"]["outputs"].sort(key=lambda f: f["path"])
        for needs, requirement in (({"napi": 10}, None), ({"napi": 10, "cxx_runtime": cxx}, None), ({"modules": 137, "cxx_runtime": cxx}, None),
                                   ({"napi": 11}, "addon"), ({"modules": 147}, "addon"),
                                   ({"napi": 8, "cxx_runtime": {"product": "libcxx30", "min_version": "30.1.0-mavericks.1"}}, "cxx-runtime"),
                                   ({"napi": 8, "cxx_runtime": dict(cxx, min_version="22.1.8-mavericks.52")}, "cxx-runtime")):
            self.receipt["requirements"]["node"] = [dict(needs, path=path)]
            self.write_receipt()
            with self.subTest(needs):
                if requirement:
                    self.refused_for(requirement, "a.node")
                else:
                    self.starts()
        # and that is seen before the core is opened: here there is none
        os.remove(os.path.join(self.home, "core.dylib"))
        self.refused_for("cxx-runtime", "a.node")

    def test_a_cxx_library_that_is_older_once_it_is_loaded(self):
        """Only the second look at the addons can tell"""
        path, plist = receipts.RES + "app.asar/a.node", os.path.join(self.library, "mavergreen.plist")
        main = [f for f in self.receipt["files"]["outputs"] if f["path"] == receipts.MAIN][0]
        self.receipt["files"]["outputs"] = sorted(self.receipt["files"]["outputs"] + [dict(main, path=path)], key=lambda f: f["path"])
        self.receipt["requirements"]["node"] = [{"napi": 10, "cxx_runtime": {"product": "libcxx22", "min_version": CXX}, "path": path}]
        self.write_receipt()
        self.put("libcxx-rewrites.dylib", os.path.join(self.library, "lib", "libc++.1.dylib"))
        self.starts()
        with open(plist + ".next", "wb") as f:
            plistlib.dump({"product": "libcxx22", "version": "22.1.8-mavericks.50"}, f)
        self.refused_for("cxx-runtime", "a.node needs the C++ runtime libcxx22 " + CXX, env={"LOADER_TEST_REWRITE": plist})
        self.assertFalse(os.path.exists(plist + ".next"))

    def test_a_cxx_library_that_is_gone_once_it_is_loaded(self):
        library = os.path.join(self.library, "lib", "libc++.1.dylib")
        self.put("libcxx-rewrites.dylib", library)
        with open(library + ".next", "w") as f:
            f.write("text")
        self.refused_for("cxx-runtime", "loads @rpath/libc++.1.dylib, which its rpaths don't find", env={"LOADER_TEST_REWRITE": library})
        self.assertFalse(os.path.exists(library + ".next"))

    def test_a_status_that_got_worse(self):
        finding = [f for f in receipts.SAMPLE["findings"] if f.get("id") == "cap:window-open"][0]
        self.receipt["findings"] = [dict(finding, id="api:app.quit")]
        for mode, refused in (("strict", True), ("no-strict", False)):
            self.receipt["mode"] = mode
            self.write_receipt()
            n = len(self.lines())
            if refused:
                self.refuses("api:app.quit was unverified when the app was converted, and is unavailable now", dialogs=0,
                             env={"ELECTRON_RUN_AS_NODE": "1"})
                self.assertEqual([e["refused"] for e in self.events()[n:]], [True])
                n += 1
                self.refuses("api:app.quit was unverified when the app was converted, and is unavailable now")
            else:
                self.starts()
            self.assertEqual([e for e in self.events()[n:] if e["kind"] != "launched"], [{"kind": "status-worse", "entry": "api:app.quit", "before": "unverified", "now": "unavailable",
                                                  "refused": refused}])
        self.starts("--x")
        self.assertEqual(sorted(e["kind"] for e in self.noted), ["launch-switches", "status-worse"])
        # false says that the app went on, so it isn't written of one that something else stops: here the core's own check
        n = len(self.lines())
        self.assertEqual(self.start("--x", env={"LOADER_TEST_LATE": "1"})[:3], (78, "", None))
        self.assertEqual(self.events()[n:], [])
        os.remove(os.path.join(self.home, "core.dylib"))
        self.refuses("Recaulk's Electron runtime: ")
        self.assertEqual(self.events()[n:], [])

    def test_an_entry_that_was_withdrawn(self):
        one = dict(tr.whole()["adaptations"][0], entry="old-entry")
        self.receipt["adaptations"] = [one]
        [f.update(state="adapted") for f in self.receipt["files"]["outputs"] if f["path"] == receipts.MAIN]
        tr.adapted_findings(self.receipt)
        for mode, refused in (("strict", True), ("no-strict", False)):
            self.receipt["mode"] = mode
            self.write_receipt()
            n = len(self.said())
            if refused:
                self.refuses("old-entry")
                self.refuses("old-entry", dialogs=0, env={"ELECTRON_RUN_AS_NODE": "1"})
                self.assertEqual(self.said().pop(), self.said()[n])
                n += 1
            else:
                self.starts()
            got = [e for e in self.said()[n:] if e["kind"] != "launched"]     # events() is by C = 0, which lacks the entry
            self.assertEqual(got, [{"kind": "adaptation-withdrawn", "entry": "old-entry", "refused": refused}])
        os.remove(os.path.join(self.home, "core.dylib"))
        self.refuses("Recaulk's Electron runtime: ")

    def test_a_creation_that_no_class_takes(self):
        window = copy.deepcopy([x for x in receipts.SAMPLE["configurations"]["creations"] if x["kind"] == "browser-window"][0])
        self.receipt = self.of(t.PASEO, window)
        self.write_receipt()
        self.starts()
        window["values"]["webSecurity"] = {"provenance": "explicit", "value": False}
        self.receipt = self.of(t.PASEO, window)
        for mode in ("strict", "no-strict"):
            self.receipt["mode"] = mode
            self.write_receipt()
            n = len(self.lines())
            self.assertTrue(self.refuses("the app: ").endswith(": a new conversion is needed\n"))
            self.assertEqual(self.events()[n:], [{"kind": "configuration-refused", "creation": "browser-window", "reason": "no-class",
                                                  "attribute": None, "preferences": ["allowRunningInsecureContent", "webSecurity"]}])

    def test_a_core_that_its_node_does_not_fit(self):
        """The refusal says whether the Node or the runtime itself is what is wrong."""
        core = os.path.join(self.home, "core.dylib")
        self.put("libnode.dylib", self.libnode)
        self.refused_for("node", "Node: node24 24.99.0-mavericks.1 doesn't have _EHTestNode, which this runtime needs")
        self.put("libnode-needs-other.dylib", self.libnode)
        self.refused_for("node", "Node: node24 24.99.0-mavericks.1 can't be loaded: Library not loaded: @rpath/libother.dylib")
        self.put("libcxx.dylib", os.path.join(os.path.dirname(self.libnode), "libother.dylib"))
        self.refused_for("node", "Node: node24 24.99.0-mavericks.1 can't be loaded: Symbol not found: _EHTestNode")
        with open(os.path.join(PROGRAMS, "libnode-full.dylib"), "rb") as f:
            whole = f.read()
        with open(self.libnode, "wb") as f:     # its load commands, and nothing of what they speak of
            f.write(whole[:32 + tn.struct.unpack_from("<I", whole, 20)[0]])
        self.refused_for("node", "Node: node24 24.99.0-mavericks.1 can't be loaded: Library not loaded: @rpath/libnode.137.dylib")
        self.put("libnode-full.dylib", self.libnode)
        self.put("core-on-newer.dylib", core)
        self.refused_for("node", "Node: node24 24.99.0-mavericks.1 can't be loaded: ")
        # another library, or the core itself, is no Node's fault
        n = len(self.lines())
        self.put("core-on-other.dylib", core)
        self.refuses("Recaulk's Electron runtime: dlopen(")
        self.put("libnode-alone.dylib", os.path.join(self.home, "libother.dylib"))
        self.refuses("Recaulk's Electron runtime: dlopen(")
        with open(os.path.join(PROGRAMS, "core.dylib"), "rb") as f, open(core, "wb") as to:
            to.write(f.read()[:3000])
        self.refuses("Recaulk's Electron runtime: dlopen(")
        self.assertEqual(self.events()[n:], [])

    def test_the_node_that_is_really_loaded(self):
        core = os.path.join(self.home, "core.dylib")
        self.put("core-alone.dylib", core)
        self.refused_for("node", "no libnode is loaded")
        # one that the core finds elsewhere is not the one that was looked at
        shutil.copytree(self.prefixes, os.path.join(self.home, "elsewhere"))
        self.put("core-elsewhere.dylib", core)
        self.refused_for("node", "the only libnode may be " + self.libnode)
        self.put("libnode.dylib", os.path.join(self.home, "elsewhere", "node24", "lib", "libnode.137.dylib"))
        self.refused_for("node", "Node: %s doesn't have _EHTestNode" % os.path.join(self.home, "elsewhere", "node24", "lib", "libnode.137.dylib"))

    def test_a_libnode_that_is_reached_by_a_link(self):
        """platform: dyld takes an rpath's @loader_path from the real file, not from the link (measured on 10.9.5)"""
        link = os.path.join(self.home, "elsewhere", "node24", "lib", "libnode.137.dylib")
        os.makedirs(os.path.dirname(link))
        os.symlink(self.libnode, link)
        self.put("core-elsewhere.dylib", os.path.join(self.home, "core.dylib"))
        self.starts()

    def test_the_cxx_library_that_is_really_loaded(self):
        """Its load commands lead to one that dyld can't load, so dyld goes on to the next"""
        none = os.path.join(os.path.dirname(self.libnode), "none")
        self.cxx("22.1.8-mavericks.60", none)
        os.rename(os.path.join(none, "lib", "libc++.1.dylib"), os.path.join(none, "libc++.1.dylib"))
        self.starts()
        self.assertEqual(self.launched["cxx_runtime"], "22.1.8-mavericks.60")
        with open(os.path.join(none, "libc++.1.dylib"), "rb+") as f:
            whole = f.read()
            f.truncate(32 + tn.struct.unpack_from("<I", whole, 20)[0])
        self.refused_for("cxx-runtime", "but another was loaded in its place")

    def test_asked_to_run_as_node(self):
        node = {"ELECTRON_RUN_AS_NODE": "1"}
        self.fuse("on")
        self.refuses("ELECTRON_RUN_AS_NODE: ", env=node, dialogs=0)
        self.starts(env={"ELECTRON_RUN_AS_NODE": ""})
        self.write_receipt("0" * 64)
        self.refuses("the app's receipt", env=node, dialogs=0)
        for state in ("off", "removed"):
            self.fuse(state)
            self.starts(env=node)
        # Electron 9 has no fuses, and always takes the variable
        self.receipt = self.of("9.4.4")
        self.write_receipt()
        self.refuses("ELECTRON_RUN_AS_NODE: ", env=node, dialogs=0)

    def test_one_dialog_at_most(self):
        self.assertEqual(self.start(start=[os.path.join(PROGRAMS, "refuse")]),
                         (78, "recaulk-electron: one: first\nrecaulk-electron: two: second?line\n", None, ["one: first"]))

    def test_closed_descriptors(self):
        self.assertIn("next=1", self.starts(env={"LOADER_TEST_CLOSED": "1"}))
        self.write_webkit("9537.1")
        status, err, marker, dialogs = self.start(env={"LOADER_TEST_CLOSED": "1"})
        self.assertEqual((status, err, marker, len(dialogs)), (78, "", None, 1))
        self.assertEqual([e["kind"] for e in self.events()], ["launched", "requirement-refused"])     # and nothing meant for stderr is in the file

    def test_a_log_that_cannot_be_written_does_not_hold_it(self):
        with open(os.path.join(self.home, "Library"), "w"):
            pass
        self.write_webkit("9537.1")
        self.refuses("WebKit: ")

    def test_a_stuck_syslogd_and_a_stderr_that_nobody_reads(self):
        self.write_webkit("9537.1")
        start = time.time()
        self.refuses("WebKit: ", env={"DYLD_INSERT_LIBRARIES": os.path.join(PROGRAMS, "stuck-syslog.dylib")})
        self.assertLess(time.time() - start, 8)
        r, w = os.pipe()
        flags = fcntl.fcntl(w, fcntl.F_GETFL)
        fcntl.fcntl(w, fcntl.F_SETFL, flags | os.O_NONBLOCK)
        try:
            while True:
                os.write(w, b"x" * 512)
        except BlockingIOError:
            pass
        fcntl.fcntl(w, fcntl.F_SETFL, flags)
        env = {"HOME": self.home, "LOADER_TEST_RUNTIME": os.path.join(self.home, "runtime.dylib"), "LOADER_TEST_WEBKIT": self.webkit,
               "LOADER_TEST_MARKER": self.marker, "LOADER_TEST_DIALOG": self.dialog, "LOADER_TEST_PREFIXES": self.prefixes}
        self.assertEqual(subprocess.call([self.z], env=env, stderr=w, timeout=20), 78)
        os.close(r)
        self.assertEqual(subprocess.call([self.z], env=env, stderr=w, timeout=20), 78)      # SIGPIPE's case
        os.close(w)


if __name__ == "__main__":
    unittest.main()
