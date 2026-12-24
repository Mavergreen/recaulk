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


def lane(**changes):
    r = {"mode": "lane", "pf_before": {"enabled": True, "rules": PF_RULES},
         "pf_after": {"enabled": True, "rules": PF_RULES},
         "mip": {"installed": False, "disabled": False, "plugins": []}, "keychain": "/tmp/k.keychain"}
    r.update(changes)
    return dict((k, v) for k, v in r.items() if v is not None)


LANE = lane()
SERVER = {"mode": "server", "alive": True, "hits": []}
# what the pinned package's WebKit binary and its Info.plist say
WEBKIT = {"version": "9625.2.8.11.9.1", "mapped_current_version": "625.2.8", "path": "/System/Library/Frameworks/WebKit.framework/Versions/A/WebKit"}


def session(**changes):
    values = {"aqua": "Aqua", "appkit_visible": True, "webkit_version": WEBKIT, "wkwebview_class": True,
              "page_loaded": True, "restart_needed": False,
              "renderer": "/S/L/F/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/"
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
    # order: what the preload saw happen, first to last; recorded, not judged
    "stubs_installed": ({"installed": True, "via": "userScript",
                         "order": ["preload", "handshake", "page-first-script", "preload-microtask"]}, None),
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


# the real table, with one mode after session
LATER_RULES = """
import sys
sys.path.insert(0, %r)
import verify
RULES = dict(verify.RULES)
RULES["later"] = [("ok", lambda v: v is True, False)]
""" % os.path.dirname(VERIFY)
REFUSED = report("session", {"unreachable": {"value": False, "control": True}})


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

    def verify(self, reports, toy=True, rules=None, around=True):
        # as `gh run view --log` prints a job: a prefix before each line, and other lines around them
        if around:  # a whole run also has its lane and server lines
            given = [r.get("mode") for r in reports]
            reports = list(reports) + [r for r in (LANE, SERVER) if r["mode"] not in given]
        log = "job\tstep\t2026-12-24T00:00:00Z noise\n" + "".join(
            "job\tstep\t2026-12-24T00:00:00Z ELECTRON-PROBE %s\n" % json.dumps(r) for r in reports)
        cmd = [sys.executable, "-B", VERIFY, self.write("log", log)]
        if toy or rules:
            cmd += ["--rules", self.write("rules.py", rules or TOY_RULES)]
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
        out, err = p.communicate()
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
        code, out = self.verify([ALIVE, session(), bridge(), context()], toy=False)
        self.assertEqual(out, ["selftest: PASS", "session: PASS", "bridge-world: PASS", "context-bridge: PASS",
                               "lane: PASS", "server: PASS", "stage0: PASS"])
        self.assertEqual(code, 0)

    def test_session_pass(self):
        code, out = self.verify([ALIVE, session(), bridge(), context(), report("later", {"ok": {"value": True}})],
                                rules=LATER_RULES)
        self.assertIn("session: PASS", out)
        self.assertIn("later: PASS", out)
        self.assertEqual(code, 0)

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
                       dict(WEBKIT, version="9625.2.8.11.9.3")):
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

    def unfinished(self, reports):
        log = "".join("ELECTRON-PROBE %s\n" % json.dumps(r) for r in reports)
        p = subprocess.Popen([sys.executable, "-B", VERIFY, self.write("log", log), "--unfinished"],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
        out, err = p.communicate()
        self.assertEqual(err, "")
        self.assertEqual(p.returncode, 1 if out else 0)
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

    def test_server_line_missing_or_dead_is_incomplete(self):
        self.assert_verdict([ALIVE, LANE], "server: INCOMPLETE no report", "INCOMPLETE", around=False)
        for dead in ({"mode": "server", "alive": False, "hits": []}, {"mode": "server", "hits": []}):
            self.assert_verdict([ALIVE, dead], "server: INCOMPLETE server.py was not alive at the end",
                                "INCOMPLETE")

    def test_mode_with_no_rules_is_incomplete(self):
        self.assert_verdict([ALIVE, report("empty", {})], "empty: INCOMPLETE no rules", "INCOMPLETE",
                            rules='RULES = {"selftest": [("alive", lambda v: v, False)], "empty": []}')


if __name__ == "__main__":
    unittest.main()
