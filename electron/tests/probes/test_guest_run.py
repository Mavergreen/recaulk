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
    "sudo": 'while :; do case "$1" in -n|-E) shift ;; *) break ;; esac; done\nAS_ROOT=1 exec "$@"',
    "hdiutil": "exit ${HDIUTIL_STATUS:-0}",
    "installer": 'echo "installer: The install was successful."; echo "installer: The install requires restarting now."',
    "security": '''case "$*" in
  default-keychain) [ -n "${NO_DEFAULT_KEYCHAIN:-}" ] || echo '    "/Users/vagrant/Library/Keychains/login.keychain"' ;;
  create-keychain*) exit ${CREATE_KEYCHAIN_STATUS:-0} ;;
esac''',
    "pfctl": '''case "$*" in
  -si) s="$(cat "$STATE" 2>/dev/null)"; echo "Status: ${s:-Disabled} for 0 days" ;;
  "-vvs rules") echo "@0 block drop all"; echo "  [ Evaluations: 1 ]" ;;
  -E*) [ -z "${PFCTL_E_STATUS:-}" ] || { echo "pfctl: enable failed" >&2; exit "$PFCTL_E_STATUS"; }
       echo Enabled > "$STATE"; echo "Token : 4242" >&2 ;;
  -d|"-X 4242") echo Disabled > "$STATE" ;;
esac''',
    # as mavericks-vm's at 924ce96: the command's status comes back in a file of the session's user, mode 0600, which root can read and
    # another user cannot. AQUA_OTHER says that the caller is another user, as the guest's own is to the fresh one
    "guest-macosx-aqua": '''root="${AS_ROOT:-}"
unset AS_ROOT
[ -n "${AQUA_OTHER:-}" ] && [ -z "$root" ] || exec "$@"
"$@"
echo "guest-macosx-aqua: the command did not report its exit status" >&2
exit 1''',
    "defaults": "exit ${DEFAULTS_STATUS:-0}",
}

RUN_PROBES = """#!/bin/sh
echo "run-probes $* restart=${ELECTRON_RESTART_PRINTED:-}" >> "$LOG"
# the job's step cancelled while the probes run: guest-run.sh is this script's parent
[ -z "${TERM_GUEST_RUN:-}" ] || kill -TERM $PPID
echo 'ELECTRON-PROBE {"mode": "server", "alive": true, "hits": []}'
exit ${PROBES_STATUS:-0}
"""


STAGE1 = """#!/bin/sh
echo "guest-stage1 $*" >> "$LOG"
exit ${STAGE1_STATUS:-0}
"""

BASELINE = """#!/bin/sh
echo "guest-baseline $* watchdog=${BASELINE_WATCHDOG:-} budget=${BASELINE_BUDGET:-}" >> "$LOG"
echo "guest-baseline ran: $1"
if [ "$1" = prepare ]; then (umask 077; echo "${PREPARATION:-ok}" > "$3"); fi
"""


PANES = """import os
with open(os.environ["LOG"], "a") as log:
    log.write("run_panes %s %s budget=%s\\n" % tuple(os.environ[name] for name in ("RECAULK_ELECTRON_PROBES", "GUEST_MARKER", "PANES_BUDGET")))
if os.environ.get("TEST_HOSTS"):
    with open(os.environ["TEST_HOSTS"]) as hosts, open(os.environ["LOG"], "a") as log:
        log.write("hosts %r\\n" % hosts.read())
if os.environ.get("TERM_PANES"):
    import signal
    os.kill(os.getppid(), signal.SIGTERM)
if os.environ.get("PANES_FILTER_OFF"):
    open(os.environ["STATE"], "w").close()
raise SystemExit(int(os.environ.get("PANES_STATUS", "0")))
"""


# the check itself is test_guest_dialogs.py's
DIALOGS = """import os, sys
with open(os.environ["LOG"], "a") as log:
    log.write("dialogs %s %s %s\\n" % (os.environ["RECAULK_ELECTRON_PROBES"], os.environ["GUEST_MARKER"], sys.argv[1:]))
print("guest-dialogs: found a dialog of SecurityAgent (PID 7)")
print("guest-dialogs: a dialog could not be cleared: SecurityAgent (PID 7)" if os.environ.get("DIALOGS_STATUS") == "3" else "guest-dialogs: done")
raise SystemExit(int(os.environ.get("DIALOGS_STATUS", "0")))
"""


# the check itself is test_fresh_user.py's
FRESH_USER = """import os, sys
if sys.argv[1:] == ["name"]:
    print("freshprobe")
    raise SystemExit(0)
with open(os.environ["LOG"], "a") as log:
    log.write("fresh_user %s in %s, home %s\\n" % (sys.argv[1:], os.getcwd(), os.environ["HOME"]))
print('ELECTRON-PROBE {"mode": "fresh-user"}')
print("fresh-user: INCOMPLETE the console is vagrant's" if os.environ.get("NOT_FRESH") else "fresh-user: PASS freshprobe")
raise SystemExit(1 if os.environ.get("NOT_FRESH") else 0)
"""

FACTS = """import os, sys
with open(os.environ["LOG"], "a") as log:
    log.write("run_facts %s %s home=%s from=%s readable=%s\\n" % (
        os.environ["RECAULK_ELECTRON_PROBES"], os.environ["GUEST_MARKER"], os.environ["HOME"], os.path.abspath(sys.argv[0]),
        bool(os.stat(os.path.dirname(os.path.dirname(sys.argv[0]))).st_mode & 0o005)))
raise SystemExit(int(os.environ.get("FACTS_STATUS", "0")))
"""


class GuestRunTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-guest-run.")
        self.log = os.path.join(self.dir, "log")
        self.probes = os.path.join(self.dir, "probes")
        os.mkdir(self.probes)
        for name in ("guest-run.sh", "guest.pf", "verify.py", "selection.py"):
            shutil.copy(os.path.join(HERE, name), self.probes)
        self.write(os.path.join(self.probes, "suites"), "stage0\npanes\n")
        self.write(os.path.join(self.probes, "run-probes.sh"), RUN_PROBES)
        os.mkdir(os.path.join(self.probes, "baseline"))
        self.write(os.path.join(self.probes, "baseline", "guest-baseline.sh"), BASELINE)
        self.write(os.path.join(self.probes, "baseline", "guest-stage1.sh"), STAGE1)
        shutil.copy(os.path.join(HERE, "..", "baseline", "bound.py"), os.path.join(self.probes, "baseline"))
        self.write(os.path.join(self.probes, "guest_dialogs.py"), DIALOGS)
        os.mkdir(os.path.join(self.probes, "panes"))
        self.write(os.path.join(self.probes, "panes", "run_panes.py"), PANES)
        self.write(os.path.join(self.probes, "fresh_user.py"), FRESH_USER)
        os.mkdir(os.path.join(self.probes, "stage2"))
        self.write(os.path.join(self.probes, "stage2", "run_facts.py"), FACTS)
        os.mkdir(os.path.join(self.dir, "shared"))
        bin = os.path.join(self.dir, "bin")
        os.mkdir(bin)
        for name, body in STUBS.items():
            self.write(os.path.join(bin, name), '#!/bin/sh\necho "%s $*" >> "$LOG"\n%s\n' % (name, body))
        os.makedirs(os.path.join(self.dir, "mip", "Bundles", "DarkMode.bundle"))
        os.mkdir(os.path.join(self.dir, "inputs"))
        os.mkdir(os.path.join(self.dir, "tmp"))
        self.marker = os.path.join(self.dir, "marker")
        self.write(self.marker, "#!/bin/sh\n")
        self.env = dict(os.environ, LOG=self.log, TEST_HOSTS='', STATE=os.path.join(self.dir, "pf-state"),
                        PATH=bin + os.pathsep + os.environ["PATH"], TMPDIR=os.path.join(self.dir, "tmp"),
                        GUEST_AQUA=os.path.join(bin, "guest-macosx-aqua"), GUEST_MARKER=self.marker,
                        MIP_DIR=os.path.join(self.dir, "mip"), PYTHON=sys.executable,
                        RECAULK_ELECTRON_PROBES="true", FRESH_SHARED=os.path.join(self.dir, "shared"))

    def tearDown(self):
        shutil.rmtree(self.dir)

    def write(self, path, text):
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, 0o755)

    def run_guest(self, *args, **env):
        code, out, log, lanes = self.run_to_status(*args, **env)
        self.assertEqual(code, 0, out)
        return out, log, lanes

    def run_to_status(self, *args, **env):
        # each run has a log and a packet filter of its own
        for name in (self.log, self.env["STATE"]):
            self.write(name, "")
        p = subprocess.Popen(["sh", os.path.join(self.probes, "guest-run.sh")] + list(args), cwd=self.dir,
                             env=dict(self.env, **env), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             universal_newlines=True)
        out, err = p.communicate()
        log = []
        if os.path.exists(self.log):
            with open(self.log) as f:
                log = f.read().splitlines()
        lanes = [json.loads(l[len("ELECTRON-PROBE "):]) for l in out.splitlines()
                 if l.startswith('ELECTRON-PROBE {') and '"mode": "lane"' in l]
        return p.returncode, out + err, log, lanes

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
        # a crash's dialog would be in a later pass's picture of the screen, and may take the keyboard
        self.assertLess(self.index(log, "defaults write com.apple.CrashReporter DialogType none"), run)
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
        # the pane probes come last, under the filter, and are told where they are
        panes = self.index(log, "run_panes true " + self.marker)
        self.assertLess(suites, panes)
        self.assertLess(panes, self.index(log, "pfctl -f /etc/pf.conf"))
        self.assertLess(panes, self.index(log, "security default-keychain -s /Users/vagrant/Library/Keychains/login.keychain"))
        # no crash may put a dialog over them
        self.assertLess(self.index(log, "defaults write com.apple.CrashReporter DialogType none"), run)
        # said first of all, for judge.py
        self.assertEqual("electron guest-run: suites selected: stage0 panes (the file suites)", out.splitlines()[0])
        self.assertLess(run, suites)
        self.assertEqual(log[prepare].split()[3], log[suites].split()[2])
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
        # and the one the panes ran under is another, for judge.py; they get the seconds that the others leave
        self.assertEqual(self.after(out, "panes"), [{"mode": "lane-panes", "pf_after_panes": lane["pf_before"]}])
        self.assertTrue(log[panes].endswith(" budget=990"), log[panes])
        self.assertEqual(self.after(out, "node"), [])
        self.assertEqual(os.listdir(os.path.join(self.dir, "tmp")), [])

    def after(self, out, name):
        return [json.loads(l[len("ELECTRON-PROBE "):]) for l in out.splitlines()
                if l.startswith("ELECTRON-PROBE ") and '"lane-%s"' % name in l]

    def test_the_filter_is_looked_at_after_what_turned_it_off(self):
        out, _, lanes = self.run_guest("inputs", "panes", PANES_FILTER_OFF="1")
        self.assertTrue(lanes[0]["pf_after"]["enabled"])
        self.assertFalse(self.after(out, "panes")[0]["pf_after_panes"]["enabled"])

    def test_a_dialog_left_on_screen_is_looked_for_before_any_lane(self):
        out, log, _ = self.run_guest("inputs")
        look = self.index(log, "dialogs true %s []" % self.marker)
        self.assertIn("guest-macosx-aqua ", log[look - 1])
        # an installer may leave one too
        self.assertLess(self.index(log, "guest-baseline prepare "), look)
        self.assertLess(look, self.index(log, "run-probes "))
        self.assertIn("guest-dialogs: found a dialog of SecurityAgent (PID 7)", out.splitlines())

    def test_a_dialog_that_stays_stops_the_run_before_the_lanes_and_everything_is_put_back(self):
        code, out, log, lanes = self.run_to_status("inputs", DIALOGS_STATUS="3")
        self.assertEqual((code, lanes), (3, []), out)
        self.assertIn("electron guest-run: stopped before the lanes: a dialog could not be cleared: SecurityAgent (PID 7)",
                      out.splitlines())
        self.assertFalse([l for l in log if l.startswith(("run-probes", "guest-baseline run", "run_panes"))], log)
        self.index(log, "security default-keychain -s /Users/vagrant/Library/Keychains/login.keychain")
        self.index(log, "security delete-keychain ")
        self.index(log, "pfctl -X 4242")
        self.assertEqual(os.listdir(os.path.join(self.dir, "tmp")), [])

    def test_a_dialog_that_stays_is_only_told_when_no_pane_is_to_be_drawn(self):
        for names in (["stage0"], ["session"]):
            out, log, lanes = self.run_guest("inputs", *names, DIALOGS_STATUS="3")
            self.index(log, "run-probes ")
            self.assertEqual(len(lanes), 1)
            self.assertNotIn("stopped before the lanes", out)
            self.assertIn("electron guest-run: going on, since no pane is measured: a dialog could not be cleared: SecurityAgent (PID 7)",
                          out.splitlines())
            self.assertEqual(len([l for l in log if l.startswith("dialogs ")]), 1)

    def test_the_windows_are_listed_after_the_panes_and_that_decides_nothing(self):
        for status in ("0", "1", "124"):
            code, out, log, _ = self.run_to_status("inputs", "panes", DIALOGS_STATUS=status)
            self.assertEqual(code, 0, out)
            listed = self.index(log, "dialogs true %s ['--list']" % self.marker)
            self.assertLess(self.index(log, "run_panes "), listed)
            self.assertIn("guest-macosx-aqua ", log[listed - 1])
            self.assertIn("electron guest-run: the windows after the panes:", out.splitlines())
            self.assertEqual(len(self.after(out, "panes")), 1)

    def test_a_check_for_dialogs_that_breaks_stops_nothing(self):
        for status in ("1", "124"):
            out, log, _ = self.run_guest("inputs", "session", DIALOGS_STATUS=status)
            self.index(log, "run-probes session")
            self.assertIn("electron guest-run: guest_dialogs.py exited %s, so whether a dialog is on screen is not known" % status,
                          out.splitlines())

    def test_default_lane_is_unchanged(self):
        # spec: guest-run.sh -- stage0: what stage 0's runs did, and nothing of stage 1
        self.select("stage0")
        out, log, _ = self.run_guest("inputs", STAGE1_STATUS="1", PROBES_STATUS="3")
        self.assertNotIn("stage1", out)
        self.assertEqual([l.split()[0] for l in log if l.startswith(("run-probes", "guest-", "run_panes"))
                          and not l.startswith("guest-macosx-aqua")],
                         ["guest-baseline", "run-probes", "guest-baseline"])
        self.assertTrue(log[self.index(log, "guest-baseline run ")].endswith(" watchdog= budget="), log)

    def test_a_stage1_lane_runs_before_the_untraced_suites(self):
        for name in ("stage1-before", "stage1-final"):
            self.select(name)
            code, out, log, _ = self.run_to_status("inputs")
            self.assertEqual(code, 0, out)
            stage1, suites = self.index(log, "guest-stage1 " + name), self.index(log, "guest-baseline run ")
            self.assertLess(self.index(log, "run-probes "), stage1)
            self.assertLess(stage1, suites)
            self.assertEqual(log[stage1].split()[2], log[suites].split()[2])
            self.assertTrue(log[suites].endswith(" watchdog=300 budget=1500"), log)
            self.assertLess(suites, self.index(log, "pfctl -f /etc/pf.conf"))
            # the first line but one, so that no log cut short is taken for stage 0's
            self.assertEqual(json.loads(out.splitlines()[1][len("ELECTRON-PROBE "):]),
                             {"mode": "stage1", "part": "lane", "lane": name})

    def test_a_part_that_fails_in_a_stage1_lane_stops_nothing_and_fails_the_job(self):
        self.select("stage1-before")
        for broken in ({"STAGE1_STATUS": "1"}, {"PROBES_STATUS": "3"}, {"HDIUTIL_STATUS": "1", "STAGE1_STATUS": "1"}):
            code, out, log, lanes = self.run_to_status("inputs", **broken)
            self.assertEqual(code, 1, out)
            self.index(log, "guest-stage1 stage1-before")
            self.index(log, "guest-baseline run ")
            self.index(log, "pfctl -X 4242")
            self.index(log, "security delete-keychain ")
            self.assertEqual(len(lanes), 1)

    def test_a_mode_alone_runs_only_what_was_named(self):
        self.select("stage1-before")
        out, log, _ = self.run_guest("inputs", "session", STAGE1_STATUS="1")
        self.assertFalse([l for l in log if l.startswith(("guest-stage1", "guest-baseline"))], log)
        self.assertNotIn("stage1", out)

    def node_programs(self):
        os.mkdir(os.path.join(self.probes, "node"))
        self.write(os.path.join(self.probes, "node", "guest-node.sh"),
                   '#!/bin/sh\necho "guest-node $*" >> "$LOG"\necho "node says $1"\nexit ${NODE_STATUS:-0}\n')
        self.write(os.path.join(self.probes, "node", "verify.py"), "")

    def test_node_runs_last_in_the_same_lane_after_what_ran_before_the_login(self):
        self.node_programs()
        self.select("panes node")
        kept = os.path.join(self.dir, "kept")
        self.write(kept, "the first half's log\n")
        for status in ("0", "5"):
            code, out, log, lanes = self.run_to_status("inputs", NODE_PREPARE_LOG=kept, NODE_STATUS=status)
            self.assertEqual(code, 0 if status == "0" else 1, out)
            node = self.index(log, "guest-node session")
            self.assertLess(self.index(log, "guest-baseline prepare "), self.index(log, "pfctl -E"))
            self.assertLess(self.index(log, "run_panes "), node)
            self.assertLess(self.index(log, "pfctl -E"), node)
            self.assertLess(node, self.index(log, "pfctl -f /etc/pf.conf"))
            self.assertLess(node, self.index(log, "security default-keychain -s /Users/vagrant/Library/Keychains/login.keychain"))
            self.assertIn("guest-macosx-aqua ", log[node - 1])
            lines = out.splitlines()
            self.assertLess(lines.index("the first half's log"), lines.index("node says session"))
            for name in ("panes", "node"):
                self.assertEqual(self.after(out, name), [{"mode": "lane-" + name, "pf_after_" + name: lanes[0]["pf_before"]}])
            self.assertLess(lines.index("node says session"), [i for i, l in enumerate(lines) if '"lane-node"' in l][0])
            self.assertFalse([l for l in log if l.startswith(("run-probes", "guest-baseline run"))], log)
            self.assertEqual(len(lanes), 1)
        os.unlink(kept)
        code, out, log, _ = self.run_to_status("inputs", NODE_PREPARE_LOG=kept)
        self.assertEqual(code, 1)
        self.assertIn("nothing ran before the login", out)
        self.index(log, "guest-node session")

    def test_node_without_its_programs_changes_nothing(self):
        self.select("node")
        code, out, log, lanes = self.run_to_status("inputs")
        self.assertEqual((code, log, lanes), (2, [], []))
        self.assertIn("error: node is selected and its programs are not in this build", out)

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
        _, log, lanes = self.run_guest("inputs", "session", PROBES_STATUS="3", HDIUTIL_STATUS="1", DEFAULTS_STATUS="1")
        self.index(log, "run-probes session restart=0")
        self.index(log, "security default-keychain -s /Users/vagrant/Library/Keychains/login.keychain")
        self.index(log, "pfctl -X 4242")
        self.assertFalse([l for l in log if l.startswith("installer ") or l.startswith("guest-baseline ")])
        self.assertEqual(len(lanes), 1)

    def test_panes_leave_hosts_alone_even_on_failure_or_cancellation(self):
        # Simulate the disposable guest in the private copy so a guest-only
        # write would reach the fixture and be visible while the panes run.
        hosts = os.path.join(self.dir, "hosts")
        original = "127.0.0.1 localhost"
        self.write(hosts, original)
        self.env["TEST_HOSTS"] = hosts
        version = os.path.join(self.dir, "version")
        self.write(version, "#!/bin/sh\necho 10.9.5\n")
        script = os.path.join(self.probes, "guest-run.sh")
        with open(script) as f:
            copy = f.read()
        self.write(script, copy.replace("/etc/hosts", hosts)
                   .replace("/usr/local/sbin/guest-macosx-shutdown", self.marker)
                   .replace("/usr/bin/sw_vers", version).replace("/usr/bin/python", sys.executable))

        for env, want in (({}, 0), ({"PANES_STATUS": "3"}, 1), ({"TERM_PANES": "1"}, 0)):
            code, out, log, _ = self.run_to_status("inputs", "panes", **env)
            self.assertEqual(code, want, out)
            self.assertEqual(log[self.index(log, "hosts ")], "hosts %r" % original)
            with open(hosts) as f:
                self.assertEqual(f.read(), original)
            self.assertFalse([line for line in log if line.startswith("sudo ")
                              and not line.startswith(("sudo -n installer ", "sudo -n pfctl "))])
            self.index(log, "pfctl -X 4242")

    def test_panes_alone(self):
        code, out, log, lanes = self.run_to_status("inputs", "panes", PANES_STATUS="3")
        # it exits 0 by its own contract, so this one died
        self.assertEqual(code, 1, out)
        self.assertFalse([l for l in log if l.startswith(("run-probes", "guest-baseline run"))], log)
        # P0's TLS server needs the Node that prepare installs, before the network is filtered
        self.assertLess(self.index(log, "guest-baseline prepare "), self.index(log, "pfctl -E"))
        self.assertLess(self.index(log, "pfctl -E"), self.index(log, "run_panes "))
        self.assertIn("electron guest-run: suites selected: panes (its arguments)", out.splitlines())
        self.assertIn("electron guest-run: run_panes.py exited 3", out.splitlines())
        self.index(log, "pfctl -f /etc/pf.conf")
        self.assertEqual(len(lanes), 1)

    def test_webkit1_handoff_keeps_the_private_runner_with_the_fresh_user(self):
        folder = os.path.join(self.probes, "baseline")
        self.write(os.path.join(folder, "guest-baseline.sh"), BASELINE + """
if [ "$1" = webkit1-suites ]; then
    echo "webkit1 $HOME $TMPDIR $GUEST_AQUA $(cat "$2")" >> "$LOG"
    case "$2" in "$FRESH_SHARED"/*|"$SHARED_REAL"/*) ;; *) exit 44 ;; esac
    "$PYTHON" -c 'import os,sys; assert os.stat(sys.argv[1]).st_mode & 0o777 == 0o644' "$2" || exit 45
fi
""")
        shutil.copy(os.path.join(HERE, "..", "baseline", "guest-webkit1-suites.sh"), folder)
        for state in ("ok", "preparation failed"):
            out, log, _ = self.run_guest("inputs", "webkit1-suites", AQUA_OTHER="1", PREPARATION=state,
                                        SHARED_REAL=os.path.realpath(os.path.join(self.dir, "shared")))
            self.assertIn("webkit1 /Users/freshprobe /tmp /usr/bin/env " + state, log, out)

    def test_acceptance_lane_order(self):
        for directory, name in (("stage2", "stage2"), ("baseline", "webkit1-suites")):
            self.write(os.path.join(self.probes, directory, "guest-" + name + ".sh"),
                       '#!/bin/sh\necho "acceptance ' + name + '" >> "$LOG"\n')
        code, out, log, lanes = self.run_to_status("inputs", "stage2-final", "webkit1-suites")
        self.assertEqual((code, len(lanes)), (0, 1), out)
        self.assertLess(self.index(log, "pfctl -E"), self.index(log, "acceptance stage2"))
        self.assertLess(self.index(log, "acceptance stage2"), self.index(log, "acceptance webkit1-suites"))
        self.assertLess(self.index(log, "acceptance webkit1-suites"), self.index(log, "pfctl -f /etc/pf.conf"))
        for name in ("stage2-final", "webkit1-suites"):
            self.assertEqual(len(self.after(out, name)), 1)

    def test_the_fresh_users_commands_give_back_their_status(self):
        for facts, want in (("0", 0), ("7", 1)):
            code, out, log, lanes = self.run_to_status("inputs", "stage2-facts", AQUA_OTHER="1", FACTS_STATUS=facts)
            self.assertEqual((code, len(lanes)), (want, 1), out)
            self.assertNotIn("did not report its exit status", out)
            self.assertEqual("electron guest-run: run_facts.py exited 7" in out.splitlines(), facts == "7", out)
        code, out, log, lanes = self.run_to_status("inputs", "stage2-facts", AQUA_OTHER="1", NOT_FRESH="1")
        self.assertEqual((code, lanes), (3, []), out)

    def test_the_facts_run_as_the_fresh_user_from_a_copy_it_can_read(self):
        code, out, log, lanes = self.run_to_status("inputs", "stage2-facts")
        self.assertEqual((code, len(lanes)), (0, 1), out)
        user, facts = self.index(log, "fresh_user ['look'] in /, home /Users/freshprobe"), self.index(log, "run_facts true " + self.marker)
        # nothing is changed for a user that is not the fresh one
        self.assertLess(user, self.index(log, "hdiutil "))
        self.assertLess(user, self.index(log, "pfctl "))
        self.assertIn("home=/Users/freshprobe from=%s" % os.path.realpath(os.path.join(self.dir, "shared")), log[facts])
        self.assertTrue(log[facts].endswith("readable=True"), log[facts])
        self.assertLess(self.index(log, "guest-baseline prepare "), self.index(log, "pfctl -E"))
        self.assertLess(self.index(log, "pfctl -E"), facts)
        self.assertLess(facts, self.index(log, "pfctl -f /etc/pf.conf"))
        # it is as disposable as a keychain of the run's own would be
        self.assertFalse([l for l in log if l.startswith("security ")], log)
        self.assertFalse([l for l in log if l.startswith(("run-probes", "guest-baseline run", "run_panes"))], log)
        lines = out.splitlines()
        self.assertIn("fresh-user: PASS freshprobe", lines)
        self.assertEqual(self.after(out, "stage2-facts"), [{"mode": "lane-stage2-facts", "pf_after_stage2-facts": lanes[0]["pf_before"]}])
        for name in ("shared", "tmp"):
            self.assertEqual(os.listdir(os.path.join(self.dir, name)), [])

    def test_another_user_than_the_fresh_one_stops_the_run(self):
        code, out, log, lanes = self.run_to_status("inputs", "stage2-facts", NOT_FRESH="1")
        self.assertEqual((code, lanes), (3, []), out)
        self.assertIn("electron guest-run: stopped before the lanes: fresh-user: INCOMPLETE the console is vagrant's", out.splitlines())
        self.assertFalse([l for l in log if l.startswith(("run_facts", "hdiutil", "installer", "pfctl", "defaults"))], log)
        self.assertEqual(os.listdir(os.path.join(self.dir, "shared")), [])

    def test_facts_that_died_fail_the_job_and_a_dialog_does_not_stop_them(self):
        code, out, log, _ = self.run_to_status("inputs", "stage2-facts", FACTS_STATUS="124", DIALOGS_STATUS="3")
        self.assertEqual(code, 1)
        self.assertIn("electron guest-run: run_facts.py exited 124", out.splitlines())
        self.assertEqual(len(self.after(out, "stage2-facts")), 1)
        self.index(log, "pfctl -X 4242")

    def test_no_other_selection_asks_for_the_fresh_user(self):
        out, log, _ = self.run_guest("inputs", "session")
        self.assertNotIn("fresh-user", out)
        self.assertFalse([l for l in log if l.startswith("fresh_user")], log)

    def select(self, text):
        self.write(os.path.join(self.probes, "suites"), text)

    def test_the_file_selects(self):
        self.select("# why\npanes   # these\n")
        out, log, _ = self.run_guest("inputs")
        self.assertIn("electron guest-run: suites selected: panes (the file suites)", out.splitlines())
        self.index(log, "run_panes ")
        self.assertFalse([l for l in log if l.startswith(("run-probes", "guest-baseline run"))], log)
        # arguments come before it
        out, log, _ = self.run_guest("inputs", "session")
        self.index(log, "run-probes session")
        self.assertIn("electron guest-run: suites selected: session (its arguments)", out.splitlines())

    def test_a_selection_it_cannot_follow_is_an_error_and_changes_nothing(self):
        self.select("session\npains\n")
        out, log, lanes = self.refused("inputs")
        self.assertEqual((log, lanes), ([], []))
        self.assertIn("error: no suite is named pains; there are: stage0 ", out)
        out, log, _ = self.refused("inputs", "panes", "-x")
        self.assertEqual(log, [])
        self.assertIn("error: no suite is named -x", out)
        os.unlink(os.path.join(self.probes, "suites"))
        out, log, _ = self.refused("inputs")
        self.assertEqual(log, [])
        self.assertIn("error: no file ", out)

    def refused(self, *args):
        code, out, log, lanes = self.run_to_status(*args)
        self.assertEqual(code, 2, out)
        return out, log, lanes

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
