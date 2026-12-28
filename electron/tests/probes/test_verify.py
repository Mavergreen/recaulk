# platform: host-agnostic
# spec: verify.py -- a probe that did not run, or a negative with no positive control, never passes
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

VERIFY = os.path.join(os.path.dirname(os.path.abspath(__file__)), "verify.py")

TOY_RULES = """
RULES = {
    "selftest": [("alive", lambda v: v is True, False)],
    "session": [("unreachable", lambda v: v is False, True)],
}
"""


def report(mode, checks, status="ok", reason=None):
    r = {"mode": mode, "status": status, "checks": checks}
    if reason is not None:
        r["reason"] = reason
    return r


ALIVE = report("selftest", {"alive": {"value": True}})
# `pfctl -vvs rules` in the 10.9 guest under guest.pf, as Drydock's run 9 logged it
PF_RULES = [
    "@0 block drop all",
    "  [ Evaluations: 101       Packets: 89        Bytes: 13344       States: 0     ]",
    "@1 pass in quick inet proto tcp from any to any port = 22 no state",
    "  [ Evaluations: 101       Packets: 6         Bytes: 240         States: 0     ]",
    "@2 pass out quick inet proto tcp from any port = 22 to any flags A/SA no state",
    "  [ Evaluations: 88        Packets: 7         Bytes: 892         States: 0     ]",
]


EXPECTED = os.path.join(os.path.dirname(VERIFY), "..", "..", "..", "tests", "electron", "expected", "checks.tsv")
with open(EXPECTED) as _manifest:
    # the checks a complete upstream report always holds, "<suite_id>\t<label>"
    CHECKS = ["\t".join(row.split("\t")[:2]) for row in _manifest.read().splitlines()[1:]
              if row.split("\t")[3] == "always"]


def baseline(run, changes=None, **fields):
    """One run's line, every check passing but those CHANGES names; a change to None drops the check."""
    values = dict((name, "PASS") for name in CHECKS)
    values.update(changes or {})
    checks = dict((name, {"value": value, "detail": ""}) for name, value in values.items() if value is not None)
    return dict({"mode": "baseline", "run": run, "status": "ok", "exit": 0, "seconds": 90, "checks": checks},
                **fields)


BASELINE = [baseline(n) for n in range(1, 6)]


def lane(**changes):
    r = {"mode": "lane", "pf_before": {"enabled": True, "rules": PF_RULES},
         "pf_after": {"enabled": True, "rules": PF_RULES},
         "mip": {"installed": False, "disabled": False, "plugins": []}, "keychain": "/tmp/k.keychain"}
    r.update(changes)
    return dict((k, v) for k, v in r.items() if v is not None)


LANE = lane()
# guest-run.sh's dump of the packet filter after the upstream suites ran under it
LANE_SUITES = {"mode": "lane-suites", "pf_after_suites": {"enabled": True, "status": ["Status: Enabled"],
                                                          "rules": PF_RULES}}
SERVER = {"mode": "server", "alive": True, "hits": []}
sys.path.insert(0, os.path.dirname(VERIFY))
import verify  # noqa: E402
# what the pinned package's WebKit binary and its Info.plist say, for the pin components/aquawebkit/version holds
WEBKIT = {"version": verify.AQUA_WEBKIT, "mapped_current_version": verify.AQUA_WEBKIT_MAPPED,
          "path": "/System/Library/Frameworks/WebKit.framework/Versions/A/WebKit"}


def session(**changes):
    values = {"aqua": "Aqua", "appkit_visible": True, "webkit_version": WEBKIT, "wkwebview_class": True,
              "page_loaded": True, "restart_needed": False,
              "renderer": "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/"
                          "Contents/MacOS/com.apple.WebKit.WebContent"}
    values.update(changes)
    return report("session", dict((k, {"value": v}) for k, v in values.items()))


# what mode bridge-world reports when every mechanism holds; each value is (value, control), control None for none
BRIDGE = {
    "isolated_world_exists": ({"class": True, "worldWithName": True, "replyHandlerInWorld": True,
                               "userScriptInWorld": True}, None),
    "evaluate_in_frame_present": (True, None),
    "preload_posts": ({"world_is_preload": True, "from_origin_a": True, "main_frame": True,
                       "reply_received": True}, None),
    "page_cannot_post": ("undefined", True),
    "page_cannot_see_preload_globals": ("undefined", True),
    "subframe_not_injected": ("undefined", True),
    "cross_origin_frame_refused": ({"refused": 1, "accepted": 0, "origin_is_b": True}, True),
    "prototype_tamper_isolated": ({"polluted_seen": False, "stringify_intact": True}, True),
}


def bridge(**changes):
    checks = {}
    for name, (value, control) in dict(BRIDGE, **changes).items():
        checks[name] = {"value": value} if control is None else {"value": value, "control": control}
    return report("bridge-world", checks)


def changed(name, **fields):
    return (dict(BRIDGE[name][0], **fields), BRIDGE[name][1])


# what mode context-bridge reports when the mechanism holds; (value, control) as in BRIDGE
CONTEXT = {
    "isolated_world_exists": (BRIDGE["isolated_world_exists"][0], None),
    # order: what the preload saw happen, first to last; recorded, not judged. As run 51723460031 measured it
    "stubs_installed": ({"installed": True, "via": "userScript",
                         "order": ["preload", "preload-microtask", "handshake", "page-first-script", "parsed"]}, None),
    "before_page_scripts": (5, None),
    "early_tamper_refused": ({"node_captured": False, "forged_calls": 0}, True),
    "sync_return": (5, None),
    # spec: Electron docs/api/context-bridge.md -- values are copied and frozen; Date, ArrayBuffer and Error
    #       are cloneable types; nested objects and arrays copy their values
    "copy_semantics": ({"object_copied": True, "frozen": True, "date": "Date/Date", "error": "Error/Error",
                        "array_buffer": "ArrayBuffer/ArrayBuffer", "nested": "equal/equal", "thrown": "Error"},
                       None),
    "functions_both_ways": ({"callback_received": True, "callback_result_returned": True,
                             "returned_function_works": True}, None),
    "promises_both_ways": ({"preload_to_page": True, "page_to_preload": True}, None),
    "no_forge": ({"forged_calls": 0, "handle_found": False}, True),
    "no_observe": ({"mutations": 0, "events": 0}, True),
    "tamper_isolated": ({"sync_return": 5, "hooks_during_call": 0, "preload_polluted": False}, True),
}


def context(**changes):
    checks = {}
    for name, (value, control) in dict(CONTEXT, **changes).items():
        checks[name] = {"value": value} if control is None else {"value": value, "control": control}
    return report("context-bridge", checks)


def context_changed(name, **fields):
    return (dict(CONTEXT[name][0], **fields), CONTEXT[name][1])


# what mode sync-path reports when both candidates hold; (value, control) as in BRIDGE
SYNC_SHARED = {
    "available": (True, None),
    "host_answers_while_busy": ({"answered": True, "host_spun_ms": 201, "page_waited_ms": 204}, None),
    # the host held the call and answered with what a round-trip it began on the call's arrival brought back
    "reentrant": ({"completed": True, "used_round_trip_value": True, "held": True, "round_trip_during": True},
                  None),
    "token_unreadable": ({"global": False, "dom": False, "cookie": False, "storage": False, "hooks": False,
                          "performance": False}, True),
    "stale_token_refused": ({"stale": "refused", "rotated": True}, True),
    "payload_limit": (8388608, None),
}
SYNC = {}
for _name, _shared in SYNC_SHARED.items():
    SYNC["scheme_" + _name] = SYNC["prompt_" + _name] = _shared
SYNC.update({
    "scheme_blocks": ({"answer": True, "timer_fired_during": False}, None),
    "prompt_blocks": ({"answer": True, "timer_fired_during": False, "panel_shown": False}, None),
    "scheme_page_refused": ({"none": "refused", "guessed": "refused", "early_none": "refused",
                             "early_guessed": "refused", "page_got_answer": False}, True),
    "prompt_page_refused": ({"none": "refused", "guessed": "refused", "early_none": "refused",
                             "early_guessed": "refused", "page_got_answer": False, "panel_shown": False}, True),
    # a URL scheme task carries no WKFrameInfo, so only the token attributes the call
    # replay: the iframe's call with the main frame's token
    "scheme_frames_separate": ({"attributed": "iframe", "frame_info": False, "frame_is_main": None,
                                "replay": "refused"}, True),
    "prompt_frames_separate": ({"attributed": "iframe", "frame_info": True, "frame_is_main": False,
                                "replay": "refused"}, True),
})

# a check sync() leaves out
DROP = object()


def sync(**changes):
    checks = {}
    for name, (value, control) in dict(SYNC, **changes).items():
        if value is not DROP:
            checks[name] = {"value": value} if control is None else {"value": value, "control": control}
    return report("sync-path", checks)


def sync_changed(name, **fields):
    return (dict(SYNC[name][0], **fields), SYNC[name][1])


# the real table, with one mode after session
LATER_RULES = """
import sys
sys.path.insert(0, %r)
import verify
RULES = dict(verify.RULES)
RULES["later"] = [("ok", lambda v: v is True, False)]
""" % os.path.dirname(VERIFY)
REFUSED = report("session", {"unreachable": {"value": False, "control": True}})


# what probe.m "storage" reports when every store keeps to itself
ABSENT = {"cookie": "absent", "local_storage": "absent", "indexed_db": "absent"}
STORAGE = {
    "memory_partitions_isolated": ({"cookie": "absent", "local_storage": "absent"}, True),
    "persistent_named_available": ({"configuration_class": True, "store": True, "second_view": True,
                                    "relaunch": True, "on_disk": True, "spi": ["_close"]}, None),
    "persistent_named_isolated": (ABSENT, True),
    "default_store_per_app": (dict(ABSENT, bundle_a="dev.mavergreen.recaulk.probe.a",
                                   bundle_b="dev.mavergreen.recaulk.probe.b", paths={}), True),
    "renderer_per_partition": ({"pids": {"memory_1": 11, "memory_2": 12, "default": 13}, "shared": False}, None),
    "popup_configuration": ({"asked": True, "denied": True, "data_store_is_openers": True}, True),
}


A_DIR = "~/Library/WebKit/dev.mavergreen.recaulk.probe.a/WebsiteData/Default/x/x/"
# what was on disk, holding the nonce, before bundle B ran
A_HOLDING = ["~/Library/Cookies/Cookies.binarycookies", A_DIR + "IndexedDB/y/IndexedDB.sqlite3",
             A_DIR + "LocalStorage/localstorage.sqlite3"]
STORAGE["default_store_per_app"][0]["paths"] = {"a_holding": A_HOLDING}


def storage(**changes):
    checks = {}
    for name, (value, control) in dict(STORAGE, **changes).items():
        if value is not DROP:
            checks[name] = {"value": value} if control is None else {"value": value, "control": control}
    return report("storage", checks)


def alternatives():
    return [report(mode, {ALT[mode][0]: {"value": alt_value(mode), "control": True}})
            for mode in ("storage-named", "storage-identified")]


def storage_changed(name, **fields):
    return (dict(STORAGE[name][0], **fields), STORAGE[name][1])


# what probe.m "sandbox" reports when WebContent is confined; (value, control) as in BRIDGE
SANDBOX = {
    "sandboxed": (True, True),
    "file_read_home_denied": ({"keychain": "denied", "home_file": "denied"}, True),
    "file_write_denied": ({"home": "denied", "tmp": "denied"}, True),
    "network_outbound": ("allowed", None),
    "process_exec_denied": ({"bin_sh": "denied"}, True),
    "profile": ({"renderer": "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/y", "info_plist": "{}", "entitlements": "none",
                 "sb_files": ["com.apple.WebProcess.sb"],
                 "keychain": {"path": "~/Library/Keychains/login.keychain", "source": "login"}}, None),
}


def sandbox(**changes):
    checks = {}
    for name, (value, control) in dict(SANDBOX, **changes).items():
        if value is not DROP:
            checks[name] = {"value": value} if control is None else {"value": value, "control": control}
    return report("sandbox", checks)


def sandbox_changed(name, **fields):
    return (dict(SANDBOX[name][0], **fields), SANDBOX[name][1])


# what modes "storage-named" and "storage-identified" report when each app's own store keeps to itself
NAMED_DIR = "/tmp/run/state/named/dev.mavergreen.recaulk.probe.a"
UUID = "5C0E7A10-7E0B-4E1A-9D3C-00000000000A"
ALT = {"storage-named": ("named_store_per_app", NAMED_DIR, NAMED_DIR + "/"),
       "storage-identified": ("identified_store_per_app", UUID,
                              "~/Library/WebKit/dev.mavergreen.recaulk.probe.a/WebsiteDataStore/%s/" % UUID.lower())}
SHARED_JAR = "~/Library/Cookies/Cookies.binarycookies"


def alt_value(mode, **changes):
    _, own, directory = ALT[mode]
    value = {"available": True, "bundle_a": "dev.mavergreen.recaulk.probe.a",
             "bundle_b": "dev.mavergreen.recaulk.probe.b", "cookie": "absent", "local_storage": "absent",
             "indexed_db": "absent", "cookie_jar": "own",
             "b_own": {"cookie": "present", "local_storage": "present", "indexed_db": "present"}, "own": own, "spi": ["-[WKWebView _close]"],
             "paths": {"a_holding_before": [directory + "Cookies/Cookies.binarycookies",
                                            directory + "LocalStorage/localstorage.sqlite3",
                                            directory + "IndexedDB/y/IndexedDB.sqlite3"]}}
    value.update(changes)
    return value


LANE_PANES = {"mode": "lane-panes", "pf_after_panes": LANE_SUITES["pf_after_suites"]}
LANE_NODE = {"mode": "lane-node", "pf_after_node": LANE_SUITES["pf_after_suites"]}


class VerifyTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-verify.")

    def tearDown(self):
        shutil.rmtree(self.dir)

    def write(self, name, text):
        path = os.path.join(self.dir, name)
        with open(path, "w") as f:
            f.write(text)
        return path

    def assert_judged(self, code, out, err):
        """verify.py ends every run with its stage0: line. One without it was seen on 2026-12-25, with nothing on
        stderr, and the failure did not say whether the child had been killed."""
        if not out or not out.splitlines()[-1].startswith("stage0: "):
            ended = "signal %d" % -code if code < 0 else "exit status %d" % code
            self.fail("verify.py printed no stage0: line last: %s, stderr %r, stdout %r" % (ended, err, out))

    def verify(self, reports, toy=True, rules=None, around=True):
        # as `gh run view --log` prints a job: a prefix before each line, and other lines around them
        if around:  # a whole run also has its lane and server lines
            given = [r.get("mode") for r in reports]
            reports = list(reports) + [r for r in [LANE, SERVER, LANE_SUITES] + BASELINE if r["mode"] not in given]
        log = "job\tstep\t2026-12-24T00:00:00Z noise\n" + "".join(
            "job\tstep\t2026-12-24T00:00:00Z ELECTRON-PROBE %s\n" % json.dumps(r) for r in reports)
        cmd = [sys.executable, "-B", VERIFY, self.write("log", log)]
        if toy or rules:
            cmd += ["--rules", self.write("rules.py", rules or TOY_RULES)]
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
        out, err = p.communicate()
        self.assert_judged(p.returncode, out, err)
        self.assertEqual(err, "")
        return p.returncode, out.splitlines()

    def assert_verdict(self, reports, line, final, **how):
        code, out = self.verify(reports, **how)
        self.assertIn(line, out)
        self.assertEqual(out[-1], "stage0: " + final)
        self.assertEqual(code, 1)

    def test_missing_mode_is_incomplete(self):
        self.assert_verdict([ALIVE], "session: INCOMPLETE no report", "INCOMPLETE")

    def test_timeout_is_incomplete(self):
        self.assert_verdict([ALIVE, {"mode": "session", "status": "incomplete", "reason": "timeout"}],
                            "session: INCOMPLETE timeout", "INCOMPLETE")

    def test_crash_is_incomplete(self):
        self.assert_verdict([ALIVE, {"mode": "session", "status": "incomplete", "reason": "crashed: SEGV"}],
                            "session: INCOMPLETE crashed: SEGV", "INCOMPLETE")

    def test_negative_without_control_is_incomplete(self):
        self.assert_verdict([ALIVE, report("session", {"unreachable": {"value": False}})],
                            "session: INCOMPLETE unreachable: no positive control", "INCOMPLETE")
        self.assert_verdict([ALIVE, report("session", {"unreachable": {"value": False, "control": False}})],
                            "session: INCOMPLETE unreachable: positive control did not hold", "INCOMPLETE")

    def test_unknown_mode_fails(self):
        self.assert_verdict([ALIVE, REFUSED, report("surprise", {})], "surprise: FAIL unknown mode", "FAIL")

    def test_unknown_check_fails(self):
        self.assert_verdict([report("selftest", {"alive": {"value": True}, "extra": {"value": 1}}), REFUSED],
                            "selftest: FAIL extra: unknown check", "FAIL")

    def test_false_value_fails(self):
        self.assert_verdict([report("selftest", {"alive": {"value": False}}), REFUSED],
                            "selftest: FAIL alive: value false", "FAIL")

    def test_all_pass(self):
        code, out = self.verify([ALIVE, session(), bridge(), context(), sync(), storage(), sandbox()] + alternatives(), toy=False)
        self.assertEqual([l for l in out if not l.startswith("  ")], ["selftest: PASS", "session: PASS", "bridge-world: PASS", "context-bridge: PASS",
                               "sync-path: PASS (scheme: PASS; prompt: PASS)", "storage: PASS", "storage-named: PASS",
                               "storage-identified: PASS", "sandbox: PASS", "lane: PASS", "server: PASS", "lane-suites: PASS",
                               "baseline: PASS (stable=241, known-failing=0, flaky=0)", "stage0: PASS"])
        self.assertEqual(code, 0)

    def baseline_verdict(self, runs):
        _, out = self.verify([ALIVE, session(), bridge(), context(), sync(), storage(), sandbox()] + alternatives() + runs, toy=False)
        return [l for l in out if l.startswith("baseline: ")][0], out

    def test_webkit1_record(self):
        from electron.tests.probes import verify
        known = "11-web-contents\ta failed load reports the failure"
        one = baseline(1, {known: "FAIL"}, mode="webkit1-suites", exit=1)
        self.assertEqual(verify.judge_webkit1([one]), "PASS")
        for incomplete in ([], [one, one], [baseline(1, {known: None})], [baseline(2)]):
            self.assertTrue(verify.judge_webkit1(incomplete).startswith("INCOMPLETE"))
        for wrong in ({}, {known: "FAIL", CHECKS[0]: "FAIL"}):
            self.assertTrue(verify.judge_webkit1([baseline(1, wrong, mode="webkit1-suites")]).startswith("FAIL"))

    def test_webkit1_missing_check_does_not_hide_changed_answers(self):
        from electron.tests.probes import verify
        known = next(iter(verify.KNOWN_FAILING))
        for changes, verdict in (({known: None}, "INCOMPLETE"),
                                 ({known: None, CHECKS[0]: "FAIL"}, "FAIL"),
                                 ({CHECKS[0]: None, known: "PASS"}, "FAIL"),
                                 ({CHECKS[0]: None, known: "FAIL"}, "INCOMPLETE")):
            one = baseline(1, changes, mode="webkit1-suites")
            self.assertTrue(verify.judge_webkit1([one]).startswith(verdict))

    def test_webkit1_duplicate_and_empty_timeout(self):
        from electron.tests.probes import verify
        known = next(iter(verify.KNOWN_FAILING))
        good = baseline(1, {known: "FAIL"}, mode="webkit1-suites")
        wrong = baseline(1, {}, mode="webkit1-suites")
        timeout = dict(good, status="timeout", reason="", checks={})
        self.assertTrue(verify.judge_webkit1([timeout]).startswith("INCOMPLETE"))
        for reports in ([good, wrong], [wrong, good], [timeout, wrong]):
            self.assertTrue(verify.judge_webkit1(reports).startswith("FAIL"))

    def test_baseline_classifies_stable_known_flaky(self):
        self.assertEqual(len(CHECKS), 241)
        known, flaky = CHECKS[0], CHECKS[1]
        threw = "02-clipboard\tthe suite ran to the end"
        runs = [baseline(n, {known: "FAIL"}, exit=1) for n in range(1, 6)]
        runs[2] = baseline(3, {known: "FAIL", flaky: "FAIL", threw: "FAIL"}, exit=1)
        verdict, out = self.baseline_verdict(runs)
        self.assertEqual(verdict, "baseline: PASS (stable=239, known-failing=1, flaky=2)")
        self.assertIn("  known-failing\t%s" % known, out)
        self.assertIn("  flaky\t%s\tPASS PASS FAIL PASS PASS" % flaky, out)
        self.assertIn("  flaky\t%s\t- - FAIL - -" % threw, out)
        self.assertIn("  stable\t%s" % CHECKS[2], out)
        self.assertNotIn("  stable\t%s" % flaky, out)

    def test_baseline_truncated_run_incomplete(self):
        good = [baseline(n) for n in range(1, 6)]

        def judged(run3):
            verdict, out = self.baseline_verdict(good[:2] + run3 + good[3:])
            self.assertEqual(out[-1], "stage0: INCOMPLETE", out)
            self.assertFalse([l for l in out if l.startswith("  stable")], "no lists from an unfinished baseline")
            return verdict

        self.assertEqual(judged([]), "baseline: INCOMPLETE run 3: no report")
        self.assertEqual(judged([baseline(3), baseline(3)]), "baseline: INCOMPLETE run 3: reported 2 times")
        self.assertEqual(judged([{"mode": "baseline", "run": 3, "status": "incomplete", "reason": "timeout"}]),
                         "baseline: INCOMPLETE run 3: timeout")
        self.assertEqual(judged([baseline(3, {CHECKS[-1]: None})]),
                         "baseline: INCOMPLETE run 3: 240 of 241 checks")
        self.assertEqual(judged([baseline(3, {"01-app\tinvented": "PASS"})]),
                         "baseline: INCOMPLETE run 3: unknown check 01-app / invented")
        self.assertEqual(judged([baseline(3, {CHECKS[0]: "SKIP"})]),
                         "baseline: INCOMPLETE run 3: %s is neither PASS nor FAIL" % CHECKS[0].replace("\t", " / "))
        self.assertEqual(judged([baseline(3), baseline(6)]), "baseline: INCOMPLETE unexpected run 6")

    def test_baseline_needs_its_report_and_session(self):
        verdict, out = self.baseline_verdict([{"mode": "baseline", "status": "incomplete", "reason": "x"}])
        self.assertEqual(verdict, "baseline: INCOMPLETE unexpected run None")
        _, out = self.verify([ALIVE, session(), LANE, SERVER], toy=False, around=False)
        self.assertIn("baseline: INCOMPLETE no report", out)
        stock = dict(WEBKIT, version="9537.78.2")
        _, out = self.verify([ALIVE, session(webkit_version=stock)], rules=LATER_RULES)
        self.assertIn("baseline: INCOMPLETE session failed", out)

    def test_session_pass(self):
        code, out = self.verify([ALIVE, session(), bridge(), context(), sync(), storage(), sandbox()] + alternatives() + [
                                 report("later", {"ok": {"value": True}})],
                                rules=LATER_RULES)
        self.assertIn("session: PASS", out)
        self.assertIn("later: PASS", out)
        self.assertEqual(code, 0)

    # 9537.78.2 / 537.78.2 below stand in for 10.9's stock WebKit, a version other than the pinned one:
    # the stock image's own numbers are UNVERIFIED (no run measured them); only 625.2.8 is measured (runs 1 to 4 on
    # 9625.2.8.11.9.1, and run 51791824941 on 9625.2.8.11.9.3)
    def test_session_stock_webkit_stops_run(self):
        stock = dict(WEBKIT, version="9537.78.2", mapped_current_version="537.78.2")
        for later in ([report("later", {"ok": {"value": True}})], []):
            reports = [ALIVE, session(webkit_version=stock)] + later
            self.assert_verdict(reports, "later: INCOMPLETE session failed", "FAIL", rules=LATER_RULES)
            _, out = self.verify(reports, rules=LATER_RULES)
            self.assertIn("selftest: PASS", out)
            self.assertIn("session: FAIL webkit_version: value %s" % json.dumps(stock), out)

    def test_session_missing_stops_run(self):
        self.assert_verdict([ALIVE, report("later", {"ok": {"value": True}})],
                            "later: INCOMPLETE session failed", "INCOMPLETE", rules=LATER_RULES)

    def test_session_each_check_can_fail(self):
        for name, value in (("aqua", "Background"), ("appkit_visible", False), ("wkwebview_class", False),
                            ("webkit_version", dict(WEBKIT, path="/tmp/WebKit.framework/Versions/A/WebKit")),
                            ("page_loaded", False), ("renderer", None), ("restart_needed", True)):
            code, out = self.verify([ALIVE, session(**{name: value})], toy=False)
            self.assertIn("session: FAIL %s: value %s" % (name, json.dumps(value)), out)
            self.assertEqual(code, 1)

    def test_session_webkit_needs_the_mapped_image_and_the_plist(self):
        unmapped = dict((k, v) for k, v in WEBKIT.items() if k != "mapped_current_version")
        for webkit in (dict(WEBKIT, mapped_current_version="537.78.2"),  # a stale image under the new plist
                       dict(WEBKIT, mapped_current_version=None), unmapped,
                       dict(WEBKIT, version="9625.2.8.11.9.1")):
            code, out = self.verify([ALIVE, session(webkit_version=webkit)], toy=False)
            self.assertEqual(code, 1)
            self.assertTrue([l for l in out if l.startswith("session: FAIL webkit_version: ")], out)

    def bridge_verdict(self, **changes):
        _, out = self.verify([ALIVE, session(), bridge(**changes)], toy=False)
        return [l for l in out if l.startswith("bridge-world: ")][0]

    def assert_bridge_fails(self, name, value):
        control = BRIDGE[name][1]
        self.assertEqual(self.bridge_verdict(**{name: (value, control)}),
                         "bridge-world: FAIL %s: value %s" % (name, json.dumps(value)))

    def test_bridge_pass(self):
        self.assertEqual(self.bridge_verdict(), "bridge-world: PASS")

    def test_bridge_isolated_world_exists(self):
        for key in BRIDGE["isolated_world_exists"][0]:
            self.assert_bridge_fails("isolated_world_exists", changed("isolated_world_exists", **{key: False})[0])
        self.assert_bridge_fails("isolated_world_exists", {"class": True})

    def test_bridge_missing_world_alone_fails(self):
        value = changed("isolated_world_exists", **{"class": False})[0]
        _, out = self.verify([ALIVE, session(), report("bridge-world", {"isolated_world_exists": {"value": value}})],
                             toy=False)
        self.assertIn("bridge-world: FAIL isolated_world_exists: value %s" % json.dumps(value), out)

    def test_bridge_preload_posts(self):
        for key in BRIDGE["preload_posts"][0]:
            self.assert_bridge_fails("preload_posts", changed("preload_posts", **{key: False})[0])

    def test_bridge_page_cannot_post(self):
        self.assert_bridge_fails("page_cannot_post", "object")

    def test_bridge_page_cannot_see_preload_globals(self):
        self.assert_bridge_fails("page_cannot_see_preload_globals", "string")

    def test_bridge_subframe_not_injected(self):
        self.assert_bridge_fails("subframe_not_injected", "string")

    def test_bridge_cross_origin_frame_refused_more_than_once_passes(self):
        # spec: probe.m refusedB -- a count of the frame's refused posts, so more than one is still a refusal
        value = dict(BRIDGE["cross_origin_frame_refused"][0], refused=2)
        self.assertEqual(self.bridge_verdict(cross_origin_frame_refused=(value, True)), "bridge-world: PASS")

    def test_bridge_cross_origin_frame_refused(self):
        for fields in ({"refused": 0}, {"accepted": 1}, {"origin_is_b": False}):
            self.assert_bridge_fails("cross_origin_frame_refused",
                                     changed("cross_origin_frame_refused", **fields)[0])

    def test_bridge_prototype_tamper_isolated(self):
        for fields in ({"polluted_seen": True}, {"stringify_intact": False}):
            self.assert_bridge_fails("prototype_tamper_isolated",
                                     changed("prototype_tamper_isolated", **fields)[0])

    def test_bridge_negatives_need_their_controls(self):
        for name, (value, control) in BRIDGE.items():
            if control is None:
                continue
            self.assertEqual(self.bridge_verdict(**{name: (value, False)}),
                             "bridge-world: INCOMPLETE %s: positive control did not hold" % name)
            self.assertEqual(self.bridge_verdict(**{name: (value, None)}),
                             "bridge-world: INCOMPLETE %s: no positive control" % name)

    def test_bridge_evaluate_in_frame_present(self):
        self.assert_bridge_fails("evaluate_in_frame_present", False)
        report_ = bridge()
        del report_["checks"]["evaluate_in_frame_present"]
        _, out = self.verify([ALIVE, session(), report_], toy=False)
        self.assertIn("bridge-world: INCOMPLETE evaluate_in_frame_present: missing", out)

    def context_verdict(self, **changes):
        _, out = self.verify([ALIVE, session(), bridge(), context(**changes)], toy=False)
        return [l for l in out if l.startswith("context-bridge: ")][0]

    def assert_context_fails(self, name, value):
        self.assertEqual(self.context_verdict(**{name: (value, CONTEXT[name][1])}),
                         "context-bridge: FAIL %s: value %s" % (name, json.dumps(value)))

    def test_context_pass(self):
        self.assertEqual(self.context_verdict(), "context-bridge: PASS")

    def test_context_isolated_world_exists(self):
        for key in CONTEXT["isolated_world_exists"][0]:
            self.assert_context_fails("isolated_world_exists",
                                      context_changed("isolated_world_exists", **{key: False})[0])

    def test_context_stubs_installed(self):
        # the order is recorded, not judged; the host's evaluate is a recorded fallback that fails the mode, as
        # nothing then puts the install before the page's first script
        self.assertEqual(self.context_verdict(stubs_installed=context_changed("stubs_installed", order=[])),
                         "context-bridge: PASS")
        for fields in ({"installed": False}, {"via": "inFrame"}, {"via": "mainFrame"}, {"via": "script element"},
                       {"order": None}, {"order": [1]}):
            self.assert_context_fails("stubs_installed", context_changed("stubs_installed", **fields)[0])

    def test_context_before_page_scripts(self):
        for value in ("threw TypeError: undefined is not an object", "undefined", 4, None):
            self.assert_context_fails("before_page_scripts", value)

    def test_context_early_tamper_refused(self):
        for fields in ({"node_captured": True}, {"forged_calls": 1}, {"forged_calls": None}):
            self.assert_context_fails("early_tamper_refused", context_changed("early_tamper_refused", **fields)[0])

    def test_context_sync_return(self):
        for value in (4, "object", "undefined", 5.5, None, True):
            self.assert_context_fails("sync_return", value)

    def test_context_copy_semantics(self):
        for fields in ({"object_copied": False}, {"frozen": False}, {"date": "Date/string"},
                       {"date": "string/string"}, {"error": "Object/Object"},
                       {"array_buffer": "Object/ArrayBuffer"}, {"nested": "equal/different"}, {"thrown": "string"}):
            self.assert_context_fails("copy_semantics", context_changed("copy_semantics", **fields)[0])
        self.assert_context_fails("copy_semantics", {"object_copied": True})

    def test_context_functions_both_ways(self):
        for key in CONTEXT["functions_both_ways"][0]:
            self.assert_context_fails("functions_both_ways",
                                      context_changed("functions_both_ways", **{key: False})[0])

    def test_context_promises_both_ways(self):
        for key in CONTEXT["promises_both_ways"][0]:
            self.assert_context_fails("promises_both_ways",
                                      context_changed("promises_both_ways", **{key: False})[0])

    def test_context_no_forge(self):
        for fields in ({"forged_calls": 1}, {"handle_found": True}, {"forged_calls": None}):
            self.assert_context_fails("no_forge", context_changed("no_forge", **fields)[0])

    def test_context_no_observe(self):
        for fields in ({"mutations": 1}, {"events": 2}, {"events": None}):
            self.assert_context_fails("no_observe", context_changed("no_observe", **fields)[0])

    def test_context_tamper_isolated(self):
        for fields in ({"sync_return": "tampered"}, {"hooks_during_call": 1}, {"preload_polluted": True}):
            self.assert_context_fails("tamper_isolated", context_changed("tamper_isolated", **fields)[0])

    def test_context_negatives_need_their_controls(self):
        for name in ("no_forge", "no_observe", "tamper_isolated", "early_tamper_refused"):
            value = CONTEXT[name][0]
            self.assertEqual(self.context_verdict(**{name: (value, False)}),
                             "context-bridge: INCOMPLETE %s: positive control did not hold" % name)
            self.assertEqual(self.context_verdict(**{name: (value, None)}),
                             "context-bridge: INCOMPLETE %s: no positive control" % name)

    def test_context_each_check_missing_is_incomplete(self):
        for name in CONTEXT:
            report_ = context()
            del report_["checks"][name]
            _, out = self.verify([ALIVE, session(), bridge(), report_], toy=False)
            self.assertIn("context-bridge: INCOMPLETE %s: missing" % name, out)

    def test_context_unloaded_page_is_excused_like_bridge_world(self):
        no_page = {"mode": "context-bridge", "status": "incomplete", "reason": "page did not load"}
        self.assertEqual(self.unfinished([ALIVE, session(page_loaded=False), no_page]), [])
        self.assertEqual(self.unfinished([ALIVE, session(), no_page]), ["context-bridge: page did not load"])

    def sync_verdict(self, **changes):
        _, out = self.verify([ALIVE, session(), bridge(), context(), sync(**changes)], toy=False)
        return [l for l in out if l.startswith("sync-path: ")][0]

    def sync_candidate(self, verdict, candidate):
        """The verdict the mode's line gives CANDIDATE."""
        inside = verdict.partition(" (")[2].rstrip(")")
        return dict(part.split(": ", 1) for part in inside.split("; "))[candidate]

    def assert_sync_fails(self, name, value, control=DROP):
        """With NAME at VALUE its candidate fails, and the mode still passes on the other one."""
        control = SYNC[name][1] if control is DROP else control
        verdict = self.sync_verdict(**{name: (value, control)})
        candidate = name.split("_")[0]
        self.assertEqual(self.sync_candidate(verdict, candidate), "FAIL %s: value %s" % (name, json.dumps(value)))
        self.assertTrue(verdict.startswith("sync-path: PASS ("), verdict)

    def test_sync_pass(self):
        self.assertEqual(self.sync_verdict(), "sync-path: PASS (scheme: PASS; prompt: PASS)")

    def test_sync_one_candidate_passing_passes_and_both_are_recorded(self):
        for failing, passing in (("scheme", "prompt"), ("prompt", "scheme")):
            verdict = self.sync_verdict(**{failing + "_available": (False, None)})
            self.assertEqual(self.sync_candidate(verdict, failing), "FAIL %s_available: value false" % failing)
            self.assertEqual(self.sync_candidate(verdict, passing), "PASS")
            self.assertTrue(verdict.startswith("sync-path: PASS ("), verdict)

    def test_sync_unavailable_candidate_reports_nothing_else(self):
        # what probe.m reports when 9625 lacks a candidate's API: _available false and none of its other checks
        changes = dict((name, (DROP, None)) for name in SYNC if name.startswith("scheme_"))
        changes["scheme_available"] = (False, None)
        verdict = self.sync_verdict(**changes)
        self.assertEqual(verdict, "sync-path: PASS (scheme: FAIL scheme_available: value false; prompt: PASS)")

    def test_sync_no_candidate_passing(self):
        verdict = self.sync_verdict(scheme_blocks=(sync_changed("scheme_blocks", answer=False)[0], None),
                                    prompt_payload_limit=(1024, None))
        self.assertTrue(verdict.startswith("sync-path: FAIL ("), verdict)
        self.assertIn("scheme: FAIL scheme_blocks", verdict)
        self.assertIn("prompt: FAIL prompt_payload_limit: value 1024", verdict)
        code, out = self.verify([ALIVE, session(), bridge(), context(),
                                 sync(scheme_payload_limit=(0, None), prompt_payload_limit=(0, None))], toy=False)
        self.assertEqual(out[-1], "stage0: FAIL")
        # one failing and one incomplete is a failure; both incomplete is incomplete
        verdict = self.sync_verdict(scheme_payload_limit=(0, None), prompt_payload_limit=(DROP, None))
        self.assertTrue(verdict.startswith("sync-path: FAIL ("), verdict)
        self.assertIn("prompt: INCOMPLETE prompt_payload_limit: missing", verdict)
        verdict = self.sync_verdict(scheme_payload_limit=(DROP, None), prompt_payload_limit=(DROP, None))
        self.assertTrue(verdict.startswith("sync-path: INCOMPLETE ("), verdict)

    def test_sync_each_check_can_fail(self):
        for candidate in ("scheme", "prompt"):
            name = lambda check: candidate + "_" + check
            self.assert_sync_fails(name("available"), False)
            self.assert_sync_fails(name("blocks"), sync_changed(name("blocks"), answer=False)[0])
            self.assert_sync_fails(name("blocks"), sync_changed(name("blocks"), timer_fired_during=True)[0])
            busy = name("host_answers_while_busy")
            for fields in ({"answered": False}, {"host_spun_ms": 150}, {"page_waited_ms": 3}, {"page_waited_ms": None}):
                self.assert_sync_fails(busy, sync_changed(busy, **fields)[0])
            reentrant = name("reentrant")
            # a host that answers at once, from a value it already had, neither holds nor round-trips
            for fields in ({"completed": False}, {"used_round_trip_value": False}, {"held": False},
                           {"round_trip_during": False}, {"held": None}):
                self.assert_sync_fails(reentrant, sync_changed(reentrant, **fields)[0])
            refused = name("page_refused")
            for key in ("none", "guessed", "early_none", "early_guessed"):
                for outcome in ("accepted", "not-arrived"):
                    self.assert_sync_fails(refused, sync_changed(refused, **{key: outcome})[0])
            self.assert_sync_fails(refused, sync_changed(refused, page_got_answer=True)[0])
            unreadable = name("token_unreadable")
            for key in SYNC[unreadable][0]:
                self.assert_sync_fails(unreadable, sync_changed(unreadable, **{key: True})[0])
            stale = name("stale_token_refused")
            for fields in ({"stale": "accepted"}, {"stale": "not-arrived"}, {"rotated": False}):
                self.assert_sync_fails(stale, sync_changed(stale, **fields)[0])
            frames = name("frames_separate")
            for fields in ({"attributed": "main"}, {"attributed": "none"}, {"replay": "accepted"},
                           {"replay": "not-arrived"}):
                self.assert_sync_fails(frames, sync_changed(frames, **fields)[0])
            for value in (1024, 0, 65535, None, "65536"):
                self.assert_sync_fails(name("payload_limit"), value)
        self.assert_sync_fails("prompt_blocks", sync_changed("prompt_blocks", panel_shown=True)[0])
        self.assert_sync_fails("prompt_page_refused", sync_changed("prompt_page_refused", panel_shown=True)[0])
        self.assert_sync_fails("prompt_frames_separate", sync_changed("prompt_frames_separate", frame_is_main=True)[0])

    def storage_verdict(self, **changes):
        _, out = self.verify([ALIVE, session(), bridge(), context(), sync(), storage(**changes)], toy=False)
        return [l for l in out if l.startswith("storage: ")][0]

    def assert_storage_fails(self, name, value):
        self.assertEqual(self.storage_verdict(**{name: (value, STORAGE[name][1])}),
                         "storage: FAIL %s: value %s" % (name, json.dumps(value)))

    def test_storage_pass(self):
        self.assertEqual(self.storage_verdict(), "storage: PASS")

    def test_storage_each_check_can_fail(self):
        for item in ("cookie", "local_storage"):
            self.assert_storage_fails("memory_partitions_isolated",
                                      storage_changed("memory_partitions_isolated", **{item: "present"})[0])
            self.assertEqual(self.storage_verdict(memory_partitions_isolated=storage_changed(
                "memory_partitions_isolated", **{item: "error: nothing"})),
                "storage: INCOMPLETE memory_partitions_isolated: no answer: %s error: nothing" % item)
        # the default store is an inventory: what B saw of A is recorded, and the run goes on
        for item in ("cookie", "local_storage", "indexed_db"):
            value = storage_changed("default_store_per_app", **{item: "present"})
            self.assertEqual(self.storage_verdict(default_store_per_app=value),
                             "storage: PASS (default_store_per_app: unavailable, value %s)" % json.dumps(value[0]))
        # the same binary twice would show nothing about two apps
        for fields in ({"bundle_b": "dev.mavergreen.recaulk.probe.a"}, {"bundle_a": None}):
            value = storage_changed("default_store_per_app", **fields)
            self.assertEqual(self.storage_verdict(default_store_per_app=value),
                             "storage: PASS (default_store_per_app: unavailable, value %s)" % json.dumps(value[0]))
        for fields in ({"asked": False}, {"denied": False}, {"data_store_is_openers": None}):
            self.assert_storage_fails("popup_configuration", storage_changed("popup_configuration", **fields)[0])
        for fields in ({"pids": {}}, {"pids": {"memory_1": 11}}, {"pids": {"memory_1": 0, "memory_2": 12}},
                       {"shared": None}):
            self.assert_storage_fails("renderer_per_partition",
                                      storage_changed("renderer_per_partition", **fields)[0])

    def test_storage_shared_renderer_and_popup_store_are_records(self):
        self.assertEqual(self.storage_verdict(
            renderer_per_partition=storage_changed("renderer_per_partition", shared=True),
            popup_configuration=storage_changed("popup_configuration", data_store_is_openers=False)), "storage: PASS")

    def test_storage_persistent_named_is_unavailable_not_failed(self):
        for key in ("configuration_class", "store", "second_view", "relaunch", "on_disk"):
            value = storage_changed("persistent_named_available", **{key: False})
            self.assertEqual(self.storage_verdict(persistent_named_available=value),
                             "storage: PASS (persistent_named_available: unavailable, value %s)" % json.dumps(value[0]))
        shared = storage_changed("persistent_named_isolated", cookie="present")
        self.assertEqual(self.storage_verdict(persistent_named_isolated=shared),
                         "storage: PASS (persistent_named_isolated: unavailable, value %s)" % json.dumps(shared[0]))
        self.assertEqual(self.storage_verdict(persistent_named_isolated=(ABSENT, False)),
                         "storage: PASS (persistent_named_isolated: unavailable, positive control did not hold)")
        # an unavailable record hides no other failure
        verdict = self.storage_verdict(persistent_named_isolated=shared,
                                       popup_configuration=storage_changed("popup_configuration", denied=False))
        self.assertTrue(verdict.startswith("storage: FAIL popup_configuration"), verdict)

    def test_storage_unmeasured_persistent_named_is_incomplete(self):
        for name in STORAGE:
            report_ = storage()
            del report_["checks"][name]
            _, out = self.verify([ALIVE, session(), bridge(), context(), sync(), report_], toy=False)
            self.assertIn("storage: INCOMPLETE %s: missing" % name, out)
        self.assertEqual(self.storage_verdict(persistent_named_isolated=(ABSENT, None)),
                         "storage: INCOMPLETE persistent_named_isolated: no positive control")

    def test_storage_absent_counts_only_with_all_of_a_on_disk_before_b(self):
        incomplete = "storage: INCOMPLETE default_store_per_app: bundle A's data was not on disk before B ran"
        for paths in ({}, {"a_holding": []}, {"a_holding": None},
                      {"a_holding": A_HOLDING[1:]}, {"a_holding": [A_HOLDING[0], A_HOLDING[2]]},
                      {"a_holding": A_HOLDING[:2]},
                      # another bundle's storage is not A's
                      {"a_holding": [p.replace("probe.a/", "probe.b/") for p in A_HOLDING]}):
            value = storage_changed("default_store_per_app", paths=paths)
            self.assertEqual(self.storage_verdict(default_store_per_app=value), incomplete, paths)
        # what B did see needs no such premise: it is recorded
        seen = storage_changed("default_store_per_app", paths={}, cookie="present")
        self.assertTrue(self.storage_verdict(default_store_per_app=seen).startswith(
            "storage: PASS (default_store_per_app: unavailable, value"))

    def alt_verdict(self, mode, value, control=True):
        check = {"value": value} if control is None else {"value": value, "control": control}
        _, out = self.verify([ALIVE, session(), report(mode, {ALT[mode][0]: check})], toy=False)
        return [l for l in out if l.startswith(mode + ": ")][0]

    def assert_alt_incomplete(self, mode, value, why):
        self.assertEqual(self.alt_verdict(mode, value), "%s: INCOMPLETE %s: %s" % (mode, ALT[mode][0], why), value)

    def test_alt_store_apart_passes(self):
        for mode in ALT:
            self.assertEqual(self.alt_verdict(mode, alt_value(mode)), mode + ": PASS")

    def test_alt_store_absent_cookie_is_explained_only_by_as_own_jar(self):
        for mode in ALT:
            holding = alt_value(mode)["paths"]["a_holding_before"]
            # B reads the shared jar (the default store does), so not seeing a cookie that is there shows nothing
            shared = alt_value(mode, cookie_jar="shared", paths={"a_holding_before": [SHARED_JAR] + holding[1:]})
            self.assert_alt_incomplete(mode, shared, "A's cookie was in the jar every app shares, so B not seeing it "
                                       "is unexplained")
            elsewhere = ["~/Library/Cookies/other.binarycookies"] + holding[1:]
            self.assert_alt_incomplete(mode, alt_value(mode, cookie_jar="other",
                                                       paths={"a_holding_before": elsewhere}),
                                       "A's cookie was in a jar that is neither its own store's nor the shared one")
            # "own" is not taken on the probe's word
            self.assert_alt_incomplete(mode, alt_value(mode, paths={"a_holding_before": elsewhere}),
                                       "bundle A's data was not on disk before B ran")

    def test_alt_store_absent_needs_bs_store_to_read_back_its_own(self):
        for mode in ALT:
            for item in ("cookie", "local_storage", "indexed_db"):
                for seen in ("absent", "error: no answer"):
                    own = dict(alt_value(mode)["b_own"], **{item: seen})
                    self.assert_alt_incomplete(mode, alt_value(mode, b_own=own),
                                               "bundle B's store did not read back its own data")
            for own in ({}, None):
                self.assert_alt_incomplete(mode, alt_value(mode, b_own=own),
                                           "bundle B's store did not read back its own data")

    def test_alt_store_fails_on_each_kind_b_sees(self):
        for mode in ALT:
            for item in ("cookie", "local_storage", "indexed_db"):
                value = alt_value(mode, **{item: "present"})
                self.assertEqual(self.alt_verdict(mode, value),
                                 "%s: FAIL %s: value %s" % (mode, ALT[mode][0], json.dumps(value)))
                # a page that gave no answer said nothing about B: incomplete, never a pass
                value = alt_value(mode, **{item: "error: no answer"})
                self.assertEqual(self.alt_verdict(mode, value),
                                 "%s: INCOMPLETE %s: no answer: %s error: no answer" % (mode, ALT[mode][0], item))
            for changes in ({"bundle_b": "dev.mavergreen.recaulk.probe.a"}, {"cookie_jar": "somewhere"}, {"spi": None}):
                self.assertTrue(self.alt_verdict(mode, alt_value(mode, **changes)).startswith(mode + ": FAIL"))

    def test_alt_store_leak_fails_whatever_else_is_missing(self):
        for mode in ALT:
            value = alt_value(mode, cookie="present", cookie_jar="none", paths={})
            for control in (True, False):
                self.assertEqual(self.alt_verdict(mode, value, control),
                                 "%s: FAIL %s: value %s" % (mode, ALT[mode][0], json.dumps(value)))

    def test_alt_store_absent_needs_as_data_on_disk_before_b(self):
        for mode in ALT:
            check = ALT[mode][0]
            incomplete = "%s: INCOMPLETE %s: bundle A's data was not on disk before B ran" % (mode, check)
            holding = alt_value(mode)["paths"]["a_holding_before"]
            for value in (alt_value(mode, cookie_jar="none"),
                          alt_value(mode, paths={}),
                          alt_value(mode, paths={"a_holding_before": holding[1:]}),
                          alt_value(mode, paths={"a_holding_before": holding[:2]}),
                          alt_value(mode, paths={"a_holding_before": [holding[0], holding[2]]}),
                          # storage that is not the store's own says nothing about it
                          alt_value(mode, own="/elsewhere")):
                self.assertEqual(self.alt_verdict(mode, value), incomplete, value)

    def test_alt_store_needs_its_control_and_its_check(self):
        for mode in ALT:
            check = ALT[mode][0]
            self.assertEqual(self.alt_verdict(mode, alt_value(mode), False),
                             "%s: INCOMPLETE %s: positive control did not hold" % (mode, check))
            self.assertEqual(self.alt_verdict(mode, alt_value(mode), None),
                             "%s: INCOMPLETE %s: no positive control" % (mode, check))
            _, out = self.verify([ALIVE, session(), report(mode, {})], toy=False)
            self.assertIn("%s: INCOMPLETE %s: missing" % (mode, check), out)

    def test_identified_store_absent_from_webkit_is_unavailable(self):
        value = {"available": False, "spi": []}
        self.assertEqual(self.alt_verdict("storage-identified", value, None),
                         "storage-identified: PASS (identified_store_per_app: unavailable, value %s)" % json.dumps(value))
        # the named store has no such excuse, nor has a report that says more than that
        self.assertTrue(self.alt_verdict("storage-named", value, None).startswith("storage-named: INCOMPLETE"))
        more = dict(value, cookie="present")
        self.assertTrue(self.alt_verdict("storage-identified", more, True).startswith("storage-identified: FAIL"))

    def test_storage_negatives_need_their_controls(self):
        for name in ("memory_partitions_isolated", "default_store_per_app", "popup_configuration"):
            value = STORAGE[name][0]
            if name == "default_store_per_app":  # an inventory records a control that did not hold
                self.assertEqual(self.storage_verdict(**{name: (value, False)}),
                                 "storage: PASS (%s: unavailable, positive control did not hold)" % name)
            else:
                self.assertEqual(self.storage_verdict(**{name: (value, False)}),
                                 "storage: INCOMPLETE %s: positive control did not hold" % name)
            self.assertEqual(self.storage_verdict(**{name: (value, None)}),
                             "storage: INCOMPLETE %s: no positive control" % name)

    def test_sync_frame_info_is_recorded_per_candidate(self):
        # the scheme candidate passes on the token alone, as it has no frame info; the prompt one must have it
        self.assert_sync_fails("prompt_frames_separate", SYNC["scheme_frames_separate"][0])
        self.assert_sync_fails("scheme_frames_separate", SYNC["prompt_frames_separate"][0])

    def test_sync_replay_accepted_fails_only_its_candidate(self):
        # what is expected where a scheme task has no frame to check the main frame's token against
        verdict = self.sync_verdict(scheme_frames_separate=sync_changed("scheme_frames_separate", replay="accepted"))
        self.assertTrue(verdict.startswith("sync-path: PASS ("), verdict)
        self.assertEqual(self.sync_candidate(verdict, "prompt"), "PASS")

    def test_sync_payload_limit_passes_from_64_kib(self):
        for value in (65536, 1048576):
            self.assertEqual(self.sync_verdict(scheme_payload_limit=(value, None)),
                             "sync-path: PASS (scheme: PASS; prompt: PASS)")

    def test_sync_negatives_need_their_controls(self):
        for candidate in ("scheme", "prompt"):
            for check in ("page_refused", "token_unreadable", "stale_token_refused", "frames_separate"):
                name = candidate + "_" + check
                value = SYNC[name][0]
                for control, why in ((False, "positive control did not hold"), (None, "no positive control")):
                    verdict = self.sync_verdict(**{name: (value, control)})
                    self.assertEqual(self.sync_candidate(verdict, candidate), "INCOMPLETE %s: %s" % (name, why))

    def test_sync_each_check_missing_is_incomplete(self):
        for name in SYNC:
            verdict = self.sync_verdict(**{name: (DROP, None)})
            self.assertEqual(self.sync_candidate(verdict, name.split("_")[0]), "INCOMPLETE %s: missing" % name)

    def test_sync_unknown_check_fails(self):
        for name in ("scheme_extra", "extra", "blocks"):
            self.assertEqual(self.sync_verdict(**{name: (True, None)}), "sync-path: FAIL %s: unknown check" % name)

    def test_sync_unfinished_is_incomplete(self):
        stopped = {"mode": "sync-path", "status": "incomplete", "reason": "timeout"}
        _, out = self.verify([ALIVE, session(), bridge(), context(), stopped], toy=False)
        self.assertIn("sync-path: INCOMPLETE timeout", out)
        no_page = {"mode": "sync-path", "status": "incomplete", "reason": "page did not load"}
        self.assertEqual(self.unfinished([ALIVE, session(page_loaded=False), no_page]), [])
        self.assertEqual(self.unfinished([ALIVE, session(), no_page]), ["sync-path: page did not load"])

    def sandbox_verdict(self, **changes):
        _, out = self.verify([ALIVE, session(), sandbox(**changes)], toy=False)
        return [line for line in out if line.startswith("sandbox: ")][0]

    def test_sandbox_pass(self):
        self.assertEqual(self.sandbox_verdict(), "sandbox: PASS")

    def test_sandbox_each_denial_can_fail(self):
        self.assertTrue(self.sandbox_verdict(sandboxed=(False, True)).startswith("sandbox: FAIL sandboxed:"))
        for name in ("file_read_home_denied", "file_write_denied", "process_exec_denied"):
            for path in SANDBOX[name][0]:
                verdict = self.sandbox_verdict(**{name: sandbox_changed(name, **{path: "allowed"})})
                self.assertTrue(verdict.startswith("sandbox: FAIL %s:" % name), verdict)

    def test_sandbox_denial_not_asked_about_a_real_file_is_incomplete(self):
        for name in ("file_read_home_denied", "file_write_denied", "process_exec_denied"):
            for path in SANDBOX[name][0]:
                for answer in ("absent", "error"):
                    verdict = self.sandbox_verdict(**{name: sandbox_changed(name, **{path: answer})})
                    self.assertTrue(verdict.startswith("sandbox: INCOMPLETE %s:" % name), verdict)

    def test_sandbox_allowed_beside_an_unanswered_path_still_fails(self):
        value = sandbox_changed("file_read_home_denied", keychain="absent", home_file="allowed")
        verdict = self.sandbox_verdict(file_read_home_denied=value)
        self.assertTrue(verdict.startswith("sandbox: FAIL file_read_home_denied:"), verdict)

    def test_sandbox_negatives_need_their_controls(self):
        for name in ("sandboxed", "file_read_home_denied", "file_write_denied", "process_exec_denied"):
            value = SANDBOX[name][0]
            for control, why in ((False, "positive control did not hold"), (None, "no positive control")):
                self.assertEqual(self.sandbox_verdict(**{name: (value, control)}),
                                 "sandbox: INCOMPLETE %s: %s" % (name, why))

    def test_sandbox_network_is_recorded_not_judged(self):
        for answer in ("allowed", "denied", "error"):
            self.assertEqual(self.sandbox_verdict(network_outbound=(answer, None)), "sandbox: PASS")

    def test_sandbox_profile_records_which_keychain_was_asked(self):
        for source in ("login", "found", "created"):
            value = sandbox_changed("profile", keychain={"path": "~/Library/Keychains/x", "source": source})
            self.assertEqual(self.sandbox_verdict(profile=value), "sandbox: PASS")
        unrecorded = dict(SANDBOX["profile"][0])
        del unrecorded["keychain"]
        for value in (unrecorded, dict(unrecorded, keychain={"path": "x", "source": "elsewhere"}),
                      dict(unrecorded, keychain={"source": "login"})):
            verdict = self.sandbox_verdict(profile=(value, None))
            self.assertTrue(verdict.startswith("sandbox: FAIL profile:"), verdict)

    def test_sandbox_each_check_missing_is_incomplete(self):
        for name in SANDBOX:
            self.assertEqual(self.sandbox_verdict(**{name: (DROP, None)}),
                             "sandbox: INCOMPLETE %s: missing" % name)

    def unfinished(self, reports):
        log = "".join("ELECTRON-PROBE %s\n" % json.dumps(r) for r in reports)
        p = subprocess.Popen([sys.executable, "-B", VERIFY, self.write("log", log), "--unfinished"],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
        out, err = p.communicate()
        self.assertEqual(err, "")
        self.assertEqual(p.returncode, 1 if out else 0)
        return out.splitlines()

    def everything(self, *extra):
        """The verdict lines of a log that passes in full, with EXTRA raw lines added after it."""
        reports = [ALIVE, session(), bridge(), context(), sync(), storage(), sandbox()] + alternatives()
        reports += [LANE, SERVER, LANE_SUITES] + BASELINE
        log = "".join("job\tstep\t2026-12-24T00:00:00Z ELECTRON-PROBE %s\n" % json.dumps(r) for r in reports)
        log += "".join("job\tstep\t2026-12-24T00:00:00Z ELECTRON-PROBE %s\n" % line for line in extra)
        p = subprocess.Popen([sys.executable, "-B", VERIFY, self.write("log", log)], stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, universal_newlines=True)
        out, err = p.communicate()
        self.assert_judged(p.returncode, out, err)
        self.assertEqual(err, "")
        return p.returncode, [l for l in out.splitlines() if not l.startswith("  ")]

    def test_a_verifier_that_gave_no_verdict_says_how_it_ended(self):
        global VERIFY
        real = VERIFY
        try:
            for source, ended in (("import os; os.kill(os.getpid(), 9)", "signal 9"), ("", "exit status 0"),
                                  ("import sys; sys.stderr.write('why'); sys.exit(3)", "exit status 3"),
                                  ("print('selftest: PASS')", "exit status 0")):
                VERIFY = self.write("stand-in.py", source)
                for run in (lambda: self.verify([ALIVE]), self.everything):
                    with self.assertRaises(AssertionError) as failed:
                        run()
                    said = str(failed.exception)
                    self.assertIn("verify.py printed no stage0: line last: %s" % ended, said)
                    self.assertIn("stderr %r" % ("why" if "why" in source else ""), said)
                    self.assertIn("stdout %r" % ("selftest: PASS\n" if "print" in source else ""), said)
        finally:
            VERIFY = real

    def test_a_mode_reported_twice_is_incomplete(self):
        # spec: verify.py not_once -- two reports of one mode leave it unknown which to judge
        self.assertEqual(self.everything()[1][-1], "stage0: PASS")
        for mode, line in (("selftest", ALIVE), ("session", session()), ("sync-path", sync()),
                           ("storage-named", alternatives()[0])):
            code, out = self.everything(json.dumps(line))
            self.assertIn("%s: INCOMPLETE reported 2 times" % mode, out)
            self.assertEqual((code, out[-1]), (1, "stage0: INCOMPLETE"), mode)

    def test_failed_trace_hooks_alone_fail_the_job(self):
        # spec: electron/tests/baseline/guest-baseline.sh -- it reports the mode only when trace_hooks.py failed
        self.assertEqual((self.everything()[0], self.everything()[1][-1]), (0, "stage0: PASS"))
        code, out = self.everything('{"mode": "trace-hooks", "status": "failed", "reason": "trace_hooks.py exited 1"}')
        self.assertIn("trace-hooks: FAIL unknown mode", out)
        self.assertEqual((code, out[-1]), (1, "stage0: FAIL"))

    @staticmethod
    def units(**others):
        passed = dict((name, "PASS") for name in verify.STAGE1_UNITS)
        passed["engine-wk"] = "PASS, 1 NOTRUN: cache"
        passed.update((name.replace("_wk", "-wk"), status) for name, status in others.items())
        return [{"name": name, "status": passed[name]} for name in verify.STAGE1_UNITS]

    def stage1(self, which="stage1-before", **changes):
        """The lines of stage-1 lane WHICH when it passes. CHANGES replace the lines of a part, and None drops them."""
        known, = verify.KNOWN_FAILING
        sets = verify.STAGE1_SETS[which]
        found = {
            "lane": [{"lane": which}],
            "pass": [dict(baseline(n, {known: "FAIL"}), set=name, attempt=n) for name in sets for n in range(1, 6)],
            "varying": [{"status": "ok", "lanes": ["a"], "of": 9}],
            "compare": [{"set": name, "status": "ok", "differences": 0} for name in sets[1:]],
            "details": [{"set": name, "status": "ok", "differences": 0} for name in sets[1:]],
            "unit": self.units(),
            "downloads": [{"attempt": 1, "status": "ok"}] if which == "stage1-before" else [],
            "raw": [{"name": "%s-%d" % (name, n), "status": "printed"} for name in sets for n in range(1, 6)],
            "end": [{}]}
        found.update(changes)
        return [dict(one, mode="stage1", part=part) for part in found for one in found[part] or []]

    def test_stage1_passes_beside_stage0_and_both_are_needed(self):
        for lane in ("stage1-before", "stage1-final"):
            code, out = self.everything(*[json.dumps(one) for one in self.stage1(lane)])
            self.assertEqual((code, out[-1]), (0, "stage0: PASS"))
            self.assertTrue(out[-2].startswith("stage1: PASS (%s: 1 of 9 lanes vary" % lane), out)
        code, out = self.everything(*[json.dumps(one) for one in self.stage1(unit=None)])
        self.assertEqual((code, out[-1]), (1, "stage0: PASS"))
        self.assertTrue(out[-2].startswith("stage1: INCOMPLETE unit download_race: no report"), out)

    def test_stage1_without_a_part_never_passes(self):
        for lane in ("stage1-before", "stage1-final"):
            for part in sorted(set(one["part"] for one in self.stage1(lane))):
                verdict = verify.judge_stage1(self.stage1(lane, **{part: None}))
                self.assertTrue(verdict.startswith("INCOMPLETE "), "%s without %s: %s" % (lane, part, verdict))

    def test_stage1_judges_each_part(self):
        passes = [one for one in self.stage1() if one["part"] == "pass"]
        final = [one for one in self.stage1("stage1-final") if one["part"] == "pass"]
        raw = [one for one in self.stage1() if one["part"] == "raw"]
        crash = {"set": "before", "attempt": 6, "status": "incomplete", "reason": "check-suite exit 2", "crashed": True}
        for lane, changes, starts in (
                ("stage1-before", {"pass": passes + [crash]}, "PASS (stage1-before: before pass 6 crashed"),
                ("stage1-before", {"raw": raw[:4] + [dict(raw[4], status="dropped")]}, "INCOMPLETE raw traces not printed: before-5 ("),
                ("stage1-before", {"raw": raw[1:]}, "INCOMPLETE raw traces not printed: before-1 ("),
                ("stage1-before", {"pass": passes + [crash], "raw": raw + [{"name": "before-6", "status": "dropped"}]},
                 "PASS (stage1-before: before pass 6 crashed"),
                ("stage1-before", {"downloads": [{"attempt": 1, "status": "ok", "failed": 0},
                                                 {"attempt": 2, "status": "ok", "failed": 1}]},
                 "PASS (stage1-before: 1 of 9 lanes vary; downloads alone: 2 run(s), no crash; a check failed in downloads run(s) 2)"),
                ("stage1-before", {"pass": passes[1:] + [crash]}, "INCOMPLETE before: 4 of 5 complete passes"),
                ("stage1-before", {"pass": passes[1:] + [baseline(1, set="before", attempt=1)]},
                 "FAIL before pass 1: not the known failure alone: 11-web-contents / a failed load reports the failure passes"),
                ("stage1-final", {"pass": final + [dict(crash, set="after")]}, "FAIL after pass 6 crashed"),
                ("stage1-final", {"pass": final + [dict(crash, set="deferred", crashed=False)]}, "INCOMPLETE deferred pass 6"),
                ("stage1-final", {"compare": [{"set": "after", "status": "ok", "differences": 2},
                                              {"set": "deferred", "status": "ok", "differences": 9}]},
                 "FAIL after traces: 2 difference(s) ("),
                ("stage1-final", {"compare": [{"set": "after", "status": "ok", "differences": 2, "note": "why it may be"},
                                              {"set": "deferred", "status": "ok", "differences": 0}]},
                 "FAIL after traces: 2 difference(s) (stage1-final: after traces: why it may be; 1 of 9 lanes vary"),
                ("stage1-final", {"details": [{"set": "after", "status": "ok", "differences": 0},
                                              {"set": "deferred", "status": "ok", "differences": 1}]},
                 "FAIL deferred checks: 1 difference(s)"),
                ("stage1-before", {"unit": [{"name": name, "status": "FAIL exit 7"} for name in verify.STAGE1_UNITS]},
                 "FAIL unit download_race: FAIL exit 7"),
                ("stage1-before", {"unit": [{"name": name, "status": "NOTRUN x"} for name in verify.STAGE1_UNITS]},
                 "INCOMPLETE unit download_race: NOTRUN x"),
                # a case that waits, one that ought to wait no more, and one that another program may not leave out
                ("stage1-before", {"unit": self.units(engine_wk="PASS, 2 NOTRUN: cache print_operation")},
                 "INCOMPLETE unit engine-wk: PASS, 2 NOTRUN: cache print_operation"),
                ("stage1-before", {"unit": self.units(engine_wk="PASS")}, "INCOMPLETE unit engine-wk: PASS ("),
                ("stage1-before", {"unit": self.units(engine="PASS, 1 NOTRUN: cache")}, "INCOMPLETE unit engine: PASS, 1 NOTRUN: cache"),
                ("stage1-before", {"downloads": [{"attempt": 1, "status": "incomplete", "crashed": True}]}, "PASS ("),
                ("stage1-before", {"downloads": [{"attempt": 1, "status": "incomplete", "reason": "timeout"}]},
                 "INCOMPLETE downloads run 1: timeout"),
                ("stage1-before", {"raw": [{"name": "before-1", "status": "dropped"}]}, "INCOMPLETE raw traces not printed: before-1 before-2 before-3 before-4 before-5 ("),
                ("stage1-before", {"varying": [{"status": "incomplete", "reason": "x"}]}, "INCOMPLETE varying: x"),
                ("stage1-before", {"odd": [{}]}, "FAIL unknown part odd"),
                ("stage1-before", {"lane": [{"lane": "stage1-before"}, {"lane": "stage1-final"}]}, "INCOMPLETE no one lane")):
            verdict = verify.judge_stage1(self.stage1(lane, **changes))
            self.assertTrue(verdict.startswith(starts), "%s: want %s" % (verdict, starts))

    def test_an_unreadable_report_line_is_incomplete(self):
        # spec: verify.py read_reports -- a line that is no report could have been any mode's
        for line in ('{"mode": "selftest", "checks": ', '{"status": "ok"}', '{"mode": 7}', '{"mode": null}'):
            code, out = self.everything(line)
            self.assertIn("log: INCOMPLETE 1 unreadable ELECTRON-PROBE lines", out, line)
            self.assertEqual((code, out[-1]), (1, "stage0: INCOMPLETE"), line)
        self.assertIn("log: 2 unreadable ELECTRON-PROBE lines",
                      self.unfinished_raw(['{"mode": 7}', '{']))

    def unfinished_raw(self, lines):
        log = "".join("ELECTRON-PROBE %s\n" % line for line in lines)
        p = subprocess.Popen([sys.executable, "-B", VERIFY, self.write("log", log), "--unfinished"],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
        out, err = p.communicate()
        self.assertEqual((err, p.returncode), ("", 1))
        return out.splitlines()

    def test_unfinished_tolerates_no_page_only_when_session_loaded_none(self):
        no_page = {"mode": "bridge-world", "status": "incomplete", "reason": "page did not load"}
        self.assertEqual(self.unfinished([ALIVE, session(page_loaded=False), no_page, LANE, SERVER]), [])
        refused_ = ["bridge-world: page did not load"]
        self.assertEqual(self.unfinished([ALIVE, session(), no_page]), refused_)
        for other in ([], [{"mode": "session", "status": "incomplete", "reason": "page did not load"}],
                      [session(page_loaded=False), session(page_loaded=False)]):
            self.assertIn(refused_[0], self.unfinished([ALIVE, no_page] + other))

    def test_unfinished_refuses_every_other_reason(self):
        for reason in ("page world did not answer", "timeout", "crashed: SEGV"):
            stopped = {"mode": "bridge-world", "status": "incomplete", "reason": reason}
            self.assertEqual(self.unfinished([session(page_loaded=False), stopped]), ["bridge-world: " + reason])

    def test_lane_mip_active_noncomparable(self):
        mip = {"installed": True, "disabled": False, "plugins": ["DarkMode.bundle"]}
        self.assert_verdict([ALIVE, lane(mip=mip)],
                            "lane: INCOMPLETE MIP active, so the run is not comparable: DarkMode.bundle",
                            "INCOMPLETE")
        code, out = self.verify([ALIVE, session(), lane(mip=dict(mip, disabled=True))], toy=False)
        self.assertIn("lane: PASS", out)

    def test_lane_missing_is_incomplete(self):
        self.assert_verdict([ALIVE, SERVER], "lane: INCOMPLETE no report", "INCOMPLETE", around=False)
        self.assert_verdict([ALIVE, lane(mip=None)], "lane: INCOMPLETE mip: missing", "INCOMPLETE")
        self.assert_verdict([ALIVE, lane(keychain=None)],
                            "lane: INCOMPLETE keychain: no temporary default keychain", "INCOMPLETE")

    def test_lane_missing_pf_incomplete(self):
        for when in ("pf_before", "pf_after"):
            self.assert_verdict([ALIVE, lane(**{when: None})], "lane: INCOMPLETE %s: missing" % when,
                                "INCOMPLETE")
            self.assert_verdict([ALIVE, lane(**{when: {"enabled": True, "rules": []}})],
                                "lane: INCOMPLETE %s: missing" % when, "INCOMPLETE")

    def test_lane_nonloopback_pass_fails(self):
        for extra in ("pass out all flags S/SA keep state", 'anchor "com.apple/*" all',
                      "pass out quick inet proto tcp from any to any port = 22 flags S/SA keep state"):
            pf = {"enabled": True, "rules": PF_RULES + ["@3 " + extra]}
            self.assert_verdict([ALIVE, lane(pf_after=pf)], "lane: FAIL pf_after: non-loopback pass: " + extra,
                                "FAIL")

    def test_lane_pf_off_or_unblocked_fails(self):
        self.assert_verdict([ALIVE, lane(pf_before={"enabled": False, "rules": PF_RULES})],
                            "lane: FAIL pf_before: PF not enabled", "FAIL")
        self.assert_verdict([ALIVE, lane(pf_before={"enabled": True, "rules": PF_RULES[2:]})],
                            "lane: FAIL pf_before: no block drop all", "FAIL")

    def test_lane_suites_judges_the_filter_the_suites_ran_under(self):
        # spec: guest-run.sh -- the upstream suites run under the same filter as the probes, so a run without
        # its dump after them, or with a filter that let them out, never passes
        self.assert_verdict([ALIVE, LANE, SERVER], "lane-suites: INCOMPLETE no report", "INCOMPLETE", around=False)
        self.assert_verdict([ALIVE, LANE_SUITES, LANE_SUITES], "lane-suites: INCOMPLETE reported 2 times",
                            "INCOMPLETE")
        for pf, line in (({"enabled": False, "rules": PF_RULES}, "FAIL pf_after_suites: PF not enabled"),
                         ({"enabled": True, "rules": []}, "INCOMPLETE pf_after_suites: missing"),
                         ({"enabled": True, "rules": PF_RULES + ["@3 pass out all flags S/SA keep state"]},
                          "FAIL pf_after_suites: non-loopback pass: pass out all flags S/SA keep state")):
            self.assert_verdict([ALIVE, {"mode": "lane-suites", "pf_after_suites": pf}], "lane-suites: " + line,
                                line.split()[0])

    def test_renderer_is_the_system_webkits(self):
        # spec: verify.py WEBKIT_FRAMEWORK -- a WebContent.xpc of any other WebKit copy is not the pinned one's
        for path in ("/x/com.apple.WebKit.WebContent.xpc/y", None,
                     "/tmp/System/Library/Frameworks/WebKit.framework/com.apple.WebKit.WebContent.xpc/y",
                     "/System/Library/Frameworks/WebKit.framework/Versions/A/WebKit"):
            _, out = self.verify([ALIVE, session(renderer=path)], toy=False)
            self.assertIn("session: FAIL renderer: value %s" % json.dumps(path), out)
            profile = dict(SANDBOX["profile"][0], renderer=path)
            self.assertTrue(self.sandbox_verdict(profile=(profile, None)).startswith("sandbox: FAIL profile"), path)

    def test_server_line_missing_or_dead_is_incomplete(self):
        self.assert_verdict([ALIVE, LANE], "server: INCOMPLETE no report", "INCOMPLETE", around=False)
        for dead in ({"mode": "server", "alive": False, "hits": []}, {"mode": "server", "hits": []}):
            self.assert_verdict([ALIVE, dead], "server: INCOMPLETE server.py was not alive at the end",
                                "INCOMPLETE")

    def test_mode_with_no_rules_is_incomplete(self):
        self.assert_verdict([ALIVE, report("empty", {})], "empty: INCOMPLETE no rules", "INCOMPLETE",
                            rules='RULES = {"selftest": [("alive", lambda v: v, False)], "empty": []}')


class PinTest(unittest.TestCase):
    """verify.py's Aqua WebKit comes from components/aquawebkit/version, and fails closed without it."""

    def test_the_checkouts_pin(self):
        here = os.path.dirname(VERIFY)
        with open(os.path.join(here, "..", "..", "..", "components", "aquawebkit", "version")) as pin:
            version = [l.strip()[len("VERSION="):] for l in pin if l.startswith("VERSION=")]
        self.assertEqual([verify.AQUA_WEBKIT], version)
        self.assertEqual(verify.AQUA_WEBKIT_MAPPED, verify.mapped_current_version(verify.AQUA_WEBKIT))

    def test_mapped_current_version(self):
        # spec: verify.py mapped_current_version -- the two releases a 10.9 WebKit was measured on
        for version in ("9625.2.8.11.9.3", "9625.2.8.11.9.1"):
            self.assertEqual(verify.mapped_current_version(version), "625.2.8")
        for version in (None, "", "625.2.8.11.9.3", "9", "9625.2", "9.2.8"):
            self.assertIsNone(verify.mapped_current_version(version), version)

    def pin_beside(self, text):
        d = tempfile.mkdtemp(prefix="test-verify-pin.")
        self.addCleanup(shutil.rmtree, d)
        shutil.copy(VERIFY, d)
        if text is not None:
            with open(os.path.join(d, "aquawebkit-version"), "w") as f:
                f.write(text)
        p = subprocess.Popen([sys.executable, "-B", "-c",
                              "import sys; sys.path.insert(0, sys.argv[1]); import verify; "
                              "print('%s %s' % (verify.AQUA_WEBKIT, verify.AQUA_WEBKIT_MAPPED)); "
                              "print(verify.pinned_webkit(dict(path=verify.WEBKIT_FRAMEWORK + 'Versions/A/WebKit', "
                              "version='9625.2.8.11.9.1', mapped_current_version='625.2.8')))", d],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
        out, err = p.communicate()
        self.assertEqual((p.returncode, err), (0, ""))
        return out.splitlines()

    def test_the_copy_beside_it_is_read(self):
        self.assertEqual(self.pin_beside("VERSION=9625.2.8.11.9.1\nSHA256=0\n"), ["9625.2.8.11.9.1 625.2.8", "True"])

    def test_no_pin_fails_closed(self):
        # a temporary directory has no components/aquawebkit/version three levels up
        for text in (None, "SHA256=0\n", "VERSION=\n"):
            self.assertEqual(self.pin_beside(text), ["None None", "False"], text)


if __name__ == "__main__":
    unittest.main()
