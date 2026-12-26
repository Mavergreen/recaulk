# platform: host-agnostic
# spec: run-probes.sh -- every mode gets exactly one ELECTRON-PROBE line, and a probe that hangs, crashes or
#       writes nothing is reported incomplete; a fake probe stands in for wkprobe (WKPROBE)
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
RUN = os.path.join(HERE, "run-probes.sh")
IDS = ("dev.mavergreen.recaulk.probe.a", "dev.mavergreen.recaulk.probe.b")

# spec: tests/no-crash-reports.sh -- 139 is what wait gives run-probes.sh for a probe that SEGV ended
FAKE = """#!/bin/sh
mode= a= out= leg= state=
while [ $# -gt 0 ]; do
  case "$1" in --mode) mode=$2 ;; --origin-a) a=$2 ;; --out) out=$2 ;; --leg) leg=$2 ;; --state) state=$2 ;; esac
  shift 2
done
case "$mode" in
  storage|storage-*) echo "${0##*/} $leg $a" >> "$LEGS"
        [ -d "$state" ] || exit 8
        jar="$HOME/Library/Cookies/Cookies.binarycookies"
        case $leg in
          write-a) mkdir -p "$HOME/Library/Cookies" "$HOME/Library/WebKit/$A_ID" "$HOME/Library/Caches/$A_ID" "$PROBE_USER_TEMP/$A_ID" \
                     "$HOME/Library/Application Support/$A_ID" "$PROBE_USER_TEMP/com.apple.WebKit.Networking+$A_ID" \
                     "$PROBE_USER_CACHE/com.apple.WebKit.WebContent+$A_ID" "$PROBE_USER_CACHE/$A_ID"
                   echo recaulk_probe > "$jar" ;;
          read-b) mkdir -p "$HOME/Library/WebKit/$B_ID" "$HOME/Library/Caches/$B_ID" "$PROBE_USER_TEMP/$B_ID" \
                    "$PROBE_USER_TEMP/com.apple.WebKit.WebContent+$B_ID" "$PROBE_USER_CACHE/com.apple.WebKit.Networking+$B_ID" ;;
          clean) [ "$FAIL_LEG" = "crash:clean" ] || [ -n "$JAR_KEEPS" ] || [ ! -f "$jar" ] || : > "$jar" ;;
        esac
        case "$FAIL_LEG" in
          "crash:$leg") exit 139 ;;
          "incomplete:$leg") printf '{"mode":"'"$mode"'","status":"incomplete","reason":"page did not load","checks":{}}' > "$out" ;;
          *) printf '{"mode":"'"$mode"'","status":"ok","checks":{"%s":{"value":1}}}' "$leg" > "$out" ;;
        esac ;;
  good) "$PYTHON" -c 'import sys
try:
    from urllib2 import urlopen
except ImportError:
    from urllib.request import urlopen
urlopen(sys.argv[1] + "/selftest/index.html").read()' "$a" || exit 3
        printf '{"mode":"good","status":"ok","checks":{}}' > "$out" ;;
  hang) exec sleep 30 ;;
  interrupted) echo $$ > "$PROBE_PID"; kill -TERM $PPID; exec sleep 30 >/dev/null 2>&1 ;;
  crash) exit 139 ;;
  late-crash) printf '{"mode":"late-crash","status":"ok","checks":{}}' > "$out"; exit 139 ;;
  silent) exit 7 ;;
  marked) : > "${out%/*}/killed"; exit 7 ;;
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
        self.home = os.path.join(self.dir, "home")
        self.usertemp = os.path.join(self.dir, "usertemp")
        self.usercache = os.path.join(self.dir, "usercache")

    def tearDown(self):
        shutil.rmtree(self.dir)

    def run_probes(self, *modes, **how):
        env = dict(os.environ, WKPROBE=self.fake, PYTHON=how.get("python", sys.executable),
                   SERVER_PID=os.path.join(self.dir, "server-pid"), PROBE_WATCHDOG="3",
                   TMPDIR=self.dir, PYTHONDONTWRITEBYTECODE="1", WKPROBE_A=self.bundles[0],
                   WKPROBE_B=self.bundles[1], LEGS=self.legs, FAIL_LEG=how.get("fail", ":"),
                   HOME=self.home, PROBE_USER_TEMP=self.usertemp,
                   PROBE_USER_CACHE=self.usercache, PROBE_PID=os.path.join(self.dir, "probe-pid"), JAR_KEEPS=how.get("jar_keeps", ""),
                   A_ID=IDS[0], B_ID=IDS[1])
        sh = ["sh", RUN]
        if "reused_pid" in how:
            env["PROBE_WATCHDOG"] = how["reused_pid"]
            env["KILLS"] = os.path.join(self.dir, "kills")
            # every TERM to the watchdog goes nowhere, and the probe's PID answers kill -0 after it is reaped, as
            # a PID the system gave another process would
            sh = ["sh", "-c", 'kill() { case $1 in -0) return 0 ;; -9) echo "$*" >> "$KILLS"; command kill "$@" ;; '
                  '-*) command kill "$@" ;; *) [ "$1" != "$server" ] || command kill "$@" ;; esac; }; . "$0"', RUN]
        if "lost_term" in how:
            env["PROBE_WATCHDOG"] = how["lost_term"]
            # every TERM the script sends, but the server's, goes nowhere
            sh = ["sh", "-c", 'kill() { case $1 in -*) command kill "$@" ;; *) [ "$1" != "$server" ] || '
                  'command kill "$@" ;; esac; }; . "$0"', RUN]
        out = subprocess.check_output(sh + list(modes), env=env, universal_newlines=True, stderr=subprocess.PIPE)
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

    def test_a_probe_that_exits_on_its_own_is_never_a_timeout(self):
        # spec: run-probes.sh run_one -- a TERM sent to a subshell just forked can be lost, so the watchdog must
        #       end without it, well before PROBE_WATCHDOG
        start = time.time()
        silent, _ = self.run_probes("silent", lost_term="30")
        self.assertEqual(silent["reason"], "no report: exit 7")
        self.assertLess(time.time() - start, 15)
        # the watchdog's mark alone does not say it killed the probe
        marked, _ = self.run_probes("marked")
        self.assertEqual(marked["reason"], "no report: exit 7")

    def left_behind(self):
        """Every path under the fake home and the user temp and cache directories."""
        return sorted(os.path.relpath(os.path.join(top, name), self.dir)
                      for root in (self.home, self.usertemp, self.usercache)
                      for top, dirs, files in os.walk(root) for name in dirs + files)

    def plant_neighbours(self):
        for path in ("home/Library/WebKit/other", "home/Library/Caches/dev.mavergreen.recaulk.probe.c",
                     "home/Library/Preferences/" + IDS[0], "usertemp/other", "home/Library/Application Support/other",
                     "usercache/com.apple.WebKit.Networking+com.apple.Safari"):
            os.makedirs(os.path.join(self.dir, path))
        return self.left_behind()

    def assert_only_neighbours_and_the_jar_are_left(self, before):
        jar = "home/Library/Cookies"
        self.assertEqual([p for p in self.left_behind() if not p.startswith(jar)],
                         [p for p in before if not p.startswith(jar)])

    def test_storage_runs_both_bundles_in_turn_cleans_and_prints_one_line(self):
        before = self.plant_neighbours()
        line, _ = self.run_probes("storage")
        self.assertEqual(line, {"mode": "storage", "status": "ok", "cleaned": True, "left": [],
                                "checks": {"reread-a": {"value": 1}}})
        ran = self.ran_legs()
        self.assertEqual([leg[:2] for leg in ran], [["probe-a", "write-a"], ["probe-b", "read-b"],
                                                    ["probe-a", "reread-a"], ["probe-a", "clean"]])
        self.assertEqual(len(set(leg[2] for leg in ran)), 1)  # one origin for all
        self.assert_only_neighbours_and_the_jar_are_left(before)

    def test_storage_cleans_after_a_leg_that_did_not_finish(self):
        for leg, legs in (("write-a", 1), ("read-b", 2), ("reread-a", 3)):
            line, _ = self.run_probes("storage", fail="crash:" + leg)
            self.assertEqual(line, {"mode": "storage", "status": "incomplete", "cleaned": True, "left": [],
                                    "reason": "crashed: SEGV (leg %s)" % leg})
            self.assertEqual([ran[1] for ran in self.ran_legs()][legs:], ["clean"])
            self.assertFalse([p for p in self.left_behind() if "recaulk.probe" in p])
            os.remove(self.legs)
        # a leg's own reason stays as it is, which verify.py --unfinished reads
        line, _ = self.run_probes("storage", fail="incomplete:read-b")
        self.assertEqual(line, {"mode": "storage", "status": "incomplete", "cleaned": True, "left": [],
                                "reason": "page did not load", "leg": "read-b", "checks": {}})
        self.assertEqual([ran[1] for ran in self.ran_legs()], ["write-a", "read-b", "clean"])

    def test_storage_says_what_it_could_not_clean(self):
        jar = "~/Library/Cookies/Cookies.binarycookies"
        line, _ = self.run_probes("storage", jar_keeps="1")
        self.assertEqual((line["status"], line["cleaned"], line["left"]), ("ok", False, [jar]))
        line, _ = self.run_probes("storage", fail="crash:clean")
        self.assertEqual((line["status"], line["cleaned"]), ("ok", False))
        self.assertEqual(line["left"], ["the clean leg did not finish: crashed: SEGV", jar])
        # the bundles' directories are removed all the same
        self.assertFalse([p for p in self.left_behind() if "recaulk.probe" in p])

    def test_a_directory_that_cannot_be_removed_costs_no_line(self):
        # rm refuses bundle A's WebKit directory, as it would one it may not write
        bin = os.path.join(self.dir, "bin")
        os.mkdir(bin)
        with open(os.path.join(bin, "rm"), "w") as f:
            f.write('#!/bin/sh\ncase "$*" in *Library/WebKit/%s) exit 1 ;; esac\nexec /bin/rm "$@"\n' % IDS[0])
        os.chmod(os.path.join(bin, "rm"), 0o755)
        path = os.environ["PATH"]
        os.environ["PATH"] = bin + os.pathsep + path
        try:
            line, server = self.run_probes("storage")
        finally:
            os.environ["PATH"] = path
        self.assertEqual((line["status"], line["cleaned"], line["left"]),
                         ("ok", False, ["~/Library/WebKit/" + IDS[0]]))
        self.assertEqual(server["mode"], "server")

    def test_storage_cleans_when_the_run_is_interrupted(self):
        with open(self.bundles[1], "w") as f:  # read-b stands still while run-probes.sh is terminated
            f.write('#!/bin/sh\nmkdir -p "$HOME/Library/WebKit/$B_ID"\nkill -TERM $PPID\nexec sleep 30\n')
        self.assertRaises(subprocess.CalledProcessError, self.run_probes, "storage")
        self.assertEqual([ran[1] for ran in self.ran_legs()], ["write-a", "clean"])
        self.assertFalse([p for p in self.left_behind() if "recaulk.probe" in p])

    def test_the_alternative_stores_run_and_clean_as_storage_does(self):
        for mode in ("storage-named", "storage-identified"):
            line, _ = self.run_probes(mode)
            self.assertEqual(line, {"mode": mode, "status": "ok", "cleaned": True, "left": [],
                                    "checks": {"reread-a": {"value": 1}}})
            self.assertEqual([ran[:2] for ran in self.ran_legs()],
                             [["probe-a", "write-a"], ["probe-b", "read-b"], ["probe-a", "reread-a"],
                              ["probe-a", "clean"]])
            self.assertFalse([p for p in self.left_behind() if "recaulk.probe" in p])
            os.remove(self.legs)
            line, _ = self.run_probes(mode, fail="crash:read-b")
            self.assertEqual(line, {"mode": mode, "status": "incomplete", "cleaned": True, "left": [],
                                    "reason": "crashed: SEGV (leg read-b)"})
            self.assertEqual([ran[1] for ran in self.ran_legs()], ["write-a", "read-b", "clean"])
            os.remove(self.legs)

    def test_a_probe_cookie_in_any_jar_is_reported(self):
        os.makedirs(os.path.join(self.home, "Library", "Cookies"))
        with open(os.path.join(self.home, "Library", "Cookies", "other.binarycookies"), "w") as f:
            f.write("recaulk_probe_identified")
        line, _ = self.run_probes("storage-identified")
        self.assertEqual((line["cleaned"], line["left"]), (False, ["~/Library/Cookies/other.binarycookies"]))
        self.assertTrue(os.path.exists(os.path.join(self.home, "Library", "Cookies", "other.binarycookies")))

    def test_an_interrupted_mode_leaves_no_probe_running(self):
        self.assertRaises(subprocess.CalledProcessError, self.run_probes, "interrupted")
        with open(os.path.join(self.dir, "probe-pid")) as f:
            pid = int(f.read())
        time.sleep(0.5)
        try:
            os.kill(pid, 0)
            alive = True
        except OSError:
            alive = False
        if alive:
            os.kill(pid, 9)
        self.assertFalse(alive, "the probe outlived run-probes.sh")

    def test_the_watchdog_never_kills_a_reaped_probe_by_its_pid(self):
        silent, _ = self.run_probes("silent", reused_pid="2")
        self.assertEqual(silent["reason"], "no report: exit 7")
        time.sleep(3)
        self.assertFalse(os.path.exists(os.path.join(self.dir, "kills")), "the watchdog sent kill -9 to a reaped PID")

    def test_storage_without_both_bundles_is_incomplete(self):
        os.remove(self.bundles[1])
        line, _ = self.run_probes("storage")
        self.assertEqual(line["status"], "incomplete")
        self.assertIn("no probe bundle", line["reason"])
        self.assertEqual([ran[1] for ran in self.ran_legs()], ["clean"])

    def ran_legs(self):
        with open(self.legs) as f:
            return [line.split() for line in f]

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
