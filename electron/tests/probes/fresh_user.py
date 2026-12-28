#!/usr/bin/env python3
# platform: host-agnostic -- judged anywhere; what it looks at is the disposable 10.9.5 CI guest's, under /usr/bin/python 2.7
# spec: electron/tests/probes/guest-fresh-user.sh -- the user the runs that keep something need: one that this job made, standard,
#       logged in to the Aqua session, with nothing of WebKit's in its home. There is no falling back to the guest's own user
"""usage: fresh_user.py name    the user's name
       fresh_user.py look    in that user's Aqua session: prints an ELECTRON-PROBE line of mode fresh-user, then
                             "fresh-user: PASS ..." or "fresh-user: INCOMPLETE ...", and exits 0 only on PASS
"""
from __future__ import print_function

import json
import os
import subprocess
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import verify  # noqa: E402

NAME = "freshprobe"
MADE = os.environ.get("FRESH_USER_MADE", "/private/var/db/recaulk-fresh-user")  # guest-fresh-user.sh writes the name here once it made it
ADMIN = 80                      # platform: 10.9's group admin


def judge(found):
    """The verdict on FOUND, the reports of mode fresh-user in a log."""
    wrong = verify.not_once(found)
    if wrong:
        return wrong
    one = found[0]
    try:
        doubts = [words for held, words in (
            (one["user"] == NAME, "the probes ran as %s" % one["user"]),
            (one["made_by_this_run"] is True, "%s was not made by this run" % one["user"]),
            (one["admin"] is False, "unknown admin status" if one["admin"] is None else "%s is an administrator" % one["user"]),
            (type(one["uid"]) is int and one["uid"] > 500, "the uid is %s" % one["uid"]),
            (one["home"] == "/Users/%s" % NAME, "the home is %s" % one["home"]),
            (one["session"] == "Aqua", "the session is %s" % one["session"]),
            (one["console"] == NAME, "the console is %s's" % one["console"]),
            (one["webkit_before"] is None, "WebKit had kept something there: %s" % one["webkit_before"])) if not held]
    except KeyError as missing:
        return "INCOMPLETE its report has no %s" % missing
    if doubts:
        return "INCOMPLETE %s" % "; ".join(doubts)
    return "PASS %s, uid %d, standard, made by this run and logged in to Aqua" % (NAME, one["uid"])


def look():
    import grp
    import pwd
    me = pwd.getpwuid(os.getuid())
    try:
        with open(MADE) as made:
            made_it = made.read().strip() == me.pw_name
    except EnvironmentError:
        made_it = False
    kept = os.path.join(me.pw_dir, "Library", "WebKit")
    try:
        session = subprocess.Popen(["/bin/launchctl", "managername"], stdout=subprocess.PIPE).communicate()[0].decode("ascii", "replace").strip()
    except OSError as error:
        session = "unknown: %s" % error
    # A build host can lack both. Only an explicit False and the expected console owner qualify.
    try:
        admin = ADMIN in os.getgroups() or me.pw_gid == ADMIN or me.pw_name in grp.getgrgid(ADMIN).gr_mem
    except (KeyError, EnvironmentError):
        admin = None
    try:
        console = pwd.getpwuid(os.stat("/dev/console").st_uid).pw_name
    except (KeyError, EnvironmentError):
        console = None
    return {"mode": "fresh-user", "user": me.pw_name, "uid": me.pw_uid, "home": me.pw_dir, "made_by_this_run": made_it,
            "admin": admin,
            "console": console, "session": session,
            "webkit_before": sorted(os.listdir(kept)) if os.path.isdir(kept) else None}


def main(arguments):
    if arguments == ["name"]:
        print(NAME)
        return 0
    if arguments != ["look"]:
        sys.exit(__doc__)
    report = look()
    print(verify.MARK + json.dumps(report, sort_keys=True))
    verdict = judge([report])
    print("fresh-user: %s" % verify.ascii_only(verdict))
    return 0 if verdict.startswith("PASS") else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
