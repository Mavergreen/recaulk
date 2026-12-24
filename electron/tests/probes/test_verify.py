# platform: host-agnostic
# spec: verify.py -- a probe that did not run, or a negative with no positive control, never passes
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

VERIFY = os.path.join(os.path.dirname(os.path.abspath(__file__)), "verify.py")

TOY_RULES = """
RULES = {
    "selftest": [("alive", lambda v: v is True, False)],
    "session": [("unreachable", lambda v: v is False, True)],
}
"""


def report(mode, checks, status="ok", reason=None):
    r = {"mode": mode, "status": status, "checks": checks}
    if reason is not None:
        r["reason"] = reason
    return r


ALIVE = report("selftest", {"alive": {"value": True}})
REFUSED = report("session", {"unreachable": {"value": False, "control": True}})


class VerifyTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-verify.")

    def tearDown(self):
        shutil.rmtree(self.dir)

    def write(self, name, text):
        path = os.path.join(self.dir, name)
        with open(path, "w") as f:
            f.write(text)
        return path

    def verify(self, reports, toy=True):
        # as `gh run view --log` prints a job: a prefix before each line, and other lines around them
        log = "job\tstep\t2026-12-24T00:00:00Z noise\n" + "".join(
            "job\tstep\t2026-12-24T00:00:00Z ELECTRON-PROBE %s\n" % json.dumps(r) for r in reports)
        cmd = [sys.executable, "-B", VERIFY, self.write("log", log)]
        if toy:
            cmd += ["--rules", self.write("rules.py", TOY_RULES)]
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
        out, err = p.communicate()
        self.assertEqual(err, "")
        return p.returncode, out.splitlines()

    def assert_verdict(self, reports, line, final):
        code, out = self.verify(reports)
        self.assertIn(line, out)
        self.assertEqual(out[-1], "stage0: " + final)
        self.assertEqual(code, 1)

    def test_missing_mode_is_incomplete(self):
        self.assert_verdict([ALIVE], "session: INCOMPLETE no report", "INCOMPLETE")

    def test_timeout_is_incomplete(self):
        self.assert_verdict([ALIVE, {"mode": "session", "status": "incomplete", "reason": "timeout"}],
                            "session: INCOMPLETE timeout", "INCOMPLETE")

    def test_crash_is_incomplete(self):
        self.assert_verdict([ALIVE, {"mode": "session", "status": "incomplete", "reason": "crashed: SEGV"}],
                            "session: INCOMPLETE crashed: SEGV", "INCOMPLETE")

    def test_negative_without_control_is_incomplete(self):
        self.assert_verdict([ALIVE, report("session", {"unreachable": {"value": False}})],
                            "session: INCOMPLETE unreachable: no positive control", "INCOMPLETE")
        self.assert_verdict([ALIVE, report("session", {"unreachable": {"value": False, "control": False}})],
                            "session: INCOMPLETE unreachable: positive control did not hold", "INCOMPLETE")

    def test_unknown_mode_fails(self):
        self.assert_verdict([ALIVE, REFUSED, report("surprise", {})], "surprise: FAIL unknown mode", "FAIL")

    def test_unknown_check_fails(self):
        self.assert_verdict([report("selftest", {"alive": {"value": True}, "extra": {"value": 1}}), REFUSED],
                            "selftest: FAIL extra: unknown check", "FAIL")

    def test_false_value_fails(self):
        self.assert_verdict([report("selftest", {"alive": {"value": False}}), REFUSED],
                            "selftest: FAIL alive: value false", "FAIL")

    def test_all_pass(self):
        code, out = self.verify([ALIVE, {"mode": "server", "hits": []}], toy=False)
        self.assertEqual(out, ["selftest: PASS", "stage0: PASS"])
        self.assertEqual(code, 0)


if __name__ == "__main__":
    unittest.main()
