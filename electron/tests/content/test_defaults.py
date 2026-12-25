# platform: host-agnostic
# spec: electron/content/defaults-table.md -- a configuration's effective values, and its class, from the table alone
import copy
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.normpath(os.path.join(HERE, "..", "..", "content")))
import contentlib as c  # noqa: E402
import defaultslib as d  # noqa: E402

V9, V28, PASEO = "9.4.4", "28.3.3", "44.12.2"
PRELOAD = {"preload": "/app/preload.js"}
# spec: grammar.md "Classes" -- every A1 key, set as A1 needs it, for a version whose defaults do not
A1_SET = dict(PRELOAD, contextIsolation=True, sandbox=True, enableRemoteModule=False)


class Base(unittest.TestCase):
    def setUp(self):
        self.table = c.load("defaults-table.json")
        self.prefs = c.load("preferences.json")
        self.classes = c.load("classes.json")
        self.enforced = copy.deepcopy(self.classes)
        for x in self.enforced["classes"]:
            x["fixtures"] = {"negative": ["recaulk:t#n"], "positive": ["recaulk:t#p"]}

    def eff(self, version, prefs, **app):
        return d.effective(self.table, version, prefs, app)

    def judge(self, version, prefs, classes=None, handlers=None, unknown_keys=False, **app):
        return d.classify(classes or self.enforced, self.prefs, self.table, version,
                          {"handlers": handlers or [], "preferences": prefs, "unknown_keys": unknown_keys}, app)


class Effective(Base):
    def test_defaults_that_moved(self):
        for v, sandbox, isolation, remote in ((V9, False, False, "available"), (V28, True, True, "unavailable"),
                                              (PASEO, True, True, "unavailable")):
            e = self.eff(v, {})
            self.assertEqual((e["sandbox"], e["contextIsolation"], e["remote"]), (sandbox, isolation, remote), v)

    def test_seam_5_negative_fixture_only_preload(self):
        # spec: interfaces design seam 5 -- {preload} alone, where sandbox defaults true, comes out sandboxed
        self.assertIs(self.eff(PASEO, PRELOAD)["sandbox"], True)

    def test_conditional_defaults(self):
        # spec: electron v28.3.3 shell/browser/web_contents_preferences.cc IsSandboxed
        for k in ("nodeIntegration", "nodeIntegrationInWorker"):
            for v in (V28, PASEO):
                self.assertIs(self.eff(v, {k: True})["sandbox"], False)
                self.assertIs(self.eff(v, {k: True, "sandbox": True})["sandbox"], True)
        for v in (V9, V28, PASEO):
            self.assertIs(self.eff(v, {"webSecurity": False})["allowRunningInsecureContent"], True)
            self.assertIs(self.eff(v, {"webSecurity": False, "allowRunningInsecureContent": False})[
                "allowRunningInsecureContent"], False)

    def test_after_defaults_and_app_wide(self):
        # spec: electron v9.4.4 web_contents_preferences.cc SetDefaults -- sandbox forces nativeWindowOpen
        self.assertIs(self.eff(V9, {"sandbox": True, "nativeWindowOpen": False})["nativeWindowOpen"], True)
        for v in (V9, V28, PASEO):
            self.assertIs(self.eff(v, {"sandbox": False}, enable_sandbox=True)["sandbox"], True)

    def test_partition(self):
        for p, want in (({}, "default"), ({"partition": ""}, "default"), ({"partition": "x"}, "memory"),
                        ({"partition": "persist:x"}, "persist"),
                        ({"session": {"partition": "x"}, "partition": "persist:x"}, "memory")):
            self.assertEqual(self.eff(PASEO, p)["partition"], want)

    def test_unknown_names_and_versions_refuse(self):
        for v, p in ((V28, {"nativeWindowOpen": True}), (V9, {"noSuchPreference": 1})):
            with self.assertRaises(c.ContentError):
                self.eff(v, p)
        with self.assertRaises(c.ContentError):
            self.eff("31.0.0", {})

    def test_unresolved_and_sets_flow_through_conditions(self):
        self.assertEqual(self.eff(PASEO, {"nodeIntegration": d.UNRESOLVED})["sandbox"], d.UNRESOLVED)
        self.assertEqual(self.eff(PASEO, {"nodeIntegration": d.UNRESOLVED, "sandbox": True})["sandbox"], True)


class Children(Base):
    def child(self, v, opener, features=None, override=None, **app):
        return d.window_open(self.table, v, opener, features or {}, override or {}, app)

    def test_security_preferences_are_inherited(self):
        for v in (V9, V28, PASEO):
            e = self.child(v, A1_SET if v == V9 else PRELOAD, {"contextIsolation": False, "nodeIntegration": True})
            self.assertEqual((e["contextIsolation"], e["nodeIntegration"]), (True, False), v)

    def test_a_modern_child_has_no_preload_and_an_old_one_does(self):
        self.assertIsNone(self.child(PASEO, PRELOAD)["preload"])
        self.assertEqual(self.child(V9, A1_SET)["preload"], PRELOAD["preload"])

    def test_node_in_worker_is_inherited_only_where_the_source_says(self):
        # spec: electron lib/browser/guest-window-manager.ts -- v44.12.2 lists nodeIntegrationInWorker, v28.3.3 does not
        f = {"nodeIntegrationInWorker": True}
        self.assertIs(self.child(V28, PRELOAD, f)["nodeIntegrationInWorker"], True)
        self.assertIs(self.child(PASEO, PRELOAD, f)["nodeIntegrationInWorker"], False)

    def test_the_handler_overrides_and_the_session_is_the_openers(self):
        self.assertIs(self.child(PASEO, PRELOAD, None, {"sandbox": False})["sandbox"], False)
        self.assertEqual(self.child(PASEO, {"partition": "x"})["partition"], "memory")


class Matching(Base):
    def test_supported(self):
        for v, p, want in ((PASEO, PRELOAD, "A1-sandboxed"), (PASEO, {}, "A2-no-preload"), (V9, A1_SET, "A1-sandboxed"),
                           (PASEO, dict(PRELOAD, partition="x", spellcheck=False, additionalArguments=["--a"]),
                            "A1-sandboxed")):
            self.assertEqual(self.judge(v, p, handlers=["navigation", "permission", "window_open"]), ("supported", want))

    def test_unenforced_classes_convert_nothing(self):
        self.assertEqual(self.judge(PASEO, PRELOAD, self.classes)[0], "unsupported")

    def test_amendment_3(self):
        # spec: Drydock's amendment 3 A.4 -- its negative fixture, and its positive control
        self.assertEqual(self.judge(V9, {})[0], "unsupported")
        self.assertIn("remote", self.judge(V9, dict(A1_SET, enableRemoteModule=True))[1])
        self.assertNotIn("remote", self.judge(V9, {"enableRemoteModule": False})[1])
        self.assertEqual(self.judge(V9, dict(A1_SET, enableRemoteModule=d.UNRESOLVED))[0], "unresolved")
        self.assertIn("remote_package", self.judge(PASEO, PRELOAD, remote_package=True)[1])

    def test_unsupported(self):
        for p in ({"sandbox": False}, {"nodeIntegration": True}, {"contextIsolation": False}, {"webviewTag": True},
                  {"webSecurity": False}, {"partition": "persist:x"}, {"experimentalFeatures": True},
                  {"enableBlinkFeatures": "X"}, {"plugins": True}):
            self.assertEqual(self.judge(PASEO, dict(PRELOAD, **p))[0], "unsupported", p)

    def test_a_name_the_table_lacks_is_unresolved(self):
        # spec: electron v28.3.3 web_contents_preferences.cc reads commandLineSwitches, which its documentation omits
        self.assertEqual(self.judge(V28, dict(PRELOAD, commandLineSwitches=["no-sandbox"])),
                         ("unresolved", ["commandLineSwitches"]))

    def test_app_rules(self):
        for app in ({"session_preloads": True}, {"switches": ["disable-web-security"]},
                    {"scheme_privileges": ["bypassCSP"]}):
            self.assertEqual(self.judge(PASEO, PRELOAD, **app)[0], "unsupported", app)
        self.assertEqual(self.judge(PASEO, PRELOAD, enable_sandbox=True, fuses=["RunAsNode"])[0], "supported")
        with self.assertRaises(c.ContentError):
            self.judge(PASEO, PRELOAD, no_such_record=True)

    def test_sets_and_precedence(self):
        both = d.one_of(True, False)
        self.assertEqual(self.judge(PASEO, dict(PRELOAD, spellcheck=both)), ("supported", "A1-sandboxed"))
        self.assertEqual(self.judge(PASEO, dict(PRELOAD, sandbox=both))[0], "unsupported")
        # spec: grammar.md "Matching" -- a set that falls in two classes falls in none
        self.assertEqual(self.judge(PASEO, {"preload": d.one_of("/p.js", None)})[0], "unsupported")
        self.assertEqual(self.judge(PASEO, dict(PRELOAD, session=d.UNRESOLVED))[0], "unresolved")
        self.assertEqual(self.judge(PASEO, dict(PRELOAD, session=d.UNRESOLVED, webviewTag=True))[0], "unsupported")
        self.assertEqual(self.judge(PASEO, PRELOAD, unknown_keys=True)[0], "unresolved")
        self.assertEqual(self.judge(PASEO, dict(PRELOAD, spellcheck=d.UNRESOLVED))[0], "supported")

    def test_native_window_open_is_moot_when_sandboxed(self):
        self.assertEqual(self.judge(V9, dict(A1_SET, nativeWindowOpen=False)), ("supported", "A1-sandboxed"))


class Validator(Base):
    def test_accepts_the_stand_in(self):
        d.validate(self.table, self.prefs)
        self.assertIs(self.table["stand_in"], True)

    def test_refuses(self):
        def pref(t, name):
            return [p for p in t["versions"][-1]["preferences"] if p["name"] == name][0]
        for f in (lambda t: t.update(extra=1), lambda t: t.update(format=2),
                  lambda t: t["versions"].reverse(),
                  lambda t: t["versions"][0].update(electron=[["4.0.0", None]]),
                  lambda t: t["versions"][-1]["preferences"].reverse(),
                  lambda t: t["versions"][-1]["preferences"].pop(),
                  lambda t: pref(t, "sandbox")["source"].update(document="nowhere"),
                  lambda t: pref(t, "sandbox")["source"].update(text=""),
                  lambda t: pref(t, "sandbox")["when"][0]["if"][0].update(name="noSuch"),
                  lambda t: pref(t, "nodeIntegration")["when"].append(
                      {"default": True, "if": [{"in": [True], "name": "sandbox"}], "source": pref(t, "sandbox")["source"]}),
                  lambda t: pref(t, "zoomFactor").update(default=1.5),
                  lambda t: t["versions"][-1]["window_open"].update(base="page"),
                  lambda t: t["versions"][-1]["window_open"]["inherit"].reverse(),
                  lambda t: t["versions"][0]["after_defaults"][0].update(set={"noSuch": True}),
                  lambda t: t["versions"][-1]["remote"].update(preference="enableRemoteModule"),
                  lambda t: t["sources"].update(unused={"sha256": "0" * 64, "url": "https://example.invalid/"})):
            t = copy.deepcopy(self.table)
            f(t)
            with self.assertRaises(c.ContentError):
                d.validate(t, self.prefs)


if __name__ == "__main__":
    unittest.main()
