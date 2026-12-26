#!/usr/bin/python
# platform: macOS-only -- the disposable 10.9.5 CI guest, with its Python 2.7. The probes open windows, take the keyboard and the
#           pointer, crash on purpose and use the Keychain: never run them on a machine someone is using
# spec: verify.py "THE LOG FORMAT" -- the one program that prints reports. Python 2.7 or 3, for its tests
"""usage: run_node_probes.py before-login|session STATE [PROBE[:CASE]...]

Runs the probes of guest run A that belong to the half (before-login has the cases that verify.py calls "nobody"), or those named,
and prints a report for each. The order of a session:
the tests that may crash; then what decides the most for the least time, so that a run cut short has it; N5 last. Every probe
has a limit, past which it is killed and reported; none stops the rest. None starts unless its limit fits in what is left of the
budget. STATE is a directory that outlives the restart between the halves: it has the last "seq" and the snapshots.

What isn't a report is a line that begins with "node-probes:", for whoever reads the log.

Environment: RECAULK_ELECTRON_PROBES must be true and GUEST_MARKER (default /usr/local/sbin/guest-macosx-shutdown) an executable
that only a mavericks-vm guest has, or nothing runs. Where the default itself is missing, only what is harmless does. NODE_PROBES_BUDGET is the seconds all of a half may take
(480 before the login, 5500 in the session): whoever kills this program late does not reach the probes, which lead sessions of
their own.
NODE_PROBES_KEYCHAIN is the default keychain made for this run. For tests: NODE_PROBES_WINDOWLESS=1 runs what needs no window
server without it, and NODE_PROBE_PREFIX is another node24.
"""
from __future__ import print_function

import ctypes
import hashlib
import json
import math
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
MARK = "ELECTRON-NODE-" + "PROBE "          # in two parts, so that no echo of this file is a report
LINE_MOST = 16000
RECORDED = {"limit": 10, "grace": 5}      # seconds for an answer of N8 that nothing judges: one that hangs leaves the others time
MOST_ATTEMPTS = 3
STILL_MS = 60
# make-snapshot.js's marker: without it node did not start from the snapshot
MARKED = "process.exitCode = globalThis.snapshotMarker === 'from the snapshot' ? 0 : 3"
OPENED = 20                                 # seconds for an app that `open` started to say so
HELPER = 20                                 # seconds for a program that should take one
GUEST = "/usr/local/sbin/guest-macosx-shutdown"     # what only a mavericks-vm guest has
HARMLESS = ("jitter", "n1", "n1b", "n4", "n6", "n7")   # without a window, anywhere; probe.m has the same rule for the app
# seconds. M16 saw over 5 minutes; past 1 the maintainer hears of it anyway, so the least is what a session short of time gives
N5_WAIT, N5_LEAST = 420, 90
N5_MORE = 90                                # what an n5 case takes beside its wait
N5_CASES = ["addon_no_libnode", "addon", "app"]
# what an n4 case takes: its start, 5 s, 30 minutes and 5 s, its last work, and a minute at rest; and what may come after
N4_LONGEST, N4_MORE = 1950, 60
BUDGET = {"nobody": 480, "session": 5500}
SLOW_START_MS = 3000                        # an app's case begins within about 2 s, but a few took 8 to 9 more in run A
SYSTEM_LINES = 3000                         # of the system's log, and of each line so many characters
CRASH_LINES, FRAMES = 400, 15               # of a crash report, and of each of its threads
NOTED = re.compile(r"[0-9]+(\.[0-9]+)?$")    # when a note was taken
N4_RECORDED = ("heap", "gc", "live", "malloc", "regions", "jump", "mark")      # probe.js's and cases.m's notes
SAYS = "run-as-node ok"
RUN_AS_NODE = {"ELECTRON_RUN_AS_NODE": "1"}
DENIED = ("com.apple.windowserver", "com.apple.windowserver.active", "com.apple.coreservices.launchservicesd",
          "com.apple.CoreServices.coreservicesd")
PROFILE = "(version 1)(allow default)(deny mach-lookup %s)" % " ".join('(global-name "%s")' % name for name in DENIED)
CRASHES = [os.path.expanduser("~/Library/Logs/DiagnosticReports"), "/Library/Logs/DiagnosticReports"]
SIGNALS = {"SIGILL": 4, "SIGTRAP": 5, "SIGABRT": 6, "SIGFPE": 8, "SIGBUS": 10, "SIGSEGV": 11, "SIGSYS": 12}


# ---- the clock that every process shares

def _clock():
    try:
        library = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
        ticks = library.mach_absolute_time
        ticks.restype = ctypes.c_uint64
        base = (ctypes.c_uint32 * 2)()
        library.mach_timebase_info(base)
        ratio = base[0] / float(base[1]) / 1e6
        return lambda: ticks() * ratio
    except (OSError, AttributeError):       # another system, for tests
        return lambda: time.time() * 1000


now = _clock()


def worded(value):
    """VALUE, an exception or a string of either kind, as text: python 2.7 can't mix bytes beyond ASCII with it."""
    if isinstance(value, Exception):
        try:
            value = type(u"")(value)
        except UnicodeError:
            value = str(value)
    return value.decode("utf-8", "replace") if isinstance(value, bytes) else value


def say(text):
    for line in worded(text).splitlines() or [""]:
        print("node-probes: %s" % line.encode("ascii", "replace").decode("ascii"))
    sys.stdout.flush()


# ---- the reports

def rebased(times, zero):
    """TIMES of the shared clock, as whole ms since ZERO."""
    return [int(math.floor(one - zero)) for one in times]


def control_of(times, zero, start=None):
    """CONTROL, from every fire of tick's timer, or from the last that is a second before START on: a report has only so much room."""
    fires = rebased(times, zero)
    if start is not None:
        fires = fires[max([0] + [n for n, one in enumerate(fires) if one <= start - 1000]):]
    if not fires:
        raise Missing("the control never fired")
    return {"first": fires[0], "last": fires[-1], "fires": len(fires),
            "gaps": [[a, b] for a, b in zip(fires, fires[1:]) if b - a > STILL_MS]}


def report_line(report):
    text = MARK + json.dumps(report, sort_keys=True, separators=(",", ":"), allow_nan=False)
    if len(text) > LINE_MOST:
        raise ValueError("the report has %d characters" % len(text))
    return text


def sampled(report):
    """Its resident memory, without most of the samples that no median needs: a report has only so much room."""
    kept, last = [], None
    for ms, kb in report["rss"]:
        into = (ms - report["from"]) / 1000.0
        if last is None or into - last >= 9.5 or [1 for minute in (2, 10, 20, 30) if -31 <= into - 60 * minute <= 1]:
            kept.append([ms, kb])
            last = into
    return kept


def seen_of(look, cover):
    """What cases.m saw of N2's window: whether AppKit calls it visible, and whether the window server, which lists windows from the
    front, has one of the process COVER above it that is not transparent and hides all of it. None if ours is not in the list.
    Only COVER's count: this 10.9.5 Mac's own list has an opaque window of the window server's, over the whole screen."""
    windows = look["windows"]
    ours = [n for n, one in enumerate(windows) if one["number"] == look["number"]]
    above, covered = [], None

    def edges(one):
        x, y, width, height = one["bounds"]
        return x, y, x + width, y + height
    if ours:
        left, top, right, bottom = edges(windows[ours[0]])
        meets = lambda e: e[0] < right and e[2] > left and e[1] < bottom and e[3] > top
        above = [one for one in windows[:ours[0]] if meets(edges(one))]
        covered = any(e[0] <= left and e[1] <= top and e[2] >= right and e[3] >= bottom and one["alpha"] >= 1 and
                      one["pid"] == cover for one, e in [(one, edges(one)) for one in above])
    # platform: NSWindowOcclusionStateVisible is 2; 10.9's AppKit always sets 0x2000 as well
    return {"ms": look["ms"], "visible": bool(look["occlusion"] & 2), "active": look["active"], "covered": covered, "above": above,
            "screens": look["screens"], "displays": look["displays"]}


class Missing(Exception):
    """A probe has no answer, and the reason."""


class Crashed(Missing):
    """It has none because a signal ended it. MORE: what is known all the same."""

    def __init__(self, why, **more):
        Missing.__init__(self, why)
        self.more = more


class Printer(object):
    """Gives each report its place in the run's order, and prints it whole."""

    def __init__(self, state):
        self.path = os.path.join(state, "seq")
        self.seq = 0
        try:
            with open(self.path) as last:
                self.seq = int(last.read())
        except (IOError, ValueError):
            pass

    def __call__(self, probe, case, fields, status="ok", reason=None):
        self.seq += 1
        with open(self.path, "w") as last:
            last.write("%d\n" % self.seq)
        report = dict(fields, probe=probe, case=case, status=status, seq=self.seq)
        if reason is not None:
            report["reason"] = worded(reason)[:600]
        try:
            line = report_line(report)
        except ValueError as error:         # too long, or not a finite number: the log could not have carried it
            report = {"probe": probe, "case": case, "status": "timeout", "seq": self.seq, "reason": "not a timeout: %s" % error}
            if "attempt" in fields:
                report["attempt"] = fields["attempt"]
            line = report_line(report)
        print(line)
        sys.stdout.flush()
        return report


# ---- the verifier's own rule for what may be tried again

def load_verifier():
    if HERE not in sys.path:
        sys.path.insert(0, HERE)
    import verify
    return verify


def inconclusive(verifier, reports):
    """Whether verify.py calls this attempt INCONCLUSIVE: the only verdict that may be tried again."""
    reports = [dict(json.loads(json.dumps(report)), attempt=1) for report in reports]
    name = reports[0]["probe"]
    try:
        if name == "n1":
            run, _, case = reports[0]["case"].partition(":")
            kind = verifier.n1_case(reports[0], case, "default" if run == "planted" else "common")[0]
        elif name == "n1b":
            kind = verifier.n1b_pair(reports)[0]
        else:
            found = verifier.Findings()
            verifier.judge_n2(verifier.Run({(name, reports[0]["case"]): reports}), found)
            kind = [one for one, words in found.said if words.startswith(reports[0]["case"] + ": ")]
            kind = kind[0] if kind else "PASS"
    except verifier.Incomplete:
        return False
    return kind == "INCONCLUSIVE"


# ---- processes

def processes():
    """[(pid, command)...]"""
    found = []
    for line in output(["/bin/ps", "-axo", "pid=,comm="]).splitlines():
        pid, _, command = line.strip().partition(" ")
        if pid.isdigit():
            found.append((int(pid), command.strip()))
    return found


def webkit_children():
    return set(pid for pid, command in processes() if "com.apple.WebKit" in command)


def in_crash(pid):
    """Whether PID is a crashed process that ReportCrash still holds: it is exiting, for as long as that works (plan, M16: `UE`)."""
    state = output(["/bin/ps", "-o", "state=", "-p", "%d" % pid]).strip()
    return "E" in state and any(os.path.basename(command) == "ReportCrash" for _, command in processes())


def crash_files():
    found = set()
    for directory in CRASHES:
        try:
            found.update(os.path.join(directory, name) for name in os.listdir(directory) if name.endswith(".crash"))
        except OSError:
            pass
    return found


def shortened(text):
    """The lines of a crash report that say what every thread was doing, and none of its images. The one that it blames need not be
    the one that crashed: in run A it was once the main thread and once a worker of V8's, for the same addon."""
    kept, frames = [], 0
    for line in text.splitlines():
        if line.startswith("Binary Images:"):
            break
        frames = frames + 1 if re.match(r"\d+ ", line) else 0
        if frames <= FRAMES:
            kept.append(line[:200])
    return kept[:CRASH_LINES]


def crash_of(text):
    """({"name", "pid"}, signal or None) from the text of a crash report, or None."""
    process = re.search(r"^Process:\s+(.*?) \[(\d+)\]", text, re.M)
    if not process:
        return None
    kind = re.search(r"^Exception Type:.*\((SIG[A-Z]+)\)", text, re.M)
    return {"name": process.group(1), "pid": int(process.group(2))}, SIGNALS.get(kind.group(1)) if kind else None


class Crashes(object):
    """The crash reports that come after this was made. One for each half, so that none goes unseen between two probes."""

    def __init__(self):
        self.known, self.found, self.signals, self.start = crash_files(), [], {}, 0

    def mark(self):
        """LOOK then gives those that come from here on."""
        self.start = len(self.found)

    def look(self, seconds=0.0, pid=None):
        """Those since MARK. Waits up to SECONDS for one, or for that of PID: a report is written after the crash."""
        end = time.time() + seconds
        while True:
            for path in sorted(crash_files() - self.known):
                try:
                    with open(path, "rb") as report:
                        text = report.read().decode("utf-8", "replace")
                except (IOError, OSError):
                    continue
                crash = crash_of(text)
                if not crash:
                    continue                # still being written
                self.known.add(path)
                self.found.append(crash[0])
                self.signals[crash[0]["pid"]] = crash[1]
                say("crash report %s" % os.path.basename(path))
                say("\n".join("| " + line for line in shortened(text)))
            if (self.found[self.start:] if pid is None else pid in self.signals) or time.time() >= end:
                return self.found[self.start:]
            time.sleep(0.2)


def ended(code):
    """{"exit", "signal"} for what subprocess says of a process that is gone."""
    return {"exit": code if code >= 0 else None, "signal": -code if code < 0 else None}


class Child(object):
    """A program in a process group of its own, with its output in files."""
    stopped = False

    def __init__(self, probes, name, command, env=None, closed=(), stdin=None):
        self.name, self.probes = name, probes
        self.out, self.err = (os.path.join(probes.fresh("child"), one) for one in ("out", "err"))
        environment = dict(probes.environment, **(env or {}))

        def alone():
            os.setsid()
            for fd in closed:
                os.close(fd)
        with open(os.devnull) as nothing, open(self.out, "w") as out, open(self.err, "w") as err:
            self.began = now()
            self.process = subprocess.Popen(command, stdin=nothing, stdout=out, stderr=err, env=environment, close_fds=True,
                                            preexec_fn=alone)
        self.pid = self.process.pid
        self.gone = None
        probes.children.append(self)
        probes.ran[self.pid] = "%s, for %s" % (name, probes.doing)

    def alive(self):
        if self.gone is None and self.process.poll() is not None:
            self.gone = now()
        return self.gone is None

    def wait(self, seconds, step=0.005):
        """Whether it ended within SECONDS."""
        end = now() + seconds * 1000
        while self.alive() and now() < end:
            time.sleep(step)
        return not self.alive()

    def finish(self, seconds, step=0.005, watch=None, grace=None):
        """Waits up to SECONDS for it to end by itself, or as long as the probe has left. Raises Crashed if a signal ended it, if it
        has a crash report, or if ReportCrash holds it; or else Missing if it goes on. A late one's crash report is waited for
        GRACE seconds, or as long as the probe has left."""
        crashes, seconds = self.probes.crashes, min(seconds, self.probes.rest(seconds))
        end, look = time.time() + seconds, time.time() + 1
        while self.alive() and time.time() < end and self.pid not in crashes.signals:
            if time.time() >= look:
                look = time.time() + 1
                crashes.look()
                if watch:
                    watch()
            time.sleep(step)
        if self.alive():
            grace = self.probes.rest(0) if grace is None else min(grace, self.probes.rest(grace))
            end = time.time() + grace
            while self.alive() and self.pid not in crashes.signals and time.time() < end:
                crashes.look(1, self.pid)
        self.check()
        if self.alive():
            raise Missing("it did not end within %d s" % seconds)

    def check(self):
        """Raises Crashed if it has crashed, whether or not it is gone."""
        crashes = self.probes.crashes
        crashes.look()
        killed = not self.alive() and self.process.returncode < 0
        if killed:
            crashes.look(min(20, self.probes.rest(20)), self.pid)
        if self.pid in crashes.signals:
            by = crashes.signals[self.pid]
            raise Crashed("signal %s, by its crash report" % (by or "unknown"))
        if killed:
            raise Crashed("signal %d; no crash report came" % -self.process.returncode)
        if self.alive() and in_crash(self.pid):
            self.probes.held.append(self.pid)
            raise Crashed("a crashed process that ReportCrash still holds; its report had not come")

    def stop(self):
        if self.stopped:
            return
        self.stopped = True
        try:
            os.killpg(self.pid, signal.SIGKILL)
        except OSError:
            pass
        if self.alive():
            self.wait(10)                   # one that ReportCrash holds may outlast even this

    def ended(self):
        return ended(self.process.returncode)

    def read(self, which="out"):
        with open(getattr(self, which), "rb") as text:
            return text.read().decode("utf-8", "replace")

    def complain(self):
        text = self.read("err").strip()
        if text:
            say("%s: its stderr ends:" % self.name)
            say("\n".join("| " + line[:300] for line in text.splitlines()[-25:]))


class App(Child):
    """Node Probe, or another of the bundles, in one of the cases of cases.m."""

    def __init__(self, probes, case, app="Node Probe", zero=None, env=None, closed=(), **options):
        self.directory = probes.fresh("app")
        self.zero = math.floor(now()) if zero is None else zero
        options = dict({"case": case, "zero": "%.0f" % self.zero, "report": os.path.join(self.directory, "report"),
                        "notes": os.path.join(self.directory, "notes"), "file": probes.file, "scratch": self.directory,
                        "fds": os.path.join(HERE, "bin", "fds")}, **options)
        if probes.windowless:
            options["windowless"] = "1"
        self.arguments = []
        for name in sorted(options):
            self.arguments += ["--" + name.replace("_", "-"), options[name]]
        Child.__init__(self, probes, "%s %s" % (app, case), [probes.launcher(app)] + self.arguments, env=env, closed=closed)

    def notes(self, name=None):
        """[(time, name, value)...], or the first (time, value) of NAME, or None."""
        return read_notes(os.path.join(self.directory, "notes"), name)

    def until(self, names, seconds):
        """The first of the notes NAMES to come, as (time, value); None if the process ends or SECONDS pass before."""
        end = now() + seconds * 1000
        while True:
            alive = self.alive()
            for name in names:
                if self.notes(name):
                    return self.notes(name)
            if not alive or now() > end:
                return None
            time.sleep(0.02)

    def used_snapshot(self):
        """What `hello` says of its snapshot, or None."""
        try:
            with open(os.path.join(self.directory, "report")) as text:
                return json.load(text)[0]["snapshot_used"]
        except (IOError, ValueError, KeyError, IndexError):
            return None

    def reports(self, limit, watch=None, grace=None):
        """What it wrote, once it has ended by itself with status 0. GRACE is as for `finish`."""
        try:
            self.finish(limit, step=0.05, watch=watch, grace=grace)
            late = False
        except Crashed as crash:
            crash.args = ("%s, %s" % (crash, "after its report" if self.notes("reported") else "before it had reported"),)
            self.stop()
            self.complain()
            raise
        except Missing:
            late = True
        self.stop()
        code = self.process.returncode
        failed = self.notes("failed")
        if late or code != 0 or failed:
            self.complain()
        try:
            with open(os.path.join(self.directory, "report")) as text:
                reports = json.load(text)
        except (IOError, ValueError):
            if late:
                raise Missing("no report within %d s" % limit)
            raise Missing("not a timeout: it ended with status %s: %s" % (code, failed[1] if failed else "it did not say why"))
        if late:
            say("%s: it reported, but did not end within %d s" % (self.name, limit))
        elif code:
            say("%s: it reported, and ended with status %d" % (self.name, code))
        return reports


def read_notes(path, name=None):
    """A line that doesn't begin with a time goes on with the note before it: whatever it holds must not cost anyone a report."""
    found = []
    try:
        with open(path) as lines:
            for line in lines:
                parts = line.rstrip("\n").split(" ", 2)
                if not line.endswith("\n"):
                    continue
                if len(parts) == 3 and NOTED.match(parts[0]):
                    found.append((float(parts[0]), parts[1], parts[2]))
                elif found:
                    found[-1] = found[-1][:2] + (found[-1][2] + " " + line.strip(),)
    except IOError:
        pass
    if name is None:
        return found
    for at, which, value in found:
        if which == name:
            return at, value
    return None


class Tick(Child):
    """The 50 ms timer in a process of its own."""

    def __init__(self, probes):
        self.path = os.path.join(probes.fresh("tick"), "fires")
        Child.__init__(self, probes, "tick", [os.path.join(HERE, "bin", "tick"), self.path])

    def fires(self):
        """Its fires, on the shared clock; it ends."""
        if self.alive():
            os.kill(self.pid, signal.SIGTERM)
        if not self.wait(5):
            self.stop()
        try:
            with open(self.path) as lines:
                return [float(line) for line in lines]
        except (IOError, ValueError):
            raise Missing("not a timeout: the control wrote no fires")


def denials_of(log, pid):
    """What sandboxd's lines in LOG say was denied to PID."""
    return re.findall(r"\(%d\) deny (.*?)\s*$" % pid, log, re.M)


def lists(listing, pid):
    """Whether `lsappinfo list` names the process."""
    return re.search(r"\bpid = %d\b" % pid, listing) is not None


def images_of(text):
    """The images that dyld says it loaded."""
    return [path for path in re.findall(r"^dyld: loaded: (.*?)\s*$", text, re.M)]


def output(command, limit=HELPER):
    """What COMMAND writes. Missing if it does not end within LIMIT seconds: no helper may hold up more than its own probe."""
    with tempfile.TemporaryFile() as out, open(os.devnull) as nothing:
        try:
            child = subprocess.Popen(command, stdin=nothing, stdout=out, stderr=subprocess.STDOUT, close_fds=True, preexec_fn=os.setsid)
        except OSError as error:
            return "%s: %s" % (command[0], worded(error))
        end = time.time() + limit
        while child.poll() is None and time.time() < end:
            time.sleep(0.01)
        late = child.poll() is None
        if late:
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except OSError:
                pass
            time.sleep(0.2)
            child.poll()                    # one that not even this ends is left behind
        out.seek(0)
        said = out.read().decode("utf-8", "replace")
    if late:
        raise Missing("%s did not end within %d s; it wrote: %s" % (" ".join(command[:3]), limit, said[-200:]))
    return said


def evidence(command, limit=HELPER):
    """OUTPUT for whoever reads the log: that it hung is an answer too."""
    try:
        return output(command, limit)
    except Missing as why:
        return worded(why)


def privileged(command):
    """COMMAND as root, in the disposable guest; anywhere else as whoever runs this, so that no test takes root on somebody's Mac.
    spec: tests/no-sudo.sh -- nothing else here names sudo"""
    return ["/usr/bin/sudo", "-n"] + command if os.access(GUEST, os.X_OK) else command


def digest(*paths):
    whole = hashlib.sha256()
    for path in paths:
        with open(path, "rb") as data:
            whole.update(data.read())
    return whole.hexdigest()


# ---- the probes

class Probes(object):
    def __init__(self, half, state):
        self.half, self.state, self.printed = half, state, Printer(state)
        self.windowless = os.environ.get("NODE_PROBES_WINDOWLESS") == "1"
        self.prefix = os.environ.get("NODE_PROBE_PREFIX", "/usr/local/mavergreen/node24")
        self.budget = time.time() + float(os.environ.get("NODE_PROBES_BUDGET") or BUDGET[half])
        self.scratch = os.path.realpath(tempfile.mkdtemp(prefix="node-probes."))
        self.count = 0
        self.disposable = os.access(GUEST, os.X_OK)
        self.crashes, self.deadline, self.doing = Crashes(), None, "nothing"
        self.began, self.starts, self.slow = time.time(), 0, []     # [(pid, how long each part of its start took)...]
        self.children, self.ran, self.held = [], {}, []     # since the probe began; {pid: what}; crashed, without a report yet
        self.summary = [("Stop, then End, with a busy worker", "not tried"),
                        ("n8", "it did not come to Keys E, whose signature does not bind its Info.plist")]
        # {a bundle: its program}, where the names differ: an update, or a copy, has the program's old name
        self.programs = {"Node Keys A copied": "Node Keys A", "Node Keys F": "Node Keys A", "Node Keys G updated": "Node Keys G"}
        self.environment = dict((name, value) for name, value in os.environ.items() if name in (
            "HOME", "USER", "LOGNAME", "TMPDIR", "SHELL", "__CF_USER_TEXT_ENCODING", "SECURITYSESSIONID", "DYLD_LIBRARY_PATH",
            "NODE_PROBE_PREFIX"))
        self.environment.update(PATH="/usr/bin:/bin:/usr/sbin:/sbin", LC_ALL="en_US.UTF-8")
        # N8 changes the runtime's bytes, so the bundles are a copy of the run's own
        self.apps = os.path.join(self.scratch, "apps")
        shutil.copytree(os.path.join(HERE, "apps"), self.apps)
        self.runtime = os.path.join(self.apps, "recaulk-electron")
        self.file = os.path.join(self.scratch, "file")
        with open(self.file, "wb") as data:
            data.write(os.urandom(65536))
        self.verifier = None

    def close(self):
        shutil.rmtree(self.scratch, ignore_errors=True)

    def fresh(self, name):
        self.count += 1
        path = os.path.join(self.scratch, "%d.%s" % (self.count, name))
        os.mkdir(path)
        return path

    def launcher(self, app="Node Probe"):
        return os.path.join(self.apps, app + ".app", "Contents", "MacOS", self.programs.get(app, app))

    def left(self):
        return self.budget - time.time()

    def rest(self, otherwise):
        """The seconds that the probe under way has left of its limit; OTHERWISE outside of one."""
        return otherwise if self.deadline is None else max(0, self.deadline - time.time())

    def sum_up(self, what, words):
        """Said now, and once more at the end, where verify.py's verdict follows."""
        say("%s: %s" % (what, words))
        self.summary = [one for one in self.summary if one[0] != what] + [(what, words)]

    def tidy(self):
        """After every probe, whatever became of it: nothing it started goes on, and new crash reports are printed."""
        for child in self.children:
            try:
                if child.alive():
                    child.stop()
            except Exception as error:
                say("%s: could not be stopped: %s" % (child.name, worded(error)))
            if isinstance(child, App):
                self.started(child)
        self.children, self.deadline, self.doing = [], None, "nothing"
        self.crashes.look()

    def started(self, app):
        """How long each part of an app's start took. Some took 8 to 9 s more in run A, and nothing said which part."""
        since = lambda at: "never" if at is None else "%.0f ms" % (at - app.began)
        notes = [app.notes(name) for name in ("pid", "started", "case")]
        main, node, case = [one and one[0] for one in notes]
        words = "%s: main %s, Node %s, its case %s, gone %s" % (
            self.ran.get(app.pid, app.name), since(main), since(node), since(case), since(app.gone))
        say("start of " + words)
        self.starts += 1
        if case is None or case - app.began > SLOW_START_MS:
            self.slow.append((app.pid, words))

    def system_log(self):
        """The system's own log since this half began, after a pass too: the job keeps it only after a failure."""
        command = privileged(["/usr/bin/syslog", "-F", "bsd", "-k", "Time", "ge", "%d" % (self.began - 5)])
        lines = evidence(command, 60).splitlines()
        half = SYSTEM_LINES // 2
        if len(lines) > SYSTEM_LINES:
            lines = lines[:half] + ["%d lines left out" % (len(lines) - 2 * half)] + lines[-half:]
        say("the system's log since this half began, %d lines:" % len(lines))
        for line in lines:
            say("system | " + line[:300])

    def as_node(self, arguments, name="run-as-Node", **more):
        env = dict(RUN_AS_NODE, **more.pop("env", {}))
        return Child(self, name, more.pop("before", []) + [self.launcher(more.pop("app", "Node Probe"))] + arguments, env=env, **more)

    def try_it(self, probe, cases, limit, work):
        """WORK gives the reports' fields, one for each of CASES, within LIMIT seconds. Whatever goes wrong with it is said in a
        report of each, and the run goes on. In place of a case's fields WORK may give the Missing that explains why there are none.
        Returns them as printed."""
        attempt = None
        if isinstance(cases, tuple):
            cases, attempt = cases
        more = {} if attempt is None else {"attempt": attempt}
        began = time.time()
        self.deadline, self.doing = began + limit, "%s %s" % (probe, " ".join(cases))
        self.crashes.mark()
        if self.left() < limit:
            status, reason, fields = "timeout", "not started: it may take %d s, and %d are left" % (limit, self.left()), None
        else:
            try:
                fields = work()
                printed = [self.lost(probe, case, more, one) if isinstance(one, Missing) else self.printed(probe, case, dict(one, **more))
                           for case, one in zip(cases, fields)]
                say("%s %s took %d s" % (probe, " ".join(cases), time.time() - began))
                return printed
            except Crashed as crash:
                status, reason = "crashed", worded(crash)
                more = dict(crash.more, **more)
            except Missing as why:
                status, reason = "timeout", worded(why)
            except Exception as error:  # the probe's own fault, which must not take the others with it
                status, reason = "timeout", "not a timeout: %s: %s" % (type(error).__name__, worded(error))
            finally:
                self.tidy()
        say("%s %s: %s after %d s: %s" % (probe, " ".join(cases), status, time.time() - began, reason))
        return [self.printed(probe, case, more, status, reason) for case in cases]

    def lost(self, probe, case, more, why):
        """The report of one of several cases, that crashed or gave no answer."""
        crashed = isinstance(why, Crashed)
        say("%s %s: %s" % (probe, case, worded(why)))
        return self.printed(probe, case, dict(why.more if crashed else {}, **more), "crashed" if crashed else "timeout", worded(why))

    def repeat(self, probe, cases, limit, work):
        """TRY_IT again while verify.py calls the attempt INCONCLUSIVE, at most twice."""
        for attempt in range(1, MOST_ATTEMPTS + 1):
            printed = self.try_it(probe, (cases, attempt), limit, work)
            if [one for one in printed if one["status"] != "ok"] or attempt == MOST_ATTEMPTS:
                return
            try:
                self.verifier = self.verifier or load_verifier()
                if not inconclusive(self.verifier, printed):
                    return
            except Exception as error:
                say("%s %s: no telling whether to try again: %s: %s" % (probe, cases, type(error).__name__, worded(error)))
                return
            if self.left() < limit:         # a try that did not run would be a worse answer than an inconclusive one
                say("%s %s: inconclusive, and no time to try again" % (probe, " ".join(cases)))
                return
            say("%s %s: inconclusive, so it is tried again" % (probe, " ".join(cases)))

    # ---- the guest, and its idle jitter

    def pf(self):
        status = output(privileged(["/sbin/pfctl", "-si"])).splitlines()
        rules = output(privileged(["/sbin/pfctl", "-vvs", "rules"])).splitlines()
        return {"enabled": any(line.startswith("Status: Enabled") for line in status), "status": status, "rules": rules}

    def fresh_user(self):
        """Whether nothing has run here before this run: no other run of these probes, and no app with a WebKit view."""
        stamp = os.path.join(self.state, "used." + self.half)
        webkit = os.path.expanduser("~/Library/WebKit")
        if os.path.isdir(webkit):           # a new account that has it too would be no fault of the run's: a person must judge
            self.sum_up("fresh_user is false", "%s holds %s" % (webkit, " ".join(sorted(os.listdir(webkit))) or "nothing"))
        used = os.path.exists(stamp) or os.path.isdir(webkit)
        with open(stamp, "w") as mark:
            mark.write("used\n")
        return not used

    def begin_guest(self):
        self.lane = {"fresh_user": self.fresh_user(), "pf_before": self.pf()}

    def guest(self):
        def work():
            mip = "/usr/share/mip"
            bundles = os.path.join(mip, "Bundles")
            fields = dict(self.lane, pf_after=self.pf(), mip={
                "installed": os.path.isdir(mip), "disabled": os.path.exists(os.path.join(mip, "disabled")),
                "plugins": sorted(os.listdir(bundles)) if os.path.isdir(bundles) else []})
            if self.half == "session":
                wanted = os.environ.get("NODE_PROBES_KEYCHAIN")
                default = output(["/usr/bin/security", "default-keychain"]).strip().strip('"')
                fields["keychain"] = wanted if wanted and os.path.realpath(wanted) == os.path.realpath(default) else None
                app = App(self, "hello")
                app.reports(30)
                fields["webkit"] = json.loads((app.notes("webkit") or (0, "{}"))[1])
            return [fields]
        self.try_it("guest", [self.half], 60, work)

    def jitter(self):
        def work():
            zero = math.floor(now())
            tick = Tick(self)
            time.sleep(12.5)
            fires = rebased(tick.fires(), zero)
            if not fires:
                raise Missing("not a timeout: it never fired")
            first, last = fires[0] + 1000, fires[-1] - 1000
            return [{"zero": int(zero), "from": first, "to": last, "fires": fires}]
        self.try_it("jitter", [self.half], 20, work)

    # ---- the tests that may crash

    def first(self, case):
        if case == "closed_fds":
            def work():
                runs, late, crashed = [], [], []
                script = ("const {spawnSync} = require('child_process'); console.log('out'); console.error('err');"
                          "require('fs').readFile(process.execPath, (e) => { if (e) throw e;"
                          "const r = spawnSync('/bin/echo', ['child']); if (String(r.stdout) !== 'child\\n') process.exitCode = 3;"
                          "new (require('worker_threads').Worker)('', {eval: true}); })")
                for closed in ([0], [1], [2], [0, 1, 2]):
                    for what in ("run-as-Node", "app"):
                        if what == "app":
                            child = App(self, "hello", closed=closed)
                        else:
                            child = self.as_node(["-e", script], closed=closed)
                        words = "the %s with %s closed" % (what, closed)
                        try:                # every one is tried, whatever became of those before
                            child.finish(20, grace=5)
                        except Crashed as crash:
                            crashed.append("%s: %s" % (words, crash))
                        except Missing as why:
                            late.append("%s: %s" % (words, why))
                        else:
                            runs.append(dict(child.ended(), closed=closed, program=what))
                        child.stop()
                        if child.process.returncode:
                            child.complain()
                if crashed:
                    raise Crashed("; ".join(crashed + late), runs=runs)
                if late:
                    raise Missing("; ".join(late))
                return [{"runs": runs}]
            limit = 230
        elif case == "exit_under_load":
            def work():
                runs = []
                for _ in range(20):
                    app = App(self, "exit_under_load", windowless="1")
                    try:
                        app.finish(15)
                    except Missing as why:
                        why.args = ("run %d of 20: %s; those before: %s" % (len(runs) + 1, why, json.dumps(runs)),)
                        raise
                    if app.process.returncode != 24:
                        app.complain()
                    runs.append(app.ended())
                return [{"runs": runs}]
            limit = 310
        else:
            def work():
                blob, made, refusal = self.snapshot(case)
                app = App(self, "hello", windowless="1", snapshot=blob)
                try:
                    app.finish(20)
                finally:
                    app.complain()
                if refusal and refusal not in app.read("err") and not app.used_snapshot() and app.ended()["exit"] == 0:
                    raise Missing("not a timeout: the host did not say that it refused the snapshot because it is '%s'" % refusal)
                # it may have ended before it could say, which its status shows
                return [{"runs": [dict(app.ended(), snapshot_used=app.used_snapshot() or False)], "made": made}]
            limit = 150
        self.try_it("first", [case], limit, work)

    def node(self, *arguments):
        child = Child(self, "node", [os.path.join(self.prefix, "bin", "node")] + list(arguments))
        child.finish(60)
        if child.process.returncode:
            child.complain()
            raise Missing("not a timeout: node24's own node failed")

    def good_snapshot(self):
        """A snapshot that this node24 made and has started from, with its record beside it."""
        blob = os.path.join(self.scratch, "good.blob")
        if not os.path.exists(blob + ".record"):
            self.node("--snapshot-blob", blob, "--build-snapshot", os.path.join(HERE, "make-snapshot.js"))
            self.node("--snapshot-blob", blob, "-e", MARKED)
            self.record(blob, self.release())
        return blob

    def release(self):
        with open(os.path.join(self.prefix, "share", "node", "embedding.json")) as facts:
            return json.load(facts)["release"]

    def record(self, blob, release):
        said = output(["/bin/sh", os.path.join(HERE, "record-snapshot.sh"), blob, release]).strip()
        if said or not os.path.exists(blob + ".record"):
            raise Missing("not a timeout: no record of the snapshot: %s" % said)

    def snapshot(self, case):
        """(a snapshot, how it was made, why the host must refuse it or None). The host refuses a bad one itself: Node, which may
        end the process on one, is never given it."""
        if case == "snapshot_good":
            return self.good_snapshot(), "by this node24, which has started from it", None
        if case == "snapshot_older_build":
            # Measured 2026-12-25: the snapshots of 24.24.0-mavericks.11 and .15 begin alike, so Node can not tell them apart
            path = os.path.join(self.state, "other.blob")      # guest-node.sh before-login made and recorded it
            if not os.path.exists(path + ".record"):
                raise Missing("not a timeout: the baseline's node24 made no snapshot before the login")
            return path, "by the baseline's node24, an older build of the same Node", "of another release of node24"
        path = os.path.join(self.scratch, case + ".blob")
        with open(self.good_snapshot(), "rb") as good:
            blob = good.read()
        with open(path, "wb") as bad:
            bad.write(blob)
        if case == "snapshot_garbage":      # recorded while it was good, and damaged afterwards
            self.record(path, self.release())
            with open(path, "r+b") as bad:
                bad.seek(4)
                bad.write(os.urandom(len(blob) - 4))
            return path, "a good one, all but its first 4 bytes overwritten once it was recorded", "SHA-256 is not the recorded one"
        self.record(path, self.release() + "9")
        return path, "a good one, recorded for another release", "of another release of node24"

    def beside_first(self):
        """What run A must also have seen, for which verify.py has no case: plain lines, and in the summary."""
        def ended(app):
            stopped = app.notes("stopped")
            return "it ended with status %s, %s ms after Stop" % (
                app.ended()["exit"], "?" if not stopped else "%d" % (app.gone - stopped[0]))
        self.beside("Stop, then End, with a busy worker", lambda: App(self, "live_worker", windowless="1"), ended)

    def beside(self, what, start, answer):
        """ANSWER of the app that START gives, in the summary; or that it crashed or hung."""
        if self.left() < 60:
            return self.sum_up(what, "not tried: no time")
        self.deadline, self.doing = time.time() + 60, what
        try:
            app = start()
            try:
                app.finish(20)
                self.sum_up(what, answer(app))
            finally:
                app.complain()
        except Crashed as crash:
            self.sum_up(what, "IT CRASHED: %s" % worded(crash))
        except Exception as why:
            self.sum_up(what, "no answer: %s" % worded(why))
        finally:
            self.tidy()

    # ---- N1 to N2

    def program(self):
        return digest(self.launcher(), os.path.join(self.runtime, "probe.dylib"))

    def n1(self, case):
        run, _, kind = case.partition(":")
        if case == "idle":
            def work():
                app = App(self, "idle")
                return [dict(app.reports(65)[0], zero=int(app.zero))]
            return self.try_it("n1", [case], 125, work)

        def work():
            app = App(self, "n1", kind=kind, **({"planted": "1"} if run == "planted" else {}))
            return [dict(app.reports(45)[0], zero=int(app.zero), program=self.program())]
        self.repeat("n1", [case], 105, work)

    def n1b(self):
        def work():
            zero = math.floor(now())
            tick = Tick(self)
            try:
                app = App(self, "n1b", zero=zero)
                idle, busy = app.reports(110)
                busy["control"] = control_of(tick.fires(), zero, busy["from"])
            finally:
                tick.stop()
            return [dict(one, zero=int(zero)) for one in (idle, busy)]
        self.repeat("n1b", ["idle", "busy"], 170, work)

    def n2(self, case):
        state, _, held = case.partition(":")

        def work():
            zero = math.floor(now())
            tick, cover = Tick(self), None
            try:
                app = App(self, "n2", zero=zero, state=state, **({"held": "1"} if held == "held" else {}))
                if state in ("covered", "background"):
                    if not app.until(["ready"], 20):
                        app.complain()
                        app.check()
                        raise Missing("it was not ready within 20 s")
                    time.sleep(1.5)
                    cover = App(self, "cover", app="Node Cover", without_node="1",
                                **({"beside": "1"} if state == "background" else {}))
                    covering = cover.until(["covering"], 20)
                    if not covering:
                        cover.complain()
                        raise Missing("not a timeout: Node Cover did not cover it within 20 s")
                    say("n2 %s: Node Cover: %s" % (case, covering[1]))
                report = app.reports(180)[0]
                if cover and not cover.alive():
                    cover.complain()
                    raise Missing("not a timeout: Node Cover ended before the case did")
                report["seen"] = [seen_of(one, cover and cover.process.pid) for one in report.pop("looks")]
                return [dict(report, zero=int(zero), control=control_of(tick.fires(), zero))]
            finally:
                tick.stop()
                if cover:
                    cover.stop()
        self.repeat("n2", [case], 265, work)

    # ---- N3 and N4

    def n3(self, case):
        sent = {"int": signal.SIGINT, "hup": signal.SIGHUP, "term_twice": signal.SIGTERM}

        def work():
            crashes, before = self.crashes, webkit_children()
            app = App(self, "n3", ending=case)
            children, held = set(), False
            asked = app.until(["requested", "ready"], 45)
            children |= webkit_children() - before
            if not asked:
                app.complain()
                try:
                    app.finish(0, grace=20)
                except Crashed as crash:
                    crash.more = {"pids": sorted([app.pid] + list(children)), "crash_reports": crashes.look()}
                    raise
                except Missing:
                    raise Missing("it never got as far as the ending")
                raise Crashed("it ended before it was asked to: %s" % json.dumps(app.ended()))
            requested = asked[0]
            if case == "logout":
                requested = now()
                said = evidence([os.path.join(HERE, "bin", "logout"), str(app.pid)]).strip()
                if said:
                    say("logout: %s" % said)
            elif case in sent:
                requested = now()
                os.kill(app.pid, sent[case])
                if case == "term_twice":
                    held = app.until(["held"], 15) is not None and app.alive()
                    time.sleep(0.3)
                    held = held and app.alive() and not app.notes("released")
                    requested = now()
                    if app.alive():
                        os.kill(app.pid, sent[case])
            gone = app.wait(31)
            waited = (app.gone if gone else now()) - requested
            children |= webkit_children() - before
            if not gone:
                say("n3 %s: hung; its threads:" % case)
                say(evidence(["/usr/bin/sample", str(app.pid), "1", "-file", "/dev/stdout"], 30)[:12000])
                try:                        # a crash that is still held looks the same to a parent
                    app.finish(0, grace=20)
                except Missing as why:
                    say("n3 %s: %s" % (case, worded(why)))
            app.stop()
            notes = app.notes()
            fields = {"gone_ms": int(waited) if gone else None, "waited_ms": int(waited),
                      "will_quit": len([1 for note in notes if note[1] == "will_quit"]),
                      "quit": len([1 for note in notes if note[1] == "quit"]), "pids": sorted([app.pid] + list(children)),
                      "load": json.loads((app.notes("load") or (0, "{}"))[1])}
            if gone:
                fields.update(app.ended())
                usual = fields["signal"] in (None, signal.SIGTERM)
                fields["crash_reports"] = crashes.look(1 if usual else 20)
            else:
                fields["crash_reports"] = crashes.look(1)
            if case == "term_twice":
                fields["held"] = held
            if case == "logout" and app.notes("answer"):
                fields["logout_answer"] = app.notes("answer")[1]
            say("n3 %s: %s" % (case, "; ".join("%s %s" % note[1:] for note in notes)[:600]))
            if app.notes("failed"):
                app.complain()
            return [fields]
        self.try_it("n3", [case], 190, work)

    def n4(self, cases):
        """CASES at the same time. WebKit's processes are those of the one that opens pages."""
        def work():
            crashes, before, children = self.crashes, webkit_children(), set()

            def watch():
                try:
                    children.update(webkit_children() - before)
                except Missing as why:
                    say("n4: %s" % worded(why))
                tell()

            def tell():
                """What the apps have noted since the last time, at once: a job that is killed keeps the marks it had."""
                for case, app in apps:
                    notes = app.notes()
                    for at, name, value in notes[told[case]:]:
                        if name in N4_RECORDED:
                            say("n4 %s: %d %s %s" % (case, at - app.zero, name, value))
                    told[case] = len(notes)
            told = dict((case, 0) for case in cases)
            options = {"with_node": {}, "without_node": {"without_node": "1"}, "work_only": {"work_only": "1"}}
            apps = [(case, App(self, "n4", **options[case])) for case in cases]
            end, found = time.time() + N4_LONGEST, []
            pids = lambda case, app: sorted([app.pid] + (list(children) if case != "work_only" else []))
            for case, app in apps:
                try:                        # what becomes of one does not cost the other its report
                    report = app.reports(max(5, end - time.time()), watch, grace=20)[0]
                    if case != "work_only" and not self.windowless and report["pages_loaded"] < 0.9 * report["pages_opened"]:
                        raise Missing("not a timeout: only %(pages_loaded)s of the %(pages_opened)s pages opened were loaded" % report)
                    fields = dict(report, zero=int(app.zero), pids=pids(case, app), rss=sampled(report))
                    found.append(fields)
                except Crashed as crash:
                    crash.more = {"pids": pids(case, app), "crash_reports": crashes.look()}
                    found.append(crash)
                except Missing as why:
                    found.append(why)
                finally:
                    tell()
            late = crashes.look(3)
            return [one if isinstance(one, Missing) else dict(one, crash_reports=late) for one in found]
        self.try_it("n4", cases, N4_LONGEST + N4_MORE, work)

    # ---- N5, last

    def n5(self, case):
        crashes = self.crashes
        share = self.left() / (len(N5_CASES) - N5_CASES.index(case)) - N5_MORE
        most = int(max(N5_LEAST, min(N5_WAIT, share)))
        if case != "app":
            def work():
                if case == "addon":
                    addon = os.path.join(self.runtime, "addon.node")
                    child = self.as_node(["-e", "require(%s).crash()" % json.dumps(addon)], name="the addon's crash")
                else:
                    child = Child(self, "the crash without libnode", [os.path.join(HERE, "bin", "crasher")])
                gone = child.wait(most)
                for line in re.findall(r"^before the crash: .*$", child.read(), re.M):
                    say("n5 %s: %s" % (case, line))
                at = re.search(r"^crash ([0-9.]+)$", child.read(), re.M)
                if not at:
                    child.stop()
                    child.complain()
                    raise Missing("not a timeout: it never came to the crash")
                at = float(at.group(1))
                waited = (child.gone if gone else now()) - at
                fields = {"waited_ms": int(waited), "held_ms": int(waited) if gone else None}
                crashes.look(5)
                if gone:
                    fields["signal"] = child.ended()["signal"]
                else:                       # still held, so the kernel has not said yet: ReportCrash may have
                    if crashes.signals.get(child.pid):
                        fields["signal"] = crashes.signals[child.pid]
                    else:
                        self.held.append(child.pid)
                    child.stop()
                return [fields]
        else:
            def work():
                app, directory = os.path.join(self.apps, "Node Probe.app"), self.fresh("app")
                notes = os.path.join(directory, "notes")

                def arguments(name):
                    return ["/usr/bin/open", app, "--args", "--zero", "0", "--case", name, "--report",
                            os.path.join(directory, "report." + name), "--notes", notes + "." + name, "--file", self.file]
                said = evidence(arguments("crash")).strip()
                if said:
                    say("n5 app: open: %s" % said)
                end = time.time() + 30
                while time.time() < end and not read_notes(notes + ".crash", "requested"):
                    time.sleep(0.02)
                crash, pid = read_notes(notes + ".crash", "requested"), read_notes(notes + ".crash", "pid")
                if not crash or not pid:
                    raise Missing("not a timeout: `open` did not start the app that crashes")
                at, pid = crash[0], int(pid[1])
                # spec: EHApp.m app.relaunch -- its wait, as it is there
                waiting = Child(self, "relaunch", ["/bin/sh", "-c", "while kill -0 %d 2>/dev/null; do sleep 0.2; done" % pid])
                opened, opener = None, None
                while now() - at < most * 1000 and (opened is None or waiting.alive()):
                    fresh = read_notes(notes + ".hello", "pid")
                    if opened is None and fresh and int(fresh[1]) != pid:
                        opened = fresh[0]
                    if opened is None and (opener is None or not opener.alive()):
                        opener = Child(self, "open", arguments("hello"))
                    waiting.alive()
                    time.sleep(0.25)
                waited = now() - at
                self.ran[pid] = "the app's crash, for n5 app"
                crashes.look(30, pid)
                fields = {"waited_ms": int(waited), "open_ms": None if opened is None else int(opened - at),
                          "relaunch_ms": None if waiting.gone is None else int(waiting.gone - at)}
                if crashes.signals.get(pid):
                    fields["signal"] = crashes.signals[pid]
                else:
                    self.held.append(pid)
                waiting.stop()
                return [fields]
        self.try_it("n5", [case], most + N5_MORE, work)

    # ---- N6 to N8

    def n6(self, case):
        who, _, handler = case.partition(":")

        def work():
            return App(self, "n6", who=who, **({"atfork": "1"} if handler == "on" else {})).reports(40)
        self.try_it("n6", [case], 100, work)

    def sandbox_log(self, since):
        command = ["/usr/bin/syslog", "-k", "Sender", "sandboxd", "-k", "Time", "ge", "-%ds" % (time.time() - since + 5)]
        return output(privileged(command))

    def n7(self, case):
        def work():
            since, pids = time.time(), []
            sandbox = [] if case == "nobody" else ["/usr/bin/sandbox-exec", "-p", PROFILE]
            # env sets the variable after sandbox-exec, whose own images would be listed otherwise
            child = self.as_node(["-p", json.dumps(SAYS)], before=sandbox + ["/usr/bin/env", "DYLD_PRINT_LIBRARIES=1"])
            child.finish(30)
            pids.append(child.pid)
            images = images_of(child.read("err"))
            if child.process.returncode:
                child.complain()
            fields = {"console_owner": output(["/usr/bin/stat", "-f", "%Su", "/dev/console"]).strip(),
                      "exit": child.ended()["exit"], "stdout": child.read(), "images": images}
            if case == "session":
                app = output(["/bin/ps", "-axo", "pid=,comm="])
                finder = [int(line.split()[0]) for line in app.splitlines() if line.endswith("/MacOS/Finder")]
                child = self.as_node(["-e", "setTimeout(() => {}, 4000)"], before=sandbox)
                pids.append(child.pid)
                time.sleep(2)
                listing = output(["/usr/bin/lsappinfo", "list"])
                fields["listed"] = not child.alive() or lists(listing, child.pid)
                child.check()
                if not child.alive():
                    raise Missing("not a timeout: the process that lsappinfo was to list had ended")
                fields["control_listed"] = bool(finder) and lists(listing, finder[0])
                child.finish(20)
                asked = Child(self, "ask", sandbox + [os.path.join(HERE, "bin", "ask")] +
                              (["lookup", DENIED[1]] if self.windowless else ["draw"]))
                asked.wait(20)
                asked.stop()
                time.sleep(3)               # sandboxd writes after the fact
                log = self.sandbox_log(since)
                fields["denials"] = [one for pid in pids for one in denials_of(log, pid)][:20]
                fields["control_denials"] = denials_of(log, asked.pid)[:20]
            starts, plain = [], []
            node = os.path.join(self.prefix, "bin", "node")
            for _ in range(20):             # in turn, so that a slow minute is slow for both
                for times, one in ((starts, self.as_node(["-e", "0"])), (plain, None)):
                    one = one or Child(self, "node", [node, "-e", "0"])
                    one.finish(20, step=0.001)
                    if one.process.returncode:
                        one.complain()
                        raise Missing("not a timeout: a start failed: %s" % json.dumps(one.ended()))
                    times.append(int(one.gone - one.began))
            return [dict(fields, starts_ms=starts, node_starts_ms=plain)]
        self.try_it("n7", [case], 200, work)

    def n7b(self):
        def work():
            directory = self.fresh("open")

            def started(name):
                notes = os.path.join(directory, name)
                said = evidence(["/usr/bin/open", os.path.join(self.apps, "Node Probe.app"), "--args", "--zero", "0", "--case",
                                 "hello", "--report", notes + ".report", "--notes", notes, "--file", self.file]).strip()
                if said:                    # one that hangs has not started the app, which the notes show
                    say("n7b %s: open: %s" % (name, said))
                end = time.time() + OPENED
                while time.time() < end and not read_notes(notes, "exiting"):
                    time.sleep(0.05)
                time.sleep(2)               # LaunchServices hears of its end
                pid = read_notes(notes, "pid")
                if pid and not read_notes(notes, "exiting"):
                    pid = int(pid[1])
                    self.ran[pid] = "the app by open, for n7b"
                    self.crashes.look(5, pid)
                    if pid in self.crashes.signals or in_crash(pid):
                        raise Crashed("the app that open started: signal %s" % self.crashes.signals.get(pid, "unknown"))
                    try:
                        os.kill(pid, signal.SIGKILL)
                    except OSError:
                        pass
                return pid is not None
            control = started("control")
            daemon = self.as_node(["-e", "setInterval(() => {}, 1000)"], name="the daemon")
            time.sleep(2)
            daemon.check()                  # one that crashed may still be there
            before = daemon.alive()
            got = started("beside")
            daemon.check()
            after = daemon.alive()
            daemon.stop()
            return [{"control_started": control, "started": got, "daemon_alive": before and after}]
        self.try_it("n7b", ["open"], 140, work)

    def n8(self):
        """Both makers' items, made and read before the runtime's bytes change, and read once more after."""
        answers = {"addon": {}, "safestorage": {}}
        quiet, said = {"addon": [], "safestorage": []}, []
        stamp = "%d" % os.getpid()

        def service(maker, owner):
            return "dev.mavergreen.recaulk.node-probes.%s.%s.%s" % (stamp, maker, owner)

        def keys(maker, app, act, owner, limit=25, grace=None):
            by = "addon" if maker == "addon" else "native"
            got = App(self, "keys", app="Node Keys " + app, by=by, act=act, service=service(maker, owner)).reports(limit, grace=grace)[0]
            quiet[maker].append(got["quiet"])
            said.append("%s: %s %ss %s's: %s" % (maker, app, act, owner, got["answer"]))
            say("n8 " + said[-1])
            if act == "make" and got["answer"] != "made":
                raise Missing("not a timeout: %s could not make its item: %s" % (app, got["answer"]))
            return got["answer"]

        def work():
            library = os.path.join(self.runtime, "probe.dylib")
            before = digest(library)
            # what a copied app is: all of A's bundle, under another name
            copied = os.path.join(self.apps, "Node Keys A copied.app")
            if not os.path.isdir(copied):           # an earlier run of this case made it
                shutil.copytree(os.path.join(self.apps, "Node Keys A.app"), copied)
            for app in ("A", "B", "C", "E", "F", "G", "G updated", "H", "A copied"):
                for how in (["-d", "-r-", "-vvv"], ["-v"]):
                    said_of = evidence(["/usr/bin/codesign"] + how + [self.launcher("Node Keys " + app)])
                    say("n8 codesign %s, Keys %s:\n%s" % (" ".join(how), app, said_of or "accepted"))
            for maker in answers:
                for owner in "AB":
                    keys(maker, owner, "make", owner)
                answers[maker].update(a_reads_own=keys(maker, "A", "read", "A"), b_reads_a=keys(maker, "B", "read", "A"),
                                      b_reads_own=keys(maker, "B", "read", "B"))
            # A new file under the old name, as an update leaves it: the padding of its last page differs
            with open(library, "rb") as old, open(library + ".new", "wb") as new:
                new.write(old.read() + b"\0another build")
            os.rename(library + ".new", library)
            for maker in answers:
                script = ("const k = require(%s), q = k.quiet(); console.log(JSON.stringify({quiet: q, answer: k.read(%s)}))" % (
                    json.dumps(os.path.join(self.runtime, "keychain-addon.node")), json.dumps(service(maker, "A"))))
                node = self.as_node(["-e", script], app="Node Keys A")
                node.finish(20)
                if node.process.returncode:
                    node.complain()
                    raise Missing("not a timeout: run-as-Node ended with %s" % json.dumps(node.ended()))
                told = json.loads(node.read())
                quiet[maker].append(told["quiet"])
                answers[maker].update(
                    a_reads_after_change=keys(maker, "A", "read", "A"), node_mode_reads_a=told["answer"], runtime_before=before,
                    runtime_after=digest(library), interaction_off=all(quiet[maker]))
            # None of these is judged, so none may cost the others their answers. Run 51905742901 signed A and B without their
            # Info.plist, as E is, and neither could read its own item
            recorded, lost = len(said), []
            for maker in answers:
                for name, app, owner in (
                        ("copied_launcher_reads_a", "C", "A"), ("copied_bundle_reads_a", "A copied", "A"),
                        ("unbound_reads_own", "E", "E"), ("update_reads_a", "F", "A"), ("named_reads_own", "G", "G"),
                        ("named_update_reads", "G updated", "G"), ("named_claimant_reads", "H", "G"), ("named_a_reads", "A", "G")):
                    try:
                        if app == owner:
                            keys(maker, app, "make", app, **RECORDED)
                        answer = keys(maker, app, "read", owner, **RECORDED)
                        answers[maker][name] = answer + ("" if quiet[maker][-1] else ", with Keychain interaction on")
                    except Exception as why:
                        answers[maker][name] = "%s: %s" % ("crashed" if isinstance(why, Crashed) else "no answer", worded(why))
                        said.append("%s: %s: %s" % (maker, app, answers[maker][name]))
                        lost.append("%s %s: %s" % (maker, name, answers[maker][name]))
            self.sum_up("n8", "E's signature does not bind its Info.plist, all the others' do. F is an update of A. G, its update and H "
                        "have a requirement that names G's identifier only. %s" % "; ".join(said[recorded:]))
            if lost:
                self.sum_up("NO ANSWER in n8", "; ".join(lost))
            return [answers["addon"], answers["safestorage"]]
        self.try_it("n8", ["addon", "safestorage"], 240, work)

    # ---- the halves

    def plan(self):
        """[(the names it answers to, what to run)...], in order."""
        def each(probe, cases, run):
            return [((probe, "%s:%s" % (probe, case)), lambda case=case: run(case)) for case in cases]
        if self.half == "nobody":
            return ([(("jitter",), self.jitter)] + each("n7", ["nobody"], self.n7) + [(("guest",), self.guest)])
        kinds = ["panel", "menu", "resize", "sheet"]
        return (each("first", ["closed_fds", "snapshot_good", "snapshot_garbage", "snapshot_other_release", "snapshot_older_build",
                               "exit_under_load"], self.first) +
                [(("first", "first:beside"), self.beside_first), (("jitter",), self.jitter)] +
                each("n1", [run + ":" + kind for run in ("planted", "real") for kind in kinds] + ["idle"], self.n1) +
                [(("n1b",), self.n1b)] + each("n7", ["session"], self.n7) + [(("n8",), self.n8)] +
                [(("n4", "n4:with_node"), lambda: self.n4(["with_node"]))] + each("n2", ["covered:held", "hidden:held"], self.n2) +
                each("n3", ["quit", "logout", "exit_menu", "exit_modal", "exit_will_quit", "exit_webkit_delegate", "term_twice",
                            "int", "hup", "fatal"], self.n3) +
                each("n6", [who + ":" + handler for handler in ("off", "on") for who in ("main", "worker", "spawnSync")], self.n6) +
                [(("n7b",), self.n7b)] +
                [(("n4", "n4:without_node", "n4:work_only"), lambda: self.n4(["without_node", "work_only"]))] +
                each("n2", ["covered:free", "hidden:free", "background:free"], self.n2) + [(("guest",), self.guest)] +
                # what crashes on purpose, so that nothing runs beside a held process
                each("n5", N5_CASES, self.n5))

    def run(self, wanted):
        plan = self.plan()
        unknown = [name for name in wanted if not [1 for names, _ in plan if name in names]]
        if unknown:
            say("no such probe in this half: %s" % " ".join(unknown))
        if not wanted or "guest" in wanted:
            try:
                self.begin_guest()
            except Exception as error:
                self.lane = {}              # its report then lacks the fields, which is INCOMPLETE
                say("guest: %s: %s" % (type(error).__name__, worded(error)))
        for names, work in plan:
            if not wanted or [name for name in names if name in wanted]:
                if not self.disposable and (names[0][0] if isinstance(names[0], tuple) else names[0]).partition(":")[0] not in HARMLESS:
                    say("%s: only in a disposable guest" % names[-1])
                    continue
                try:
                    work()
                except Exception as error:  # what comes before a probe's own report can fail too
                    say("%s: %s: %s" % (names[-1], type(error).__name__, worded(error)))


    def sums(self):
        """The last lines of a half: what no verdict of verify.py shows, all in one place."""
        while self.held and self.left() > 0:        # ReportCrash took over 5 minutes in M16
            pid = self.held.pop(0)
            self.crashes.look(min(300, self.left()), pid)
        self.crashes.look()
        try:
            self.system_log()
        except Exception as error:
            say("no system log: %s: %s" % (type(error).__name__, worded(error)))
        say("SUMMARY of the %s half, for a person: verify.py judges none of this" % ("before-login" if self.half == "nobody" else self.half))
        for what, words in self.summary if self.half == "session" else [one for one in self.summary if one[0].startswith("fresh")]:
            say("SUMMARY %s: %s" % (what, words))
        say("SUMMARY starts over %d s: %d of %d%s" % (SLOW_START_MS // 1000, len(self.slow), self.starts, "".join(
            "; " + words for _, words in self.slow[:20])))
        for crash in self.crashes.found:
            say("SUMMARY crash report: %s [%d], signal %s: %s" % (
                crash["name"], crash["pid"], self.crashes.signals[crash["pid"]], self.ran.get(crash["pid"], "nothing the driver started")))
        if not self.crashes.found:
            say("SUMMARY crash reports: none")


def main(arguments):
    if len(arguments) < 2 or arguments[0] not in ("before-login", "session"):
        print(__doc__)
        return 2
    marker = os.environ.get("GUEST_MARKER", GUEST)
    if not os.access(marker, os.X_OK) or os.environ.get("RECAULK_ELECTRON_PROBES") != "true":
        say("not a disposable guest that was asked for this, so nothing ran")
        return 0
    if not os.path.isdir(arguments[1]):
        os.makedirs(arguments[1])
    probes = Probes("nobody" if arguments[0] == "before-login" else arguments[0], arguments[1])
    awake = None
    try:
        if not probes.windowless and probes.half == "session":
            awake = subprocess.Popen(["/usr/bin/caffeinate", "-dis"])     # a display asleep covers every window
        began = time.time()
        try:
            probes.run(arguments[2:])
        finally:
            probes.sums()
        say("the %s half took %d s, with %d left of its budget" % (arguments[0], time.time() - began, probes.left()))
    finally:
        if awake:
            awake.terminate()
        probes.close()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
