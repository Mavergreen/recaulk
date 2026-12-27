# platform: host-agnostic -- stubs stand for every command that would make a user, restart a guest or reach one
# spec: guest-fresh-user.sh, runner-fresh-user.sh, fresh_user.py -- the job makes one standard user, restarts the guest logged in as
#       it and runs the lanes as it; whatever fails on the way is told, and nothing falls back to the guest's own user
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import fresh_user  # noqa: E402

LOGGED = '#!/bin/sh\necho "%s $*" >> "$LOG"\n%s\n'


class Case(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-fresh-user.")
        self.addCleanup(shutil.rmtree, self.dir)
        self.log = os.path.join(self.dir, "log")
        self.bin = os.path.join(self.dir, "bin")
        os.mkdir(self.bin)
        self.env = dict(os.environ, LOG=self.log, PATH=self.bin + os.pathsep + os.environ["PATH"], PYTHON=sys.executable,
                        RECAULK_ELECTRON_PROBES="true", GUEST_MARKER=self.write("marker", "#!/bin/sh\n"))

    def write(self, name, text):
        path = os.path.join(self.dir, name)
        with open(path, "w") as out:
            out.write(text)
        os.chmod(path, 0o755)
        return path

    def stub(self, name, body="exit 0"):
        self.write(os.path.join("bin", name), LOGGED % (name, body))

    def run_it(self, *command, **env):
        self.write("log", "")
        p = subprocess.Popen(list(command), cwd=self.dir, env=dict(self.env, **env), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             universal_newlines=True)
        out = p.communicate()[0]
        with open(self.log) as log:
            return p.returncode, out, log.read().splitlines()


class MakeTest(Case):
    def setUp(self):
        Case.setUp(self)
        for name in ("dscl", "mkdir", "chown", "tee"):
            self.stub(name, "cat > /dev/null" if name == "tee" else '[ -z "${BREAK:-}" ] || case "$*" in *"$BREAK"*) exit 9 ;; esac\n'
                      '[ "$2" != -search ] || printf "%s" "${TAKEN:-}"')
        self.stub("sudo", '[ "$1" != -n ] || shift\nexec "$@"')
        self.stub("id", 'exit "${EXISTS:-1}"')
        self.aqua = self.write("guest-aqua.sh", 'echo "guest-aqua $*" >> "$LOG"\nexit "${AQUA_STATUS:-0}"\n')

    def make(self, **env):
        return self.run_it("sh", os.path.join(HERE, "guest-fresh-user.sh"), "make", self.aqua, **env)

    def test_it_makes_a_standard_user_and_its_login(self):
        code, out, log = self.make()
        self.assertEqual(code, 0, out)
        did = [line[len("sudo -n "):] for line in log if line.startswith("sudo ")]
        self.assertEqual(did.pop(0), "dscl . -search /Users UniqueID 791")
        user = "/Users/" + fresh_user.NAME
        self.assertEqual(did, ["dscl . -create " + user] + ["dscl . -create %s %s" % (user, one) for one in (
            "UniqueID 791", "PrimaryGroupID 20", "UserShell /bin/bash", "RealName Fresh Probe", "NFSHomeDirectory " + user)] + [
                "mkdir -m 700 " + user, "chown freshprobe:staff " + user, "sh %s freshprobe" % self.aqua, "tee " + fresh_user.MADE])
        self.assertIn("guest-aqua freshprobe", log)

    def test_whatever_fails_ends_it_and_says_so(self):
        for env, why in ((dict(EXISTS="0"), "there is a freshprobe already"), (dict(TAKEN="x UniqueID = (791)"), "uid 791 is taken"),
                         (dict(BREAK="UserShell"), "making the user failed"), (dict(BREAK="-m 700"), "making its home failed"),
                         (dict(AQUA_STATUS="4"), "guest-aqua.sh failed")):
            code, out, log = self.make(**env)
            self.assertEqual(code, 1, env)
            self.assertIn(why, out)
            self.assertFalse([line for line in log if line.startswith("tee ")], env)

    def test_it_makes_nothing_outside_a_disposable_guest(self):
        for env in (dict(GUEST_MARKER="/absent"), dict(RECAULK_ELECTRON_PROBES="false"), dict(RECAULK_ELECTRON_PROBES="")):
            code, out, log = self.make(**env)
            self.assertEqual((code, log), (1, []), out)
            self.assertIn("so nothing was changed", out)


class RunnerTest(Case):
    """runner-fresh-user.sh, with an ssh that plays the guest."""

    SSH = r'''
for last; do :; done
case "$last" in
  *"guest-fresh-user.sh make "*) exit "${MAKE_STATUS:-0}" ;;
  *guest-macosx-shutdown*) echo 1 > "$BOOTED"; exit 255 ;;
  *kern.boottime*) if [ -s "$BOOTED" ] && [ -z "${NO_BOOT:-}" ]; then echo later; else echo sooner; fi ;;
  *--check*) [ -z "${NO_LOGIN:-}" ] && echo "Aqua Dock Finder" || { echo "no loginwindow"; exit 1; } ;;
  *guest-lanes.sh*) echo "electron judge: PASS"; exit "${LANES_STATUS:-0}" ;;
esac'''

    def setUp(self):
        Case.setUp(self)
        self.stub("ssh", self.SSH)
        self.stub("timeout", 'shift\nexec "$@"')
        self.env.update(BOOTED=os.path.join(self.dir, "booted"), GITHUB_WORKSPACE="/home/runner/work/x", FRESH_EVERY="0", FRESH_BOOT="1",
                        FRESH_LOGIN="1")

    def go(self, **env):
        self.write("booted", "")
        return self.run_it("sh", os.path.join(HERE, "runner-fresh-user.sh"), "electron-probes/probes", "electron-probe-inputs", **env)

    def test_it_makes_the_user_restarts_waits_and_runs_the_lanes(self):
        code, out, log = self.go()
        self.assertEqual(code, 0, out)
        calls = [line for line in log if line.startswith("ssh ")]
        order = [n for want in ("guest-fresh-user.sh make electron-probe-inputs/guest-aqua.sh", "guest-macosx-shutdown -r", "--check", "guest-lanes.sh electron-probe-inputs")
                 for n in [[i for i, line in enumerate(calls) if want in line][0]]]
        self.assertEqual(order, sorted(order))
        self.assertIn("cd /home/runner/work/x && RECAULK_ELECTRON_PROBES=true RECAULK_FRESH_LANE=true sh electron-probes/probes/guest-lanes.sh electron-probe-inputs", calls[-1])
        self.assertEqual(out.splitlines()[-1], "electron judge: PASS")

    def test_what_fails_on_the_way_is_incomplete_and_runs_nothing(self):
        for env, why in ((dict(MAKE_STATUS="1"), "guest-fresh-user.sh exited 1"), (dict(NO_BOOT="1"), "the guest did not come back"),
                         (dict(NO_LOGIN="1"), "no Aqua session: no loginwindow")):
            code, out, log = self.go(**env)
            self.assertEqual(code, 1, env)
            self.assertEqual(out.splitlines()[-1], "electron judge: INCOMPLETE")
            self.assertTrue([line for line in out.splitlines() if line.startswith("electron judge: fresh-user: INCOMPLETE " + why)], out)
            self.assertFalse([line for line in log if "guest-lanes.sh" in line])

    def test_the_lanes_status_is_the_steps(self):
        self.assertEqual(self.go(LANES_STATUS="1")[0], 1)


class LookTest(unittest.TestCase):
    def test_missing_admin_group_and_console_cannot_qualify_a_user(self):
        from unittest import mock
        import pwd
        name = fresh_user.NAME
        with mock.patch('pwd.getpwuid', return_value=pwd.struct_passwd((name, '*', 502, 20, '', '/Users/' + name, ''))), \
                mock.patch('os.getgroups', return_value=[]), mock.patch('grp.getgrgid', side_effect=KeyError), \
                mock.patch('os.stat', side_effect=OSError):
            report = fresh_user.look()
        self.assertIsNone(report['admin'])
        self.assertIsNone(report['console'])
        report.update(made_by_this_run=True, session='Aqua', console=name, webkit_before=None)
        self.assertTrue(fresh_user.judge([report]).startswith('INCOMPLETE'))
        report.update(admin=False, console=None)
        self.assertTrue(fresh_user.judge([report]).startswith('INCOMPLETE'))
        report.update(console=name)
        self.assertTrue(fresh_user.judge([report]).startswith('PASS'))

    def test_this_machine_is_told_from_the_guest(self):
        # it only looks; on any machine that is not the guest the user is another
        report = fresh_user.look()
        self.assertEqual(set(report) - {"mode"}, {"user", "uid", "home", "made_by_this_run", "admin", "console", "session", "webkit_before"})
        self.assertTrue(fresh_user.judge([json.loads(json.dumps(report))]).startswith("INCOMPLETE the probes ran as "))


if __name__ == "__main__":
    unittest.main()
