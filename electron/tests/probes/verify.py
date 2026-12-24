#!/usr/bin/env python3
# platform: host-agnostic -- python3, off the guest
# spec: tests/electron/probes-verify.sh -- turns a run's ELECTRON-PROBE lines into verdicts, failing closed:
#       a mode or check that did not report, or a negative whose positive control did not hold, never passes
"""usage: verify.py LOG [--rules RULES | --unfinished]

LOG is a job log holding one run: the guest's lane line, one line per mode and the server's line. RULES is a Python file whose RULES replaces the table here.
Prints one verdict per mode and then "stage0: PASS|FAIL|INCOMPLETE"; exit 0 only on PASS.
--unfinished judges no check: it prints "MODE: REASON" for each mode that did not finish, and exits 1 if any did
not (tests/electron/probes-build.sh, on a 10.9 host where the verdicts cannot all pass).
"""
import argparse
import collections
import json
import re
import sys

MARK = "ELECTRON-PROBE "

AQUA_WEBKIT = "9625.2.8.11.9.1"
# LC_ID_DYLIB's current_version holds three parts (16.8.8 bits), and WebKit writes there its CFBundleVersion's
# first three without the leading platform digit 9: otool -L of the pinned package's WebKit says 625.2.8 beside
# a plist of 9625.2.8.11.9.1. It cannot tell .1 from another 625.2.8 build, which the plist does; a stale stock
# image would differ here, under a new plist.
AQUA_WEBKIT_MAPPED = "625.2.8"
WEBCONTENT = "/com.apple.WebKit.WebContent.xpc/"


def pinned_webkit(value):
    return (value["path"].startswith("/System/Library/Frameworks/WebKit.framework/")
            and value["mapped_current_version"] == AQUA_WEBKIT_MAPPED and value["version"] == AQUA_WEBKIT)


def true(value):
    return value is True


def fields(**expected):
    """A predicate: the value is an object with exactly these fields, each equal to (and typed as) expected."""
    def held(value):
        return sorted(value) == sorted(expected) and all(
            type(value[name]) is type(want) and value[name] == want for name, want in expected.items())
    return held


def undefined(value):
    return value == "undefined"


def refused(value):
    """A cross-origin frame's messages arrived, carried its own origin, and none was accepted."""
    return (sorted(value) == ["accepted", "origin_is_b", "refused"] and value["refused"] >= 1
            and value["accepted"] == 0 and value["origin_is_b"] is True)


def stubs_installed(value):
    """Installed by the page-world user script at document start. The host's evaluate ("inFrame", "mainFrame")
    is the recorded fallback where the page world takes no user script; it fails here, as nothing then puts the
    install before the page's first script. The order the preload saw is recorded, not judged."""
    return (sorted(value) == ["installed", "order", "via"] and value["installed"] is True
            and value["via"] == "userScript" and isinstance(value["order"], list)
            and all(isinstance(step, str) for step in value["order"]))


def five(value):
    return type(value) is int and value == 5


# RULES = {mode: [(check, predicate, needs_control)]}; a mode wkprobe accepts has a key here, and no other
# (tests/electron/probes-build.sh). The order is the order guest-run.sh runs them in: a mode after session
# counts only if session passed. Ordered for the guest's Python 2.7, too.
RULES = collections.OrderedDict([
    ("selftest", [("alive", true, False)]),
    ("session", [
        ("aqua", lambda value: value == "Aqua", False),
        ("appkit_visible", true, False),
        ("webkit_version", pinned_webkit, False),
        ("wkwebview_class", true, False),
        ("page_loaded", true, False),
        ("renderer", lambda value: WEBCONTENT in (value or ""), False),
        ("restart_needed", lambda value: value is False, False),
    ]),
    # spec: probe.m "bridge-world" -- what each value holds; every negative carries its positive control
    ("bridge-world", [
        ("isolated_world_exists", fields(**{"class": True, "worldWithName": True, "replyHandlerInWorld": True,
                                            "userScriptInWorld": True}), False),
        ("preload_posts", fields(world_is_preload=True, from_origin_a=True, main_frame=True,
                                 reply_received=True), False),
        ("page_cannot_post", undefined, True),
        ("page_cannot_see_preload_globals", undefined, True),
        ("subframe_not_injected", undefined, True),
        ("cross_origin_frame_refused", refused, True),
        ("prototype_tamper_isolated", fields(polluted_seen=False, stringify_intact=True), True),
        # a fact the contextBridge probe relies on; this mode does not send the selector
        ("evaluate_in_frame_present", true, False),
    ]),
    # spec: probe.m "context-bridge" -- what each value holds; every negative carries its positive control
    ("context-bridge", [
        ("isolated_world_exists", fields(**{"class": True, "worldWithName": True, "replyHandlerInWorld": True,
                                            "userScriptInWorld": True}), False),
        ("stubs_installed", stubs_installed, False),
        # the page's first inline script calls window.api.add(2, 3) at top level
        ("before_page_scripts", five, False),
        # control: the same attacker forges against a late install, in a second view of the same run
        ("early_tamper_refused", fields(node_captured=False, forged_calls=0), True),
        ("sync_return", five, False),
        # spec: Electron docs/api/context-bridge.md -- "all other values are copied and frozen"; Date and
        #       ArrayBuffer are among the cloneable types; thrown Errors are copied; nested Objects and Arrays
        #       copy their values. "preload/page": what the preload saw, then what came back to the page.
        ("copy_semantics", fields(object_copied=True, frozen=True, date="Date/Date", error="Error/Error",
                                  array_buffer="ArrayBuffer/ArrayBuffer", nested="equal/equal", thrown="Error"),
         False),
        ("functions_both_ways", fields(callback_received=True, callback_result_returned=True,
                                       returned_function_works=True), False),
        ("promises_both_ways", fields(preload_to_page=True, page_to_preload=True), False),
        ("no_forge", fields(forged_calls=0, handle_found=False), True),
        ("no_observe", fields(mutations=0, events=0), True),
        ("tamper_isolated", fields(sync_return=5, hooks_during_call=0, preload_polluted=False), True),
    ]),
])

# lines that are records about the run, not a probe mode's report
NOT_MODES = ("lane", "server")

# guest.pf's two passes, as `pfctl -vvs rules` prints them; its `set skip on lo0` is not a rule
SSH_PASSES = (
    re.compile(r"^pass in quick inet proto tcp from any to any port = (22|ssh)( flags \S+)? no state$"),
    re.compile(r"^pass out quick inet proto tcp from any port = (22|ssh) to any( flags \S+)? no state$"),
)


def read_reports(path):
    """The log's reports by mode (lane and server among them), and the number of lines that are not one."""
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
            reports.setdefault(mode, []).append(report)
    return reports, bad


def not_once(found):
    if not found:
        return "INCOMPLETE no report"
    if len(found) > 1:
        return "INCOMPLETE reported %d times" % len(found)
    return None


def judge_pf(when, block):
    """The verdict on one dump of the guest's packet filter, or None when only loopback and SSH passed."""
    lines = block.get("rules") if isinstance(block, dict) else None
    rules = [re.sub(r"^@\d+ ", "", line) for line in lines or [] if line.startswith("@")]
    if not rules:
        return "INCOMPLETE %s: missing" % when
    if block.get("enabled") is not True:
        return "FAIL %s: PF not enabled" % when
    for rule in rules:
        if not rule.startswith("block ") and not any(ssh.match(rule) for ssh in SSH_PASSES):
            return "FAIL %s: non-loopback pass: %s" % (when, rule)
    if "block drop all" not in rules:
        return "FAIL %s: no block drop all" % when
    return None


def judge_lane(found):
    """The verdict on what guest-run.sh recorded about the network, MIP and the keychain."""
    if not_once(found):
        return not_once(found)
    lane = found[0]
    verdicts = [v for v in (judge_pf(when, lane.get(when)) for when in ("pf_before", "pf_after")) if v]
    if verdicts:
        return ([v for v in verdicts if v.startswith("FAIL")] or verdicts)[0]
    mip = lane.get("mip")
    if not isinstance(mip, dict) or "installed" not in mip or "disabled" not in mip:
        return "INCOMPLETE mip: missing"
    if mip["installed"] and not mip["disabled"]:
        return "INCOMPLETE MIP active, so the run is not comparable: %s" % " ".join(mip.get("plugins") or [])
    if not lane.get("keychain"):
        return "INCOMPLETE keychain: no temporary default keychain"
    return "PASS"


def judge_server(found):
    if not_once(found):
        return not_once(found)
    if found[0].get("alive") is not True:
        return "INCOMPLETE server.py was not alive at the end"
    return "PASS"


def judge(found, rules):
    """One mode's verdict, "PASS", "FAIL ..." or "INCOMPLETE ...", from its reports."""
    if not rules:
        return "INCOMPLETE no rules"
    if not_once(found):
        return not_once(found)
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


def unfinished(reports, bad):
    """The "MODE: REASON" of each mode that did not finish. "page did not load" is excused only when the same
    log's session reported page_loaded false: then it is the host's WebKit that loads no page."""
    session = reports.get("session", [])
    checks = session[0].get("checks") if len(session) == 1 else None
    host_loads_none = isinstance(checks, dict) and (checks.get("page_loaded") or {}).get("value") is False
    stopped = []
    for mode, found in sorted(reports.items()):
        for report in found:
            reason = report.get("reason", "status %s" % report.get("status"))
            excused = reason == "page did not load" and host_loads_none
            if mode not in NOT_MODES and report.get("status") != "ok" and not excused:
                stopped.append("%s: %s" % (mode, reason))
    if bad:
        stopped.append("log: %d unreadable ELECTRON-PROBE lines" % bad)
    return stopped


def main():
    parser = argparse.ArgumentParser(description="Verdicts from a run's ELECTRON-PROBE lines.")
    parser.add_argument("log")
    parser.add_argument("--rules")
    parser.add_argument("--unfinished", action="store_true")
    args = parser.parse_args()
    if args.unfinished:
        stopped = unfinished(*read_reports(args.log))
        for line in stopped:
            print(line)
        return 1 if stopped else 0
    table = RULES
    if args.rules:
        scope = {}
        with open(args.rules) as source:
            exec(compile(source.read(), args.rules, "exec"), scope)
        table = scope["RULES"]
    reports, bad = read_reports(args.log)
    verdicts, session_failed = [], False
    for mode, rules in table.items():
        verdict = judge(reports.get(mode, []), rules)
        if session_failed:
            verdict = "INCOMPLETE session failed"
        elif mode == "session":
            session_failed = verdict != "PASS"
        verdicts.append((mode, verdict))
    verdicts += [(mode, "FAIL unknown mode") for mode in reports if mode not in table and mode not in NOT_MODES]
    verdicts.append(("lane", judge_lane(reports.get("lane", []))))
    verdicts.append(("server", judge_server(reports.get("server", []))))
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
