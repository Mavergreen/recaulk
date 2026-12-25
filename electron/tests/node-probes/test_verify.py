# platform: host-agnostic
# spec: verify.py -- each rule has a made-up log that must not pass, and says so in its own words
import contextlib
import copy
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import verify as v  # noqa: E402

PANEL, TRACKING, DEFAULT = "NSModalPanelRunLoopMode", "NSEventTrackingRunLoopMode", "kCFRunLoopDefaultMode"
MODE = {"panel": PANEL, "menu": TRACKING, "resize": TRACKING, "sheet": DEFAULT}
FROM, TO = 1000, 11000
AROUND = list(range(0, 12001, 50))      # a 50 ms timer from a second before the case to a second after it


def between(times, start, end):
    return [ms for ms in times if start <= ms <= end]


def without(times, start, end):
    return [ms for ms in times if not start <= ms <= end]


def n1(run, case, node=AROUND, reads=None, control=AROUND, mode=None, default=None, sheet=None, **changes):
    inside = lambda ms: FROM <= ms <= TO
    mode = mode or MODE[case]
    sheet = case == "sheet" if sheet is None else sheet
    if default is None:
        default = AROUND if case == "sheet" else without(AROUND, FROM, TO)
    report = {"probe": "n1", "case": "%s:%s" % (run, case), "status": "ok", "program": "aa11", "uv_run_nested": 0,
              "pump": "default" if run == "planted" else "common", "from": FROM, "to": TO, "modes": [DEFAULT, mode],
              "control": [[ms, 1 if inside(ms) else 0, sheet and inside(ms)] for ms in control], "default": default,
              "node": node, "reads": [[ms, ms + 5] for ms in node] if reads is None else reads}
    report.update(changes)
    return report


def planted(case):
    return n1("planted", case) if case == "sheet" else n1("planted", case, node=without(AROUND, FROM, TO))


def n1b(part, waits=(5,) * 300, **changes):
    start = 0 if part == "idle" else 31000
    report = {"probe": "n1b", "case": part, "status": "ok", "pid": 77, "from": start, "to": start + 30000,
              "events": [[start + 100 * n, None if wait is None else start + 100 * n + wait] for n, wait in enumerate(waits)],
              "immediates": 0 if part == "idle" else 180000, "reads": 0 if part == "idle" else 10000}
    report.update(changes)
    return report


SECONDS = [1000 * n for n in range(122)]


def n2(case, node=SECONDS, control=SECONDS, **changes):
    return dict({"probe": "n2", "case": case, "status": "ok", "from": 500, "to": 120500, "node": node, "control": control,
                 "state_held": True}, **changes)


def slow(gap):
    """A 1 s timer with one gap of GAP ms."""
    return SECONDS[:50] + [49000 + gap] + [ms for ms in SECONDS if ms > 49000 + gap]


def n3(case, **changes):
    status, signal, will_quit, quit = v.N3_CASES[case]
    report = {"probe": "n3", "case": case, "status": "ok", "exit": status, "signal": signal, "gone_ms": 400, "waited_ms": 400,
              "will_quit": will_quit or 0, "quit": quit or 0, "crash_reports": [],
              "load": {"views": 2, "prompt_waiting": True, "worker_busy": True, "file": 90, "crypto": 80, "gc": 7}}
    if case == "logout":
        report["logout_answer"] = "NSTerminateLater"
    return dict(report, **changes)


def n4(case, grew=0, minute2=200, **changes):
    """GREW is in MB, and comes at minute 5."""
    report = {"probe": "n4", "case": case, "status": "ok", "from": 0, "to": 600000, "pages_opened": 400, "pages_closed": 400,
              "rss": [[ms, int((minute2 + (grew if ms > 300000 else 0)) * 1024)] for ms in range(0, 600001, 1000)],
              "crash_reports": []}
    if case == "with_node":
        report["work"] = dict((name, {"begun": 500, "done": 500, "bad": 0}) for name in v.N4_WORK)
    return dict(report, **changes)


def n5(case, **changes):
    report = {"probe": "n5", "case": case, "status": "ok", "signal": 11, "waited_ms": 9000}
    report.update({"open_ms": 3000, "relaunch_ms": 8000} if case == "app" else {"held_ms": 9000})
    return dict(report, **changes)


def n6(case, **changes):
    leak = [] if case.endswith(":on") else [7, 40]
    children = dict((name, {"open": [0, 1, 2, 3] + (leak if name != "ordinary" else []), "asked": [3]}) for name in v.N6_CHILDREN)
    return dict({"probe": "n6", "case": case, "status": "ok", "views": 2, "children": children}, **changes)


def n7(case, **changes):
    report = {"probe": "n7", "case": case, "status": "ok", "console_owner": "root" if case == "nobody" else "probe",
              "exit": 0, "stdout": "run-as-node ok\n", "images": ["/usr/lib/libSystem.B.dylib", "/p/node24/lib/libnode.137.dylib"],
              "starts_ms": [160] * 20, "node_starts_ms": [80] * 20}
    if case == "session":
        report.update(denials=[], control_denials=["deny mach-lookup com.apple.windowserver.active"], listed=False,
                      control_listed=True)
    return dict(report, **changes)


def n8(case, **changes):
    return dict({"probe": "n8", "case": case, "status": "ok", "a_reads_own": "read", "b_reads_a": "denied", "b_reads_own": "read",
                 "a_reads_after_change": "read", "node_mode_reads_a": "read", "runtime_before": "aa", "runtime_after": "bb",
                 "copied_launcher_reads_a": "read"}, **changes)


def first(case, runs=None):
    if runs is None:
        ended = {"exit": 0, "signal": None}
        runs = ([dict(ended, closed=closed) for closed in ([0], [1], [2], [0, 1, 2])] if case == "closed_fds" else
                [dict(ended, exit=23) for _ in range(20)] if case == "exit_under_load" else [dict(ended, snapshot_used=False)])
    return {"probe": "first", "case": case, "status": "ok", "runs": runs}


PF = {"enabled": True, "rules": ["@0 block drop all", "@1 pass in quick inet proto tcp from any to any port = 22 no state",
                                 "@2 pass out quick inet proto tcp from any port = 22 to any no state"]}
WEBKIT = {"path": v.probes.WEBKIT_FRAMEWORK + "WebKit", "version": v.probes.AQUA_WEBKIT,
          "mapped_current_version": v.probes.AQUA_WEBKIT_MAPPED}


def guest(case, **changes):
    report = {"probe": "guest", "case": case, "status": "ok", "fresh_user": True, "pf_before": PF, "pf_after": PF,
              "mip": {"installed": False, "disabled": False, "plugins": []}}
    if case == "session":
        report.update(keychain="/tmp/k.keychain", webkit=WEBKIT)
    return dict(report, **changes)


def jitter(case, **changes):
    return dict({"probe": "jitter", "case": case, "status": "ok", "from": FROM, "to": TO, "fires": AROUND}, **changes)


MAKE = {"guest": guest, "jitter": jitter, "first": first, "n1b": n1b, "n2": n2, "n3": n3, "n4": n4, "n5": n5, "n6": n6,
        "n7": n7, "n7b": lambda case: {"probe": "n7b", "case": case, "status": "ok", "daemon_alive": True, "started": True,
                                       "control_started": True}, "n8": n8}


def n1_good(case):
    if case == "idle":
        return {"probe": "n1", "case": case, "status": "ok", "from": 0, "to": 30000, "cpu_ms": 90, "node_after": True,
                "control_ms": 1000, "control_cpu_ms": 950}
    run, _, name = case.partition(":")
    return planted(name) if run == "planted" else n1("real", name)


MAKE["n1"] = n1_good
GOOD = [MAKE[probe](case) for probe, cases in v.CASES.items() for case in cases]


def log(reports):
    return ["2026-12-25T00:00:00.0000000Z %s%s\n" % (v.MARK, json.dumps(report)) for report in reports]


READ = v.read_log(log(GOOD))[0]


def judged(*changed, **options):
    """{probe: (kind, words)} for a good run in which each of CHANGED replaces its case's report."""
    reports, bad = v.read_log(log(changed))
    for name, more in v.read_log(options.get("more", []))[0].items():
        reports.setdefault(name, []).extend(more)
    return dict((probe, (kind, words)) for probe, kind, words in v.judge_run({**READ, **reports}, bad))


def alone(changed):
    """The kind of CHANGED's own probe, when only its cases are in the log."""
    reports, bad = v.read_log(log([changed]))
    same = dict((name, one) for name, one in READ.items() if name[0] == changed["probe"])
    return dict((probe, kind) for probe, kind, _ in v.judge_run({**same, **reports}, bad))[changed["probe"]]


class Case(unittest.TestCase):
    def verdict(self, kind, words, *changed, **options):
        """The changed probe's verdict is KIND and says WORDS; the run's is no better, and no other probe is touched."""
        probe = changed[0]["probe"]
        found = judged(*changed, **options)
        self.assertEqual(kind, found[probe][0], found[probe][1])
        self.assertIn(words, found[probe][1])
        self.assertEqual(kind, found["run A"][0])
        self.assertEqual({"PASS"}, set(kind for name, (kind, _) in found.items() if name not in (probe, "run A")))


class TheLog(Case):
    def test_a_good_run_passes(self):
        found = judged()
        self.assertEqual({"PASS"}, set(kind for kind, _ in found.values()), found)
        self.assertEqual(set(v.CASES) | {"run A"}, set(found))

    def test_every_case_must_be_there_once_and_finished(self):
        for report in GOOD:
            others = [one for one in GOOD if one is not report]
            for made, words in ((others, "no report"), (GOOD + [report], "reported 2 times"),
                                (others + [dict(report, status="timeout", reason="killed")], "did not finish: timeout, killed"),
                                (others + [dict((k, x) for k, x in report.items() if k != "status")], "did not finish")):
                found = dict((probe, (kind, said)) for probe, kind, said in v.judge(log(made)))
                self.assertEqual("INCOMPLETE", found[report["probe"]][0], (report["probe"], report["case"]))
                self.assertIn(words, found[report["probe"]][1])
                self.assertEqual("INCOMPLETE", found["run A"][0])

    def test_an_empty_log(self):
        found = v.judge([])
        self.assertEqual({"INCOMPLETE"}, set(kind for _, kind, _ in found))
        self.assertEqual(len(v.CASES) + 1, len(found))

    def places(self, value, path=()):
        """The path of every key in a report, and of the first item of every list."""
        for key in (value if isinstance(value, dict) else [0] if isinstance(value, list) and value else []):
            yield path + (key,)
            for deeper in self.places(value[key], path + (key,)):
                yield deeper

    def test_no_field_can_be_left_out_or_be_nonsense(self):
        gone = object()
        # what is right there all the same: judge_lane asks only for something true, or for something that is there
        fine = lambda path, nonsense: (path in (("mip", "installed"), ("mip", "plugins")) or
                                       path == ("mip", "disabled") and nonsense is not gone or
                                       path == ("keychain",) and nonsense not in (gone, ""))
        for report in GOOD:
            # the packet filter's own rules are electron/tests/probes/test_verify.py's
            for path in self.places(dict((k, x) for k, x in report.items() if k not in ("probe", "case", "pf_before", "pf_after"))):
                for nonsense in (gone, -1, "", {"no": 1}, [["x"]], [{}]):
                    if nonsense is gone and type(path[-1]) is int or fine(path, nonsense):
                        continue
                    made = copy.deepcopy(report)
                    at = made
                    for key in path[:-1]:
                        at = at[key]
                    if nonsense is gone:
                        del at[path[-1]]
                    else:
                        at[path[-1]] = nonsense
                    kind = alone(made)
                    self.assertNotEqual("PASS", kind, (report["probe"], report["case"], path, nonsense))

    def test_lines_that_cannot_be_read(self):
        good = log(GOOD)
        for line, words in ((v.MARK + '{"probe": "n1", "ca\n', "can't be read"),
                            (v.MARK + '{"probe": "n1", "probe": "n1"}\n', "a key twice"),
                            (v.MARK + '{"probe": "n1", "x": NaN}\n', "(NaN)"),
                            (v.MARK + '{"probe": "n1", "x": 1e999}\n', "(1e999)"),
                            (v.MARK + '{"probe": "n1", "case": "real:drag"}\n', "no such case: n1 real:drag"),
                            (v.MARK + '{"probe": ["n1"], "case": "idle"}\n', "no such case"),
                            (v.MARK + '{"case": "idle"}\n', "no such case")):
            found = v.judge(good + [line])
            self.assertEqual([("log", "INCOMPLETE"), ("run A", "INCOMPLETE")], [one[:2] for one in found[-2:]], line)
            self.assertIn(words, found[-2][2])
        echoed = ["+ echo ELECTRON-NODE-PROBE $line\n", "{\"probe\": \"n1\"}\n"]
        self.assertEqual("PASS", v.judge(good + echoed)[-1][1])

    def test_the_numbers_are_said(self):
        found = judged()
        for probe, words in (("n1", "idle: 0.30% of a CPU"), ("n1", "real:menu: Node 201 fires, gap 50 ms"),
                             ("n1b", "idle 5 and 5 ms, busy 5 and 5 ms"), ("n2", "hidden:free: longest gap 1000 ms"),
                             ("n2", "covered:held: longest gap 1000 ms"), ("n3", "quit: 400 ms, will-quit 1, quit 1"),
                             ("n4", "grew 0.0 MB"), ("n5", "app, relaunch_ms: 8000"), ("n7", "nobody: 160 ms a start, node 80"),
                             ("jitter", "session: the guest's idle 50 ms timer had gaps up to 50 ms")):
            self.assertIn(words, found[probe][1])

    def test_a_judge_that_stumbles_keeps_what_it_found(self):
        def stumble(run, found):
            found.add("FAIL", "seen")
            raise KeyError("x")
        kept = v.JUDGES["n5"]
        v.JUDGES["n5"] = stumble
        try:
            self.assertEqual(("FAIL", "seen; its reports could not be read: KeyError('x')"), judged()["n5"])
        finally:
            v.JUDGES["n5"] = kept

    def test_the_worst_kind_is_the_runs(self):
        fail, view_leak = n4("with_node", crash_reports=["x"]), n4("with_node", grew=60)
        late, long_ = n3("quit", gone_ms=5001), n5("app", open_ms=60001)
        lost = dict(n8("addon"), status="timeout")
        leak = n4("without_node", grew=60)
        for want, changed in (("FAIL", (fail, late, long_, lost)), ("INCOMPLETE", (lost, late, view_leak, leak, long_)),
                              ("INCONCLUSIVE", (late, view_leak, leak, long_)), ("VIEW LEAK", (view_leak, leak, long_)),
                              ("MAINTAINER", (long_,))):
            self.assertEqual(want, judged(*changed)["run A"][0])

    def test_the_program(self):
        for lines, status, last in ((log(GOOD), 0, "run A: PASS"), (log(GOOD[1:]), 1, "run A: INCOMPLETE"), ([], 1, "run A: INCOMPLETE")):
            with tempfile.NamedTemporaryFile("w", suffix=".log") as made, contextlib.redirect_stdout(io.StringIO()) as out:
                made.write("".join(lines))
                made.flush()
                self.assertEqual(status, v.main([made.name]))
            self.assertEqual(last, out.getvalue().splitlines()[-1])
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(2, v.main([]))
        self.assertIn("usage: verify.py LOG", out.getvalue())
        with tempfile.NamedTemporaryFile("w", suffix=".log") as made:
            made.write("nothing\n")
            made.flush()
            ran = subprocess.run([sys.executable, "-B", v.__file__, made.name], stdout=subprocess.PIPE)
        self.assertEqual((1, b"run A: INCOMPLETE"), (ran.returncode, ran.stdout.splitlines()[-1]))

    def test_what_counts_as_a_number(self):
        self.assertEqual([True, True, False, False, False], [v.whole(one) for one in (0, 7, 7.0, True, -1)])
        self.assertEqual([True, True, False, False], [v.number(one) for one in (0, 7.5, True, -1)])
        self.assertEqual([2, 2.5], [v.median([9, 1, 2]), v.median([9, 1, 2, 3])])


class Limits(unittest.TestCase):
    def test_they_are_the_plans(self):
        """A limit changes in two places or not at all."""
        self.assertEqual((0.9, 250, 50, 10000, 2000, 250, 30000, 1.0), (
            v.LATE_SHARE, v.LATE_GAP_MS, v.N1_PERIOD_MS, v.N1_CASE_MS, v.N1_SILENT_MS, v.N1_READ_MS, v.N1_IDLE_MS, v.N1_IDLE_PERCENT))
        self.assertEqual((30000, 50, 100, 10000, 100, 30000, 10000), (
            v.N1B_MS, v.N1B_95TH_MS, v.N1B_MOST_MS, v.N1B_READS, v.N1B_EVENTS, v.N1B_IMMEDIATES, v.N1B_BETWEEN_MS))
        self.assertEqual((120000, 1500, 5000, 30000, 2), (v.N2_MS, v.N2_GAP_MS, v.N3_HANG_MS, v.N3_WAIT_MS, v.N3_VIEWS))
        self.assertEqual((600000, 2, 10, 30000, 20, 51200, 25600, 20, 0.1), (
            v.N4_MS, v.N4_FROM_MINUTE, v.N4_TO_MINUTE, v.N4_MEDIAN_MS, v.N4_SAMPLES, v.N4_GROWTH_KB, v.N4_OVER_CONTROL_KB,
            v.N4_PAGES, v.N4_PAGES_APART))
        self.assertEqual((60000, 20, 100, 20), (v.N5_MOST_MS, v.N7_STARTS, v.N7_SLOWER_MS, v.FIRST_EXITS))


class TheGuest(Case):
    def test_the_lane(self):
        self.verdict("INCOMPLETE", "not a fresh one", guest("session", fresh_user=False))
        self.verdict("INCOMPLETE", "not a fresh one", guest("nobody", fresh_user=False))
        self.verdict("FAIL", "nobody: pf_after: PF not enabled", guest("nobody", pf_after=dict(PF, enabled=False)))
        self.verdict("INCOMPLETE", "no temporary default keychain", guest("session", keychain=None))
        self.verdict("INCOMPLETE", "MIP active", guest("session", mip={"installed": True, "disabled": False}))
        self.verdict("INCOMPLETE", "not the pinned WebKit", guest("session", webkit=dict(WEBKIT, version="9537.78.2")))

    def test_jitter(self):
        self.verdict("INCOMPLETE", "never fired", jitter("session", fires=[]))
        self.verdict("INCOMPLETE", "never fired", jitter("session", fires=[TO + 1]))
        self.verdict("INCOMPLETE", "it lasted 9999 ms", jitter("nobody", to=TO - 1))


class First(Case):
    def test_the_tests_that_may_crash(self):
        runs = first("closed_fds")["runs"]
        self.verdict("INCOMPLETE", "not tried with these closed: [[0, 1, 2]]", first("closed_fds", runs[:3]))
        self.verdict("INCOMPLETE", "not tried with these closed: [[1]]", first("closed_fds", runs[:1] + runs[2:]))
        self.verdict("FAIL", "signal 6", first("closed_fds", runs[:3] + [dict(runs[3], exit=None, signal=6)]))
        self.verdict("FAIL", "status 1,", first("closed_fds", runs[:3] + [dict(runs[3], exit=1)]))
        for case in ("snapshot_garbage", "snapshot_other_release"):
            good = {"exit": 0, "signal": None, "snapshot_used": False}
            self.verdict("FAIL", "signal 6", first(case, [dict(good, exit=None, signal=6)]))
            self.verdict("FAIL", "used the bad snapshot", first(case, [dict(good, snapshot_used=True)]))
            self.verdict("INCOMPLETE", "0 runs, not 1", first(case, []))
        ends = first("exit_under_load")["runs"]
        self.verdict("INCOMPLETE", "19 runs, not 20", first("exit_under_load", ends[1:]))
        self.verdict("FAIL", "status 0,", first("exit_under_load", ends[1:] + [dict(ends[0], exit=0)]))
        self.verdict("FAIL", "it crashed", dict(first("exit_under_load"), status="crashed"))


class N1(Case):
    """One test for each row of "N1's verdict", in its order, in each case."""

    def cases(self, *names):
        for name in names or ("panel", "sheet", "menu", "resize"):
            with self.subTest(name):
                yield name

    def test_uv_run_entered_twice(self):
        for case in self.cases():
            self.verdict("FAIL", "real:%s: uv_run was entered inside" % case, n1("real", case, uv_run_nested=1))
            self.verdict("FAIL", "uv_run was entered inside", dict(planted(case), uv_run_nested=2))
        # whatever else is missing
        self.verdict("FAIL", "uv_run was entered inside", n1("real", "menu", uv_run_nested=1, mode=DEFAULT))
        self.verdict("FAIL", "uv_run was entered inside", {"probe": "n1", "case": "real:menu", "status": "timeout", "uv_run_nested": 1})
        self.verdict("FAIL", "uv_run was entered inside", n1("real", "menu", uv_run_nested=1), n1("planted", "panel"))
        self.verdict("INCOMPLETE", "uv_run_nested is not a count", n1("real", "menu", uv_run_nested="none"))
        self.verdict("FAIL", "uv_run was entered inside", n1("real", "menu"), more=log([n1("real", "menu", uv_run_nested=1)]))

    def test_the_mode_was_never_recorded(self):
        for case in self.cases("panel", "menu", "resize"):
            self.verdict("INCOMPLETE", "%s was never seen" % MODE[case], n1("real", case, mode=DEFAULT))
            # nor is it enough to have been in it before and after
            made = n1("real", case)
            made["control"] = [[ms, 1 - mode, sheet] for ms, mode, sheet in made["control"]]
            self.verdict("INCOMPLETE", "was never seen", made)
        self.verdict("INCOMPLETE", PANEL + " was never seen", n1("real", "panel", mode=TRACKING))
        self.verdict("INCOMPLETE", TRACKING + " was never seen", n1("real", "menu", mode=PANEL))
        # it outranks a silent Node, and a missing control
        self.verdict("INCOMPLETE", "was never seen", n1("real", "menu", mode=DEFAULT, node=[]))
        self.verdict("INCOMPLETE", "was never seen", n1("real", "menu", control=[]))

    def test_the_default_mode_timer_kept_firing(self):
        for case in self.cases("panel", "menu", "resize"):
            self.verdict("INCOMPLETE", "kept firing", n1("real", case, default=AROUND))
            self.verdict("INCOMPLETE", "kept firing", n1("real", case, default=[500, FROM]))
            self.verdict("INCOMPLETE", "never fired, so its silence", n1("real", case, default=[]))

    def test_no_sheet_attached(self):
        self.verdict("INCOMPLETE", "not attached", n1("real", "sheet", sheet=False))
        self.verdict("INCOMPLETE", "not attached", n1("real", "sheet", control=[]))
        made = n1("real", "sheet")
        made["control"][100][2] = False
        self.verdict("INCOMPLETE", "not attached", made)

    def test_node_silent(self):
        for case in self.cases():
            self.verdict("FAIL", "silent for 10000 ms", n1("real", case, node=without(AROUND, FROM, TO)))
            quiet = without(AROUND, 5001, 6999)
            self.verdict("FAIL", "silent for 2000 ms", n1("real", case, node=quiet, reads=[[ms, ms] for ms in quiet]))
            # even with the control late: one fire in it is enough
            self.verdict("FAIL", "silent for 2000 ms", n1("real", case, node=quiet, reads=[[ms, ms] for ms in quiet],
                                                         control=sorted(quiet + [6000])))
        # just under 2 s, with the control late as well
        quiet = without(AROUND, 5001, 6949)
        self.verdict("INCONCLUSIVE", "control was late", n1("real", "panel", node=quiet, control=quiet))
        # the control was as silent: the guest stood still
        quiet = without(AROUND, 5001, 7999)
        self.verdict("INCONCLUSIVE", "control was late", n1("real", "panel", node=quiet, control=quiet))
        # a read that ended is a sign of life; the timer is late all the same
        self.verdict("FAIL", "Node was late", n1("real", "panel", node=quiet, reads=[[ms, ms + 5] for ms in AROUND]))

    def test_node_late(self):
        for case in self.cases():
            gap = without(AROUND, 5001, 5299)      # 300 ms
            self.verdict("FAIL", "Node was late", n1("real", case, node=gap))
            few = [ms for n, ms in enumerate(AROUND) if n % 8]
            self.verdict("FAIL", "Node was late", n1("real", case, node=few))
        at_the_limit = without(AROUND, 5001, 5249)
        self.assertEqual("PASS", judged(n1("real", "panel", node=at_the_limit))["n1"][0])
        over = sorted(without(AROUND, 5001, 5299) + [5251])
        self.verdict("FAIL", "Node was late", n1("real", "panel", node=over))
        # 180 fires of the 200 expected are enough, and 179 are not
        spread = [FROM + 10000 * n // 181 for n in range(1, 181)]
        self.assertEqual("PASS", judged(n1("real", "panel", node=spread, reads=[[ms, ms] for ms in AROUND]))["n1"][0])
        spread = [FROM + 10000 * n // 180 for n in range(1, 180)]
        self.verdict("FAIL", "Node 179 fires", n1("real", "panel", node=spread, reads=[[ms, ms] for ms in AROUND]))
        # late at the case's very start or end
        self.verdict("FAIL", "Node was late", n1("real", "panel", node=without(AROUND, FROM, FROM + 299)))
        self.verdict("FAIL", "Node was late", n1("real", "panel", node=without(AROUND, TO - 299, TO)))

    def test_a_slow_read(self):
        def reads(*pairs):
            began = [one[0] for one in pairs]
            return sorted([[ms, ms + 5] for ms in AROUND if ms not in began] + [list(one) for one in pairs],
                          key=lambda one: one[0])
        for case in self.cases():
            self.verdict("FAIL", "a read was slow", n1("real", case, reads=reads((5000, 5251))))
            self.verdict("FAIL", "a read was slow", n1("real", case, reads=reads((5000, None))))
            # begun before the case, or ended after it
            self.verdict("FAIL", "a read was slow", n1("real", case, reads=reads((FROM - 200, FROM + 100))))
            self.verdict("FAIL", "a read was slow", n1("real", case, reads=reads((TO - 100, TO + 200))))
        for fine in ((5000, 5250), (TO - 200, None), (100, 900), (TO + 50, None), (TO + 50, TO + 900), (FROM - 900, FROM), (TO, TO + 900)):
            self.assertEqual("PASS", judged(n1("real", "panel", reads=reads(fine)))["n1"][0], fine)

    def test_control_late(self):
        for case in self.cases():
            gap = without(AROUND, 5001, 5299)
            few = [ms for n, ms in enumerate(AROUND) if n % 8]
            self.verdict("INCONCLUSIVE", "the control was late", n1("real", case, control=gap))
            self.verdict("INCONCLUSIVE", "the control was late", n1("real", case, control=few))
            self.verdict("INCONCLUSIVE", "the control was late", n1("real", case, control=gap, node=gap))
            self.verdict("INCONCLUSIVE", "the control was late", n1("real", case, control=gap, reads=[[ms, ms + 260] for ms in AROUND]))

    def test_reads_that_were_not_made(self):
        self.verdict("INCOMPLETE", "only 0 reads were begun", n1("real", "menu", reads=[]))
        reads = [[ms, ms] for ms in AROUND]
        kept = [one for one in reads if not FROM <= one[0] <= TO]
        inside = [one for one in reads if FROM <= one[0] <= TO]
        self.verdict("INCOMPLETE", "only 179 reads", n1("real", "menu", reads=sorted(kept + inside[:179])))
        self.assertEqual("PASS", judged(n1("real", "menu", reads=sorted(kept + inside[:180])))["n1"][0])

    def test_the_case_itself(self):
        self.verdict("INCOMPLETE", "it lasted 9999 ms, not 10000", n1("real", "menu", to=TO - 1))
        self.verdict("INCOMPLETE", "pump was in the default modes", n1("real", "menu", pump="default"))
        for name in ("control", "default", "node", "reads"):
            made = n1("real", "menu")
            made[name] = made[name][::-1]
            self.verdict("INCOMPLETE", "%s is not in order" % name, made)
        self.verdict("INCOMPLETE", "reads is not", n1("real", "menu", reads=[[5000, 4999]]))

    def test_the_ends_of_the_window_are_in_it(self):
        for ms in (FROM, TO):
            self.verdict("INCOMPLETE", "kept firing", n1("real", "menu", default=[500, ms]))
            made = n1("real", "sheet")
            made["control"][AROUND.index(ms)][2] = False
            self.verdict("INCOMPLETE", "not attached", made)
        # but a control that fired only as a silence began and ended did not fire during it
        quiet = without(AROUND, 5001, 7999)
        self.verdict("INCONCLUSIVE", "control was late",
                     n1("real", "panel", node=quiet, control=quiet, reads=[[ms, ms] for ms in quiet]))

    def test_what_a_list_may_hold(self):
        for one in (5000, [5000, 1], ["x", 1, False], [5000, 1.5, False], [5000, 2, False], [5000, 1, 0]):
            made = n1("real", "menu")
            made["control"][100] = one
            self.verdict("INCOMPLETE", "control is not a list of [time, mode, sheet]", made)
        for one in (5000, [5000], ["x", 5001], [5000, "x"], [None, 5001]):
            made = n1("real", "menu")
            made["reads"][100] = one
            self.verdict("INCOMPLETE", "reads is not a list of pairs of times", made)
        for one in (100000, [100000], ["x", 5], [100000, "x"]):
            made = n4("with_node")
            made["rss"][100] = one
            self.verdict("INCOMPLETE", "rss is not a list of [time, KB]", made)

    def test_one_case_decides(self):
        self.verdict("FAIL", "real:menu", n1("real", "menu", node=[]), n1("real", "panel", mode=DEFAULT))
        self.verdict("INCOMPLETE", "real:panel", n1("real", "panel", mode=DEFAULT), n1("real", "menu", control=without(AROUND, 5001, 5299)))

    def test_the_planted_run(self):
        """Three FAILs and the sheet's PASS is right, and anything else makes N1 INCOMPLETE."""
        for case in self.cases("panel", "menu", "resize"):
            self.verdict("INCOMPLETE", "planted:%s came out PASS, not FAIL" % case, n1("planted", case))
            self.verdict("INCOMPLETE", "planted:%s came out INCOMPLETE, not FAIL" % case, dict(planted(case), modes=[DEFAULT, DEFAULT]))
            self.verdict("INCOMPLETE", "planted:%s came out INCONCLUSIVE, not FAIL" % case,
                         n1("planted", case, control=without(AROUND, 5001, 5299)))
        self.verdict("INCOMPLETE", "planted:sheet came out FAIL, not PASS", n1("planted", "sheet", node=without(AROUND, FROM, TO)))
        self.verdict("INCOMPLETE", "planted:sheet came out INCOMPLETE, not PASS", n1("planted", "sheet", sheet=False))
        self.verdict("INCOMPLETE", "pump was in the common modes", dict(planted("panel"), pump="common"))
        self.verdict("INCOMPLETE", "different programs", dict(planted("panel"), program="bb22"))
        # the whole of N1: a real case that failed says nothing either, but is not kept quiet
        self.verdict("INCOMPLETE", "real:menu: FAIL", n1("real", "menu", node=[]), n1("planted", "panel"))

    def test_idle(self):
        idle = n1_good("idle")
        self.verdict("FAIL", "used 1.0% of a CPU", dict(idle, cpu_ms=301))
        self.assertEqual("PASS", judged(dict(idle, cpu_ms=300))["n1"][0])
        self.verdict("FAIL", "used 2.0% of a CPU", dict(idle, cpu_ms=600), n1("planted", "panel"))
        self.verdict("FAIL", "used 2.0% of a CPU", dict(idle, cpu_ms=600, node_after=False))
        self.verdict("INCOMPLETE", "did not answer afterwards", dict(idle, node_after=False))
        self.verdict("INCOMPLETE", "busy loop did not show", dict(idle, control_cpu_ms=10))
        self.verdict("INCOMPLETE", "busy loop did not show", dict(idle, control_ms=0))
        self.verdict("INCOMPLETE", "it lasted 29999 ms", dict(idle, to=29999))


class N1b(Case):
    def test_control_missing_or_incomplete(self):
        self.verdict("INCOMPLETE", "idle: only 99 events", n1b("idle", (5,) * 99))
        self.verdict("INCOMPLETE", "busy: only 99 events", n1b("busy", (5,) * 99))
        self.verdict("INCOMPLETE", "299 events in the control and 300", n1b("idle", (5,) * 299))
        self.verdict("INCOMPLETE", "the control lost events", n1b("idle", (5,) * 299 + (None,)))
        self.verdict("INCOMPLETE", "it lasted 29999 ms", n1b("idle", to=29999))
        self.verdict("INCOMPLETE", "it lasted 29999 ms", n1b("busy", to=60999))
        self.verdict("INCOMPLETE", "another process", n1b("idle", pid=78))
        self.verdict("INCOMPLETE", "just before", n1b("busy", **{"from": 29999}))
        self.verdict("INCOMPLETE", "just before", dict(n1b("busy"), to=80000, **{"from": 40001,
                                                      "events": [[40001 + 100 * n, 40006 + 100 * n] for n in range(300)]}))
        self.verdict("INCOMPLETE", "Node was not idle", n1b("idle", immediates=1))
        self.verdict("INCOMPLETE", "Node was not idle", n1b("idle", reads=1))
        # events before or after the 30 s don't count
        self.verdict("INCOMPLETE", "idle: only", n1b("idle", events=[[30001 + n, 30002 + n] for n in range(300)]))
        # it outranks a late probe
        self.verdict("INCOMPLETE", "idle: only", n1b("idle", (5,) * 99), n1b("busy", (200,) * 300))

    def test_control_on_time_probe_late(self):
        self.verdict("FAIL", "busy 51 and 51 ms", n1b("busy", (5,) * 284 + (51,) * 16))
        self.verdict("FAIL", "busy 5 and 101 ms", n1b("busy", (5,) * 299 + (101,)))
        self.verdict("FAIL", "busy 5 and inf ms", n1b("busy", (5,) * 299 + (None,)))
        self.verdict("FAIL", "busy 200", n1b("busy", (200,) * 300, reads=10, immediates=3))
        self.assertEqual("PASS", judged(n1b("busy", (5,) * 285 + (100,) * 15))["n1b"][0])
        self.assertEqual("PASS", judged(n1b("busy", (50,) * 300))["n1b"][0])
        self.assertEqual("PASS", judged(n1b("busy", immediates=30000))["n1b"][0])
        hundred = [[300 * n, 300 * n + 5] for n in range(1, 101)]       # the last at 30000, where the control ends
        for later in (30000, 40000):                                    # and Node busy at once, or 10 s later
            busy = dict(n1b("busy"), to=later + 30000, events=[[a + later, b + later] for a, b in hundred], **{"from": later})
            self.assertEqual("PASS", judged(n1b("idle", events=hundred), busy)["n1b"][0])

    def test_control_late(self):
        for waits in ((5,) * 284 + (51,) * 16, (5,) * 299 + (101,)):
            self.verdict("INCONCLUSIVE", "the control was late", n1b("idle", waits))
            self.verdict("INCONCLUSIVE", "the control was late", n1b("idle", waits), n1b("busy", waits))

    def test_node_not_busy(self):
        self.verdict("INCOMPLETE", "Node was not busy", n1b("busy", reads=9999))
        self.verdict("INCOMPLETE", "Node was not busy", n1b("busy", immediates=29999))


class N2(Case):
    def test_each_row(self):
        for case in ("covered:held", "hidden:held"):
            self.verdict("INCOMPLETE", "the control never fired", n2(case, control=[]))
            self.verdict("INCOMPLETE", "the control never fired", n2(case, control=[120501], node=slow(9000)))
            self.verdict("FAIL", case + ": longest gap 1501 ms", n2(case, node=slow(1501)))
            self.verdict("FAIL", "longest gap 120000 ms", n2(case, node=[]))
            self.verdict("INCONCLUSIVE", "the control was late", n2(case, control=slow(1501)))
            self.verdict("INCONCLUSIVE", "the control was late", n2(case, control=slow(1501), node=slow(9000)))
            self.assertEqual("PASS", judged(n2(case, node=slow(1500), control=slow(1500)))["n2"][0])

    def test_the_state(self):
        self.verdict("INCOMPLETE", "the window was not covered", n2("covered:held", state_held=False))
        self.verdict("INCOMPLETE", "the window was not hidden", n2("hidden:free", state_held=False))
        self.verdict("INCOMPLETE", "it lasted 119999 ms", n2("hidden:held", to=120499))
        self.verdict("INCOMPLETE", "the control never fired", n2("covered:free", control=[]))

    def test_whether_this_guest_naps(self):
        self.assertEqual("App Nap not seen", judged()["n2"][1].split(";")[0])
        for case in ("covered:free", "hidden:free"):
            kind, words = judged(n2(case, node=slow(9000)))["n2"]
            self.assertEqual(("PASS", "App Nap seen without the activity"), (kind, words.split(";")[0]))
            self.assertIn("App Nap seen", judged(n2(case, node=slow(9000), control=slow(1500)))["n2"][1])
            # a guest that was slow for the control too shows no nap
            self.assertEqual("App Nap not seen", judged(n2(case, node=slow(9000), control=slow(9000)))["n2"][1].split(";")[0])
            self.assertEqual("App Nap not seen", judged(n2(case, node=slow(1500)))["n2"][1].split(";")[0])


class N3(Case):
    def test_each_ending(self):
        for case, (status, signal, will_quit, quit) in v.N3_CASES.items():
            with self.subTest(case):
                self.verdict("FAIL", case + ": status 0,", n3(case, exit=0, signal=None))
                self.verdict("FAIL", "signal 11", n3(case, exit=None, signal=11))
                self.verdict("FAIL", "it crashed", n3(case, crash_reports=["probe_2026-12-25.crash"]))
                self.verdict("FAIL", "it crashed", dict(n3(case), status="crashed"))
                self.verdict("FAIL", "will-quit came 2 times", n3(case, will_quit=2))
                self.verdict("FAIL", "quit came 2 times", n3(case, quit=2))
                if will_quit:
                    self.verdict("FAIL", "will-quit came 0 times", n3(case, will_quit=0))
                if quit:
                    self.verdict("FAIL", ": quit came 0 times", n3(case, quit=0))

    def test_which_events_and_statuses_are_wanted(self):
        both, neither = (23, None, 1, 1), (23, None, None, None)
        self.assertEqual({"quit": both, "logout": both, "int": both, "hup": both, "exit_menu": neither, "exit_modal": neither,
                          "exit_webkit_delegate": neither, "exit_will_quit": (23, None, 1, None),
                          "term_twice": (None, 15, None, None), "fatal": (1, None, None, None)}, v.N3_CASES)

    def test_a_hang(self):
        self.verdict("FAIL", "it hung, for 30000 ms", n3("quit", gone_ms=None, waited_ms=30000, exit=None))
        self.verdict("INCOMPLETE", "still there after 29999 ms", n3("quit", gone_ms=None, waited_ms=29999, exit=None))
        self.verdict("INCONCLUSIVE", "gone only after 5001 ms; the guest's idle 50 ms timer had gaps up to 50 ms", n3("quit", gone_ms=5001))
        self.assertEqual("PASS", judged(n3("quit", gone_ms=5000))["n3"][0])
        found = judged(n3("quit", gone_ms=5001), jitter("session", status="timeout"))
        self.assertIn("idle jitter is unknown", found["n3"][1])

    def test_logout(self):
        self.verdict("FAIL", "the app answered NSTerminateCancel", n3("logout", logout_answer="NSTerminateCancel"))

    def test_the_load(self):
        load = n3("quit")["load"]
        for name, light in (("views", 1), ("prompt_waiting", False), ("worker_busy", False), ("file", 0), ("crypto", 0), ("gc", 0)):
            self.verdict("INCOMPLETE", "the load lacked " + name, n3("quit", load=dict(load, **{name: light})))
            self.verdict("FAIL", "status 9", n3("quit", exit=9, load=dict(load, **{name: light})))


class N4(Case):
    def test_growth(self):
        """The rows of "N4's verdict"."""
        self.assertEqual("PASS", judged(n4("with_node", grew=50))["n4"][0])
        self.assertEqual("PASS", judged(n4("with_node", grew=50), n4("without_node", minute2=100, grew=0))["n4"][0])
        self.verdict("FAIL", "grew 51.0 MB with Node and 0.0 without", n4("with_node", grew=51))
        self.verdict("FAIL", "grew 60.0 MB", n4("with_node", grew=60), n4("without_node", grew=34))
        self.verdict("VIEW LEAK", "grew 60.0 MB with Node and 35.0 without", n4("with_node", grew=60), n4("without_node", grew=35))
        self.verdict("VIEW LEAK", "grew 60.0 MB", n4("with_node", grew=60), n4("without_node", grew=90))
        # size is recorded, not judged
        self.assertIn("peaks 900 and 200 MB", judged(n4("with_node", minute2=900))["n4"][1])

    def test_where_growth_is_measured(self):
        def shaped(size):
            return n4("with_node", rss=[[ms, size(ms) * 1024] for ms in range(0, 600001, 1000)])
        # growth before minute 2 is the start, and a peak between is not growth
        self.assertEqual("PASS", judged(shaped(lambda ms: 100 if ms < 90000 else 300))["n4"][0])
        self.assertEqual("PASS", judged(shaped(lambda ms: 400 if 200000 < ms < 500000 else 100))["n4"][0])
        self.verdict("FAIL", "grew 200.0", shaped(lambda ms: 100 if ms <= 120000 else 300))
        self.verdict("FAIL", "grew 200.0", shaped(lambda ms: 100 if ms < 570000 else 300))
        # a median: a third of the samples out of line changes nothing
        self.assertEqual("PASS", judged(shaped(lambda ms: 400 if ms > 590000 else 100))["n4"][0])
        moved = n4("with_node", grew=60)
        moved.update({"from": 5000, "to": 605000}, rss=[[ms + 5000, kb] for ms, kb in moved["rss"]])
        self.verdict("FAIL", "grew 60.0", moved)

    def test_crashes_and_losses(self):
        self.verdict("FAIL", "it crashed", n4("with_node", crash_reports=["x.crash"]))
        self.verdict("FAIL", "it crashed", dict(n4("with_node"), status="crashed"))
        for name in v.N4_WORK:
            work = lambda *numbers: dict(n4("with_node")["work"], **{name: dict(zip(("begun", "done", "bad"), numbers))})
            self.verdict("FAIL", name + ": 500 begun and 499 completed", n4("with_node", work=work(500, 499, 0)))
            self.verdict("FAIL", name + ": 1 wrong checksums", n4("with_node", work=work(500, 500, 1)))
            self.verdict("INCOMPLETE", "there was no %s load" % name, n4("with_node", work=work(0, 0, 0)))
        # known at once, whatever became of the control
        self.verdict("FAIL", "it crashed", n4("with_node", crash_reports=["x"]), dict(n4("without_node"), status="timeout"))

    def test_the_control(self):
        self.verdict("INCOMPLETE", "without Node crashed", n4("without_node", crash_reports=["x.crash"]))
        self.verdict("INCOMPLETE", "not the same cycle", n4("without_node", pages_opened=359, pages_closed=359))
        self.verdict("INCOMPLETE", "not the same cycle", n4("without_node", pages_opened=441, pages_closed=441))
        self.assertEqual("PASS", judged(*[n4(case, pages_opened=20, pages_closed=20) for case in v.CASES["n4"]])["n4"][0])
        for count in (360, 440):
            self.assertEqual("PASS", judged(n4("without_node", pages_opened=count, pages_closed=count))["n4"][0])

    def test_what_was_measured(self):
        for case in v.CASES["n4"]:
            self.verdict("INCOMPLETE", "it lasted 599999 ms", n4(case, to=599999))
            self.verdict("INCOMPLETE", "19 pages opened", n4(case, pages_opened=19, pages_closed=19))
            self.verdict("INCOMPLETE", "400 pages opened and 399 closed", n4(case, pages_closed=399))
            rss = n4(case)["rss"]
            self.verdict("INCOMPLETE", "only 19 memory samples at minute 2", n4(case, rss=rss[:90] + rss[102:]))
            self.verdict("INCOMPLETE", "only 19 memory samples at minute 10", n4(case, rss=rss[:589]))
            self.assertEqual("PASS", judged(n4(case, rss=rss[:590]))["n4"][0])
            self.verdict("INCOMPLETE", "is 0", n4(case, rss=[[ms, 0 if ms == 100000 else kb] for ms, kb in rss]))


class N5ToN8(Case):
    def test_n5(self):
        self.assertIn("recorded", judged()["n5"][1])
        for case, names in (("addon", ["held_ms"]), ("addon_no_libnode", ["held_ms"]), ("app", ["open_ms", "relaunch_ms"])):
            self.verdict("INCOMPLETE", "did not crash", n5(case, signal=0))
            for name in names:
                self.verdict("MAINTAINER", "%s, %s: 60001" % (case, name), n5(case, **{name: 60001}))
                self.verdict("MAINTAINER", "%s: over 60001" % name, n5(case, waited_ms=60001, **{name: None}))
                self.verdict("INCOMPLETE", "nobody waited longer", n5(case, waited_ms=60000, **{name: None}))
                self.assertEqual("PASS", judged(n5(case, **{name: 60000}))["n5"][0])

    def test_n6(self):
        for who in ("main", "worker", "spawnSync"):
            for name in v.N6_CHILDREN:
                made = copy.deepcopy(n6(who + ":on"))
                made["children"][name]["open"].append(12)
                self.verdict("FAIL", "%s: the %s child inherited [12]" % (who, name), made)
                for handler in ("on", "off"):
                    made = copy.deepcopy(n6("%s:%s" % (who, handler)))
                    made["children"][name]["open"].remove(3)
                    self.verdict("INCOMPLETE", "the %s child did not see" % name, made)
                    made["children"][name]["asked"] = []
                    self.verdict("INCOMPLETE", "the %s child did not see" % name, made)
            for name in ("cwd", "detached", "both"):
                made = copy.deepcopy(n6(who + ":off"))
                made["children"][name]["open"] = [0, 1, 2, 3]
                self.verdict("INCOMPLETE", "the %s child inherited nothing" % name, made)
            self.verdict("INCOMPLETE", "no live view", n6(who + ":on", views=0))

    def test_n7(self):
        for case in v.CASES["n7"]:
            self.verdict("FAIL", "status 1", n7(case, exit=1))
            self.verdict("FAIL", "status None", n7(case, exit=None))
            self.verdict("FAIL", "it said", n7(case, stdout=""))
            for name in ("AppKit", "WebKit", "WebKit2", "WebKitLegacy", "WebCore"):
                path = "/System/Library/Frameworks/%s.framework/Versions/A/%s" % (name, name)
                self.verdict("FAIL", "mapped " + path, n7(case, images=n7(case)["images"] + [path]))
            self.verdict("INCOMPLETE", "libnode is not among", n7(case, images=["/usr/lib/libSystem.B.dylib"]))
            self.verdict("INCONCLUSIVE", "181 ms a start, node 80; the guest's idle", n7(case, starts_ms=[181] * 20))
            self.assertEqual("PASS", judged(n7(case, starts_ms=[180] * 11 + [900] * 9))["n7"][0])
            self.verdict("INCOMPLETE", "19 and 20 starts", n7(case, starts_ms=[1] * 19))
            self.verdict("INCOMPLETE", "20 and 19 starts", n7(case, node_starts_ms=[1] * 19))
        self.verdict("INCOMPLETE", "the console's owner was vagrant", n7("nobody", console_owner="vagrant"))
        self.verdict("INCOMPLETE", "the console's owner was root", n7("session", console_owner="root"))
        self.verdict("FAIL", "the sandbox denied it x", n7("session", denials=["x"]))
        self.verdict("FAIL", "lsappinfo lists it", n7("session", listed=True))
        self.verdict("INCOMPLETE", "no denial was logged", n7("session", control_denials=[]))
        self.verdict("INCOMPLETE", "did not list the app", n7("session", control_listed=False))

    def test_n7b(self):
        good = MAKE["n7b"]("open")
        self.verdict("FAIL", "already running", dict(good, started=False))
        self.verdict("INCOMPLETE", "the daemon was not running", dict(good, daemon_alive=False))
        self.verdict("INCOMPLETE", "without the daemon either", dict(good, control_started=False, started=False))

    def test_n8(self):
        for case in v.CASES["n8"]:
            for name in ("a_reads_own", "a_reads_after_change", "node_mode_reads_a"):
                self.verdict("FAIL", "(denied)", n8(case, **{name: "denied"}))
                self.verdict("FAIL", "(absent)", n8(case, **{name: "absent"}))
                self.verdict("INCOMPLETE", "%s is -25308" % name, n8(case, **{name: "-25308"}))
            self.verdict("FAIL", "B can read A's item", n8(case, b_reads_a="read"))
            self.verdict("INCOMPLETE", "b_reads_a is absent", n8(case, b_reads_a="absent"))
            self.verdict("INCOMPLETE", "B can't read its own", n8(case, b_reads_own="denied"))
            self.verdict("INCOMPLETE", "bytes did not change", n8(case, runtime_after="aa"))
            # one missing answer does not hide another's failure
            self.verdict("FAIL", "B can read A's item", dict((k, x) for k, x in n8(case, b_reads_a="read").items() if k != "a_reads_own"))
        self.assertIn("copied into another bundle: denied", judged(n8("addon", copied_launcher_reads_a="denied"))["n8"][1])


if __name__ == "__main__":
    unittest.main()
