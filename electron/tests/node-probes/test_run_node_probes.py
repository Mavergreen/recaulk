# platform: host-agnostic -- python3; no probe runs, only programs like sh and sleep
# spec: run_node_probes.py -- what it prints is what verify.py reads: a good answer passes, and a planted fault does not. No
#       fault of a probe's stops the others, or leaves its case without a report
import contextlib
import hashlib
import io
import json
import os
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import run_node_probes as r  # noqa: E402
import sign  # noqa: E402
import test_verify as t  # noqa: E402
import verify as v  # noqa: E402

BARE = ("probe", "case", "status", "seq", "attempt")
PYTHON2 = "/usr/bin/python2.7"      # the guest's


def bare(report):
    return dict((name, value) for name, value in report.items() if name not in BARE)


def stalled_n1():
    """The guest stood still for 600 ms, and Node and the control with it."""
    still = t.without(t.AROUND, 3001, 3599)
    return t.n1("real", "panel", node=still, reads=t.reading(still), control=still)


def silent_n1():
    return t.n1("real", "panel", node=t.without(t.AROUND, 3001, 6999))


ASKED_FOR_ROOT = []


class Unprivileged(subprocess.Popen):
    """No test may become root on the Mac of whoever runs it. The driver turns most errors into a report, so Base looks at the list."""

    def __init__(self, command, *more, **options):
        words = command.split() if isinstance(command, str) else command
        if [one for one in words if os.path.basename(str(one)) == "sudo"]:
            ASKED_FOR_ROOT.append(command)
            raise OSError("a test started %s" % (command,))
        super().__init__(command, *more, **options)


class Base(unittest.TestCase):
    def nobody_asked_for_root(self):
        asked = list(ASKED_FOR_ROOT)
        del ASKED_FOR_ROOT[:]
        self.assertEqual(asked, [])

    def setUp(self):
        self.addCleanup(self.nobody_asked_for_root)
        self.addCleanup(setattr, subprocess, "Popen", subprocess.Popen)
        subprocess.Popen = Unprivileged
        self.dir = os.path.realpath(tempfile.mkdtemp(prefix="run-node-probes."))
        self.addCleanup(shutil.rmtree, self.dir)
        os.makedirs(os.path.join(self.dir, "here", "apps", "recaulk-electron"))
        self.addCleanup(setattr, r, "HERE", r.HERE)
        r.HERE = os.path.join(self.dir, "here")
        self.crashes = os.path.join(self.dir, "crashes")    # no crash report of this machine's, nor one here for it
        os.mkdir(self.crashes)
        self.addCleanup(setattr, r, "CRASHES", r.CRASHES)
        r.CRASHES = [self.crashes]
        self.state = os.path.join(self.dir, "state")
        os.mkdir(self.state)

    def probes(self, half="session"):
        probes = r.Probes(half, self.state)
        probes.verifier = v
        probes.disposable = True    # for tests that replace whatever would run
        probes.system_log = lambda: None        # it is this machine's
        self.addCleanup(probes.close)
        return probes

    def printed(self, work):
        """The lines WORK prints."""
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            work()
        return out.getvalue().splitlines()

    def app(self, script):
        """An App whose program is SCRIPT, for which $REPORT and $NOTES are where they go."""
        probes = self.probes()
        path = os.path.join(self.dir, "program")
        with open(path, "w") as out:
            out.write("#!/bin/sh\nwhile [ $# -gt 0 ]; do case $1 in --report) REPORT=$2 ;; --notes) NOTES=$2 ;; esac; shift 2; done\n"
                      + script)
        os.chmod(path, 0o755)
        probes.launcher = lambda app="Node Probe": path
        return r.App(probes, "hello")

    def verdict(self, lines, probe):
        return [(kind, words) for name, kind, words in v.judge(lines) if name == probe][0]


class Reports(Base):
    def test_a_whole_good_run_passes(self):
        def work():
            printer = r.Printer(self.state)
            for report in t.GOOD:
                more = {"attempt": report["attempt"]} if "attempt" in report else {}
                printer(report["probe"], report["case"], dict(bare(report), **more))
        lines = self.printed(work)
        self.assertEqual(len(lines), len(t.GOOD))
        self.assertEqual([one for one in v.judge(lines) if one[1] != "PASS"], [])

    def test_seq_goes_on_after_the_restart(self):
        self.printed(lambda: r.Printer(self.state)("jitter", "nobody", {}))
        lines = self.printed(lambda: r.Printer(self.state)("jitter", "session", {}))
        self.assertIn('"seq":2', lines[0])

    def test_what_a_log_can_not_carry_is_incomplete(self):
        for wrong in ({"reads": [[n, n] for n in range(3000)]}, {"rss": float("nan")}):
            report = dict(bare(t.n1("real", "panel")), attempt=1, **wrong)
            lines = self.printed(lambda: r.Printer(self.state)("n1", "real:panel", report))
            self.assertEqual(len(lines), 1)
            self.assertLess(len(lines[0]), v.LINE_MOST)
            reports, bad = v.read_log(lines)
            self.assertEqual((reports["n1", "real:panel"][0]["status"], bad), ("timeout", []))

    def test_the_marker_is_nowhere_in_the_sources(self):
        for name in os.listdir(HERE):
            if name.endswith((".sh", ".py", ".js", ".m", ".c", ".h")) and name not in ("verify.py", "test_verify.py"):
                with open(os.path.join(HERE, name), encoding="utf-8") as source:
                    self.assertNotIn(v.MARK + "{", source.read(), name)

    def test_control(self):
        zero = 1000.0
        ticks = [zero + 50 * n + 0.4 for n in range(100)]
        good = r.control_of(ticks, zero)
        self.assertEqual(v.control_of({"control": good}, 1000, 3000), [])
        late = r.control_of(ticks[:40] + [one + 300 for one in ticks[40:]], zero)
        self.assertEqual(v.control_of({"control": late}, 1000, 3000), [(1950, 2300)])
        with self.assertRaises(r.Missing):
            r.control_of([], zero)
        # a guest that stood still often before the case leaves no more in the report than the case needs
        slow = [zero + 100 * n for n in range(600)]
        self.assertGreater(len(r.control_of(slow, zero)["gaps"]), 590)
        busy = r.control_of(slow, zero, 35000)
        self.assertEqual((busy["first"], len(busy["gaps"])), (34000, 259))
        self.assertEqual(v.control_of({"control": busy}, 35000, 59000), v.control_of({"control": r.control_of(slow, zero)}, 35000, 59000))


class Trying(Base):
    def test_a_fault_of_the_probes_own_is_incomplete_and_the_rest_goes_on(self):
        probes = self.probes()

        def broken():
            raise KeyError("nothing")
        lines = self.printed(lambda: (probes.try_it("n6", ["main:on"], 1, broken),
                                      probes.try_it("n6", ["worker:on"], 1, lambda: [bare(t.MAKE["n6"]("worker:on"))])))
        kind, words = self.verdict(lines, "n6")
        self.assertEqual(kind, "INCOMPLETE")
        self.assertIn("main:on: it did not finish: timeout, not a timeout: KeyError", words)
        self.assertNotIn("worker:on", words)

    def test_a_crash_is_a_failure(self):
        probes = self.probes()

        def crashed():
            raise r.Crashed("signal 11", pids=[7], crash_reports=[{"name": "Node Probe", "pid": 7}])
        kind, words = self.verdict(self.printed(lambda: probes.try_it("n4", ["with_node"], 1, crashed)), "n4")
        self.assertEqual(kind, "FAIL")
        self.assertIn("signal 11", words)

    def test_nothing_starts_past_the_budget(self):
        probes = self.probes()
        probes.budget = 0
        kind, words = self.verdict(self.printed(lambda: probes.try_it("n7b", ["open"], 1, lambda: 1 / 0)), "n7b")
        self.assertEqual(kind, "INCOMPLETE")
        self.assertIn("not started", words)

    def tries(self, *reports):
        """What REPEAT prints of a case that gives REPORTS in turn: the attempts' numbers and the verdict's kind."""
        probes, given = self.probes(), [bare(report) for report in reports]
        lines = self.printed(lambda: probes.repeat("n1", ["real:panel"], 1, lambda: [given.pop(0)]))
        found = v.read_log(lines)[0]["n1", "real:panel"]
        judged = v.settle(*v.Run({("n1", "real:panel"): found}).attempts("n1", "real:panel") + (
            lambda one: v.n1_case(one, "panel", "common"),))
        return [one["attempt"] for one in found], judged[0]

    def test_only_an_inconclusive_case_is_tried_again(self):
        good, slow, bad = t.n1("real", "panel"), stalled_n1(), silent_n1()
        no_menu = dict(good, modes=[t.DEFAULT, "another"])
        self.assertEqual(self.tries(good), ([1], "PASS"))
        self.assertEqual(self.tries(bad), ([1], "FAIL"))
        self.assertEqual(self.tries(no_menu), ([1], "INCOMPLETE"))
        self.assertEqual(self.tries(slow, good), ([1, 2], "PASS"))
        self.assertEqual(self.tries(slow, bad), ([1, 2], "FAIL"))
        self.assertEqual(self.tries(slow, slow, slow), ([1, 2, 3], "INCONCLUSIVE"))

    def test_n1b_and_n2_are_judged_by_verify(self):
        still = t.stalled(5000, 6000, until=32000)
        waits = [5] * 300
        waits[50] = 1000                    # posted at 5000
        slow = [t.n1b("idle"), t.n1b("busy", waits, control=still)]
        self.assertEqual(v.n1b_pair(slow)[0], "INCONCLUSIVE")
        self.assertTrue(r.inconclusive(v, slow))
        self.assertFalse(r.inconclusive(v, [t.n1b("idle"), t.n1b("busy")]))
        self.assertFalse(r.inconclusive(v, [t.MAKE["n2"]("covered:held")]))
        node = [one if one < 50000 else one + 2000 for one in t.MAKE["n2"]("covered:held")["node"]]
        late = dict(t.MAKE["n2"]("covered:held"), node=node)
        self.assertFalse(r.inconclusive(v, [late]))
        at = [one for one in node if one < 50000][-1]
        self.assertTrue(r.inconclusive(v, [dict(late, control=t.stalled(at, at + 3000, until=125000))]))

    @unittest.skipUnless(os.path.exists(PYTHON2), "only 10.9 has the guest's Python 2.7")
    def test_the_guests_python_judges_as_this_one(self):
        samples = [[t.n1("real", "panel")], [stalled_n1()], [silent_n1()], [t.planted("menu")],
                   [t.n1b("idle"), t.n1b("busy")], [t.MAKE["n2"]("hidden:held")]]
        with open(os.path.join(self.dir, "samples"), "w") as out:
            json.dump(samples, out)
        script = ("import json, sys; sys.dont_write_bytecode = True; sys.path.insert(0, sys.argv[1])\n"
                  "import run_node_probes as r; v = r.load_verifier()\n"
                  "print(json.dumps([r.inconclusive(v, one) for one in json.load(open(sys.argv[2]))]))\n"
                  "print(v.n1_case(json.load(open(sys.argv[2]))[0][0], 'panel', 'common')[0])")
        got = subprocess.check_output([PYTHON2, "-c", script, HERE, os.path.join(self.dir, "samples")]).decode().splitlines()
        self.assertEqual(json.loads(got[0]), [r.inconclusive(v, one) for one in samples])
        self.assertEqual(got[1], "PASS")


class Processes(Base):
    # spec: tests/no-crash-reports.sh -- KILL stands for every signal that ends a program, as it leaves no crash report

    def test_children(self):
        probes = self.probes()
        child = r.Child(probes, "sh", ["/bin/sh", "-c", "echo out; kill -KILL $$"])
        self.assertTrue(child.wait(10))
        self.assertEqual((child.ended(), child.read()), ({"exit": None, "signal": int(signal.SIGKILL)}, "out\n"))
        child = r.Child(probes, "sh", ["/bin/sh", "-c", "exit 7"], closed=[0, 1, 2])
        self.assertTrue(child.wait(10))
        self.assertEqual(child.ended(), {"exit": 7, "signal": None})
        child = r.Child(probes, "sleep", ["/bin/sleep", "60"])
        self.assertFalse(child.wait(0.2))
        child.stop()
        self.assertFalse(child.alive())

    def ends(self, script, limit=10):
        why = []

        def work():
            try:
                app = self.app(script)
                app.probes.rest = lambda otherwise: min(otherwise, 2)       # no crash report will come
                why.append(app.reports(limit))
            except r.Missing as error:
                why.append((type(error).__name__, str(error)))
        self.printed(work)
        return why[0]

    def test_an_apps_answer(self):
        self.assertEqual(self.ends("echo '[{\"a\": 1}]' > $REPORT"), [{"a": 1}])
        self.assertEqual(self.ends("kill -KILL $$")[0], "Crashed")
        self.assertIn("after its report", self.ends("echo '[]' > $REPORT; echo '1.0 reported ' >> $NOTES; kill -KILL $$")[1])
        self.assertEqual(self.ends("echo '1.0 failed no WKWebView' >> $NOTES; exit 71"),
                         ("Missing", "not a timeout: it ended with status 71: no WKWebView"))
        self.assertEqual(self.ends("sleep 30", limit=0.3), ("Missing", "no report within 0 s"))
        self.assertEqual(self.ends("echo '[{}]' > $REPORT; sleep 30", limit=0.5), [{}])


class Held(Base):
    """A crashed process that ReportCrash holds is there still, and only its crash report or its state says so."""
    REPORT = ('printf "Process: Node Probe [%%s]\\n\\nException Type:  EXC_BAD_ACCESS (SIGSEGV)\\n" $$ > %s/one.crash\n')

    def tried(self, script, limit, work=lambda app: app.reports(0.5)):
        """(the lines printed, the report) of n1 idle, for an app that does SCRIPT."""
        app = lambda: self.app(script)
        lines = self.printed(lambda: self.probes_of(app, limit, work))
        return lines, list(v.read_log(lines)[0].values())[0][0]

    def probes_of(self, app, limit, work):
        made = []

        def start():
            made.append(app())
            return [work(made[0])]
        # the app belongs to the same Probes that tries it
        probes = self.probes()
        self.probes = lambda half="session": probes
        probes.try_it("n1", ["idle"], limit, start)
        self.assertFalse(made[0].alive())

    def test_its_report_comes_at_once(self):
        began = time.time()
        lines, report = self.tried(self.REPORT % self.crashes + "exec sleep 60", 30, lambda app: app.reports(25))
        self.assertEqual((report["status"], "signal 11" in report["reason"]), ("crashed", True), report)
        self.assertLess(time.time() - began, 15)
        self.assertTrue([line for line in lines if "EXC_BAD_ACCESS" in line])

    def test_its_report_comes_after_the_probe_was_late(self):
        lines, report = self.tried("sleep 2\n" + self.REPORT % self.crashes + "exec sleep 60", 15)
        self.assertEqual(report["status"], "crashed", report)
        self.assertTrue([line for line in lines if "EXC_BAD_ACCESS" in line])

    def test_its_report_never_comes(self):
        self.addCleanup(setattr, r, "in_crash", r.in_crash)
        r.in_crash = lambda pid: True
        lines, report = self.tried("exec sleep 60", 2)
        self.assertEqual((report["status"], "ReportCrash still holds" in report["reason"]), ("crashed", True), report)
        self.assertEqual(self.verdict(lines, "n1")[0], "FAIL")

    def test_one_that_hangs_can_leave_the_others_their_time(self):
        began = time.time()
        self.assertEqual(self.tried("exec sleep 60", 30, lambda app: app.reports(0.2, grace=0.2))[1]["status"], "timeout")
        self.assertLess(time.time() - began, 20)

    def test_one_that_hangs_did_not_crash(self):
        self.assertEqual(self.tried("exec sleep 60", 2)[1]["status"], "timeout")

    def test_a_signal_waits_for_the_report(self):
        script = "(sleep 1; %s) & kill -KILL $$" % (self.REPORT % self.crashes).replace("$$ >", "'$$' >").strip()
        script = script.replace("'$$'", '"$$"')
        lines, report = self.tried(script, 15)
        self.assertEqual((report["status"], "by its crash report" in report["reason"]), ("crashed", True), report)

    def test_the_first_tests_name_it(self):
        probes = self.probes()
        path = os.path.join(self.dir, "program")
        with open(path, "w") as out:
            out.write("#!/bin/sh\n%sexec sleep 60\n" % (self.REPORT % self.crashes))
        os.chmod(path, 0o755)
        probes.launcher = lambda app="Node Probe": path
        probes.snapshot = lambda case: ("/nonexistent", "for a test", "why")
        kind, words = self.verdict(self.printed(lambda: probes.first("snapshot_garbage")), "first")
        self.assertEqual(kind, "FAIL")
        self.assertIn("snapshot_garbage: it crashed: signal 11", words)

    def test_its_state(self):
        self.addCleanup(setattr, r, "output", r.output)
        for state, others, held in (("UE", "7 /System/Library/CoreServices/ReportCrash", True), ("UE", "7 /bin/sh", False),
                                    ("S", "7 /System/Library/CoreServices/ReportCrash", False)):
            r.output = lambda command, state=state, others=others: state + "\n" if "state=" in command else others + "\n"
            self.assertEqual(r.in_crash(5), held)


class Helpers(Base):
    def test_one_that_hangs_costs_only_its_own_probe(self):
        probes, began = self.probes(), time.time()
        lines = self.printed(lambda: (
            probes.try_it("n6", ["main:on"], 30, lambda: [{"x": r.output(["/bin/sh", "-c", "echo so far; exec sleep 60"], 0.5)}]),
            probes.try_it("n6", ["worker:on"], 30, lambda: [bare(t.MAKE["n6"]("worker:on"))])))
        self.assertLess(time.time() - began, 20)
        words = self.verdict(lines, "n6")[1]
        self.assertIn("main:on: it did not finish: timeout, /bin/sh -c", words)
        self.assertIn("so far", words)
        self.assertNotIn("worker:on", words)
        self.assertIn("did not end", r.evidence(["/bin/sleep", "60"], 0.2))

    def test_an_open_that_hangs_is_an_answer(self):
        """`open` may wait for the daemon; then the app was not started, which is what n7b asks."""
        probes, hung = self.probes(), []
        self.addCleanup(setattr, r, "evidence", r.evidence)

        def evidence(command, limit=20):
            notes = command[command.index("--notes") + 1]
            if notes.endswith("control"):
                with open(notes, "w") as out:
                    out.write("1.0 pid 99999999\n2.0 exiting \n")
                return ""
            hung.append(command)
            return "/usr/bin/open did not end within 20 s"
        r.evidence = evidence
        probes.as_node = lambda *arguments, **more: r.Child(probes, "the daemon", ["/bin/sleep", "60"])
        self.addCleanup(setattr, r, "OPENED", r.OPENED)
        r.OPENED = 1
        lines = self.printed(probes.n7b)
        self.assertEqual(len(hung), 1)
        report = v.read_log(lines)[0]["n7b", "open"][0]
        self.assertEqual((report["status"], report["control_started"], report["started"], report["daemon_alive"]),
                         ("ok", True, False, True))

    def test_nothing_in_the_driver_waits_without_a_limit(self):
        with open(os.path.join(HERE, "run_node_probes.py"), encoding="utf-8") as source:
            text = source.read()
        for call in ("subprocess.call", "check_output", "check_call", "communicate", "process.wait"):
            self.assertNotIn(call, text)

    def test_what_a_probe_leaves_running_is_stopped(self):
        probes, left = self.probes(), []

        def work():
            left.append(r.Child(probes, "sleep", ["/bin/sleep", "60"]))
            raise r.Missing("for a test")
        self.printed(lambda: probes.try_it("n6", ["main:on"], 30, work))
        self.assertFalse(left[0].alive())

    def test_words_beyond_ascii(self):
        for word in ("caf\u00e9", "caf\u00e9".encode("utf-8"), OSError(2, "caf\u00e9"), r.Missing("caf\u00e9")):
            self.assertIn("caf\u00e9", r.worded(word))
            self.assertEqual(self.printed(lambda: r.say(word if not isinstance(word, Exception) else r.worded(word)))[0].count("caf?"), 1)

    @unittest.skipUnless(os.path.exists(PYTHON2), "only 10.9 has the guest's Python 2.7")
    def test_words_beyond_ascii_in_the_guests_python(self):
        script = ("# -*- coding: utf-8 -*-\nimport sys; sys.dont_write_bytecode = True; sys.path.insert(0, sys.argv[1])\n"
                  "import run_node_probes as r\nr.CRASHES = []\nr.HERE = sys.argv[2]\np = r.Probes('session', sys.argv[3])\n"
                  "def fail(error):\n    raise error\n"
                  "for n, error in enumerate([r.Missing(u'caf\\xe9'), r.Missing('caf\\xc3\\xa9'), OSError(2, 'caf\\xc3\\xa9'),"
                  " r.Crashed(u'caf\\xe9'), r.Crashed('caf\\xc3\\xa9')]):\n"
                  "    p.try_it('n6', [['main:on', 'main:off', 'worker:on', 'worker:off', 'spawnSync:on'][n]], 9, lambda: fail(error))\n"
                  "p.close()\n")
        lines = subprocess.check_output([PYTHON2, "-c", script, HERE, r.HERE, self.state]).decode("utf-8").splitlines()
        reports, bad = v.read_log(lines)
        self.assertEqual((len(reports), bad), (5, []))
        for found in reports.values():
            self.assertIn("caf\u00e9", found[0]["reason"])


class Summary(Base):
    def test_it_has_what_no_verdict_shows(self):
        probes = self.probes()
        lines = self.printed(probes.sums)
        for words in ("SUMMARY Stop, then End, with a busy worker: not tried", "SUMMARY n8: it did not come to Keys E",
                      "SUMMARY crash reports: none"):
            self.assertTrue([line for line in lines if words in line], words)
        self.printed(lambda: probes.sum_up("n8", "E read its own"))
        with open(os.path.join(self.crashes, "one.crash"), "w") as out:
            out.write("Process: Node Probe [77]\nException Type:  EXC_BAD_ACCESS (SIGSEGV)\n")
        probes.ran[77] = "Node Probe n1, for n1 real:panel"
        lines = self.printed(probes.sums)
        self.assertTrue([line for line in lines if "SUMMARY n8: E read its own" in line])
        self.assertTrue([line for line in lines if "Node Probe [77], signal 11: Node Probe n1, for n1 real:panel" in line])

    def test_what_has_no_verdict_is_named_when_it_crashes(self):
        probes = self.probes()
        path = os.path.join(self.dir, "program")
        with open(path, "w") as out:
            out.write("#!/bin/sh\nkill -KILL $$\n")
        os.chmod(path, 0o755)
        probes.launcher = lambda app="Node Probe": path
        probes.rest = lambda otherwise: 0.1         # no crash report will come
        self.printed(probes.beside_first)
        said = dict(probes.summary)
        self.assertIn("IT CRASHED: signal 9", said["Stop, then End, with a busy worker"])


class Covered(Base):
    """N2's window, and what the window server says is above it."""
    OURS = {"number": 5, "pid": 50, "owner": "Node Probe", "layer": 0, "alpha": 1, "bounds": [80, 100, 600, 442]}
    OVER = {"number": 9, "pid": 90, "owner": "Node Cover", "layer": 3, "alpha": 1, "bounds": [0, 0, 1024, 768]}

    # as this 10.9.5 Mac lists it, whatever apps run
    SYSTEM = {"number": 2, "pid": 60, "owner": "Window Server", "layer": 2147483646, "alpha": 1, "bounds": [0, 0, 1024, 768]}

    def looked(self, *windows, **more):
        return dict({"ms": 7, "occlusion": 8194, "active": False, "number": 5,
                     "screens": [[0, 0, 1024, 768]], "displays": [], "windows": list(windows)}, **more)

    def test_what_the_window_server_says(self):
        for windows, covered, above in (
                ([self.OVER, self.OURS], True, 1), ([self.OURS], False, 0), ([self.OURS, self.OVER], False, 0),
                ([dict(self.OVER, alpha=0.9), self.OURS], False, 1), ([dict(self.OVER, bounds=[0, 0, 0, 0]), self.OURS], False, 0),
                ([dict(self.OVER, bounds=[0, 0, 1024, 541]), self.OURS], False, 1), ([dict(self.OVER, pid=50), self.OURS], False, 1),
                ([dict(self.OVER, bounds=[0, 0, 1024, 22]), self.OVER, self.OURS], True, 1), ([self.SYSTEM, self.OURS], False, 1),
                ([self.SYSTEM, self.OVER, self.OURS], True, 2), ([self.OVER], None, 0), ([], None, 0)):
            seen = r.seen_of(self.looked(*windows), 90)
            self.assertEqual((seen["covered"], len(seen["above"])), (covered, above), windows)
        self.assertEqual((seen["ms"], seen["visible"], seen["active"]), (7, True, False))
        self.assertFalse(r.seen_of(self.looked(self.OURS, occlusion=8192), 90)["visible"])
        self.assertIs(r.seen_of(self.looked(self.OVER, self.OURS), None)["covered"], False)     # a case without a cover

    def attempt(self, covering="(1.0, '{}')", ends=False, case="covered:free", windows=None):
        """What N2's CASE reports, with stand-ins for both apps and the control."""
        test, probes, self.options = self, self.probes(), {}
        good, asked = bare(t.MAKE["n2"](case)), case

        class App(object):
            stopped = []
            process = type("Process", (), {"pid": 90})

            def __init__(self, probes, case, **more):
                self.case = case
                test.options[case] = more

            def until(self, names, seconds):
                return eval(covering) if self.case == "cover" else (1.0, "")

            def reports(self, limit):
                return [dict((name, good[name]) for name in ("from", "to", "node", "state")) | {
                    "looks": [test.looked(*windows or (test.OVER, test.OURS))]}]

            def alive(self):
                return not (ends and self.case == "cover")

            def stop(self):
                self.stopped.append(self.case)

            complain = check = lambda self: None

        class Tick(object):
            def __init__(self, probes):
                pass

            def fires(self):
                return [r.now() + 50 * n for n in range(5)]

            def stop(self):
                pass
        for name, stand_in in (("App", App), ("Tick", Tick)):
            self.addCleanup(setattr, r, name, getattr(r, name))
            setattr(r, name, stand_in)
        lines = self.printed(lambda: probes.n2(asked))
        self.assertEqual(App.stopped, ["cover"])
        return v.read_log(lines)[0]["n2", asked][0]

    def test_an_app_in_the_background_has_another_beside_it(self):
        report = self.attempt(case="background:free", windows=(dict(self.OVER, layer=0, bounds=[804, 42, 200, 100]), self.OURS))
        self.assertEqual((report["status"], report["seen"][0]["covered"], report["seen"][0]["above"]), ("ok", False, []))
        self.assertEqual((self.options["cover"]["beside"], self.options["n2"]["state"]), ("1", "background"))
        self.assertNotIn("held", self.options["n2"])
        self.attempt()
        self.assertNotIn("beside", self.options["cover"])

    def test_the_report_says_what_was_above(self):
        report = self.attempt()
        self.assertEqual((report["status"], report["seen"][0]["covered"], "looks" in report), ("ok", True, False))

    def test_a_cover_that_does_not_come_or_does_not_stay_is_told(self):
        self.assertIn("did not cover", self.attempt(covering="None")["reason"])
        self.assertIn("ended before", self.attempt(ends=True)["reason"])


class Signing(unittest.TestCase):
    def test_the_requirement_is_laid_out_as_apples(self):
        # the designated requirement of 10.9.5's /bin/ls, `identifier "com.apple.ls" and anchor apple`, without the "and" (6)
        # and the anchor (3), and with the one requirement counted and its offset and lengths made to fit
        self.assertEqual(sign.named("com.apple.ls").hex(), "fade0c01" "00000034" "00000001" "00000003" "00000014"
                         "fade0c00" "00000020" "00000001" "00000002" "0000000c" + b"com.apple.ls".hex())
        self.assertEqual(len(sign.named("abcde")), 20 + 20 + 8)

    def test_the_code_directory_vouches_for_the_requirements_and_the_plist(self):
        code, wanted = b"x" * 5000, sign.named("a.b")
        whole = sign.signature(code, "a.b", b"plist", wanted)
        self.assertIn(wanted, whole)
        self.assertIn(hashlib.sha1(wanted).digest() + hashlib.sha1(b"plist").digest() + hashlib.sha1(code[:4096]).digest(), whole)
        self.assertEqual(struct.unpack_from(">I", whole, 4)[0], len(whole))
        self.assertNotIn(b"\xfa\xde\x0c\x00", sign.signature(code, "a.b", b"plist"))


class Bundles(Base):
    """The lines of build-electron-node-probes.sh that make and sign the bundles, with a header of a program for the launcher."""

    def built(self):
        repository = os.path.join(HERE, *[os.pardir] * 3)
        with open(os.path.join(repository, "build", "build-electron-node-probes.sh")) as text:
            lines = text.read().split("# apps begin\n")[1].split("# apps end\n")[0]
        for name in ("D", "P/apps"):
            os.makedirs(os.path.join(self.dir, name))
        text = struct.pack("<16s16sQQIIIIIIII", b"__text", b"__TEXT", 2048, 100, 2048, 0, 0, 0, 0, 0, 0, 0)
        segment = lambda name, at, size, sections: struct.pack(
            "<II16sQQQQiiII", 0x19, 72 + len(sections), name, at, 4096, at, size, 7, 5, len(sections) // 80, 0) + sections
        commands = segment(b"__TEXT", 0, 4096, text) + segment(b"__LINKEDIT", 4096, 300, b"")
        launcher = os.path.join(self.dir, "D", "launcher")
        with open(launcher, "wb") as out:
            head = struct.pack("<IIIIIIII", 0xfeedfacf, 0x01000007, 3, 2, 2, len(commands), 0, 0)
            out.write((head + commands).ljust(4096, b"\0") + b"L" * 300)
        os.chmod(launcher, 0o755)           # as the linker leaves it
        subprocess.check_call(["/bin/sh", "-c", "umask 022; set -eu\n" + lines],
                              env=dict(os.environ, D=os.path.join(self.dir, "D"), P=os.path.join(self.dir, "P"), S=HERE))
        return os.path.join(self.dir, "P", "apps")

    def test_every_app_that_the_driver_starts_can_start(self):
        probes = self.probes()
        probes.apps = self.built()
        names = [one[:-len(".app")] for one in os.listdir(probes.apps)]
        self.assertEqual(sorted(names), sorted(["Node Probe", "Node Cover"] + ["Node Keys " + one for one in (
            "A", "B", "C", "E", "F", "G", "G updated", "H")]))
        self.assertEqual([], [name for name in names if not os.access(probes.launcher(name), os.X_OK)])


class Root(Base):
    def test_only_the_guest_gives_it(self):
        self.addCleanup(setattr, r, "GUEST", r.GUEST)
        r.GUEST = os.path.join(self.dir, "none")
        self.assertEqual(r.privileged(["/sbin/pfctl", "-si"]), ["/sbin/pfctl", "-si"])
        r.GUEST = "/bin/sh"
        self.assertEqual(r.privileged(["/sbin/pfctl", "-si"]), ["/usr/bin/sudo", "-n", "/sbin/pfctl", "-si"])

    def test_a_test_that_asks_for_it_is_found_whatever_the_driver_makes_of_it(self):
        self.addCleanup(setattr, r, "GUEST", r.GUEST)
        r.GUEST = "/bin/sh"
        for ask in (lambda: r.evidence(r.privileged(["/usr/bin/true"])),
                    lambda: self.probes().try_it("guest", ["session"], 5, lambda: [self.probes().pf()]),
                    lambda: subprocess.call("sudo -n true", shell=True)):
            try:
                self.printed(ask)
            except OSError:
                pass
            with self.assertRaises(AssertionError):
                self.nobody_asked_for_root()
            self.nobody_asked_for_root()


class Growth(Base):
    """N4, with stand-ins for the apps."""

    def ran(self, cases, broken=None, still_running=None):
        test, probes, self.started = self, self.probes(), []
        good = dict((case, bare(t.n4(case))) for case in v.CASES["n4"])

        class App(object):
            zero, pid, alive = 0, 300, lambda self: True

            def __init__(self, probes, case, **options):
                self.case = "without_node" if "without_node" in options else "work_only" if "work_only" in options else "with_node"
                self.name = "Node Probe n4"
                test.started.append(self.case)

            def reports(self, limit, watch=None, grace=None):
                # both of a pair run before either is waited for, and one that hangs leaves the other its time
                test.assertEqual(test.started, cases)
                test.assertIsNotNone(grace)
                watch()
                if still_running:
                    test.at_the_first_watch = sys.stdout.getvalue()
                if self.case == broken:
                    raise r.Crashed("signal 11")
                rss = [[ms, 200 * 1024] for ms in range(0, 1870001, 1000)]
                report = dict((name, value) for name, value in good[self.case].items() if name not in ("pids", "crash_reports"))
                return [dict(report, rss=rss, pages_loaded=report.get("pages_opened", 0))]

            def notes(self, name=None):
                return [(5.0, "heap", "{\"ops\": 7}"), (5.5, "started", ""), (6.0, "jump", "5000 KB of " + self.case)]
        for name, stand_in in (("App", App), ("webkit_children", lambda: set() if not self.started else {301})):
            self.addCleanup(setattr, r, name, getattr(r, name))
            setattr(r, name, stand_in)
        lines = self.printed(lambda: probes.n4(cases))
        return lines, dict((name[1], found[0]) for name, found in v.read_log(lines)[0].items())

    def test_the_reports_fit_and_have_what_the_medians_need(self):
        lines, found = self.ran(["with_node"])
        self.assertEqual(found["with_node"]["status"], "ok")
        self.assertEqual(v.resident(found["with_node"], (2, 10, 20, 30)), ([200 * 1024] * 4, 200 * 1024))
        self.assertLess(len(found["with_node"]["rss"]), 400)

    def test_two_at_a_time(self):
        lines, found = self.ran(["without_node", "work_only"])
        self.assertEqual([found[case]["status"] for case in ("without_node", "work_only")], ["ok", "ok"])
        # WebKit's processes belong to the app that has pages
        self.assertEqual((found["without_node"]["pids"], found["work_only"]["pids"]), ([300, 301], [300]))

    def test_one_that_crashes_does_not_cost_the_other_its_report(self):
        for broken, other in (("without_node", "work_only"), ("work_only", "without_node")):
            lines, found = self.ran(["without_node", "work_only"], broken=broken)
            self.assertEqual((found[broken]["status"], found[other]["status"]), ("crashed", "ok"))
            self.assertIn("pids", found[broken])
            self.assertIn("signal 11", found[broken]["reason"])

    def test_the_record_is_printed_whatever_becomes_of_the_app(self):
        for broken in (None, "work_only"):
            lines, _ = self.ran(["without_node", "work_only"], broken=broken)
            for case in ("without_node", "work_only"):
                self.assertIn("node-probes: n4 %s: 5 heap {\"ops\": 7}" % case, lines)
                self.assertIn("node-probes: n4 %s: 6 jump 5000 KB of %s" % (case, case), lines)
                self.assertEqual(len([line for line in lines if line.startswith("node-probes: n4 %s: 6 jump" % case)]), 1)
            self.assertFalse([line for line in lines if " started " in line])

    def test_a_note_of_several_lines_costs_no_report(self):
        path = os.path.join(self.dir, "notes")
        with open(path, "w") as out:
            out.write("5.000 heap {}\n6.500 failed Error: no\n    at one two three\nnan is no time\n\n7.000 live {}\n8.000 li")
        self.assertEqual(r.read_notes(path), [(5.0, "heap", "{}"), (6.5, "failed", "Error: no at one two three nan is no time "),
                                              (7.0, "live", "{}")])
        self.assertEqual(r.read_notes(path, "live"), (7.0, "{}"))
        with open(path, "w") as out:
            out.write("begins in the middle\n7.000 live {}\n")
        self.assertEqual(r.read_notes(path), [(7.0, "live", "{}")])

    def test_a_note_is_printed_as_it_comes(self):
        """The driver killed in the middle: what both apps had noted by then is in the log."""
        self.addCleanup(setattr, r, "sampled", r.sampled)

        def killed(report):
            raise KeyboardInterrupt
        r.sampled = killed
        out = io.StringIO()
        with contextlib.redirect_stdout(out), self.assertRaises(KeyboardInterrupt):
            self.ran(["without_node", "work_only"], still_running=out)
        self.assertIn("n4 work_only: 6 jump", self.at_the_first_watch)


class Recorded(Base):
    """What a run leaves for whoever has a question later: how long each app took to start, and the system's own log."""

    def test_start_times(self):
        app = self.app("exit 0")
        probes = app.probes
        app.wait(10)
        with open(os.path.join(app.directory, "notes"), "w") as out:
            out.write("%.3f pid 7\n%.3f started \n%.3f case \n" % (app.began + 200, app.began + 700, app.began + 9200))
        app.gone = app.began + 9900
        lines = self.printed(probes.tidy)
        words = "Node Probe hello, for nothing: main 200 ms, Node 700 ms, its case 9200 ms, gone 9900 ms"
        self.assertIn("node-probes: start of " + words, lines)
        self.assertEqual(words, dict(probes.slow)[app.pid])
        lines = self.printed(probes.sums)
        self.assertTrue([line for line in lines if "SUMMARY starts over 3 s: 1 of 1" in line and "its case 9200 ms" in line], lines)

    def test_one_that_never_got_there(self):
        app = self.app("exit 0")
        app.wait(10)
        lines = self.printed(app.probes.tidy)
        self.assertTrue([line for line in lines if "main never, Node never, its case never, gone" in line], lines)
        self.assertEqual(len(app.probes.slow), 1)

    def test_the_systems_log(self):
        probes, asked = self.probes(), []
        del probes.system_log
        self.addCleanup(setattr, r, "GUEST", r.GUEST)
        r.GUEST = "/bin/sh"                     # as if this were the guest
        self.addCleanup(setattr, r, "evidence", r.evidence)
        r.evidence = lambda command, limit=20: asked.append(command) or "\n".join("Dec 25 line %d" % n for n in range(3)) + "\n" + "x" * 999
        lines = self.printed(probes.system_log)
        self.assertEqual(asked, [["/usr/bin/sudo", "-n", "/usr/bin/syslog", "-F", "bsd", "-k", "Time", "ge", "%d" % (probes.began - 5)]])
        self.assertIn("node-probes: system | Dec 25 line 2", lines)
        self.assertLess(max(map(len, lines)), 400)
        # no more than a log can carry, from both ends, and it says so
        r.evidence = lambda command, limit=20: "\n".join("line %d" % n for n in range(9000))
        lines = self.printed(probes.system_log)
        self.assertLess(len(lines), 3010)
        self.assertIn("node-probes: system | line 0", lines)
        self.assertIn("node-probes: system | line 8999", lines)
        self.assertTrue([line for line in lines if "6000 lines left out" in line])

    def test_the_systems_log_comes_after_every_probe_and_before_the_summary(self):
        probes = self.probes()
        self.addCleanup(setattr, r, "evidence", r.evidence)
        r.evidence = lambda command, limit=20: "Dec 25 a line"
        del probes.system_log
        lines = self.printed(probes.sums)
        self.assertLess(lines.index("node-probes: system | Dec 25 a line"), [n for n, one in enumerate(lines) if "SUMMARY" in one][0])

    def test_a_crash_report_is_shown_with_every_thread(self):
        frames = lambda thread: "".join("%d   lib.dylib  0x0 f%d_%d + 1\n" % (n, thread, n) for n in range(60))
        text = ("Process:         Node Probe [7]\nCrashed Thread:  1  DelayedTaskSchedulerWorker\n"
                "Exception Type:  EXC_CRASH (SIGSEGV)\n\n" +
                "".join("Thread %d%s:: name\n%s\n" % (n, " Crashed" if n == 1 else "", frames(n)) for n in range(12)) +
                "Thread 1 crashed with X86 Thread State (64-bit):\n  rax: 0x1\n\nBinary Images:\n" + "0x1 - 0x2 lib\n" * 300)
        shown = r.shortened(text)
        for words in ("Crashed Thread:  1", "Thread 0:: name", "f0_0", "f0_14", "Thread 11:: name", "f11_0", "  rax: 0x1"):
            self.assertIn(words, "\n".join(shown))
        for words in ("f0_15", "0x1 - 0x2 lib"):
            self.assertNotIn(words, "\n".join(shown))
        self.assertLessEqual(len(r.shortened("a line\n" * 5000)), 400)

    def test_what_the_crashing_program_said_first(self):
        probes = self.probes()
        os.makedirs(os.path.join(r.HERE, "bin"))
        with open(os.path.join(r.HERE, "bin", "crasher"), "w") as out:
            out.write("#!/bin/sh\necho 'before the crash: thread 7, the main one'\necho 'crash 1.0'\nkill -KILL $$\n")
        os.chmod(os.path.join(r.HERE, "bin", "crasher"), 0o755)
        lines = self.printed(lambda: probes.n5("addon_no_libnode"))
        self.assertIn("node-probes: n5 addon_no_libnode: before the crash: thread 7, the main one", lines)
        self.assertEqual(v.read_log(lines)[0]["n5", "addon_no_libnode"][0]["signal"], 9)


class Keys(Base):
    """N8, with a Keychain whose items are read by whoever has the maker's identity."""

    def answers(self, unbound="-25293", named="read", broken=(), hung=(), noisy=()):
        probes, self.asked, self.shown, made = self.probes(), [], [], {}
        probes.apps = os.path.join(tempfile.mkdtemp(dir=self.dir), "apps")
        probes.runtime = os.path.join(probes.apps, "recaulk-electron")
        os.makedirs(probes.runtime)
        os.makedirs(os.path.join(probes.apps, "Node Keys A.app", "Contents", "MacOS"))
        with open(os.path.join(probes.runtime, "probe.dylib"), "w") as out:
            out.write("one")
        test, asked = self, self.asked
        self.addCleanup(setattr, r, "RECORDED", r.RECORDED)
        r.RECORDED = {"limit": 0.2, "grace": 0.2}

        class App(object):
            def __init__(self, probes, case, app=None, by=None, act=None, service=None):
                # C's bundle has another Info.plist than the one that A's signature binds; the copy has A's own
                who = {"Node Keys A copied": "Node Keys A", "Node Keys C": None}.get(app, app)
                if app in broken:
                    raise r.Missing("not a timeout: it is broken")
                asked.append((app, by, act, service.split(".")[-1]))
                if act == "make":
                    made[service] = who
                self.answer = ("made" if act == "make" else "-25300" if service not in made else unbound if app == "Node Keys E" else
                               named if made[service] == "Node Keys G" and app in ("Node Keys G updated", "Node Keys H") else
                               "read" if made[service] == who else "-25293")

                self.app = app

            def reports(self, limit, grace=None):
                if self.app in hung:
                    test.assertIsNotNone(grace, "it would use up all the time that the probe has left")
                    r.Child(probes, "sleep", ["/bin/sleep", "60"]).finish(limit, grace=grace)
                return [{"quiet": self.app not in noisy, "answer": self.answer}]

        class Node(object):
            process = type("Process", (), {"returncode": 0})

            def finish(self, seconds):
                pass

            def read(self):
                asked.append(("as Node", None, "read", "A"))
                return '{"quiet": true, "answer": "read"}'
        self.addCleanup(setattr, r, "App", r.App)
        self.addCleanup(setattr, r, "evidence", r.evidence)
        r.App = App
        r.evidence = lambda command, limit=20: self.shown.append(command) or "shown"
        probes.as_node = lambda arguments, **more: Node()
        lines = self.printed(probes.n8)
        self.summary = dict(probes.summary)["n8"]
        self.unanswered = dict(probes.summary).get("NO ANSWER in n8", "")
        self.assertEqual(probes.launcher("Node Keys A copied"), os.path.join(
            probes.apps, "Node Keys A copied.app", "Contents", "MacOS", "Node Keys A"))
        self.assertTrue(os.path.isdir(os.path.dirname(probes.launcher("Node Keys A copied"))))
        return lines, v.read_log(lines)[0]

    def test_every_judged_answer_is_of_the_bound_way(self):
        lines, found = self.answers()
        kind, words = self.verdict(lines, "n8")
        self.assertEqual(kind, "PASS")
        for case in v.CASES["n8"]:
            for name, answer in (("copied_bundle_reads_a", "read"), ("update_reads_a", "-25293"), ("named_reads_own", "read"),
                                 ("named_update_reads", "read"), ("named_claimant_reads", "read"), ("named_a_reads", "-25293")):
                self.assertEqual(found["n8", case][0][name], answer)
                self.assertIn("%s %s" % (name, answer), words)
            report = found["n8", case][0]
            self.assertEqual((report["unbound_reads_own"], report["copied_launcher_reads_a"], report["copied_bundle_reads_a"]),
                             ("-25293", "-25293", "read"))
        # every judged answer comes before the first that is only recorded
        judged = [("Node Keys A", "A"), ("Node Keys B", "A"), ("Node Keys B", "B"), ("as Node", "A")]
        kinds = [(app, owner) in judged for app, _, _, owner in self.asked]
        self.assertEqual(kinds, sorted(kinds, reverse=True))
        self.assertEqual(kinds.count(True), 14)
        self.assertIn("safestorage: H reads G's: read", self.summary)
        self.assertEqual(self.unanswered, "")
        self.assertNotIn("NO ANSWER", words)

    def test_an_unbound_one_that_reads_its_own_is_only_recorded(self):
        lines, found = self.answers(unbound="read")
        self.assertEqual(self.verdict(lines, "n8")[0], "PASS")
        self.assertEqual(found["n8", "addon"][0]["unbound_reads_own"], "read")

    def test_what_is_only_recorded_decides_nothing_and_a_lost_answer_stands_out(self):
        names = {"E": "unbound_reads_own", "F": "update_reads_a", "G": "named_reads_own", "G updated": "named_update_reads",
                 "H": "named_claimant_reads", "C": "copied_launcher_reads_a", "A copied": "copied_bundle_reads_a"}
        for broken, name in names.items():
            lines, found = self.answers(broken=("Node Keys " + broken,))
            self.assertEqual(self.verdict(lines, "n8")[0], "PASS", broken)
            for case in v.CASES["n8"]:
                self.assertEqual(found["n8", case][0][name], "no answer: not a timeout: it is broken")
                self.assertIn("NO ANSWER: %s: %s: no answer: not a timeout: it is broken" % (case, name), self.verdict(lines, "n8")[1])
                self.assertIn("%s %s" % (case, name), self.unanswered)
        self.assertEqual(found["n8", "addon"][0]["named_update_reads"], "read")

    def test_a_recorded_one_that_hangs_costs_only_its_own_answer(self):
        lines, found = self.answers(hung=("Node Keys C",))
        self.assertEqual(self.verdict(lines, "n8")[0], "PASS")
        for case in v.CASES["n8"]:
            report = found["n8", case][0]
            self.assertIn("no answer: it did not end within", report["copied_launcher_reads_a"])
            self.assertEqual((report["copied_bundle_reads_a"], report["named_claimant_reads"]), ("read", "read"))

    def test_a_recorded_one_with_dialogs_on_is_told(self):
        lines, found = self.answers(noisy=("Node Keys F",))
        self.assertEqual(self.verdict(lines, "n8")[0], "PASS")
        self.assertEqual(found["n8", "addon"][0]["update_reads_a"], "-25293, with Keychain interaction on")
        self.assertEqual(self.verdict(self.answers(noisy=("Node Keys B",))[0], "n8")[0], "INCOMPLETE")

    def test_the_updates_programs_have_the_old_names(self):
        probes = self.probes()
        for app, program in (("F", "A"), ("G updated", "G"), ("H", "H"), ("A copied", "A")):
            self.assertEqual(os.path.basename(probes.launcher("Node Keys " + app)), "Node Keys " + program)

    def test_every_signature_is_shown(self):
        self.answers()
        shown = [command[-1].split("/MacOS/")[0].split("/")[-2] for command in self.shown if command[:4] == ["/usr/bin/codesign", "-d", "-r-", "-vvv"]]
        self.assertEqual(shown, ["Node Keys %s.app" % one for one in ("A", "B", "C", "E", "F", "G", "G updated", "H", "A copied")])
        self.assertEqual(len([command for command in self.shown if "-v" in command]), 9)


class Snapshots(Base):
    """What each case gives the host, with a stand-in for node24 that writes down how it is called."""

    def prepared(self, starts=0):
        prefix = os.path.join(self.dir, "prefix")
        for path in ("bin", "share/node"):
            os.makedirs(os.path.join(prefix, path))
        with open(os.path.join(prefix, "share", "node", "embedding.json"), "w") as out:
            json.dump({"release": "24.24.0-mavericks.15", "node_version": "24.24.0"}, out)
        self.calls = os.path.join(self.dir, "calls")
        with open(os.path.join(prefix, "bin", "node"), "w") as out:     # node --snapshot-blob BLOB --build-snapshot|-e WHAT
            out.write("#!/bin/sh\n[ -e \"$2.record\" ] && echo recorded >> %s\nprintf '%%s\\n' \"$3\" >> %s\n"
                      "[ $3 = -e ] && exit %d\nprintf 'abcdefgh%%05000d' 7 > \"$2\"\n" % (self.calls, self.calls, starts))
        os.chmod(os.path.join(prefix, "bin", "node"), 0o755)
        shutil.copy(os.path.join(HERE, os.pardir, os.pardir, "runtime", "node", "record-snapshot.sh"), r.HERE)
        probes = self.probes()
        probes.prefix = prefix
        return probes

    def vouched(self, path):
        """(whether the record beside PATH vouches for its size, and for its bytes; the release it names)"""
        with open(path, "rb") as blob, open(path + ".record") as record:
            data, lines = blob.read(), record.read().splitlines()
        return lines[2] == "size %d" % len(data), lines[3] == "sha256 " + hashlib.sha256(data).hexdigest(), lines[1].split()[1]

    def test_the_good_one_is_recorded_once_node_has_started_from_it(self):
        path = self.prepared().snapshot("snapshot_good")[0]
        self.assertEqual(self.vouched(path), (True, True, "24.24.0-mavericks.15"))
        with open(self.calls) as calls:
            self.assertEqual(calls.read().split(), ["--build-snapshot", "-e"])

    def test_one_that_node_does_not_start_from_is_never_recorded(self):
        probes = self.prepared(starts=3)
        for case in ("snapshot_good", "snapshot_garbage", "snapshot_other_release"):
            self.printed(lambda: self.assertRaises(r.Missing, probes.snapshot, case))
        self.assertEqual([name for name in os.listdir(probes.scratch) if name.endswith(".record")], [])

    def test_garbage_was_good_when_it_was_recorded(self):
        probes = self.prepared()
        path, _, why = probes.snapshot("snapshot_garbage")
        self.assertEqual(self.vouched(path), (True, False, "24.24.0-mavericks.15"))
        with open(path, "rb") as bad, open(probes.good_snapshot(), "rb") as good, open(path + ".record") as record, \
                open(probes.good_snapshot() + ".record") as other:
            self.assertEqual(record.read(), other.read())
            bad, good = bad.read(), good.read()
        self.assertEqual((bad[:4], bad == good), (good[:4], False))
        self.host_says(why)

    def test_another_releases_is_whole(self):
        path, _, why = self.prepared().snapshot("snapshot_other_release")
        self.assertEqual(self.vouched(path), (True, True, "24.24.0-mavericks.159"))
        self.host_says(why)

    def test_the_older_builds_is_tried_as_the_older_build_left_it(self):
        probes = self.prepared()
        self.printed(lambda: self.assertRaises(r.Missing, probes.snapshot, "snapshot_older_build"))
        other = os.path.join(self.state, "other.blob")
        for path in (other, other + ".record"):
            open(path, "w").close()
        path, _, why = probes.snapshot("snapshot_older_build")
        self.assertEqual(path, other)
        self.host_says(why)

    def host_says(self, why):
        with open(os.path.join(HERE, os.pardir, os.pardir, "runtime", "node", "EHNodeSnapshot.c"), encoding="utf-8") as source:
            self.assertEqual(source.read().count(why), 1)

    def test_a_refusal_for_another_reason_shows_nothing(self):
        probes = self.probes()
        path = os.path.join(self.dir, "program")
        probes.launcher = lambda app="Node Probe": path
        probes.snapshot = lambda case: ("/nonexistent", "for a test", "SHA-256 is not the recorded one")
        for said, used, status in (("its SHA-256 is not the recorded one", "false", "ok"), ("it has no record beside it", "false", "timeout"),
                                   ("", "true", "ok")):
            with open(path, "w") as out:
                out.write("#!/bin/sh\nwhile [ $# -gt 0 ]; do case $1 in --report) R=$2 ;; esac; shift 2; done\n"
                          "echo '%s' >&2; echo '[{\"snapshot_used\": %s}]' > $R\n" % (said, used))
            os.chmod(path, 0o755)
            lines = self.printed(lambda: probes.first("snapshot_garbage"))
            self.assertEqual(v.read_log(lines)[0]["first", "snapshot_garbage"][0]["status"], status, said)


class Texts(unittest.TestCase):
    """What programs of 10.9.5 wrote, 2026-12-25."""

    def test_crash_report(self):
        text = ("Process:         Node Probe [79833]\nPath:            /tmp/x\n\n"
                "Exception Type:  EXC_BAD_ACCESS (SIGSEGV)\nException Codes: KERN_INVALID_ADDRESS at 0x0000000000000010\n")
        self.assertEqual(r.crash_of(text), ({"name": "Node Probe", "pid": 79833}, 11))
        self.assertIsNone(r.crash_of("Proc"))

    def test_sandbox_log(self):
        log = ("Dec 25 20:17:22 host sandboxd[161] ([17115]) <Notice>: ask(17115) deny mach-lookup com.apple.windowserver.active\n")
        self.assertEqual(r.denials_of(log, 17115), ["mach-lookup com.apple.windowserver.active"])
        self.assertEqual(r.denials_of(log, 1711), [])

    def test_lsappinfo(self):
        listing = '    pid = 86 type="UIElement" flavor=3 Version="9.0"\n'
        self.assertEqual((r.lists(listing, 86), r.lists(listing, 8)), (True, False))

    def test_images(self):
        self.assertEqual(r.images_of("dyld: loaded: /usr/lib/libSystem.B.dylib\nwarning\ndyld: loaded: /a b/libnode.137.dylib\n"),
                         ["/usr/lib/libSystem.B.dylib", "/a b/libnode.137.dylib"])


class Plan(Base):
    def test_every_case_is_run_once_and_in_an_order_that_verify_takes(self):
        """With every probe's work replaced by a good report."""
        good = dict(((report["probe"], report["case"]), report) for report in t.GOOD)
        lines = []
        for half in ("nobody", "session"):
            probes = self.probes(half)
            probes.beside_first = lambda: None
            probes.begin_guest = lambda: None

            def try_it(probe, cases, limit, work, probes=probes):
                names = cases[0] if isinstance(cases, tuple) else cases
                more = {"attempt": cases[1]} if isinstance(cases, tuple) else {}
                return [probes.printed(probe, case, dict(bare(good[probe, case]), **more)) for case in names]
            probes.try_it = try_it
            lines += self.printed(lambda: probes.run([]))
        self.assertEqual([one for one in v.judge(lines) if one[1] != "PASS"], [])

    def test_the_limits_fit_the_budget(self):
        spent = {}
        for half in ("nobody", "session"):
            probes = self.probes(half)
            probes.beside_first = lambda: None
            probes.begin_guest = lambda: None
            probes.budget = 0
            limits = []
            probes.try_it = lambda probe, cases, limit, work: limits.append(limit) or [{"status": "timeout"}]
            self.printed(lambda: probes.run([]))
            spent[half] = sum(limits)
        # what guest-node.sh may leave of the 600 s it gets before the login, after it has installed everything
        self.assertLess(spent["nobody"], 300)
        self.assertLess(r.BUDGET["nobody"], 600)
        self.assertLess(r.BUDGET["session"], 5700)
        # N4's two runs, each at its limit, leave the rest of the session what it took in run A2, 1150 s, and N2's new case
        self.assertGreater(r.BUDGET["session"], 2 * (r.N4_LONGEST + r.N4_MORE) + 1150 + 208)

    def test_n5_waits_as_long_as_there_is_time(self):
        for left, wants in ((5000, 420), (900, 210), (100, 90)):
            probes, limits = self.probes(), []
            probes.budget = time.time() + left
            probes.try_it = lambda probe, cases, limit, work: limits.append(limit)
            probes.n5("addon_no_libnode")
            self.assertLessEqual(abs(limits[0] - r.N5_MORE - wants), 1)

    def test_a_marker_from_the_environment_allows_nothing_that_harms(self):
        probes, ran = self.probes(), []
        probes.disposable = False
        probes.beside_first = lambda: ran.append("beside")
        probes.begin_guest = lambda: None
        probes.try_it = lambda probe, cases, limit, work: ran.append(probe) or [{"status": "timeout"}]
        self.printed(lambda: probes.run([]))
        self.assertEqual(sorted(set(ran)), ["jitter", "n1", "n1b", "n4", "n6", "n7"])

    def test_a_kept_machine_is_left_alone(self):
        os.environ.pop("RECAULK_ELECTRON_PROBES", None)
        lines = self.printed(lambda: r.main(["session", os.path.join(self.dir, "none")]))
        self.assertEqual(len(lines), 1)
        self.assertFalse(os.path.exists(os.path.join(self.dir, "none")))


class GuestNode(unittest.TestCase):
    """guest-node.sh, with a PATH of stand-ins alone: no sudo, installer, pfctl or keychain of this machine's is in reach."""

    def setUp(self):
        self.dir = os.path.realpath(tempfile.mkdtemp(prefix="guest-node."))
        self.addCleanup(shutil.rmtree, self.dir)
        self.bin, self.called = os.path.join(self.dir, "bin"), os.path.join(self.dir, "called")
        here, inputs = os.path.join(self.dir, "work", "probes", "node"), os.path.join(self.dir, "electron-probe-inputs")
        baseline = os.path.join(self.dir, "work", "probes", "baseline")
        for path in (self.bin, here, baseline, os.path.join(inputs, "node")):
            os.makedirs(path)
        for name in ("sh", "date", "cat", "sed", "mkdir", "rm", "ls", "dirname", "env"):
            os.symlink(shutil.which(name), os.path.join(self.bin, name))
        for name, says in (("sudo", "[ $2:$3 != pfctl:-E ] || echo 'Token : 42'"), ("defaults", ""), ("python", 'case $1 in */bound.py) exec "%s" "$@" ;; esac; echo "$NODE_PROBES_BUDGET"' % sys.executable),
                           ("security", 'echo "    \\"$DEFAULT_KEYCHAIN\\""')):
            with open(os.path.join(self.bin, name), "w") as out:
                out.write('#!/bin/sh\necho "%s $*" >> "%s"\n%s\n' % (name, self.called, says))
                out.write('[ %s != python ] || echo "keychain ${NODE_PROBES_KEYCHAIN:-none}"\n' % name)
            os.chmod(os.path.join(self.bin, name), 0o755)
        shutil.copy(os.path.join(HERE, "guest-node.sh"), here)
        shutil.copy(os.path.join(HERE, os.pardir, "baseline", "bound.py"), baseline)
        with open(os.path.join(here, "node24-version"), "w") as out:
            out.write("1.2.3-mavericks.4\n")
        # the directory the build is unpacked in is beside the inputs
        for name in ("ca-certs-1", "openssl35-1", "node/openssl35-2", "node/libcxx22-1", "node/nodejs-1.2.3-mavericks.4"):
            open(os.path.join(inputs, name + ".pkg"), "w").close()
        self.script = os.path.join(here, "guest-node.sh")
        # a node24 that makes a snapshot, starts from any with status $STARTS, and has one from its postinstall
        self.node = os.path.join(self.dir, "node24")
        for path in ("bin", "lib/node"):
            os.makedirs(os.path.join(self.node, path))
        with open(os.path.join(self.node, "lib", "node", "startup.blob"), "w") as out:
            out.write("blob")
        with open(os.path.join(self.node, "bin", "node"), "w") as out:
            out.write('#!/bin/sh\ncase "$3" in --build-snapshot) echo blob > "$2" ;; -e) echo "started $2" >> "%s"; exit "$STARTS" ;; esac\n'
                      % self.called)
        os.chmod(os.path.join(self.node, "bin", "node"), 0o755)
        with open(os.path.join(here, "record-snapshot.sh"), "w") as out:
            out.write('echo "record $*" >> "%s"\necho "$2" > "$1.record"\n' % self.called)

    def run_half(self, *arguments, **more):
        env = {"PATH": self.bin, "HOME": self.dir, "PYTHON": os.path.join(self.bin, "python"), "RECAULK_ELECTRON_PROBES": "true",
               "GUEST_MARKER": os.path.join(self.bin, "sh"), "NODE_PROBES_STATE": os.path.join(self.dir, "state"),
               "DEFAULT_KEYCHAIN": "/x/electron-probes.keychain", "NODE_PROBES_NODE": self.node, "STARTS": "0"}
        env.update(more)
        ran = subprocess.run([os.path.join(self.bin, "sh"), self.script] + list(arguments), env=env, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT)
        self.assertEqual(ran.returncode, 0, ran.stdout)
        calls = []
        if os.path.exists(self.called):
            with open(self.called) as lines:
                calls = lines.read().splitlines()
            os.remove(self.called)
        return ran.stdout.decode(), calls

    def test_before_login(self):
        said, calls = self.run_half("before-login")
        installed = [os.path.basename(one.split()[4]) for one in calls if " installer " in one]
        self.assertEqual(installed, ["ca-certs-1.pkg", "libcxx22-1.pkg", "openssl35-1.pkg", "openssl35-2.pkg",
                                     "nodejs-1.2.3-mavericks.4.pkg"])
        pf = [one.split("pfctl ")[1].replace(self.dir, "") for one in calls if "pfctl" in one]
        self.assertEqual(pf, ["-f " + os.path.dirname(self.script).replace(self.dir, "") + "/../guest.pf", "-F states", "-E",
                              "-f /etc/pf.conf", "-X 42"])
        driver = [one for one in calls if one.startswith("python") and "/bound.py" not in one]
        self.assertTrue(driver[0].endswith("run_node_probes.py before-login %s/state" % self.dir))
        self.assertLess(calls.index(driver[0]), len(calls) - 2)
        budget = [int(line) for line in said.splitlines() if line.isdigit()]
        self.assertTrue(540 <= budget[0] <= 560, said)

    def test_session(self):
        said, calls = self.run_half("session")
        self.assertEqual([one.split()[0] for one in calls], ["defaults", "sudo", "sudo", "python", "started", "sudo", "security", "python"])
        blob = os.path.join(self.node, "lib", "node", "startup.blob")
        self.assertIn("/bound.py 60 %s/bin/node --snapshot-blob %s " % (self.node, blob), calls[3])
        self.assertEqual(calls[4], "started " + blob)
        self.assertTrue(calls[5].endswith("/record-snapshot.sh %s 1.2.3-mavericks.4" % blob), calls[5])
        self.assertIn("nodejs-1.2.3-mavericks.4.pkg", calls[2])
        self.assertIn("keychain /x/electron-probes.keychain", said)
        self.assertIn("keychain none", self.run_half("session", DEFAULT_KEYCHAIN="/x/login.keychain")[0])

    def test_a_snapshot_that_node_does_not_start_from_is_not_recorded(self):
        open(os.path.join(self.dir, "electron-probe-inputs", "nodejs-1.2.3-mavericks.1.pkg"), "w").close()
        for half in ("before-login", "session"):
            said, calls = self.run_half(half, STARTS="3")
            self.assertEqual([one for one in calls if "record-snapshot" in one or one.startswith("record")], [])
            self.assertIn("so every start is slower", said)
        self.assertEqual(os.listdir(os.path.join(self.dir, "state")), [])

    def test_the_older_builds_snapshot_is_recorded_for_the_older_build(self):
        open(os.path.join(self.dir, "electron-probe-inputs", "nodejs-1.2.3-mavericks.1.pkg"), "w").close()
        said, calls = self.run_half("before-login")
        blob = os.path.join(self.dir, "state", "other.blob")
        self.assertEqual([one for one in calls if blob in one and "/bound.py" not in one], ["started " + blob, "record %s 1.2.3-mavericks.1" % blob])
        self.assertTrue(os.path.exists(blob + ".record"), said)

    def test_nothing_changes_elsewhere(self):
        for arguments, more in ((["session"], {"GUEST_MARKER": "/nonexistent"}), (["session"], {"RECAULK_ELECTRON_PROBES": ""}),
                                (["nobody"], {}), ([], {}), (["session", "x"], {})):
            said, calls = self.run_half(*arguments, **more)
            self.assertEqual((calls, os.path.exists(os.path.join(self.dir, "state"))), ([], False), said)


if __name__ == "__main__":
    unittest.main()
