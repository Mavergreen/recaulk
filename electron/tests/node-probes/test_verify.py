# platform: host-agnostic
# spec: verify.py -- each rule has a made-up log that must not pass, and says so in its own words
import contextlib
import copy
import io
import json
import os
import random
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import verify as v  # noqa: E402

PYTHON2 = "/usr/bin/python2.7"      # the guest's
PANEL, TRACKING, DEFAULT = "NSModalPanelRunLoopMode", "NSEventTrackingRunLoopMode", "kCFRunLoopDefaultMode"
MODE = {"panel": PANEL, "menu": TRACKING, "resize": TRACKING, "sheet": DEFAULT}
FROM, TO = 1000, 11000
AROUND = list(range(0, 12001, 50))      # a 50 ms timer from a second before the case to a second after it


def between(times, start, end):
    return [ms for ms in times if start <= ms <= end]


def without(times, start, end):
    return [ms for ms in times if not start <= ms <= end]


def drifting(late, stall=None):
    """setInterval, which sets each fire of a 50 ms timer from the one before, LATE() ms late each time. STALL: the guest stood
    still from its first to its second."""
    fires = [0]
    while fires[-1] < 12000:
        due = fires[-1] + 50 + late()
        fires.append(stall[1] + late() if stall and stall[0] <= due < stall[1] else due)
    return fires


def reading(times, took=5):
    """A file read begun at each of TIMES."""
    return [[ms, ms + took] for ms in times]


def n1(run, case, node=AROUND, reads=None, control=AROUND, mode=None, default=None, sheet=None, **changes):
    inside = lambda ms: FROM <= ms <= TO
    mode = mode or MODE[case]
    sheet = case == "sheet" if sheet is None else sheet
    if default is None:
        default = AROUND if case == "sheet" else without(AROUND, FROM, TO)
    report = {"probe": "n1", "case": "%s:%s" % (run, case), "status": "ok", "program": "aa11", "uv_run_nested": 0,
              "pump": "default" if run == "planted" else "common", "from": FROM, "to": TO, "modes": [DEFAULT, mode],
              "control": [[ms, 1 if inside(ms) else 0, sheet and inside(ms)] for ms in control], "default": default,
              "node": node, "reads": reading(node) if reads is None else reads, "control_reads": reading(AROUND), "attempt": 1}
    report.update(changes)
    return report


def planted(case):
    return n1("planted", case) if case == "sheet" else n1("planted", case, node=without(AROUND, FROM, TO))


def ticks(times):
    """What a control in a process of its own reports: a 50 ms timer that fired at TIMES."""
    return {"first": times[0], "last": times[-1], "fires": len(times),
            "gaps": [[a, b] for a, b in zip(times, times[1:]) if b - a > 60]}


def stalled(start, end, until=122000):
    """That timer, when the guest stood still from START to END."""
    return ticks(sorted(set(without(range(0, until + 1, 50), start, end)) | {start, end}))


def n1b(part, waits=(5,) * 300, **changes):
    report = {"probe": "n1b", "case": part, "status": "ok", "attempt": 1, "pid": 77, "zero": 5000 if part == "idle" else 36000,
              "from": 0, "to": 30000,
              "events": [[100 * n, None if wait is None else 100 * n + wait] for n, wait in enumerate(waits)],
              "immediates": 0 if part == "idle" else 180000, "reads": 0 if part == "idle" else 10000}
    if part == "busy":
        report["control"] = ticks(range(0, 31001, 50))
    report.update(changes)
    return report


SECONDS = [1000 * n for n in range(123)]
TICKS = ticks(range(0, 122001, 50))


def n2(case, node=SECONDS, control=TICKS, **changes):
    return dict({"probe": "n2", "case": case, "status": "ok", "attempt": 1, "from": 500, "to": 120500, "node": node,
                 "control": control, "state": [[0, True]]}, **changes)


def slow(gap):
    """A 1 s timer with one gap of GAP ms, from 49000."""
    return SECONDS[:50] + [49000 + gap] + [ms for ms in SECONDS if ms > 49000 + gap]


def n3(case, **changes):
    status, signal, will_quit, quit = v.N3_CASES[case]
    report = {"probe": "n3", "case": case, "status": "ok", "exit": status, "signal": signal, "gone_ms": 400, "waited_ms": 400,
              "will_quit": will_quit or 0, "quit": quit or 0, "pids": [300, 301], "crash_reports": [],
              "load": {"views": 2, "prompt_waiting": True, "worker_busy": True, "file": 100, "crypto": 20, "gc": 2}}
    if case == "logout":
        report["logout_answer"] = "NSTerminateLater"
    if case == "term_twice":
        report["held"] = True
    return dict(report, **changes)


def lived(main=(9000, 2000), worker=(4000, 500), grew=0, **changes):
    """N4's live heap at each mark. GREW is in KB, and comes to the main thread's heap between minutes 10 and 30."""
    share = {10: 0, 20: 0.5, 30: 1, 31: 1}
    return [dict({"minute": minute, "drained": True, "main": {"heap": main[0] + int(grew * share[minute]), "external": main[1]},
                  "worker": {"heap": worker[0], "external": worker[1]}, "malloc": 30000}, **changes) for minute in v.N4_LIVE_MINUTES]


# when the driver keeps a sample of resident memory: every second only where a median is taken, or the line would be too long
SAMPLED = [ms for ms in range(0, 1870001, 1000) if ms % 10000 == 0 or [1 for m in (2, 10, 20, 30) if m * 60000 - 30000 <= ms <= m * 60000]]


def n4(case, grew=0, minute2=200, live=0, **changes):
    """GREW is in MB of resident memory, and comes at minute 5. LIVE is in KB of the live heap."""
    report = {"probe": "n4", "case": case, "status": "ok", "from": 0, "to": 1870000, "pids": [300, 301], "crash_reports": [],
              "rss": [[ms, int((minute2 + (grew if ms > 300000 else 0)) * 1024)] for ms in SAMPLED]}
    if case != "work_only":
        report.update(pages_opened=360, pages_closed=360, pages_per_minute=[12] * 30)
    if case != "without_node":
        report["work"] = dict((name, {"begun": 21000, "done": 21000, "bad": 0, "per_minute": [700] * 30}) for name in v.N4_WORK)
        report["live"] = lived(grew=live)
    else:
        report["marks"] = [{"minute": minute, "malloc": 20000, "closed": True} for minute in (10, 20, 30)]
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
    return dict({"probe": "n8", "case": case, "status": "ok", "interaction_off": True, "a_reads_own": "read", "b_reads_a": "-25308", "b_reads_own": "read",
                 "a_reads_after_change": "read", "node_mode_reads_a": "read", "runtime_before": "aa", "runtime_after": "bb",
                 "copied_launcher_reads_a": "read", "copied_bundle_reads_a": "read", "unbound_reads_own": "-25293",
                 "update_reads_a": "-25293", "named_reads_own": "read", "named_update_reads": "read", "named_claimant_reads": "read",
                 "named_a_reads": "-25293"}, **changes)


def first(case, runs=None):
    if runs is None:
        ended = {"exit": 0, "signal": None}
        runs = ([dict(ended, closed=closed) for closed in ([0], [1], [2], [0, 1, 2])] if case == "closed_fds" else
                [dict(ended, exit=24) for _ in range(20)] if case == "exit_under_load" else [dict(ended, snapshot_used=case == "snapshot_good")])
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
GOOD = [dict(MAKE[probe](case), seq=10 * n) for n, (probe, case) in
        enumerate((probe, case) for probe, cases in v.CASES.items() for case in cases)]
SEQ = dict(((report["probe"], report["case"]), report["seq"]) for report in GOOD)


def placed(report):
    """REPORT where its case is in a good run, a repeat just after the attempt before it."""
    return report if "seq" in report else dict(report, seq=SEQ[report["probe"], report["case"]] + report.get("attempt", 1) - 1)


CRASH = {"name": "probe_2026-12-25.crash", "pid": 301}


def log(reports):
    return ["2026-12-25T00:00:00.0000000Z %s%s\n" % (v.MARK, json.dumps(report)) for report in reports]


READ = v.read_log(log(GOOD))[0]
GOOD_FINDINGS = {}
for _probe in v.CASES:
    GOOD_FINDINGS[_probe] = v.Findings()
    v.JUDGES[_probe](v.Run(READ), GOOD_FINDINGS[_probe])


def judged(*changed, **options):
    """{probe: (kind, words)} for a good run in which each of CHANGED replaces its case's report."""
    reports, bad = v.read_log(log([placed(report) for report in changed]))
    for name, more in v.read_log(options.get("more", []))[0].items():
        reports.setdefault(name, []).extend(more)
    # a probe that nothing changed is judged once, for the good run
    probes = set(probe for probe, _ in reports)
    kept = dict(v.JUDGES)
    for probe in v.CASES:
        if probe not in probes and probe in GOOD_FINDINGS:
            v.JUDGES[probe] = lambda run, found, good=GOOD_FINDINGS[probe]: vars(found).update(copy.deepcopy(vars(good)))
    try:
        return dict((probe, (kind, words)) for probe, kind, words in v.judge_run({**READ, **reports}, bad))
    finally:
        v.JUDGES.clear()
        v.JUDGES.update(kept)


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

    def passes(self, *changed):
        found = judged(*changed)
        self.assertEqual({"PASS"}, set(kind for kind, _ in found.values()), found[changed[0]["probe"]][1])
        return found[changed[0]["probe"]][1]


class TheLog(Case):
    def test_a_good_run_passes(self):
        found = judged()
        self.assertEqual({"PASS"}, set(kind for kind, _ in found.values()), found)
        self.assertEqual(set(v.CASES) | {"order", "run A"}, set(found))

    def test_every_case_must_be_there_once_and_finished(self):
        for report in GOOD:
            others = [one for one in GOOD if one is not report]
            if (report["probe"], report["case"]) in (("n4", "without_node"), ("n2", "background:free")):
                continue    # only recorded: their own tests say what becomes of a lost answer
            for made, words in ((others, "no report"), (GOOD + [dict(report, seq=5)], "attempts 1, 1" if "attempt" in report else "reported 2 times"),
                                (others + [dict(report, status="timeout", reason="killed")], "did not finish: timeout, killed"),
                                (others + [dict((k, x) for k, x in report.items() if k != "status")], "did not finish")):
                found = dict((probe, (kind, said)) for probe, kind, said in v.judge(log(made)))
                self.assertEqual("INCOMPLETE", found[report["probe"]][0], (report["probe"], report["case"]))
                self.assertIn(words, found[report["probe"]][1])
                self.assertEqual("INCOMPLETE", found["run A"][0])

    def test_an_empty_log(self):
        found = v.judge([])
        self.assertEqual({"INCOMPLETE"}, set(kind for _, kind, _ in found))
        self.assertEqual(len(v.CASES) + 2, len(found))

    def places(self, value, path=()):
        """The path of every key in a report, and of the first item of every list."""
        for key in (value if isinstance(value, dict) else [0] if isinstance(value, list) and value else []):
            yield path + (key,)
            for deeper in self.places(value[key], path + (key,)):
                yield deeper

    def test_no_field_can_be_left_out_or_be_nonsense(self):
        gone = object()
        # what is right there all the same: judge_lane asks only for something true, or for something that is there
        fine = lambda path, nonsense: (report["case"] in ("without_node", "background:free") or
                                       report["case"].endswith(":free") and path[0] == "state" or
                                       report["probe"] == "n4" and path[0] == "rss" or
                                       path in (("mip", "installed"), ("mip", "plugins")) or
                                       path == ("mip", "disabled") and nonsense is not gone or
                                       path == ("keychain",) and nonsense not in (gone, "") or
                                       report["probe"] == "n8" and path[0] in v.N8_RECORDED)
        for report in GOOD:
            # the packet filter's own rules are electron/tests/probes/test_verify.py's
            for path in self.places(dict((k, x) for k, x in report.items() if k not in ("probe", "case", "seq", "pf_before", "pf_after"))):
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

    def test_the_fetched_log_holds_the_first_half_twice(self):
        """The job prints it as it runs, and guest-run.sh again: the same lines, at another time."""
        half = [one for one in GOOD if one["case"] == "nobody"]
        self.assertEqual(3, len(half))
        again = [line.replace("2026-12-25T00", "2026-12-25T01") for line in log(half)]
        for reports in (GOOD, [dict(one, status="crashed", reason="signal 11") if one["probe"] == "n7" else one for one in GOOD]):
            lines = log(reports)
            first_half = [line for line, one in zip(lines, reports) if one["case"] == "nobody"]
            copy_of = [line.replace("2026-12-25T00", "2026-12-25T01") for line in first_half]
            self.assertEqual(v.judge(lines), v.judge(copy_of + lines))
        self.assertEqual("PASS", v.judge(again + log(GOOD))[-1][1])
        # anything that differs is another report, and too many
        self.assertEqual("INCOMPLETE", v.judge(log([dict(half[0], seq=999)]) + log(GOOD))[-1][1])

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
                             ("n4", "with_node: the live heap grew 0 KB"), ("n5", "app, relaunch_ms: 8000"),
                             ("n7", "nobody: 160 ms a start, node 80"),
                             ("jitter", "session: the guest's idle 50 ms timer had gaps up to 50 ms")):
            self.assertIn(words, found[probe][1])

    def test_a_judge_that_stumbles_keeps_what_it_found(self):
        def stumble(run, found):
            found.add("FAIL", "seen")
            raise KeyError("x")
        kept = v.JUDGES["n5"]
        v.JUDGES["n5"] = stumble
        try:
            self.assertEqual(("FAIL", "seen; its reports could not be read: KeyError('x')"), judged(n5("app"))["n5"])
        finally:
            v.JUDGES["n5"] = kept

    def test_the_worst_kind_is_the_runs(self):
        fail = n4("with_node", crash_reports=[CRASH])
        late, long_ = n3("quit", gone_ms=5001), n5("app", open_ms=60001)
        lost = dict(n8("addon"), status="timeout")
        for want, changed in (("FAIL", (fail, late, long_, lost)), ("INCOMPLETE", (lost, late, long_)), ("INCONCLUSIVE", (late, long_)),
                              ("MAINTAINER", (long_,))):
            self.assertEqual(want, judged(*changed)["run A"][0])

    def test_the_order(self):
        def order(*changed):
            found = judged(*changed)
            self.assertEqual({"PASS"}, set(kind for name, (kind, _) in found.items() if name not in ("order", "run A")))
            self.assertEqual(found["order"][0], found["run A"][0])
            return found["order"]
        last = GOOD[-1]["seq"]
        self.assertEqual("n5", GOOD[-1]["probe"])
        for made in (dict(first("closed_fds"), seq=SEQ["n1", "planted:panel"] + 5), dict(n3("quit"), seq=SEQ["first", "closed_fds"] - 5)):
            self.assertEqual("INCOMPLETE", order(made)[0])
            self.assertIn("the tests that may crash did not run first", order(made)[1])
        self.assertIn("N5 did not run last", order(dict(n7("session"), seq=last + 1))[1])
        for probe in ("first", "n5", "n1"):      # nothing to compare is nothing out of order; the probe's own verdict says it is missing
            for some in ([one for one in GOOD if one["probe"] != probe], [one for one in GOOD if one["probe"] == probe]):
                found = dict((name, (kind, words)) for name, kind, words in v.judge(log(some)))
                self.assertEqual("PASS", found["order"][0], found["order"][1])
        self.assertIn("a planted case ran after a real one", order(dict(planted("menu"), seq=SEQ["n1", "real:sheet"] + 1))[1])
        # what stands beside the probes, and the half with nobody logged in, may come at any time
        for made in (guest("session"), jitter("session"), n7("nobody"), guest("nobody"), jitter("nobody")):
            self.assertEqual("PASS", order(dict(made, seq=last + 1))[0])
        self.assertEqual("PASS", order(dict(n7("nobody"), seq=1))[0])
        self.assertIn("two reports have the same seq", order(dict(n3("quit"), seq=SEQ["n3", "logout"]))[1])
        for seq in (None, -1, "7", 1.5):
            self.assertIn("n3 quit: seq is not a count", order(dict(n3("quit"), seq=seq))[1])
        bare = [dict((k, x) for k, x in one.items() if k != "seq" or one["probe"] != "n8") for one in GOOD]
        found = dict((probe, words) for probe, _, words in v.judge(log(bare)))
        self.assertIn("n8 addon: no seq", found["order"])

    def test_a_crash_in_any_probe_fails(self):
        for report in GOOD:
            if (report["probe"], report["case"]) in v.WITHOUT_NODE or report["probe"] == "n5":
                continue
            found = judged(dict(report, status="crashed", reason="signal 11"))
            self.assertEqual("FAIL", found[report["probe"]][0], (report["probe"], report["case"]))
            self.assertIn("%s: it crashed: signal 11" % report["case"], found[report["probe"]][1])
        # in an attempt that was repeated, too
        self.verdict("FAIL", "it crashed", dict(n1("real", "menu"), status="crashed"), n1("real", "menu", attempt=2))

    def test_a_crash_without_node_is_not_nodes(self):
        self.assertEqual({("guest", "session"), ("guest", "nobody"), ("jitter", "session"), ("jitter", "nobody"),
                          ("n4", "without_node")}, set(v.WITHOUT_NODE))
        self.verdict("INCOMPLETE", "session: it crashed without Node: signal 11", dict(guest("session"), status="crashed", reason="signal 11"))
        # N5 crashes on purpose, and says so in "signal"; this one lost the measurement
        for case in v.CASES["n5"]:
            self.verdict("INCOMPLETE", "%s: it crashed, and not as it was meant to: signal 11" % case, dict(n5(case), status="crashed", reason="signal 11"))
        for crashed in (dict(n4("without_node"), status="crashed", reason="signal 11"), n4("without_node", crash_reports=[CRASH])):
            # named first; it is only the control of a recorded value
            self.assertTrue(self.passes(crashed).startswith("without_node: it crashed without Node"))
            self.assertIn("NO ANSWER: resident memory: without_node: it", self.passes(n4("with_node", grew=51), crashed))
            self.verdict("FAIL", "with_node: it crashed", n4("with_node", crash_reports=[CRASH]), crashed)

    def test_a_line_that_is_too_long(self):
        for more, kinds in ((0, ["PASS"]), (1, ["INCOMPLETE", "INCOMPLETE"])):
            line = v.MARK + json.dumps(GOOD[0])
            line = line[:-1] + ', "padding": "%s"}' % ("x" * (16000 - len(line) - len(', "padding": ""') + more))
            self.assertEqual(16000 + more, len(line))
            found = v.judge(["2026 " + line + "\n"] + log(GOOD[1:]))
            self.assertEqual(kinds, [kind for probe, kind, _ in found if probe in ("log", "run A")])
        self.assertIn("a line has 16001 characters", found[-2][2])

    def test_the_program(self):
        for lines, status, last in ((log(GOOD), 0, "node: PASS"), (log(GOOD[1:]), 1, "node: INCOMPLETE"), ([], 1, "node: INCOMPLETE"),
                                    (log([n1("real", "panel", node=without(AROUND, 3001, 6999)) if (one["probe"], one["case"]) == ("n1", "real:panel")
                                          else one for one in GOOD]), 1, "node: FAIL"),
                                    (log([dict(one, waited_ms=99000, held_ms=99000) if one["probe"] == "n5" and "held_ms" in one
                                          else one for one in GOOD]), 1, "node: INCOMPLETE run A is MAINTAINER")):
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
        self.assertEqual((1, b"node: INCOMPLETE"), (ran.returncode, ran.stdout.splitlines()[-1]))

    @unittest.skipUnless(os.path.exists(PYTHON2), "only 10.9 has the guest's Python 2.7")
    def test_the_guests_python_says_the_same(self):
        """Every report left out, spoiled or crashed in turn: a verdict must not depend on who reads the log."""
        chance = random.Random(4)
        logs = [log(GOOD), []]
        for n, one in enumerate(GOOD):
            names = [name for name in sorted(one) if name not in ("probe", "case", "seq")]
            spoiled = [dict(one, status="crashed", reason="signal 11 \u00e9")]
            for wrong in chance.sample([None, 0, -1, 7.5, 10 ** 400, 2 ** 53, 10 ** 6, True, "text", [], {}], 3):
                spoiled.append(dict(one, **{chance.choice(names): wrong}))
            logs += [log(GOOD[:n] + GOOD[n + 1:])] + [log(GOOD[:n] + [bad] + GOOD[n + 1:]) for bad in spoiled]
        with tempfile.NamedTemporaryFile("w", suffix=".json") as made:
            json.dump(logs, made)
            made.flush()
            script = ("import json, sys; sys.dont_write_bytecode = True; sys.path.insert(0, sys.argv[1]); import verify\n"
                      "print(json.dumps([[one[1] for one in verify.judge(lines)] for lines in json.load(open(sys.argv[2]))]))")
            theirs = json.loads(subprocess.check_output([PYTHON2, "-c", script, HERE, made.name]).decode())
        for lines, kinds in zip(logs, theirs):
            self.assertEqual([one[1] for one in v.judge(lines)], kinds)

    def test_what_counts_as_a_number(self):
        self.assertEqual([True, True, False, False, False], [v.whole(one) for one in (0, 7, 7.0, True, -1)])
        self.assertEqual([True, True, False, False], [v.number(one) for one in (0, 7.5, True, -1)])
        self.assertEqual([False, False, False], [v.number(10 ** 400), v.whole(10 ** 400), v.whole(2 ** 53)])
        self.assertFalse(v.number(2.0 ** 53))
        self.assertEqual([2, 2.5], [v.median([9, 1, 2]), v.median([9, 1, 2, 3])])


class Limits(unittest.TestCase):
    def test_they_are_the_plans(self):
        """A limit changes in two places or not at all."""
        self.assertEqual((0.9, 250, 50, 10000, 2000, 250, 30000, 1.0), (
            v.LATE_SHARE, v.LATE_GAP_MS, v.N1_PERIOD_MS, v.N1_CASE_MS, v.N1_SILENT_MS, v.N1_READ_MS, v.N1_IDLE_MS, v.N1_IDLE_PERCENT))
        self.assertEqual((0.8, 50, 60, 3, 16000), (v.SIMILAR_SHARE, v.CONTROL_PERIOD_MS, v.STILL_MS, v.ATTEMPTS, v.LINE_MOST))
        self.assertEqual((30000, 50, 100, 10000, 250, 0.1, 30000, 10000), (
            v.N1B_MS, v.N1B_95TH_MS, v.N1B_MOST_MS, v.N1B_READS, v.N1B_EVENTS, v.N1B_EVENTS_APART, v.N1B_IMMEDIATES, v.N1B_BETWEEN_MS))
        self.assertEqual((120000, 1500, 1000, 5000, 30000, 2, {"file": 100, "crypto": 20, "gc": 2}), (
            v.N2_MS, v.N2_GAP_MS, v.N2_PERIOD_MS, v.N3_HANG_MS, v.N3_WAIT_MS, v.N3_VIEWS, v.N3_LOAD))
        self.assertEqual((600, 6), (v.N4_WORK_A_MINUTE, v.N4_PAGES_A_MINUTE))
        self.assertEqual((23, 24, 1), (v.EXIT_CODE, v.EXIT_CALL, v.FATAL_STATUS))
        # SecBase.h: errSecAuthFailed, errSecInteractionNotAllowed; errSecItemNotFound
        self.assertEqual((("-25293", "-25308"), "-25300"), (v.N8_DENIED, v.N8_ABSENT))
        self.assertEqual((1800000, 30, (10, 20, 30, 31), 10, 30, 5120, 5120), (
            v.N4_MS, v.N4_MINUTES, v.N4_LIVE_MINUTES, v.N4_LIVE_FROM, v.N4_LIVE_TO, v.N4_LIVE_KB, v.N4_NATIVE_KB))
        # the plan's, which are only recorded since run A
        self.assertEqual((2, 10, 30000, 20, 51200, 25600, 0.1), (
            v.N4_FROM_MINUTE, v.N4_TO_MINUTE, v.N4_MEDIAN_MS, v.N4_SAMPLES, v.N4_GROWTH_KB, v.N4_OVER_CONTROL_KB, v.N4_PAGES_APART))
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
        for case in ("snapshot_garbage", "snapshot_other_release", "snapshot_older_build"):
            good = {"exit": 0, "signal": None, "snapshot_used": False}
            self.verdict("FAIL", "signal 6", first(case, [dict(good, exit=None, signal=6)]))
            self.verdict("FAIL", "used the bad snapshot", first(case, [dict(good, snapshot_used=True)]))
            self.verdict("INCOMPLETE", "0 runs, not 1", first(case, []))
            # it counts only beside a good snapshot that was used; what went wrong with it counts all the same
            unused = first("snapshot_good", [dict(good, snapshot_used=False)])
            for control in (unused, first("snapshot_good", []), dict(first("snapshot_good"), status="timeout", reason="late")):
                self.verdict("INCOMPLETE", case + ": the good snapshot", control)
                self.verdict("FAIL", "used the bad snapshot", control, first(case, [dict(good, snapshot_used=True)]))
        self.verdict("INCOMPLETE", "snapshot_good: Node did not use it", unused)
        self.verdict("FAIL", "snapshot_good: it ended with status None, signal 6",
                     first("snapshot_good", [dict(good, exit=None, signal=6)]))
        ends = first("exit_under_load")["runs"]
        self.verdict("INCOMPLETE", "19 runs, not 20", first("exit_under_load", ends[1:]))
        self.verdict("FAIL", "status 23,", first("exit_under_load", ends[1:] + [dict(ends[0], exit=23)]))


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
        self.verdict("FAIL", "uv_run was entered inside", n1("real", "menu", uv_run_nested=1, control=without(AROUND, 5001, 5299)),
                     n1("real", "menu", attempt=2))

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
            self.verdict("INCOMPLETE", "kept firing", n1("real", case, default=[500, FROM + 1]))
            # its last fire may share a millisecond with the control's first in the mode
            self.passes(n1("real", case, default=[500, FROM, TO]))
            self.verdict("INCOMPLETE", "never fired, so its silence", n1("real", case, default=[]))

    def test_no_sheet_attached(self):
        self.verdict("INCOMPLETE", "not attached", n1("real", "sheet", sheet=False))
        self.verdict("INCOMPLETE", "not attached", n1("real", "sheet", control=[]))
        made = n1("real", "sheet")
        made["control"][100][2] = False
        self.verdict("INCOMPLETE", "not attached", made)

    def test_node_silent(self):
        def quiet(start, end):
            return sorted(set(without(AROUND, start, end)) | {start, end})
        for case in self.cases():
            self.verdict("FAIL", "silent for 10000 ms", n1("real", case, node=without(AROUND, FROM, TO)))
            silent = quiet(5000, 7050)
            self.verdict("FAIL", "silent for 2050 ms, 50 of them", n1("real", case, node=silent, reads=reading(silent, 0)))
            # even with the control late: 2 s of Node's silence are not the guest's
            silent = quiet(4000, 7000)
            self.verdict("FAIL", "silent for 3000 ms, 1000 of them", n1("real", case, node=silent, reads=reading(silent, 0),
                                                                       control=quiet(4500, 5500)))
        # one ms less is only late
        silent = quiet(5000, 7049)
        self.verdict("FAIL", "Node was late", n1("real", "panel", node=silent, reads=reading(silent, 0)))
        # the guest stood still for both, whichever timer fired first afterwards
        for node, control in ((3, 1), (1, 3)):
            silent = quiet(4010, 6110 + node)
            self.verdict("INCONCLUSIVE", "as the guest was", n1("real", "panel", node=silent, reads=reading(silent, 0),
                                                               control=quiet(4010, 6110 + control)))
        # a read that ended is a sign of life; the timer is late all the same
        self.verdict("FAIL", "Node was late", n1("real", "panel", node=quiet(5000, 8000), reads=reading(AROUND)))

    def test_node_late(self):
        for case in self.cases():
            gap = without(AROUND, 5001, 5299)      # 300 ms
            self.verdict("FAIL", "Node was late", n1("real", case, node=gap))
            few = [ms for n, ms in enumerate(AROUND) if n % 8]
            self.verdict("FAIL", "Node was late", n1("real", case, node=few))
        self.passes(n1("real", "panel", node=without(AROUND, 5001, 5249)))
        over = sorted(without(AROUND, 5001, 5299) + [5251])
        self.verdict("FAIL", "Node was late", n1("real", "panel", node=over))
        # 180 fires of the 200 expected are enough, and 179 are not
        spread = [FROM + 10000 * n // 181 for n in range(1, 181)]
        self.passes(n1("real", "panel", node=spread, reads=reading(AROUND)))
        spread = [FROM + 10000 * n // 180 for n in range(1, 180)]
        self.verdict("FAIL", "Node 179 fires", n1("real", "panel", node=spread, reads=reading(AROUND)))
        # late at the case's very start or end
        self.verdict("FAIL", "Node was late", n1("real", "panel", node=without(AROUND, FROM, FROM + 299)))
        self.verdict("FAIL", "Node was late", n1("real", "panel", node=without(AROUND, TO - 299, TO)))

    def test_late_as_the_guest_was(self):
        late = without(AROUND, 5001, 5999)          # 1000 ms, of which 950 are lateness
        def control(start, end):
            return sorted(set(without(AROUND, start, end)) | {start, end})
        for start, end in ((5000, 5760), (4300, 5760), (5240, 6700)):       # which share 760 ms with it
            self.verdict("INCONCLUSIVE", "Node was late as the guest was", n1("real", "menu", node=late, control=control(start, end)))
        self.verdict("FAIL", "Node was late", n1("real", "menu", node=late, control=control(5000, 5759)))
        for start, end in ((4300, 5759), (5241, 6700), (4000, 5001), (5999, 7000)):
            self.verdict("FAIL", "Node was late", n1("real", "menu", node=late, control=control(start, end)))
        # a stall somewhere else explains nothing, nor one of two gaps the other
        for start, end in ((2000, 3000), (4000, 5000), (6000, 7000)):
            self.verdict("FAIL", "Node was late", n1("real", "menu", node=late, control=control(start, end)))
        self.verdict("FAIL", "Node was late", n1("real", "menu", node=without(late, 8001, 8999), control=control(5000, 6000)))
        # too few fires: 90% are wanted of the time in which the guest did not stand still during Node's own gaps
        few = [ms for ms in AROUND if ms % 400]                             # 25 missing: 176 fires, 24 short of 200
        def missing(count, at=0):
            return [ms for ms in AROUND if ms % 400 != at or not FROM < ms <= FROM + 400 * count]
        self.verdict("INCONCLUSIVE", "as the guest was", n1("real", "menu", node=few, control=missing(3)))      # 176 of 174.6
        self.verdict("FAIL", "Node was late", n1("real", "menu", node=few, control=missing(2)))                      # of 176.4
        # exactly 90% of it: 171
        self.verdict("INCONCLUSIVE", "as the guest was", n1("real", "menu", node=[ms for ms in few if ms not in (1050, 1100, 1300, 1350, 1450)], control=missing(5)))
        # as many at other times
        self.verdict("FAIL", "Node was late", n1("real", "menu", node=few, control=missing(25, 200)))
        # a stall over four of Node's gaps, and it was on time outside
        self.verdict("INCONCLUSIVE", "as the guest was", n1("real", "menu", node=few, control=control(5000, 6500)))
        # nor is a timer that runs slow a stalled one
        slow = [FROM + 10000 * n // 170 for n in range(1, 170)]
        self.verdict("FAIL", "Node was late", n1("real", "menu", node=slow, reads=reading(AROUND), control=control(5000, 7000)))
        # the timer drifts, which a stall must not turn into a failure
        chance = random.Random(1)
        for most in (1, 4, 6, 8):
            some = lambda: chance.randint(0, most)
            self.passes(n1("real", "menu", node=drifting(some)))
            for length in (400, 600, 800, 1000):
                self.verdict("INCONCLUSIVE", "as the guest was",
                             n1("real", "menu", node=drifting(some, (5010, 5010 + length)), control=control(5000, 5010 + length)))
        # but over 10% slow is slow, with a stall or without
        self.verdict("FAIL", "Node 179 fires", n1("real", "menu", node=drifting(lambda: 6)))
        for more in (7, 12, 20):        # one fire is half a percent, so 6 can be within the limit beside a stall
            self.verdict("FAIL", "Node was late", n1("real", "menu", node=drifting(lambda: more)))
            for length in (400, 600, 800, 1000):
                self.verdict("FAIL", "Node was late",
                             n1("real", "menu", node=drifting(lambda: more, (5010, 5010 + length)), control=control(5010, 5010 + length)))
        # 60 ms between two fires is not standing still, for either
        self.verdict("FAIL", "Node was late", n1("real", "menu", node=drifting(lambda: 10), control=control(5000, 7000)))
        self.verdict("FAIL", "Node was late", n1("real", "menu", node=few, control=list(range(0, 12001, 60))))
        # a stall as the case begins or ends, where the control has nothing outside it
        self.verdict("INCONCLUSIVE", "as the guest was", n1("real", "menu", node=[ms for ms in AROUND if ms <= 10000],
                                                           reads=reading(AROUND), control=[ms for ms in AROUND if ms <= 10000]))
        self.verdict("INCONCLUSIVE", "as the guest was", n1("real", "menu", node=[ms for ms in AROUND if ms >= 2000],
                                                           reads=reading(AROUND), control=[ms for ms in AROUND if ms >= 2000]))

    def test_a_slow_read(self):
        def reads(*pairs):
            began = [one[0] for one in pairs]
            return sorted(reading([ms for ms in AROUND if ms not in began]) + [list(one) for one in pairs], key=lambda one: one[0])
        for case in self.cases():
            self.verdict("FAIL", "a read was slow", n1("real", case, reads=reads((5000, 5251))))
            self.verdict("FAIL", "a read was slow", n1("real", case, reads=reads((5000, None))))
            # begun before the case, or ended after it
            self.verdict("FAIL", "a read was slow", n1("real", case, reads=reads((FROM - 200, FROM + 100))))
            self.verdict("FAIL", "a read was slow", n1("real", case, reads=reads((TO - 100, TO + 200))))
        for fine in ((5000, 5250), (TO - 200, None), (100, 900), (TO + 50, None), (TO + 50, TO + 900), (FROM - 900, FROM), (TO, TO + 900)):
            self.passes(n1("real", "panel", reads=reads(fine)))
        self.assertIn("slowest read 250 ms", self.passes(n1("real", "panel", reads=reads((5000, 5250)))))
        # the disk, or the guest, was as slow for a thread that has nothing to do with Node
        slow = reads((5000, 5400))
        for same in ((5000, 5400), (5050, 5370), (4700, 5320), (5080, 5670), (5000, None)):
            self.verdict("INCONCLUSIVE", "a read was slow as the guest was", n1("real", "menu", reads=slow, control_reads=reads(same)))
        for other in ((5050, 5369), (4600, 5319), (5081, 5700), (4600, 5000), (5400, 5800)):
            self.verdict("FAIL", "a read was slow", n1("real", "menu", reads=slow, control_reads=reads(other)))
        self.verdict("INCONCLUSIVE", "a read was slow as the guest was",
                     n1("real", "menu", reads=slow, control=without(AROUND, 5051, 5399)))
        self.verdict("FAIL", "a read was slow", n1("real", "menu", reads=reads((5000, 5400), (8000, 8400)), control_reads=slow))
        # and alone, a slow control read is nothing against Node
        self.passes(n1("real", "menu", control_reads=slow))
        for none in ([], reading([500]), reading([TO + 100])):
            self.verdict("INCOMPLETE", "the control read nothing", n1("real", "menu", control_reads=none))

    def test_control_late(self):
        for case in self.cases():
            gap = without(AROUND, 5001, 5299)
            few = [ms for n, ms in enumerate(AROUND) if n % 8]
            self.verdict("INCONCLUSIVE", "the control was late", n1("real", case, control=gap))
            self.verdict("INCONCLUSIVE", "the control was late", n1("real", case, control=few))

    def test_repeats(self):
        """Only an INCONCLUSIVE case may be tried again. The first try that is not decides, and a FAIL in any."""
        gap = without(AROUND, 5001, 5299)
        late = lambda attempt, case="menu", **changes: n1("real", case, control=gap, attempt=attempt, **changes)
        good = lambda attempt: n1("real", "menu", attempt=attempt)
        bad = lambda attempt: n1("real", "menu", node=[], attempt=attempt)
        missed = lambda **changes: n1("real", "menu", node=without(AROUND, 8001, 8299), **changes)      # late, and not silent
        # exactly at a limit is on time
        for control in (without(AROUND, 5001, 5249), [ms for ms in AROUND if ms % 500 or not FROM <= ms <= TO]):
            self.passes(n1("real", "menu", control=control))
        self.passes(late(1), good(2))
        self.assertIn("real:menu: attempt 1: INCONCLUSIVE", self.passes(late(1), late(2), good(3)))
        self.verdict("INCONCLUSIVE", "attempt 3", late(1), late(2), late(3))
        self.verdict("FAIL", "silent", late(1), bad(2))
        self.verdict("FAIL", "silent", late(1), late(2, node=[]), late(3))
        slow = n1("real", "menu", reads=reading(AROUND[:100]) + [[5000, 5400]] + reading(AROUND[101:]),
                  control_reads=reading(AROUND[:100]) + [[5000, 5400]] + reading(AROUND[101:]))
        self.passes(slow, good(2))
        # a FAIL is final, though the control was late elsewhere
        self.verdict("FAIL", "attempt 1: FAIL, Node was late", missed(control=gap), good(2))
        self.verdict("FAIL", "attempt 1: FAIL, Node was late", dict(missed(), control_reads=slow["control_reads"]), good(2))
        self.verdict("FAIL", "silent", late(1, node=[]), good(2))
        self.verdict("FAIL", "silent", late(1), late(2, node=[]), good(3))
        self.verdict("FAIL", "silent", dict(bad(1), control_reads=slow["control_reads"]), good(2))
        # and so is one that nobody asked for
        self.verdict("FAIL", "attempt 2: FAIL, Node was silent", good(1), bad(2))
        self.verdict("FAIL", "attempt 3: FAIL, Node was silent", late(1), good(2), bad(3))
        self.verdict("FAIL", "attempt 2: FAIL", dict(good(1), status="timeout"), bad(2))
        self.verdict("FAIL", "attempts 1, 1", good(1), dict(bad(1), seq=SEQ["n1", "real:menu"] + 1))
        for second in (late(2), dict(good(2), status="timeout"), n1("real", "menu", mode=DEFAULT, attempt=2)):
            self.assertIn("real:menu: attempt 1: PASS", self.passes(good(1), second))
        self.verdict("INCOMPLETE", "attempt 2: INCOMPLETE", late(1), dict(good(2), status="timeout"), good(3))
        planted_again = lambda node: n1("planted", "panel", node=node, attempt=2)
        self.passes(planted("panel"), planted_again(without(AROUND, FROM, TO)))
        self.verdict("INCOMPLETE", "planted:panel", planted("panel"), planted_again(without(AROUND, 5001, 5299)))
        # never a failure repeated away
        self.verdict("FAIL", "silent", bad(1), good(2))
        self.verdict("INCOMPLETE", "never seen", n1("real", "menu", mode=DEFAULT), good(2))
        self.verdict("INCOMPLETE", "did not finish", dict(good(1), status="timeout"), good(2))
        for attempts in ((2,), (1, 3), (1, 1), (0, 1), (1, 2, 3, 4)):
            self.verdict("INCOMPLETE", "attempts %s" % ", ".join(map(str, attempts)), *[
                dict(late(attempt), seq=SEQ["n1", "real:menu"] + n) for n, attempt in enumerate(attempts)])
        self.verdict("INCOMPLETE", "attempt is not a count", dict(placed(good(1)), attempt="1"))
        # what one case lacks doesn't hide another's failure
        unnamed = dict((k, x) for k, x in good(1).items() if k != "program")
        self.verdict("FAIL", "real:panel: Node was silent", n1("real", "panel", node=[]), unnamed)
        # one hiccup in the planted sheet no longer hides a real failure
        self.verdict("FAIL", "real:panel", n1("planted", "sheet", control=gap), n1("planted", "sheet", attempt=2), n1("real", "panel", node=[]))
        # only a case that has such a control
        self.verdict("INCOMPLETE", "reported 2 times", n3("quit"), dict(n3("quit"), seq=SEQ["n3", "quit"] + 5))

    def test_reads_that_were_not_made(self):
        self.verdict("INCOMPLETE", "only 0 reads were begun", n1("real", "menu", reads=[]))
        reads = reading(AROUND, 0)
        kept = [one for one in reads if not FROM <= one[0] <= TO]
        inside = [one for one in reads if FROM <= one[0] <= TO]
        self.verdict("INCOMPLETE", "only 179 reads", n1("real", "menu", reads=sorted(kept + inside[:179])))
        self.assertEqual("PASS", judged(n1("real", "menu", reads=sorted(kept + inside[:180])))["n1"][0])

    def test_the_case_itself(self):
        self.verdict("INCOMPLETE", "it lasted 9999 ms, not 10000", n1("real", "menu", to=TO - 1))
        self.verdict("INCOMPLETE", "pump was in the default modes", n1("real", "menu", pump="default"))
        for name in ("control", "default", "node", "reads", "control_reads"):
            made = n1("real", "menu")
            made[name] = made[name][::-1]
            self.verdict("INCOMPLETE", "%s is not in order" % name, made)
        self.verdict("INCOMPLETE", "reads is not", n1("real", "menu", reads=[[5000, 4999]]))

    def test_the_ends_of_the_window_are_in_it(self):
        for ms in (FROM, TO):
            made = n1("real", "sheet")
            made["control"][AROUND.index(ms)][2] = False
            self.verdict("INCOMPLETE", "not attached", made)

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
            self.assertIn("NO ANSWER: resident memory: with_node: rss is not a list of [time, KB]", self.passes(made))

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
            # failing is not enough: it has to be by what was planted, a Node that can't run at all
            few = [ms for n, ms in enumerate(AROUND) if n % 5]
            self.verdict("INCOMPLETE", "planted:%s did not fail by Node's silence" % case, n1("planted", case, node=few))
            self.verdict("INCOMPLETE", "planted:%s did not fail by Node's silence" % case, n1("planted", case, reads=reading(AROUND, 400)))
            self.verdict("INCOMPLETE", "planted:%s: Node fired 2 times" % case,
                         n1("planted", case, node=sorted(without(AROUND, FROM, TO) + [TO - 50, TO - 40])))
            self.passes(n1("planted", case, node=sorted(without(AROUND, FROM, TO) + [FROM, TO])))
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
        self.verdict("INCOMPLETE", "idle: only 249 events", n1b("idle", (5,) * 249))
        self.verdict("INCOMPLETE", "busy: only 249 events", n1b("busy", (5,) * 249))
        self.verdict("INCOMPLETE", "300 events in the control and 269", n1b("busy", (5,) * 269))
        self.verdict("INCOMPLETE", "269 events in the control and 300", n1b("idle", (5,) * 269))
        for idle, busy in ((300, 299), (299, 300), (300, 270), (273, 300), (250, 250)):
            self.passes(n1b("idle", (5,) * idle), n1b("busy", (5,) * busy))
        self.verdict("INCOMPLETE", "the control lost events", n1b("idle", (5,) * 299 + (None,)))
        self.verdict("INCOMPLETE", "it lasted 29999 ms", n1b("idle", to=29999))
        self.verdict("INCOMPLETE", "it lasted 29999 ms", n1b("busy", to=29999))
        self.verdict("INCOMPLETE", "another process", n1b("idle", pid=78))
        for zero in (34999, 45001):
            self.verdict("INCOMPLETE", "just before", n1b("busy", zero=zero))
        for zero in (35000, 45000):
            self.passes(n1b("busy", zero=zero))
        self.verdict("INCOMPLETE", "Node was not idle", n1b("idle", immediates=1))
        self.verdict("INCOMPLETE", "Node was not idle", n1b("idle", reads=1))
        # events before or after the 30 s don't count
        self.verdict("INCOMPLETE", "idle: only", n1b("idle", events=[[30001 + n, 30002 + n] for n in range(300)]))
        self.passes(n1b("idle", events=[[120 * n, 120 * n + 5] for n in range(1, 251)]), n1b("busy", (5,) * 250))
        # it outranks a late probe
        self.verdict("INCOMPLETE", "idle: only", n1b("idle", (5,) * 99), n1b("busy", (200,) * 300))

    def test_control_on_time_probe_late(self):
        self.verdict("FAIL", "busy 51 and 51 ms", n1b("busy", (5,) * 284 + (51,) * 16))
        self.verdict("FAIL", "busy 5 and 101 ms", n1b("busy", (5,) * 299 + (101,)))
        self.verdict("FAIL", "busy 5 and inf ms", n1b("busy", (5,) * 299 + (None,)))
        self.verdict("FAIL", "busy 200", n1b("busy", (200,) * 300, reads=10, immediates=3))
        # a control just within its own limit excuses nothing
        self.verdict("FAIL", "busy 5 and 101 ms", n1b("idle", (5,) * 299 + (100,)), n1b("busy", (5,) * 299 + (101,)))
        self.passes(n1b("busy", (5,) * 285 + (100,) * 15))
        self.passes(n1b("busy", (50,) * 300))
        self.passes(n1b("idle", (5,) * 299 + (100,)))
        self.passes(n1b("idle", (50,) * 300))
        self.verdict("INCONCLUSIVE", "was late", n1b("idle", (5,) * 299 + (101,)))

    def test_the_guest_stalled_with_node_busy(self):
        one = (5,) * 100 + (200,) + (5,) * 199      # posted at 10000
        for start, end in ((10000, 10160), (9850, 10160), (10040, 10350)):
            self.verdict("INCONCLUSIVE", "as the guest was", n1b("busy", one, control=stalled(start, end, 31000)))
        for start, end in ((10000, 10159), (9800, 10159), (10041, 10400), (9650, 10001), (9800, 10000), (10200, 10400), (20000, 21000)):
            self.verdict("FAIL", "busy 5 and 200 ms", n1b("busy", one, control=stalled(start, end, 31000)))
        # fires 60 ms apart are not a stall, however short the wait
        many = (5,) * 280 + (60,) * 20
        for apart, kind in ((60, "FAIL"), (61, "INCONCLUSIVE")):
            steady = {"first": 0, "last": 31000, "fires": 600, "gaps": [[100 * n, 100 * n + apart] for n in range(280, 310)]}
            self.verdict(kind, "busy 60 and 60 ms", n1b("busy", many, control=steady))
        # a stall of 95 ms, and an ordinary wait of 20 besides
        self.verdict("INCONCLUSIVE", "busy 5 and 115 ms", n1b("busy", (5,) * 100 + (115,) + (5,) * 199, control=stalled(10005, 10100, 31000)))
        # an event that never came did not merely wait
        self.verdict("FAIL", "inf", n1b("busy", (5,) * 299 + (None,), control=stalled(29900, 31000, 31000)))
        # a stall that harmed nothing
        self.passes(n1b("busy", control=stalled(10000, 11000, 31000)))
        self.passes(n1b("busy", (5,) * 299 + (90,), control=stalled(29900, 30100, 31000)))

    def test_control_late(self):
        for waits in ((5,) * 284 + (51,) * 16, (5,) * 299 + (101,)):
            self.verdict("INCONCLUSIVE", "the control was late", n1b("idle", waits))
            self.verdict("INCONCLUSIVE", "the control was late", n1b("idle", waits), n1b("busy", waits))
        # but not nearly as late as the probe
        self.verdict("FAIL", "busy 900 and 900 ms", n1b("idle", (5,) * 299 + (101,)), n1b("busy", (900,) * 300))
        self.verdict("INCONCLUSIVE", "was late", n1b("idle", (5,) * 299 + (120,)), n1b("busy", (5,) * 299 + (150,)))
        self.verdict("FAIL", "busy 5 and 151 ms", n1b("idle", (5,) * 299 + (120,)), n1b("busy", (5,) * 299 + (151,)))
        self.verdict("FAIL", "busy 5 and inf ms", n1b("idle", (5,) * 299 + (120,)), n1b("busy", (5,) * 299 + (None,)))

    def test_repeats(self):
        late = (5,) * 299 + (101,)
        again = lambda n, idle=(5,) * 300, busy=(5,) * 300: (n1b("idle", idle, attempt=n), n1b("busy", busy, attempt=n))
        self.passes(*again(1, late) + again(2))
        self.passes(n1b("idle"), n1b("busy", late, control=stalled(29900, 30100, 31000)), *again(2))
        # a FAIL is final, however late either control was, and so is one that nobody asked for
        self.verdict("FAIL", "attempt 1: FAIL", *again(1, late, (900,) * 300) + again(2))
        self.verdict("FAIL", "attempt 1: FAIL", n1b("idle"), n1b("busy", late, control=stalled(10000, 11000, 31000)), *again(2))
        self.verdict("FAIL", "attempt 2: FAIL", *again(1) + again(2, busy=late))
        self.verdict("FAIL", "idle ran 1 times and busy 2", *again(1, busy=late) + again(2)[1:])
        self.verdict("INCONCLUSIVE", "was late", *again(1, late) + again(2, late) + again(3, late))
        self.verdict("FAIL", "busy 5 and 101", *again(1, busy=late) + again(2))
        self.verdict("INCOMPLETE", "idle ran 2 times and busy 1", *again(1, late) + again(2)[:1])

    def test_node_not_busy(self):
        self.verdict("INCOMPLETE", "Node was not busy", n1b("busy", reads=9999))
        self.verdict("INCOMPLETE", "Node was not busy", n1b("busy", immediates=29999))
        self.passes(n1b("busy", immediates=30000))

    def test_the_busy_halfs_control(self):
        for control, words in (({"first": 1}, "did not run all through"), ({"last": 29999}, "did not run all through"),
                               ({"fires": 516}, "516 fires can't be all"), ({"gaps": [[5, 1]]}, "gaps is not"),
                               ({"gaps": [[5, None]]}, "gaps is not"), ({"gaps": [[900, 1200], [5, 300]]}, "gaps is not in order")):
            self.verdict("INCOMPLETE", words, n1b("busy", control=dict(n1b("busy")["control"], **control)))
        self.passes(n1b("busy", control={"first": 0, "last": 30000, "fires": 500, "gaps": []}))
        # what the gaps take away needs no fires
        self.passes(n1b("busy", control={"first": 0, "last": 30000, "fires": 334, "gaps": [[5000, 15000]]}))


class N2(Case):
    def test_each_row(self):
        for case in ("covered:held", "hidden:held"):
            self.verdict("INCOMPLETE", "did not run all through", n2(case, control=dict(TICKS, first=501)))
            self.verdict("INCOMPLETE", "did not run all through", n2(case, control=dict(TICKS, last=120499), node=slow(9000)))
            self.verdict("INCOMPLETE", "can't be all", n2(case, control=dict(TICKS, fires=2033)))
            self.verdict("FAIL", case + ": longest gap 1501 ms", n2(case, node=slow(1501)))
            self.verdict("FAIL", "longest gap 120000 ms", n2(case, node=[]))
            self.passes(n2(case, node=slow(1500)))
            # 2000 ms, 1000 of them lateness
            for start, end in ((49000, 49800), (48210, 49800), (50200, 51790)):
                self.verdict("INCONCLUSIVE", "as the guest was", n2(case, node=slow(2000), control=stalled(start, end)))
            for start, end in ((49000, 49799), (48210, 49799), (50201, 51790), (48000, 49000), (51000, 52000), (90000, 99000)):
                self.verdict("FAIL", "longest gap 2000 ms", n2(case, node=slow(2000), control=stalled(start, end)))
            twice = without(slow(2000), 80001, 81999)
            self.verdict("FAIL", "longest gap 2000 ms", n2(case, node=twice, control=stalled(49000, 51000)))
            # a stall that harmed nothing, and one outside the window, which isn't mentioned
            self.assertIn(case + ": longest gap 1000 ms, the control's 2000 at most", self.passes(n2(case, control=stalled(49000, 51000))))
            for start, end in ((0, 500), (120500, 122000)):
                self.assertIn(case + ": longest gap 1000 ms, the control's 60 at most", self.passes(n2(case, control=stalled(start, end))))

    def test_repeats(self):
        late = lambda n: n2("hidden:held", node=slow(2000), control=stalled(49000, 51000), attempt=n)
        self.passes(late(1), n2("hidden:held", attempt=2))
        self.verdict("INCONCLUSIVE", "as the guest was", late(1), late(2), late(3))
        self.verdict("FAIL", "gap 9000", n2("hidden:held", node=slow(9000)), n2("hidden:held", attempt=2))
        self.verdict("FAIL", "gap 9000", late(1), n2("hidden:held", node=slow(9000), attempt=2))
        self.verdict("FAIL", "gap 9000", n2("hidden:held"), n2("hidden:held", node=slow(9000), attempt=2))
        # 505 ms late in a stall that its control saw as 490
        self.passes(n2("hidden:held", node=slow(1505), control=stalled(49950, 50440)), n2("hidden:held", attempt=2))

    def test_the_state(self):
        for state in ([], [[501, True]], [[0, False]], [[0, True], [5000, False], [5001, True]], [[0, True], [120500, False]],
                      [[0, True], [500, False], [501, True]]):
            self.verdict("INCOMPLETE", "the window was not covered", n2("covered:held", state=state))
        for state in ([[500, True]], [[0, False], [400, True], [120501, False]]):
            self.passes(n2("covered:held", state=state))
        for state in ([[0]], [[0, 1]], [["x", True]], [5]):
            self.verdict("INCOMPLETE", "state is not a list", n2("covered:held", state=state))
        self.verdict("INCOMPLETE", "state is not in order", n2("covered:held", state=[[400, True], [0, True]]))
        # without the activity it is only recorded
        self.assertIn("hidden:free: the window was not hidden", self.passes(n2("hidden:free", state=[])))
        self.verdict("INCOMPLETE", "it lasted 119999 ms", n2("hidden:held", to=120499))

    def test_a_window_that_only_the_window_server_calls_covered(self):
        visible = [[0, False]]
        looks = lambda *covered, **ms: [{"ms": at, "covered": one} for at, one in zip(ms.get("ms", (0, 499, 120501)), covered)]
        listed = lambda case, **more: n2(case, **dict(dict(state=visible, seen=looks(False, True, True)), **more))
        naps = n2("covered:free", node=slow(9000))
        said = self.passes(listed("covered:held"), naps)
        self.assertIn("covered:held: longest gap 1000 ms, the control's 60 at most, covered as only the window server lists it", said)
        self.assertIn("covered:free: longest gap 9000 ms, the control's 60 at most, covered as AppKit says", said)
        self.passes(listed("covered:held"), listed("covered:free", node=slow(9000)))
        # the app must be seen to nap when it is covered, and no other nap will do
        for free in (n2("covered:free"), listed("covered:free"), n2("covered:free", node=slow(9000), state=visible),
                     n2("covered:free", node=slow(9000), control=stalled(49000, 58000)), n2("hidden:free", node=slow(9000))):
            self.verdict("INCOMPLETE", "covered:free did not nap", listed("covered:held"), free)
        self.passes(n2("covered:held"), n2("covered:free"))             # AppKit's word needs no nap
        self.passes(n2("covered:held", seen="nothing"), n2("covered:free"))
        self.verdict("FAIL", "covered as only the window server lists it", listed("covered:held", node=slow(9000)), naps)
        for wrong in (looks(True, True, True), looks(None, True, True), looks(False, False, True), looks(False, True, False),
                      looks(False, True, None), looks(False, True), looks(False, True, True, ms=(0, 501, 120501)),
                      looks(False, True, True, ms=(0, 499, 120499)), looks(False, True, True, ms=(499, 400, 120501))):
            self.verdict("INCOMPLETE", "the window was not covered all through", listed("covered:held", seen=wrong), naps)
        for wrong in ("x", [5, 5, 5], [{"ms": 1}] * 3, [{"ms": "x", "covered": True}] * 3):
            self.verdict("INCOMPLETE", "seen is not a list", listed("covered:held", seen=wrong), naps)
        self.verdict("INCOMPLETE", "the window was not hidden", n2("hidden:held", state=visible, seen=looks(False, True, True)), naps)
        # once AppKit has said covered, its "not covered" outweighs the list, whenever that is in force from "from" to "to"
        for state in ([[0, True], [30000, False]], [[0, True], [30000, False], [90000, True]], [[0, True], [100, False]],
                      [[0, True], [100, False], [501, True]], [[0, True], [120500, False]],
                      [[0, False], [30000, True], [60000, False]]):
            self.verdict("INCOMPLETE", "the window was not covered all through", listed("covered:held", state=state), naps)
            self.verdict("INCOMPLETE", "covered:free did not nap", listed("covered:held"),
                         listed("covered:free", node=slow(9000), state=state))
        # that it never says so, or only late, leaves the list's word
        for state in ([], [[0, False], [5000, False]], [[0, False], [60000, True]], [[0, False], [120501, True]],
                      [[0, False], [60000, True], [120501, False]]):
            self.assertIn("covered as only the window server lists it", self.passes(listed("covered:held", state=state), naps))
        # the attempt that decides is the one whose cover counts
        late = listed("covered:held", node=slow(2000), control=stalled(49000, 51000))
        self.passes(late, n2("covered:held", attempt=2), n2("covered:free"))
        self.verdict("INCOMPLETE", "did not nap", dict(late, state=[[0, True]]), listed("covered:held", attempt=2), n2("covered:free"))

    def test_whether_this_guest_naps(self):
        self.assertEqual("App Nap not seen", judged()["n2"][1].split(";")[0])
        for case in ("covered:free", "hidden:free"):
            naps = lambda **changes: self.passes(n2(case, **changes)).split(";")[0]
            self.assertEqual("App Nap seen without the activity", naps(node=slow(9000)))
            # a guest that was slow for the control too shows no nap
            self.assertEqual("App Nap not seen", naps(node=slow(9000), control=stalled(49000, 58000)))
            self.assertEqual("App Nap not seen", naps(node=slow(1500)))
            self.assertEqual("App Nap not seen", naps(node=slow(9000), state=[]))


class N2InTheBackground(Case):
    """A window in full view of an app that is not in front: whether App Nap needs a window to be covered at all."""

    def test_it_is_recorded(self):
        self.assertIn("background:free: in view, and not in front: no nap, longest gap 1000 ms", self.passes(n2("background:free")))
        self.assertIn("background:free: in view, and not in front: IT NAPPED, longest gap 9000 ms",
                      self.passes(n2("background:free", node=slow(9000))))
        # and it is not what shows that a covered window naps
        self.assertIn("App Nap not seen", self.passes(n2("background:free", node=slow(9000))))

    def test_no_answer(self):
        covered = [{"ms": ms, "covered": on} for ms, on in ((100, False), (400, True), (121000, True))]
        late = n2("background:free", node=slow(9000), control=stalled(49000, 58000))
        for changed, words in ((n2("background:free", state=[[0, True], [60000, False]]),
                                "it was not in view behind another app all through"),
                               (n2("background:free", seen=covered), "Node Cover's window hid it"),
                               (late, "Node was late as the guest was"),
                               (dict(n2("background:free"), status="timeout", reason="killed"), "did not finish: timeout, killed")):
            found = judged(changed)
            self.assertEqual(("PASS", "PASS"), (found["n2"][0], found["run A"][0]))
            self.assertIn("NO ANSWER: background:free: ", found["n2"][1])
            self.assertIn(words, found["n2"][1])
        gone = [one for one in GOOD if one["case"] != "background:free"]
        self.assertIn("background:free: no report", dict((probe, words) for probe, _, words in v.judge(log(gone)))["n2"])
        self.verdict("FAIL", "it crashed", dict(n2("background:free"), status="crashed", reason="signal 11"))


class N3(Case):
    def test_each_ending(self):
        for case, (status, signal, will_quit, quit) in v.N3_CASES.items():
            with self.subTest(case):
                self.verdict("FAIL", case + ": status 0,", n3(case, exit=0, signal=None))
                self.verdict("FAIL", "signal 11", n3(case, exit=None, signal=11))
                self.verdict("FAIL", "it crashed: probe_2026-12-25.crash", n3(case, crash_reports=[CRASH]))
                self.verdict("FAIL", "will-quit came 2 times", n3(case, will_quit=2))
                self.verdict("FAIL", "quit came 2 times", n3(case, quit=2))
                if will_quit:
                    self.verdict("FAIL", "will-quit came 0 times", n3(case, will_quit=0))
                if quit:
                    self.verdict("FAIL", ": quit came 0 times", n3(case, quit=0))

    def test_whose_crash_it_was(self):
        other = {"name": "mdworker_2026.crash", "pid": 999}
        for made in (n3("quit", crash_reports=[other]), n4("with_node", crash_reports=[other])):
            self.passes(made)
        for made in (n3("quit", crash_reports=[other, CRASH]), n4("with_node", crash_reports=[other, CRASH])):
            self.verdict("FAIL", "it crashed: probe", made)
        for reports in (["x.crash"], [{"name": "x"}], [{"pid": 1}], [{"name": "x", "pid": "1"}]):
            for made in (n3("quit", crash_reports=reports), n4("with_node", crash_reports=reports)):
                self.verdict("INCOMPLETE", "crash_reports is not", made)
        self.verdict("INCOMPLETE", "no process", n3("quit", pids=[]))
        for pids in (None, 300, "300"):
            self.verdict("INCOMPLETE", "pids is not", n3("quit", pids=pids, crash_reports=[CRASH]))

    def test_the_second_term_has_to_find_the_quit_held(self):
        self.verdict("INCOMPLETE", "nothing held the quit back", n3("term_twice", held=False, exit=23, signal=None))

    def test_a_process_exit_that_was_ignored(self):
        for case in ("exit_menu", "exit_modal", "exit_will_quit", "exit_webkit_delegate"):
            self.verdict("FAIL", "status 23, signal None, not 24", n3(case, exit=23))

    def test_which_events_and_statuses_are_wanted(self):
        both, neither = (23, None, 1, 1), (24, None, None, None)
        self.assertEqual({"quit": both, "logout": both, "int": both, "hup": both, "exit_menu": neither, "exit_modal": neither,
                          "exit_webkit_delegate": neither, "exit_will_quit": (24, None, 1, None),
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
        for name, light in (("views", 1), ("prompt_waiting", False), ("worker_busy", False), ("file", 99), ("crypto", 19), ("gc", 1)):
            self.verdict("INCOMPLETE", "the load lacked " + name, n3("quit", load=dict(load, **{name: light})))
            self.verdict("FAIL", "status 9", n3("quit", exit=9, load=dict(load, **{name: light})))


class N4(Case):
    def test_the_live_heap_decides(self):
        """What is left after a forced full collection, on the main thread and in the worker, from minute 10 to minute 30."""
        for case in ("with_node", "work_only"):
            self.assertIn("%s: the live heap grew 5120 KB from minute 10 to 30" % case, self.passes(n4(case, live=5120)))
            self.verdict("FAIL", "%s: the live heap grew 5121 KB" % case, n4(case, live=5121))
            self.assertIn("grew -300 KB", self.passes(n4(case, live=-300)))
            # wherever it is: 3 MB in one place and 3 in another are 6
            points = n4(case)["live"]
            for one in points[2:]:
                one["worker"] = {"heap": 4000 + 3072, "external": 500}
                one["main"] = {"heap": 9000, "external": 2000 + 3072}
            self.verdict("FAIL", "%s: the live heap grew 6144 KB" % case, n4(case) | {"live": points})
        # every point is said, and what malloc has in use beside them
        words = self.passes(n4("with_node", live=2000))
        self.assertIn("15500, 16500, 17500 and 17500 KB at minutes 10, 20, 30 and 31", words)
        self.assertIn("malloc 30000, 30000, 30000 and 30000", words)

    def grown(self, case, malloc, external=0, heap=0):
        """CASE, in which malloc's use, V8's external memory and its heap grow by so many KB between minutes 10 and 30."""
        if case == "without_node":
            marks = n4(case)["marks"]
            marks[1]["malloc"] += malloc // 2       # evenly, as a leak or a cache that fills would
            marks[2]["malloc"] += malloc
            return n4(case) | {"marks": marks}
        points = n4(case)["live"]
        for one in points[2:]:
            one["malloc"] += malloc
            one["worker"] = dict(one["worker"], external=one["worker"]["external"] + external)
            one["main"] = dict(one["main"], heap=one["main"]["heap"] + heap)
        return n4(case) | {"live": points}

    def test_native_memory_that_grows_needs_a_person(self):
        for case in ("with_node", "work_only"):
            self.passes(self.grown(case, 5120))
            look = lambda kb: ("%s: A PERSON MUST LOOK: native memory grew %d KB from minute 10 to 30 that the live heap does not explain"
                               % (case, kb))
            self.verdict("INCOMPLETE", look(5121), self.grown(case, 5121))
            # what V8 holds outside of its heap is malloc's; its heap is not
            self.passes(self.grown(case, 7120, external=2000))
            self.verdict("INCOMPLETE", look(5121), self.grown(case, 7121, external=2000))
            self.verdict("INCOMPLETE", look(5121), self.grown(case, 5121, heap=2000))
            # what V8 let go of hides nothing
            self.passes(self.grown(case, 4620, external=-500))
            self.verdict("INCOMPLETE", look(5121), self.grown(case, 4621, external=-500))
            # a live heap that grew is the clearer answer
            self.verdict("FAIL", "A PERSON MUST LOOK", self.grown(case, 20000, external=5121))
            for n, minute in ((0, 10), (2, 30)):
                points = lived()
                del points[n]["malloc"]
                self.verdict("INCOMPLETE", "no malloc", n4(case) | {"live": points})

    def test_what_the_pages_alone_add_is_not_nodes(self):
        mb = 1024
        self.assertIn("with_node: native memory grew 14336 KB from minute 10 to 30 that the live heap does not explain, and 14336 with the "
                      "same pages alone, so 0 are Node's or ours",
                      self.passes(self.grown("with_node", 14 * mb), self.grown("without_node", 14 * mb)))
        self.verdict("INCOMPLETE", "with_node: A PERSON MUST LOOK: native memory grew 20480 KB from minute 10 to 30 that the live heap does "
                     "not explain, and 14336 with the same pages alone, so 6144 are Node's or ours, over 5120",
                     self.grown("with_node", 20 * mb), self.grown("without_node", 14 * mb))
        # to the KB, and pages that let go of memory forgive nothing
        self.passes(self.grown("with_node", 14 * mb + 5120), self.grown("without_node", 14 * mb))
        self.verdict("INCOMPLETE", "so 5121 are", self.grown("with_node", 14 * mb + 5121), self.grown("without_node", 14 * mb))
        self.verdict("INCOMPLETE", "so 5121 are", self.grown("with_node", 5021), self.grown("without_node", -100))
        # work_only has no pages
        self.verdict("INCOMPLETE", "work_only: A PERSON MUST LOOK", self.grown("work_only", 14 * mb), self.grown("without_node", 14 * mb))

    def test_pages_that_give_no_answer_forgive_nothing(self):
        control = self.grown("without_node", 14336)
        marks = control["marks"]
        for spoiled, why in ((dict(control, marks=marks[1:]), "no mark without a page at minute 10"),
                             (dict(control, marks=marks[:1] + marks[2:]), "no mark without a page at minute 20"),
                             (dict(control, marks=marks[:2]), "no mark without a page at minute 30"),
                             (dict(control, marks=[dict(marks[0], closed=False)] + marks[1:]), "no mark without a page at minute 10"),
                             (dict(control, marks=marks + marks[2:]), "two marks at minute 30"),
                             (dict(control, marks=[5]), "marks is not a list"),
                             (dict(control, pages_opened=300, pages_closed=300, pages_per_minute=[10] * 30),
                              "300 pages, and 360 with Node"),
                             (dict(control, crash_reports=[CRASH]), "it crashed"), (dict(control, to=1799999), "it lasted 1799999 ms"),
                             (dict(control, status="timeout"), "it did not finish")):
            self.verdict("INCOMPLETE", "without_node's is unknown: " + why, self.grown("with_node", 5121), spoiled)
            self.assertIn("without_node's is unknown: " + why, self.passes(self.grown("with_node", 5120), spoiled))

    def test_pages_whose_growth_came_in_a_step_forgive_nothing(self):
        """A step may be chance, and hide as large a leak of ours."""
        def control(first, second):
            used = (20000, 20000 + first, 20000 + first + second)
            return n4("without_node") | {"marks": [{"minute": minute, "malloc": kb, "closed": True}
                                                   for minute, kb in zip((10, 20, 30), used)]}
        for first, second in ((5000, 10120), (10120, 5000), (-2560, 2560)):
            self.assertIn("so 5000 are", self.passes(self.grown("with_node", first + second + 5000), control(first, second)))
        for first, second in ((5000, 10121), (10121, 5000), (-2560, 2561), (2500, 28220)):
            why = "without_node's is unknown: it grew %d KB from minute 10 to 20 and %d from 20 to 30, over 5120 apart" % (first, second)
            self.verdict("INCOMPLETE", why, self.grown("with_node", 30720), control(first, second))
            self.assertIn(why, self.passes(self.grown("with_node", 5120), control(first, second)))

    def test_too_few_pages_with_node_are_not_blamed_on_the_pages_alone(self):
        few = {"pages_opened": 300, "pages_closed": 299}
        for changed in (few, {"pages_per_minute": [1] * 30}):
            with_node = self.grown("with_node", 5121) | changed
            self.verdict("INCOMPLETE", "nothing is subtracted, since with_node's own pages are no measure: ", with_node)
            self.assertNotIn("without_node's is unknown", judged(with_node)["n4"][1])

    def test_a_point_that_shows_nothing(self):
        for n, minute in ((0, 10), (2, 30)):
            for spoiled, words in ((dict(drained=False), "work was under way at minute %d" % minute), (dict(worker=None), "worker is not"),
                                   (dict(main={"heap": 0, "external": 0}), "minute %d is 0" % minute)):
                points = lived()
                points[n].update(spoiled)
                self.verdict("INCOMPLETE", words, n4("with_node") | {"live": points})
            self.verdict("INCOMPLETE", "no live heap at minute %d" % minute, n4("work_only") | {"live": lived()[:n] + lived()[n + 1:]})
        # the middle one and the one at rest are only said
        self.passes(n4("with_node") | {"live": [lived()[0], lived()[2]]})

    def test_resident_memory_is_recorded_and_decides_nothing(self):
        """The plan's ten-minute limit, whose verdict it was in run A."""
        for changed, words in (((n4("with_node", grew=50),),
                                "grew 50.0 MB with Node and 0.0 without, peaks 250 and 200 MB: within the ten-minute limit"),
                               ((n4("with_node", grew=51),), "PAST the ten-minute limit of 50 MB, and 51.0 over the control's"),
                               ((n4("with_node", grew=60), n4("without_node", grew=35)), "the pages grow without Node too"),
                               ((n4("work_only", grew=60),), "work_only grew 60.0 MB from minute 2 to 10 and 0.0 from 10 to 30"),
                               ((n4("with_node", minute2=900),), "peaks 900 and 200 MB")):
            self.assertIn(words, self.passes(*changed))

    def test_where_resident_growth_is_measured(self):
        def shaped(size):
            return n4("with_node") | {"rss": [[ms, size(ms) * 1024] for ms in SAMPLED]}
        for size, words in ((lambda ms: 100 if ms < 90000 else 300, "grew 0.0 MB with Node"),
                            (lambda ms: 400 if 200000 < ms < 500000 else 100, "grew 0.0 MB with Node"),
                            (lambda ms: 100 if ms <= 120000 else 300, "grew 200.0 MB with Node"),
                            (lambda ms: 100 if ms < 570000 else 300, "grew 200.0 MB with Node"),
                            (lambda ms: 100 if ms < 1770000 else 300, "with_node grew 0.0 MB from minute 2 to 10 and 200.0 from 10 to 30"),
                            # a median: a third of the samples out of line changes nothing
                            (lambda ms: 400 if 590000 < ms <= 600000 else 100, "grew 0.0 MB with Node")):
            self.assertIn(words, self.passes(shaped(size)))
        moved = n4("with_node", grew=60)
        moved.update({"from": 5000, "to": 1875000}, rss=[[ms + 5000, kb] for ms, kb in moved["rss"]])
        self.assertIn("grew 60.0", self.passes(moved))

    def test_a_recorded_value_that_is_lost_is_counted(self):
        for changed, words in ((dict(n4("without_node"), status="timeout"), "without_node: it did not finish"),
                               (n4("without_node", to=1799999), "without_node: it lasted 1799999 ms"),
                               (n4("without_node") | {"rss": []}, "without_node: only 0 memory samples"),
                               (n4("without_node", pages_opened=300, pages_closed=300, pages_per_minute=[10] * 30),
                                "without_node: 300 pages, and 360 with Node: not the same cycle"),
                               (n4("with_node") | {"rss": []}, "with_node: only 0 memory samples at minute 2"),
                               (n4("work_only") | {"rss": [[ms, 0] for ms in SAMPLED]}, "work_only: a memory sample at minute 2 is 0")):
            words = "NO ANSWER: resident memory: " + words
            found = judged(changed)
            self.assertEqual(("PASS", "PASS"), (found["n4"][0], found["run A"][0]))
            self.assertIn(words, found["n4"][1])
            self.assertIn("NO ANSWER: n4", found["run A"][1])
        gone = [one for one in GOOD if one["case"] != "without_node"]
        self.assertIn("without_node: no report", dict((probe, words) for probe, _, words in v.judge(log(gone)))["n4"])

    def test_crashes_and_losses(self):
        for case in ("with_node", "work_only"):
            self.verdict("FAIL", case + ": it crashed", n4(case, crash_reports=[CRASH]))
            for name in v.N4_WORK:
                work = lambda **changes: dict(n4(case)["work"], **{name: dict(n4(case)["work"][name], **changes)})
                self.verdict("FAIL", name + ": 21000 begun and 20999 completed", n4(case, work=work(done=20999)))
                self.verdict("FAIL", name + ": 1 wrong checksums", n4(case, work=work(bad=1)))
                for minutes in ([599] + [700] * 29, [700] * 29 + [599], [700] * 29):
                    self.verdict("INCOMPLETE", "%s: %s: too little %s load" % (case, name, name), n4(case, work=work(per_minute=minutes)))
                self.passes(n4(case, work=work(begun=18000, done=18000, per_minute=[600] * 30 + [0])))
                self.verdict("INCOMPLETE", "%s: 21001 in its minutes" % name, n4(case, work=work(per_minute=[700] * 30 + [1])))
        # known at once, whatever became of the control
        self.verdict("FAIL", "it crashed", n4("with_node", crash_reports=[CRASH]), dict(n4("without_node"), status="timeout"))

    def test_the_pages(self):
        few = lambda minutes: dict(pages_opened=sum(minutes), pages_closed=sum(minutes), pages_per_minute=minutes)
        self.assertIn("6 to 6 pages a minute", self.passes(n4("with_node", **few([6] * 30)), n4("without_node", **few([6] * 30))))
        for minutes in ([5] + [6] * 29, [12] * 29 + [5], [12] * 29):
            self.verdict("INCOMPLETE", "too few pages", n4("with_node", **few(minutes)))
        self.verdict("INCOMPLETE", "360 pages opened and 359 closed", n4("with_node", pages_closed=359))
        self.verdict("INCOMPLETE", "361 in its minutes", n4("with_node", pages_per_minute=[12] * 30 + [1]))

    def test_how_long(self):
        for case in ("with_node", "work_only"):
            self.verdict("INCOMPLETE", "%s: it lasted 1799999 ms" % case, n4(case, to=1799999))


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
                for code in ("-25293", "-25308", "-25300"):
                    self.verdict("FAIL", "(%s)" % code, n8(case, **{name: code}))
                self.verdict("INCOMPLETE", "%s is -25291" % name, n8(case, **{name: "-25291"}))
            self.verdict("FAIL", "B can read A's item", n8(case, b_reads_a="read"))
            self.verdict("INCOMPLETE", "b_reads_a is -25300", n8(case, b_reads_a="-25300"))
            self.passes(n8(case, b_reads_a="-25293"))
            self.verdict("INCOMPLETE", "a dialog", n8(case, interaction_off=False))
            self.verdict("INCOMPLETE", "B can't read its own", n8(case, b_reads_own="-25308"))
            self.verdict("INCOMPLETE", "bytes did not change", n8(case, runtime_after="aa"))
            # one missing answer does not hide another's failure
            self.verdict("FAIL", "B can read A's item", dict((k, x) for k, x in n8(case, b_reads_a="read").items() if k != "a_reads_own"))
        # what nobody judges changes no verdict, but that it was not answered comes first, and beside the whole run's verdict
        self.assertEqual("", judged()["run A"][1])
        self.assertNotIn("NO ANSWER", judged()["n8"][1])
        for name in v.N8_RECORDED:
            for answer in ("no answer: [Errno 13] Permission denied", "crashed: signal 11", "-25300", "", None, 5):
                found = judged(n8("addon", **{name: answer}))
                self.assertEqual("PASS", found["n8"][0])
                self.assertTrue(found["n8"][1].startswith("NO ANSWER: addon: %s: %s" % (name, answer)), found["n8"][1])
                self.assertEqual(("PASS", "but 1 recorded question has NO ANSWER: n8"), found["run A"])
        self.assertIn("NO ANSWER: addon: update_reads_a: not recorded",
                      judged(dict((k, x) for k, x in n8("addon").items() if k != "update_reads_a"))["n8"][1])
        both = judged(n8("addon", update_reads_a="x"), n8("safestorage", update_reads_a="x", b_reads_a="read"))
        self.assertEqual(("FAIL", "but 2 recorded questions have NO ANSWER: n8"), both["run A"])
        self.assertNotIn("NO ANSWER", judged(n8("addon", update_reads_a="read, with Keychain interaction on"))["n8"][1])
        self.assertIn("copied_launcher_reads_a -25308", judged(n8("addon", copied_launcher_reads_a="-25308"))["n8"][1])


if __name__ == "__main__":
    unittest.main()
