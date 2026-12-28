# platform: host-agnostic -- python3 and node; stubs stand for every command that would touch a system
# spec: electron/tests/baseline/guest-baseline.sh -- five runs, each on a fresh keychain and judged by
#       check-suite.sh; a run that hangs or reports short is incomplete; nothing changes outside a disposable guest
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
BASELINE = os.path.join(ROOT, "electron", "tests", "baseline")
EXPECTED = os.path.join(ROOT, "tests", "electron", "expected")
RUN_SH = os.path.join(ROOT, "electron", "upstream", "tests", "run.sh")

STUBS = {
    "sudo": '[ "$1" != -n ] || shift\nexec "$@"',
    "installer": 'exit ${INSTALLER_STATUS:-0}',
    "security": '''case "$*" in
  default-keychain) [ -z "${DEFAULT_KEYCHAIN_STATUS:-}" ] || exit "$DEFAULT_KEYCHAIN_STATUS"
                    [ -n "${NO_DEFAULT_KEYCHAIN:-}" ] || echo '    "/tmp/probes.keychain"' ;;
  create-keychain*) [ -z "${HANG_CREATE_KEYCHAIN:-}" ] || exec sleep 60
                    exit ${CREATE_KEYCHAIN_STATUS:-0} ;;
  unlock-keychain*) exit ${UNLOCK_KEYCHAIN_STATUS:-0} ;;
esac''',
    "launchctl": 'echo "PID\tStatus\tLabel"; echo "-\t0\tcom.apple.Finder"; echo "-\t0\torg.mavergreen.updater.example"',
    "defaults": "",
    "getconf": 'echo "$DARWIN/$1/"',
    "guest-macosx-aqua": 'exec "$@"',
    "PlistBuddy": "echo 9625.2.8.11.9.3",
}


def read(path):
    with open(path) as f:
        return f.read()


def suite_report():
    """The report main.js prints when every check passes but the first, whose detail has two lines."""
    groups = [row.split("\t") for row in read(os.path.join(EXPECTED, "suites.txt")).splitlines()]
    groups.append(["teardown", "teardown"])
    rows = [row.split("\t") for row in read(os.path.join(EXPECTED, "checks.tsv")).splitlines()[1:]]
    out, failures, total = ["", "=" * 21 + " API TEST SUITE " + "=" * 21], [], 0
    for suite, name in groups:
        labels = [row[1] for row in rows if row[0] == suite and row[3] == "always"]
        failed = 0 if failures else 1
        out += ["", "-- %s  (%d/%d)" % (name, len(labels) - failed, len(labels))]
        for i, label in enumerate(labels):
            if failed and i == 0:
                out.append("   FAIL  %s  [first [line]\n    at second]" % label)
                failures.append("   %s / %s: first [line]\n    at second" % (name, label))
            else:
                out.append("   PASS  %s%s" % (label, "  [d]" if i % 2 else ""))
        total += len(labels)
    out += ["", "=" * 58, "1 FAILED:"] + failures
    out += ["%d/%d checks passed" % (total - 1, total), "=" * 58, ""]
    return "\n".join(out)


class Fixture(unittest.TestCase):
    """A fake guest: guest-baseline.sh beside fake suites, with a stub for each command that would touch a system."""

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-guest-baseline.")
        self.log = os.path.join(self.dir, "log")
        here = self.here = os.path.join(self.dir, "baseline")
        os.makedirs(os.path.join(here, "check"))
        os.makedirs(os.path.join(here, "upstream", "runtime", "js"))
        os.makedirs(os.path.join(here, "upstream", "tests", "app"))
        for name in ("guest-baseline.sh", "assemble.sh", "bound.py"):
            shutil.copy(os.path.join(BASELINE, name), here)
        shutil.copy(os.path.join(ROOT, "tests", "electron", "check-suite.sh"), os.path.join(here, "check"))
        shutil.copytree(EXPECTED, os.path.join(here, "check", "expected"))
        self.write(os.path.join(here, "check", "suite-inventory.sh"),
                   '#!/bin/sh\nexec cat "$(dirname "$0")/expected/suites.txt"\n')
        self.write(os.path.join(self.dir, "report"), suite_report())
        self.write(os.path.join(here, "electron-webkit-host"),
                   '#!/bin/sh\necho "host $0 TMPDIR=$TMPDIR suites=${API_TEST_SUITES-unset}" >> "%s"\n'
                   'cat "%s"\nexit 1\n' % (self.log, os.path.join(self.dir, "report")))
        self.write(os.path.join(here, "trace_hooks.py"),
                   'import os, sys, time\nopen(os.environ["LOG"], "a").write("trace_hooks %s\\n" % sys.argv[1])\n'
                   'time.sleep(float(os.environ.get("HOOKS_SLEEP", 0)))\nsys.exit(int(os.environ.get("HOOKS_STATUS", 0)))\n')
        bin = os.path.join(self.dir, "bin")
        os.mkdir(bin)
        for name, body in STUBS.items():
            self.write(os.path.join(bin, name), '#!/bin/sh\necho "%s $*" >> "$LOG"\n%s\n' % (name, body))
        # the installed node: any bytes, pinned by their SHA-256
        self.node = os.path.join(self.dir, "node24", "node")
        os.mkdir(os.path.dirname(self.node))
        # small, because every run copies it into its bundle
        self.write(self.node, '#!/bin/sh\nexec "%s" "$@"\n' % shutil.which("node"))
        sha = subprocess.check_output(["sh", "-c", 'shasum -a 256 < "$1"', "sh", self.node],
                                      universal_newlines=True).split()[0]
        self.write(os.path.join(here, "pins"), "NODE24_NODE_SHA256=%s\n" % sha)
        self.inputs = os.path.join(self.dir, "inputs")
        os.mkdir(self.inputs)
        for pkg in ("ca-certs-1.pkg", "openssl35-1.pkg", "nodejs-1.pkg"):
            self.write(os.path.join(self.inputs, pkg), "")
        self.home = os.path.join(self.dir, "home")
        os.makedirs(os.path.join(self.home, "Library", "Application Support", "api-test"))
        os.mkdir(os.path.join(self.dir, "tmp"))
        self.marker = os.path.join(self.dir, "marker")
        self.write(self.marker, "#!/bin/sh\n")
        self.env = dict(os.environ, LOG=self.log, HOME=self.home, PATH=bin + os.pathsep + os.environ["PATH"],
                        TMPDIR=os.path.join(self.dir, "tmp"), GUEST_AQUA=os.path.join(bin, "guest-macosx-aqua"),
                        GUEST_MARKER=self.marker, PYTHON=os.environ.get("GUEST_PYTHON", sys.executable), BASELINE_NODE=self.node,
                        PLISTBUDDY=os.path.join(bin, "PlistBuddy"), API_TEST_SUITES="leaked",
                        RECAULK_ELECTRON_PROBES="true",
                        DARWIN=os.path.join(self.dir, "darwin"))
        self.state = os.path.join(self.dir, "prepared")

    def tearDown(self):
        shutil.rmtree(self.dir)

    def write(self, path, text):
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, 0o755)

    def phase(self, *args, **env):
        p = subprocess.Popen(["sh", os.path.join(self.here, "guest-baseline.sh")] + list(args), cwd=self.dir,
                             env=dict(self.env, **env), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             universal_newlines=True)
        out, err = p.communicate()
        self.assertEqual(p.returncode, 0, out + err)
        return out

    def log_lines(self):
        return read(self.log).splitlines() if os.path.exists(self.log) else []

    def run_guest(self, **env):
        out = self.phase("prepare", self.inputs, self.state, **env) + self.phase("run", self.state, **env)
        reports = [json.loads(l[len("ELECTRON-PROBE "):]) for l in out.splitlines()
                   if l.startswith("ELECTRON-PROBE ")]
        return out, self.log_lines(), reports

    def launches(self, log):
        return len([l for l in log if l.startswith("host ")])


@unittest.skipUnless(shutil.which("node"), "check-suite.sh needs node")
class GuestBaselineTest(Fixture):
    def test_webkit1_once(self):
        self.phase("prepare", self.inputs, self.state)
        shutil.copytree(os.path.join(self.here, 'upstream'), os.path.join(self.here, 'refactored'))
        self.write(os.path.join(self.here, 'electron-test-host'),
                   '#!/bin/sh\necho "host test $RECAULK_ENGINE" >> "%s"\ncat "%s"\nexit 1\n' %
                   (self.log, os.path.join(self.dir, 'report')))
        shutil.copy(os.path.join(BASELINE, 'guest-webkit1-suites.sh'), self.here)
        out = subprocess.check_output(['sh', os.path.join(self.here, 'guest-webkit1-suites.sh'), self.state],
                                      env=self.env, universal_newlines=True)
        self.assertEqual([line for line in self.log_lines() if line.startswith("host ")], ["host test webkit1"], out)
        reports = [json.loads(line.split(" ", 1)[1]) for line in out.splitlines() if line.startswith("ELECTRON-PROBE ")]
        self.assertEqual(reports[1:], [{"mode": "webkit1-done", "exit": 0}])
        self.assertFalse(os.path.exists(self.state + ".hooks"))
        self.assertEqual(reports[0]["mode"], "webkit1-suites")
        self.assertEqual(len(reports[0]["checks"]), 241)

    def test_five_judged_runs_each_on_a_fresh_keychain(self):
        out, log, reports = self.run_guest()
        self.assertEqual([(r["run"], r["status"], r.get("exit")) for r in reports],
                         [(n, "ok", 1) for n in range(1, 6)], out)
        checks = reports[0]["checks"]
        self.assertEqual(len(checks), 241)
        self.assertEqual(checks["01-app\tgetName and getVersion come from the bundle"],
                         {"value": "FAIL", "detail": "first [line]\n    at second"})
        self.assertIsInstance(reports[0]["seconds"], int)
        # the report itself follows its line, whole and prefixed
        lines = out.splitlines()
        copy = [l[len("baseline run 1 stdout: "):] for l in lines if l.startswith("baseline run 1 stdout: ")]
        report_lines = suite_report().splitlines()
        self.assertEqual(copy, report_lines[1:])
        # what the Darwin user directories hold for the app is listed before every run
        for n in range(1, 6):
            listed = [l for l in lines if l.startswith("baseline run %d before: " % n)]
            self.assertTrue(any("DARWIN_USER_CACHE_DIR/dev.electron-webkit.apitest" in l for l in listed), listed)
            self.assertTrue(any("DARWIN_USER_TEMP_DIR/dev.electron-webkit.apitest" in l for l in listed), listed)
        installs = [l.split()[2].rsplit("/", 1)[1] for l in log if l.startswith("installer -pkg ")]
        self.assertEqual(installs, ["ca-certs-1.pkg", "openssl35-1.pkg", "nodejs-1.pkg"])
        steps = [l for l in log if re.match(r"security (create|delete)-keychain |host ", l)]
        self.assertEqual([l.split()[0 if l.startswith("host ") else 1] for l in steps],
                         ["create-keychain", "host", "delete-keychain"] * 5)
        kept = [l.split()[-1] for l in steps if "create-keychain" in l]
        self.assertEqual(len(set(kept)), 5)
        self.assertTrue(all("suites=unset" in l for l in steps if l.startswith("host ")), steps)
        self.assertEqual(log.count("security default-keychain -s /tmp/probes.keychain"), 5)
        self.assertFalse(os.path.exists(os.path.join(self.home, "Library", "Application Support", "api-test")))
        self.assertEqual(os.listdir(os.path.join(self.dir, "tmp")), [])
        # verify.py takes these lines as a complete baseline
        sys.path.insert(0, HERE)
        import verify
        verdict, lines = verify.judge_baseline(reports)
        self.assertEqual(verdict, "PASS (stable=240, known-failing=1, flaky=0)", lines)

    def test_a_hung_run_is_stopped_and_none_follows_it(self):
        self.write(os.path.join(self.here, "electron-webkit-host"),
                   '#!/bin/sh\necho "host" >> "$0.log"\nsleep 60 &\nwait\n')
        _, log, reports = self.run_guest(BASELINE_WATCHDOG="1")
        self.assertEqual([(r["run"], r["status"], r["reason"]) for r in reports],
                         [(1, "incomplete", "timeout")] +
                         [(n, "incomplete", "run 1 timed out") for n in range(2, 6)])
        self.assertEqual(len([l for l in log if l.startswith("security create-keychain ")]), 1)
        self.assertEqual(len([l for l in log if l.startswith("security delete-keychain ")]), 1)

    def test_with_no_default_keychain_no_run_makes_one(self):
        _, log, reports = self.run_guest(NO_DEFAULT_KEYCHAIN="1")
        self.assertEqual([(r["run"], r["status"], r["reason"]) for r in reports],
                         [(n, "incomplete", "security named no default keychain to restore") for n in range(1, 6)])
        self.assertFalse([l for l in log if l.startswith("security ") and l != "security default-keychain"], log)
        self.assertEqual(self.launches(log), 0)

    def test_a_step_past_its_bound_is_stopped_and_no_run_follows(self):
        # it outlasts the bound by 10 s, so that one that is only waited for soon says it finished
        self.write(os.path.join(self.here, "assemble.sh"),
                   '#!/bin/sh\necho "assemble" >> "$LOG"\nsleep 30\necho "finished" >> "$LOG"\n')
        out, log, reports = self.run_guest(BASELINE_STEP_WATCHDOG="20")
        why = "run 1: assemble.sh passed its bound of 20 s"
        self.assertEqual([(r["run"], r["status"], r["reason"]) for r in reports],
                         [(n, "incomplete", why) for n in range(1, 6)])
        self.assertEqual(log.count("assemble"), 1)
        self.assertNotIn("finished", log)
        self.assertEqual(self.launches(log), 0)
        self.assertEqual(os.listdir(os.path.join(self.dir, "tmp")), [])

    def test_a_security_call_past_its_bound_is_stopped_and_its_keychain_never_made(self):
        _, log, reports = self.run_guest(BASELINE_STEP_WATCHDOG="20", HANG_CREATE_KEYCHAIN="1")
        why = "run 1: security passed its bound of 20 s"
        self.assertEqual([(r["run"], r["status"], r["reason"]) for r in reports],
                         [(n, "incomplete", why) for n in range(1, 6)])
        created = [l.split()[-1] for l in log if l.startswith("security create-keychain ")]
        self.assertEqual(len(created), 1)
        # what the stopped call may have begun is deleted; the default, never changed, is not touched
        self.assertEqual([l for l in log if l.startswith("security delete-keychain ")],
                         ["security delete-keychain " + created[0]])
        self.assertFalse([l for l in log if l.startswith("security default-keychain -s")], log)
        self.assertEqual(self.launches(log), 0)

    def test_a_keychain_that_failed_to_be_made_is_deleted_and_the_runs_go_on(self):
        _, log, reports = self.run_guest(CREATE_KEYCHAIN_STATUS="1")
        self.assertEqual([(r["run"], r["reason"]) for r in reports],
                         [(n, "could not create a keychain") for n in range(1, 6)])
        created = [l.split()[-1] for l in log if l.startswith("security create-keychain ")]
        self.assertEqual([l.split()[-1] for l in log if l.startswith("security delete-keychain ")], created)
        self.assertFalse([l for l in log if l.startswith("security default-keychain -s")], log)

    def test_a_keychain_that_would_not_unlock_is_deleted_and_the_default_left_alone(self):
        # the default never changed, so nothing restores it
        _, log, reports = self.run_guest(UNLOCK_KEYCHAIN_STATUS="1")
        self.assertEqual([(r["run"], r["reason"]) for r in reports],
                         [(n, "could not make the keychain the default") for n in range(1, 6)])
        created = [l.split()[-1] for l in log if l.startswith("security create-keychain ")]
        self.assertEqual(len(created), 5)
        self.assertEqual([l.split()[-1] for l in log if l.startswith("security delete-keychain ")], created)
        self.assertFalse([l for l in log if l.startswith("security default-keychain -s")], log)

    def test_a_failed_default_keychain_query_says_so(self):
        _, log, reports = self.run_guest(DEFAULT_KEYCHAIN_STATUS="2")
        self.assertEqual([(r["run"], r["reason"]) for r in reports],
                         [(n, "security default-keychain exited 2") for n in range(1, 6)])
        self.assertFalse([l for l in log if l.startswith("security create-keychain ")], log)

    def test_the_trace_hooks_are_tested_once_before_the_suites(self):
        _, log, _ = self.run_guest()
        tested = [n for n, l in enumerate(log) if l.startswith("trace_hooks ")]
        self.assertEqual([log[n] for n in tested], ["trace_hooks " + self.here])
        self.assertLess(tested[0], min(n for n, l in enumerate(log) if l.startswith("host ")))

    def test_the_suites_run_and_the_job_fails_when_the_trace_hooks_fail(self):
        out, log, reports = self.run_guest(HOOKS_STATUS="7")
        self.assertEqual(reports[0], {"mode": "trace-hooks", "status": "failed", "reason": "trace_hooks.py exited 7"})
        self.assertEqual([(r["mode"], r.get("run"), r["status"]) for r in reports[1:]],
                         [("baseline", n, "ok") for n in range(1, 6)], out)
        self.assertEqual(self.launches(log), 5)
        code, verdicts = self.judged(out)
        self.assertEqual(verdicts, ["trace-hooks: FAIL unknown mode"])
        self.assertNotEqual(code, 0)

    def test_trace_hooks_past_their_bound_are_stopped_and_have_failed(self):
        # no suite fits the budget, so that only the hooks meet the bound
        _, _, reports = self.run_guest(HOOKS_SLEEP="60", BASELINE_STEP_WATCHDOG="3", BASELINE_BUDGET="1")
        self.assertEqual(reports[0], {"mode": "trace-hooks", "status": "failed", "reason": "trace_hooks.py exited 124"})
        self.assertEqual([r["mode"] for r in reports[1:]], ["baseline"] * 5)

    def test_nothing_is_reported_of_trace_hooks_that_pass(self):
        out, _, reports = self.run_guest()
        self.assertEqual([r["mode"] for r in reports], ["baseline"] * 5)
        self.assertEqual(self.judged(out)[1], [])

    def judged(self, out):
        """(verify.py's exit status on OUT, its verdict lines on trace-hooks)."""
        path = os.path.join(self.dir, "job")
        self.write(path, out)
        p = subprocess.Popen([sys.executable, "-B", os.path.join(HERE, "verify.py"), path], stdout=subprocess.PIPE,
                             universal_newlines=True)
        lines = p.communicate()[0].splitlines()
        return p.returncode, [l for l in lines if l.startswith("trace-hooks")]

    def test_the_trace_hooks_count_against_the_budget(self):
        _, log, reports = self.run_guest(HOOKS_SLEEP="5", BASELINE_WATCHDOG="10", BASELINE_BUDGET="12")
        self.assertEqual([(r["status"], r.get("reason")) for r in reports],
                         [("incomplete", "no room for another run in the budget of 12 s")] * 5)
        self.assertEqual(self.launches(log), 0)

    def test_prepare_lists_the_family_launchd_agents(self):
        out = self.phase("prepare", self.inputs, self.state)
        self.assertIn("electron guest-baseline: launchd after prepare: -\t0\torg.mavergreen.updater.example",
                      out.splitlines())
        self.assertNotIn("Finder", out)
        self.assertFalse([l for l in self.log_lines() if l.startswith("launchctl ") and l != "launchctl list"])

    def test_a_run_that_does_not_fit_the_budget_does_not_start(self):
        host = os.path.join(self.here, "electron-webkit-host")
        self.write(host, read(host).replace("exit 1", "sleep 15\nexit 1"))
        _, log, reports = self.run_guest(BASELINE_WATCHDOG="60", BASELINE_BUDGET="70")
        why = "no room for another run in the budget of 70 s"
        self.assertEqual([(r["status"], r.get("reason")) for r in reports],
                         [("ok", None)] + [("incomplete", why)] * 4)
        self.assertEqual(self.launches(log), 1)

    def test_a_short_report_is_incomplete_and_the_runs_go_on(self):
        self.write(os.path.join(self.here, "electron-webkit-host"),
                   '#!/bin/sh\nhead -n 40 "%s"\n' % os.path.join(self.dir, "report"))
        out, _, reports = self.run_guest()
        self.assertEqual([(r["status"], r["reason"]) for r in reports],
                         [("incomplete", "check-suite exit 2, shell status 0")] * 5)
        self.assertIn("baseline run 1 stdout: ", out)

    def test_a_failed_install_runs_nothing(self):
        _, log, reports = self.run_guest(INSTALLER_STATUS="1")
        self.assertEqual([r["reason"] for r in reports], ["the ca-certs install failed"] * 5)
        self.assertFalse([l for l in log if l.startswith("host ") or l.startswith("security ")])

    def test_prepare_installs_and_run_does_not(self):
        self.phase("prepare", self.inputs, self.state)
        installed = self.log_lines()
        self.assertEqual(read(self.state), "ok\n")
        self.assertEqual(len([l for l in installed if l.startswith("installer -pkg ")]), 3)
        self.assertFalse([l for l in installed if l.startswith("security ") or l.startswith("host ")])
        self.phase("run", self.state)
        self.assertEqual(len([l for l in self.log_lines() if l.startswith("installer ")]), 3)

    def test_an_unprepared_baseline_runs_nothing(self):
        out = self.phase("run", self.state)
        self.assertEqual(out.count('"reason": "the baseline was not prepared"'), 5)
        self.assertEqual(self.log_lines(), [])

    def test_changes_nothing_outside_a_disposable_guest(self):
        _, log, reports = self.run_guest(GUEST_MARKER=os.path.join(self.dir, "absent"))
        self.assertEqual((log, reports), ([], []))
        self.assertTrue(os.path.isdir(os.path.join(self.home, "Library", "Application Support", "api-test")))

    def test_changes_nothing_unless_a_probes_run_asked(self):
        for asked in ("", "false"):
            out, log, reports = self.run_guest(RECAULK_ELECTRON_PROBES=asked)
            self.assertEqual((log, reports), ([], []))
            self.assertIn("RECAULK_ELECTRON_PROBES is not true", out)
        self.assertTrue(os.path.isdir(os.path.join(self.home, "Library", "Application Support", "api-test")))


class AssembleTest(unittest.TestCase):
    def test_info_plist_is_run_shs(self):
        def plist(path):
            return re.search(r"<<PLIST\n(.*?)\nPLIST\n", read(path), re.S).group(1)
        self.assertEqual(plist(os.path.join(BASELINE, "assemble.sh")), plist(RUN_SH))


if __name__ == "__main__":
    unittest.main()
