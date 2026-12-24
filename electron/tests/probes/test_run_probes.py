# platform: host-agnostic
# spec: run-probes.sh -- every mode gets exactly one ELECTRON-PROBE line, and a probe that hangs, crashes or
#       writes nothing is reported incomplete; a fake probe stands in for wkprobe (WKPROBE)
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
RUN = os.path.join(HERE, "run-probes.sh")

FAKE = """#!/bin/sh
mode= a= out= leg= state=
while [ $# -gt 0 ]; do
  case "$1" in --mode) mode=$2 ;; --origin-a) a=$2 ;; --out) out=$2 ;; --leg) leg=$2 ;; --state) state=$2 ;; esac
  shift 2
done
case "$mode" in
  storage) echo "${0##*/} $leg $a" >> "$LEGS"
        [ -d "$state" ] || exit 8
        case "$FAIL_LEG" in
          "crash:$leg") kill -SEGV $$ ;;
          "incomplete:$leg") printf '{"mode":"storage","status":"incomplete","reason":"page did not load","checks":{}}' > "$out" ;;
          *) printf '{"mode":"storage","status":"ok","checks":{"%s":{"value":1}}}' "$leg" > "$out" ;;
        esac ;;
  good) "$PYTHON" -c 'import sys
try:
    from urllib2 import urlopen
except ImportError:
    from urllib.request import urlopen
urlopen(sys.argv[1] + "/selftest/index.html").read()' "$a" || exit 3
        printf '{"mode":"good","status":"ok","checks":{}}' > "$out" ;;
  hang) exec sleep 30 ;;
  crash) kill -SEGV $$ ;;
  late-crash) printf '{"mode":"late-crash","status":"ok","checks":{}}' > "$out"; kill -SEGV $$ ;;
  silent) exit 7 ;;
  kill-server) kill "$(cat "$SERVER_PID")"; sleep 1; printf '{"mode":"kill-server","status":"ok","checks":{}}' > "$out" ;;
esac
"""


class RunProbesTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-run-probes.")
        self.fake = os.path.join(self.dir, "fake probe")
        with open(self.fake, "w") as f:
            f.write(FAKE)
        os.chmod(self.fake, 0o755)
        self.bundles = [os.path.join(self.dir, name) for name in ("probe-a", "probe-b")]
        for bundle in self.bundles:
            shutil.copy(self.fake, bundle)
        self.legs = os.path.join(self.dir, "legs")

    def tearDown(self):
        shutil.rmtree(self.dir)

    def run_probes(self, *modes, **how):
        env = dict(os.environ, WKPROBE=self.fake, PYTHON=how.get("python", sys.executable),
                   SERVER_PID=os.path.join(self.dir, "server-pid"), PROBE_WATCHDOG="3",
                   TMPDIR=self.dir, PYTHONDONTWRITEBYTECODE="1", WKPROBE_A=self.bundles[0],
                   WKPROBE_B=self.bundles[1], LEGS=self.legs, FAIL_LEG=how.get("fail", ":"))
        out = subprocess.check_output(["sh", RUN] + list(modes), env=env, universal_newlines=True,
                                      stderr=subprocess.PIPE)
        lines = out.splitlines()
        for line in lines:
            self.assertTrue(line.startswith("ELECTRON-PROBE {"), line)
        return [json.loads(line[len("ELECTRON-PROBE "):]) for line in lines]

    def test_each_mode_one_line_then_the_server_hits(self):
        good, hang, crash, late, silent, server = self.run_probes("good", "hang", "crash", "late-crash", "silent")
        self.assertEqual(good, {"mode": "good", "status": "ok", "checks": {}})
        self.assertEqual(hang, {"mode": "hang", "status": "incomplete", "reason": "timeout"})
        self.assertEqual(crash, {"mode": "crash", "status": "incomplete", "reason": "crashed: SEGV"})
        self.assertEqual(late, {"mode": "late-crash", "status": "incomplete", "reason": "crashed: SEGV"})
        self.assertEqual(silent, {"mode": "silent", "status": "incomplete", "reason": "no report: exit 7"})
        self.assertEqual(server["mode"], "server")
        self.assertIs(server["alive"], True)
        self.assertEqual(server["hits"], [{"origin": "A", "method": "GET", "path": "/selftest/index.html"}])
        self.assertEqual(sorted(os.listdir(self.dir)), ["fake probe", "probe-a", "probe-b"])

    def ran_legs(self):
        with open(self.legs) as f:
            return [line.split() for line in f]

    def test_storage_runs_both_bundles_in_turn_and_prints_one_line(self):
        line, _ = self.run_probes("storage")
        self.assertEqual(line, {"mode": "storage", "status": "ok", "checks": {"reread-a": {"value": 1}}})
        ran = self.ran_legs()
        self.assertEqual([leg[:2] for leg in ran], [["probe-a", "write-a"], ["probe-b", "read-b"],
                                                    ["probe-a", "reread-a"]])
        self.assertEqual(len(set(leg[2] for leg in ran)), 1)  # one origin for all three

    def test_storage_stops_at_a_leg_that_did_not_finish(self):
        for leg, legs in (("write-a", 1), ("read-b", 2), ("reread-a", 3)):
            line, _ = self.run_probes("storage", fail="crash:" + leg)
            self.assertEqual(line, {"mode": "storage", "status": "incomplete",
                                    "reason": "crashed: SEGV (leg %s)" % leg})
            self.assertEqual(len(self.ran_legs()), legs)
            os.remove(self.legs)
        # a leg's own reason stays as it is, which verify.py --unfinished reads
        line, _ = self.run_probes("storage", fail="incomplete:read-b")
        self.assertEqual(line, {"mode": "storage", "status": "incomplete", "reason": "page did not load", "checks": {}})
        self.assertEqual(len(self.ran_legs()), 2)

    def test_storage_without_both_bundles_is_incomplete(self):
        os.remove(self.bundles[1])
        line, _ = self.run_probes("storage")
        self.assertEqual(line["status"], "incomplete")
        self.assertIn("no probe bundle", line["reason"])
        self.assertFalse(os.path.exists(self.legs))

    def test_a_server_that_died_is_not_alive(self):
        # PYTHON stands for the interpreter that runs server.py, so it can leave the server's pid behind
        python = os.path.join(self.dir, "python")
        with open(python, "w") as f:
            f.write('#!/bin/sh\necho $$ > "$SERVER_PID"\nexec "%s" "$@"\n' % sys.executable)
        os.chmod(python, 0o755)
        _, server = self.run_probes("kill-server", python=python)
        self.assertIs(server["alive"], False)


if __name__ == "__main__":
    unittest.main()
