#!/usr/bin/env python3
# platform: host-agnostic -- python 2.7 in the guest, and python3
# spec: electron/tests/probes/selection.py -- every selection a run's log names gets the verdict of its own verifier, and one
#       that is missing is INCOMPLETE, never a pass
"""usage: judge.py LOG [--status N]

LOG is a run's log: guest-lanes.sh's in the guest, with N guest-run.sh's exit status, or the job's, fetched. Prints what the
verifiers of the selections print, then, last, "electron judge: NAME: VERDICT" for each and "electron judge: PASS|FAIL|
INCOMPLETE", or "PASS WITH GAPS (...)" where stage 2's verifier says so. Exits 0 only on those two passes. No selection passes with the network filter off, but for selection.py's UNFILTERED.
"""
import io
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, HERE)
import selection  # noqa: E402
import fresh_user  # noqa: E402

SELECTED = re.compile(r"electron guest-run: suites selected: ([a-z0-9 -]+) \(")
STOPPED = re.compile(r"electron guest-run: (stopped before the lanes: .*)")
KINDS = ("PASS", "FAIL", "INCOMPLETE")
SAID = "electron judge: "


def say(text):
    print(SAID + selection.verify.ascii_only(text))


def selected(log):
    found = set()
    with io.open(log, encoding="utf-8", errors="replace") as opened:
        for line in opened:
            named = SELECTED.search(line)
            if named:
                found.add(named.group(1))
    return str(found.pop()).split() if len(found) == 1 else []


def stopped(log):
    """Why guest-run.sh ran no lane, if it says so."""
    with io.open(log, encoding="utf-8", errors="replace") as opened:
        said = [match.group(1).rstrip() for match in map(STOPPED.search, opened) if match]
    return said[-1] if said else None


def run(program, log):
    """(exit status, lines) of a verifier, whose output is shown too."""
    child = subprocess.Popen([sys.executable, "-B", program, log], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    out = child.communicate()[0]
    sys.stdout.flush()
    getattr(sys.stdout, "buffer", sys.stdout).write(out)
    sys.stdout.flush()
    return child.returncode, out.decode("utf-8", "replace").splitlines()


def line_of(name, status, lines):
    """The verdict of the one line that starts with NAME and a colon."""
    said = [line[len(name) + 2:] for line in lines if line.startswith(name + ": ")]
    if len(said) != 1 or said[0].split(" ")[0] not in KINDS:
        return "INCOMPLETE its verifier gave no verdict (exit status %d)" % status
    return said[0]


def pane_directory():
    directory = os.path.join(HERE, "panes")
    return directory if os.path.isdir(directory) else os.path.join(HERE, os.pardir, "panes")


def pane_verdict(log):
    """The overlay's verdict, from verify_panes.py, if every run that run_panes.py plans finished: what one of them measured beside
    the overlay is only told, and one that is missing or did not finish measured nothing."""
    status, lines = run(os.path.join(pane_directory(), "verify_panes.py"), log)
    summary = [line.split(" ", 1)[1] for line in lines if line.startswith("ELECTRON-PANE-SUMMARY ")]
    if not summary or not summary[-1].startswith("overlay: "):
        return "INCOMPLETE its verifier gave no verdict (exit status %d)" % status
    kind = summary[-1].split(": ", 1)[1]
    if kind == "FAIL":
        return "FAIL the overlay"
    sys.path.insert(0, pane_directory())
    import run_panes
    with io.open(log, encoding="utf-8", errors="replace") as opened:
        reports = run_panes.verify_panes.joined(opened)
    absent, short = [], []
    for mode, variant, _ in run_panes.RUNS:
        name = "%s:%s" % (mode, variant)
        found = [one for one in reports if (one.get("mode"), one.get("variant")) == (mode, variant)]
        if not found:
            absent.append(name)
        elif len(found) > 1:
            short.append("reported %d times: %s" % (len(found), name))
        elif found[0].get("status") != "ok":
            short.append("%s: %s" % (name, found[0].get("reason")))
    if absent:
        short.insert(0, "no report: %s" % " ".join(absent))
    if short:
        return "INCOMPLETE %s" % "; ".join(short)
    return "PASS" if kind == "PASS" and status == 0 else "INCOMPLETE the overlay: %s, exit status %d" % (kind, status)


def filter_verdict(log, names):
    """PASS if the network filter was on whenever guest-run.sh looked: around the probes, and after each other part of NAMES."""
    reports, _ = selection.verify.read_reports(log)
    held = [name for name in names if name not in selection.UNFILTERED]
    parts = (["suites"] if [name for name in held if name.startswith(("stage0", "stage1-"))] else []) + [
        name for name in ("panes", "node", "stage2-facts", "stage2-final", "webkit1-suites") if name in held]
    for mode, dumps in [("lane", ("pf_before", "pf_after"))] + [("lane-" + part, ("pf_after_" + part,)) for part in parts]:
        found = reports.get(mode, [])
        if len(found) != 1:
            return "%s: %s" % (selection.verify.not_once(found), " ".join(dumps))
        for when in dumps:
            wrong = selection.verify.judge_pf(when, found[0].get(when))
            if wrong:
                return wrong
    return "PASS"


def fresh_verdict(log):
    return fresh_user.judge(selection.verify.read_reports(log)[0].get("fresh-user", []))


def main(arguments):
    if len(arguments) not in (1, 3) or len(arguments) == 3 and arguments[1] != "--status":
        sys.exit(__doc__)
    log = arguments[0]
    names = selected(log)
    if not names:
        say("INCOMPLETE the log names no selection")
        return 1
    why, status = stopped(log), arguments[2] if len(arguments) == 3 else None
    if why and status in ("3", None):
        for name in names:
            say("%s: INCOMPLETE %s" % (name, why))
        if set(names) & set(selection.FRESH):
            say("fresh-user: %s" % fresh_verdict(log))
        say("INCOMPLETE")
        return 1
    verdicts, told = [], []
    probes = [name for name in names if name not in ("panes", "node", "stage2-facts", "stage2-final", "webkit1-suites")]
    if probes:
        status, lines = run(os.path.join(HERE, "verify.py"), log)
        for name in probes:
            if not name.startswith("stage1-"):
                verdicts.append((name, line_of(name, status, lines)))
                continue
            verdict = line_of("stage1", status, lines)
            if verdict.startswith("PASS") and not verdict.startswith("PASS (%s: " % name):
                verdict = "INCOMPLETE the log holds another lane: %s" % verdict
            verdicts.append((name, verdict))
            if "stage0" not in names:
                told.append("(not selected) stage0: %s" % line_of("stage0", status, lines))
    if "panes" in names:
        verdicts.append(("panes", pane_verdict(log)))
    if "node" in names:
        status, lines = run(os.path.join(selection.node_directory(), "verify.py"), log)
        verdict = line_of("node", status, lines[-1:])
        if status and verdict.startswith("PASS"):
            verdict = "INCOMPLETE its verifier said PASS and exited %d" % status
        verdicts.append(("node", verdict))
    if "stage2-final" in names:
        status, lines = run(os.path.join(selection.stage2_directory(), "verify_final.py"), log)
        verdict = line_of("stage2-final", status, lines[-1:])
        if status and verdict.startswith("PASS"):
            verdict = "INCOMPLETE verifier exited %d" % status
        verdicts.append(("stage2-final", verdict))
    if "webkit1-suites" in names:
        reports, bad = selection.verify.read_reports(log)
        verdict = selection.verify.judge_webkit1(reports.get("webkit1-suites", []))
        if reports.get("trace-hooks"):
            verdict = "FAIL trace hooks"
        elif verdict == "PASS" and reports.get("webkit1-done") != [{"mode": "webkit1-done", "exit": 0}]:
            verdict = "INCOMPLETE no clean exit"
        elif bad and verdict == "PASS":
            verdict = "INCOMPLETE malformed reports"
        verdicts.append(("webkit1-suites", verdict))
    if "stage2-facts" in names:
        status, lines = run(os.path.join(selection.stage2_directory(), "verify.py"), log)
        verdict = line_of("stage2-facts", status, lines[-1:])
        if status and verdict.startswith("PASS"):
            verdict = "INCOMPLETE its verifier said PASS and exited %d" % status
        verdicts.append(("stage2-facts", verdict))
    if set(names) & set(selection.FRESH):
        fresh = fresh_verdict(log)
        if not fresh.startswith("PASS"):
            verdicts = [(name, "INCOMPLETE it did not run as the fresh user" if verdict.startswith("PASS") and
                         name in selection.FRESH else verdict) for name, verdict in verdicts]
        verdicts.append(("fresh-user", fresh))
    if [name for name in names if name not in selection.UNFILTERED]:
        filtered = filter_verdict(log, names)
        if filtered != "PASS":
            verdicts = [(name, "INCOMPLETE the network was not filtered" if verdict.startswith("PASS") and
                         name not in selection.UNFILTERED else verdict) for name, verdict in verdicts]
            verdicts.append(("network filter", filtered))
    if len(arguments) == 3 and arguments[2] != "0":
        verdicts.append(("guest-run.sh", "FAIL it exited %s" % (arguments[2] or "with no status")))
    for name, verdict in verdicts:
        say("%s: %s" % (name, verdict))
    for line in told:
        say(line)
    kinds = [verdict.split()[0] for _, verdict in verdicts]
    final = "FAIL" if "FAIL" in kinds else "PASS" if kinds == ["PASS"] * len(kinds) else "INCOMPLETE"
    # spec: electron/tests/stage2/allowed-gaps.json -- what its verifier may leave unmeasured is told to the end
    gaps = [verdict for name, verdict in verdicts if name == "stage2-facts" and verdict.startswith("PASS WITH GAPS (")]
    gaps.extend(verdict for name, verdict in verdicts if name == "stage2-final" and verdict.startswith("PASS WITH BLOCKS ("))
    say(gaps[0] if final == "PASS" and gaps else final)
    return 0 if final == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
