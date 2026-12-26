# platform: host-agnostic -- the windows, the clock and the ending of a process are all stand-ins, so that nothing here closes
#           anything; run under python3 and, where there is one, Python 2.7, which the guest has
# spec: electron/tests/probes/guest_dialogs.py -- a dialog left by what ran before is cleared, or named and the run stopped; a
#       check that cannot look stops nothing
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
PYTHONS = [sys.executable] + [p for p in ("/usr/bin/python2.7",) if os.path.exists(p)]

# $SCREENS is a list of what each look at the screen finds; the last goes on. "error" is a look that fails
DRIVER = """import json, os, sys
sys.path.insert(0, %r)
import guest_dialogs as dialogs
screens, ended = json.loads(os.environ["SCREENS"]), []
class Clock(object):
    now = 0.0
    def time(self): return self.now
    def sleep(self, seconds): self.now += seconds
def windows():
    seen = screens.pop(0) if len(screens) > 1 else screens[0]
    if seen == "error": raise ValueError(u"isn\\u2019t there")
    return seen
def end(pid, hard):
    print("END %%d %%s" %% (pid, "KILL" if hard else "TERM"))
dialogs.time, dialogs.windows, dialogs.end = Clock(), windows, end
raise SystemExit(dialogs.main(sys.argv[1:]))
""" % HERE


def window(owner, pid, name=None, layer=0):
    return {"kCGWindowOwnerName": owner, "kCGWindowOwnerPID": pid, "kCGWindowName": name, "kCGWindowLayer": layer,
            "kCGWindowBounds": {"X": 430, "Y": 144, "Width": 420, "Height": 220}}


DESKTOP = [window("Window Server", 90, "Menubar", 24), window("Dock", 200), window("Finder", 201), window("SystemUIServer", 202, layer=25)]
DIALOG = window("UserNotificationCenter", 300, layer=8)


class DialogsTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-dialogs.")
        self.addCleanup(shutil.rmtree, self.dir)
        self.driver, self.marker = os.path.join(self.dir, "driver.py"), os.path.join(self.dir, "marker")
        for path, text in ((self.driver, DRIVER), (self.marker, "#!/bin/sh\n")):
            with open(path, "w") as out:
                out.write(text)
            os.chmod(path, 0o755)

    def look(self, *screens, **env):
        return self.run_it([], *screens, **env)

    def run_it(self, arguments, *screens, **env):
        """(exit status, what it said, what it ended), the same under each Python."""
        found = []
        for python in PYTHONS:
            p = subprocess.Popen([python, "-B", self.driver] + arguments, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                 env=dict(dict(os.environ, SCREENS=json.dumps(screens), GUEST_MARKER=self.marker,
                                               RECAULK_ELECTRON_PROBES="true"), **env))
            out, err = p.communicate()
            self.assertEqual(err, b"")
            lines = out.decode("ascii").splitlines()
            found.append((p.returncode, [l[len("guest-dialogs: "):] for l in lines if l.startswith("guest-dialogs: ")],
                          [l for l in lines if l.startswith("END ")]))
        # but for how each writes an exception
        self.assertEqual(*[(code, [l.split("goes on: ")[0] for l in said], ended) for code, said, ended in (found[0], found[-1])])
        return found[0]

    def test_a_list_ends_nothing(self):
        code, said, ended = self.run_it(["--list"], DESKTOP + [DIALOG, window("TextEdit", 9, "Untitled")])
        self.assertEqual((code, ended), (0, []))
        self.assertEqual(said, ["a dialog of UserNotificationCenter (PID 300) at 430,144, 420 by 220, layer 8, with no title",
                                "on screen: TextEdit (PID 9) at 430,144, 420 by 220, layer 0, titled Untitled"])
        self.assertEqual(self.run_it(["--list"], DESKTOP), (0, ["no dialog is on screen"], []))
        self.assertTrue(self.run_it(["--list"], "error")[1][0].startswith("could not tell whether a dialog is on screen"))

    def test_an_empty_desktop(self):
        self.assertEqual(self.look(DESKTOP), (0, ["no dialog is on screen"], []))

    def test_a_dialog_is_named_and_cleared(self):
        code, said, ended = self.look(DESKTOP + [DIALOG], DESKTOP)
        self.assertEqual((code, ended), (0, ["END 300 TERM"]))
        self.assertEqual(said, ["found a dialog of UserNotificationCenter (PID 300) at 430,144, 420 by 220, layer 8, with no title",
                                "told UserNotificationCenter (PID 300) to end", "no dialog is on screen any more"])

    def test_one_that_comes_back_at_once_is_not_taken_for_cleared(self):
        # the system starts the owner again for the next alert that waits
        again = window("UserNotificationCenter", 301, layer=8)
        code, said, ended = self.look(DESKTOP + [DIALOG], DESKTOP, DESKTOP + [again], DESKTOP)
        self.assertEqual((code, ended), (0, ["END 300 TERM", "END 301 TERM"]))
        self.assertEqual(said[-1], "no dialog is on screen any more")

    def test_one_that_stays_stops_the_run(self):
        code, said, ended = self.look(DESKTOP + [window("SecurityAgent", 7, u"isn\u2019t")])
        self.assertEqual(code, 3)
        self.assertEqual(ended[:2], ["END 7 TERM", "END 7 KILL"])
        self.assertLess(len(ended), 20)
        self.assertEqual(said[-1], "a dialog could not be cleared: SecurityAgent (PID 7) at 430,144, 420 by 220, layer 0, titled isn\\u2019t")
        # found once, however often it is looked at
        self.assertEqual(len([l for l in said if l.startswith("found ")]), 1)

    def test_a_window_of_a_program_it_does_not_know_is_told_and_left_alone(self):
        code, said, ended = self.look(DESKTOP + [window("TextEdit", 9, "Untitled")])
        self.assertEqual((code, ended), (0, []))
        self.assertEqual(said, ["also on screen, and left alone: TextEdit (PID 9) at 430,144, 420 by 220, layer 0, titled Untitled",
                                "no dialog is on screen"])

    def test_a_check_that_cannot_look_stops_nothing(self):
        for screens in (["error"], [None], [[]], [[{}]], [DESKTOP + [DIALOG], "error"]):
            code, said, _ = self.look(*screens)
            self.assertEqual(code, 0, screens)
            self.assertTrue(said[-1].startswith("could not tell whether a dialog is on screen, so the run goes on: "), said)

    def test_it_ends_nothing_outside_a_disposable_guest(self):
        for env in ({"GUEST_MARKER": os.path.join(self.dir, "none")}, {"RECAULK_ELECTRON_PROBES": "false"}):
            code, said, ended = self.look(DESKTOP + [DIALOG], **env)
            self.assertEqual((code, ended), (0, []))
            self.assertEqual(said, ["not a disposable guest that was asked for probes, so nothing was looked at"])


if __name__ == "__main__":
    unittest.main()
