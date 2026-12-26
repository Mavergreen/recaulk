# platform: host-agnostic -- a script stands in for the programs, which open windows; GUEST_PYTHON also runs the driver as the guest does
# spec: electron/tests/stage2/run_facts.py -- every run planned is reported, however it ends; its time adds up; and nothing starts
#       outside the disposable guest
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, os.pardir, "probes")]
import rows  # noqa: E402
import run_facts  # noqa: E402
import selection  # noqa: E402

PYTHON = os.environ.get("GUEST_PYTHON", sys.executable)
# does what $STAND_IN says of its run: RUN=HOW, split by spaces; any other run is a good one
FACTS = r"""#!/usr/bin/env python
import json, os, signal, sys, time
given = dict(zip(sys.argv[1::2], sys.argv[2::2]))
run = given["--run"]
with open(os.environ["STARTED"], "a") as started:
    started.write("%s %s %s\n" % (run, sys.argv[0].split("/")[-4], json.dumps(given, sort_keys=True)))
how = dict(one.split("=") for one in os.environ.get("STAND_IN", "").split()).get(run, "good")
out = open(given["--out"], "wb")
def line(one):
    out.write(json.dumps(one).encode("ascii") + b"\n")
    out.flush()
line({"webkit": {"path": "W"}, "user": "freshprobe"})
line({"check": "first", "value": 1})
if how == "crash":
    os.kill(os.getpid(), signal.SIGKILL)  # a signal that the system writes no crash report for: this runs on machines someone uses
if how in ("hang", "held"):
    if how == "held":
        with open(os.path.join(os.environ["FACTS_CRASHES"], "facts.crash"), "w") as crash:
            crash.write("Process:         facts [%d]\nException Type:  EXC_CRASH (SIGABRT)\n" % os.getpid())
    if os.fork() == 0:
        with open(os.environ["STARTED"] + ".child", "w") as child:
            child.write(str(os.getpid()))
    time.sleep(60)
if how == "renderer":
    with open(os.path.join(os.environ["FACTS_CRASHES"], "WebContent.crash"), "w") as crash:
        crash.write("Process:         com.apple.WebKit.WebContent [4]\nException Type:  EXC_BAD_ACCESS (SIGSEGV)\n")
if how == "cut":
    out.write(b'{"check": "second", "val')
    sys.exit(0)
if how == "curly":
    os.write(2, b"it isn\xe2\x80\x99t\n")
    line({"status": "incomplete", "reason": u"isn\u2019t"})
    sys.exit(0)
line({"check": "second", "value": [2]})
line({"status": "ok", "reason": None})
sys.exit(4 if how == "status" else 0)
"""


class Case(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-run-facts.")
        self.addCleanup(shutil.rmtree, self.dir)
        for app in ("a", "b"):
            self.write(os.path.join("apps", "facts-%s.app" % app, "Contents", "MacOS", "facts"), FACTS.replace("/usr/bin/env python", PYTHON))
        self.write("marker", "#!/bin/sh\n")
        os.mkdir(os.path.join(self.dir, "crashes"))
        os.mkdir(os.path.join(self.dir, "tmp"))
        self.started = os.path.join(self.dir, "started")
        self.env = dict(os.environ, RECAULK_ELECTRON_PROBES="true", GUEST_MARKER=os.path.join(self.dir, "marker"), STARTED=self.started,
                        FACTS_APPS=os.path.join(self.dir, "apps"), FACTS_CRASHES=os.path.join(self.dir, "crashes"), FACTS_NODE="/absent",
                        FACTS_LIMITS="4", FACTS_TMP=os.path.join(self.dir, "tmp"))

    def write(self, name, text):
        path = os.path.join(self.dir, name)
        if not os.path.isdir(os.path.dirname(path)):
            os.makedirs(os.path.dirname(path))
        with open(path, "w") as out:
            out.write(text)
        os.chmod(path, 0o755)

    def drive(self, *runs, **env):
        p = subprocess.Popen([PYTHON, "-B", os.path.join(HERE, "run_facts.py")] + list(runs), env=dict(self.env, **env),
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        out = p.communicate()[0].decode("ascii")
        self.assertEqual(p.returncode, 0, out)
        self.assertEqual(os.listdir(os.path.join(self.dir, "tmp")), [])
        found = rows.joined(out.splitlines())
        for name, one in found.items():
            self.assertEqual(len(one), 1, name)
        return dict((name, one[0]) for name, one in found.items()), out

    def ran(self):
        if not os.path.exists(self.started):
            return []
        with open(self.started) as started:
            return [line.split()[0] for line in started]


class TimeTest(unittest.TestCase):
    def test_every_run_at_its_limit_fits_in_the_lane(self):
        self.assertLessEqual(run_facts.whole(rows.RUNS), 1800)
        self.assertEqual(run_facts.LANE, 1800)
        self.assertEqual(selection.STAGE2, run_facts.LANE)
        self.assertGreaterEqual(run_facts.whole(rows.RUNS), sum(limit for _, _, limit in rows.RUNS) + len(rows.RUNS) * run_facts.OVERRUN)

    def test_the_waits_after_a_run_are_what_is_counted_for_them(self):
        with open(os.path.join(HERE, "run_facts.py")) as source:
            text = source.read()
        self.assertEqual(sum(int(n) for n in re.findall(r"^(?:CRASH_WAIT|GONE_WAIT) = (\d+)", text, re.M)) + run_facts.SLACK, run_facts.AFTER)


class DriveTest(Case):
    def test_every_run_planned_reports_in_order_in_its_bundle(self):
        found, out = self.drive()
        self.assertEqual(self.ran(), [name for name, _, _ in rows.RUNS])
        self.assertEqual(list(rows.joined(out.splitlines())), self.ran())
        self.assertEqual(rows.listed_gaps(out.splitlines()), rows.GAPS)
        self.assertEqual(sorted(rows.GAPS), ["F15", "F6"])
        for name, app, _ in rows.RUNS:
            self.assertEqual((found[name]["status"], found[name]["checks"], found[name]["user"], found[name]["webkit"]),
                             ("ok", {"first": 1, "second": [2]}, "freshprobe", {"path": "W"}))
        with open(self.started) as started:
            for line, (name, app, _) in zip(started, rows.RUNS):
                self.assertEqual(line.split()[1], "facts-%s.app" % app)
                given = json.loads(line.split(" ", 2)[2])
                self.assertEqual(sorted(given), ["--a", "--b", "--helper", "--out", "--run", "--seconds", "--state"])
                self.assertTrue(given["--a"].startswith("http://127.0.0.1:") and given["--a"] != given["--b"], given)

    def test_what_goes_wrong_in_one_run_is_told_and_stops_no_other(self):
        began = time.time()
        found, out = self.drive("f1", "f3", "f4", "f5", "f7", "f8", "f9", "p6",
                                STAND_IN="f1=crash f3=hang f4=held f5=cut f7=curly f8=status f9=renderer")
        first = {"first": 1}
        for name, reason, checks in (
                ("f1", "crashed: signal 9", first), ("f3", "timeout: it passed its limit of 4 s", first), ("f4", "crashed: SIGABRT, by its crash report", first),
                ("f5", "no status: its report was cut short", first), ("f7", u"isn\u2019t", first), ("f8", "exit 4", {"first": 1, "second": [2]}),
                ("f9", "crashed: com.apple.WebKit.WebContent", {"first": 1, "second": [2]})):
            self.assertEqual((found[name]["status"], found[name]["reason"], found[name]["checks"]), ("incomplete", reason, checks), name)
        self.assertEqual(found["p6"]["status"], "ok")
        self.assertIn("it isn\\u2019t", out)
        self.assertIn("| Exception Type:  EXC_CRASH (SIGABRT)", out)
        with open(self.started + ".child") as child:
            pid = int(child.read())
        time.sleep(0.2)
        self.assertRaises(OSError, os.kill, pid, 0)
        self.assertLess(time.time() - began, 40)

    def test_a_run_that_does_not_fit_is_reported_not_started(self):
        found, _ = self.drive("f1", "f3", FACTS_BUDGET="3")
        self.assertEqual(self.ran(), [])
        self.assertEqual([found[name]["status"] for name in ("f1", "f3")], ["incomplete"] * 2)
        self.assertTrue(found["f1"]["reason"].startswith("not run: "))

    def test_a_program_that_is_not_there(self):
        found, _ = self.drive("f1", FACTS_APPS="/absent")
        self.assertEqual(found["f1"]["status"], "incomplete")
        self.assertIn("could not start", found["f1"]["reason"])

    def test_a_server_that_does_not_start_leaves_every_run_reported(self):
        found, _ = self.drive("f1", "p6", FACTS_SERVER="/absent.py")
        self.assertEqual([(one["status"], one["reason"]) for one in found.values()], [("incomplete", "the server did not start")] * 2)
        self.assertEqual(self.ran(), [])

    def test_nothing_starts_outside_a_guest_that_was_asked(self):
        for env in ({"GUEST_MARKER": "/absent"}, {"RECAULK_ELECTRON_PROBES": "false"}):
            found, out = self.drive(**env)
            self.assertEqual((found, self.ran()), ({}, []))
            self.assertIn("nothing ran", out)

    def test_a_name_it_does_not_know_runs_nothing(self):
        found, out = self.drive("f1", "f99")
        self.assertEqual((found, self.ran()), ({}, []))
        self.assertIn("no such run: f99", out)

    def test_a_helper_that_hangs_is_given_up(self):
        began = time.time()
        self.assertEqual(run_facts.output(["/bin/sh", "-c", "echo a; sleep 30"], 1), "")
        self.assertLess(time.time() - began, 5)
        self.assertEqual(run_facts.output(["/bin/echo", "a"]), "a\n")
        self.assertEqual(run_facts.output(["/absent"]), "")


if __name__ == "__main__":
    unittest.main()
