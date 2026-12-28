#!/usr/bin/env python3
# platform: host-agnostic, offline replay of a panes guest log
# spec: tests/electron/stage2.md -- the SDK 10.9 fixture compares the plist
# with its absence. P0's general verdict does not require blocking images.
"""usage: mixed_content.py LOG"""
from __future__ import print_function

import sys
import verify_panes as panes


def judge(reports):
    variants = {}
    for report in reports:
        name = report.get("variant")
        if report.get("mode") == "p0" and name in ("plain", "plist"):
            if name in variants:
                return "INCOMPLETE"
            variants[name] = report
    if len(variants) != 2:
        return "INCOMPLETE"
    plain, plist = variants["plain"], variants["plist"]
    parts = ("script", "image")
    secure = ("served", "simulated")
    try:
        for leg in secure:
            loaded = panes.p0_loaded(plist, leg)
            if any(part in loaded for part in parts):
                return "FAIL"
        verdict, _ = panes.judge(plist, reports)
        if verdict != "PASS":
            return "FAIL" if verdict == "FAIL" else "INCOMPLETE"
        for report in (plain, plist):
            for leg in ("control",) + secure:
                ran = report["checks"][leg]["ran"]
                positive = report is plain or leg == "control"
                if positive and not panes.positive_frame(report, leg):
                    return "INCOMPLETE"
                for part in parts:
                    path = "/p0/%s?leg=%s" % (panes.P0_FILES[part], leg)
                    if positive and {"origin": "http", "path": path} not in report["hits"]:
                        return "INCOMPLETE"
                    if ran[part] is not positive or ran["timing"][part]["event"] != ("load" if positive else "error"):
                        return "INCOMPLETE"
    except (KeyError, TypeError, AttributeError, ValueError):
        return "INCOMPLETE"
    return "PASS"


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    with open(sys.argv[1], "rb") as log:
        result = judge(panes.joined(line.decode("utf-8", "replace") for line in log))
    print("mixed-content fixture: " + result)
    sys.exit(0 if result == "PASS" else 1)
