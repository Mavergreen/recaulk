# platform: host-agnostic
# spec: guest-run.sh -- it never fails the job, puts the keychain and the packet filter back even when a probe
#       fails, records the lane, and changes nothing outside a disposable guest; stubs stand for every command
#       that would touch a system
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))

# every stub logs "name args" to $LOG, then does what the guest's command would say
STUBS = {
    "sudo": '[ "$1" != -n ] || shift\nexec "$@"',
    "hdiutil": "exit ${HDIUTIL_STATUS:-0}",
    "installer": 'echo "installer: The install was successful."; echo "installer: The install requires restarting now."',
    "security": '''case "$*" in
  default-keychain) [ -n "${NO_DEFAULT_KEYCHAIN:-}" ] || echo '    "/Users/vagrant/Library/Keychains/login.keychain"' ;;
  create-keychain*) exit ${CREATE_KEYCHAIN_STATUS:-0} ;;
esac''',
    "pfctl": '''case "$*" in
  -si) echo "Status: $(cat "$STATE" 2>/dev/null || echo Disabled) for 0 days" ;;
  "-vvs rules") echo "@0 block drop all"; echo "  [ Evaluations: 1 ]" ;;
  -E*) [ -z "${PFCTL_E_STATUS:-}" ] || { echo "pfctl: enable failed" >&2; exit "$PFCTL_E_STATUS"; }
       echo Enabled > "$STATE"; echo "Token : 4242" >&2 ;;
  -d|"-X 4242") echo Disabled > "$STATE" ;;
esac''',
    "guest-macosx-aqua": 'exec "$@"',
}

RUN_PROBES = """#!/bin/sh
echo "run-probes $* restart=${ELECTRON_RESTART_PRINTED:-}" >> "$LOG"
# the job's step cancelled while the probes run: guest-run.sh is this script's parent
[ -z "${TERM_GUEST_RUN:-}" ] || kill -TERM $PPID
echo 'ELECTRON-PROBE {"mode": "server", "alive": true, "hits": []}'
exit ${PROBES_STATUS:-0}
"""


BASELINE = """#!/bin/sh
echo "guest-baseline $*" >> "$LOG"
echo "guest-baseline ran: $1"
"""


PANES = """import os
with open(os.environ["LOG"], "a") as log:
    log.write("run_panes %s %s\\n" % (os.environ["RECAULK_ELECTRON_PROBES"], os.environ["GUEST_MARKER"]))
raise SystemExit(int(os.environ.get("PANES_STATUS", "0")))
"""


class GuestRunTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-guest-run.")
        self.log = os.path.join(self.dir, "log")
        self.probes = os.path.join(self.dir, "probes")
        os.mkdir(self.probes)
        for name in ("guest-run.sh", "guest.pf", "verify.py"):
            shutil.copy(os.path.join(HERE, name), self.probes)
        self.write(os.path.join(self.probes, "run-probes.sh"), RUN_PROBES)
        os.mkdir(os.path.join(self.probes, "baseline"))
        self.write(os.path.join(self.probes, "baseline", "guest-baseline.sh"), BASELINE)
        os.mkdir(os.path.join(self.probes, "panes"))
        self.write(os.path.join(self.probes, "panes", "run_panes.py"), PANES)
        bin = os.path.join(self.dir, "bin")
        os.mkdir(bin)
        for name, body in STUBS.items():
            self.write(os.path.join(bin, name), '#!/bin/sh\necho "%s $*" >> "$LOG"\n%s\n' % (name, body))
        os.makedirs(os.path.join(self.dir, "mip", "Bundles", "DarkMode.bundle"))
        os.mkdir(os.path.join(self.dir, "inputs"))
        os.mkdir(os.path.join(self.dir, "tmp"))
        self.marker = os.path.join(self.dir, "marker")
        self.write(self.marker, "#!/bin/sh\n")
        self.env = dict(os.environ, LOG=self.log, STATE=os.path.join(self.dir, "pf-state"),
                        PATH=bin + os.pathsep + os.environ["PATH"], TMPDIR=os.path.join(self.dir, "tmp"),
                        GUEST_AQUA=os.path.join(bin, "guest-macosx-aqua"), GUEST_MARKER=self.marker,
                        MIP_DIR=os.path.join(self.dir, "mip"), PYTHON=sys.executable,
                        RECAULK_ELECTRON_PROBES="true")

    def tearDown(self):
        shutil.rmtree(self.dir)

    def write(self, path, text):
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, 0o755)

    def run_guest(self, *args, **env):
        p = subprocess.Popen(["sh", os.path.join(self.probes, "guest-run.sh")] + list(args), cwd=self.dir,
                             env=dict(self.env, **env), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             universal_newlines=True)
        out, err = p.communicate()
        self.assertEqual(p.returncode, 0, out + err)
        log = []
        if os.path.exists(self.log):
            with open(self.log) as f:
                log = f.read().splitlines()
        lanes = [json.loads(l[len("ELECTRON-PROBE "):]) for l in out.splitlines()
                 if l.startswith('ELECTRON-PROBE {') and '"lane"' in l]
        return out, log, lanes

    def index(self, log, start):
        found = [i for i, line in enumerate(log) if line.startswith(start)]
        self.assertTrue(found, "no %r in %r" % (start, log))
        return found[0]

    def test_installs_filters_runs_and_restores(self):
        out, log, lanes = self.run_guest("inputs")
        install = self.index(log, "installer -pkg ")
        self.assertIn("-applyChoiceChangesXML", log[install])
        run = self.index(log, "run-probes selftest session bridge-world context-bridge sync-path storage storage-named storage-identified sandbox restart=1")
        self.assertLess(install, run)
        load = self.index(log, "pfctl -f " + os.path.join(self.probes, "guest.pf"))
        self.assertLess(load, self.index(log, "pfctl -E"))
        # states made before the filter loaded would outlive it
        flush = self.index(log, "pfctl -F states")
        self.assertLess(load, flush)
        self.assertLess(flush, run)
        self.assertLess(self.index(log, "pfctl -E"), run)
        self.assertLess(self.index(log, "security default-keychain -s "), run)
        restored = self.index(log, "security default-keychain -s /Users/vagrant/Library/Keychains/login.keychain")
        self.assertLess(run, restored)
        # the suites' packages are installed before the network is filtered; they run after the probes, filtered
        # and on the probes' keychain, and after the lane line, which so survives whatever becomes of them
        prepare = self.index(log, "guest-baseline prepare " + os.path.realpath(os.path.join(self.dir, "inputs")))
        self.assertLess(prepare, self.index(log, "pfctl -f " + os.path.join(self.probes, "guest.pf")))
        self.assertLess(prepare, self.index(log, "pfctl -E"))
        suites = self.index(log, "guest-baseline run ")
        # the pane probes come between, under the filter, and are told where they are
        panes = self.index(log, "run_panes true " + self.marker)
        self.assertLess(run, panes)
        self.assertLess(panes, suites)
        self.assertLess(run, suites)
        self.assertEqual(log[prepare].split()[-1], log[suites].split()[-1])
        lines = out.splitlines()
        lane_line = [i for i, l in enumerate(lines) if l.startswith("ELECTRON-PROBE ") and '"lane"' in l]
        self.assertLess(lane_line[0], lines.index("guest-baseline ran: run"))
        self.assertIn("electron guest-run: after the suites: Status: Enabled for 0 days", lines)
        self.assertLess(suites, restored)
        self.assertLess(suites, self.index(log, "pfctl -f /etc/pf.conf"))
        self.assertLess(restored, self.index(log, "security delete-keychain "))
        self.assertLess(run, self.index(log, "pfctl -f /etc/pf.conf"))
        self.assertLess(run, self.index(log, "pfctl -X 4242"))
        lane, = lanes
        self.assertEqual(lane["pf_before"], {"enabled": True, "status": ["Status: Enabled for 0 days"],
                                             "rules": ["@0 block drop all", "  [ Evaluations: 1 ]"]})
        self.assertEqual(lane["pf_after"], lane["pf_before"])
        self.assertEqual(lane["mip"], {"installed": True, "disabled": False, "plugins": ["DarkMode.bundle"]})
        self.assertTrue(lane["keychain"].endswith(".keychain"), lane)
        # the filter the suites ran under is a line verify.py judges, after theirs
        suites_lines = [json.loads(l[len("ELECTRON-PROBE "):]) for l in lines if l.startswith("ELECTRON-PROBE ")
                        and '"lane-suites"' in l]
        self.assertEqual(suites_lines, [{"mode": "lane-suites", "pf_after_suites": lane["pf_before"]}])
        self.assertLess(lines.index("guest-baseline ran: run"),
                        [i for i, l in enumerate(lines) if '"lane-suites"' in l][0])
        self.assertEqual(os.listdir(os.path.join(self.dir, "tmp")), [])

    def test_with_no_default_keychain_it_makes_none(self):
        # spec: guest-run.sh -- a default it cannot put back would be left naming a deleted keychain
        out, log, lanes = self.run_guest("inputs", "session", NO_DEFAULT_KEYCHAIN="1")
        self.assertFalse([l for l in log if l.startswith("security ") and l != "security default-keychain"], log)
        self.assertIn("electron guest-run: security named no default keychain to restore, so the probes get no "
                      "keychain of their own", out.splitlines())
        self.index(log, "run-probes session")
        self.assertEqual(lanes[0]["keychain"], None)

    def test_a_keychain_it_could_not_create_is_neither_swapped_in_nor_deleted(self):
        out, log, lanes = self.run_guest("inputs", "session", CREATE_KEYCHAIN_STATUS="1")
        self.index(log, "security create-keychain ")
        self.assertFalse([l for l in log if l.startswith("security default-keychain -s")
                          or l.startswith("security delete-keychain")], log)
        self.assertEqual(lanes[0]["keychain"], None)
        self.index(log, "pfctl -f /etc/pf.conf")

    def test_a_filter_that_would_not_enable_is_recorded_and_still_put_back(self):
        out, log, lanes = self.run_guest("inputs", "session", PFCTL_E_STATUS="1")
        self.index(log, "run-probes session")
        self.assertIn("electron guest-run: could not enable PF", out.splitlines())
        self.assertFalse(lanes[0]["pf_before"]["enabled"], lanes)
        self.assertEqual(lanes[0]["pf_before"]["status"], ["Status: Disabled for 0 days"])
        self.index(log, "pfctl -f /etc/pf.conf")
        self.index(log, "security default-keychain -s /Users/vagrant/Library/Keychains/login.keychain")

    def test_a_cancelled_run_still_puts_everything_back(self):
        out, log, lanes = self.run_guest("inputs", TERM_GUEST_RUN="1")
        run = self.index(log, "run-probes ")
        self.assertLess(run, self.index(log, "security default-keychain -s /Users/vagrant/Library/Keychains/login.keychain"))
        self.assertLess(run, self.index(log, "security delete-keychain "))
        self.assertLess(run, self.index(log, "pfctl -f /etc/pf.conf"))
        self.assertLess(run, self.index(log, "pfctl -X 4242"))
        self.index(log, "hdiutil detach ")
        self.assertFalse([l for l in log if l.startswith("guest-baseline run")], log)
        self.assertEqual(lanes, [])
        self.assertEqual(os.listdir(os.path.join(self.dir, "tmp")), [])

    def test_failures_still_restore_and_never_fail_the_job(self):
        _, log, lanes = self.run_guest("inputs", "session", PROBES_STATUS="3", HDIUTIL_STATUS="1")
        self.index(log, "run-probes session restart=0")
        self.index(log, "security default-keychain -s /Users/vagrant/Library/Keychains/login.keychain")
        self.index(log, "pfctl -X 4242")
        self.assertFalse([l for l in log if l.startswith("installer ") or l.startswith("guest-baseline ")])
        self.assertEqual(len(lanes), 1)

    def test_panes_alone(self):
        out, log, lanes = self.run_guest("inputs", "panes", PANES_STATUS="3")
        self.assertFalse([l for l in log if l.startswith(("run-probes", "guest-baseline"))], log)
        self.assertLess(self.index(log, "pfctl -E"), self.index(log, "run_panes "))
        self.assertIn("electron guest-run: run_panes.py exited 3", out.splitlines())
        self.index(log, "pfctl -f /etc/pf.conf")
        self.assertEqual(len(lanes), 1)

    def test_changes_nothing_outside_a_disposable_guest(self):
        out, log, lanes = self.run_guest("inputs", GUEST_MARKER=os.path.join(self.dir, "absent"))
        self.assertEqual((log, lanes), ([], []))
        self.assertIn("not a disposable", out)

    def test_changes_nothing_unless_a_probes_run_asked(self):
        for asked in ("", "false"):
            out, log, lanes = self.run_guest("inputs", RECAULK_ELECTRON_PROBES=asked)
            self.assertEqual((log, lanes), ([], []))
            self.assertIn("RECAULK_ELECTRON_PROBES is not true", out)


if __name__ == "__main__":
    unittest.main()
