# platform: host-agnostic -- a stand-in takes the probes' place, so no window opens; run under python3 and, where there is one,
#           Python 2.7, which the guest has
# spec: run_panes.py -- a probe that crashes, hangs or says nothing is reported and does not stop the next; nothing starts that
#       the budget has no room for, or outside a disposable guest; pane_server.py and tls.js serve what the probes load
import json
import os
import shutil
import ssl
import subprocess
import sys
import tempfile
import time
import unittest
from urllib.request import urlopen

HERE = os.path.dirname(os.path.abspath(__file__))
PAGES = os.path.join(HERE, "pages")
sys.path.insert(0, HERE)
import run_panes  # noqa: E402
import verify_panes  # noqa: E402
import guest_log  # noqa: E402

PYTHONS = [sys.executable] + [p for p in ("/usr/bin/python2.7",) if os.path.exists(p)]
NODE = shutil.which("node")

# does what $PLAN says for its mode, as the real one would do it
STAND_IN = """#!%s
import json, os, signal, subprocess, sys, time
options = dict(zip(sys.argv[1::2], sys.argv[2::2]))
plan = json.loads(os.environ["PLAN"]).get(options["--mode"] + ":" + options["--variant"], "ok")
with open(os.environ["RAN"], "a") as ran:
    ran.write(json.dumps([sys.argv[0].split("/")[-4], options]) + "\\n")
out = open(options["--out"], "w")
def line(**what):
    out.write(json.dumps(what) + "\\n"); out.flush()
if plan == "silent": sys.exit(0)
line(check="machine", value={"webkit": None})
if plan == "crash":
    with open(os.path.join(os.environ["PANES_CRASHES"].split(":")[0], "panes_1.crash"), "w") as crash:
        crash.write("Process: panes\\n" * 70)
    out.write('{"check": "cut sho'); out.flush()
    os.kill(os.getpid(), signal.SIGKILL)  # no crash report (tests/no-crash-reports.sh)
if plan == "hang":
    child = subprocess.Popen(["/bin/sleep", "60"])
    line(check="child", value=child.pid)
    time.sleep(60)
if plan == "exit": sys.exit(4)
if plan == "curly":  # as NSJSONSerialization writes it
    text = b"NSURLErrorDomain -1202: The certificate for \\xe2\\x80\\x9cthis server\\xe2\\x80\\x9d isn\\xe2\\x80\\x99t valid"
    out.close()
    with open(options["--out"], "ab") as raw:
        raw.write(b'{"check": "served", "value": {"loaded": false, "error": "' + text + b'"}}\\n')
        raw.write(b'{"status": "incomplete", "reason": "' + text + b'"}\\n')
    getattr(sys.stderr, "buffer", sys.stderr).write(text + b"\\n")
    sys.exit(0)
if plan == "pending":
    line(check="control", value={"loaded": True, "ran": {"settled": 0}})
if plan == "no-page":
    line(check="control", value={"loaded": False})
if plan == "fetch":
    try: from urllib2 import urlopen
    except ImportError: from urllib.request import urlopen
    line(check="page", value=len(urlopen(options["--http"] + "/p0/script.js?leg=served").read()))
if plan == "late":
    line(status="incomplete", reason="timeout")
line(status="ok", reason=None)
"""


class RunPanesTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-run-panes.")
        self.ran = os.path.join(self.dir, "ran")
        for app in ("panes.app", "panes-plist.app"):
            os.makedirs(os.path.join(self.dir, app, "Contents", "MacOS"))
            binary = os.path.join(self.dir, app, "Contents", "MacOS", "panes")
            self.write(binary, STAND_IN % sys.executable)
        self.marker = os.path.join(self.dir, "marker")
        self.write(self.marker, "#!/bin/sh\n")
        os.mkdir(os.path.join(self.dir, "tmp"))
        self.crashes = os.path.join(self.dir, "crashes")
        os.mkdir(self.crashes)
        self.write(os.path.join(self.crashes, "older_1.crash"), "older\n")

    def tearDown(self):
        shutil.rmtree(self.dir)

    def write(self, path, text):
        with open(path, "w") as out:
            out.write(text)
        os.chmod(path, 0o755)

    def drive(self, names, plan=None, python=sys.executable, limit=None, program=None, **env):
        program = program or os.path.join(HERE, "run_panes.py")
        if limit:  # the driver itself, with short limits
            program = os.path.join(self.dir, "short.py")
            self.write(program, "import sys\nsys.dont_write_bytecode = True\nsys.path.insert(0, %r)\nimport run_panes\n"
                       "run_panes.OVERRUN = 0.5\nrun_panes.RUNS = [(m, v, %r) for m, v, _ in run_panes.RUNS]\n"
                       "run_panes.main(sys.argv[1:])\n" % (HERE, limit))
        environment = dict(os.environ, RECAULK_ELECTRON_PROBES="true", GUEST_MARKER=self.marker, PANES_APPS=self.dir,
                           PANES_ADDRESS="127.0.0.1", PANES_NODE=NODE or "/nonexistent", PLAN=json.dumps(plan or {}), RAN=self.ran,
                           PANES_CRASHES=self.crashes + ":" + os.path.join(self.dir, "none"),
                           TMPDIR=os.path.join(self.dir, "tmp"))
        environment.update(env)
        done = subprocess.run([python, "-B", program] + names, env=environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              universal_newlines=True, timeout=120)
        self.assertEqual(0, done.returncode, done.stdout + done.stderr)
        self.assertEqual("", done.stderr)
        self.assertEqual([], os.listdir(os.path.join(self.dir, "tmp")))
        lines = done.stdout.splitlines()
        reports = verify_panes.joined(lines)
        return dict((report["mode"] + ":" + report["variant"], report) for report in reports), lines

    def started(self):
        if not os.path.exists(self.ran):
            return []
        with open(self.ran) as ran:
            return [json.loads(text) for text in ran]

    def test_a_bad_probe_does_not_stop_the_next(self):
        plan = {"rate:plain": "crash", "p0:plain": "hang", "p0:plist": "silent", "p0:spi": "exit", "p7:plain": "ok"}
        for python in PYTHONS:
            began = time.time()
            reports, lines = self.drive(sorted(plan), plan, python, limit=2)
            self.assertLess(time.time() - began, 60)
            said = dict((name, (r["status"], r["reason"])) for name, r in reports.items())
            self.assertEqual({"rate:plain": ("incomplete", "crashed: signal 9"),
                              "p0:plain": ("incomplete", "killed: it passed its limit of 2 s"),
                              "p0:plist": ("incomplete", "no report"), "p0:spi": ("incomplete", "exit 4"),
                              "p7:plain": ("ok", None)}, said)
            # what they reported before is kept, and what a hung one started is gone
            self.assertIn("machine", reports["rate:plain"]["checks"])
            with self.assertRaises(OSError):
                os.kill(reports["p0:plain"]["checks"]["child"], 0)
            verdicts = [text for text in lines if text.startswith("ELECTRON-PANE-VERDICT ")]
            self.assertEqual(5, len(verdicts))
            self.assertFalse([text for text in verdicts if ": PASS" in text], verdicts)
            self.assertIn("ELECTRON-PANE-SUMMARY overlay: INCONCLUSIVE", lines)
            # the crash's own report is in the log, cut to 60 lines, and one from before the run is not
            self.assertIn("panes: rate:plain: crash report panes_1.crash", lines)
            self.assertEqual(60, lines.count("panes: rate:plain: | Process: panes"))
            self.assertFalse([text for text in lines if "older" in text], lines)
            os.unlink(os.path.join(self.crashes, "panes_1.crash"))

    def test_text_that_is_not_ascii_ends_nothing(self):
        # Python 2.7 cannot print it to a pipe, which is what the guest's log is
        planned = ["%s:%s" % run[:2] for run in run_panes.RUNS]
        quote = u"isn\u2019t valid"
        for python in PYTHONS:
            reports, lines = self.drive([], {"p0:plain": "curly", "p3:spi": "curly"}, python, limit=2)
            self.assertEqual(sorted(planned), sorted(reports), python)
            self.assertTrue(reports["p0:plain"]["reason"].endswith(quote))
            self.assertTrue(reports["p0:plain"]["checks"]["served"]["error"].endswith(quote))
            self.assertEqual(len(planned), len([text for text in lines if text.startswith("ELECTRON-PANE-VERDICT ")]))
            said, = [text for text in lines if text.startswith("ELECTRON-PANE-VERDICT p0:plain: ")]
            self.assertIn("isn\\u2019t valid", said)
            self.assertTrue([text for text in lines if text.startswith("panes: p0:plain: NSURLErrorDomain ") and
                             text.endswith("isn\\u2019t valid")], lines)
            self.assertTrue(lines[-1].startswith("panes: took "), lines[-1])
            # and off the guest, or in it, judged again
            log = os.path.join(self.dir, "log")
            self.write(log, "\n".join(lines) + "\n")
            again = subprocess.run([python, "-B", os.path.join(HERE, "verify_panes.py"), log], stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, env=dict(os.environ, LC_ALL="C"))
            self.assertEqual((1, b""), (again.returncode, again.stderr))
            self.assertIn(said, again.stdout.decode("ascii").splitlines())

    def test_a_probe_out_of_time_stays_unfinished(self):
        reports, _ = self.drive(["p7:plain"], {"p7:plain": "late"})
        self.assertEqual(("incomplete", "timeout"), (reports["p7:plain"]["status"], reports["p7:plain"]["reason"]))

    def test_every_run_gets_its_program_and_origins(self):
        reports, lines = self.drive([], limit=2)
        self.assertEqual(["%s:%s" % run[:2] for run in run_panes.RUNS],
                         ["%s:%s" % (o["--mode"], o["--variant"]) for _, o in self.started()])
        for app, options in self.started():
            self.assertEqual("panes-plist.app" if options["--variant"] == "plist" else "panes.app", app)
            self.assertTrue(options["--origin"].startswith("http://127.0.0.1:"))
            self.assertTrue(options["--https"].startswith("https://127.0.0.1:"))
        self.assertEqual(len(run_panes.RUNS), len(reports))

    def test_what_does_not_fit_is_not_started(self):
        reports, _ = self.drive(["p2a:plain", "p8:plain", "p7:plain"], PANES_BUDGET="60")
        self.assertEqual(["p2a", "p7"], [o["--mode"] for _, o in self.started()])
        self.assertIn("do not fit", reports["p8:plain"]["reason"])

    def test_p0_pending_diagnostic(self):
        for python in PYTHONS:
            reports, lines = self.drive(["p0:plain"], {"p0:plain": "pending"},
                                        python=python, PANES_NODE="/nonexistent")
            self.assertIn("panes: P0 HTTP control http: page matched", lines)
            self.assertEqual(reports["p0:plain"]["checks"]["control"]["ran"]["settled"], 0)
            self.assertEqual(reports["p0:plain"].get("hits", []), [])
            self.assertFalse(any(": PASS" in line for line in lines))

    def test_p0_diagnostic(self):
        for python in PYTHONS:
            reports, lines = self.drive(["p0:plain", "p0:plist"], {"p0:plain": "no-page"},
                                        python=python, PANES_NODE="/nonexistent")
            self.assertEqual([line for line in lines if line.startswith("panes: P0 HTTP control ")],
                             ["panes: P0 HTTP control loop: page matched", "panes: P0 HTTP control http: page matched"])
            last_probe = max(i for i, line in enumerate(lines) if line.startswith("ELECTRON-PANE "))
            self.assertGreater(lines.index("panes: P0 HTTP control loop: page matched"), last_probe)
            self.assertEqual(reports["p0:plain"].get("hits", []), [])
            self.assertEqual(reports["p0:plain"]["checks"]["control"], {"loaded": False})
            self.assertEqual(reports["p0:plist"].get("hits", []), [])
            self.assertFalse(any(": PASS" in line for line in lines))

    def test_requests_are_reported_with_p0(self):
        reports, _ = self.drive(["p0:plain", "p0:spi"], {"p0:plain": "fetch"}, PANES_NODE="/nonexistent")
        self.assertIs(reports["p0:plain"]["requestLogComplete"], True)
        self.assertEqual([{"origin": "http", "path": "/p0/script.js?leg=served"}], reports["p0:plain"]["hits"])
        self.assertEqual([], reports["p0:spi"]["hits"])

    def test_nothing_runs_elsewhere(self):
        for env in ({"RECAULK_ELECTRON_PROBES": ""}, {"RECAULK_ELECTRON_PROBES": "false"},
                    {"GUEST_MARKER": os.path.join(self.dir, "none")}):
            reports, _ = self.drive([], **env)
            self.assertEqual(({}, []), (reports, self.started()))
        reports, lines = self.drive(["p9:plain"])
        self.assertEqual(({}, []), (reports, self.started()))
        self.assertIn("panes: no such run: p9:plain", lines)

    def test_the_plan(self):
        self.assertEqual(set(verify_panes.PARTS), set(mode for mode, _, _ in run_panes.RUNS))
        self.assertEqual(len(run_panes.RUNS), len(set(run[:2] for run in run_panes.RUNS)))
        # the plan a converted app would run, whole, fits the least budget guest-run.sh gives even if every probe takes all its time
        self.assertLessEqual(run_panes.whole(run_panes.RUNS[:10]), 900)
        # and what the overlay's verdict does not read takes no time from the longest that it does
        self.assertNotIn(run_panes.RUNS[-1][0], verify_panes.OVERLAY)
        self.assertEqual(("p8", "spi"), run_panes.RUNS[-2][:2])

    def test_without_a_budget_every_run_fits_whatever_the_others_took(self):
        # a clock on which every probe takes its limit, is killed, and leaves WebContent processes and a crash behind
        program = os.path.join(self.dir, "slow.py")
        self.write(program, """import sys
sys.dont_write_bytecode = True
sys.path.insert(0, %r)
import run_panes
class Clock(object):
    now = 1000.0
    def time(self): return self.now
    def sleep(self, seconds): self.now += seconds
run_panes.time = clock = Clock()
def run_one(mode, variant, limit, *rest):
    clock.now += limit + run_panes.OVERRUN + run_panes.AFTER
    return {"mode": mode, "variant": variant, "status": "ok", "reason": None, "checks": {}}
run_panes.run_one = run_one
def wait_for(path, child, seconds):
    clock.now += seconds
    return '{"loop": "http://127.0.0.1:1", "http": "http://127.0.0.1:1"}'
run_panes.wait_for = wait_for
run_panes.main(sys.argv[1:])
""" % HERE)
        for python in PYTHONS:
            reports, lines = self.drive([], python=python, program=program)
            self.assertEqual([], [r["reason"] for r in reports.values() if r["reason"]])
            self.assertEqual(len(run_panes.RUNS), len(reports))
        reports, _ = self.drive([], program=program, PANES_BUDGET="900")
        self.assertTrue(reports["p8:spi"]["reason"].startswith("not run"))


class ReportTest(unittest.TestCase):
    def test_request_log_preserves_hits_beside_lost_records(self):
        hit = {"origin": "http", "path": "/p0/frame.html?leg=served"}
        entry = (json.dumps(hit) + "\n").encode("ascii")
        self.assertEqual(run_panes.request_log([entry]), ([hit], True))
        for bad in (b"{", b"null\n", b"{}\n", b"\xff\n", b'{"origin":"loop","path":5}\n'):
            self.assertEqual(run_panes.request_log([bad, entry]), ([hit], False))
        self.assertEqual(run_panes.request_log([entry.rstrip()]), ([hit], False))

    def test_a_short_write_then_a_full_pipe_retries_only_the_suffix(self):
        import errno
        from unittest.mock import patch

        again = OSError(errno.EAGAIN, "full")
        with patch.object(guest_log.os, "write", side_effect=[2, again, 3]) as write, \
                patch.object(guest_log.select, "select", return_value=([], [1], [])) as wait:
            run_panes.write_line("1234")
        self.assertEqual([args[1] for args, _ in write.call_args_list], [b"1234\n", b"34\n", b"34\n"])
        self.assertEqual(wait.call_count, 1)

    def test_a_broken_pipe_is_not_retried(self):
        import errno
        from unittest.mock import patch

        broken = OSError(errno.EPIPE, "closed")
        with patch.object(guest_log.os, "write", side_effect=broken) as write, \
                patch.object(guest_log.select, "select") as wait:
            with self.assertRaises(OSError) as result:
                run_panes.write_line("1234")
        self.assertIs(result.exception, broken)
        self.assertEqual(write.call_count, 1)
        wait.assert_not_called()

    def test_a_stalled_log_fails_instead_of_hanging_or_dropping_a_line(self):
        program = """
import errno, fcntl, os, sys
sys.path.insert(0, %r)
import run_panes
reader, writer = os.pipe()
os.dup2(writer, 1)
fcntl.fcntl(1, fcntl.F_SETFL, fcntl.fcntl(1, fcntl.F_GETFL) | os.O_NONBLOCK)
try:
    run_panes.write_line('x' * 1000000, timeout=0.1)
except OSError as error:
    if error.errno not in (errno.EAGAIN, errno.EWOULDBLOCK):
        raise
else:
    raise AssertionError('a stalled report was accepted')
""" % HERE
        for python in PYTHONS:
            with self.subTest(python=python):
                subprocess.check_call([python, "-B", "-c", program], timeout=5)

    def test_a_full_job_log_pipe_preserves_every_byte(self):
        program = """
import fcntl, os, sys
sys.path.insert(0, %r)
import run_panes
fcntl.fcntl(1, fcntl.F_SETFL, fcntl.fcntl(1, fcntl.F_GETFL) | os.O_NONBLOCK)
run_panes.say('0123456789' * 100000)
run_panes.say('end')
""" % HERE
        for python in PYTHONS:
            with self.subTest(python=python):
                with subprocess.Popen([python, "-B", "-c", program], stdout=subprocess.PIPE,
                                      stderr=subprocess.PIPE) as child:
                    try:
                        time.sleep(0.25)
                        data, errors = child.communicate(timeout=10)
                    finally:
                        if child.poll() is None:
                            child.kill()
                            child.communicate()
                self.assertEqual(child.returncode, 0, errors)
                expected = b"panes: " + b"0123456789" * 100000 + b"\npanes: end\n"
                self.assertEqual(len(data), len(expected))
                self.assertTrue(data == expected)


class ServersTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-pane-server.")
        self.children = []

    def tearDown(self):
        for child in self.children:
            child.kill()
            child.wait()
        shutil.rmtree(self.dir)

    def start(self, name, command):
        self.children.append(subprocess.Popen(command))
        found = run_panes.wait_for(os.path.join(self.dir, name), self.children[-1], 20)
        self.assertTrue(found, command)
        return found

    def get(self, url):
        context = ssl._create_unverified_context() if url.startswith("https:") else None
        with urlopen(url, timeout=10, context=context) as reply:
            return reply.headers, reply.read()

    def test_unavailable_name_leaves_other_panes_running(self):
        import pane_server
        import threading
        release = threading.Event()
        def delayed(host, port):
            release.wait(3)
            return [(None, None, None, "", ("127.0.0.1", port))]
        try:
            from contextlib import redirect_stderr
            from io import StringIO
            with redirect_stderr(StringIO()) as log:
                self.assertIsNone(pane_server.control_name(delayed, timeout=0.01))
            self.assertIn("timed out after 0.01 s", log.getvalue())
        finally:
            release.set()

    def test_slow_loopback_answer_inside_server_startup(self):
        import pane_server
        from contextlib import redirect_stderr
        from io import StringIO

        def delayed(host, port):
            time.sleep(3.2)
            return [(None, None, None, "", ("127.0.0.1", port))]

        with redirect_stderr(StringIO()) as log:
            self.assertEqual(pane_server.control_name(delayed), "localhost.")
        self.assertIn("addresses 127.0.0.1", log.getvalue())
        self.assertIn("elapsed", log.getvalue())

    def test_resolver_evidence(self):
        from contextlib import redirect_stderr
        from io import StringIO
        import pane_server

        def lookup(host, port):
            if answers is None:
                raise pane_server.socket.gaierror(8, "missing")
            return [(None, None, None, "", (ip, port)) for ip in answers]

        for answers, message in ((None, "lookup failed (8)"), ([], "no addresses"),
                                 (["::1", "127.0.0.1"], "addresses 127.0.0.1, ::1"),
                                 (["127.0.0.1"], "addresses 127.0.0.1")):
            with redirect_stderr(StringIO()) as log:
                pane_server.control_name(lookup)
            self.assertIn("localhost. " + message, log.getvalue())

    def test_ipv6_scope_on_mavericks(self):
        import pane_server
        from unittest.mock import patch
        def lookup(host, port):
            return [(None, None, None, "", ("127.0.0.1", port)),
                    (None, None, None, "", ("fe80::1", port, 0, index))]
        with patch.object(pane_server.socket, "if_nametoindex", return_value=7, create=True):
            for index in (0, 1, 9):
                self.assertIsNone(pane_server.control_name(lookup))
            index = 7
            self.assertEqual(pane_server.control_name(lookup), "localhost.")

    def test_loopback_name(self):
        import pane_server
        def lookup(host, port):
            self.assertEqual(host, "localhost.")
            return [(None, None, None, "", (ip, port)) for ip in answers]
        for answers in ([], ["10.0.2.15"], ["::1"], ["127.0.0.1", "10.0.2.15"],
                        ["127.0.0.1", "fe80::1%en0"], ["127.0.0.1", "fe80::1"], ["127.0.0.1", "::2"]):
            self.assertIsNone(pane_server.control_name(lookup))
        answers = ["127.0.0.1", "::1", "fe80::1%lo0"]
        self.assertEqual(pane_server.control_name(lookup), "localhost.")
        answers = ["127.0.0.1"] * 2
        self.assertEqual(pane_server.control_name(lookup), "localhost.")
        def missing(host, port):
            raise pane_server.socket.gaierror("missing")
        self.assertIsNone(pane_server.control_name(missing))

    def test_pages_over_http(self):
        for python in PYTHONS:
            for name in ("origins", "hits"):
                if os.path.exists(os.path.join(self.dir, name)):
                    os.unlink(os.path.join(self.dir, name))
            origins = json.loads(self.start("origins", [python, "-B", os.path.join(HERE, "pane_server.py"), PAGES, self.dir,
                                                        "--address", "127.0.0.1"]))
            self.assertIsNone(origins["https"])
            for name, kind in (("embedder.html", "text/html"), ("pane-host.js", "text/javascript"), ("p0/image.svg", "image/svg+xml")):
                headers, body = self.get(origins["loop"] + "/" + name + "?leg=x")
                with open(os.path.join(PAGES, name), "rb") as page:
                    self.assertEqual(page.read(), body)
                self.assertEqual(kind, headers["Content-Type"].split(";")[0])
                self.assertEqual("*", headers["Access-Control-Allow-Origin"])
            self.get(origins["http"] + "/p0/data.txt?leg=y")
            with open(os.path.join(self.dir, "hits")) as hits:
                self.assertEqual({"origin": "http", "path": "/p0/data.txt?leg=y"}, json.loads(hits.read().splitlines()[-1]))
            with self.assertRaises(Exception):
                self.get(origins["loop"] + "/../run_panes.py")

    def test_p0_over_tls(self):
        pem = run_panes.certificate(self.dir)
        self.assertTrue(pem, "openssl made no certificate")
        with open(os.path.join(PAGES, "p0", "page.html"), "rb") as page:
            want = page.read()
        origins = json.loads(self.start("origins", [sys.executable, "-B", os.path.join(HERE, "pane_server.py"), PAGES, self.dir,
                                                    "--address", "127.0.0.1", "--certificate", pem]))
        self.assertEqual(want, self.get(origins["https"] + "/p0/page.html?leg=served")[1])
        if NODE is None and not os.environ.get("CI"):
            self.skipTest("no node")
        secure = self.start("tls", [NODE, os.path.join(HERE, "tls.js"), os.path.join(PAGES, "p0", "page.html"), pem, "127.0.0.1",
                                    self.dir])
        self.assertEqual(want, self.get(secure + "/p0/page.html?leg=served")[1])


class PageTest(unittest.TestCase):
    def test_served_page_precedes_the_insecure_control(self):
        # Compare with 52339404059, which tried the insecure control first.
        with open(os.path.join(HERE, "probes.m")) as source:
            probe = source.read().split("static void p0(void) {", 1)[1].split("paneFinish(@\"ok\"", 1)[0]
        self.assertIn('for (NSString *leg in @[@"served", @"control", @"simulated", @"httpReplay"])', probe)
        self.assertIn('[leg isEqual:@"control"] ? 11000 : 8000', probe)
        self.assertIn('[leg isEqual:@"served"] ? httpsOrigin', probe)
        self.assertIn('!plainVariant || !stalled || paneNow() >= (paneSeconds - 20) * 1000', probe)
        self.assertIn('if (![leg isEqual:@"simulated"] && !replay)', probe)
        self.assertIn('replay ? 3000', probe)

    def test_p0_timing(self):
        if NODE is None and not os.environ.get("CI"):
            self.skipTest("no node")
        subprocess.check_call([NODE, os.path.join(HERE, "test_p0.js")])


class OverlapTest(unittest.TestCase):
    def test_overlap(self):
        if NODE is None and not os.environ.get("CI"):
            self.skipTest("no node")
        subprocess.check_call([NODE, os.path.join(HERE, "test_overlap.js")])


if __name__ == "__main__":
    unittest.main()
