#!/usr/bin/env python3
# platform: macOS-only -- runs x86_64 programs with a library inserted; python 2.7, all the 10.9 guest has, or 3
# spec: electron/tests/trace/trace.m -- runs trace-hooks, whose traffic is known, with libelectron-trace.dylib inserted
#       and compares what was traced; build/build-electron-probes.sh puts all of them in one directory
"""usage: trace_hooks.py DIR

DIR holds trace-hooks, trace-hooks-bare and libelectron-trace.dylib. Exits 0 only when every test passes. The crash test
leaves the system one crash report, which it finds by its PID and removes."""
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

GUEST = "/usr/local/sbin/guest-macosx-shutdown"     # only mavericks-vm's disposable guest has it
REPORTS = os.path.expanduser("~/Library/Logs/DiagnosticReports")
WANTED = [
    ("in", "send", 1, u"a \"quoted\" \\ caf\u00e9\n"),
    ("in", "log", 2, u"logged"),
    ("in", "preloadFailed", 1, u"no preload"),
    ("in", "sendSync", 1, u"ask"), ("out", "reply", 1, u"re: ask"),
    ("in", "sendSync", 1, u"nil"), ("out", "reply", 1, None),
    ("out", "script", 1, u"1 + 1"),
    # the bridge is freed inside this call, and its reply is still its own
    ("in", "sendSync", 2, u"free me"), ("out", "reply", 2, u"re: free me"),
    ("in", "send", 1, None), ("in", "send", 1, None)]


def read(*path):
    with open(os.path.join(*path), "rb") as opened:
        return opened.read()


def forget_report(pid):
    """Removes the crash report of PID, and no other; there is none where the system writes none."""
    mark = ("[%d]" % pid).encode()
    end = time.time() + 15
    while time.time() < end:
        for name in os.listdir(REPORTS) if os.path.isdir(REPORTS) else []:
            path = os.path.join(REPORTS, name)
            if name.startswith("trace-hooks_") and mark in read(path).split(b"\n")[0]:
                os.remove(path)
                return
        time.sleep(0.5)
    sys.stderr.write("trace_hooks: the system wrote no crash report for PID %d\n" % pid)


class TraceHooks(unittest.TestCase):
    built = None

    def setUp(self):
        self.top = tempfile.mkdtemp(prefix="trace-hooks.")
        self.trace, self.work = os.path.join(self.top, "trace"), os.path.join(self.top, "work")
        os.mkdir(self.trace)
        os.mkdir(self.work)

    def tearDown(self):
        shutil.rmtree(self.top)

    def host(self, program, mode, status, traced=True):
        # platform: malloc fills what is freed with 0x55 then, so that using a freed bridge crashes
        env = dict(os.environ, MallocScribble="1", DYLD_INSERT_LIBRARIES=os.path.join(self.built, "libelectron-trace.dylib"))
        env.pop("RECAULK_TRACE_DIR", None)
        if traced:
            env["RECAULK_TRACE_DIR"] = self.trace
        child = subprocess.Popen([os.path.join(self.built, program), mode, self.work], env=env, stderr=subprocess.PIPE)
        err = child.communicate()[1]
        if child.returncode < 0:
            forget_report(child.pid)
        self.assertEqual(child.returncode, status, err)
        self.assertNotIn(b"electron-trace", err)

    def assert_traced(self):
        for stream, seen in (("fd3.out", "peer.read"), ("fd3.in", "peer.wrote")):
            self.assertTrue(read(self.trace, stream) == read(self.work, seen),
                            "%s is not the bytes the peer saw" % stream)
        lines = read(self.trace, "bridge.jsonl").decode("ascii").splitlines()
        records = [json.loads(line) for line in lines]
        self.assertEqual([record["seq"] for record in records], list(range(1, len(WANTED) + 1)))
        self.assertEqual([(r["dir"], r["kind"], r["view"], r["text"]) for r in records], WANTED)
        self.assertIn("Number", records[-2]["class"])
        self.assertEqual([number for number, r in enumerate(records) if "class" in r], [len(WANTED) - 2])

    def test_everything_said_is_traced(self):
        self.host("trace-hooks", "talk", 0)
        self.assert_traced()
        self.assertEqual(sorted(os.listdir(self.trace)), ["bridge.jsonl", "fd3.in", "fd3.out"])

    def test_a_crash_is_named_and_keeps_its_status(self):
        if not os.path.exists(GUEST):       # spec: tests/no-crash-reports.sh
            sys.stderr.write("trace_hooks: SKIP the crash: it leaves a crash report, so it runs only in the disposable guest\n")
            return
        self.host("trace-hooks", "crash", -signal.SIGSEGV)
        self.assert_traced()
        lines = read(self.trace, "crash.txt").decode("utf-8").splitlines()
        self.assertTrue(lines[0].startswith("signal %d " % signal.SIGSEGV) and "the main thread" in lines[0], lines)
        self.assertIn(" crashHere ", lines[1])
        self.assertIn(" main ", lines[2])

    def test_a_program_without_the_bridge_is_not_traced(self):
        self.host("trace-hooks-bare", "talk", 0)
        self.assertEqual(os.listdir(self.trace), [])

    def test_without_the_variable_nothing_is_traced(self):
        self.host("trace-hooks", "talk", 0, traced=False)
        self.assertEqual(os.listdir(self.trace), [])


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    TraceHooks.built = os.path.abspath(sys.argv.pop())
    unittest.main()
