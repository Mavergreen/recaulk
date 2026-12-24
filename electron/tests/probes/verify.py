#!/usr/bin/env python3
# platform: host-agnostic -- python3, off the guest
# spec: tests/electron/probes-verify.sh -- turns a run's ELECTRON-PROBE lines into verdicts, failing closed:
#       a mode or check that did not report, or a negative whose positive control did not hold, never passes
"""usage: verify.py LOG [--rules RULES]

LOG is a job log. RULES is a Python file whose RULES replaces the table here.
Prints one verdict per mode and then "stage0: PASS|FAIL|INCOMPLETE"; exit 0 only on PASS.
"""
import argparse
import json
import sys

MARK = "ELECTRON-PROBE "

# RULES = {mode: [(check, predicate, needs_control)]}; a mode wkprobe accepts has a key here, and no other
# (tests/electron/probes-build.sh)
RULES = {
    "selftest": [("alive", lambda value: value is True, False)],
}

# lines that are records about the run, not a probe mode's report
NOT_MODES = ("server",)


def read_reports(path):
    """The log's reports by mode, in order of appearance, and the number of lines that are not one."""
    reports, bad = {}, 0
    with open(path, errors="replace") as log:
        for line in log:
            text = line.partition(MARK)[2].strip()
            # a job log also echoes the scripts that print these lines
            if not text.startswith("{"):
                continue
            try:
                report = json.loads(text)
                mode = report["mode"]
                if not isinstance(mode, str):
                    raise ValueError(mode)
            except (ValueError, KeyError):
                bad += 1
                continue
            if mode not in NOT_MODES:
                reports.setdefault(mode, []).append(report)
    return reports, bad


def judge(found, rules):
    """One mode's verdict, "PASS", "FAIL ..." or "INCOMPLETE ...", from its reports."""
    if not found:
        return "INCOMPLETE no report"
    if len(found) > 1:
        return "INCOMPLETE reported %d times" % len(found)
    report = found[0]
    if report.get("status") != "ok":
        return "INCOMPLETE %s" % report.get("reason", "status %s" % report.get("status"))
    checks = report.get("checks")
    if not isinstance(checks, dict):
        return "INCOMPLETE no checks"
    known = [name for name, _, _ in rules]
    for name in checks:
        if name not in known:
            return "FAIL %s: unknown check" % name
    incomplete = None
    for name, predicate, needs_control in rules:
        check = checks.get(name)
        if not isinstance(check, dict) or "value" not in check:
            incomplete = incomplete or "INCOMPLETE %s: missing" % name
        elif needs_control and check.get("control") is None:
            incomplete = incomplete or "INCOMPLETE %s: no positive control" % name
        elif needs_control and not check["control"]:
            incomplete = incomplete or "INCOMPLETE %s: positive control did not hold" % name
        else:
            try:
                held = predicate(check["value"])
            except Exception as error:
                return "FAIL %s: %r" % (name, error)
            if not held:
                return "FAIL %s: value %s" % (name, json.dumps(check["value"]))
    return incomplete or "PASS"


def main():
    parser = argparse.ArgumentParser(description="Verdicts from a run's ELECTRON-PROBE lines.")
    parser.add_argument("log")
    parser.add_argument("--rules")
    args = parser.parse_args()
    table = RULES
    if args.rules:
        scope = {}
        with open(args.rules) as source:
            exec(compile(source.read(), args.rules, "exec"), scope)
        table = scope["RULES"]
    reports, bad = read_reports(args.log)
    verdicts = [(mode, judge(reports.get(mode, []), rules)) for mode, rules in table.items()]
    verdicts += [(mode, "FAIL unknown mode") for mode in reports if mode not in table]
    if bad:
        verdicts.append(("log", "INCOMPLETE %d unreadable ELECTRON-PROBE lines" % bad))
    for mode, verdict in verdicts:
        print("%s: %s" % (mode, verdict))
    kinds = [verdict.split()[0] for _, verdict in verdicts]
    final = "FAIL" if "FAIL" in kinds else "INCOMPLETE" if "INCOMPLETE" in kinds or not kinds else "PASS"
    print("stage0: %s" % final)
    return 0 if final == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
