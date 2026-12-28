# platform: host-agnostic -- python3; GUEST_PYTHON also runs what the guest runs under its own python 2.7
# spec: electron/tests/probes/selection.py, judge.py, guest-lanes.sh, guest-prepare.sh -- one file selects, a name nobody knows
#       changes nothing, and what was selected and not judged to pass fails the job
import importlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
PANES = os.path.join(HERE, os.pardir, "panes")
STAGE2 = os.path.join(HERE, os.pardir, "stage2")
sys.path[:0] = [HERE, PANES]
import selection  # noqa: E402
import test_verify as probes  # noqa: E402
import test_verify_panes as panes  # noqa: E402
import run_panes  # noqa: E402
import fresh_user  # noqa: E402
sys.path.insert(1, os.path.join(HERE, os.pardir, "stage2"))
import run_facts  # noqa: E402

PYTHON = os.environ.get("GUEST_PYTHON", sys.executable)
NODE_VERIFY = """import sys
said = [l for l in open(sys.argv[1]) if "NODE-PROBE " in l]
halves = [half for half in ("before-login", "session") if [l for l in said if half in l]]
print("node: PASS" if len(halves) == 2 else "node: INCOMPLETE only %s" % halves)
sys.exit(0 if len(halves) == 2 else 1)
"""


def probe_lines(*more):
    reports = [probes.ALIVE, probes.session(), probes.bridge(), probes.context(), probes.sync(), probes.storage(),
               probes.sandbox()] + probes.alternatives() + [probes.LANE, probes.SERVER, probes.LANE_SUITES] + probes.BASELINE
    return ["ELECTRON-PROBE " + json.dumps(one) for one in reports + list(more)]


FILTERED = ["ELECTRON-PROBE " + json.dumps(probes.LANE)]
AFTER_PANES, AFTER_NODE = (["ELECTRON-PROBE " + json.dumps(one)] for one in (probes.LANE_PANES, probes.LANE_NODE))
HALVES = FILTERED + ["NODE-PROBE before-login", "NODE-PROBE session"] + AFTER_NODE
MADE = {}


def pane_reports():
    """{"MODE:VARIANT": report} of every run run_panes.py plans, each a good one."""
    if not MADE:
        good = {"p0": panes.p0(), "p2a": panes.p2a(), "p2b": panes.p2b(), "p3": panes.p3(), "p4": panes.p4(), "p7": panes.p7(),
                "p8": panes.p8(), "rate": panes.VerdictTest("test_rate").rate()}
        MADE.update(("%s:%s" % (mode, variant), dict(good[mode], variant=variant)) for mode, variant, _ in run_panes.RUNS)
    return dict(MADE)


def pane_lines(leave=(), **change):
    """The lane's lines and those reports, but not those LEAVE names. CHANGE: p7_spi=REPORT, in the place of one."""
    made = pane_reports()
    made.update((name.replace("_", ":").replace("other:layers", "other-layers"), one) for name, one in change.items())
    return FILTERED + [line for name, one in made.items() if name not in leave for line in panes.vp.pieces(one)] + AFTER_PANES


def facts_test():
    """Stage 2's test_verify, by its whole name: the probes have one too."""
    around = [STAGE2, os.path.join(HERE, os.pardir, os.pardir, os.pardir)]
    sys.path[:0] = around
    try:
        return importlib.import_module("electron.tests.stage2.test_verify")
    finally:
        for one in around:
            sys.path.remove(one)


def fact_lines(**change):
    """The lane's lines and a report for every run of rows.RUNS, each a good one but for those CHANGE names."""
    facts = facts_test()
    return [facts.lines([])[0]] + FILTERED + [facts.rows.gaps_line(facts.rows.GAPS)] + [l for one in facts.reports(**change) for l in facts.rows.pieces(one)] + facts.lines([])[-1:]


def unfiltered(lines):
    """LINES of a run whose packet filter was off."""
    off = json.loads(json.dumps(probes.LANE))
    off["pf_before"]["enabled"] = off["pf_after"]["enabled"] = False
    return ["ELECTRON-PROBE " + json.dumps(off) if line == FILTERED[0] else line for line in lines]


def stage1_lines(lane):
    return ["ELECTRON-PROBE " + json.dumps(one) for one in probes.VerifyTest("test_stage1_judges_each_part").stage1(lane)]


# every run of the panes at its limit
ALL_PANES = str(run_panes.whole(run_panes.RUNS))


class Case(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-selection.")
        self.addCleanup(shutil.rmtree, self.dir)
        # as build/build-electron-probes.sh lays it out
        self.probes = os.path.join(self.dir, "probes")
        os.makedirs(os.path.join(self.probes, "panes"))
        for name in ("selection.py", "judge.py", "guest_log.py", "guest-lanes.sh", "guest-prepare.sh", "verify.py", "fresh_user.py"):
            if os.path.exists(os.path.join(HERE, name)):
                shutil.copy(os.path.join(HERE, name), self.probes)
        for name in ("verify_panes.py", "run_panes.py"):
            shutil.copy(os.path.join(PANES, name), os.path.join(self.probes, "panes"))
        os.mkdir(os.path.join(self.probes, "stage2"))
        for name in ("verify.py", "rows.py", "allowed-gaps.json"):
            shutil.copy(os.path.join(STAGE2, name), os.path.join(self.probes, "stage2"))
        shutil.copy(os.path.join(HERE, "..", "..", "..", "components", "aquawebkit", "version"),
                    os.path.join(self.probes, "aquawebkit-version"))
        expected = os.path.join(self.probes, "baseline", "check", "expected")
        os.makedirs(expected)
        shutil.copy(os.path.join(HERE, "..", "..", "..", "tests", "electron", "expected", "checks.tsv"), expected)
        shutil.copy(os.path.join(HERE, "..", "baseline", "bound.py"), os.path.join(self.probes, "baseline"))
        self.select("stage0\n")
        self.kept = os.path.join(self.dir, "node-before-login.log")
        self.env = dict(os.environ, PYTHON=PYTHON, RECAULK_ELECTRON_PROBES="true", NODE_PREPARE_LOG=self.kept,
                        GUEST_MARKER=self.write("marker", "#!/bin/sh\n"), TMPDIR=self.dir)

    def write(self, name, text):
        path = os.path.join(self.dir, name)
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, 0o755)
        return path

    def select(self, text):
        self.write(os.path.join("probes", "suites"), text)

    def node_programs(self, guest='#!/bin/sh\necho "NODE-PROBE $1"\n'):
        os.mkdir(os.path.join(self.probes, "node"))
        self.write(os.path.join("probes", "node", "guest-node.sh"), guest)
        self.write(os.path.join("probes", "node", "verify.py"), NODE_VERIFY)

    def run_it(self, *command, **env):
        p = subprocess.Popen(list(command), cwd=self.dir, env=dict(self.env, **env), stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, universal_newlines=True)
        out, err = p.communicate()
        return p.returncode, out, err


class SelectionTest(Case):
    def plan(self, *names):
        return self.run_it(PYTHON, os.path.join(self.probes, "selection.py"), "plan", *names)

    def said(self, *names):
        code, out, err = self.plan(*names)
        self.assertEqual(code, 0, err)
        script = out + '\necho "$selected|$selected_by|$probes|$baseline|$stage1|$panes|$node|$stage2|$fresh"'
        return self.run_it("sh", "-c", script)[1].rstrip("\n").split("|")

    ALL = "selftest session bridge-world context-bridge sync-path storage storage-named storage-identified sandbox"

    def test_what_each_selection_runs(self):
        self.node_programs()
        for text, want in (("stage0", [self.ALL, "1", "", "", ""]),
                           ("stage1-before", [self.ALL, "1", "stage1-before", "", ""]),
                           ("stage1-final # why", [self.ALL, "1", "stage1-final", "", ""]),
                           ("panes", ["", "", "", ALL_PANES, ""]),
                           ("node", ["", "", "", "", "1"]),
                           ("# a comment\nstage0\npanes\n", [self.ALL, "1", "", "990", ""]),
                           ("stage0 stage1-final", [self.ALL, "1", "stage1-final", "", ""]),
                           ("panes node", ["", "", "", ALL_PANES, "1"]),
                           ("session selftest session panes", ["selftest session", "", "", ALL_PANES, ""])):
            self.select(text)
            got = self.said()
            self.assertEqual(got[1:], ["the file suites"] + want + ["", ""], text)
        self.select("panes")
        self.assertEqual(self.said("stage0"), ["stage0", "its arguments", self.ALL, "1", "", "", "", "", ""])
        self.assertEqual(self.said("stage2-facts"), ["stage2-facts", "its arguments", "", "", "", "", "", "1800", "1"])

    def test_acceptance_deadlines(self):
        # Exercise the shipped wrappers without running a guest program.
        self.write("probes/baseline/bound.py",
                   'import os, sys\nassert sys.argv[1] == os.environ["SECONDS_EXPECTED"]\nsys.exit(124)\n')
        for script, name, seconds, args in (
                ("stage2/guest-stage2.sh", "stage2-final", "4500", []),
                ("baseline/guest-webkit1-suites.sh", "webkit1-suites", "1500", ["prepared"])):
            wrapper = os.path.join(self.probes, script)
            shutil.copy(os.path.join(HERE, "..", script), wrapper)
            run = subprocess.run(["sh", wrapper] + args, env=dict(self.env, SECONDS_EXPECTED=seconds),
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
            self.assertEqual(run.returncode, 124, run.stdout)
            self.assertIn(name + ": INCOMPLETE exceeded " + seconds + " seconds", run.stdout)
            self.assertNotIn("STAGE2-FINAL completed", run.stdout)

    def test_acceptance_bounds(self):
        names = ("stage2-final", "webkit1-suites")
        code, out, err = self.plan(*names)
        self.assertEqual((code, err), (0, ""))
        for entry in ("final='4500'", "webkit1='1500'", "fresh='1'"):
            self.assertIn(entry, out)
        for extra in ("panes", "node", "stage2-facts"):
            self.assertEqual(self.plan(*(names + (extra,)))[0], 2)

    def test_what_needs_the_fresh_user_shares_no_run_with_what_does_not(self):
        self.node_programs()
        for other in ("stage0", "panes", "node", "session"):
            code, out, err = self.plan(other, "stage2-facts")
            self.assertEqual((code, out), (2, ""))
            self.assertIn("error: stage2-facts runs as the fresh user, and cannot share a run with %s" % other, err)

    def test_what_it_refuses(self):
        self.node_programs()
        for text, why in (("stage0 pains", "error: no suite is named pains; there are: stage0 stage1-before stage1-final panes node stage2-facts stage2-final webkit1-suites selftest session\n"),
                          # no verdict of theirs can be PASS without session's report, or stage 0's
                          ("sandbox", "error: no suite is named sandbox"), ("baseline", "error: no suite is named baseline"),
                          ("stage1-final panes", "error: stage1-final panes may take 7200 s, and the job has room for 6300"),
                          ("stage0; x", "error: no suite is named stage0;"),
                          ("# nothing\n", "error: the file suites names nothing"),
                          ("stage1-before stage1-final", "error: stage1-before and stage1-final cannot share a run"),
                          ("stage0 node", "error: stage0 node may take 9510 s, and the job has room for 6300")):
            self.select(text)
            code, out, err = self.plan()
            self.assertEqual((code, out), (2, ""), text)
            self.assertIn(why, err)
        os.unlink(os.path.join(self.probes, "suites"))
        code, out, err = self.plan()
        self.assertEqual((code, out), (2, ""))
        self.assertIn("error: no file ", err)

    def test_node_without_its_programs_is_refused(self):
        for made in ((), ("guest-node.sh",)):
            for name in made:
                os.makedirs(os.path.join(self.probes, "node"))
                self.write(os.path.join("probes", "node", name), "")
            code, out, err = self.plan("node")
            self.assertEqual((code, out), (2, ""))
            self.assertIn("error: node is selected and its programs are not in this build: no ", err)

    def stage2_programs(self):
        for name in ("facts-a.app/Contents/MacOS/facts.dylib", "facts-b.app/Contents/MacOS/facts.dylib", "poster", "js/world-preload.js"):
            path = os.path.join(self.probes, "stage2", *name.split("/"))
            if not os.path.isdir(os.path.dirname(path)):
                os.makedirs(os.path.dirname(path))
            open(path, "w").close()
            yield name

    def test_the_job_stops_when_the_build_lacks_stage_2s_programs(self):
        self.select("stage2-facts")
        output = PYTHON, os.path.join(self.probes, "selection.py"), "output"
        for _ in self.stage2_programs():
            pass
        self.assertEqual(self.run_it(*output)[0], 0)
        for name in self.stage2_programs():
            os.unlink(os.path.join(self.probes, "stage2", *name.split("/")))
            code, out, err = self.run_it(*output)
            self.assertEqual((code, out), (2, ""))
            self.assertIn("error: stage2-facts is selected and its programs are not in this build: no ", err)
            self.assertIn(name, err)
            list(self.stage2_programs())

    def test_what_the_job_is_told(self):
        self.node_programs()
        list(self.stage2_programs())
        for text, node, fresh in (("stage0\npanes", "false", "false"), ("panes node", "true", "false"), ("stage2-facts", "false", "true")):
            self.select(text)
            code, out, err = self.run_it(PYTHON, os.path.join(self.probes, "selection.py"), "output")
            self.assertEqual((code, out), (0, "names=%s\nnode=%s\nfresh=%s\n" % (" ".join(text.split()), node, fresh)), err)
        self.select("nodes")
        self.assertEqual(self.run_it(PYTHON, os.path.join(self.probes, "selection.py"), "output")[:2], (2, ""))

    def test_this_branchs_selection_can_be_followed(self):
        # a wrong name is found here, by the build job, and not in the guest
        p = subprocess.Popen([sys.executable, "-B", os.path.join(HERE, "selection.py"), "output"], stdout=subprocess.PIPE,
                             universal_newlines=True)
        self.assertTrue(p.communicate()[0].startswith("names="))
        self.assertEqual(p.returncode, 0)


class TimeTest(unittest.TestCase):
    """The seconds selection.py counts are the bounds the scripts hold themselves to."""

    def source(self, *path):
        with open(os.path.join(HERE, os.pardir, *path)) as f:
            return f.read()

    def number(self, pattern, *path):
        found = re.findall(pattern, self.source(*path))
        self.assertEqual(len(found), 1, (pattern, path, found))
        return int(found[0])

    def test_each_is_its_scripts_own(self):
        self.assertEqual(selection.FINAL, self.number(r"limit=(\d+)", "stage2", "guest-stage2.sh"))
        self.assertEqual(selection.WEBKIT1, self.number(r"limit=(\d+)", "baseline", "guest-webkit1-suites.sh"))
        watchdog = self.number(r'WATCHDOG="\$\{PROBE_WATCHDOG:-(\d+)\}"', "probes", "run-probes.sh")
        alone = [mode for mode in selection.verify.RULES if not mode.startswith("storage")]
        storage = len(selection.verify.RULES) - len(alone)
        self.assertEqual((len(alone), storage), (6, 3))
        legs, = re.findall(r"for leg in ([^;]*);", self.source("probes", "run-probes.sh"))
        # and the one that cleans up after them
        self.assertEqual(self.source("probes", "run-probes.sh").count("--leg clean "), 1)
        self.assertEqual(selection.PROBES, watchdog * (len(alone) + storage * (len(legs.split()) + 1)))
        self.assertEqual(selection.SUITES, self.number(r'BUDGET="\$\{BASELINE_BUDGET:-(\d+)\}"', "baseline", "guest-baseline.sh"))
        self.assertEqual(selection.STAGE1, self.number(r'BUDGET="\$\{STAGE1_BUDGET:-(\d+)\}"', "baseline", "guest-stage1.sh") +
                         self.number(r"BASELINE_BUDGET=(\d+)", "probes", "guest-run.sh"))
        self.assertEqual(selection.PANES, run_panes.whole(run_panes.RUNS))
        self.assertGreaterEqual(selection.PANES_LEAST, run_panes.whole(run_panes.RUNS[:10]))
        self.assertEqual(selection.BOUNDS["before-login"], self.number(r"NODE_PREPARE_BOUND:-(\d+)", "probes", "guest-prepare.sh"))
        self.assertEqual(selection.BOUNDS["session"], self.number(r'bound\.py" (\d+) sh', "probes", "guest-run.sh"))

    def test_final_success_path_has_room_for_setup(self):
        import final_loader
        import run_final
        # Both store sequences have seed, hold, clear and again. A
        # successful peer runs entirely inside the holder's interval.
        engine = self.number(
            r"\n    alarm\((\d+)\);", "unit", "engine.m")
        cells = self.number(r"end = time.time\(\) \+ (\d+)", "stage2", "final_fixtures.py")
        launch = final_loader.LAUNCH_SECONDS
        refusals = sum(map(len, final_loader.REFUSALS.values()))
        used = (sum(run_final.LIMITS.values()) + launch + refusals * final_loader.REFUSAL_SECONDS
                + 4 * (engine + launch) + 6 * launch + cells)
        self.assertLessEqual(used + 120, selection.FINAL)

    def test_a_unit_program_may_use_every_limit_of_its_own(self):
        """guest-stage1.sh stops none before its cases' own alarms would, in each of run-unit.sh's runs of it."""
        limits = dict((name, int(seconds)) for name, seconds in re.findall(
            r"([a-z_-]+):(\d+)", re.findall(r"\nUNITS='([^']*)'", self.source("baseline", "guest-stage1.sh"))[0]))
        self.assertEqual(tuple(limits), selection.verify.STAGE1_UNITS)
        # run-unit.sh waits up to 50 times 0.2 s for the server
        self.assertIn("[ $n -lt 50 ]; do", self.source("unit", "run-unit.sh"))
        server, = re.findall(r"\n +([a-z_|-]+)\)\n +start_server", self.source("unit", "run-unit.sh"))
        self.assertEqual(re.findall(r'case "\$name" in ([a-z_|-]+)\) runs=asked ;; \*\) runs=\'at-once a-turn-late\'', self.source("unit", "run-unit.sh")),
                         ["host|engine-wk|wk_bridge|wk_loads|wk_panels"])
        for name, limit in limits.items():
            source = self.source("unit", name.replace("-wk", "") + ".m")
            alarm = r"\n    if \(gOn == ON_WK && !storage\) alarm\((\w+)\);" if name.endswith("-wk") else r"\n    alarm\((\w+)\);"
            seconds, cases = re.findall(alarm, source), 1
            self.assertEqual(len(seconds), 1, name)
            if seconds == ["kChildSeconds"]:  # each case is a child of its own
                seconds = re.findall(r"kChildSeconds = (\d+)", source)
                listed, = re.findall(r"\bkCases\[\] = \{(.*?)\};", source, re.S)
                cases = len(re.findall(r'\{"[\w-]+", @|(?<!@)"[\w-]+"(?=[,}]|$)', listed))
                self.assertEqual(cases, {"window_race": 11, "download_race": 4}[name])
            worst = (int(seconds[0]) * cases + (10 if name in server.split("|") else 0)) * (1 if name in ("host", "engine-wk") else 2)
            self.assertGreaterEqual(limit, worst, name)
        # G1, run 51867871824: a pass took up to 127 s from its line to the next. The final lane makes 18 at the most
        budget = self.number(r'BUDGET="\$\{STAGE1_BUDGET:-(\d+)\}"', "baseline", "guest-stage1.sh")
        self.assertLessEqual(sum(limits.values()) + (8 + 5 + 5) * 127, budget)

    def test_the_facts_are_ended_at_the_seconds_counted_for_them(self):
        self.assertEqual(selection.STAGE2, run_facts.LANE)
        self.assertGreaterEqual(selection.STAGE2, run_facts.whole(run_facts.rows.RUNS))
        self.assertIn('"$HERE/baseline/bound.py" "$stage2" "$PYTHON" "$HERE/stage2/run_facts.py"', self.source("probes", "guest-run.sh"))

    def test_the_panes_get_what_the_others_leave_and_never_more_than_they_can_use(self):
        for names, want in ((["panes"], selection.PANES), (["panes", "session"], selection.PANES),
                            (["stage0", "panes"], selection.ROOM - selection.PROBES - selection.SUITES), (["stage0"], 0)):
            self.assertEqual(selection.plan(names, "a test")["panes"], want)

    def test_the_job_holds_the_longest_selection(self):
        with open(os.path.join(HERE, "..", "..", "..", ".github", "workflows", "release.yml")) as f:
            minutes, = re.findall(r"timeout-minutes: \$\{\{ inputs\.electron_probes && (\d+) \|\|", f.read())
        # G1, run 51867871824: 549 s to its first probe line, and 71 s of installs in guest-run.sh
        self.assertGreaterEqual(int(minutes) * 60 - selection.ROOM, 549 + 71)


class LanesTest(Case):
    """guest-lanes.sh with a stand-in for guest-run.sh, which prints a run's log; what judges it is real."""

    def lanes(self, names, lines, status=0, **env):
        self.write("log-lines", "".join(line + "\n" for line in lines))
        selected = "electron guest-run: suites selected: %s (the file suites)" % names if names else "nothing"
        self.write(os.path.join("probes", "guest-run.sh"),
                   "#!/bin/sh\necho '%s'\necho \"inputs $*\"\ncat '%s'\necho to-stderr >&2\nexit %d\n" % (
                       selected, os.path.join(self.dir, "log-lines"), status))
        code, out, err = self.run_it("sh", os.path.join(self.probes, "guest-lanes.sh"), "inputs", **env)
        self.assertEqual(err, "")
        self.assertIn("to-stderr", out)
        self.assertIn("inputs inputs", out)
        found = [l[len("electron judge: "):] for l in out.splitlines() if l.startswith("electron judge: ")]
        # the verdicts are the end of the log
        self.assertEqual(out.splitlines()[-len(found):], ["electron judge: " + l for l in found])
        self.assertEqual(code, 0 if found[-1].split(" (")[0] in ("PASS", "PASS WITH GAPS", "PASS WITH BLOCKS") else 1, out)
        return found

    def test_each_selection_passes_on_its_own_verifier(self):
        self.node_programs()
        halves = HALVES
        self.assertEqual(self.lanes("stage0", probe_lines()), ["stage0: PASS", "PASS"])
        self.assertEqual(self.lanes("panes", pane_lines()), ["panes: PASS", "PASS"])
        self.assertEqual(self.lanes("node", halves), ["node: PASS", "PASS"])
        # every single mode that can be selected has a verdict of its own
        for mode in selection.MODES:
            only = [l for l in probe_lines() if '"mode": "%s"' % mode in l]
            self.assertEqual(self.lanes(mode, FILTERED + only), [mode + ": PASS", "PASS"])
        found = self.lanes("stage0 stage1-before panes node", probe_lines() + stage1_lines("stage1-before") + pane_lines()[1:] + halves[1:])
        self.assertEqual(found[0], "stage0: PASS")
        self.assertTrue(found[1].startswith("stage1-before: PASS (stage1-before: "), found)
        self.assertEqual(found[2:], ["panes: PASS", "node: PASS", "PASS"])

    def test_acceptance_lanes(self):
        names = "stage2-final webkit1-suites"
        self.select(names)
        check = os.path.join(self.probes, "baseline", "check", "expected")
        os.makedirs(check, exist_ok=True)
        shutil.copy(os.path.join(HERE, "../../../tests/electron/expected/checks.tsv"), check)
        self.write("probes/stage2/verify_final.py", 'print("stage2-final: PASS WITH BLOCKS (cap:node-keychain: signing)")')
        lines = [facts_test().lines([])[0]] + FILTERED
        for name in names.split():
            lines.append("ELECTRON-PROBE " + json.dumps({"mode": "lane-" + name, "pf_after_" + name: probes.LANE["pf_before"]}))
        run = probes.baseline(1, {"11-web-contents\ta failed load reports the failure": "FAIL"}, mode="webkit1-suites", exit=1)
        def last(log):
            return self.lanes(names, log, RECAULK_FRESH_LANE="true")[-1]
        self.assertEqual(last(lines), "INCOMPLETE")
        lines.append("ELECTRON-PROBE " + json.dumps(run))
        self.assertEqual(last(lines), "INCOMPLETE")
        lines.append('ELECTRON-PROBE {"mode":"webkit1-done","exit":0}')
        self.assertEqual(last(lines), "PASS WITH BLOCKS (cap:node-keychain: signing)")
        self.assertEqual(last(lines[1:]), "INCOMPLETE")
        self.assertEqual(last(unfiltered(lines)), "FAIL")
        self.assertEqual(last(lines + [lines[-1]]), "INCOMPLETE")

    def test_the_facts_need_their_verdict_their_filter_and_the_fresh_user(self):
        fresh = dict(RECAULK_FRESH_LANE="true")
        self.select("stage2-facts")
        self.assertEqual(self.lanes("stage2-facts", fact_lines(), **fresh)[0], "stage2-facts: PASS")
        self.assertEqual(self.lanes("stage2-facts", fact_lines(), **fresh)[-1], "PASS")
        self.assertIn("fresh-user: PASS freshprobe, uid 791, standard, made by this run and logged in to Aqua",
                      self.lanes("stage2-facts", fact_lines(), **fresh))
        found = self.lanes("stage2-facts", fact_lines(f9=None), **fresh)
        self.assertEqual((found[0], found[-1]), ("stage2-facts: INCOMPLETE F9", "INCOMPLETE"))
        # an allowed gap is told to the very end, and is no pass of anything else
        gaps = fact_lines(f15=facts_test().never_began("popup"))
        self.assertEqual([line for line in self.lanes("stage2-facts", gaps, **fresh) if "GAPS" in line],
                         ["stage2-facts: PASS WITH GAPS (F15: popup never began)", "PASS WITH GAPS (F15: popup never began)"])
        self.assertEqual(self.lanes("stage2-facts", gaps[1:], **fresh)[-1], "INCOMPLETE")
        self.assertEqual(self.lanes("stage2-facts", unfiltered(gaps), **fresh)[-1], "FAIL")
        self.assertEqual(self.lanes("stage2-facts", gaps, status=1, **fresh)[-1], "FAIL")
        # a gap is on the list the log ran with, and on the one beside the verifier
        without = [line for line in gaps if not line.startswith(facts_test().rows.GAPS_MARK)]
        self.assertEqual(self.lanes("stage2-facts", without, **fresh)[-1], "INCOMPLETE")
        os.unlink(os.path.join(self.probes, "stage2", "allowed-gaps.json"))
        self.assertEqual(self.lanes("stage2-facts", gaps, **fresh)[-1], "INCOMPLETE")
        found = self.lanes("stage2-facts", fact_lines()[1:], **fresh)
        self.assertIn("fresh-user: INCOMPLETE no report", found)
        self.assertEqual(found[-1], "INCOMPLETE")
        found = self.lanes("stage2-facts", fact_lines()[:-1], **fresh)
        self.assertIn("network filter: INCOMPLETE no report: pf_after_stage2-facts", found)
        self.assertEqual(found[-1], "INCOMPLETE")
        self.assertEqual(self.lanes("stage2-facts", unfiltered(fact_lines()), **fresh)[-1], "FAIL")
        said = "electron guest-run: stopped before the lanes: fresh-user: INCOMPLETE the console is vagrant's"
        why = "stage2-facts: INCOMPLETE stopped before the lanes: fresh-user: INCOMPLETE the console is vagrant's"
        self.assertEqual(self.lanes("stage2-facts", [said], status=3, **fresh), [why, "fresh-user: INCOMPLETE no report", "INCOMPLETE"])

    def test_what_needs_the_fresh_user_waits_for_the_step_that_logs_it_in(self):
        self.write(os.path.join("probes", "guest-run.sh"), "#!/bin/sh\necho ran\n")
        self.select("stage2-facts")
        code, out, _ = self.run_it("sh", os.path.join(self.probes, "guest-lanes.sh"), "inputs")
        self.assertEqual((code, out), (0, "electron guest-lanes: stage2-facts runs as the fresh user, once the job has logged that in: nothing ran\n"))
        # and what does not need it never runs there
        self.select("stage0")
        code, out, _ = self.run_it("sh", os.path.join(self.probes, "guest-lanes.sh"), "inputs", RECAULK_FRESH_LANE="true")
        self.assertEqual((code, out), (1, "electron guest-lanes: stage0 does not run as the fresh user: nothing ran\n"))

    def test_a_missing_verdict_is_never_a_pass(self):
        self.node_programs()
        for names, lines, first in (
                ("stage0", [], "stage0: INCOMPLETE"), ("stage0", probe_lines()[:-1], "stage0: INCOMPLETE"),
                ("stage1-final", probe_lines(), "stage1-final: INCOMPLETE"),
                ("stage1-final", probe_lines() + stage1_lines("stage1-before"), "stage1-final: INCOMPLETE"),
                ("panes", FILTERED, "panes: INCOMPLETE"), ("node", FILTERED + ["NODE-PROBE session"], "node: INCOMPLETE only"),
                ("panes", pane_lines()[:1] + pane_lines()[2:], "panes: INCOMPLETE")):
            found = self.lanes(names, lines)
            self.assertTrue(found[0].startswith(first), (names, found))
            self.assertEqual(found[-1], "INCOMPLETE", (names, found))
        self.assertEqual(self.lanes("", probe_lines()), ["INCOMPLETE the log names no selection"])

    def test_every_planned_pane_run_must_have_reported(self):
        planned = ["%s:%s" % (mode, variant) for mode, variant, _ in run_panes.RUNS]
        self.assertEqual(self.lanes("panes", pane_lines()), ["panes: PASS", "PASS"])
        for name in planned:
            found = self.lanes("panes", pane_lines([name]))
            self.assertEqual((found[0], found[-1]), ("panes: INCOMPLETE no report: %s" % name, "INCOMPLETE"))
        # the runner died after the tenth
        found = self.lanes("panes", pane_lines(planned[10:]))
        self.assertEqual(found[0], "panes: INCOMPLETE no report: %s" % " ".join(planned[10:]))
        for reason in ("crashed: signal 11", "not run: its 40 s do not fit in the 3 s left", "killed: it passed its limit of 40 s"):
            for name in ("p0:plain", "p2a:plain", "p7:spi", "rate:plain"):
                mode, variant = name.split(":")
                short = {"mode": mode, "variant": variant, "status": "incomplete", "reason": reason}
                found = self.lanes("panes", pane_lines(**{name.replace(":", "_"): short}))
                self.assertEqual((found[0], found[-1]), ("panes: INCOMPLETE %s: %s" % (name, reason), "INCOMPLETE"))
        found = self.lanes("panes", pane_lines() + panes.vp.pieces(pane_reports()["p7:plain"]))
        self.assertEqual(found[0], "panes: INCOMPLETE reported 2 times: p7:plain")

    def test_what_a_pane_probe_beside_the_overlay_measured_is_only_told(self):
        secure = dict(panes.p0(secure=panes.ALL), variant="spi")
        self.assertEqual(self.lanes("panes", pane_lines(p0_spi=secure)), ["panes: PASS", "PASS"])

    def test_no_lane_passes_with_the_network_filter_off(self):
        self.node_programs()
        halves = HALVES
        whole = probe_lines() + stage1_lines("stage1-before")
        for names, lines in (("panes", pane_lines()), ("node", halves), ("stage1-before", whole), ("stage0", probe_lines()),
                             ("session", FILTERED + [l for l in probe_lines() if '"mode": "session"' in l])):
            found = self.lanes(names, unfiltered(lines))
            self.assertFalse([l for l in found if "PASS" in l], (names, found))
            self.assertIn("network filter: FAIL pf_before: PF not enabled", found)
            found = self.lanes(names, [l for l in lines if l != FILTERED[0]])
            self.assertFalse([l for l in found if l.split(": ")[-1].startswith("PASS")], (names, found))
            self.assertIn("network filter: INCOMPLETE no report: pf_before pf_after", found)
        # off by the time the upstream suites had run
        after = json.loads(json.dumps(probes.LANE_SUITES))
        after["pf_after_suites"]["enabled"] = False
        lines = ["ELECTRON-PROBE " + json.dumps(after) if '"lane-suites"' in l else l for l in whole]
        self.assertIn("network filter: FAIL pf_after_suites: PF not enabled", self.lanes("stage1-before", lines))

    def test_the_filter_must_last_through_the_panes_and_node(self):
        self.node_programs()
        for name, lines, line in (("panes", pane_lines(), probes.LANE_PANES), ("node", HALVES, probes.LANE_NODE)):
            when, = [key for key in line if key != "mode"]
            for alone, all_lines in ((name, lines), ("stage0 " + name, probe_lines() + lines[1:])):
                off = json.loads(json.dumps(line))
                off[when]["enabled"] = False
                had = "ELECTRON-PROBE " + json.dumps(line)
                self.assertEqual(all_lines.count(had), 1)
                self.assertEqual(self.lanes(alone, all_lines)[-1], "PASS")
                found = self.lanes(alone, ["ELECTRON-PROBE " + json.dumps(off) if l == had else l for l in all_lines])
                self.assertIn("network filter: FAIL %s: PF not enabled" % when, found)
                self.assertIn(name + ": INCOMPLETE the network was not filtered", found)
                self.assertEqual(found[-1], "FAIL")
                # it never got to look
                found = self.lanes(alone, [l for l in all_lines if l != had])
                self.assertIn("network filter: INCOMPLETE no report: %s" % when, found)
                self.assertEqual(found[-1], "INCOMPLETE")

    def test_a_run_stopped_before_its_lanes_is_incomplete_with_the_reason(self):
        said = "electron guest-run: stopped before the lanes: a dialog could not be cleared: SecurityAgent (PID 7)"
        why = "INCOMPLETE stopped before the lanes: a dialog could not be cleared: SecurityAgent (PID 7)"
        self.assertEqual(self.lanes("stage0 panes", [said], status=3), ["stage0: " + why, "panes: " + why, "INCOMPLETE"])
        # any other end of the driver's is still told
        self.assertEqual(self.lanes("panes", [said], status=1)[-2:], ["guest-run.sh: FAIL it exited 1", "FAIL"])
        # and a run that did go on is not excused by the status alone
        self.assertEqual(self.lanes("panes", pane_lines(), status=3)[-1], "FAIL")

    def test_text_that_is_not_ascii_ends_no_verdict(self):
        # under the guest's python 2.7 (GUEST_PYTHON) print cannot write it to a pipe
        self.node_programs()
        said = u"the certificate isn\u2019t valid"
        curly = {"mode": "p0", "variant": "spi", "status": "incomplete", "reason": said}
        found = self.lanes("panes", pane_lines(p0_spi=curly))
        self.assertEqual(found, ["panes: INCOMPLETE p0:spi: the certificate isn\\u2019t valid", "INCOMPLETE"])
        with open(os.path.join(self.probes, "node", "verify.py"), "w") as f:
            f.write("import sys\ngetattr(sys.stdout, 'buffer', sys.stdout).write(b'node: FAIL isn\\xe2\\x80\\x99t\\n')\nsys.exit(1)\n")
        self.assertEqual(self.lanes("node", HALVES)[0], "node: FAIL isn\\u2019t")
        reports = [json.loads(l[len("ELECTRON-PROBE "):]) for l in probe_lines()]
        for one in reports:
            if one["mode"] in ("selftest", "sandbox"):
                one.update(status="incomplete", reason=said)
            if one["mode"] == "session":
                one["checks"] = dict(one["checks"], **{name: {"value": said, "control": True} for name in one["checks"]})
            if one["mode"] == "baseline":
                one["checks"] = dict(one["checks"], **{u"x\t" + said: {"value": "FAIL", "detail": said}})
        found = self.lanes("stage0", ["ELECTRON-PROBE " + json.dumps(one) for one in reports])
        self.assertEqual((found[0].split()[:2], found[-1]), (["stage0:", "FAIL"], "FAIL"))
        # a suite named with it is refused in words
        self.select("p\u0101nes\n")
        code, out, err = self.run_it(PYTHON, os.path.join(self.probes, "selection.py"), "plan")
        self.assertEqual((code, out), (2, ""))
        self.assertIn("error: no suite is named p", err)

    def test_a_lane_that_says_it_needs_no_filter_is_not_held_to_it(self):
        path = os.path.join(self.probes, "selection.py")
        with open(path) as f:
            source = f.read()
        self.assertIn("\nUNFILTERED = ()", source)
        self.write(path, source.replace("\nUNFILTERED = ()", "\nUNFILTERED = ('panes',)"))
        self.assertEqual(self.lanes("panes", unfiltered(pane_lines())), ["panes: PASS", "PASS"])
        self.assertEqual(self.lanes("stage0 panes", unfiltered(probe_lines()) + pane_lines()[1:])[-1], "FAIL")

    def test_one_failure_fails_the_job_beside_a_pass(self):
        lines = pane_lines(p7_plain=panes.p7(parked=panes.parked((1, 1))))[1:]
        found = self.lanes("stage0 panes", probe_lines() + lines)
        self.assertEqual(found[0], "stage0: PASS")
        self.assertTrue(found[1].startswith("panes: FAIL"), found)
        self.assertEqual(found[-1], "FAIL")
        self.assertEqual(self.lanes("stage0", probe_lines(), status=1), ["stage0: PASS", "guest-run.sh: FAIL it exited 1", "FAIL"])

    def test_a_verifier_that_breaks_never_passes(self):
        for source in ("raise SystemExit(0)", "raise ValueError", "print('overlay: PASS')"):
            self.write(os.path.join("probes", "panes", "verify_panes.py"), source)
            found = self.lanes("panes", pane_lines())
            self.assertEqual((found[0].split()[1], found[-1]), ("INCOMPLETE", "INCOMPLETE"), (source, found))

    def test_stage0s_verdict_is_told_and_decides_nothing_unless_selected(self):
        lines = probe_lines()[:-1] + stage1_lines("stage1-before")
        found = self.lanes("stage1-before", lines)
        self.assertTrue(found[0].startswith("stage1-before: PASS"), found)
        self.assertTrue(found[1].startswith("(not selected) stage0: INCOMPLETE"), found)
        self.assertEqual(found[-1], "PASS")
        self.assertEqual(self.lanes("stage0 stage1-before", lines)[-1], "INCOMPLETE")

    def test_a_fetched_log_is_judged_alike(self):
        lines = ["electron guest-run: suites selected: stage0 panes (the file suites)"] + probe_lines() + pane_lines()[1:]
        log = self.write("fetched", "".join("2026-12-25T00:00:00.0000000Z %s\r\n" % l for l in lines))
        code, out, _ = self.run_it(sys.executable, os.path.join(self.probes, "judge.py"), log)
        self.assertEqual((code, out.splitlines()[-3:]),
                         (0, ["electron judge: stage0: PASS", "electron judge: panes: PASS", "electron judge: PASS"]))


class PrepareTest(Case):
    """The half of node that runs before anyone is logged in, in the job's prepare, whose failure would stop the run."""

    def prepare(self, **env):
        code, out, err = self.run_it("sh", os.path.join(self.probes, "guest-prepare.sh"), **env)
        self.assertEqual((code, err), (0, ""))
        return out

    def kept_text(self):
        with open(self.kept) as f:
            return f.read()

    def test_it_keeps_what_the_first_half_said(self):
        self.node_programs()
        self.select("node")
        self.write("node-before-login.log", "an earlier run\n")
        out = self.prepare()
        self.assertEqual(self.kept_text(), "NODE-PROBE before-login\nelectron guest-prepare: guest-node.sh before-login exited 0\n")
        self.assertIn("NODE-PROBE before-login", out)

    def test_it_always_exits_0(self):
        self.node_programs('#!/bin/sh\necho started\n[ -z "${HANG:-}" ] || sleep 60\nexit 7\n')
        self.select("node")
        self.assertIn("before-login exited 7", self.prepare())
        self.assertIn("before-login exited 7", self.kept_text())
        self.assertIn("before-login exited 124", self.prepare(HANG="1", NODE_PREPARE_BOUND="2"))
        self.assertIn("could not write", self.prepare(NODE_PREPARE_LOG=os.path.join(self.dir, "absent", "log")))

    def test_it_does_nothing_unless_it_may_and_node_is_selected(self):
        self.node_programs()
        self.prepare()
        self.select("node")
        self.prepare(GUEST_MARKER=os.path.join(self.dir, "absent"))
        self.prepare(RECAULK_ELECTRON_PROBES="false")
        self.assertFalse(os.path.exists(self.kept))
        self.select("nodes")
        self.assertIn("error: no suite is named nodes", self.prepare())


if __name__ == "__main__":
    unittest.main()
