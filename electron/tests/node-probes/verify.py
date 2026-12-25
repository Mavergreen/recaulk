#!/usr/bin/env python3
# platform: host-agnostic -- python3, off the guest
# spec: .superpowers/plans/2026-12-25-electron-stage4.md "Run A" -- the limits and the verdict tables are the plan's.
#       A limit marked "ours" is one the plan leaves open. test_verify.py holds a failing log for each rule
"""usage: verify.py LOG

Judges run A of the Electron runtime's stage 4 from its job log: one verdict per probe, then "run A: KIND". Exit 0
only when that is PASS. The kinds, worst first:

  FAIL          a limit was passed, or something happened that must not
  INCOMPLETE    something is missing: a line, a field, a control, the state a case is about, or time ran out
  INCONCLUSIVE  only the clock says no, and the guest was slow or may have been
  VIEW LEAK     N4 only: the views grow without Node too
  MAINTAINER    N5 only: measured, and over the limit past which the maintainer hears of it
  PASS          for N5, "recorded"

THE LOG FORMAT. A report is one line, anywhere in a line of the log, and at most 16000 characters long:

  ELECTRON-NODE-PROBE {"probe": "n1", "case": "real:panel", "status": "ok", ...}

Each case below is reported exactly once. "status" is "ok", "timeout" or "crashed", with a "reason" beside the last two;
a probe that can't report is reported by what started it. Numbers are finite; no key appears twice in an object. "MS" is
a number of milliseconds on one clock that every process of the guest shares (mach_absolute_time). "from" and "to" are
the MS between which a case was in the state it is about. Lists of times are in order and go on for a second or so
before "from" and after "to". A value that could not be had is left out, never made up.

guest   session, nobody    one for each half of the run: the logged-in one, and N7's with nobody logged in
  fresh_user   true: the probes' user was made for this run
  pf_before, pf_after, mip, keychain    as in electron/tests/probes/guest-run.sh's lane line; "nobody" has no keychain
  webkit       session only: {"path", "version", "mapped_current_version"}, as in the session probe of electron/tests/probes
jitter  session, nobody    an idle process with a 50 ms run-loop timer and nothing else, for 10 s
  from, to, fires: [MS...]
first   the tests that may crash, which run before anything else. Each run is {"exit": N or null, "signal": N or null}
  closed_fds              runs, each also with "closed": [0], [1], [2] and [0, 1, 2]
  snapshot_garbage, snapshot_other_release    one run, also with "snapshot_used"
  exit_under_load         20 runs, each asked for status 23
n1      planted:CASE, then real:CASE, for CASE in panel, sheet, menu, resize; then idle
  program        the SHA-256 of the probe's executable, the same in every case but idle
  pump           the modes Node's pump is in: "default" when planted, "common" when real
  uv_run_nested  how often uv_run was entered while it was running. Entries, not refused wakeups
  modes          names of run loop modes, e.g. ["kCFRunLoopDefaultMode", "NSModalPanelRunLoopMode"]
  control        [[MS, MODE, SHEET]...], one for each fire of the 50 ms timer in the common modes, which never touches
                 Node: MODE is currentMode's index in modes, SHEET whether the window has an attachedSheet
  default        [MS...], the fires of the 50 ms timer in the default mode only
  node           [MS...], the fires of Node's 50 ms interval
  reads          [[BEGAN, ENDED]...]: each fire of that interval begins an fs.readFile. ENDED is null for one that never did
  idle has instead: from, to; cpu_ms, the CPU time the idle app used between them; node_after, whether Node answered
                 after "to"; control_ms and control_cpu_ms, how long the same process then ran a busy loop, and the CPU
                 time the same call gave for that
n1b     idle, busy         one process, idle first
  pid, from, to
  events         [[POSTED, HANDLED]...]: the same events, posted at the same intervals from another process or thread.
                 HANDLED is null for one that never was
  immediates, reads    setImmediate callbacks run, and file reads completed, between from and to
n2      covered:held, hidden:held, covered:free, hidden:free    with the NSProcessInfo activity, and without it
  from, to; node: [MS...] and control: [MS...], the fires of Node's 1 s timer, and of the other process's
  state_held     true: the window was covered (occlusionState) or the app hidden (isHidden) at every fire of the control
n3      quit, logout, exit_menu, exit_modal, exit_will_quit, exit_webkit_delegate, term_twice, int, hup, fatal
                 The app sets process.exitCode to 23 first, and calls process.exit(23). An AppKit ending gives 0, so this
                 tells them apart. fatal is an exception that nothing catches
  exit, signal   as the parent's waitpid says; one of them is null
  gone_ms        from the request (for term_twice, the second signal) until the process was gone; null if it never was
  waited_ms      how long the probe waited for that
  will_quit, quit      how often each event was emitted
  crash_reports  the names of the new crash reports
  logout_answer  logout only: what applicationShouldTerminate: returned, "NSTerminateLater" for one
  load           {"views": live WKWebViews, "prompt_waiting": bool, "worker_busy": bool, "file": N, "crypto": N, "gc": N}, the
                 last three being operations finished before the request
n4      with_node, without_node
  from, to
  rss            [[MS, KB]...], the host's resident memory, at least once a second
  pages_opened, pages_closed; crash_reports
  work           with_node only: {"file", "socket", "worker", "kevent64"}, each {"begun": N, "done": N, "bad": N}; bad counts
                 wrong checksums
n5      addon, addon_no_libnode, app
  signal         what ended the crashed process
  waited_ms      how long the probe waited for what follows; a null below means that it had not happened by then
  held_ms        until the process was gone. app has instead: open_ms, until `open` had started a new one, and
                 relaunch_ms, until app.relaunch's wait ended
n6      main:on, worker:on, spawnSync:on, main:off, worker:off, spawnSync:off    who starts the children; the atfork handler
  views          live WKWebViews
  children       {"ordinary", "cwd", "detached", "both"}, each {"open": [FD...], "asked": [FD...]}: the child's own list of its
                 open descriptors, and those above 2 that stdio passed it. At least one is passed to each child
n7      nobody, session    run-as-Node, starting with `-p` of the text "run-as-node ok"
  console_owner  the owner of /dev/console: "root" with nobody logged in
  exit, stdout; images: [PATH...], everything mapped
  starts_ms, node_starts_ms    20 starts each: with `-e 0`, and `node24/bin/node -e 0`
  session also has: denials, control_denials: [TEXT...], what the sandbox logged for it, and for a program that asks for
                 the window server under the same profile; listed, control_listed: whether lsappinfo lists it, and an app
n7b     open
  daemon_alive   whether the daemon ran from inside the bundle, before and after
  started, control_started     whether `open` started a new process of the app, with the daemon running and without it
n8      addon, safestorage    who made the item. Each answer is "read", "denied", "absent", or the OSStatus as text
  a_reads_own, b_reads_a, b_reads_own, a_reads_after_change, node_mode_reads_a
  runtime_before, runtime_after    the SHA-256 of the runtime's changed file
  copied_launcher_reads_a          recorded for the maintainer, not judged
"""
import importlib.util
import json
import math
import os
import re
import sys

MARK = "ELECTRON-NODE-PROBE "
HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("probes_verify", os.path.join(HERE, os.pardir, "probes", "verify.py"))
probes = importlib.util.module_from_spec(_spec)  # the lane's rules and the pinned WebKit
_spec.loader.exec_module(probes)

# ---- the limits, set before the run

LATE_SHARE = 0.9              # N1: a timer is late under this share of the expected fires,
LATE_GAP_MS = 250             # or with a gap over this
N1_PERIOD_MS = 50
N1_CASE_MS = 10000
N1_SILENT_MS = 2000
N1_READ_MS = 250
N1_IDLE_MS = 30000
N1_IDLE_PERCENT = 1.0
N1_MODES = {"panel": "NSModalPanelRunLoopMode", "menu": "NSEventTrackingRunLoopMode",
            "resize": "NSEventTrackingRunLoopMode", "sheet": None}      # a sheet runs no nested loop
N1_PLANTED = {"panel": "FAIL", "menu": "FAIL", "resize": "FAIL", "sheet": "PASS"}

N1B_MS = 30000
N1B_95TH_MS = 50
N1B_MOST_MS = 100
N1B_READS = 10000
N1B_EVENTS = 100              # ours: the fewest that give a 95th percentile a meaning
N1B_IMMEDIATES = 30000        # ours: 1000 a second. The slowest storm of M5 ran 6156
N1B_BETWEEN_MS = 10000        # ours: the control is "just before"

N2_MS = 120000
N2_GAP_MS = 1500

ENDING_STATUS = 23            # ours, as the format says
FATAL_STATUS = 1              # Node's, for an exception nothing catches: `node -e 'throw 1'` on 24.24.0, 2026-12-25
SIGTERM = 15
N3_HANG_MS = 5000
N3_WAIT_MS = 30000            # ours: one still there after this hangs, however slow the guest
N3_VIEWS = 2
# (exit status, signal, will-quit, quit); None: recorded, not judged, except that neither event may come twice
N3_CASES = {
    "quit": (ENDING_STATUS, None, 1, 1),
    "logout": (ENDING_STATUS, None, 1, 1),
    "exit_menu": (ENDING_STATUS, None, None, None),
    "exit_modal": (ENDING_STATUS, None, None, None),
    "exit_will_quit": (ENDING_STATUS, None, 1, None),
    "exit_webkit_delegate": (ENDING_STATUS, None, None, None),
    "term_twice": (None, SIGTERM, None, None),
    "int": (ENDING_STATUS, None, 1, 1),
    "hup": (ENDING_STATUS, None, 1, 1),
    "fatal": (FATAL_STATUS, None, None, None),
}

MINUTE_MS = 60000
N4_MS = 10 * MINUTE_MS
N4_FROM_MINUTE, N4_TO_MINUTE = 2, 10
N4_MEDIAN_MS = 30000          # the 30 s that end at each of those minutes
N4_SAMPLES = 20               # ours: the fewest in those 30 s
N4_GROWTH_KB = 50 * 1024
N4_OVER_CONTROL_KB = 25 * 1024
N4_PAGES = 20
N4_PAGES_APART = 0.1          # ours: how far apart the two runs' page counts may be, as a share of Node's
N4_WORK = ("file", "socket", "worker", "kevent64")

N5_MOST_MS = 60000
N6_CHILDREN = ("ordinary", "cwd", "detached", "both")
N6_LEAK_WITHOUT = ("cwd", "detached", "both")   # M18: all three inherit when nothing marks the descriptors
N7_STARTS = 20
N7_SLOWER_MS = 100
N7_SAYS = "run-as-node ok"
N7_BANNED = re.compile(r"/(AppKit|WebKit|WebKit2|WebKitLegacy|WebCore)\.framework/")
N7_LIBNODE = re.compile(r"/libnode\.137\.dylib$")
FIRST_CLOSED = ([0], [1], [2], [0, 1, 2])
FIRST_EXITS = 20

CASES = {
    "guest": ("session", "nobody"),
    "jitter": ("session", "nobody"),
    "first": ("closed_fds", "snapshot_garbage", "snapshot_other_release", "exit_under_load"),
    "n1": tuple("%s:%s" % (run, case) for run in ("planted", "real") for case in N1_MODES) + ("idle",),
    "n1b": ("idle", "busy"),
    "n2": ("covered:held", "hidden:held", "covered:free", "hidden:free"),
    "n3": tuple(N3_CASES),
    "n4": ("with_node", "without_node"),
    "n5": ("addon", "addon_no_libnode", "app"),
    "n6": tuple("%s:%s" % (who, handler) for handler in ("on", "off") for who in ("main", "worker", "spawnSync")),
    "n7": ("nobody", "session"),
    "n7b": ("open",),
    "n8": ("addon", "safestorage"),
}

KINDS = ("FAIL", "INCOMPLETE", "INCONCLUSIVE", "VIEW LEAK", "MAINTAINER", "PASS")


class Incomplete(Exception):
    """What a verdict needs is not there."""


class Findings(object):
    """What was found about one probe; the worst kind is its verdict."""

    def __init__(self):
        self.said, self.notes = [], []

    def add(self, kind, text):
        self.said.append((kind, text))

    def note(self, text):
        self.notes.append(text)

    def verdict(self):
        said = sorted(self.said, key=lambda one: KINDS.index(one[0]))
        return said[0][0] if said else "PASS", "; ".join([text for _, text in said] + self.notes)


# ---- the log

def once(pairs):
    found = dict(pairs)
    if len(found) != len(pairs):
        raise ValueError("a key twice")
    return found


def finite(text):
    value = float(text)
    if not math.isfinite(value):
        raise ValueError(text)
    return value


def read_log(lines):
    """({(probe, case): [report...]}, what is wrong with the log's own lines)"""
    reports, bad = {}, []
    for line in lines:
        text = line.partition(MARK)[2].strip()
        if not text.startswith("{"):  # a job log also echoes the scripts that print these lines
            continue
        try:
            report = json.loads(text, object_pairs_hook=once, parse_float=finite, parse_constant=finite)
        except ValueError as error:
            bad.append("a line can't be read (%s): %s" % (error, text[:60]))
            continue
        name = (report.get("probe"), report.get("case"))
        if not isinstance(name[0], str) or name[1] not in CASES.get(name[0], ()):
            bad.append("no such case: %s %s" % name)
            continue
        reports.setdefault(name, []).append(report)
    return reports, bad


# ---- what a report holds. Each raises Incomplete for a field that is missing or is not what the format says

def number(value):
    return type(value) in (int, float) and value >= 0


def whole(value):
    return type(value) is int and value >= 0


def field(report, name, right, what):
    if name not in report:
        raise Incomplete("no %s" % name)
    if not right(report[name]):
        raise Incomplete("%s is not %s: %.60r" % (name, what, report[name]))
    return report[name]


def number_of(report, name):
    return field(report, name, number, "a number")


def count_of(report, name):
    return field(report, name, whole, "a count")


def flag_of(report, name):
    return field(report, name, lambda value: type(value) is bool, "true or false")


def text_of(report, name):
    return field(report, name, lambda value: isinstance(value, str) and value, "text")


def list_of(report, name, right, what):
    return field(report, name, lambda value: isinstance(value, list) and all(right(one) for one in value), "a list of " + what)


def object_of(report, name):
    return field(report, name, lambda value: isinstance(value, dict), "an object")


def names_of(report, name):
    return list_of(report, name, lambda one: isinstance(one, str) and one, "names")


def maybe(report, name, right=number, what="a number or null"):
    return field(report, name, lambda value: value is None or right(value), what)


def in_order(times, name):
    if times != sorted(times):
        raise Incomplete("%s is not in order" % name)
    return times


def times_of(report, name):
    return in_order(list_of(report, name, number, "times"), name)


def pairs_of(report, name):
    """[[from, to or null]...]"""
    pairs = list_of(report, name, lambda one: isinstance(one, list) and len(one) == 2 and number(one[0]) and
                    (one[1] is None or number(one[1]) and one[1] >= one[0]), "pairs of times")
    in_order([one[0] for one in pairs], name)
    return pairs


def window_of(report, least):
    start, end = number_of(report, "from"), number_of(report, "to")
    if end - start < least:
        raise Incomplete("it lasted %d ms, not %d" % (end - start, least))
    return start, end


def inside(times, start, end):
    return [ms for ms in times if start <= ms <= end]


def gaps(times, start, end):
    """The stretches of the window without a fire, its two ends included."""
    edges = [start] + inside(times, start, end) + [end]
    return list(zip(edges, edges[1:]))


def longest_gap(times, start, end):
    return max(b - a for a, b in gaps(times, start, end))


def late(times, start, end, period):
    return (len(inside(times, start, end)) < LATE_SHARE * (end - start) / period
            or longest_gap(times, start, end) > LATE_GAP_MS)


def median(values):
    values, half = sorted(values), len(values) // 2
    return values[half] if len(values) % 2 else (values[half - 1] + values[half]) / 2.0


class Run(object):
    """The run's reports, and the guest's idle jitter, which goes beside every miss by timing alone."""

    def __init__(self, reports):
        self.reports = reports

    def one(self, probe, case):
        """The case's one report, from a probe that finished."""
        found = self.reports.get((probe, case), [])
        if len(found) != 1:
            raise Incomplete("reported %d times" % len(found) if found else "no report")
        if found[0].get("status") != "ok":
            raise Incomplete("it did not finish: %s, %s" % (found[0].get("status"), found[0].get("reason")))
        return found[0]

    def crashed(self, probe, case):
        """Whether any report of the case says that its process crashed."""
        return any(report.get("status") == "crashed" or report.get("crash_reports")
                   for report in self.reports.get((probe, case), []))

    def jitter(self, half):
        try:
            report = self.one("jitter", half)
            start, end = window_of(report, N1_CASE_MS)
            fires = times_of(report, "fires")
            return "the guest's idle 50 ms timer had gaps up to %d ms" % longest_gap(fires, start, end)
        except Incomplete as why:
            return "the guest's idle jitter is unknown: %s" % why


def each(found, cases, judge):
    """Judges each of CASES; what one case lacks makes that case INCOMPLETE, and the others are still judged."""
    for case in cases:
        try:
            judge(case)
        except Incomplete as why:
            found.add("INCOMPLETE", "%s: %s" % (case, why))


# ---- the guest

def judge_guest(run, found):
    def half(case):
        report = run.one("guest", case)
        if not flag_of(report, "fresh_user"):
            found.add("INCOMPLETE", "%s: the user is not a fresh one" % case)
        if case == "nobody":
            report = dict(report, keychain="none is needed")
        lane = probes.judge_lane([report])
        if lane != "PASS":
            kind, _, why = lane.partition(" ")
            found.add(kind, "%s: %s" % (case, why))
        if case == "nobody":
            return  # N7 loads no WebKit
        webkit = object_of(report, "webkit")
        if not probes.pinned_webkit(webkit):
            found.add("INCOMPLETE", "%s: this is not the pinned WebKit: %s" % (case, json.dumps(webkit, sort_keys=True)))
    each(found, CASES["guest"], half)


def judge_jitter(run, found):
    def half(case):
        report = run.one("jitter", case)
        start, end = window_of(report, N1_CASE_MS)
        if not inside(times_of(report, "fires"), start, end):
            raise Incomplete("the timer never fired")
        found.note("%s: %s" % (case, run.jitter(case)))
    each(found, CASES["jitter"], half)


# ---- the tests that may crash

def judge_first(run, found):
    def ended(case, one, status):
        got = (maybe(one, "exit", whole, "a status or null"), maybe(one, "signal", whole, "a signal or null"))
        if got != (status, None):
            found.add("FAIL", "%s: it ended with status %s, signal %s, not status %d" % ((case,) + got + (status,)))

    def judge(case):
        if run.crashed("first", case):
            found.add("FAIL", "%s: it crashed" % case)
        runs = list_of(run.one("first", case), "runs", lambda one: isinstance(one, dict), "objects")
        for one in runs:
            ended(case, one, ENDING_STATUS if case == "exit_under_load" else 0)
        if case == "closed_fds":
            closed = [list_of(one, "closed", whole, "descriptors") for one in runs]
            absent = [want for want in FIRST_CLOSED if want not in closed]
            if absent:
                raise Incomplete("not tried with these closed: %s" % absent)
        elif case == "exit_under_load":
            if len(runs) != FIRST_EXITS:
                raise Incomplete("%d runs, not %d" % (len(runs), FIRST_EXITS))
        else:
            if len(runs) != 1:
                raise Incomplete("%d runs, not 1" % len(runs))
            if flag_of(runs[0], "snapshot_used"):
                found.add("FAIL", "%s: Node used the bad snapshot" % case)
    each(found, CASES["first"], judge)


# ---- N1

def n1_case(report, case, pump):
    """(kind, words) by "N1's verdict", whose first row judge_n1 has already read."""
    if text_of(report, "pump") != pump:
        raise Incomplete("Node's pump was in the %s modes, not the %s" % (report["pump"], pump))
    count_of(report, "uv_run_nested")
    start, end = window_of(report, N1_CASE_MS)
    modes = names_of(report, "modes")
    marks = list_of(report, "control", lambda one: isinstance(one, list) and len(one) == 3 and number(one[0]) and
                    whole(one[1]) and one[1] < len(modes) and type(one[2]) is bool, "[time, mode, sheet]")
    control = in_order([one[0] for one in marks], "control")
    marks = [one for one in marks if start <= one[0] <= end]
    default, node, reads = times_of(report, "default"), times_of(report, "node"), pairs_of(report, "reads")

    if N1_MODES[case] is None:
        if not marks or not all(attached for _, _, attached in marks):
            raise Incomplete("the sheet was not attached all through")
    else:
        if N1_MODES[case] not in [modes[mode] for _, mode, _ in marks]:
            raise Incomplete("%s was never seen" % N1_MODES[case])
        if inside(default, start, end):
            raise Incomplete("the default-mode timer kept firing, so the loop did not leave that mode")
        if not default:
            raise Incomplete("the default-mode timer never fired, so its silence shows nothing")

    signs = sorted(node + [ended for _, ended in reads if ended is not None])  # of life
    for a, b in gaps(signs, start, end):
        if b - a >= N1_SILENT_MS and [ms for ms in control if a < ms < b]:
            return "FAIL", "Node was silent for %d ms while the control fired" % (b - a)
    # a read that never ended lasted at least until the case did
    lasted = [(end if ended is None else ended) - began for began, ended in reads
              if began < end and (ended is None or ended > start)]
    slowest = max(lasted or [0])
    numbers = "Node %d fires, gap %d ms; control %d, %d ms; slowest read %d ms" % (
        len(inside(node, start, end)), longest_gap(node, start, end), len(marks), longest_gap(control, start, end), slowest)
    if late(control, start, end, N1_PERIOD_MS):
        return "INCONCLUSIVE", "the control was late too: " + numbers
    if late(node, start, end, N1_PERIOD_MS):
        return "FAIL", "Node was late: " + numbers
    if slowest > N1_READ_MS:
        return "FAIL", "a read was slow: " + numbers
    begun = len(inside([began for began, _ in reads], start, end))
    if begun < LATE_SHARE * (end - start) / N1_PERIOD_MS:
        raise Incomplete("only %d reads were begun" % begun)
    return "PASS", numbers


def n1_idle(run, found):
    report = run.one("n1", "idle")
    start, end = window_of(report, N1_IDLE_MS)
    percent = 100.0 * number_of(report, "cpu_ms") / (end - start)
    if percent > N1_IDLE_PERCENT:
        found.add("FAIL", "idle: the app used %.1f%% of a CPU" % percent)
    if not flag_of(report, "node_after"):
        raise Incomplete("Node did not answer afterwards, so a stopped Node may be why it was idle")
    spent, control = number_of(report, "control_ms"), number_of(report, "control_cpu_ms")
    if not spent or 100.0 * control / spent <= N1_IDLE_PERCENT:
        raise Incomplete("the busy loop did not show in the CPU time, so nothing would")
    found.note("idle: %.2f%% of a CPU" % percent)


def judge_n1(run, found):
    # the first row of the table: whatever else is missing, and in whichever report
    for (probe, case), reports in sorted(run.reports.items()):
        if probe == "n1" and [one for one in reports if number(one.get("uv_run_nested")) and one["uv_run_nested"]]:
            found.add("FAIL", "%s: uv_run was entered inside uv_run" % case)
    # "separately": its limit holds whatever the cases say
    each(found, ("idle",), lambda case: n1_idle(run, found))

    programs, verdicts = set(), {}
    for case in CASES["n1"][:-1]:
        kind, _, name = case.partition(":")
        try:
            report = run.one("n1", case)
            programs.add(text_of(report, "program"))
            verdicts[case] = n1_case(report, name, "default" if kind == "planted" else "common")
        except Incomplete as why:
            verdicts[case] = ("INCOMPLETE", str(why))
    wrong = ["planted:%s came out %s, not %s (%s)" % (name, verdicts["planted:" + name][0], want, verdicts["planted:" + name][1])
             for name, want in N1_PLANTED.items() if verdicts["planted:" + name][0] != want]
    if len(programs) > 1:
        wrong.append("the planted and the real cases ran different programs")
    if wrong:
        found.add("INCOMPLETE", "the probe was not seen to fail as it must: " + "; ".join(wrong))
    for case, (kind, words) in verdicts.items():
        if case.startswith("real:"):
            # a probe that is not seen to fail says nothing, for or against
            if wrong:
                found.note("%s: %s, %s" % (case, kind, words))
            else:
                found.add(kind, "%s: %s" % (case, words))


# ---- N1b

def waits(report, part):
    start, end = window_of(report, N1B_MS)
    events = [one for one in pairs_of(report, "events") if start <= one[0] <= end]
    if len(events) < N1B_EVENTS:
        raise Incomplete("%s: only %d events" % (part, len(events)))
    return sorted(float("inf") if handled is None else handled - posted for posted, handled in events)


def judge_n1b(run, found):
    def judge(_):
        idle, busy = (run.one("n1b", part) for part in ("idle", "busy"))
        control, probe = waits(idle, "idle"), waits(busy, "busy")
        if count_of(idle, "pid") != count_of(busy, "pid"):
            raise Incomplete("the control ran in another process")
        if not 0 <= busy["from"] - idle["to"] <= N1B_BETWEEN_MS:
            raise Incomplete("the control did not run just before")
        if len(control) != len(probe):
            raise Incomplete("%d events in the control and %d with Node busy" % (len(control), len(probe)))
        if control[-1] == float("inf"):
            raise Incomplete("the control lost events")
        if count_of(idle, "immediates") or count_of(idle, "reads"):
            raise Incomplete("Node was not idle during the control")
        seen = [(values[int(math.ceil(0.95 * len(values))) - 1], values[-1]) for values in (control, probe)]
        words = "95th percentile and longest wait: idle %.0f and %.0f ms, busy %.0f and %.0f ms" % (seen[0] + seen[1])
        slow = [at > N1B_95TH_MS or most > N1B_MOST_MS for at, most in seen]
        if slow == [False, True]:
            found.add("FAIL", words)
        elif slow[0]:
            found.add("INCONCLUSIVE", "the control was late: " + words)
        else:
            # a light load can only have helped, so it undoes a pass and not a failure
            if count_of(busy, "reads") < N1B_READS or count_of(busy, "immediates") < N1B_IMMEDIATES:
                raise Incomplete("Node was not busy: %d reads, %d immediates" % (busy["reads"], busy["immediates"]))
            found.note(words)
    each(found, ("both parts",), judge)


# ---- N2

def judge_n2(run, found):
    napped = []

    def judge(case):
        report = run.one("n2", case)
        start, end = window_of(report, N2_MS)
        node, control = times_of(report, "node"), times_of(report, "control")
        if not inside(control, start, end):
            raise Incomplete("the control never fired")
        if not flag_of(report, "state_held"):
            raise Incomplete("the window was not %s all through" % case.partition(":")[0])
        gap, control_gap = longest_gap(node, start, end), longest_gap(control, start, end)
        words = "%s: longest gap %d ms, the control's %d ms" % (case, gap, control_gap)
        if case.endswith(":free"):
            if gap > N2_GAP_MS >= control_gap:
                napped.append(case)
            found.note(words)
        elif control_gap > N2_GAP_MS:
            found.add("INCONCLUSIVE", "the control was late, " + words)
        elif gap > N2_GAP_MS:
            found.add("FAIL", words)
        else:
            found.note(words)
    each(found, CASES["n2"], judge)
    found.notes.insert(0, "App Nap seen without the activity" if napped else "App Nap not seen")


# ---- N3

def judge_n3(run, found):
    def judge(case):
        status, signal, will_quit, quit = N3_CASES[case]
        if run.crashed("n3", case):
            found.add("FAIL", "%s: it crashed" % case)
        report = run.one("n3", case)
        names_of(report, "crash_reports")
        gone, waited = maybe(report, "gone_ms"), number_of(report, "waited_ms")
        if gone is None and waited < N3_WAIT_MS:
            raise Incomplete("it was still there after %d ms, and nobody waited longer" % waited)
        if gone is None:
            found.add("FAIL", "%s: it hung, for %d ms at least" % (case, waited))
        else:
            got = (maybe(report, "exit", whole, "a status or null"), maybe(report, "signal", whole, "a signal or null"))
            if got != (status, signal):
                found.add("FAIL", "%s: status %s, signal %s, not %s, %s" % ((case,) + got + (status, signal)))
            if gone > N3_HANG_MS:
                found.add("INCONCLUSIVE", "%s: gone only after %d ms; %s" % (case, gone, run.jitter("session")))
        for name, want in (("will_quit", will_quit), ("quit", quit)):
            times = count_of(report, name)
            if times > 1 or want is not None and times != want:
                found.add("FAIL", "%s: %s came %d times" % (case, name.replace("_", "-"), times))
        if case == "logout" and text_of(report, "logout_answer") != "NSTerminateLater":
            found.add("FAIL", "logout: the app answered %s" % report["logout_answer"])
        load = object_of(report, "load")
        light = ([] if count_of(load, "views") >= N3_VIEWS else ["views"]) + \
            [name for name in ("prompt_waiting", "worker_busy") if not flag_of(load, name)] + \
            [name for name in ("file", "crypto", "gc") if not count_of(load, name)]
        if light:
            raise Incomplete("the load lacked %s" % ", ".join(light))
        found.note("%s: %s ms, will-quit %d, quit %d" % (case, gone, report["will_quit"], report["quit"]))
    each(found, CASES["n3"], judge)


# ---- N4

def growth(report):
    """KB from minute 2 to minute 10, and the peak."""
    start, _ = window_of(report, N4_MS)
    rss = list_of(report, "rss", lambda one: isinstance(one, list) and len(one) == 2 and number(one[0]) and number(one[1]),
                  "[time, KB]")
    size = []
    for minute in (N4_FROM_MINUTE, N4_TO_MINUTE):
        end = start + minute * MINUTE_MS
        values = [kb for ms, kb in rss if end - N4_MEDIAN_MS <= ms <= end]
        if len(values) < N4_SAMPLES:
            raise Incomplete("only %d memory samples at minute %d" % (len(values), minute))
        if not all(values):
            raise Incomplete("a memory sample at minute %d is 0" % minute)
        size.append(median(values))
    return size[1] - size[0], max(kb for _, kb in rss)


def pages(report):
    opened, closed = count_of(report, "pages_opened"), count_of(report, "pages_closed")
    if opened < N4_PAGES or closed != opened:
        raise Incomplete("%d pages opened and %d closed" % (opened, closed))
    return opened


def judge_n4(run, found):
    def with_node(case):
        if run.crashed("n4", case):
            found.add("FAIL", "it crashed")
        report = run.one("n4", case)
        names_of(report, "crash_reports")
        work = object_of(report, "work")
        for name in N4_WORK:
            load = object_of(work, name)
            begun, done, wrong = (count_of(load, part) for part in ("begun", "done", "bad"))
            if done != begun:
                found.add("FAIL", "%s: %d begun and %d completed" % (name, begun, done))
            if wrong:
                found.add("FAIL", "%s: %d wrong checksums" % (name, wrong))
            if not begun:
                raise Incomplete("there was no %s load" % name)

    def memory(_):
        report, control = run.one("n4", "with_node"), run.one("n4", "without_node")
        if names_of(control, "crash_reports"):
            raise Incomplete("the run without Node crashed")
        opened, control_opened = pages(report), pages(control)
        if abs(opened - control_opened) > N4_PAGES_APART * opened:
            raise Incomplete("%d pages with Node and %d without: not the same cycle" % (opened, control_opened))
        (grew, peak), (control_grew, control_peak) = growth(report), growth(control)
        words = "grew %.1f MB with Node and %.1f without, peaks %.0f and %.0f MB" % tuple(
            kb / 1024.0 for kb in (grew, control_grew, peak, control_peak))
        if grew <= N4_GROWTH_KB:
            found.note(words)
        elif grew - control_grew > N4_OVER_CONTROL_KB:
            found.add("FAIL", words)
        else:
            found.add("VIEW LEAK", words)
    each(found, ("with_node",), with_node)
    each(found, ("memory",), memory)


# ---- N5 to N8

def judge_n5(run, found):
    def judge(case):
        report = run.one("n5", case)
        if not count_of(report, "signal"):
            raise Incomplete("no signal ended it, so it did not crash")
        waited = number_of(report, "waited_ms")
        for name in ("open_ms", "relaunch_ms") if case == "app" else ("held_ms",):
            took = maybe(report, name)
            if took is None and waited <= N5_MOST_MS:
                raise Incomplete("%s: not within %d ms, and nobody waited longer" % (name, waited))
            words = "%s, %s: %s" % (case, name, "over %d" % waited if took is None else "%d" % took)
            if took is None or took > N5_MOST_MS:
                found.add("MAINTAINER", words)
            else:
                found.note(words)
    found.note("recorded")
    each(found, CASES["n5"], judge)


def judge_n6(run, found):
    def judge(case):
        who, _, handler = case.partition(":")
        report = run.one("n6", case)
        children = object_of(report, "children")
        for name in N6_CHILDREN:
            child = object_of(children, name)
            opened, asked = (set(list_of(child, part, whole, "descriptors")) for part in ("open", "asked"))
            extra = sorted(fd for fd in opened - asked if fd > 2)
            if handler == "on" and extra:
                found.add("FAIL", "%s: the %s child inherited %s" % (who, name, extra))
            if handler == "off" and name in N6_LEAK_WITHOUT and not extra:
                raise Incomplete("the %s child inherited nothing without the handler either" % name)
            if not asked or asked - opened:
                raise Incomplete("the %s child did not see the descriptor it was passed, so its list shows nothing" % name)
        if not count_of(report, "views"):
            raise Incomplete("there was no live view")
    each(found, CASES["n6"], judge)


def judge_n7(run, found):
    def judge(case):
        report = run.one("n7", case)
        if (text_of(report, "console_owner") == "root") != (case == "nobody"):
            raise Incomplete("the console's owner was %s" % report["console_owner"])
        status = maybe(report, "exit", whole, "a status or null")
        said = field(report, "stdout", lambda value: isinstance(value, str), "text")
        if status != 0 or said.strip() != N7_SAYS:
            found.add("FAIL", "%s: status %s, and it said %.60r" % (case, status, said))
        images = names_of(report, "images")
        banned = [path for path in images if N7_BANNED.search(path)]
        if banned:
            found.add("FAIL", "%s: mapped %s" % (case, ", ".join(banned)))
        if not [path for path in images if N7_LIBNODE.search(path)]:
            raise Incomplete("libnode is not among the images, so the list shows nothing")
        if case == "session":
            denials, control = (names_of(report, name) for name in ("denials", "control_denials"))
            if denials:
                found.add("FAIL", "session: the sandbox denied it %s" % "; ".join(denials[:3]))
            if flag_of(report, "listed"):
                found.add("FAIL", "session: lsappinfo lists it")
            if not control:
                raise Incomplete("no denial was logged for the program that must have one")
            if not flag_of(report, "control_listed"):
                raise Incomplete("lsappinfo did not list the app it must")
        starts, node = (list_of(report, name, number, "times") for name in ("starts_ms", "node_starts_ms"))
        if len(starts) != N7_STARTS or len(node) != N7_STARTS:
            raise Incomplete("%d and %d starts, not %d" % (len(starts), len(node), N7_STARTS))
        words = "%s: %d ms a start, node %d" % (case, median(starts), median(node))
        if median(starts) - median(node) > N7_SLOWER_MS:
            found.add("INCONCLUSIVE", "%s; %s" % (words, run.jitter(case)))
        else:
            found.note(words)
    each(found, CASES["n7"], judge)


def judge_n7b(run, found):
    def judge(case):
        report = run.one("n7b", case)
        if not flag_of(report, "daemon_alive"):
            raise Incomplete("the daemon was not running")
        if not flag_of(report, "control_started"):
            raise Incomplete("`open` does not start the app without the daemon either")
        if not flag_of(report, "started"):
            found.add("FAIL", "`open` found the app already running")
    each(found, CASES["n7b"], judge)


def judge_n8(run, found):
    def judge(case):
        report = run.one("n8", case)
        doubts = []
        for name, fails, words in (
                ("a_reads_own", ("denied", "absent"), "A can't read its own item"),
                ("b_reads_a", ("read",), "B can read A's item"),
                ("a_reads_after_change", ("denied", "absent"), "A can't read its item after the runtime changed"),
                ("node_mode_reads_a", ("denied", "absent"), "run-as-Node under A's launcher is not A")):
            try:
                answer = text_of(report, name)
                if answer in fails:
                    found.add("FAIL", "%s: %s (%s)" % (case, words, answer))
                elif answer != ("denied" if name == "b_reads_a" else "read"):
                    doubts.append("%s is %s" % (name, answer))
            except Incomplete as why:
                doubts.append(str(why))
        if doubts:
            raise Incomplete(", ".join(doubts))
        if text_of(report, "b_reads_own") != "read":
            raise Incomplete("B can't read its own item, so its refusal of A's shows nothing")
        if text_of(report, "runtime_before") == text_of(report, "runtime_after"):
            raise Incomplete("the runtime's bytes did not change")
        found.note("for the maintainer, %s: A's launcher copied into another bundle: %s" % (
            case, text_of(report, "copied_launcher_reads_a")))
    each(found, CASES["n8"], judge)


JUDGES = {"guest": judge_guest, "jitter": judge_jitter, "first": judge_first, "n1": judge_n1, "n1b": judge_n1b,
          "n2": judge_n2, "n3": judge_n3, "n4": judge_n4, "n5": judge_n5, "n6": judge_n6, "n7": judge_n7,
          "n7b": judge_n7b, "n8": judge_n8}


def judge(lines):
    return judge_run(*read_log(lines))


def judge_run(reports, bad):
    """[(probe, kind, words)...] for what read_log gave, the whole run's last."""
    run, verdicts = Run(reports), []
    for probe in CASES:
        found = Findings()
        try:
            JUDGES[probe](run, found)
        except (AttributeError, KeyError, TypeError, ValueError) as error:  # what it had found still counts
            found.add("INCOMPLETE", "its reports could not be read: %r" % error)
        verdicts.append((probe,) + found.verdict())
    if bad:
        verdicts.append(("log", "INCOMPLETE", "; ".join(bad)))
    worst = min((kind for _, kind, _ in verdicts), key=KINDS.index)
    return verdicts + [("run A", worst, "")]


def main(arguments):
    if len(arguments) != 1:
        print(__doc__)
        return 2
    with open(arguments[0], encoding="utf-8", errors="replace") as log:
        verdicts = judge(log)
    for probe, kind, words in verdicts:
        print(("%s: %s  %s" % (probe, kind, words)).rstrip())
    return 0 if verdicts[-1][1] == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
