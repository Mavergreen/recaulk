#!/usr/bin/env python3
# platform: macOS-only -- the disposable 10.9.5 CI guest, in its Aqua session, under /usr/bin/python 2.7 and its own PyObjC
# spec: electron/tests/probes/guest-run.sh -- run before any lane: a dialog that something before it left covers what the lanes
#       measure and take pictures of
"""usage: guest_dialogs.py [--list]

Names every dialog on screen that the system put there, ends the program that shows it, and looks again. Exits 0 when none is
left, 3 when one is, and 0, saying so, when it cannot look: that must not waste a run. With --list it only names the dialogs and
the windows of other programs, and exits 0. It ends nothing unless
RECAULK_ELECTRON_PROBES is true and GUEST_MARKER is there, as for guest-run.sh.

In G1 (run 51867871824) the screen before the first pass showed kextd's "Kernel extension is not from an identified developer",
for the kext tests/kext-runtime-test.sh had loaded. kextd holds that text and calls CFUserNotificationCreate; the alerts that
makes are drawn by UserNotificationCenter.app, which launchd starts for them (com.apple.UserNotificationCenterAgent). In the
guest, that its windows are listed under that name, that ending it closes them, and that kextd does not then ask again, are
UNVERIFIED.
"""
from __future__ import print_function

import os
import subprocess
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import verify  # noqa: E402

# who shows the system's alerts: CFUserNotification's, launch services' and Gatekeeper's, a password's, a crash's
ALERTS = ("UserNotificationCenter", "CoreServicesUIAgent", "SecurityAgent", "Problem Reporter")
# platform: the owners of what is on this family's 10.9 desktop with nothing open, and Spotlight's and Notification Center's
DESKTOP = ("Window Server", "Dock", "Finder", "SystemUIServer", "loginwindow", "Spotlight", "Notification Center",
           "NotificationCenter")
LIMIT = 15  # seconds it goes on ending what comes back
QUIET = 3   # seconds without one after which they are gone: the system may show the next that waits


def say(text):
    print("guest-dialogs: %s" % verify.ascii_only(text))
    sys.stdout.flush()


def windows():
    """What the window server lists as on screen."""
    import Quartz
    return Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionOnScreenOnly, Quartz.kCGNullWindowID)


def end(pid, hard):
    # SecurityAgent is not this user's
    subprocess.call(["sudo", "-n", "/bin/kill", "-KILL" if hard else "-TERM", str(int(pid))])


def look():
    """({PID: a dialog's words}, [the words of each window that is neither a dialog nor the desktop's])."""
    listed = [(one.get("kCGWindowOwnerName"), one) for one in windows() or ()]
    if "Window Server" not in [owner for owner, _ in listed]:
        raise ValueError("the window server listed %d windows and none of its own" % len(listed))
    dialogs, others = {}, []
    for owner, one in listed:
        if owner in DESKTOP:
            continue
        at, pid, title = one.get("kCGWindowBounds") or {}, int(one["kCGWindowOwnerPID"]), one.get("kCGWindowName")
        words = "%s (PID %d) at %d,%d, %d by %d, layer %d, %s" % (
            (owner, pid) + tuple(at.get(name, -1) for name in ("X", "Y", "Width", "Height")) +
            (one.get("kCGWindowLayer", 0), "titled %s" % title if title else "with no title"))
        if owner in ALERTS:
            dialogs[pid] = words
        else:
            others.append(words)
    return dialogs, others


def clear():
    """Whether no dialog is left."""
    dialogs, others = look()
    for words in others:
        say("also on screen, and left alone: %s" % words)
    if not dialogs:
        say("no dialog is on screen")
        return True
    began = gone = time.time()
    ended = set()
    while True:
        now = time.time()
        for pid in sorted(dialogs):
            gone = now
            if pid not in ended:
                say("found a dialog of %s" % dialogs[pid])
        if now - gone >= QUIET:
            say("no dialog is on screen any more")
            return True
        if dialogs and now - began >= LIMIT:
            say("a dialog could not be cleared: %s" % "; ".join(dialogs[pid] for pid in sorted(dialogs)))
            return False
        for pid in sorted(dialogs):
            end(pid, pid in ended)
            if pid not in ended:
                say("told %s) to end" % dialogs[pid].split(")")[0])
            ended.add(pid)
        time.sleep(1)
        dialogs, _ = look()


def tell():
    dialogs, others = look()
    for pid in sorted(dialogs):
        say("a dialog of %s" % dialogs[pid])
    for words in others:
        say("on screen: %s" % words)
    if not dialogs:
        say("no dialog is on screen")


def main(arguments):
    if arguments not in ([], ["--list"]):
        sys.exit(__doc__)
    marker = os.environ.get("GUEST_MARKER", "/usr/local/sbin/guest-macosx-shutdown")
    if not os.access(marker, os.X_OK) or os.environ.get("RECAULK_ELECTRON_PROBES") != "true":
        say("not a disposable guest that was asked for probes, so nothing was looked at")
        return 0
    try:
        if arguments:
            tell()
            return 0
        return 0 if clear() else 3
    except Exception as error:
        say("could not tell whether a dialog is on screen, so the run goes on: %r" % error)
        return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
