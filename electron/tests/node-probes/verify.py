#!/usr/bin/env python3
# platform: host-agnostic -- python3, and the guest's python 2.7
# spec: .superpowers/plans/2026-12-25-electron-stage4.md "Run A" -- the limits and the verdict tables are the plan's.
#       A limit marked "ours" is one the plan leaves open. test_verify.py holds a failing log for each rule
"""usage: verify.py LOG

Judges run A of the Electron runtime's stage 4 from its job log: one verdict per probe, then "run A: KIND", then the line that
electron/tests/probes/judge.py reads, "node: " with PASS, FAIL or INCOMPLETE. Exit 0 only when that is PASS. The kinds, worst first:

  FAIL          a limit was passed, or something happened that must not
  INCOMPLETE    something is missing: a line, a field, a control, the state a case is about, or time ran out
  INCONCLUSIVE  only the clock says no, and the guest was slow or may have been
  MAINTAINER    N5 only: measured, and over the limit past which the maintainer hears of it
  PASS          for N5, "recorded"

THE LOG FORMAT. A report is one line of compact JSON, in whole milliseconds, anywhere in a line of the log:

  ELECTRON-NODE-PROBE {"probe": "n1", "case": "real:panel", "status": "ok", "seq": 12, ...}

- From the marker on, a report has at most 16000 characters: a log is known to keep lines of 27 KB (verify_panes.py).
- One program prints them, guest-node.sh, each from a finished file, so that no two mix. A script that names the marker
  builds it from two parts and runs without `set -x`, or its echo counts as a report.
- "seq" counts the reports of the whole run, in the order they ran. "first" runs before every other probe, N1's planted
  cases before its real ones, and N5 last, since its crashes can be reported late.
- "status" is "ok", "timeout" or "crashed", with a "reason" beside the last two. A probe that can't report is reported by
  what started it. A crash is FAIL in any run with Node in it. N5's own, made on purpose, is a "signal" with status "ok";
  there "crashed" says that the measurement was lost.
- Each case is reported once; a line that comes again, the same from the marker on, is a copy, since "seq" differs in any two
  reports: a job's log holds the half before the login twice. Only an INCONCLUSIVE case of n1 (but idle), n1b (both halves) or n2 may be tried again, at most
  twice, and every try is reported with its "attempt": 1, 2 or 3. The first that is not INCONCLUSIVE decides, but a FAIL in any
  try is FAIL. A case is INCONCLUSIVE when Node missed a limit and the control stood still for 80% as long at the same time:
    n1   Node's timer had a gap over 250 ms or under 90% of its fires, or a read took over 250 ms
    n1b  a wait over 100 ms, or over 50 ms at the 95th percentile, in the busy half
    n2   Node's timer had a gap over 1500 ms
  or when a control passed its own limit: in n1 those of Node's timer; in n1b the idle half, those of the busy one.
- Numbers are finite; no key appears twice in an object. A value that could not be had is left out, never made up.
- "MS" is a time in ms since the report's own "zero", which is a time on the clock that every process of the guest shares
  (mach_absolute_time). Every report with an MS in it has a "zero", from before all of them: no MS is negative. Lists of times
  are in order, and go on for a second before "from" and after "to".
- "from" and "to" are the MS between which a case was in the state it is about. A shorter case is no case, so hold N1's for
  11 s, idle for 31 s, N1b's halves for 31 s, N2's for 121 s and N4's for 30 minutes and 5 s.
- CONTROL is what a 50 ms timer in a process of its own, with no window, reports: {"first": MS, "last": MS, "fires": N,
  "gaps": [[MS, MS]...]}, the gaps being every stretch over 60 ms between two fires. It starts before "from" and ends after
  "to".
- CRASHES is [{"name": ..., "pid": N}...], the new crash reports, whoever's; "pids" lists the host and its WebKit children.
  Only a crash of one of those counts.

guest   session, nobody    one for each half of the run: the logged-in one, and N7's with nobody logged in
  fresh_user   true: this guest was made for this run, and nothing else used its account
  pf_before, pf_after, mip, keychain    as in electron/tests/probes/guest-run.sh's lane line; "nobody" has no keychain
  webkit       session only: {"path", "version", "mapped_current_version"}, as in the session probe of electron/tests/probes
jitter  session, nobody    an idle process with a 50 ms run-loop timer and nothing else, for 10 s
  from, to, fires: [MS...]
first   the tests that may crash. Each run is {"exit": N or null, "signal": N or null}
  closed_fds              runs, each also with "closed": [0], [1], [2] and [0, 1, 2]
  snapshot_good           one run, also with "snapshot_used": a snapshot that this Node made, the control of the next three
  snapshot_garbage, snapshot_other_release, snapshot_older_build    the same, with a snapshot that Node must not use; the last
                          is one that an older build of the same Node made
  exit_under_load         20 runs, each ended by process.exit(24)
n1      planted:CASE, then real:CASE, for CASE in panel, sheet, menu, resize; and idle
  program        the SHA-256 of the probe's executable, the same in every case but idle
  pump           the modes Node's pump is in: "default" when planted, "common" when real
  uv_run_nested  how often uv_run was entered while it was running. Entries, not refused wakeups
  from, to       the first and last fires of control in the case's mode, or with its sheet
  modes          names of run loop modes, e.g. ["kCFRunLoopDefaultMode", "NSModalPanelRunLoopMode"]
  control        [[MS, MODE, SHEET]...], one for each fire of the 50 ms timer in the common modes, which never touches
                 Node: MODE is currentMode's index in modes, SHEET whether the window has an attachedSheet
  default        [MS...], the fires of the 50 ms timer in the default mode only
  node           [MS...], the fires of Node's 50 ms interval
  reads          [[BEGAN, ENDED]...]: each fire of that interval begins an fs.readFile. ENDED is null for one that never did
  control_reads  the same, for a plain thread that reads the same file every 50 ms, without Node
  idle has instead: from, to; cpu_ms, the CPU time the idle app used between them; node_after, whether Node answered
                 after "to"; control_ms and control_cpu_ms, how long the same process then ran a busy loop, and the CPU
                 time the same call gave for that
n1b     idle, busy         one process, idle first
  zero           judged here: busy begins within 10 s of idle's end
  pid, from, to
  events         [[POSTED, HANDLED]...]: the same events in both, posted every 50 ms from another process or thread, of a kind
                 that AppKit doesn't merge (keys, not mouse moves). HANDLED is null for one that never was
  immediates, reads    setImmediate callbacks run, and file reads completed, between from and to. None in the idle half, and in
                 the busy one at least 30000 and 10000
  control        busy only: CONTROL
n2      covered:held, hidden:held, covered:free, hidden:free    with the NSProcessInfo activity, and without it
  from, to; node: [MS...], the fires of Node's 1 s timer; control: CONTROL
  state          [[MS, bool]...]: whether the window was covered (occlusionState) or the app hidden, before "from" and at each
                 notification of a change
  seen           [before Node Cover came, just before "from", after "to"], each with "ms" and "covered": whether Node Cover's window
                 hid all of the case's, by the window server's list. The case counts as covered if "state" says so, or if these are
                 false, true and true and "state" does not go back from covered; then covered:held passes only if covered:free
                 naps in the same run. The rest is recorded: the windows above, AppKit's occlusionState, whether the app was
                 active, the screens and the displays
        background:free    recorded, not judged: the same without the activity, with the app behind another one that covers none of its
                 window. "state" says whether the window was visible (occlusionState) and the app not active. If it naps, being covered
                 is not what App Nap waits for. No answer, or one that shows nothing, is NO ANSWER, as in n8
n3      quit, logout, exit_menu, exit_modal, exit_will_quit, exit_webkit_delegate, term_twice, int, hup, fatal
                 The app sets process.exitCode to 23 first, and the exit_ cases call process.exit(24). An AppKit ending gives
                 0, so the status tells which it was. fatal is an exception that nothing catches
  exit, signal   as the parent's waitpid says; one of them is null
  gone_ms        from the request (for term_twice, the second signal) until the process was gone; null if it never was
  waited_ms      how long the probe waited for that
  will_quit, quit      how often each event was emitted
  pids; crash_reports: CRASHES
  logout_answer  logout only: what applicationShouldTerminate: returned, "NSTerminateLater" for one
  held           term_twice only: a synchronous dialog still held the quit back at the second signal
  load           {"views": live WKWebViews, "prompt_waiting": bool, "worker_busy": bool, "file": N, "crypto": N, "gc": N}, the
                 last three being operations finished in the 2 s before the request: at least 100, 20 and 2
n4      with_node, without_node, work_only    for 30 minutes: pages and Node's work, only the pages, only the work. The last two run at
                 the same time, and each app holds an NSProcessInfo activity
  from, to
  live           with_node and work_only: [{"minute": N, "drained": bool, "main": HEAP, "worker": HEAP, "malloc": KB}...] at minutes 10,
                 20, 30, and 31, after one at rest. HEAP is {"heap": KB, "external": KB}, V8's heapUsed and external of that isolate,
                 right after a forced full collection and with no work under way; "drained" is false if some still was. "malloc" is
                 what the whole process has in use from malloc then. If that grows more than the "external" of both can explain, it is
                 INCOMPLETE: a person must look
                 In with_node only what is more than without_node's marks grew counts, if it has them. No page is open at a mark
  marks          without_node: [{"minute": N, "malloc": KB, "closed": bool}...] at the same moments, 10, 20 and 30: what the pages alone
                 add to malloc's use. "closed" is false if a page was open all the same. If the growth of the two halves differs by
                 more than the limit, it counts as unknown
  rss            [[MS, KB]...], the host's resident memory, once a second in the 30 s before minutes 2, 10, 20 and 30, and at least
                 every 10 s between. Recorded only: N4's verdict was the growth from minute 2 to 10 in run A
  pages_opened, pages_closed; pages_per_minute: [N...], those really closed in each minute from "from" on, the last one
                 cut short. At least 6 in each of the 30. Not in work_only
  pids; crash_reports: CRASHES
  work           with_node and work_only: {"file", "socket", "worker", "kevent64"}, each {"begun": N, "done": N, "bad": N,
                 "per_minute": [N...]}. An operation is a file read or written, a message there and back through a socket or to a
                 worker, or an event delivered; bad counts wrong checksums. At least 600 of each kind in each of the 30 minutes
n5      addon, addon_no_libnode, app
  signal         what ended the crashed process
  waited_ms      how long the probe waited for what follows; a null below means that it had not happened by then
  held_ms        until the process was gone. app has instead: open_ms, until `open` had started a new one, and
                 relaunch_ms, until app.relaunch's wait ended
n6      main:on, worker:on, spawnSync:on, main:off, worker:off, spawnSync:off    who starts the children; the atfork handler
  views          live WKWebViews
  children       {"ordinary", "cwd", "detached", "both"}, each {"open": [FD...], "asked": [FD...]}: the child's own list of its
                 open descriptors, and those above 2 that stdio passed it. At least one is passed to each child. The child
                 asks fcntl about each number; if it reads /dev/fd, it leaves out the one it opened for that
n7      nobody, session    run-as-Node, starting with `-p` of the text "run-as-node ok"
  console_owner  the owner of /dev/console: "root" with nobody logged in
  exit, stdout; images: [PATH...], everything mapped
  starts_ms, node_starts_ms    20 starts each: with `-e 0`, and `node24/bin/node -e 0`
  session also has: denials, control_denials: [TEXT...], what the sandbox logged for it, and for a program that asks for
                 the window server under the same profile; listed, control_listed: whether lsappinfo lists it, and an app
n7b     open
  daemon_alive   whether the daemon ran from inside the bundle, before and after
  started, control_started     whether `open` started a new process of the app, with the daemon running and without it
n8      addon, safestorage    who made the item. Each answer is "read", or the OSStatus as text, such as "-25308"
  interaction_off    true: SecKeychainSetUserInteractionAllowed(false) succeeded first in every process whose answer is judged,
                 since a dialog could hold the run up
  a_reads_own, b_reads_a, b_reads_own, a_reads_after_change, node_mode_reads_a
  runtime_before, runtime_after    the SHA-256 of the runtime's changed file
  for the maintainer, N8_RECORDED: not judged, and all asked after what is judged. Anything but "read" or an OSStatus, and
  "-25300", since then there was no item to ask for, is NO ANSWER, which n8's verdict begins with and "run A:" counts:
  copied_launcher_reads_a  C: A's launcher in a bundle with another Info.plist
  copied_bundle_reads_a    a copy of all of A's bundle
  unbound_reads_own        E, whose signature, unlike all the others', does not bind its Info.plist, with an item of its own
  update_reads_a           F: A with another version in its Info.plist, signed anew, as an update would be
  named_reads_own          G, whose signature has a designated requirement that names only its identifier, with an item of its own
  named_update_reads       G with another version in its Info.plist, signed anew in the same way
  named_claimant_reads     H, another program that claims G's identifier and requirement: the price, if it reads G's item
  named_a_reads            A, which claims neither
"""
from __future__ import division, print_function

import io
import json
import math
import os
import re
import sys
import types

MARK = "ELECTRON-NODE-PROBE "
HERE = os.path.dirname(os.path.abspath(__file__))
# the lane's rules and the pinned WebKit: in the checkout, or in a build, where this is probes/node/
_path = [path for path in (os.path.join(HERE, os.pardir, "probes", "verify.py"), os.path.join(HERE, os.pardir, "verify.py"))
         if os.path.isfile(path)][0]
probes = types.ModuleType("probes_verify")
probes.__file__ = _path
with open(_path, "rb") as _source:
    exec(compile(_source.read(), _path, "exec", 0, True), probes.__dict__)

TEXT = (str, type(u""))     # python 2.7's json gives the second

# ---- the limits, set before the run

LATE_SHARE = 0.9              # N1: a timer is late under this share of the expected fires,
LATE_GAP_MS = 250             # or with a gap over this
N1_PERIOD_MS = CONTROL_PERIOD_MS = 50
# What excuses a miss: the control stood still during it, for at least this share of how late Node was. After a stall
# timers fire within a few ms of each other, and a control that polls every 50 ms may notice it 50 ms late, a fifth of the
# shortest miss. Half would excuse a Node that was twice as late as its guest.
SIMILAR_SHARE = 0.8
STILL_MS = 60                 # ours: a control fires every 50 ms; past this it stood still
ATTEMPTS = 3                  # the first, and at most two repeats
LINE_MOST = 16000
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
N1B_EVENTS = 250              # ours: the 95th percentile then rests on 12. One every 50 ms makes 600
N1B_EVENTS_APART = 0.1        # ours: how far apart the two halves' counts may be, as a share of the control's
N1B_IMMEDIATES = 30000        # ours: 1000 a second. The slowest storm of M5 ran 6156
N1B_BETWEEN_MS = 10000        # ours: the control is "just before"

N2_MS = 120000
N2_GAP_MS = 1500
N2_PERIOD_MS = 1000

EXIT_CODE = 23                # ours: what the app sets process.exitCode to,
EXIT_CALL = 24                # and what it gives process.exit
FATAL_STATUS = 1              # Node's, for an exception nothing catches: `node -e 'throw 1'` on 24.24.0, 2026-12-25
SIGTERM = 15
N3_HANG_MS = 5000
N3_WAIT_MS = 30000            # ours: one still there after this hangs, however slow the guest
N3_VIEWS = 2
N3_LOAD = {"file": 100, "crypto": 20, "gc": 2}  # ours: the fewest operations in the 2 s before the request
# (exit status, signal, will-quit, quit); None: recorded, not judged, except that neither event may come twice
N3_CASES = {
    "quit": (EXIT_CODE, None, 1, 1),
    "logout": (EXIT_CODE, None, 1, 1),
    "exit_menu": (EXIT_CALL, None, None, None),
    "exit_modal": (EXIT_CALL, None, None, None),
    "exit_will_quit": (EXIT_CALL, None, 1, None),
    "exit_webkit_delegate": (EXIT_CALL, None, None, None),
    "term_twice": (None, SIGTERM, None, None),
    "int": (EXIT_CODE, None, 1, 1),
    "hup": (EXIT_CODE, None, 1, 1),
    "fatal": (FATAL_STATUS, None, None, None),
}

MINUTE_MS = 60000
N4_MINUTES = 30
N4_MS = N4_MINUTES * MINUTE_MS
# Ours, from the numbers of runs 51905742901 and 51919168244. In ten minutes of about 55,000 operations a minute, resident memory grew
# 32.7 and 32.6 MB with Node and 5.6 without. 28 MB of that came in one step, after 421 and 434 s, and before and after it memory
# rose by 0.58 and 0.56 MB a minute. Resident memory can not say whether that is a leak, or garbage that V8 has not collected yet;
# what a full collection leaves can. If either were a leak, 20 minutes would show it: the slope alone is 11 MB, and two such steps, one
# every 7 minutes, are 56. 5 MB is under half the smaller of the two. It is about 12 bytes for each kevent64 event, or 24 for each
# operation of another kind: an object of 32 bytes or more that every one of a kind loses passes it
# A heap without a leak varies less: with this script alone under plain node 24.24.0 on 10.9.5, 2026-12-26, twice, over a million
# operations from minute 10 to 30, it grew by 109 and by -975 KB, while resident memory went on growing in steps
N4_LIVE_KB = 5 * 1024
# Ours: malloc's growth from minute 10 to 30 that V8's external memory does not explain. Past it a person must look, for a leak in
# native code is in no heap of V8's. In the second of those runs malloc had 10,910, 10,915 and 10,897 KB in use at the three marks, and
# kept 138 to 146 MB of address space for it: much of what stays resident can be that. The pages may add to it on their
# own (resident memory grew 0.7 MB a minute without Node in both runs A), so with_node is held to what it adds to without_node's growth
# between the same marks. If that growth came in a step, its two halves further apart than this, it is not subtracted
N4_NATIVE_KB = 5 * 1024
N4_LIVE_MINUTES = (10, 20, 30, 31)      # the last after a minute at rest
N4_LIVE_FROM, N4_LIVE_MIDDLE, N4_LIVE_TO = 10, 20, 30       # by then everything is loaded and compiled
# The plan's limit, on resident memory. Recorded, not judged, since run A
N4_FROM_MINUTE, N4_TO_MINUTE = 2, 10
N4_MEDIAN_MS = 30000          # the 30 s that end at each of those minutes
N4_SAMPLES = 20               # ours: the fewest in those 30 s
N4_GROWTH_KB = 50 * 1024
N4_OVER_CONTROL_KB = 25 * 1024
N4_WORK_A_MINUTE = 600        # ours: the fewest operations of each kind, 10 a second, in each of the 30 minutes
N4_PAGES_A_MINUTE = 6         # ours: half of what run A's cycle gave, 12
N4_PAGES_APART = 0.1          # ours: how far apart the two runs' page counts may be, as a share of Node's
N4_WORK = ("file", "socket", "worker", "kevent64")

N5_MOST_MS = 60000
N6_CHILDREN = ("ordinary", "cwd", "detached", "both")
N6_LEAK_WITHOUT = ("cwd", "detached", "both")   # M18: all three inherit when nothing marks the descriptors
N7_STARTS = 20
N7_SLOWER_MS = 100
N7_SAYS = "run-as-node ok"
# Security.framework/Headers/SecBase.h in 10.9: errSecAuthFailed and errSecInteractionNotAllowed; errSecItemNotFound
N8_DENIED = ("-25293", "-25308")
N8_ABSENT = "-25300"
N7_BANNED = re.compile(r"/(AppKit|WebKit|WebKit2|WebKitLegacy|WebCore)\.framework/")
N7_LIBNODE = re.compile(r"/libnode\.137\.dylib$")
FIRST_CLOSED = ([0], [1], [2], [0, 1, 2])
FIRST_EXITS = 20

CASES = {
    "guest": ("session", "nobody"),
    "jitter": ("session", "nobody"),
    "first": ("closed_fds", "snapshot_good", "snapshot_garbage", "snapshot_other_release", "snapshot_older_build",
              "exit_under_load"),
    "n1": tuple("%s:%s" % (run, case) for run in ("planted", "real") for case in N1_MODES) + ("idle",),
    "n1b": ("idle", "busy"),
    "n2": ("covered:held", "hidden:held", "covered:free", "hidden:free", "background:free"),
    "n3": tuple(N3_CASES),
    "n4": ("with_node", "without_node", "work_only"),
    "n6": tuple("%s:%s" % (who, handler) for handler in ("on", "off") for who in ("main", "worker", "spawnSync")),
    "n7": ("nobody", "session"),
    "n7b": ("open",),
    "n8": ("addon", "safestorage"),
    "n5": ("addon", "addon_no_libnode", "app"),
}
# reports that stand beside the probes, or come from before the login: they have no place in the order
UNORDERED = (("guest", "session"), ("guest", "nobody"), ("jitter", "session"), ("jitter", "nobody"), ("n7", "nobody"))
# runs with no Node in them: a crash there is not Node's
WITHOUT_NODE = UNORDERED[:4] + (("n4", "without_node"),)

KINDS = ("FAIL", "INCOMPLETE", "INCONCLUSIVE", "MAINTAINER", "PASS")


class Incomplete(Exception):
    """What a verdict needs is not there."""

    def __init__(self, words):      # in ASCII, or python 2.7 could not make a str of it
        Exception.__init__(self, words.encode("ascii", "backslashreplace").decode("ascii"))


class Findings(object):
    """What was found about one probe; the worst kind is its verdict."""

    def __init__(self):
        self.heads, self.said, self.notes, self.lost = [], [], [], 0

    def head(self, text):
        """Said before everything else, and no part of the verdict."""
        self.heads.append(text)

    def unanswered(self, text):
        """A recorded question without an answer: no part of the verdict either, but nobody may read PASS as an answer to it."""
        self.lost += 1
        self.head("NO ANSWER: " + text)

    def add(self, kind, text):
        self.said.append((kind, text))

    def note(self, text):
        self.notes.append(text)

    def verdict(self):
        said = sorted(self.said, key=lambda one: KINDS.index(one[0]))
        return said[0][0] if said else "PASS", "; ".join(self.heads + [text for _, text in said] + self.notes)


# ---- the log

def once(pairs):
    found = dict(pairs)
    if len(found) != len(pairs):
        raise ValueError("a key twice")
    return found


def finite(text):
    value = float(text)
    if math.isinf(value) or math.isnan(value):
        raise ValueError(text)
    return value


def read_log(lines):
    """({(probe, case): [report...]}, what is wrong with the log's own lines)"""
    reports, bad, seen = {}, [], set()
    for line in lines:
        text = line.partition(MARK)[2].strip()
        if not text.startswith("{"):  # a job log also echoes the scripts that print these lines
            continue
        if text in seen:
            continue
        seen.add(text)
        if len(MARK) + len(text) > LINE_MOST:
            bad.append("a line has %d characters: %s" % (len(MARK) + len(text), text[:60]))
            continue
        try:
            report = json.loads(text, object_pairs_hook=once, parse_float=finite, parse_constant=finite)
        except ValueError as error:
            bad.append("a line can't be read (%s): %s" % (error, text[:60]))
            continue
        name = (report.get("probe"), report.get("case"))
        if not isinstance(name[0], TEXT) or name[1] not in CASES.get(name[0], ()):
            bad.append("no such case: %s %s" % name)
            continue
        reports.setdefault(name, []).append(report)
    return reports, bad


# ---- what a report holds. Each raises Incomplete for a field that is missing or is not what the format says

def number(value):
    return type(value) in (int, float) and 0 <= value < 2 ** 53


def whole(value):
    return type(value) is int and 0 <= value < 2 ** 53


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
    return field(report, name, lambda value: isinstance(value, TEXT) and value, "text")


def list_of(report, name, right, what):
    return field(report, name, lambda value: isinstance(value, list) and all(right(one) for one in value), "a list of " + what)


def object_of(report, name):
    return field(report, name, lambda value: isinstance(value, dict), "an object")


def names_of(report, name):
    return list_of(report, name, lambda one: isinstance(one, TEXT) and one, "names")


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


def stretches(control, start, end):
    """What lies between the fires of CONTROL, its times and at least one; if it began late or ended early, it was still until then."""
    edges = [start] * (control[0] > start) + control + [end] * (control[-1] < end)
    return list(zip(edges, edges[1:]))


def alike(stalls, start, end, lateness):
    """Whether one time that the control stood still covers, between START and END, about as much as LATENESS."""
    return any(b - a > STILL_MS and min(b, end) - max(a, start) >= SIMILAR_SHARE * lateness for a, b in stalls)


def control_of(report, start, end):
    """The gaps of the control that ran in a process of its own."""
    control = object_of(report, "control")
    first, last, fires = number_of(control, "first"), number_of(control, "last"), count_of(control, "fires")
    pauses = pairs_of(control, "gaps")
    if [one for one in pauses if one[1] is None]:
        raise Incomplete("gaps is not all closed")
    if first > start or last < end:
        raise Incomplete("the control did not run all through")
    if fires < (last - first - sum(b - a for a, b in pauses)) / float(STILL_MS):
        raise Incomplete("the control's %d fires can't be all, or it left gaps out" % fires)
    return [(a, b) for a, b in pauses if a < end and b > start]


def median(values):
    values, half = sorted(values), len(values) // 2
    return values[half] if len(values) % 2 else (values[half - 1] + values[half]) / 2.0


def finished(report):
    if report.get("status") != "ok":
        raise Incomplete("it did not finish: %s, %s" % (report.get("status"), report.get("reason")))
    return report


def settle(tries, wrong, judge_one):
    """(kind, words) for the TRIES at a case, all of them judged: JUDGE_ONE gives (kind, words) for each. A FAIL in any is
    FAIL. Otherwise the first that is not INCONCLUSIVE decides. WRONG says what is wrong with the attempts themselves."""
    seen = []
    for one in tries:
        try:
            seen.append(judge_one(one))
        except Incomplete as why:
            seen.append(("INCOMPLETE", str(why)))
    kinds = [kind for kind, _ in seen]
    kind = "FAIL" if "FAIL" in kinds else "INCOMPLETE" if wrong else ([one for one in kinds if one != "INCONCLUSIVE"] + kinds)[0]
    if len(seen) == 1 and not wrong:
        return seen[0]
    return kind, "; ".join([wrong] * bool(wrong) + ["attempt %d: %s, %s" % ((n,) + one) for n, one in enumerate(seen, 1)])


class Run(object):
    """The run's reports, and the guest's idle jitter, which goes beside every miss by timing alone."""

    def __init__(self, reports):
        self.reports = reports

    def one(self, probe, case):
        """The case's one report, from a probe that finished."""
        found = self.reports.get((probe, case), [])
        if len(found) != 1:
            raise Incomplete("reported %d times" % len(found) if found else "no report")
        return finished(found[0])

    def attempts(self, probe, case):
        """The reports of a case that may be repeated, in turn, and what is wrong with their numbers, if anything."""
        found = self.reports.get((probe, case), [])
        if not found:
            raise Incomplete("no report")
        try:
            found = sorted(found, key=lambda report: count_of(report, "attempt"))
        except Incomplete as why:
            return found, str(why)
        numbers = [report["attempt"] for report in found]
        if numbers != list(range(1, len(found) + 1)) or len(found) > ATTEMPTS:
            return found, "attempts %s, not 1 to %d at most" % (", ".join(map(str, numbers)), ATTEMPTS)
        return found, None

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
        runs = list_of(run.one("first", case), "runs", lambda one: isinstance(one, dict), "objects")
        for one in runs:
            ended(case, one, EXIT_CALL if case == "exit_under_load" else 0)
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
            used = flag_of(runs[0], "snapshot_used")
            if case == "snapshot_good":
                if not used:
                    raise Incomplete("Node did not use it")
                return
            if used:
                found.add("FAIL", "%s: Node used the bad snapshot" % case)
            good = [one for report in run.reports.get(("first", "snapshot_good"), []) if report.get("status") == "ok"
                    for one in list_of(report, "runs", lambda one: isinstance(one, dict), "objects")]
            if [(one.get("exit"), one.get("snapshot_used")) for one in good] != [(0, True)]:
                raise Incomplete("the good snapshot was not used either, so this shows nothing")
    each(found, CASES["first"], judge)


# ---- N1

def overlapping(reads, start, end):
    """The reads that were under way in the window. One that never ended lasted at least until the case did."""
    return [(began, end if ended is None else ended) for began, ended in reads
            if began < end and (ended is None or ended > start)]


def n1_case(report, case, pump):
    """One attempt, for settle, by "N1's verdict", whose first row judge_n1 has already read."""
    finished(report)
    text_of(report, "program")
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
    control_reads = overlapping(pairs_of(report, "control_reads"), start, end)

    if N1_MODES[case] is None:
        if not marks or not all(attached for _, _, attached in marks):
            raise Incomplete("the sheet was not attached all through")
    else:
        if N1_MODES[case] not in [modes[mode] for _, mode, _ in marks]:
            raise Incomplete("%s was never seen" % N1_MODES[case])
        if [ms for ms in default if start < ms < end]:
            raise Incomplete("the default-mode timer kept firing, so the loop did not leave that mode")
        if not default:
            raise Incomplete("the default-mode timer never fired, so its silence shows nothing")

    if not control_reads:
        raise Incomplete("the control read nothing")

    signs = sorted(node + [ended for _, ended in reads if ended is not None])  # of life
    for a, b in [gap for gap in gaps(signs, start, end) if gap[1] - gap[0] > N1_SILENT_MS]:
        still = longest_gap(control, a, b)
        if b - a - still >= N1_SILENT_MS:
            return "FAIL", "Node was silent for %d ms, %d of them the guest's" % (b - a, still)

    stalls, misses = stretches(control, start, end), []     # misses: (words, whether the guest was as late)
    for a, b in gaps(node, start, end):
        if b - a > LATE_GAP_MS:
            misses.append(("Node was late", alike(stalls, a, b, b - a - N1_PERIOD_MS)))
    expected = (end - start) / float(N1_PERIOD_MS)
    fires, control_fires = len(inside(node, start, end)), len(marks)
    if fires < LATE_SHARE * expected:
        # Take out the time that the control stood still during Node's own gaps, and ask for the same share of what is left.
        # setInterval drifts, so the fires that a stall cost can't be told one by one.
        still = sum(max(0, min(b, d) - max(a, c)) for a, b in stalls if b - a > STILL_MS
                    for c, d in gaps(node, start, end) if d - c > STILL_MS)
        misses.append(("Node was late", fires >= LATE_SHARE * (end - start - still) / N1_PERIOD_MS))
    lasted = overlapping(reads, start, end)
    for a, b in lasted:
        if b - a > N1_READ_MS:
            misses.append(("a read was slow", alike(stalls + control_reads, a, b, b - a)))
    numbers = "Node %d fires, gap %d ms; control %d, %d ms; slowest read %d ms, the control's %d ms" % (
        fires, longest_gap(node, start, end), control_fires, longest_gap(control, start, end),
        max([b - a for a, b in lasted] or [0]), max(b - a for a, b in control_reads))
    for words, excused in misses:
        if not excused:
            return "FAIL", "%s: %s" % (words, numbers)
    if misses:
        return "INCONCLUSIVE", "%s as the guest was: %s" % (misses[0][0], numbers)
    if late(control, start, end, N1_PERIOD_MS):
        return "INCONCLUSIVE", "the control was late: " + numbers
    begun = len(inside([began for began, _ in reads], start, end))
    if begun < LATE_SHARE * expected:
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

    programs, verdicts, wrong = set(), {}, []
    for case in CASES["n1"][:-1]:
        kind, _, name = case.partition(":")
        odd = []        # a planted FAIL has to be the one it was planted for, in every try

        def judge(report):
            got, words = n1_case(report, name, "default" if kind == "planted" else "common")
            programs.add(report["program"])
            fired = len([ms for ms in report["node"] if report["from"] < ms < report["to"]])
            if got == "FAIL" == N1_PLANTED[name]:
                if not words.startswith("Node was silent"):
                    odd.append("%s did not fail by Node's silence (%s)" % (case, words))
                elif fired:
                    odd.append("%s: Node fired %d times, with a pump that can't have run" % (case, fired))
            return got, words
        try:
            tries, amiss = run.attempts("n1", case)
            verdicts[case] = settle(tries, amiss, judge)
            odd += ["%s: %s" % (case, amiss)] * (amiss is not None)
        except Incomplete as why:
            verdicts[case] = ("INCOMPLETE", str(why))
        got, words = verdicts[case]
        if kind == "planted" and got != N1_PLANTED[name]:
            wrong.append("%s came out %s, not %s (%s)" % (case, got, N1_PLANTED[name], words))
        if kind == "planted":
            wrong += odd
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
    """[(posted, handled)...] for the half's window"""
    start, end = window_of(report, N1B_MS)
    events = [one for one in pairs_of(report, "events") if start <= one[0] <= end]
    if len(events) < N1B_EVENTS:
        raise Incomplete("%s: only %d events" % (part, len(events)))
    return events


def waited(events):
    """The 95th percentile and the longest of the waits."""
    values = sorted(float("inf") if handled is None else handled - posted for posted, handled in events)
    return values[int(math.ceil(0.95 * len(values))) - 1], values[-1]


def n1b_pair(pair):
    """One attempt, for settle, by "N1b's and N2's verdicts"."""
    idle, busy = (finished(report) for report in pair)
    control, probe = waits(idle, "idle"), waits(busy, "busy")
    if count_of(idle, "pid") != count_of(busy, "pid"):
        raise Incomplete("the control ran in another process")
    if not 0 <= number_of(busy, "zero") + busy["from"] - number_of(idle, "zero") - idle["to"] <= N1B_BETWEEN_MS:
        raise Incomplete("the control did not run just before")
    if abs(len(control) - len(probe)) > N1B_EVENTS_APART * len(control):
        raise Incomplete("%d events in the control and %d with Node busy" % (len(control), len(probe)))
    if [one for one in control if one[1] is None]:
        raise Incomplete("the control lost events")
    if count_of(idle, "immediates") or count_of(idle, "reads"):
        raise Incomplete("Node was not idle during the control")
    stalls = control_of(busy, busy["from"], busy["to"])
    calm = [(posted, posted if handled is not None and alike(stalls, posted, handled, handled - posted) else handled)
            for posted, handled in probe]       # as if what the guest held up had not waited
    limits, before, seen, own = (N1B_95TH_MS, N1B_MOST_MS), waited(control), waited(probe), waited(calm)
    words = "95th percentile and longest wait: idle %.0f and %.0f ms, busy %.0f and %.0f ms" % (before + seen)
    # a control that was late excuses a probe that was about as late, and no more
    over = [limit < a and a >= SIMILAR_SHARE * b for a, b, limit in zip(before, own, limits) if b > limit]
    if False in over:
        return "FAIL", words
    if any(a > limit for a, limit in zip(before, limits)):
        return "INCONCLUSIVE", "the control was late: " + words
    if any(b > limit for b, limit in zip(seen, limits)):
        return "INCONCLUSIVE", "Node busy was late as the guest was: " + words
    # a light load can only have helped, so it undoes a pass and not a failure
    if count_of(busy, "reads") < N1B_READS or count_of(busy, "immediates") < N1B_IMMEDIATES:
        raise Incomplete("Node was not busy: %d reads, %d immediates" % (busy["reads"], busy["immediates"]))
    return "PASS", words


def judge_n1b(run, found):
    def judge(_):
        (idle, wrong), (busy, also) = (run.attempts("n1b", part) for part in ("idle", "busy"))
        apart = "idle ran %d times and busy %d" % (len(idle), len(busy)) if len(idle) != len(busy) else None
        found.add(*settle(list(zip(idle, busy)), "; ".join(filter(None, (wrong, also, apart))), n1b_pair))
    each(found, ("both halves",), judge)


# ---- N2

def held(report, start, end):
    """Whether the window was in the case's state from START to END."""
    changes = list_of(report, "state", lambda one: isinstance(one, list) and len(one) == 2 and number(one[0]) and
                      type(one[1]) is bool, "[time, true or false]")
    in_order([ms for ms, _ in changes], "state")
    before = [on for ms, on in changes if ms <= start]
    return bool(before) and before[-1] and all(on for ms, on in changes if start < ms <= end)


def listed(report, start, end):
    """Whether Node Cover's window hid all of the case's at START and after END, and not before Node Cover came."""
    if "seen" not in report:
        return False
    seen = list_of(report, "seen", lambda one: isinstance(one, dict) and number(one.get("ms")) and "covered" in one, "looks")
    return ([one["covered"] for one in seen] == [False, True, True] and
            seen[0]["ms"] < seen[1]["ms"] <= start and end <= seen[2]["ms"])


def taken_back(report, start, end):
    """Whether AppKit, having said that the window was covered, says at any time from START to END that it is not."""
    changes, said = report["state"], False
    until = [ms for ms, _ in changes[1:]] + [float("inf")]
    for (ms, on), over in zip(changes, until):
        if said and not on and ms <= end and over > start:
            return True
        said = said or on
    return False


def background(run, found):
    """Whether an app naps with its window in full view, once it is not in front. Recorded only."""
    try:
        report = finished(run.attempts("n2", "background:free")[0][0])
        start, end = window_of(report, N2_MS)
        node, stalls = times_of(report, "node"), control_of(report, start, end)
        if not held(report, start, end):
            raise Incomplete("it was not in view behind another app all through")
        if "seen" in report and [one for one in list_of(report, "seen", lambda one: isinstance(one, dict), "looks") if one.get("covered")]:
            raise Incomplete("Node Cover's window hid it")
        late = [alike(stalls, a, b, b - a - N2_PERIOD_MS) for a, b in gaps(node, start, end) if b - a > N2_GAP_MS]
        if late and False not in late:
            raise Incomplete("Node was late as the guest was")
        found.note("background:free: in view, and not in front: %s, longest gap %d ms" % (
            "IT NAPPED" if late else "no nap", longest_gap(node, start, end)))
    except Incomplete as why:
        found.unanswered("background:free: %s" % why)


def judge_n2(run, found):
    """AppKit's word that the window was covered is enough. In run 51905742901 it never came, so the window server's list is too,
    unless AppKit takes such a word back. But then only a covered:free that naps shows that the cover did anything."""
    napped, needs_nap, passed = [], [], {}

    def attempt(report):
        """One attempt, for settle, by "N1b's and N2's verdicts"."""
        start, end = window_of(finished(report), N2_MS)
        node, stalls, case = times_of(report, "node"), control_of(report, start, end), report["case"]
        still = max([b - a for a, b in stalls] or [STILL_MS])
        words = "longest gap %d ms, the control's %d at most" % (longest_gap(node, start, end), still)
        excused = [alike(stalls, a, b, b - a - N2_PERIOD_MS) for a, b in gaps(node, start, end) if b - a > N2_GAP_MS]
        by_appkit = held(report, start, end)
        by_list = (not by_appkit and case.startswith("covered:") and listed(report, start, end) and
                   not taken_back(report, start, end))
        if case.startswith("covered:"):
            words += ", covered as %s" % ("AppKit says" if by_appkit else "only the window server lists it")
        if not by_appkit and not by_list:
            state = "the window was not %s all through" % case.partition(":")[0]
            if case.endswith(":held"):
                raise Incomplete(state)
            return "PASS", state
        if False in excused:
            if case.endswith(":held"):
                return "FAIL", words
            napped.append(case)
        elif excused and case.endswith(":held"):
            return "INCONCLUSIVE", "Node was late as the guest was: " + words
        passed.setdefault(case, by_list)
        return "PASS", words

    def judge(case):
        kind, words = settle(*run.attempts("n2", case) + (attempt,))
        if kind == "PASS" and case.endswith(":held") and passed[case]:
            needs_nap.append(case)
        if kind == "PASS":
            found.note("%s: %s" % (case, words))
        else:
            found.add(kind, "%s: %s" % (case, words))
    each(found, [case for case in CASES["n2"] if case != "background:free"], judge)
    background(run, found)
    if needs_nap and "covered:free" not in napped:
        found.add("INCOMPLETE", "covered:held: only the window server lists its window as covered, and covered:free did not nap")
    found.notes.insert(0, "App Nap seen without the activity" if napped else "App Nap not seen")


# ---- N3

def check_crashes(report):
    """judge_run reads whose the crash reports are; here, that they can be read."""
    if not list_of(report, "pids", whole, "process ids"):
        raise Incomplete("pids names no process")
    list_of(report, "crash_reports", lambda one: isinstance(one, dict) and isinstance(one.get("name"), TEXT) and whole(one.get("pid")),
            "names and pids")


def judge_n3(run, found):
    def judge(case):
        status, signal, will_quit, quit = N3_CASES[case]
        report = run.one("n3", case)
        check_crashes(report)
        if case == "term_twice" and not flag_of(report, "held"):
            raise Incomplete("nothing held the quit back, so there was no second signal to judge")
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
            [name for name, least in N3_LOAD.items() if count_of(load, name) < least]
        if light:
            raise Incomplete("the load lacked %s" % ", ".join(light))
        found.note("%s: %s ms, will-quit %d, quit %d" % (case, gone, report["will_quit"], report["quit"]))
    each(found, CASES["n3"], judge)


# ---- N4

def resident(report, minutes):
    """KB of resident memory at each of MINUTES, and the peak."""
    start, _ = window_of(report, N4_MS)
    rss = list_of(report, "rss", lambda one: isinstance(one, list) and len(one) == 2 and number(one[0]) and number(one[1]),
                  "[time, KB]")
    size = []
    for minute in minutes:
        end = start + minute * MINUTE_MS
        values = [kb for ms, kb in rss if end - N4_MEDIAN_MS <= ms <= end]
        if len(values) < N4_SAMPLES:
            raise Incomplete("only %d memory samples at minute %d" % (len(values), minute))
        if not all(values):
            raise Incomplete("a memory sample at minute %d is 0" % minute)
        size.append(median(values))
    return size, max(kb for _, kb in rss)


def live(report):
    """{minute: KB}: what a full collection left at each mark, on the main thread and in the worker, V8's heap and what it holds
    outside; the words for all of it; and the KB that malloc's growth is over that of what V8 holds outside."""
    points = list_of(report, "live", lambda one: isinstance(one, dict), "marks")
    size, malloc, native = {}, [], {}
    for one in points:
        minute = count_of(one, "minute")
        if minute in size:
            raise Incomplete("two marks at minute %d" % minute)
        needed = minute in (N4_LIVE_FROM, N4_LIVE_TO)
        try:
            if not flag_of(one, "drained"):
                raise Incomplete("work was under way at minute %d" % minute)
            parts = [count_of(object_of(one, which), name) for which in ("main", "worker") for name in ("heap", "external")]
            if not parts[0] or not parts[2]:
                raise Incomplete("a live heap at minute %d is 0" % minute)
            size[minute] = sum(parts)
            native[minute] = count_of(one, "malloc"), parts[1] + parts[3]
        except Incomplete:
            if needed:
                raise
            size[minute] = None
        malloc.append(one.get("malloc"))
    for minute in (N4_LIVE_FROM, N4_LIVE_TO):
        if minute not in size:
            raise Incomplete("no live heap at minute %d" % minute)
    series = lambda values: " and ".join(filter(None, [", ".join(values[:-1]), values[-1]]))
    (used, outside), (used_then, outside_then) = native[N4_LIVE_FROM], native[N4_LIVE_TO]
    # V8's own heap is not malloc's, so only what V8 holds outside of it explains anything. If that shrank, malloc's use should have too
    unexplained = used_then - used - (outside_then - outside)
    return size, unexplained, "%s KB at minutes %s, with malloc %s" % (
        series(["?" if kb is None else "%d" % kb for _, kb in sorted(size.items())]), series(["%d" % one for one in sorted(size)]),
        series(["%d" % kb if whole(kb) else "?" for kb in malloc]))


def each_minute(report, name, least, total, what):
    """REPORT[NAME] counts what happened in each minute: LEAST or more in each of the 30, and TOTAL in all."""
    minutes = list_of(report, name, whole, "counts")
    if len(minutes) < N4_MINUTES or min(minutes[:N4_MINUTES]) < least:
        raise Incomplete("too %s: %s in the minutes, not %d in each of %d" % (what, minutes, least, N4_MINUTES))
    if sum(minutes) != total:
        raise Incomplete("%d in its minutes, and %d in all" % (sum(minutes), total))


def pages(report):
    opened, closed = count_of(report, "pages_opened"), count_of(report, "pages_closed")
    if closed != opened:
        raise Incomplete("%d pages opened and %d closed" % (opened, closed))
    each_minute(report, "pages_per_minute", N4_PAGES_A_MINUTE, closed, "few pages")
    return opened


def pages_malloc(run, with_node):
    """The KB that malloc's use grew with the same pages alone, between the same marks as with_node's, which opened WITH_NODE."""
    report = run.one("n4", "without_node")
    check_crashes(report)
    if crashes_of(report):
        raise Incomplete("it crashed")
    window_of(report, N4_MS)
    opened = pages(report)
    if abs(with_node - opened) > N4_PAGES_APART * with_node:
        raise Incomplete("%d pages, and %d with Node: not the same cycle" % (opened, with_node))
    used = {}
    for one in list_of(report, "marks", lambda one: isinstance(one, dict), "marks"):
        minute = count_of(one, "minute")
        if minute in used:
            raise Incomplete("two marks at minute %d" % minute)
        used[minute] = count_of(one, "malloc") if flag_of(one, "closed") else None
    for minute in (N4_LIVE_FROM, N4_LIVE_MIDDLE, N4_LIVE_TO):
        if used.get(minute) is None:
            raise Incomplete("no mark without a page at minute %d" % minute)
    first, second = used[N4_LIVE_MIDDLE] - used[N4_LIVE_FROM], used[N4_LIVE_TO] - used[N4_LIVE_MIDDLE]
    if abs(first - second) > N4_NATIVE_KB:      # a step, which may be chance: it could hide as large a leak of ours
        raise Incomplete("it grew %d KB from minute %d to %d and %d from %d to %d, over %d apart" % (
            first, N4_LIVE_FROM, N4_LIVE_MIDDLE, second, N4_LIVE_MIDDLE, N4_LIVE_TO, N4_NATIVE_KB))
    return used[N4_LIVE_TO] - used[N4_LIVE_FROM]


def judge_n4(run, found):
    """A live heap that grows is Node's leak, or that of what we put under it. Resident memory is recorded beside it."""
    def load(case):
        report = run.one("n4", case)
        check_crashes(report)
        window_of(report, N4_MS)
        work = object_of(report, "work")
        for name in N4_WORK:
            part = object_of(work, name)
            begun, done, wrong = (count_of(part, one) for one in ("begun", "done", "bad"))
            if done != begun:
                found.add("FAIL", "%s: %s: %d begun and %d completed" % (case, name, begun, done))
            if wrong:
                found.add("FAIL", "%s: %s: %d wrong checksums" % (case, name, wrong))
        for name in N4_WORK:
            try:
                each_minute(work[name], "per_minute", N4_WORK_A_MINUTE, work[name]["done"], "little %s load" % name)
            except Incomplete as why:
                raise Incomplete("%s: %s" % (name, why))
        if case == "with_node":
            pages(report)
            minutes = report["pages_per_minute"][:N4_MINUTES]
            found.note("closed %d to %d pages a minute" % (min(minutes), max(minutes)))

    def heap(case):
        size, unexplained, words = live(run.one("n4", case))
        grew = size[N4_LIVE_TO] - size[N4_LIVE_FROM]
        words = "%s: the live heap grew %d KB from minute %d to %d: %s" % (case, grew, N4_LIVE_FROM, N4_LIVE_TO, words)
        if grew > N4_LIVE_KB:
            found.add("FAIL", words)
        else:
            found.note(words)
        words = "native memory grew %d KB from minute %d to %d that the live heap does not explain" % (
            unexplained, N4_LIVE_FROM, N4_LIVE_TO)
        if case == "with_node":
            try:                            # where nothing is known of the pages, nothing is forgiven for them
                opened = pages(run.one("n4", "with_node"))
            except Incomplete as why:
                words += "; nothing is subtracted, since with_node's own pages are no measure: %s" % why
            else:
                try:
                    alone = pages_malloc(run, opened)
                    unexplained -= alone
                    words += ", and %d with the same pages alone, so %d are Node's or ours" % (alone, unexplained)
                except Incomplete as why:
                    words += "; without_node's is unknown: %s" % why
        if unexplained > N4_NATIVE_KB:
            found.add("INCOMPLETE", "%s: A PERSON MUST LOOK: %s, over %d. This case's malloc and regions lines say more" % (
                case, words, N4_NATIVE_KB))
        else:
            found.note("%s: %s" % (case, words))

    def measured(case):
        """(MB grown from minute 2 to 10, the peak), for the plan's limit; and the later growth, said."""
        try:
            report = run.one("n4", case)
            check_crashes(report)
            if crashes_of(report):
                raise Incomplete("it crashed")
            size, peak = resident(report, (N4_FROM_MINUTE, N4_TO_MINUTE, N4_MINUTES))
        except Incomplete as why:
            raise Incomplete("%s: %s" % (case, why))
        found.note("resident memory: %s grew %.1f MB from minute 2 to 10 and %.1f from 10 to 30" % (
            case, (size[1] - size[0]) / 1024.0, (size[2] - size[1]) / 1024.0))
        return size[1] - size[0], peak

    def recorded(case):
        """The plan's limit, on resident memory in the first ten minutes: with it run A was judged, and it goes on being said."""
        (grew, peak), (control_grew, control_peak) = (measured(one) for one in ("with_node", "without_node"))
        try:
            opened, control_opened = (pages(run.one("n4", one)) for one in ("with_node", "without_node"))
        except Incomplete as why:
            raise Incomplete("the pages: %s" % why)
        if abs(opened - control_opened) > N4_PAGES_APART * opened:
            raise Incomplete("without_node: %d pages, and %d with Node: not the same cycle" % (control_opened, opened))
        words = "grew %.1f MB with Node and %.1f without, peaks %.0f and %.0f MB: " % tuple(
            kb / 1024.0 for kb in (grew, control_grew, peak, control_peak))
        if grew <= N4_GROWTH_KB:
            words += "within the ten-minute limit"
        else:
            words += "PAST the ten-minute limit of %d MB, and %.1f over the control's%s" % (
                N4_GROWTH_KB // 1024, (grew - control_grew) / 1024.0,
                "" if grew - control_grew > N4_OVER_CONTROL_KB else ": the pages grow without Node too")
        found.note("resident memory, recorded only: " + words)

    each(found, ("with_node", "work_only"), load)
    each(found, ("with_node", "work_only"), heap)
    for case, record in (("with_node", recorded), ("work_only", measured)):
        try:
            record(case)
        except Incomplete as why:
            found.unanswered("resident memory: %s" % why)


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
        said = field(report, "stdout", lambda value: isinstance(value, TEXT), "text")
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


N8_RECORDED = ("copied_launcher_reads_a", "copied_bundle_reads_a", "unbound_reads_own", "update_reads_a", "named_reads_own",
               "named_update_reads", "named_claimant_reads", "named_a_reads")
N8_ANSWER = re.compile(r"(read|-?[0-9]+)(, with Keychain interaction on)?$")


def judge_n8(run, found):
    def judge(case):
        report = run.one("n8", case)
        for name in N8_RECORDED:
            answer = report.get(name, "not recorded")
            if not isinstance(answer, TEXT) or not N8_ANSWER.match(answer) or answer.startswith(N8_ABSENT):
                found.unanswered("%s: %s: %s" % (case, name, answer))
        doubts = [] if flag_of(report, "interaction_off") else ["Keychain interaction was on, so a dialog could come up"]
        for name, fails, words in (
                ("a_reads_own", N8_DENIED + (N8_ABSENT,), "A can't read its own item"),
                ("b_reads_a", ("read",), "B can read A's item"),
                ("a_reads_after_change", N8_DENIED + (N8_ABSENT,), "A can't read its item after the runtime changed"),
                ("node_mode_reads_a", N8_DENIED + (N8_ABSENT,), "run-as-Node under A's launcher is not A")):
            try:
                answer = text_of(report, name)
                if answer in fails:
                    found.add("FAIL", "%s: %s (%s)" % (case, words, answer))
                elif answer not in (N8_DENIED if name == "b_reads_a" else ("read",)):
                    doubts.append("%s is %s" % (name, answer))
            except Incomplete as why:
                doubts.append(str(why))
        if doubts:
            raise Incomplete(", ".join(doubts))
        if text_of(report, "b_reads_own") != "read":
            raise Incomplete("B can't read its own item, so its refusal of A's shows nothing")
        if text_of(report, "runtime_before") == text_of(report, "runtime_after"):
            raise Incomplete("the runtime's bytes did not change")
        found.note("for the maintainer, not judged, %s: %s" % (
            case, ", ".join("%s %s" % (name, report.get(name, "not recorded")) for name in N8_RECORDED)))
    each(found, CASES["n8"], judge)


# ---- the run

def judge_order(run, found):
    places = {}
    for name, reports in run.reports.items():
        for report in reports:
            try:
                places.setdefault(name, []).append(count_of(report, "seq"))
            except Incomplete as why:
                raise Incomplete("%s %s: %s" % (name + (why,)))
    every = [seq for seqs in places.values() for seq in seqs]
    if not every:
        raise Incomplete("no report")
    if len(set(every)) != len(every):
        found.add("INCOMPLETE", "two reports have the same seq")

    def of(wanted):
        return [seq for name, seqs in places.items() if name not in UNORDERED and wanted(*name) for seq in seqs]
    for before, after, words in (
            (of(lambda probe, _: probe == "first"), of(lambda probe, _: probe != "first"), "the tests that may crash did not run first"),
            (of(lambda probe, _: probe != "n5"), of(lambda probe, _: probe == "n5"), "N5 did not run last"),
            (of(lambda _, case: case.startswith("planted:")), of(lambda _, case: case.startswith("real:")),
             "a planted case ran after a real one")):
        if before and after and max(before) > min(after):
            found.add("INCOMPLETE", words)


def crashes_of(report):
    """What says that the report's run crashed, in words."""
    said = [": %s" % report.get("reason")] if report.get("status") == "crashed" else []
    crashes, pids = report.get("crash_reports"), report.get("pids")
    return said + [": %s" % crash.get("name") for crash in crashes if isinstance(crash, dict) and crash.get("pid") in pids
                   ] if isinstance(crashes, list) and isinstance(pids, list) else said


def judge_crashes(run, probe, found):
    """A crash with Node in the run is a clear answer, whatever else the report lacks. One without is named first."""
    for (name, case), reports in run.reports.items():
        for report in reports if name == probe else []:
            for words in crashes_of(report):
                if name == "n5":    # which is only recorded; judge_n5 finds the measurement missing
                    found.head("%s: it crashed, and not as it was meant to%s" % (case, words))
                elif (name, case) in WITHOUT_NODE:
                    found.head("%s: it crashed without Node%s" % (case, words))
                else:
                    found.add("FAIL", "%s: it crashed%s" % (case, words))


JUDGES = {"guest": judge_guest, "jitter": judge_jitter, "first": judge_first, "n1": judge_n1, "n1b": judge_n1b,
          "n2": judge_n2, "n3": judge_n3, "n4": judge_n4, "n5": judge_n5, "n6": judge_n6, "n7": judge_n7,
          "n7b": judge_n7b, "n8": judge_n8, "order": judge_order}


def judge(lines):
    return judge_run(*read_log(lines))


def judge_run(reports, bad):
    """[(probe, kind, words)...] for what read_log gave, the whole run's last."""
    run, verdicts, lost = Run(reports), [], []
    for probe in sorted(CASES) + ["order"]:    # python 2.7 keeps no order of its own
        found = Findings()
        judge_crashes(run, probe, found)
        try:
            JUDGES[probe](run, found)
        except Incomplete as why:
            found.add("INCOMPLETE", str(why))
        except (ArithmeticError, AttributeError, KeyError, TypeError, ValueError) as error:  # what it had found still counts
            found.add("INCOMPLETE", "its reports could not be read: %r" % error)
        verdicts.append((probe,) + found.verdict())
        lost += [probe] * found.lost
    if bad:
        verdicts.append(("log", "INCOMPLETE", "; ".join(bad)))
    worst = min((kind for _, kind, _ in verdicts), key=KINDS.index)
    words = "but %d recorded question%s NO ANSWER: %s" % (
        len(lost), " has" if len(lost) == 1 else "s have", ", ".join(sorted(set(lost)))) if lost else ""
    return verdicts + [("run A", worst, words)]


def main(arguments):
    if len(arguments) != 1:
        print(__doc__)
        return 2
    with io.open(arguments[0], encoding="utf-8", errors="replace") as log:
        verdicts = judge(log)
    for probe, kind, words in verdicts:
        print(("%s: %s  %s" % (probe, kind, words)).rstrip().encode("ascii", "backslashreplace").decode("ascii"))
    kind = verdicts[-1][1]
    print("node: %s" % (kind if kind in ("PASS", "FAIL", "INCOMPLETE") else "INCOMPLETE run A is %s" % kind))
    return 0 if kind == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
