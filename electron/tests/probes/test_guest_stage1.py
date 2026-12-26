# platform: host-agnostic -- python3 and node; test_guest_baseline.py's fake guest, with fake suites that leave traces
# spec: electron/tests/baseline/guest-stage1.sh -- one failing part stops no other and is never a PASS; the raw traces come
#       back from the log whole
import base64
import filecmp
import hashlib
import json
import os
import random
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import test_guest_baseline as fake  # noqa: E402

TRACE = os.path.join(fake.ROOT, "electron", "tests", "trace")
STREAMS = ("fd3.in", "fd3.out", "bridge.jsonl")
UNITS = ("download_race", "window_race", "main_process", "engine", "engine-wk", "host", "store_identifier")
PASSED = {"engine-wk": "PASS, 1 NOTRUN: cache"}
KNOWN = "a failed load reports the failure"
FIRST = "getName and getVersion come from the bundle"
# a run of 14-downloads alone
SHORT = "===================== API TEST SUITE =====================\n\n   FAIL  a download  [odd]\n5/6 checks passed\n"

# launch N does what the directories plan/<host>, plan/<N> and plan/<suites> say, each overriding the one before it: files
# status, sleep, report, "without" (a stream it never writes), and the trace files
HOST = """#!/bin/sh
P="%s" name=%s
n=$(($(cat "$P/count") + 1))
echo $n > "$P/count"
echo "host $name suites=${API_TEST_SUITES-unset} defer=${RECAULK_ENGINE_DEFER-unset} insert=${DYLD_INSERT_LIBRARIES-unset} trace=${RECAULK_TRACE_DIR-unset}" >> "%s"
status=0 report= sleep=0 without=
[ ! -f "$P/$n/without" ] || without="$(cat "$P/$n/without")"
for plan in "$P/$name" "$P/${API_TEST_SUITES:-all}" "$P/$n"; do
  [ -d "$plan" ] || continue
  for file in "$plan"/*; do
    case "${file##*/}" in
      status) status="$(cat "$file")" ;;
      sleep) sleep="$(cat "$file")" ;;
      report) report="$file" ;;
      without) ;;
      *) [ -z "${RECAULK_TRACE_DIR:-}" ] || [ "${file##*/}" = "$without" ] || cp "$file" "$RECAULK_TRACE_DIR/" ;;
    esac
  done
done
sleep "$sleep"
if [ "$status" -ge 128 ]; then
  echo "   ... downloads: the last check" >&2
  # it stands in for ReportCrash too
  [ ! -d "$HOME/Library/Logs/DiagnosticReports" ] || echo "Thread 0 Crashed" > "$HOME/Library/Logs/DiagnosticReports/APITest_new.crash"
  exit "$status"  # what the runner says of one that a signal ended (tests/no-crash-reports.sh)
fi
[ -z "$report" ] || cat "$report"
exit "$status"
"""

UNIT = """#!/bin/sh
said="$(dirname "$0")/$2.says"
if [ -f "$said" ]; then cat "$said"; exit 1; fi
case "$2" in engine-wk) echo "UNIT $2 PASS, 1 NOTRUN: cache" ;; *) echo "UNIT $2 PASS" ;; esac
"""


def lines(*records):
    return "".join(json.dumps(record, sort_keys=True) + "\n" for record in records)


def trace(said="hello", extra=()):
    return {"fd3.in": lines({"t": "cmd", "id": 1, "m": "window.create", "p": {"windowId": 1}}, *extra),
            "fd3.out": lines({"t": "evt", "n": "app.ready", "p": {"said": said}}, {"t": "res", "id": 1, "ok": True, "r": None}),
            "bridge.jsonl": lines({"seq": 1, "dir": "in", "kind": "log", "view": 1, "text": u"caf\u00e9"},
                                  {"seq": 2, "dir": "out", "kind": "script", "view": 1, "text": "1 + 1"})}


def screen(width=900, height=400):
    """Rows of a picture that hardly compresses, each with its filter byte."""
    return [b"\0" + os.urandom(width * 3) for _ in range(height)]


def clock(rows, n):
    """ROWS with what a clock changes: a few of them."""
    return [row[:200] + struct.pack(">I", n) * 8 + row[232:] if 5 <= at < 25 else row for at, row in enumerate(rows)]


def png(rows, level=1, piece=16384):
    packed = zlib.compress(b"".join(rows), level)
    chunks = [(b"IHDR", struct.pack(">IIBBBBB", (len(rows[0]) - 1) // 3, len(rows), 8, 2, 0, 0, 0)), (b"iCCP", b"a profile")]
    chunks += [(b"IDAT", packed[at:at + piece]) for at in range(0, len(packed), piece)] + [(b"IEND", b"")]
    return b"\x89PNG\r\n\x1a\n" + b"".join(struct.pack(">I", len(data)) + kind + data + struct.pack(
        ">I", zlib.crc32(kind + data) & 0xffffffff) for kind, data in chunks)


def encoded(data):
    return base64.b64encode(data).decode("ascii")


def report(failing=KNOWN, detail="d"):
    """A report of every suite with FAILING the only check that fails, and DETAIL in each detail."""
    out, failed, total = [], None, 0
    groups = [row.split("\t") for row in fake.read(os.path.join(fake.EXPECTED, "suites.txt")).splitlines()]
    rows = [row.split("\t") for row in fake.read(os.path.join(fake.EXPECTED, "checks.tsv")).splitlines()[1:]]
    for suite, name in groups + [["teardown", "teardown"]]:
        labels = [row[1] for row in rows if row[0] == suite and row[3] == "always"]
        total += len(labels)
        out += ["", "-- %s  (%d/%d)" % (name, len(labels) - labels.count(failing), len(labels))]
        for label in labels:
            out.append("   %s  %s  [%s]" % ("FAIL" if label == failing else "PASS", label, detail))
            if label == failing:
                failed = "   %s / %s: %s" % (name, label, detail)
    return "\n".join(["", "=" * 21 + " API TEST SUITE " + "=" * 21] + out + [
        "", "=" * 58, "1 FAILED:", failed, "%d/%d checks passed" % (total - 1, total), "=" * 58, ""])


@unittest.skipUnless(shutil.which("node"), "check-suite.sh needs node")
class GuestStage1Test(fake.Fixture):
    def setUp(self):
        super(GuestStage1Test, self).setUp()
        for path in (os.path.join(fake.BASELINE, "guest-stage1.sh"), os.path.join(fake.BASELINE, "stage1.py"),
                     os.path.join(TRACE, "trace_compare.py")):
            shutil.copy(path, self.here)
        # in the guest too verify.py is one directory up, and finds its manifest from there
        shutil.copy(os.path.join(HERE, "verify.py"), self.dir)
        shutil.copytree(os.path.join(self.here, "upstream"), os.path.join(self.here, "refactored"))
        self.write(os.path.join(self.here, "check", "expected", "varying-lanes.txt"), "# none\n")
        # platform: dyld kills a program whose inserted library it cannot load, and this one is always loaded
        os.symlink("/usr/lib/libSystem.B.dylib", os.path.join(self.here, "libelectron-trace.dylib"))
        self.plans = os.path.join(self.dir, "plan")
        for host in ("electron-webkit-host", "electron-runtime-host"):
            self.write(os.path.join(self.here, host), HOST % (self.plans, host, self.log))
            self.plan(host, status="1", report=report(), **trace())
        self.plan("14-downloads", status="1", report=SHORT)
        self.write(os.path.join(self.plans, "count"), "0\n")
        os.mkdir(os.path.join(self.dir, "unit"))
        self.write(os.path.join(self.dir, "unit", "run-unit.sh"), UNIT)
        self.work = os.path.join(self.dir, "work")
        self.env.update(STAGE1_WORK=self.work, STAGE1_DOWNLOADS="2", BASELINE_CRASH_WAIT="0")

    def plan(self, name, **files):
        directory = os.path.join(self.plans, str(name))
        if not os.path.isdir(directory):
            os.makedirs(directory)
        for file, text in files.items():
            self.write(os.path.join(directory, file), text)

    def unit_says(self, name, text):
        self.write(os.path.join(self.dir, "unit", name + ".says"), text)

    def stage1(self, lane, prepared="ok", **env):
        """(exit status, output, mode stage1's lines by part, the host's launches)."""
        self.write(self.state, prepared + "\n")
        p = subprocess.Popen(["sh", os.path.join(self.here, "guest-stage1.sh"), lane, self.state], cwd=self.dir,
                             env=dict(self.env, **env), stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        out = p.communicate()[0].decode("utf-8")
        parts = {}
        for line in out.splitlines():
            if line.startswith("ELECTRON-PROBE "):
                one = json.loads(line[len("ELECTRON-PROBE "):])
                parts.setdefault(one.get("part", one["mode"]), []).append(one)
        return p.returncode, out, parts, [l for l in self.log_lines() if l.startswith("host ")]

    def verdict(self, out):
        said = [l for l in out.splitlines() if l.startswith("stage1 verdict in the guest: ")]
        self.assertEqual(len(said), 1, out)
        return said[0].split(": ", 1)[1]

    def attempts(self, parts, name="before"):
        return [(one["attempt"], one["status"]) for one in parts["pass"] if one["set"] == name]

    def read_back(self, out, name="back"):
        """The traces read from OUT as GitHub shows a log, each in a directory of its own."""
        log, back = os.path.join(self.dir, name + ".log"), os.path.join(self.dir, name)
        with open(log, "wb") as f:
            f.write("".join("on-mavericks\tstep\t2026-12-25T00:00:00.0000000Z %s\r\n" % l
                            for l in out.splitlines()).encode("utf-8"))
        p = subprocess.Popen([sys.executable, os.path.join(self.here, "stage1.py"), "read", log, back],
                             stdout=subprocess.PIPE, universal_newlines=True)
        return p.communicate()[0], p.returncode, back

    def test_the_before_lane_records_everything_and_passes(self):
        code, out, parts, hosts = self.stage1("stage1-before", STAGE1_DOWNLOADS="")
        self.assertEqual(code, 0, out)
        self.assertEqual(self.verdict(out), "PASS (stage1-before: 0 of 5 lanes vary; downloads alone: 20 run(s), no crash; "
                         "a check failed in downloads run(s) %s)" % " ".join(str(n) for n in range(1, 21)))
        self.assertEqual(self.attempts(parts), [(n, "ok") for n in range(1, 6)])
        self.assertEqual([(one["name"], one["status"]) for one in parts["unit"]], [(name, PASSED.get(name, "PASS")) for name in UNITS])
        self.assertEqual(len(hosts), 25)
        self.assertTrue(all(" electron-webkit-host " in h and "defer=unset" in h for h in hosts), hosts)
        self.assertTrue(all("suites=unset" in h for h in hosts[:5]) and all("suites=14-downloads" in h for h in hosts[5:]), hosts)
        self.assertEqual(os.listdir(os.path.join(self.dir, "tmp")), [])
        # the library is tested once, not once for each part
        self.assertEqual(len([l for l in self.log_lines() if l.startswith("trace_hooks ")]), 1)
        self.assertIn("stage1 downloads pass 3 stdout:    FAIL  a download  [odd]", out.splitlines())

    def test_trace_env_reaches_app(self):
        _, _, _, hosts = self.stage1("stage1-final")
        library = os.path.join(self.here, "libelectron-trace.dylib")
        self.assertEqual(hosts, ["host %s suites=unset defer=%s insert=%s trace=%s/%s/%d" % (host, defer, library, self.work, name, n)
                                 for name, host, defer in (("before", "electron-webkit-host", "unset"),
                                                           ("after", "electron-runtime-host", "unset"),
                                                           ("deferred", "electron-runtime-host", "1"))
                                 for n in range(1, 6)])

    def test_crashed_before_pass_is_retried(self):
        reports = os.path.join(self.home, "Library", "Logs", "DiagnosticReports")
        os.makedirs(reports)
        self.write(os.path.join(reports, "APITest_old.crash"), "an earlier crash\n")
        os.utime(os.path.join(reports, "APITest_old.crash"), (1, 1))
        # the report must be newer than the pass's start, and 10.9's file times are whole seconds
        self.plan(2, status="139", sleep="1.5", **{"crash.txt": "signal 11 in the main thread\n0 cancelHere\n"})
        code, out, parts, _ = self.stage1("stage1-before")
        self.assertEqual(self.attempts(parts), [(1, "ok"), (2, "incomplete")] + [(n, "ok") for n in range(3, 7)])
        self.assertEqual(parts["pass"][1]["crashed"], True)
        self.assertIn("stage1 before pass 2 crash.txt: 0 cancelHere", out.splitlines())
        self.assertIn("stage1 before pass 2 stderr:    ... downloads: the last check", out.splitlines())
        self.assertIn("stage1 before pass 2 crash report: Thread 0 Crashed", out.splitlines())
        self.assertNotIn("an earlier crash", out)
        self.assertEqual(code, 0, out)
        self.assertIn("before pass 2 crashed", self.verdict(out))
        # what it left is printed as well, after the complete ones
        self.assertEqual([one["name"] for one in parts["raw"]], ["before-%d" % n for n in (1, 3, 4, 5, 6, 2)])

    def test_eight_attempts_are_the_most(self):
        for n in (1, 2, 3, 4):
            self.plan(n, status="139")
        code, out, parts, hosts = self.stage1("stage1-before")
        self.assertEqual(len(self.attempts(parts)), 8)
        self.assertEqual(code, 1)
        self.assertIn("before: 4 of 5 complete passes", self.verdict(out))
        self.assertIn("the system wrote no crash report", out)
        # and the parts after it ran
        self.assertEqual((len(parts["unit"]), len(parts["downloads"]), len(hosts)), (len(UNITS), 2, 10))

    def test_crashed_after_pass_fails(self):
        self.plan(7, status="139")
        code, out, parts, hosts = self.stage1("stage1-final")
        self.assertEqual(self.attempts(parts, "after"), [(1, "ok"), (2, "incomplete"), (3, "ok"), (4, "ok"), (5, "ok")])
        self.assertEqual(len(hosts), 15)
        self.assertEqual(code, 1)
        self.assertTrue(self.verdict(out).startswith("FAIL after pass 2 crashed"), self.verdict(out))

    def test_the_final_lane_passes_when_nothing_changed(self):
        code, out, parts, _ = self.stage1("stage1-final")
        self.assertEqual(code, 0, out)
        self.assertEqual([(one["set"], one["differences"]) for one in parts["compare"] + parts["details"]],
                         [("after", 0), ("deferred", 0)] * 2)

    def test_a_changed_trace_fails_after(self):
        self.plan(9, **trace("goodbye"))
        code, out, _, _ = self.stage1("stage1-final")
        self.assertEqual(code, 1, out)
        self.assertTrue(self.verdict(out).startswith("FAIL after traces: 1 difference(s)"), self.verdict(out))
        self.assertIn("app.ready", [l for l in out.splitlines() if l.startswith("stage1 after traces: lane ")][0])

    def test_a_reload_that_showed_still_fails_and_the_verdict_says_what_it_may_be(self):
        load = [{"t": "evt", "n": "window.%s" % name, "p": dict({"windowId": 1, "url": "a"}, **more)} for name, more in (
            ("willNavigate", {}), ("didNavigate", {}), ("didFailLoad", {"errorCode": -999}), ("willNavigate", {}), ("didNavigate", {}))]

        def reloads(*events):
            usual = trace(extra=({"t": "cmd", "m": "window.reload", "p": {"windowId": 1}},))
            return dict(usual, **{"fd3.out": usual["fd3.out"] + lines(*events)})
        for host in ("electron-webkit-host", "electron-runtime-host"):
            self.plan(host, **reloads(load[0], *load[2:]))
        self.plan(8, **reloads(*load))
        code, out, parts, _ = self.stage1("stage1-final")
        self.assertEqual(code, 1, out)
        said = self.verdict(out)
        self.assertTrue(said.startswith("FAIL after traces: 2 difference(s) ("), said)
        self.assertIn("after traces: only lanes that suite 11's \"reload fires a fresh load\" can change by chance; the reload's "
                      "page showed in 0 of 5 passes before and 1 of 5 after", said)
        self.assertNotIn("note", parts["compare"][1])

    def test_a_changed_trace_is_only_told_of_deferred(self):
        self.plan(12, **trace("goodbye"))
        code, out, _, _ = self.stage1("stage1-final")
        self.assertEqual(code, 0, out)
        self.assertIn("deferred traces: 1 difference(s)", self.verdict(out))

    def test_missing_trace_is_incomplete(self):
        for n, stream in enumerate(STREAMS, 1):
            self.plan(n, without=stream)
        code, out, parts, _ = self.stage1("stage1-before")
        self.assertEqual([one["reason"] for one in parts["pass"][:3]], ["trace incomplete: no %s" % stream for stream in STREAMS])
        # five of the eight attempts are left, and they are complete
        self.assertEqual(self.attempts(parts), [(n, "incomplete") for n in (1, 2, 3)] + [(n, "ok") for n in range(4, 9)])
        self.assertEqual(code, 0, out)

    def test_an_after_pass_without_a_trace_never_passes(self):
        self.plan(6, without="bridge.jsonl")
        code, out, _, _ = self.stage1("stage1-final")
        self.assertEqual(code, 1)
        self.assertTrue(self.verdict(out).startswith("INCOMPLETE after: 4 of 5 complete passes"), self.verdict(out))

    def test_detail_change_fails(self):
        # past the 200 characters a log line keeps, so that the whole text is what is compared
        for host in ("electron-webkit-host", "electron-runtime-host"):
            self.plan(host, report=report(detail="x" * 300 + "1"))
        self.plan(8, report=report(detail="x" * 300 + "2"))
        code, out, parts, _ = self.stage1("stage1-final")
        self.assertEqual([one["differences"] for one in parts["details"]], [241, 0])
        self.assertEqual(code, 1)
        self.assertIn("FAIL after checks: 241 difference(s)", self.verdict(out))
        self.assertEqual(len([l for l in out.splitlines() if l.startswith("stage1 after checks: ")]), 20)

    def test_a_detail_that_varies_before_is_not_compared_and_its_result_is(self):
        self.plan(2, report=report(detail="other"))
        self.plan(8, report=report(detail="third"))
        self.plan(13, report=report(failing=FIRST, detail="third"))
        _, out, parts, _ = self.stage1("stage1-final")
        self.assertEqual([one["differences"] for one in parts["details"]], [0, 2], out)

    def test_a_check_that_fails_only_under_the_hooks_fails(self):
        self.plan("electron-webkit-host", report=report(failing=FIRST))
        code, out, _, _ = self.stage1("stage1-before")
        self.assertEqual(code, 1)
        self.assertIn("FAIL before pass 1: not the known failure alone: 01-app / %s fails; 11-web-contents / %s passes"
                      % (FIRST, KNOWN), self.verdict(out))

    def test_varying_lanes_are_told(self):
        self.plan(3, **trace("other"))
        code, out, parts, _ = self.stage1("stage1-before")
        self.assertEqual(code, 0, out)
        self.assertEqual(parts["varying"][0]["lanes"], ["fd3.out evt app.ready"])
        self.assertIn("stage1 varying lane: fd3.out evt app.ready", out.splitlines())
        self.assertIn("pass 3 against pass 1: frame 1 was", out)

    def test_failed_trace_hooks_skip_the_traced_passes_only(self):
        code, out, parts, hosts = self.stage1("stage1-before", HOOKS_STATUS="7")
        self.assertEqual([one["reason"] for one in parts["pass"]], ["the trace hooks failed their test"])
        self.assertEqual(len(parts["trace-hooks"]), 1)
        self.assertEqual([one["status"] for one in parts["unit"]], [PASSED.get(name, "PASS") for name in UNITS])
        self.assertEqual(len(parts["downloads"]), 2)
        self.assertTrue(all("suites=14-downloads" in h and "insert=unset trace=unset" in h for h in hosts), hosts)
        self.assertEqual(code, 1)
        self.assertTrue(self.verdict(out).startswith("FAIL the trace hooks failed"), self.verdict(out))

    def test_a_failed_unit_program_stops_nothing(self):
        self.unit_says("download_race", "  late: signal 11\nUNIT download_race FAIL exit 1\n")
        self.unit_says("main_process", "no verdict\n")
        code, out, parts, _ = self.stage1("stage1-before")
        self.assertEqual([one["status"] for one in parts["unit"]],
                         ["FAIL exit 1", "PASS", "NOTRUN run-unit.sh gave no verdict and exited 1", "PASS", PASSED["engine-wk"], "PASS", "PASS"])
        self.assertIn("  late: signal 11", out.splitlines())
        self.assertEqual((code, len(parts["downloads"])), (1, 2))
        self.assertTrue(self.verdict(out).startswith("FAIL unit download_race: FAIL exit 1; unit main_process: NOTRUN"),
                        self.verdict(out))

    def test_the_downloads_loop_stops_at_the_first_crash(self):
        self.plan(7, status="139", **{"crash.txt": "signal 11 in another thread\n"})
        code, out, parts, hosts = self.stage1("stage1-before", STAGE1_DOWNLOADS="5")
        self.assertEqual([(one["attempt"], one.get("crashed")) for one in parts["downloads"]], [(1, None), (2, True)])
        self.assertEqual(len(hosts), 7)
        self.assertIn("stage1 downloads pass 2 crash.txt: signal 11 in another thread", out.splitlines())
        self.assertEqual(parts["raw"][-1]["name"], "downloads-2")
        self.assertEqual(code, 0, out)
        self.assertIn("downloads alone: 2 run(s), crashed in run 2", self.verdict(out))

    def test_a_pass_that_hangs_is_stopped_and_the_next_one_runs(self):
        self.plan(2, sleep="60")
        code, out, parts, _ = self.stage1("stage1-before", STAGE1_WATCHDOG="8")
        self.assertEqual(self.attempts(parts), [(1, "ok"), (2, "incomplete")] + [(n, "ok") for n in range(3, 7)])
        self.assertEqual(parts["pass"][1]["reason"], "timeout")
        self.assertEqual(code, 0, out)

    def test_what_does_not_fit_the_budget_is_said_and_never_passes(self):
        code, out, parts, hosts = self.stage1("stage1-before", STAGE1_BUDGET="0")
        self.assertEqual(hosts, [])
        self.assertIn("no room for another run", parts["pass"][0]["reason"])
        self.assertIn("no room for another run", parts["downloads"][0]["reason"])
        self.assertEqual(len(parts["unit"]), len(UNITS))
        self.assertEqual((code, len(parts["end"])), (1, 1))

    def test_raw_traces_round_trip(self):
        # hardly compressible, so that a trace takes many lines
        noise = "%0120000x" % random.getrandbits(480000)
        self.plan(4, **trace("other", extra=({"t": "cmd", "id": 2, "m": "noise", "p": {"noise": noise}},
                                             {"t": "cmd", "id": 3, "m": "noise", "p": {"text": u"\u2028 caf\u00e9"}})))
        _, out, parts, _ = self.stage1("stage1-before")
        said, code, back = self.read_back(out)
        self.assertEqual(code, 0, said)
        self.assertEqual(sorted(os.listdir(back)), ["before-%d" % n for n in range(1, 6)])
        kept = list(STREAMS) + ["checks.json"]
        for n in range(1, 6):
            same = filecmp.cmpfiles(os.path.join(back, "before-%d" % n), os.path.join(self.work, "before", str(n)), kept, False)
            self.assertEqual(same, (kept, [], []))
        # and they give the varying lanes again
        p = subprocess.Popen([sys.executable, os.path.join(self.here, "trace_compare.py"), "lanes"] +
                             [os.path.join(back, "before-%d" % n) for n in range(1, 6)], stdout=subprocess.PIPE,
                             universal_newlines=True)
        self.assertEqual(p.communicate()[0].splitlines()[:-1], parts["varying"][0]["lanes"])
        self.assertEqual(len(parts["varying"][0]["lanes"]), 2)

    def test_a_damaged_raw_trace_is_told(self):
        _, out, _, _ = self.stage1("stage1-before")
        self.assertIn('RAW-TRACE EXPECT {"names": ["before-1", "before-2", "before-3", "before-4", "before-5"], "traces": 5}', out.splitlines())
        first = [l for l in out.splitlines() if l.startswith("RAW-TRACE DATA before-2 1 ")][0]
        for name, damaged, why in (("lost", out.replace(first + "\n", ""), "before-2: damaged: no line '1'"),
                                   ("changed", out.replace(first, first[:-40] + "A" * 40),
                                    "before-2: damaged: not the bytes its SHA-256 names")):
            said, code, back = self.read_back(damaged, name)
            self.assertEqual(code, 1)
            self.assertIn(why, said.splitlines())
            self.assertEqual(len(os.listdir(back)), 4)

    def test_raw_traces_past_the_limit_are_dropped_by_name_and_the_first_is_kept(self):
        code, out, parts, _ = self.stage1("stage1-before", STAGE1_RAW_LIMIT="10")
        self.assertEqual([(one["name"], one["status"]) for one in parts["raw"]],
                         [("before-1", "printed")] + [("before-%d" % n, "dropped") for n in range(2, 6)])
        self.assertTrue(self.verdict(out).startswith(
            "INCOMPLETE raw traces not printed: before-2 before-3 before-4 before-5 ("), self.verdict(out))
        self.assertEqual(code, 1)
        _, code, back = self.read_back(out)
        self.assertEqual((code, os.listdir(back)), (0, ["before-1"]))

    def picture(self):
        """Each launch answers with 2 MB of its own, which nothing can make smaller."""
        for n in range(1, 9):
            shot, said = {"t": "res", "id": 2, "ok": True, "r": encoded(os.urandom(2000000))}, trace()
            self.plan(n, **dict(said, **{"fd3.out": said["fd3.out"] + lines(shot)}))

    def test_eight_traces_with_a_picture_each_are_all_printed(self):
        self.picture()
        for n in (2, 3, 4):
            self.plan(n, status="139")
        code, out, parts, _ = self.stage1("stage1-before")
        self.assertEqual([(one["name"], one["status"]) for one in parts["raw"]],
                         [("before-%d" % n, "printed") for n in (1, 5, 6, 7, 8, 2, 3, 4)])
        self.assertEqual(code, 0, self.verdict(out))
        said, code, back = self.read_back(out)
        self.assertEqual((code, len(os.listdir(back))), (0, 8), said)
        for n in range(1, 9):
            self.assertTrue(filecmp.cmp(os.path.join(back, "before-%d" % n, "fd3.out"),
                                        os.path.join(self.work, "before", str(n), "fd3.out"), False))

    def test_pictures_past_the_limit_never_pass(self):
        self.picture()
        code, out, _, _ = self.stage1("stage1-before", STAGE1_RAW_LIMIT="6000000")
        self.assertEqual(code, 1)
        self.assertTrue(self.verdict(out).startswith("INCOMPLETE raw traces not printed: before-3 before-4 before-5 ("),
                        self.verdict(out))

    def test_the_final_lanes_fifteen_traces_are_all_printed(self):
        # what G1 (run 51867871824) measured: a picture of the screen that differs in a few rows each time, an icon twice
        rows, icon = screen(), os.urandom(400000)
        for n in range(1, 16):
            shot = {"t": "res", "id": 2, "ok": True, "r": {"png": encoded(png(clock(rows, n)))}}
            icons = {"t": "res", "id": 3, "ok": True, "r": [encoded(icon), encoded(icon)]}
            said = trace()
            self.plan(n, **dict(said, **{"fd3.out": said["fd3.out"] + (lines(shot) + lines(icons)).replace("/", "\\/")}))
        _, out, parts, _ = self.stage1("stage1-final")
        self.assertEqual([(one["name"], one["status"]) for one in parts["raw"]],
                         [("%s-%d" % (name, n), "printed") for name in ("before", "after", "deferred") for n in range(1, 6)])
        self.assertNotIn("raw traces not printed", self.verdict(out))
        whole = os.path.getsize(os.path.join(self.work, "before", "1", "fd3.out"))
        self.assertGreater(whole, 2000000)
        self.assertLess(sum(one["bytes"] for one in parts["raw"]), 3 * whole)
        said, code, back = self.read_back(out)
        self.assertEqual((code, len(os.listdir(back))), (0, 15), said)
        for name in ("before", "after", "deferred"):
            for n in range(1, 6):
                for stream in STREAMS + ("checks.json",):
                    self.assertTrue(filecmp.cmp(os.path.join(back, "%s-%d" % (name, n), stream),
                                                os.path.join(self.work, name, str(n), stream), False), (name, n, stream))

    def test_an_unprepared_guest_still_runs_the_unit_programs(self):
        code, _, parts, hosts = self.stage1("stage1-before", prepared="the nodejs install failed")
        self.assertEqual((code, hosts, len(parts["unit"])), (1, [], len(UNITS)))
        self.assertEqual(parts["pass"][0]["reason"], "the nodejs install failed")

    def test_changes_nothing_outside_a_disposable_guest(self):
        for env in ({"GUEST_MARKER": os.path.join(self.dir, "absent")}, {"RECAULK_ELECTRON_PROBES": "false"}):
            code, _, parts, _ = self.stage1("stage1-before", **env)
            self.assertEqual((code, parts, self.log_lines()), (1, {}, []))


class RawTest(unittest.TestCase):
    """stage1.py raw and read, on traces made here. The guest's Python prints them (GUEST_PYTHON), and this one reads them."""

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-guest-stage1-raw.")
        self.addCleanup(shutil.rmtree, self.dir)
        self.log = ""
        self.made = {}

    def raw(self, name, out, **env):
        directory = os.path.join(self.dir, name)
        os.mkdir(directory)
        self.made[name] = out
        with open(os.path.join(directory, "fd3.out"), "wb") as f:
            f.write(out)
        p = subprocess.Popen([os.environ.get("GUEST_PYTHON", sys.executable), "-B", os.path.join(fake.BASELINE, "stage1.py"), "raw",
                              os.path.join(self.dir, "ledger"), name, directory], stdout=subprocess.PIPE,
                             env=dict(os.environ, **env), universal_newlines=True)
        out = p.communicate()[0]
        self.assertEqual(p.returncode, 0)
        self.log += out
        return json.loads(out.splitlines()[-1][len("ELECTRON-PROBE "):])

    def announce(self):
        p = subprocess.Popen([os.environ.get("GUEST_PYTHON", sys.executable), "-B", os.path.join(fake.BASELINE, "stage1.py"), "expect",
                              os.path.join(self.dir, "ledger")], stdout=subprocess.PIPE, universal_newlines=True)
        self.log += p.communicate()[0]
        self.assertEqual(p.returncode, 0)

    def read(self, log=None, wrap=""):
        path, back = os.path.join(self.dir, "log"), tempfile.mkdtemp(dir=self.dir)
        with open(path, "w") as f:
            f.write(self.log if log is None else log)
        program = "import sys; sys.path.insert(0, %r); import stage1; %s\nsys.exit(stage1.main(sys.argv[1:]))" % (fake.BASELINE, wrap)
        p = subprocess.Popen([sys.executable, "-B", "-c", program, "read", path, os.path.join(back, "out")],
                             stdout=subprocess.PIPE, universal_newlines=True)
        said = p.communicate()[0]
        found = {}
        for name in os.listdir(os.path.join(back, "out")):
            with open(os.path.join(back, "out", name, "fd3.out"), "rb") as f:
                found[name] = f.read()
        return p.returncode, said, found

    def shot(self, picture):
        return ('{"r": {"png": "%s"}}\n' % encoded(picture)).encode("ascii")

    def test_every_kind_of_long_text_comes_back(self):
        rows = screen()
        first = self.raw("before-1", self.shot(png(rows)))
        self.assertGreater(first["bytes"], 1000000)
        for n, (out, most) in enumerate((
                (self.shot(png(rows)), 2000000),                                   # the same picture, for its second copy
                (self.shot(png(rows)), 2000),                                      # and from then on
                (self.shot(png(clock(rows, 1))).replace(b"/", b"\\/"), 20000),      # another, its slashes escaped
                (self.shot(png(clock(rows, 2), piece=9000)), 20000),               # cut into other chunks
                (self.shot(png(clock(rows, 3))[:-9]), 2000000),                    # one cut short, so no picture
                (self.shot(png(screen(700))), 2000000),                            # another size
                (b"a" * 5000 + b"\n\0" + b"b" * 5000, 2000),                       # a NUL, which JSON has none of
                (b"\0blob:" + b"0" * 64 + b"\0\n", 2000),
                (b"", 2000)), 2):
            said = self.raw("before-%d" % n, out)
            self.assertEqual(said["status"], "printed")
            self.assertLess(said["bytes"], most, n)
        self.announce()
        code, said, found = self.read()
        self.assertEqual(code, 0, said)
        self.assertEqual(found, self.made)

    def test_a_trace_is_dropped_with_its_pictures_and_a_later_one_prints_them(self):
        rows, limit = screen(), {"STAGE1_RAW_LIMIT": "3500000"}
        self.raw("before-1", self.shot(png(rows)), **limit)
        big = self.shot(png(screen()))
        self.assertEqual(self.raw("before-2", big + self.shot(png(screen())), **limit)["status"], "dropped")
        self.assertEqual(self.raw("before-3", big, **limit)["status"], "printed")
        del self.made["before-2"]
        self.announce()
        code, said, found = self.read()
        self.assertEqual((code, found), (0, self.made), said)

    def test_a_lost_picture_damages_every_trace_that_has_it(self):
        rows = screen()
        self.raw("before-1", self.shot(png(rows)))
        self.raw("before-2", self.shot(png(clock(rows, 1))))
        self.raw("before-3", b"{}\n")
        self.announce()
        picture = "RAW-TRACE DATA blob-" + hashlib.sha256(encoded(png(rows)).encode("ascii")).hexdigest()[:16]
        copies = [[l for l in self.log.splitlines(True) if l.startswith(picture + end)] for end in (" ", "-2 ")]
        self.assertEqual(len(copies[0]), len(copies[1]))
        self.assertGreater(len(copies[0]), 7)
        # one copy damaged costs nothing, and is told
        for copy in copies:
            code, said, found = self.read(self.log.replace(copy[7], ""))
            self.assertEqual((code, found), (0, self.made), said)
            self.assertIn("damaged: no line '8'; another copy of it is whole", said)
        code, said, found = self.read(self.log.replace(copies[0][7], "").replace(copies[1][7], ""))
        self.assertEqual((code, list(found)), (1, ["before-3"]), said)
        for name in ("before-1", "before-2"):
            self.assertIn("%s: damaged: " % name, said)

    def test_a_picture_is_printed_again_when_a_second_trace_needs_it_and_only_then(self):
        rows, icon = screen(), encoded(os.urandom(300000)).encode("ascii")
        sizes = [self.raw("before-%d" % n, out)["bytes"] for n, out in enumerate(
            (self.shot(png(rows)), icon + b"\n", icon + b"\n", icon + b"\n", self.shot(png(screen(700)))), 1)]
        self.assertGreater(sizes[2], 400000)
        self.assertLess(sizes[3], 2000)
        names = [l.split()[2] for l in self.log.splitlines() if l.startswith("RAW-TRACE END blob-")]
        self.assertEqual(sorted(name.count("-") for name in names), [1, 1, 1, 2])
        # a copy that does not fit is left out, and its trace is not
        self.raw("before-6", self.shot(png(rows)), STAGE1_RAW_LIMIT=str(sum(sizes) + 5000))
        self.assertNotIn(" blob-%s-2 " % hashlib.sha256(encoded(png(rows)).encode("ascii")).hexdigest()[:16], self.log)
        self.announce()
        code, said, found = self.read()
        self.assertEqual((code, found), (0, self.made), said)

    def test_a_trace_whose_begin_is_lost_or_cut_is_named_and_costs_only_itself(self):
        for n in (1, 2, 3):
            self.raw("before-%d" % n, b"{}\n" * n)
        self.announce()
        begin = [l for l in self.log.splitlines(True) if l.startswith("RAW-TRACE BEGIN") and '"before-2"' in l][0]
        whole = "".join(l for l in self.log.splitlines(True) if "before-2" not in l or " EXPECT " in l)
        for log in (self.log.replace(begin, ""), self.log.replace(begin, begin[:40] + "\n"), self.log.replace(begin, "RAW-TRACE BEGIN\n"),
                    self.log.replace(begin, 'RAW-TRACE BEGIN {"name": "before-2"}\n'), self.log.replace(begin, "RAW-TRACE BEGIN {}\n"),
                    self.log.replace("RAW-TRACE END before-2\n", "RAW-TRACE END\n"),
                    self.log.replace("RAW-TRACE END before-2\n", ""), whole):
            code, said, found = self.read(log)
            self.assertEqual((code, sorted(found)), (1, ["before-1", "before-3"]), said)
            self.assertIn("before-2: damaged: ", said)

    def test_a_log_that_does_not_say_what_it_holds_is_not_whole(self):
        self.raw("before-1", b"{}\n")
        for more, why in (("", "does not say"), ("RAW-TRACE EXPECT {\"nam\n", "does not say"), ("RAW-TRACE EXPECT\n", "does not say")):
            code, said, found = self.read(self.log + more)
            self.assertEqual((code, list(found)), (1, ["before-1"]), said)
            self.assertIn(why, said)

    def test_a_reader_whose_zlib_packs_otherwise_says_so_and_keeps_the_picture(self):
        # platform: some builds of Python have zlib-ng, which packs the same bytes into others
        rows = screen()
        self.raw("before-1", self.shot(png(rows)))
        self.raw("before-2", self.shot(png(clock(rows, 1))))
        code, said, found = self.read(wrap="real = stage1.packed_rows; stage1.packed_rows = lambda raw, level: real(raw, 0)")
        self.assertEqual(code, 1)
        self.assertIn("before-2: 1 picture(s) packed otherwise than the host did, because this Python's zlib differs; their pixels "
                      "are the host's", said)
        self.assertEqual(found["before-1"], self.made["before-1"])
        self.assertNotEqual(found["before-2"], self.made["before-2"])
        text = base64.b64decode(json.loads(found["before-2"].decode())["r"]["png"])
        packed, at = b"", 8
        while at < len(text):
            size, = struct.unpack(">I", text[at:at + 4])
            if text[at + 4:at + 8] == b"IDAT":
                packed += text[at + 8:at + 8 + size]
            at += 12 + size
        self.assertEqual(zlib.decompress(packed), b"".join(clock(rows, 1)))


if __name__ == "__main__":
    unittest.main()
