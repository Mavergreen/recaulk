#!/usr/bin/python
# platform: macOS-only -- the disposable 10.9.5 CI guest, in its Aqua session, with Python 2.7. The probes open windows, take the
#           keyboard and move the pointer: never run them on a machine someone is using. The tests run this with a stand-in for the probes
# spec: electron-webview-design-draft.md (revision 4) section 3, guest run 1 -- P0, P2a, P2b, P3, P4, P7 and P8
"""usage: run_panes.py [MODE:VARIANT...]

Runs each pane probe in a process of its own and prints for it "ELECTRON-PANE MODE:VARIANT N/M <json>|", all it measured, in
pieces a job's log keeps, and "ELECTRON-PANE-VERDICT MODE:VARIANT: PASS|FAIL|INCONCLUSIVE|MEASURED ...", by verify_panes.py,
which judges the log again off the guest. New crash reports follow the probe they appeared after, 60 lines of each. A probe that hangs is killed at its limit, and one that crashes or hangs keeps what it had reported. None starts
unless its limit fits in what is left of the budget. It ends with "ELECTRON-PANE-SUMMARY" and always exits 0.

Environment: RECAULK_ELECTRON_PROBES must be true and GUEST_MARKER (default /usr/local/sbin/guest-macosx-shutdown) an
executable that only a mavericks-vm guest has, or nothing runs. PANES_BUDGET is the seconds all of it may take (what
whole() says the runs can, so that none is left out; guest-run.sh gives it what selection.py found room for).
PANES_APPS is where panes.app and panes-plist.app are (beside this file), PANES_NODE the Node for P0's TLS server, PANES_CRASHES the directories crash reports go to, split at ":".
"""
from __future__ import print_function

try:
    from http.client import HTTPConnection, HTTPException
except ImportError:
    from httplib import HTTPConnection, HTTPException
import errno
import json
import os
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, HERE)
import verify_panes  # noqa: E402

# The mode, the variant and the seconds it may take. What could end the plan comes first, as a converted app would run it;
# then WebKit's other way of drawing, then the SPI that turns on every SDK-gated behaviour. The last
# is one that the overlay's verdict does not read, so that a budget too short for them all is spent on the others first.
RUNS = [
    ("rate", "plain", 40),
    ("p0", "plain", 40), ("p0", "plist", 40), ("p0", "spi", 40),
    ("p7", "plain", 45),
    ("p4", "plain", 100),
    ("p2b", "plain", 110),
    ("p3", "plain", 75),
    ("p2a", "plain", 35),
    ("p8", "plain", 170),
    ("p3", "other-layers", 75), ("p2b", "other-layers", 110), ("p7", "other-layers", 45),
    ("p4", "spi", 100), ("p2b", "spi", 110), ("p7", "spi", 45), ("p3", "spi", 75),
    ("p8", "spi", 170), ("p2a", "other-layers", 35),
]
OVERRUN = 3  # seconds past its limit at which a probe that did not end itself is killed
AFTER = 11   # seconds run_one and say_crashes may wait once a probe has ended
BEFORE = 45  # seconds the certificate and the two servers may take


def write_line(text, timeout=5):
    # Run 52322622488 lost part of P2b on EAGAIN. A buffered print can already
    # have sent a prefix when it raises, so account for each raw write here.
    data = (verify_panes.ascii_only(text) + "\n").encode("ascii")
    fd = sys.stdout.fileno()
    clock = getattr(time, "monotonic", time.time)
    end = clock() + timeout
    offset = 0
    while offset < len(data):
        try:
            count = os.write(fd, data[offset:offset + 16384])
        except OSError as error:
            if error.errno not in (errno.EAGAIN, errno.EWOULDBLOCK, errno.EINTR):
                raise
            left = end - clock()
            if left <= 0:
                raise
            try:
                ready = select.select([], [fd], [], left)[1]
            except select.error as wait_error:
                if wait_error.args[0] != errno.EINTR:
                    raise
                continue
            if not ready:
                raise
            continue
        if not count:
            raise IOError("pane log stopped accepting output")
        offset += count


def say(text):
    write_line("panes: %s" % text)


def whole(runs):
    """The seconds RUNS take when each takes all it may."""
    return BEFORE + sum(limit + OVERRUN + AFTER for _, _, limit in runs)


def start(command, **how):
    return subprocess.Popen(command, preexec_fn=os.setsid, **how)


def stop(child):
    if child is None:
        return
    try:
        os.killpg(child.pid, signal.SIGKILL)
    except OSError:
        pass
    child.wait()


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
    try:
        with open(os.devnull, "w") as null:
            made = subprocess.call(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "7", "-subj",
                                    "/CN=pane-probe", "-keyout", key, "-out", cert], stdout=null, stderr=null)
    except OSError:
        return None
    if made != 0:
        return None
    with open(both, "w") as out:
        for part in (key, cert):
            with open(part) as read:
                out.write(read.read())
    return both


def crash_reports(directories):
    found = set()
    for directory in directories:
        try:
            found.update(os.path.join(directory, name) for name in os.listdir(directory)
                         if name.endswith((".crash", ".hang", ".spin")))
        except OSError:
            pass
    return found


def say_crashes(directories, known, name, seconds=0):
    """Prints the reports not in KNOWN and adds them to it; waits up to SECONDS for the first, which is written after the crash."""
    end = time.time() + seconds
    new = crash_reports(directories) - known
    while not new and time.time() < end:
        time.sleep(0.2)
        new = crash_reports(directories) - known
    if new and seconds:
        time.sleep(0.5)  # it may still be being written
    for path in sorted(new):
        say("%s: crash report %s" % (name, os.path.basename(path)))
        try:
            with open(path, "rb") as report:
                for text in report.read().decode("utf-8", "replace").splitlines()[:60]:
                    say("%s: | %s" % (name, text[:300]))
        except (IOError, OSError) as error:
            say("%s: it could not be read: %s" % (name, error))
    known |= new


def web_contents():
    try:
        listing = subprocess.Popen(["/bin/ps", "axo", "comm"], stdout=subprocess.PIPE).communicate()[0]
    except OSError:
        return 0
    return listing.count(b"com.apple.WebKit.WebContent")


def json_lines(lines):
    """The objects in LINES; one cut short by a crash is left out."""
    found = []
    for text in lines:
        try:
            line = json.loads(text)
        except ValueError:
            continue
        if isinstance(line, dict):
            found.append(line)
    return found


def request_log(lines):
    """A partial record invalidates silence, but keep every observed request."""
    hits, complete = [], True
    for raw in lines:
        try:
            hit = json.loads(raw.decode("ascii"))
        except ValueError:
            complete = False
            continue
        if not raw.endswith(b"\n") or not verify_panes.valid_hit(hit):
            complete = False
        if isinstance(hit, dict) and isinstance(hit.get("path"), type(u"")):
            hits.append(hit)
    return hits, complete


def read_report(path):
    """What a probe wrote, complete or not: its checks, its status and its reason."""
    checks, status, reason = {}, None, None
    try:
        with open(path) as lines:
            for line in json_lines(lines):
                if "check" in line:
                    checks[line["check"]] = line.get("value")
                elif "status" in line and status is None:  # one that ran out of time may write a second
                    status, reason = line["status"], line.get("reason")
    except IOError:
        pass
    return checks, status, reason


def http_control(origin, page):
    """Read just the pane server's own page. No proxy, redirects or WebKit."""
    if not origin:
        return "no origin"
    connection = None
    try:
        connection = HTTPConnection(origin.split("://", 1)[1], timeout=1)
        connection.request("GET", "/p0/page.html?leg=diagnostic")
        response = connection.getresponse()
        if response.status != 200:
            return "status %d" % response.status
        return "page matched" if response.read(len(page) + 1) == page else "different body"
    except (EnvironmentError, HTTPException, ValueError) as error:
        return "%s: %s" % (type(error).__name__, error)
    finally:
        if connection:
            connection.close()


def run_one(mode, variant, limit, state, origins, apps):
    out, errors = os.path.join(state, "report"), os.path.join(state, "stderr")
    for old in (out, errors):
        if os.path.exists(old):
            os.unlink(old)
    hits = os.path.join(state, "hits")
    before = os.path.getsize(hits) if os.path.exists(hits) else 0
    binary = os.path.join(apps, "panes-plist.app" if variant == "plist" else "panes.app", "Contents", "MacOS", "panes")
    command = [binary, "--mode", mode, "--variant", variant, "--origin", origins["loop"], "--seconds", str(limit), "--out", out]
    for name in ("http", "https"):
        if origins.get(name):
            command += ["--" + name, origins[name]]
    others = web_contents()
    began, why, child = time.time(), None, None
    try:
        with open(errors, "w") as err:
            child = start(command, stdout=err, stderr=err, env=dict(os.environ, PANE_PAGES=os.path.join(HERE, "pages")))
            while child.poll() is None and time.time() - began < limit + OVERRUN:
                time.sleep(0.05)
            if child.poll() is None:
                why = "killed: it passed its limit of %d s" % limit
            elif child.returncode < 0:
                why = "crashed: signal %d" % -child.returncode
            elif child.returncode:
                why = "exit %d" % child.returncode
    except OSError as error:
        why = "could not start: %s" % error
    finally:
        stop(child)
    checks, status, reason = read_report(out)
    if why or status is None:
        status, reason = "incomplete", why or "no report"
    report = {"mode": mode, "variant": variant, "status": status, "reason": reason, "checks": checks,
              "seconds": round(time.time() - began, 1)}
    if mode == "p0" and os.path.exists(hits):
        with open(hits, "rb") as log:
            log.seek(before)
            report["hits"], report["requestLogComplete"] = request_log(log)
    if os.path.exists(errors):
        with open(errors, "rb") as err:
            for text in err.read().decode("utf-8", "replace").splitlines()[-30:]:
                say("%s:%s: %s" % (mode, variant, text[:300]))
    # the next probe counts WebContent processes and draws: this one's go first
    end = time.time() + 5
    while web_contents() > others and time.time() < end:
        time.sleep(0.2)
    return report


def main(arguments):
    marker = os.environ.get("GUEST_MARKER", "/usr/local/sbin/guest-macosx-shutdown")
    if not os.access(marker, os.X_OK) or os.environ.get("RECAULK_ELECTRON_PROBES") != "true":
        say("not a disposable guest that was asked for probes, so nothing ran")
        return
    runs = RUNS
    if arguments:
        limits = dict(((mode, variant), limit) for mode, variant, limit in RUNS)
        wanted = [tuple(name.split(":", 1)) for name in arguments]
        unknown = [":".join(name) for name in wanted if name not in limits]
        if unknown:
            say("no such run: %s" % " ".join(unknown))
            return
        runs = [name + (limits[name],) for name in wanted]
    budget = float(os.environ.get("PANES_BUDGET") or whole(runs))
    apps = os.environ.get("PANES_APPS", HERE)
    node = os.environ.get("PANES_NODE", "/usr/local/mavergreen/node24/bin/node")
    began, reports = time.time(), []
    crashes = os.environ.get("PANES_CRASHES", os.path.expanduser("~/Library/Logs/DiagnosticReports") +
                             ":/Library/Logs/DiagnosticReports").split(":")
    known = crash_reports(crashes)
    state = tempfile.mkdtemp(prefix="panes.")
    server = tls = awake = None
    try:
        # a display that sleeps draws nothing
        if os.path.exists("/usr/bin/caffeinate"):
            awake = start(["/usr/bin/caffeinate", "-d", "-i", "-u", "-t", str(int(budget) + 60)])
        pem = certificate(state)
        server = start([sys.executable, "-B", os.path.join(HERE, "pane_server.py"), os.path.join(HERE, "pages"), state]
                       + (["--certificate", pem] if pem else [])
                       + (["--address", os.environ["PANES_ADDRESS"]] if "PANES_ADDRESS" in os.environ else []))
        found = wait_for(os.path.join(state, "origins"), server, 20)
        origins = json.loads(found) if found else {}
        tls_by = "python" if origins.get("https") else None
        if pem and origins.get("http") and os.access(node, os.X_OK):
            tls = start([node, os.path.join(HERE, "tls.js"), os.path.join(HERE, "pages", "p0", "page.html"), pem,
                         "127.0.0.1", state])
            secure = wait_for(os.path.join(state, "tls"), tls, 20)
            if secure:
                origins["https"], tls_by = secure, "node"
        say("origins %s, TLS by %s, budget %d s, limits %d s" % (json.dumps(origins, sort_keys=True), tls_by, budget,
                                                                sum(limit for _, _, limit in runs)))
        for mode, variant, limit in runs:
            left = budget - (time.time() - began)
            if not origins:
                report = {"mode": mode, "variant": variant, "status": "incomplete", "reason": "the server did not start"}
            elif limit + OVERRUN > left:
                report = {"mode": mode, "variant": variant, "status": "incomplete",
                          "reason": "not run: its %d s do not fit in the %d s left" % (limit, max(0, left))}
            else:
                report = run_one(mode, variant, limit, state, origins, apps)
            reports.append(report)
            for text in verify_panes.pieces(report) + verify_panes.lines_for(report, reports):
                write_line(text)
            name = "%s:%s" % (mode, variant)
            say_crashes(crashes, known, name, 5 if (report["reason"] or "").startswith("crashed") else 0)
        # After every report, so even a late diagnostic hit is outside the
        # evidence and no scheduled probe loses its time. Check both servers
        # without WebKit if the HTTP page failed to load or its requests stalled.
        for report in reports:
            control = report.get("checks", {}).get("control")
            if (report["mode"] == "p0" and report["variant"] == "plain" and report.get("status") == "ok"
                    and isinstance(control, dict) and (control.get("loaded") is False or
                        (isinstance(control.get("ran"), dict) and control["ran"].get("settled") != 6))):
                if budget - (time.time() - began) <= 10:
                    say("P0 HTTP control skipped for time")
                    break
                try:
                    with open(os.path.join(HERE, "pages", "p0", "page.html"), "rb") as source:
                        page = source.read()
                    for key in ("loop", "http"):
                        say("P0 HTTP control %s: %s" % (key, http_control(origins.get(key), page)))
                except EnvironmentError as error:
                    say("P0 HTTP control unavailable: %s" % error)
                break
    finally:
        for child in (tls, server, awake):
            stop(child)
        shutil.rmtree(state, ignore_errors=True)
    say_crashes(crashes, known, "after the last")
    for text in verify_panes.summary(reports):
        write_line(text)
    say("took %d s" % (time.time() - began))


if __name__ == "__main__":
    main(sys.argv[1:])
