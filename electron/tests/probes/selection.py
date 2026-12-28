#!/usr/bin/env python3
# platform: host-agnostic -- python 2.7, which is all the guest has, and python3
# spec: electron/tests/probes/suites -- the only reader of what a probes dispatch runs: for the job (release.yml), the guest
#       (guest-run.sh, guest-prepare.sh) and judge.py
"""usage: selection.py plan [NAME...]   what to run, as shell assignments for guest-run.sh
       selection.py output           names=, node=true|false and fresh=true|false, for $GITHUB_OUTPUT

Without a NAME it reads the file suites beside it: names split by spaces or lines, with comments from "#" on. A selection is
one of
  stage0         every probe of verify.py's RULES, and the upstream suites five times (baseline)
  stage1-before  stage0's, and baseline/guest-stage1.sh's lane of that name ahead of the suites
  stage1-final   the same, with its other lane
  panes          the browser-pane probes (panes/run_panes.py). Alone, or with node, there is time for all of them however slow;
                 beside stage0 a slow guest may leave out p8:spi, and then the verdict is INCOMPLETE
  node           stage 4's run A. Its programs are not written yet; "node" below says what they must be
  stage2-facts   what WebKit does for the WKWebView engine (stage2/run_facts.py), as the fresh user
  stage2-final   Stage 2 acceptance checks as the fresh user (stage2/run_final.py)
  webkit1-suites the upstream suites once on WebKit1 as the fresh user (baseline/guest-webkit1-suites.sh)
or selftest or session, the two of verify.py's modes that have a verdict without the others: it judges none of the rest, nor
the suites, in a log that lacks session's report. Several may be named, if their time limits fit in the job together.
One of FRESH runs only with others of FRESH: the job then restarts the guest logged in as a user it has just made
(guest-fresh-user.sh), and nothing of the selection runs before that.
A name it does not know, no name, or a selection that cannot run exits 2 with the reason, and prints nothing else.

node: the build puts at probes/node/ (electron/tests/node-probes in the checkout)
  guest-node.sh HALF   HALF is before-login, which guest-prepare.sh runs over ssh with nobody logged in, or session, which
                       guest-run.sh runs last in the Aqua session, on the run's keychain and with the network filtered.
                       Before the login no Node, Aqua WebKit or keychain of the run's is there yet.
                       Both print their reports to stdout, and are killed at BOUNDS' seconds
  verify.py LOG        reads the reports of both halves from LOG; its last line is "node: " and a verdict that starts with
                       PASS, FAIL or INCOMPLETE, and it exits 0 only on PASS. The guest runs it too, under python 2.7. In
                       the guest LOG holds the first half once. In a job's log, fetched, it is there twice, line for line
                       the same: guest-prepare.sh printed it, in case the job ended there, and guest-run.sh again
"""
import collections
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, HERE)
import verify  # noqa: E402

STAGES = ("stage0", "stage1-before", "stage1-final", "panes", "node", "stage2-facts", "stage2-final", "webkit1-suites")
MODES = ("selftest", "session")
# spec: electron/tests/probes/judge.py -- the selections that may pass with the network filter off. None says so today
UNFILTERED = ()
# spec: electron/tests/probes/guest-fresh-user.sh -- the selections that run as the fresh user, and as no other
FRESH = ("stage2-facts", "stage2-final", "webkit1-suites")
FINAL = 4500
WEBKIT1 = 1500
# spec: .github/workflows/release.yml on-mavericks -- its 120 minutes, less 15 for what is not counted below: 620 s in G1 (run
#       51867871824), which are the boot, the install, the runtime tests, and what guest-run.sh installs
ROOM = 6300
# the seconds after which each part stops itself; test_selection.py holds them to the scripts' own
PROBES = 45 * (6 + 3 * 4)  # spec: electron/tests/probes/run-probes.sh PROBE_WATCHDOG -- six modes, and three of four legs, the cleaning included
SUITES = 4500             # spec: electron/tests/baseline/guest-baseline.sh BASELINE_BUDGET
STAGE1 = 3990 + 1500      # spec: electron/tests/baseline/guest-stage1.sh STAGE1_BUDGET, and guest-run.sh's for the suites then
PANES = 1771              # spec: electron/tests/panes/run_panes.py whole -- every run, each at its limit
PANES_LEAST = 900         # what they need for the runs a converted app would make; beside stage 0 they get what is left of ROOM
STAGE2 = 1800             # spec: electron/tests/stage2/run_facts.py LANE, and guest-run.sh's bound on all of it
BOUNDS = {"before-login": 600, "session": 3600}  # spec: guest-prepare.sh, guest-run.sh


class Refused(Exception):
    pass


def node_directory():
    for directory in (os.path.join(HERE, "node"), os.path.join(HERE, os.pardir, "node-probes")):
        if os.path.isdir(directory):
            return directory
    return os.path.join(HERE, "node")


def stage2_directory():
    built = os.path.join(HERE, "stage2")
    return built if os.path.isdir(built) else os.path.join(HERE, os.pardir, "stage2")


def whole_stage2():
    """Refused if this is a build without what stage2-facts runs. js/ is there once electron/runtime/js has the world scripts."""
    built = os.path.join(HERE, "stage2")
    for name in ("facts-a.app/Contents/MacOS/facts.dylib", "facts-b.app/Contents/MacOS/facts.dylib", "poster", "js/world-preload.js"):
        if os.path.isdir(built) and not os.path.isfile(os.path.join(built, name)):
            raise Refused("stage2-facts is selected and its programs are not in this build: no %s" % os.path.join(built, name))


def read_names():
    path = os.path.join(HERE, "suites")
    try:
        with open(path) as listed:
            return [name for line in listed for name in line.split("#")[0].split()]
    except EnvironmentError:
        raise Refused("no file %s, which says what to run" % path)


def plan(names, by):
    """What NAMES run, in order: names, by, probes, baseline, stage1, panes and stage2 (the seconds they may take), node, fresh.
    Refused if they cannot."""
    names = list(collections.OrderedDict.fromkeys(names))
    if not names:
        raise Refused("%s names nothing" % by)
    for name in names:
        if name not in STAGES + MODES:
            raise Refused("no suite is named %s; there are: %s" % (name, " ".join(STAGES + MODES)))
    stage1 = [name for name in names if name.startswith("stage1-")]
    if len(stage1) > 1:
        raise Refused("%s cannot share a run" % " and ".join(stage1))
    fresh = [name for name in names if name in FRESH]
    if fresh and fresh != names:
        raise Refused("%s runs as the fresh user, and cannot share a run with %s" % (
            " ".join(fresh), " ".join(name for name in names if name not in FRESH)))
    if "stage2-facts" in fresh and len(fresh) > 1:
        raise Refused("stage2-facts requires its own clean user")
    whole = "stage0" in names or bool(stage1)
    found = {"names": names, "by": by, "stage1": "".join(stage1), "panes": "panes" in names, "node": "node" in names,
             "stage2": STAGE2 if "stage2-facts" in names else 0, "fresh": bool(fresh),
             "final": FINAL if "stage2-final" in names else 0, "webkit1": WEBKIT1 if "webkit1-suites" in names else 0,
             "probes": [mode for mode in verify.RULES if whole or mode in names], "baseline": whole}
    if found["node"]:
        for program in ("guest-node.sh", "verify.py"):
            if not os.path.isfile(os.path.join(node_directory(), program)):
                raise Refused("node is selected and its programs are not in this build: no %s" %
                              os.path.join(node_directory(), program))
    seconds = ((PROBES if found["probes"] else 0) + (STAGE1 if stage1 else SUITES if found["baseline"] else 0) +
               (sum(BOUNDS.values()) if found["node"] else 0) + found["stage2"] + found["final"] + found["webkit1"])
    least = seconds + (PANES_LEAST if found["panes"] else 0)
    if least > ROOM:
        raise Refused("%s may take %d s, and the job has room for %d" % (" ".join(names), least, ROOM))
    found["panes"] = min(PANES, ROOM - seconds) if found["panes"] else 0
    return found


def main(arguments):
    if arguments[:1] not in (["plan"], ["output"]) or arguments[0] == "output" and len(arguments) > 1:
        sys.exit(__doc__)
    named = arguments[1:]
    try:
        found = plan(named or read_names(), "its arguments" if named else "the file suites")
        if arguments[0] == "output" and found["stage2"]:
            whole_stage2()
    except Refused as reason:
        sys.stderr.write("error: %s\n" % reason)
        return 2
    if arguments[0] == "output":
        print("names=%s\nnode=%s\nfresh=%s" % (" ".join(found["names"]), "true" if found["node"] else "false",
                                              "true" if found["fresh"] else "false"))
        return 0
    flag = lambda on: "1" if on else ""
    # every name is one of STAGES or MODES, so none needs more than the quotes
    for name, text in (("selected", " ".join(found["names"])), ("selected_by", found["by"]),
                       ("probes", " ".join(found["probes"])), ("baseline", flag(found["baseline"])),
                       ("stage1", found["stage1"]), ("panes", str(found["panes"] or "")), ("node", flag(found["node"])),
                       ("final", str(found["final"] or "")), ("webkit1", str(found["webkit1"] or "")),
                       ("stage2", str(found["stage2"] or "")), ("fresh", flag(found["fresh"]))):
        print("%s='%s'" % (name, text))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
