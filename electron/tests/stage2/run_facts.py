#!/usr/bin/python
# platform: macOS-only -- the disposable 10.9.5 CI guest, in the fresh user's Aqua session, with Python 2.7. The programs open windows,
#           take the keyboard, move the pointer and store things: never run them on a machine someone is using. The tests run
#           this with a stand-in for them
# spec: electron/tests/stage2/rows.py RUNS -- runs each in a process of its own and prints what it saw
"""usage: run_facts.py [RUN...]

Prints the gaps allowed, "STAGE2-GAPS <json>|", and for each run "STAGE2-PROBE RUN N/M <json>|", in pieces a job's log keeps. A run that crashes, hangs or could not start is
reported so, with what it had seen. None starts unless all it may take fits in what is left. New crash reports follow the run they
appeared in. It judges nothing (verify.py does), and always exits 0.

Environment: RECAULK_ELECTRON_PROBES must be true and GUEST_MARKER (default /usr/local/sbin/guest-macosx-shutdown) an executable that
only a mavericks-vm guest has, or nothing runs. The tests replace FACTS_APPS, where facts-a.app and facts-b.app are (beside
this file), FACTS_BUDGET, the seconds for all of it, FACTS_LIMITS, each run's, FACTS_CRASHES, where crash reports go, split at ":",
FACTS_NODE, the Node for the TLS server, FACTS_SERVER and FACTS_TMP.
"""
from __future__ import print_function

import json
import os
import pwd
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, HERE)
import rows  # noqa: E402

LANE = 1800      # spec: electron/tests/probes/guest-run.sh -- the seconds after which it ends all of this
BEFORE = 45      # seconds the certificate and the two servers may take
OVERRUN = 3      # seconds past its limit at which a run that did not end itself is killed
CRASH_WAIT = 5   # for the crash report of a run that a signal ended
GONE_WAIT = 5    # for a run's web processes to go, which the next may count
SLACK = 2        # for the looks in between
AFTER = CRASH_WAIT + GONE_WAIT + SLACK


def say(text):
    print("stage2: %s" % rows.verify.ascii_only(text))
    sys.stdout.flush()


def whole(runs):
    """The seconds RUNS take when each takes all it may."""
    return BEFORE + sum(limit + OVERRUN + AFTER for _, _, limit in runs)


def start(command, **how):
    return subprocess.Popen(command, preexec_fn=os.setsid, close_fds=True, **how)


def stop(child):
    if child is None:
        return
    try:
        os.killpg(child.pid, signal.SIGKILL)
    except OSError:
        pass
    end = time.time() + 2  # platform: ReportCrash may hold a crashed process past even this, so it is not waited for
    while child.poll() is None and time.time() < end:
        time.sleep(0.02)


def output(command, seconds=5):
    """What COMMAND prints, or "" when it fails to start or to end within SECONDS."""
    try:
        with open(os.devnull, "w") as null:
            child = start(command, stdout=subprocess.PIPE, stderr=null)
    except OSError:
        return ""
    late = []

    def give_up():
        late.append(1)
        stop(child)
    timer = threading.Timer(seconds, give_up)
    timer.start()
    said = child.communicate()[0]
    timer.cancel()
    return "" if late else said.decode("utf-8", "replace")


def web_contents():
    return output(["/bin/ps", "axo", "comm"]).count("com.apple.WebKit.WebContent")


def held_by_report_crash(pid):
    """Whether PID has crashed and ReportCrash still holds it: it is exiting, for as long as that works."""
    if "E" not in output(["/bin/ps", "-o", "state=", "-p", "%d" % pid]):
        return False
    return any(os.path.basename(line.strip()) == "ReportCrash" for line in output(["/bin/ps", "axo", "comm"]).splitlines())


class Crashes(object):
    """The crash reports that come after this was made, each told once."""

    def __init__(self, directories):
        self.directories = directories
        self.known = self.files()

    def files(self):
        found = set()
        for directory in self.directories:
            try:
                found.update(os.path.join(directory, name) for name in os.listdir(directory) if name.endswith(".crash"))
            except OSError:
                pass
        return found

    def look(self, name):
        """[(process, pid, signal)] of those that are new and whole, which are told as NAME's."""
        found = []
        for path in sorted(self.files() - self.known):
            try:
                with open(path, "rb") as report:
                    text = report.read().decode("utf-8", "replace")
            except EnvironmentError:
                continue
            process = re.search(r"^Process:\s+(.*?) \[(\d+)\]", text, re.M)
            kind = re.search(r"^Exception Type:.*\((SIG[A-Z]+)\)", text, re.M)
            if not process or not kind:
                continue  # still being written
            self.known.add(path)
            found.append((process.group(1), int(process.group(2)), kind.group(1)))
            say("%s: crash report %s" % (name, os.path.basename(path)))
            for line in text.splitlines()[:60]:
                say("%s: | %s" % (name, line[:200]))
        return found


def read_report(path):
    """What a program wrote, complete or not: a report without its run's name."""
    report = {"checks": {}, "status": None, "reason": None, "webkit": None, "user": None}
    try:
        with open(path, "rb") as opened:
            lines = opened.read().decode("utf-8", "replace").splitlines()
    except IOError:
        return report
    for text in lines:
        try:
            line = json.loads(text)
        except ValueError:
            continue  # cut short by its end
        if not isinstance(line, dict):
            continue
        if "check" in line:
            report["checks"][line["check"]] = line.get("value")
        elif "status" in line:
            if report["status"] is None:  # one that ran out of time may write a second
                report["status"], report["reason"] = line["status"], line.get("reason")
        else:
            report.update((name, line[name]) for name in ("webkit", "user") if name in line)
    return report


def run_one(name, app, limit, state, origins, crashes):
    out, errors = os.path.join(state, "report"), os.path.join(state, "stderr")
    for old in (out, errors):
        if os.path.exists(old):
            os.unlink(old)
    binary = os.path.join(os.environ.get("FACTS_APPS", HERE), "facts-%s.app" % app, "Contents", "MacOS", "facts")
    command = [binary, "--run", name, "--seconds", str(limit), "--out", out, "--state", state, "--helper",
               os.path.join(os.environ.get("FACTS_APPS", HERE), "poster")]
    for origin in sorted(origins):
        if origins[origin]:
            command += ["--" + origin, origins[origin]]
    others = web_contents()
    began, why, child = time.time(), None, None
    fell = []  # the web processes of this run that crashed

    def crashed():
        """What its own crash report says, once it is there."""
        for process, pid, kind in crashes.look(name):
            if child is not None and pid == child.pid:
                return "crashed: %s, by its crash report" % kind
            if process.startswith("com.apple.WebKit"):
                fell.append(process)
        return None
    try:
        with open(errors, "w") as err:
            child = start(command, stdout=err, stderr=err)
            look = began + 1
            while child.poll() is None and why is None and time.time() - began < limit + OVERRUN:
                time.sleep(0.05)
                if time.time() >= look:
                    look = time.time() + 1
                    why = crashed()
            if why is None and child.poll() is None:
                why = "crashed: ReportCrash holds it" if held_by_report_crash(child.pid) else "timeout: it passed its limit of %d s" % limit
            elif why is None and child.returncode < 0:
                why = "crashed: signal %d" % -child.returncode
            elif why is None and child.returncode:
                why = "exit %d" % child.returncode
    except OSError as error:
        why = "could not start: %s" % error
    finally:
        stop(child)
    if why and why.startswith("crashed: signal"):
        end = time.time() + CRASH_WAIT
        while crashed() is None and time.time() < end:
            time.sleep(0.2)
    else:
        crashed()
    report = dict(read_report(out), run=name, seconds=round(time.time() - began, 1))
    if why is None and fell:
        why = "crashed: %s" % " ".join(fell)
    if why:
        report.update(status="incomplete", reason=why)
    elif report["status"] is None:
        report.update(status="incomplete", reason="no status: its report was cut short")
    if os.path.exists(errors):
        with open(errors, "rb") as err:
            for line in err.read().decode("utf-8", "replace").splitlines()[-30:]:
                say("%s: %s" % (name, line[:300]))
    end = time.time() + GONE_WAIT
    while web_contents() > others and time.time() < end:
        time.sleep(0.2)
    return report


def wait_for(path, child, seconds):
    end = time.time() + seconds
    while time.time() < end and child.poll() is None:
        if os.path.exists(path):
            with open(path) as found:
                return found.read()
        time.sleep(0.1)
    return None


def certificate(state):
    """A key and a certificate for this run, in one file, or None."""
    key, cert, both = (os.path.join(state, name) for name in ("key", "cert", "both.pem"))
    output(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "7", "-subj", "/CN=127.0.0.1", "-keyout", key,
            "-out", cert], 15)
    try:
        with open(both, "w") as out:
            for part in (key, cert):
                with open(part) as read:
                    out.write(read.read())
    except EnvironmentError:
        return None
    return both


def as_this_user():
    """platform: guest-macosx-aqua's sudo -E keeps the caller's HOME and TMPDIR, which are another user's"""
    me = pwd.getpwuid(os.getuid())
    os.environ.update(HOME=me.pw_dir, USER=me.pw_name, LOGNAME=me.pw_name)
    own = output(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"]).strip()
    os.environ["TMPDIR"] = os.environ.get("FACTS_TMP") or (own if os.path.isdir(own) else "/tmp")
    tempfile.tempdir = None
    os.chdir("/")


def main(arguments):
    marker = os.environ.get("GUEST_MARKER", "/usr/local/sbin/guest-macosx-shutdown")
    if not os.access(marker, os.X_OK) or os.environ.get("RECAULK_ELECTRON_PROBES") != "true":
        say("not a disposable guest that was asked for probes, so nothing ran")
        return
    unknown = set(arguments) - set(name for name, _, _ in rows.RUNS)
    if unknown:
        say("no such run: %s" % " ".join(sorted(unknown)))
        return
    began = time.time()
    print(rows.gaps_line(rows.GAPS))
    server_program = os.environ.get("FACTS_SERVER", os.path.join(HERE, "fact_server.py"))
    as_this_user()
    runs = [(name, app, int(os.environ.get("FACTS_LIMITS", limit))) for name, app, limit in rows.RUNS if not arguments or name in arguments]
    budget = float(os.environ.get("FACTS_BUDGET") or whole(runs))
    node = os.environ.get("FACTS_NODE", "/usr/local/mavergreen/node24/bin/node")
    crashes = Crashes(os.environ.get("FACTS_CRASHES", os.path.expanduser("~/Library/Logs/DiagnosticReports") +
                                     ":/Library/Logs/DiagnosticReports").split(":"))
    state = tempfile.mkdtemp(prefix="stage2.")
    server = tls = awake = None
    try:
        # a display that sleeps draws nothing
        if os.path.exists("/usr/bin/caffeinate"):
            awake = start(["/usr/bin/caffeinate", "-d", "-i", "-u", "-t", str(int(budget) + 60)])
        server = start([sys.executable, "-B", server_program, os.path.join(HERE, "pages"), state])
        found = wait_for(os.path.join(state, "origins"), server, 10)
        origins = json.loads(found) if found else {}
        pem = certificate(state) if origins and os.access(node, os.X_OK) else None
        if pem:
            tls = start([node, os.path.join(HERE, "tls.js"), os.path.join(HERE, "pages", "scheme.html"), pem, "127.0.0.1", state])
            origins["https"] = wait_for(os.path.join(state, "tls"), tls, 10)
        say("origins %s, budget %d s, limits %d s" % (json.dumps(origins, sort_keys=True), budget, sum(limit for _, _, limit in runs)))
        for name, app, limit in runs:
            left = budget - (time.time() - began)
            if not origins:
                report = {"run": name, "status": "incomplete", "reason": "the server did not start", "checks": {}}
            elif limit + OVERRUN + AFTER > left:
                report = {"run": name, "status": "incomplete", "checks": {},
                          "reason": "not run: its %d s do not fit in the %d s left" % (limit + OVERRUN + AFTER, max(0, left))}
            else:
                report = run_one(name, app, limit, state, origins, crashes)
            for line in rows.pieces(report):
                print(line)
            sys.stdout.flush()
    finally:
        for child in (tls, server, awake):
            stop(child)
        shutil.rmtree(state, ignore_errors=True)
    crashes.look("after the last")
    say("took %d s" % (time.time() - began))


if __name__ == "__main__":
    main(sys.argv[1:])
