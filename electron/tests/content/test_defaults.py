# platform: host-agnostic
# spec: electron/content/defaults-table.md -- a configuration's effective values, and its class, from the table alone
import copy
import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [os.path.normpath(os.path.join(HERE, "..", "..", "content")), HERE]
import contentlib as c  # noqa: E402
import defaultslib as d  # noqa: E402
import variant  # noqa: E402

V9, V19, V28, PASEO = "9.4.4", "19.1.9", "28.3.3", "44.12.2"
ALL = (V9, V19, V28, PASEO)
PRELOAD = {"preload": "/app/preload.js"}
# spec: grammar.md "Classes" -- every A1 key, set as A1 needs it, for a version whose defaults do not
A1_SET = dict(PRELOAD, contextIsolation=True, sandbox=True, enableRemoteModule=False)
NO_APP = {"enable_sandbox": False, "fuses": [], "remote_package": False, "scheme_privileges": [], "session_preloads": False,
          "switches": [], "web_contents_created": False, "will_attach_webview": False}
# spec: defaults-table.md "Effective values" -- the app-wide records that can change a preference; both are always given
RECORDS = {"enable_sandbox": False, "session_preloads": False}
# spec: electron build/fuses/fuses.json5 at each -- the fuses each version has, as it ships them
FUSES = {V9: []}
FUSES[V19] = ["cookie_encryption=off", "embedded_asar_integrity_validation=off", "node_cli_inspect=on", "node_options=on",
              "only_load_app_from_asar=off", "run_as_node=on"]
FUSES[V28] = sorted(FUSES[V19] + ["load_browser_process_specific_v8_snapshot=off"])
FUSES[PASEO] = sorted(FUSES[V28] + ["grant_file_protocol_extra_privileges=on", "wasm_trap_handlers=on"])


def no_app(version, **app):
    return dict(NO_APP, fuses=FUSES[version], **app) if "fuses" not in app else dict(NO_APP, **app)


NO_HANDLERS = {"navigation": False, "permission": False, "window_open": False}
# spec: getpaseo/paseo v0.22.4 -- the app's own window, scheme and will-attach-webview hook
PASEO_SCHEME = "codeCache+secure+standard+supportFetchAPI"
PASEO_HOOK = {"nodeIntegration": False, "nodeIntegrationInSubFrames": True, "nodeIntegrationInWorker": False,
              "contextIsolation": True, "sandbox": True, "webSecurity": True, "webviewTag": False,
              "allowRunningInsecureContent": False, "preload": "/app/keyboard-preload.js"}


def enforce(cls):
    """spec: grammar.md "A class record" -- a fixture of each sort for every kind (N1)"""
    refs = ["recaulk:t#" + k for k in cls["creations"]]
    cls["fixtures"] = {"negative": refs, "positive": list(refs)}


def fixture_classes(classes):
    """spec: grammar.md "Open" -- C = 0's classes with a test-only A4, and with a persist: store and Paseo's scheme in A3
    and A4. None of that is decided; it shows that the format can hold them without a new I."""
    out = copy.deepcopy(classes)
    embedder, frames = out["classes"][2], copy.deepcopy(out["classes"][0])
    for x in (embedder, frames):
        x["partition"] = {"kind": "any"}
        x["app"]["scheme_privileges"] = {"kind": "subset", "values": [PASEO_SCHEME]}
        enforce(x)
    frames.update(id="A9-test-frames", creations=["browser-window", "webview"])
    frames["preferences"]["nodeIntegrationInSubFrames"] = {"kind": "equals", "value": True}
    frames["preload"]["frames"] = "all"
    out["classes"].append(frames)
    enforce(frames)
    return out


class Base(unittest.TestCase):
    def setUp(self):
        self.table = c.load("defaults-table.json")
        self.prefs = c.load("preferences.json")
        self.classes = c.load("classes.json")
        self.constraints = c.load("constraints.json")
        self.enforced = copy.deepcopy(self.classes)
        for x in self.enforced["classes"]:
            enforce(x)
        self.fixture = fixture_classes(self.enforced)

    def any_session_preloads(self, *ids):
        """spec: C = 0's A2 takes none; these show what the table and the matcher do if a class does"""
        k = copy.deepcopy(self.enforced)
        for x in k["classes"]:
            if x["id"] in ids:
                x["app"]["session_preloads"] = {"kind": "any"}
        return k

    def eff(self, version, prefs, **app):
        return d.effective(self.table, version, prefs, app=dict(RECORDS, **app))

    def judge(self, version, prefs, classes=None, handlers=None, unknown_keys=False, kind="browser-window", **app):
        return d.classify(classes or self.enforced, self.constraints, self.prefs, self.table, version,
                          {"handlers": dict(NO_HANDLERS, **(handlers or {})), "kind": kind, "preferences": prefs,
                           "unknown_keys": unknown_keys}, no_app(version, **app))


class Effective(Base):
    def test_defaults_that_moved(self):
        for v, sandbox, isolation, remote in ((V9, False, False, "available"), (V19, True, True, "unavailable"),
                                              (V28, True, True, "unavailable"), (PASEO, True, True, "unavailable")):
            e = self.eff(v, {})
            self.assertEqual((e["sandbox"], e["contextIsolation"], e["remote"]), (sandbox, isolation, remote), v)

    def test_seam_5_negative_fixture_only_preload(self):
        # spec: interfaces design seam 5 -- {preload} alone, where sandbox defaults true, comes out sandboxed
        self.assertIs(self.eff(PASEO, PRELOAD)["sandbox"], True)

    def test_a_preload_turns_the_sandbox_off_in_19(self):
        # spec: electron v19.1.9 shell/browser/web_contents_preferences.cc IsSandboxed (N10)
        for p, want in (({}, True), (PRELOAD, False), ({"nodeIntegration": True}, False),
                        ({"nodeIntegrationInWorker": True}, False), (dict(PRELOAD, sandbox=True), True),
                        ({"preload": "relative.js"}, True), ({"preload": d.UNRESOLVED}, d.UNRESOLVED)):
            self.assertIs(self.eff(V19, p)["sandbox"], want, p)
        self.assertEqual(self.judge(V19, PRELOAD), ("unsupported", ["sandbox"]))
        self.assertEqual(self.judge(V19, dict(PRELOAD, sandbox=True)), ("supported", "A1-sandboxed"))

    def test_a_session_preload_turns_the_sandbox_off_in_19(self):
        # spec: electron v19.1.9 shell/browser/web_contents_preferences.cc IsSandboxed -- GetValidPreloads (S2)
        for p, app, want in (({}, True, False), ({}, d.UNRESOLVED, d.UNRESOLVED), ({}, False, True),
                             ({"sandbox": True}, True, True), ({"sandbox": True}, d.UNRESOLVED, True),
                             (PRELOAD, d.UNRESOLVED, False)):
            self.assertIs(self.eff(V19, p, session_preloads=app)["sandbox"], want, (p, app))
        self.assertIs(self.eff(V19, {}, session_preloads=True, enable_sandbox=True)["sandbox"], True)
        for v, want in ((V9, False), (V28, True), (PASEO, True)):
            for app in (True, d.UNRESOLVED):
                self.assertIs(self.eff(v, {}, session_preloads=app)["sandbox"], want)
        # with every class at `any`, an unsandboxed page still matches none
        k = self.any_session_preloads("A1-sandboxed", "A2-no-preload")
        self.assertEqual(self.judge(V19, {}, k, session_preloads=True), ("unsupported", ["sandbox"]))
        self.assertEqual(self.judge(V19, {}, k, session_preloads=d.UNRESOLVED)[0], "unresolved")
        self.assertEqual(self.judge(V19, {"sandbox": True}, k, session_preloads=True), ("supported", "A1-sandboxed"))
        self.assertEqual(self.judge(V19, {}, k), ("supported", "A2-no-preload"))

    def test_the_app_wide_records_are_never_assumed(self):
        # spec: defaults-table.md "Effective values" (S2) -- a missing one would read as "not used"
        for v in ALL:
            for app in ({}, {"enable_sandbox": False}, {"session_preloads": False}, dict(RECORDS, session_preloads=None),
                        dict(RECORDS, session_preloads=d.one_of(True, False))):
                for f in (lambda: d.effective(self.table, v, {}, app=app),
                          lambda: d.child(self.table, v, {}, {}, {}, app=app),
                          lambda: d.guest(self.table, v, {}, {}, [{}], app=app)):
                    with self.assertRaises(c.ContentError, msg=(v, app)):
                        f()

    def test_what_a_page_opens_in_19_sees_the_session_preload(self):
        app = dict(RECORDS, session_preloads=True)
        # spec: electron guest-window-manager and guest-view-manager -- the parent's sandbox is inherited where it is on
        for opener, want in (({}, False), ({"sandbox": True}, True)):
            self.assertIs(d.effective(self.table, V19, d.child(self.table, V19, opener, {}, {}, app=app), app=app)[
                "sandbox"], want)
            self.assertIs(d.effective(self.table, V19, d.guest(self.table, V19, opener, {}, [{}], app=app)[0], app=app)[
                "sandbox"], want)

    def test_conditional_defaults(self):
        # spec: electron v28.3.3 shell/browser/web_contents_preferences.cc IsSandboxed
        for k in ("nodeIntegration", "nodeIntegrationInWorker"):
            for v in (V28, PASEO):
                self.assertIs(self.eff(v, {k: True})["sandbox"], False)
                self.assertIs(self.eff(v, {k: True, "sandbox": True})["sandbox"], True)
        for v in ALL:
            self.assertIs(self.eff(v, {"webSecurity": False})["allowRunningInsecureContent"], True)
            self.assertIs(self.eff(v, {"webSecurity": False, "allowRunningInsecureContent": False})[
                "allowRunningInsecureContent"], False)

    def test_after_defaults_and_app_wide(self):
        # spec: electron v9.4.4 web_contents_preferences.cc SetDefaults -- sandbox forces nativeWindowOpen
        self.assertIs(self.eff(V9, {"sandbox": True, "nativeWindowOpen": False})["nativeWindowOpen"], True)
        for v in ALL:
            self.assertIs(self.eff(v, {"sandbox": False}, enable_sandbox=True)["sandbox"], True)

    def test_an_unresolved_app_record_leaves_what_it_sets_unresolved(self):
        # spec: grammar.md "Matching" (N8)
        for v in ALL:
            self.assertIs(self.eff(v, {"sandbox": False}, enable_sandbox=d.UNRESOLVED)["sandbox"], d.UNRESOLVED)
            self.assertIs(self.eff(v, {"sandbox": True}, enable_sandbox=d.UNRESOLVED)["sandbox"], True)

    def test_partition(self):
        for p, want in (({}, "default"), ({"partition": ""}, "default"), ({"partition": "x"}, "memory"),
                        ({"partition": "persist:x"}, "persist"),
                        ({"session": {"partition": "x"}, "partition": "persist:x"}, "memory")):
            self.assertEqual(self.eff(PASEO, p)["partition"], want)

    def test_a_preload_that_is_not_absolute_is_none(self):
        # spec: web_contents_preferences.cc at all four versions -- "preload script must have absolute path." (N16)
        for v in ALL:
            for p in ("", "preload.js", "./preload.js"):
                self.assertIsNone(self.eff(v, {"preload": p})["preload"])

    def test_unknown_names_and_versions_refuse(self):
        for v, p in ((V28, {"commandLineSwitches": ["x"]}), (V9, {"noSuchPreference": 1})):
            with self.assertRaises(c.ContentError):
                self.eff(v, p)
        with self.assertRaises(c.ContentError):
            self.eff("31.0.0", {})

    def test_unresolved_and_sets_flow_through_conditions(self):
        self.assertEqual(self.eff(PASEO, {"nodeIntegration": d.UNRESOLVED})["sandbox"], d.UNRESOLVED)
        self.assertEqual(self.eff(PASEO, {"nodeIntegration": d.UNRESOLVED, "sandbox": True})["sandbox"], True)

    def test_a_value_of_the_wrong_type_is_unresolved(self):
        # spec: defaults-table.md "Effective values" (N7) -- Electron 9 falls back to the default and 28 converts
        for v, n, bad in ((V9, "enableRemoteModule", None), (V9, "enableRemoteModule", 0), (PASEO, "sandbox", None),
                          (PASEO, "sandbox", 1), (PASEO, "sandbox", "true"), (PASEO, "preload", None),
                          (PASEO, "defaultFontSize", True), (PASEO, "additionalArguments", "--a")):
            e = self.eff(v, {n: bad})
            self.assertIs(e[n], d.UNRESOLVED, (v, n, bad))
        self.assertIs(self.eff(V9, {"enableRemoteModule": None})["remote"], d.UNRESOLVED)
        self.assertEqual(self.eff(PASEO, {"zoomFactor": 1.25})["zoomFactor"], 1.25)
        self.assertEqual(self.eff(PASEO, {"offscreen": {"a": 1}})["offscreen"], {"a": 1})
        self.assertIs(self.eff(PASEO, {"sandbox": d.ABSENT})["sandbox"], True)

    def test_what_null_means_is_the_tables_to_say(self):
        # spec: defaults-table.md "A version's row" -- null stands for null and undefined (Drydock's review of ed409dd, R4)
        def set_null(name, value):
            [p for p in self.table["versions"][-1]["preferences"] if p["name"] == name][0]["null"] = value
        self.assertIs(self.eff(PASEO, {"preload": None})["preload"], d.UNRESOLVED)
        set_null("preload", "unset")
        set_null("sandbox", "false")
        d.validate(self.table, self.prefs, self.constraints)
        e = self.eff(PASEO, {"preload": None, "sandbox": None})
        self.assertEqual((e["preload"], e["sandbox"]), (None, False))
        self.assertIs(self.eff(PASEO, {"preload": 0})["preload"], d.UNRESOLVED)

    def test_a_session_that_cannot_be_read(self):
        # spec: Drydock's review of ed409dd, R3
        for s in ({"partition": d.UNRESOLVED}, {}, {"other": 1}, {"partition": 7}):
            self.assertIs(self.eff(PASEO, {"session": s})["partition"], d.UNRESOLVED, repr(s))
        with self.assertRaises(c.ContentError):
            self.eff(PASEO, {"session": {"partition": d.one_of("x", "y")}})
        both = d.one_of("x", "persist:y")
        self.assertEqual(self.judge(PASEO, dict(PRELOAD, session={"partition": both})), ("unsupported", ["partition"]))
        self.assertEqual(self.judge(PASEO, dict(PRELOAD, session={"partition": d.one_of("x", None)})),
                         ("supported", "A1-sandboxed"))

    def test_an_ignored_name_has_no_effect(self):
        # spec: defaults-table.md "A version's row" (N6)
        for v in (V19, V28, PASEO):
            for x in (True, False, None, d.UNRESOLVED):
                p = dict(PRELOAD, sandbox=True, enableRemoteModule=x, nativeWindowOpen=x)
                self.assertEqual(self.judge(v, p), ("supported", "A1-sandboxed"), (v, x))
        # spec: electron v44.12.2 docs/breaking-changes.md "Removed: WebSQL support"; its documentation still lists it
        self.assertEqual(self.judge(PASEO, dict(PRELOAD, enableWebSQL=False))[0], "supported")
        self.assertEqual(self.judge(V28, dict(PRELOAD, enableWebSQL=False)), ("unsupported", ["enableWebSQL"]))


class Children(Base):
    def child(self, v, opener, features=None, overrides=None, **k):
        got = d.child(self.table, v, opener, features or {}, overrides or {}, app=RECORDS, **k)
        return self.eff(v, got)

    def test_security_preferences_are_inherited(self):
        for v in ALL:
            opener = A1_SET if v == V9 else dict(PRELOAD, sandbox=True)
            e = self.child(v, opener, {"contextIsolation": False, "nodeIntegration": True})
            self.assertEqual((e["contextIsolation"], e["nodeIntegration"], e["sandbox"]), (True, False, True), v)

    def test_a_modern_child_has_no_preload_and_an_old_one_does(self):
        for v in (V19, V28, PASEO):
            self.assertIsNone(self.child(v, PRELOAD)["preload"])
        self.assertEqual(self.child(V9, A1_SET)["preload"], PRELOAD["preload"])

    def test_a_page_sets_only_the_names_electron_takes(self):
        # spec: electron lib/browser/parse-features-string.ts allowedWebPreferences at v19.1.9, v28.3.3 and v44.12.2:
        #       zoomFactor, nodeIntegration, javascript, contextIsolation, webviewTag; v9.4.4 guest-window-manager.js
        #       webPreferences has enableRemoteModule too (N4)
        five = ["contextIsolation", "javascript", "nodeIntegration", "webviewTag", "zoomFactor"]
        for v in ALL:
            row = d.version_row(self.table, v)
            self.assertEqual(row["window_open"]["features"], sorted(five + (["enableRemoteModule"] if v == V9 else [])))
            self.assertEqual(row["link_open"]["features"], [])
            f = {"preload": "/evil.js", "webSecurity": False, "nodeIntegrationInWorker": True, "sandbox": False}
            opener = dict(contextIsolation=True, sandbox=True)
            e = self.child(v, opener, f)
            self.assertEqual((e["preload"], e["webSecurity"], e["nodeIntegrationInWorker"], e["sandbox"]),
                             (None, True, False, True), v)
        # spec: a feature a page may set, and the opener does not force
        self.assertIs(self.child(V28, {"nodeIntegration": True}, {"nodeIntegration": True})["nodeIntegration"], True)

    def test_node_in_worker_is_inherited_only_where_the_source_says(self):
        # spec: electron lib/browser/guest-window-manager.ts securityWebPreferences -- v44.12.2 lists it, v28.3.3 does not
        def inherits(v):
            return "nodeIntegrationInWorker" in [i["name"] for i in d.version_row(self.table, v)["window_open"]["inherit"]]
        self.assertEqual([inherits(v) for v in ALL], [False, False, False, True])

    def test_handlers_in_electrons_order(self):
        # spec: electron v19.1.9 guest-window-manager.ts openGuestWindow -- the handler, then new-window (N5)
        def names(v, how="window_open"):
            return [h["name"] for h in d.version_row(self.table, v)[how]["handlers"]]
        self.assertEqual([names(v) for v in ALL], [["new-window"], ["setWindowOpenHandler", "new-window"],
                                                   ["setWindowOpenHandler"], ["setWindowOpenHandler"]])
        o = {"setWindowOpenHandler": {"sandbox": False}}
        self.assertIs(self.child(PASEO, PRELOAD, None, o)["sandbox"], False)
        # spec: v19.1.9 guest-window-manager.ts makeBrowserWindowOptions -- "only used by the |new-window| event"
        late = {"new-window": {"nodeIntegration": True}}
        self.assertIs(self.child(V19, {}, None, late)["nodeIntegration"], False)
        self.assertIs(self.child(V19, {}, None, late, how="link_open")["nodeIntegration"], True)
        with self.assertRaises(c.ContentError):
            self.child(PASEO, {}, None, late)

    def test_the_session_is_the_openers(self):
        # spec: electron_api_web_contents.cc WebContentsCreatedWithFullParams -- the child exists, in its opener's browser
        #       context, before the handler's preferences reach it (N15)
        o = {"setWindowOpenHandler": {"partition": "persist:x", "session": {"partition": "persist:y"}}}
        for v in (V19, V28, PASEO):
            self.assertEqual(self.child(v, {"partition": "x"}, None, o)["partition"], "memory")
            self.assertEqual(self.child(v, {}, None, o)["partition"], "default")
        # spec: v28.3.3 web-contents.ts -new-window -- a link's window is a new BrowserWindow, and v44.12.2
        #       OpenURLInNewWebContents creates it in the opener's
        o = {"setWindowOpenHandler": {"partition": "persist:x"}}
        self.assertEqual(self.child(V28, {"partition": "x"}, None, o, how="link_open")["partition"], "persist")
        self.assertEqual(self.child(PASEO, {"partition": "x"}, None, o, how="link_open")["partition"], "memory")
        self.assertIs(self.child(V9, {"session": {"partition": "x"}}, how="link_open")["partition"], d.UNRESOLVED)

    def test_a_link_from_28_inherits_nothing(self):
        # spec: electron v28.3.3 web-contents.ts -new-window -- openGuestWindow without makeWebPreferences
        opener = {"javascript": False}
        self.assertIs(self.child(V28, opener, how="link_open")["javascript"], True)
        for v in (V9, V19, PASEO):
            self.assertIs(self.child(v, opener, how="link_open")["javascript"], False)

    def test_a_guest_opener_in_9_gives_its_effective_values(self):
        # spec: electron v9.4.4 guest-window-manager.js mergeBrowserWindowOptions -- "Or only inherit webPreferences if it
        #       is a webview."
        opener = {"sandbox": True, "webSecurity": False}
        plain = d.child(self.table, V9, opener, {}, {}, app=RECORDS)
        guest = d.child(self.table, V9, opener, {}, {}, app=RECORDS, opener_kind="webview")
        self.assertNotIn("allowRunningInsecureContent", plain)
        self.assertIs(guest["allowRunningInsecureContent"], True)


class Guests(Base):
    """spec: electron lib/browser/guest-view-manager at v9.4.4 (.js), v19.1.9, v28.3.3 and v44.12.2 (.ts) (N2)"""

    def guest(self, v, embedder, attributes=None, paths=None, page=d.UNRESOLVED, **app):
        return d.guest(self.table, v, embedder, attributes or {}, [{}] if paths is None else paths,
                       app=dict(RECORDS, **app), page=page)

    def request(self, v, **given):
        """An attach request with every key, where nothing is given but what GIVEN has."""
        flags = {"allowpopups", "disablewebsecurity", "nodeintegration", "nodeintegrationinsubframes", "plugins"}
        names = d.guest_attributes(self.table, v) + ["allowpopups", "httpreferrer", "src", "useragent"]
        out = {n: False if n in flags else "" for n in names}
        return dict(dict(out, instanceId=7), **given)

    def test_drydocks_input(self):
        prefs, unknown = self.guest(V9, {"contextIsolation": True, "sandbox": True, "enableRemoteModule": False})
        e = self.eff(V9, prefs)
        self.assertEqual((e["contextIsolation"], e["sandbox"], e["remote"], unknown), (True, True, "unavailable", False))

    def test_remote_is_on_unless_the_attribute_says_false(self):
        # spec: electron v9.4.4 web-view-attributes.ts EnableRemoteModuleAttribute -- getAttribute(name) !== 'false'
        for a, want in (({}, "available"), ({"enableremotemodule": "false"}, "unavailable"),
                        ({"enableremotemodule": ""}, "available")):
            self.assertEqual(self.eff(V9, self.guest(V9, {}, a)[0])["remote"], want)

    def test_attributes(self):
        for v in ALL:
            e = self.eff(v, self.guest(v, {"nodeIntegration": True}, {"nodeintegration": "false", "disablewebsecurity": "",
                                                                      "partition": "persist:x", "blinkfeatures": ""})[0])
            # spec: web-view-attributes.ts BooleanAttribute -- hasAttribute, whatever the text
            self.assertEqual((e["nodeIntegration"], e["webSecurity"], e["partition"], e["enableBlinkFeatures"]),
                             (True, False, "persist", None), v)
        with self.assertRaises(c.ContentError):
            self.guest(PASEO, {}, {"enableremotemodule": "false"})

    def test_a_preload_attribute_is_a_file_url(self):
        # spec: electron web-view-attributes.ts PreloadAttribute.getValue at v9.4.4, v19.1.9, v28.3.3 and v44.12.2
        page = "file:///app/index.html"
        for v in ALL:
            for text, want in (("./guest-preload.js", "/app/guest-preload.js"), ("file:///app/p.js", "/app/p.js"),
                               ("/p.js", "/p.js"), ("https://x.invalid/p.js", None), ("", None)):
                prefs = self.guest(v, {}, {"preload": text}, page=page)[0]
                self.assertEqual(self.eff(v, prefs)["preload"], want, (v, text))
            self.assertIsNone(self.eff(v, self.guest(v, {}, {}, page=page)[0])["preload"])
            self.assertIs(self.guest(v, {}, {"preload": "./p.js"})[0]["preload"], d.UNRESOLVED)
            self.assertIs(self.guest(v, {}, {"preload": d.UNRESOLVED}, page=page)[0]["preload"], d.UNRESOLVED)

    def test_drydocks_relative_preload_is_not_the_class_without_one(self):
        # spec: Drydock's review of ed409dd, R1
        k = copy.deepcopy(self.enforced)
        for x in k["classes"]:
            x["creations"] = sorted(x["creations"] + ["webview"])
            enforce(x)
        for text in ("./guest-preload.js", "file:///app/guest-preload.js"):
            prefs = self.guest(PASEO, {"webviewTag": True}, {"preload": text}, page="file:///app/index.html")[0]
            self.assertEqual(self.judge(PASEO, prefs, k, kind="webview"), ("supported", "A1-sandboxed"))

    def test_file_url(self):
        # spec: https://url.spec.whatwg.org/ -- compared with Node 24.24.0's URL for these inputs
        page = "file:///app/sub/index.html?q=a/b"
        for text, base, want in (
                ("x.js", page, "/app/sub/x.js"), ("../x.js", page, "/app/x.js"), ("../../../x.js", page, "/x.js"),
                (" x.js\n", page, "/app/sub/x.js"), ("a%20b.js", page, "/app/sub/a b.js"), ("a b.js", page, "/app/sub/a b.js"),
                ("x.js?v=1#f", page, "/app/sub/x.js"), ("a\\x.js", page, "/app/sub/a/x.js"),
                ("FILE:///a/../x.js", page, "/x.js"), ("file:/x.js", page, "/x.js"), ("file:x.js", page, "/app/sub/x.js"),
                ("file://localhost/x.js", page, "/x.js"), ("%2e%2e/x.js", page, "/app/x.js"),
                ("file:///x.js", d.UNRESOLVED, "/x.js"), ("file:///x.js", "https://x.invalid/", "/x.js"),
                ("/x.js", "https://x.invalid/a", None), ("x.js", "app://bundle/index.html", None),
                ("https://x.invalid/x.js", d.UNRESOLVED, None), ("data:text/javascript,1", page, None),
                ("x.js", d.UNRESOLVED, d.UNRESOLVED), ("//host/x.js", page, d.UNRESOLVED), ("x.js", "about:blank", d.UNRESOLVED),
                ("a%2fb.js", page, d.UNRESOLVED), ("file:x.js", d.UNRESOLVED, d.UNRESOLVED)):
            got = d.file_url(text, base)
            self.assertTrue(got is want or got == want, (text, base, got))

    def test_the_runtime_refuses_an_attribute_recorded_as_absent(self):
        # spec: grammar.md "Where a value came from" -- Drydock's amendment 5, revision 8, Part B
        for v in ALL:
            names = d.guest_attributes(self.table, v)
            self.assertIn("webpreferences", names)
            self.assertEqual("enableremotemodule" in names, v == V9)
            absent = {n: {"provenance": "enforced", "value": None} for n in names}
            def check(recorded, **request):
                d.check_guest_attributes(self.table, v, recorded, self.request(v, **request))
            check(absent)
            check(absent, src="https://x.invalid/", useragent="x", httpreferrer="", allowpopups=True)
            flags = {"plugins", "nodeintegration", "nodeintegrationinsubframes", "disablewebsecurity"}
            for n in names:
                on, off, wrong = (True, False, "") if n in flags else ("x", "", True)
                check(absent, **{n: off})
                for bad in (on, wrong, None):
                    with self.assertRaises(c.ContentError, msg=(n, bad)):
                        check(absent, **{n: bad})
            for bad in ({"WebPreferences": "sandbox=no"}, {"noSuch": ""}, {"src": True}, {"allowpopups": ""},
                        {"instanceId": "7"}, {"instanceId": True}, {"instanceId": None}, {"instanceId": 7.5},
                        {"disablePopups": True}):
                with self.assertRaises(c.ContentError, msg=repr(bad)):
                    check(absent, **bad)
            # spec: grammar.md "Where a value came from" -- a request that lacks any key refuses
            for n in self.request(v):
                with self.assertRaises(c.ContentError, msg=n):
                    d.check_guest_attributes(self.table, v, absent, {k: x for k, x in self.request(v).items() if k != n})
            check(dict(absent, plugins={"provenance": "explicit", "value": True}), plugins=True)
            for bad in ({"provenance": "enforced", "value": True}, {"provenance": "unresolved", "value": True},
                        {"provenance": "guessed", "value": None}, {"value": None}, {"provenance": "explicit", "value": [True]},
                        {"provenance": "explicit", "value": [None, False]}, {"provenance": "unresolved", "value": [None, True]},
                        {"provenance": "explicit", "value": ""}):
                with self.assertRaises(c.ContentError, msg=repr(bad)):
                    check(dict(absent, plugins=bad))
            with self.assertRaises(c.ContentError):
                check({k: x for k, x in absent.items() if k != "plugins"})

    def test_an_attribute_that_cannot_be_read_can_be_recorded(self):
        # spec: grammar.md "Where a value came from" (S1) -- Paseo's computed partition
        for v in ALL:
            def check(record, text, name="partition"):
                r = {n: {"provenance": "enforced", "value": None} for n in d.guest_attributes(self.table, v)}
                d.check_guest_attributes(self.table, v, dict(r, **{name: record}), self.request(v, **{name: text}))
            unread = {"provenance": "unresolved", "value": None}
            for text in ("persist:x", ""):
                check(unread, text)
                for value in (["a", "b"], ["a", None], ["persist:x", None]):
                    check({"provenance": "explicit", "value": sorted(value, key=c.canonical)}, text)
            for flag in (True, False):
                check(unread, flag, "plugins")
                check({"provenance": "explicit", "value": [None, True]}, flag, "plugins")
            for bad in (["b", "a"], ["a"], [], ["a", "a"], ["", "a"], ["a", True], ["a", ["b"]]):
                with self.assertRaises(c.ContentError, msg=repr(bad)):
                    check({"provenance": "explicit", "value": bad}, "a")
            # the text's type is still checked
            with self.assertRaises(c.ContentError):
                check(unread, True)

    def test_an_attributes_set_of_values(self):
        # spec: grammar.md "Where a value came from" (S1)
        for v in ALL:
            got = self.guest(v, {}, {"partition": d.one_of("persist:x", None), "plugins": d.one_of("", None),
                                     "webpreferences": d.one_of({"images": False}, None)})[0]
            self.assertEqual(sorted(got["plugins"]), [False, True])
            self.assertEqual(set(got["partition"]), {"persist:x", d.ABSENT})
            self.assertEqual(set(got["images"]), {False, d.ABSENT})
            got, unknown = self.guest(v, {}, {"partition": d.one_of("persist:x", d.UNRESOLVED)})
            self.assertEqual((got["partition"], unknown), (d.UNRESOLVED, False))
            self.assertIs(self.guest(v, {}, {"webpreferences": d.one_of(None, d.UNRESOLVED)})[1], True)
        self.assertEqual(self.guest(PASEO, {}, {"plugins": d.one_of("", None)}, [{"plugins": False}])[0]["plugins"], False)
        self.assertIsNone(self.guest(PASEO, {}, {"plugins": d.one_of("", None)}, [None]))

    def test_the_embedder_wins_over_the_page_and_the_hook_over_both(self):
        a = {"webpreferences": {"contextIsolation": False, "sandbox": False}, "nodeintegration": ""}
        for v in ALL:
            embedder = {"contextIsolation": True, "sandbox": True, "nodeIntegration": False}
            e = self.eff(v, self.guest(v, embedder, a)[0])
            self.assertEqual((e["contextIsolation"], e["sandbox"], e["nodeIntegration"]), (True, True, False), v)
            e = self.eff(v, self.guest(v, embedder, a, [{"sandbox": False}])[0])
            self.assertIs(e["sandbox"], False, v)

    def test_the_hook_rule(self):
        # spec: grammar.md "Matching" -- a literal on every path is the guest's value; a path that cancels makes no guest
        embedder = {"webviewTag": True}
        a = {"nodeintegrationinsubframes": d.UNRESOLVED}
        def value(paths):
            return self.guest(PASEO, embedder, a, paths)[0].get("nodeIntegrationInSubFrames")
        self.assertIs(value([None, {"nodeIntegrationInSubFrames": True}]), True)
        self.assertEqual(value([{"nodeIntegrationInSubFrames": True}, {"nodeIntegrationInSubFrames": False}]),
                         d.one_of(True, False))
        b = {"plugins": ""}
        got = self.guest(PASEO, embedder, b, [{"plugins": False}, {}])[0]["plugins"]
        self.assertEqual(got, d.one_of(False, True))
        self.assertIs(self.guest(PASEO, embedder, b, [{"plugins": d.ABSENT}])[0].get("plugins", d.ABSENT), d.ABSENT)
        self.assertIsNone(self.guest(PASEO, embedder, a, [None, None]))
        self.assertIs(self.guest(PASEO, embedder, {}, [d.UNRESOLVED])[1], True)

    def test_the_hook_cannot_move_an_old_guests_partition(self):
        # spec: guest-view-manager at v9.4.4 and v19.1.9 creates the guest, with params.partition, before the hook
        for v, want in ((V9, "memory"), (V19, "memory"), (V28, "persist"), (PASEO, "persist")):
            p = self.guest(v, {}, {"partition": "x"}, [{"partition": "persist:y"}])[0]
            self.assertEqual(self.eff(v, p)["partition"], want, v)


class WebviewClasses(Base):
    """spec: grammar.md "Family A" -- A3, and what is still open, in test-only classes"""
    MAIN = dict(PRELOAD, additionalArguments=["--a"], contextIsolation=True, nodeIntegration=False, webviewTag=True)

    def test_the_format_holds_them(self):
        c.validate_classes(self.fixture, self.constraints, self.prefs)

    def test_paseos_window_is_a3(self):
        # spec: getpaseo/paseo v0.22.4 dist/main.js -- webviewTag, a preload, a hook, and electron-log's session preload
        on = dict(session_preloads=True, will_attach_webview=True)
        self.assertEqual(self.judge(PASEO, self.MAIN, **on), ("supported", "A3-webview-embedder"))
        for only in ("A1-sandboxed", "A2-no-preload"):
            k = copy.deepcopy(self.enforced)
            k["classes"] = [x for x in k["classes"] if x["id"] == only]
            self.assertEqual(self.judge(PASEO, self.MAIN, k, **on)[0], "unsupported", only)
        for kind in ("browser-view", "web-contents-view"):
            self.assertEqual(self.judge(PASEO, self.MAIN, kind=kind, **on), ("supported", "A3-webview-embedder"))
        for kind in ("window-open", "webview", "utility-process"):
            self.assertEqual(self.judge(PASEO, self.MAIN, kind=kind, **on)[0], "unsupported", kind)
        # its scheme's privileges join the list once the runtime enforces them
        self.assertEqual(self.judge(PASEO, self.MAIN, scheme_privileges=[PASEO_SCHEME], **on),
                         ("unsupported", ["scheme_privileges"]))
        # an embedder with no preload at all is in no class
        self.assertEqual(self.judge(PASEO, {"webviewTag": True})[0], "unsupported")
        self.assertEqual(self.judge(PASEO, dict(self.MAIN, sandbox=False), **on)[0], "unsupported")

    def test_a_popup_cannot_hold_a_webview(self):
        # spec: electron parse-features-string.ts allowedWebPreferences -- a page may ask for webviewTag, and its opener's
        #       true does not stop it. A3 leaves window-open out, so no class takes the popup
        app = dict(RECORDS, session_preloads=True)
        for asks, want in (({}, ("supported", "A1-sandboxed")), ({"webviewTag": True}, None), ({"zoomFactor": 2}, (
                "supported", "A1-sandboxed"))):
            p = d.child(self.table, PASEO, self.MAIN, asks, {}, app=app)
            got = self.judge(PASEO, p, kind="window-open", session_preloads=True)
            self.assertEqual(got if want else got[0], want or "unsupported", asks)
        # one that has a preload of its own, from the app's handler, does not get past it either
        p = d.child(self.table, PASEO, self.MAIN, {"webviewTag": True}, {"setWindowOpenHandler": PRELOAD}, app=app)
        self.assertEqual(self.judge(PASEO, p, kind="window-open")[0], "unsupported")

    def test_c0_enforces_none_of_them(self):
        # spec: grammar.md "A class record" -- no fixtures, so nothing converts, whatever it matches
        for p, on in ((PRELOAD, {}), ({}, {}), ({}, dict(session_preloads=True)), (self.MAIN, {}),
                      (self.MAIN, dict(session_preloads=True))):
            self.assertEqual(self.judge(PASEO, p, self.classes, **on), ("unsupported", ["fixtures"]))
        for side in ("negative", "positive"):
            k = copy.deepcopy(self.classes)
            for x in k["classes"]:
                x["fixtures"][side] = ["recaulk:t#" + n for n in x["creations"]]
            self.assertEqual(self.judge(PASEO, self.MAIN, k)[0], "unsupported", side)

    def test_a_kind_added_to_an_enforced_class_is_not_enforced(self):
        # spec: grammar.md "A class record" (N1) -- what stage 3 does: a guest joins A1
        k = copy.deepcopy(self.enforced)
        a1 = k["classes"][0]
        a1["creations"] = sorted(a1["creations"] + ["webview"])
        c.validate_classes(k, self.constraints, self.prefs)
        self.assertEqual(self.judge(PASEO, PRELOAD, k), ("supported", "A1-sandboxed"))
        self.assertEqual(self.judge(PASEO, PRELOAD, k, kind="webview"), ("unsupported", ["fixtures"]))
        for side in ("negative", "positive"):
            a1["fixtures"][side] = sorted(a1["fixtures"][side] + ["recaulk:t#webview-x"])
            self.assertEqual(self.judge(PASEO, PRELOAD, k, kind="webview")[0],
                             "supported" if side == "positive" else "unsupported")

    def test_paseos_window(self):
        k = dict(classes=self.fixture, scheme_privileges=[PASEO_SCHEME], will_attach_webview=True)
        self.assertEqual(self.judge(PASEO, self.MAIN, **k), ("supported", "A3-webview-embedder"))
        self.assertEqual(self.judge(PASEO, self.MAIN, kind="webview", **k), ("unsupported", ["kind"]))
        self.assertEqual(self.judge(PASEO, self.MAIN, scheme_privileges=[PASEO_SCHEME])[0], "unsupported")

    def test_a_schemes_privileges_are_compared_whole(self):
        for item in ("standard", "codeCache+standard+supportFetchAPI", "none", "built-in"):
            self.assertEqual(self.judge(PASEO, self.MAIN, self.fixture, scheme_privileges=[item]),
                             ("unsupported", ["scheme_privileges"]))
        for item in ("standard+secure", "secure+secure", "", "secure+", "none+secure"):
            with self.assertRaises(c.ContentError):
                self.judge(PASEO, self.MAIN, self.fixture, scheme_privileges=[item])

    def guest(self, attributes, hook=PASEO_HOOK):
        prefs, unknown = d.guest(self.table, PASEO, self.MAIN, attributes, [None, hook], app=RECORDS)
        return self.judge(PASEO, prefs, self.fixture, unknown_keys=unknown, kind="webview")

    def test_paseos_guest(self):
        self.assertEqual(self.guest({"partition": d.UNRESOLVED}), ("supported", "A9-test-frames"))
        self.assertEqual(self.guest({"partition": d.UNRESOLVED}, dict(PASEO_HOOK, sandbox=False))[0], "unsupported")

    def test_the_hook_alone_does_not_settle_paseos_guest(self):
        # spec: the hook sets no isolation preference, so an unread webpreferences attribute still blocks
        got = self.guest({"webpreferences": d.UNRESOLVED})
        self.assertEqual(got[0], "unresolved")
        self.assertIn("enableBlinkFeatures", got[1])
        self.assertNotIn("sandbox", got[1])

    def test_each_guest_falls_in_one_class(self):
        both = dict(PASEO_HOOK, nodeIntegrationInSubFrames=d.one_of(True, False))
        both["preload"] = "/p.js"
        k = copy.deepcopy(self.fixture)
        k["classes"][0]["creations"] = sorted(k["classes"][0]["creations"] + ["webview"])
        enforce(k["classes"][0])
        self.assertEqual(self.judge(PASEO, both, k, kind="webview"), ("unsupported", ["nodeIntegrationInSubFrames"]))


class Matching(Base):
    def test_supported(self):
        on = dict(navigation=True, permission=True, window_open=True)
        for v, p, want in ((PASEO, PRELOAD, "A1-sandboxed"), (PASEO, {}, "A2-no-preload"), (V9, A1_SET, "A1-sandboxed"),
                           (PASEO, dict(PRELOAD, partition="x", spellcheck=False, additionalArguments=["--a"]),
                            "A1-sandboxed")):
            self.assertEqual(self.judge(v, p, handlers=on), ("supported", want))

    def test_a_session_preload_is_a_preload(self):
        # spec: grammar.md "Matching" (S3)
        k, on = self.any_session_preloads("A1-sandboxed"), dict(session_preloads=True)
        self.assertEqual(self.judge(PASEO, {}, k, **on), ("supported", "A1-sandboxed"))
        self.assertEqual(self.judge(PASEO, {}, k, kind="window-open", **on), ("supported", "A1-sandboxed"))
        self.assertEqual(self.judge(PASEO, PRELOAD, k, **on), ("supported", "A1-sandboxed"))
        self.assertEqual(self.judge(PASEO, {}, k), ("supported", "A2-no-preload"))
        # one of the two is certain, and then the other does not matter
        self.assertEqual(self.judge(PASEO, {"preload": d.UNRESOLVED}, k, **on), ("supported", "A1-sandboxed"))
        self.assertEqual(self.judge(PASEO, PRELOAD, k, session_preloads=d.UNRESOLVED), ("supported", "A1-sandboxed"))
        self.assertEqual(self.judge(PASEO, {}, k, session_preloads=d.UNRESOLVED)[0], "unresolved")
        self.assertIn("preload", self.judge(PASEO, {}, k, session_preloads=d.UNRESOLVED)[1])

    def test_a1_takes_session_preloads_and_a2_does_not(self):
        # spec: grammar.md "Family A" -- the maintainer's decision, 2026-12-25
        by = {x["id"]: x["app"]["session_preloads"]["kind"] for x in self.classes["classes"]}
        self.assertEqual(by, {"A1-sandboxed": "any", "A2-no-preload": "none", "A3-webview-embedder": "any"})
        for p in ({}, PRELOAD):
            self.assertEqual(self.judge(PASEO, p, session_preloads=True), ("supported", "A1-sandboxed"))
        self.assertEqual(self.judge(PASEO, {}), ("supported", "A2-no-preload"))
        k = copy.deepcopy(self.enforced)
        k["classes"] = [x for x in k["classes"] if x["id"] == "A2-no-preload"]
        self.assertEqual(self.judge(PASEO, {}, k, session_preloads=True)[0], "unsupported")

    def test_a_session_preload_in_16_to_19_needs_an_explicit_sandbox(self):
        # spec: defaults-table.md "Effective values" (S2) -- with C = 0's own classes
        for p in ({}, PRELOAD, {"webviewTag": True}):
            self.assertEqual(self.judge(V19, p, session_preloads=True), ("unsupported", ["sandbox"]), p)
        self.assertEqual(self.judge(V19, {}, session_preloads=d.UNRESOLVED)[0], "unresolved")
        self.assertEqual(self.judge(V19, {"sandbox": True}, session_preloads=True), ("supported", "A1-sandboxed"))
        self.assertEqual(self.judge(V19, {"sandbox": True, "webviewTag": True}, session_preloads=True),
                         ("supported", "A3-webview-embedder"))
        self.assertEqual(self.judge(V19, {}, session_preloads=True, enable_sandbox=True), ("supported", "A1-sandboxed"))

    def test_the_creations_kind_must_be_the_classes(self):
        # spec: grammar.md "A class record" (N3)
        self.assertEqual(self.judge(PASEO, {}, kind="utility-process"), ("unsupported", ["kind"]))
        self.assertEqual(self.judge(PASEO, {}, kind="webview"), ("unsupported", ["kind"]))
        for k in ("browser-view", "browser-window", "web-contents-view", "window-open"):
            self.assertEqual(self.judge(PASEO, {}, kind=k), ("supported", "A2-no-preload"))
        with self.assertRaises(c.ContentError):
            self.judge(PASEO, {}, kind="tray")

    def test_unenforced_classes_convert_nothing(self):
        self.assertEqual(self.judge(PASEO, PRELOAD, self.classes)[0], "unsupported")

    def test_amendment_3(self):
        # spec: Drydock's amendment 3 A.4 -- its negative fixture, and its positive control
        self.assertEqual(self.judge(V9, {})[0], "unsupported")
        self.assertIn("remote", self.judge(V9, dict(A1_SET, enableRemoteModule=True))[1])
        self.assertNotIn("remote", self.judge(V9, {"enableRemoteModule": False})[1])
        for x in (d.UNRESOLVED, None, 0):
            self.assertEqual(self.judge(V9, dict(A1_SET, enableRemoteModule=x)), ("unresolved", ["remote"]))
        self.assertIn("remote_package", self.judge(PASEO, PRELOAD, remote_package=True)[1])

    def test_unsupported(self):
        for p in ({"sandbox": False}, {"nodeIntegration": True}, {"contextIsolation": False},
                  {"webSecurity": False}, {"partition": "persist:x"}, {"experimentalFeatures": True},
                  {"enableBlinkFeatures": "X"}, {"plugins": True}, {"javascript": False}, {"images": False},
                  {"webgl": False}):
            self.assertEqual(self.judge(PASEO, dict(PRELOAD, **p))[0], "unsupported", p)

    def refusing(self, *kinds):
        k = copy.deepcopy(self.fixture)
        k["always_refused"] = list(kinds)
        k["classes"] = [x for x in k["classes"] if x["id"] != "A9-test-frames"]
        return k

    def test_a_kind_that_is_always_refused(self):
        # spec: grammar.md "Kinds that are always refused" -- Drydock's amendment 5, revision 8, Part C
        k, app = self.refusing("webview"), dict(will_attach_webview=True)
        self.assertEqual(self.judge(PASEO, {"sandbox": d.UNRESOLVED}, k, kind="webview", **app), ("refused", ["webview"]))
        self.assertEqual(self.judge(PASEO, {}, k, kind="webview", unknown_keys=True, **app), ("refused", ["webview"]))
        # its embedder still needs a class, and so does every other kind
        main = dict(PRELOAD, webviewTag=True)
        self.assertEqual(self.judge(PASEO, main, k, **app), ("supported", "A3-webview-embedder"))
        self.assertEqual(self.judge(PASEO, main, k, **dict(app, switches=["x"]))[0], "unsupported")
        self.assertEqual(self.judge(PASEO, main, dict(self.enforced, always_refused=["webview"]), **app),
                         ("supported", "A3-webview-embedder"))
        self.assertEqual(self.judge(PASEO, {}, k, kind="utility-process"), ("unsupported", ["kind"]))
        # once a later C lifts the mark, the same record needs a class again
        self.assertEqual(self.judge(PASEO, {"sandbox": d.UNRESOLVED}, self.refusing(), kind="webview")[0], "unsupported")

    def test_what_may_be_always_refused(self):
        inv = c.load("inventory.json")
        def status(value, *ids):
            out = copy.deepcopy(inv)
            for e in out["entries"]:
                if e["id"] in ids:
                    e["status"] = value
            return out
        guest = ("api:WebviewTag@preload", "api:WebviewTag@renderer")
        def check(k, i):
            c.validate_classes(k, self.constraints, self.prefs)
            c.check_refused_entries(k, i)
        check(self.refusing("webview"), status("unavailable", *guest))
        check(self.refusing(), inv)
        for i in (inv, status("unavailable", guest[0]), status("full", *guest)):
            with self.assertRaises(c.ContentError):
                check(self.refusing("webview"), i)
        with self.assertRaises(c.ContentError):
            check(self.refusing("browser-window"), status("unavailable", "api:BrowserWindow"))
        for kinds in (["tray"], ["webview", "utility-process"], ["webview", "webview"], "webview"):
            k = self.refusing()
            k["always_refused"] = kinds
            with self.assertRaises(c.ContentError, msg=repr(kinds)):
                check(k, status("unavailable", *guest))
        # an enforced class may not cover it, and one with no fixtures enforces nothing
        k = copy.deepcopy(self.fixture)
        k["always_refused"] = ["webview"]
        with self.assertRaises(c.ContentError):
            check(k, status("unavailable", *guest))
        with self.assertRaises(c.ContentError):
            self.judge(PASEO, PRELOAD, k)
        for x in k["classes"]:
            if "webview" in x["creations"]:
                x["fixtures"] = {"negative": [], "positive": []}
        check(k, status("unavailable", *guest))

    def test_switches_that_the_runtime_checks(self):
        # spec: grammar.md "Switches whose names cannot be read" -- Drydock's amendment 5, revision 8, Part D
        self.assertEqual(self.judge(PASEO, PRELOAD, switches=[d.ENFORCED]), ("supported", "A1-sandboxed"))
        self.assertEqual(self.judge(PASEO, PRELOAD, switches=["no-sandbox", d.ENFORCED]), ("unsupported", ["switches"]))
        self.assertEqual(self.judge(PASEO, PRELOAD, switches=[d.UNRESOLVED])[0], "unresolved")
        self.assertEqual(self.judge(PASEO, PRELOAD, switches=[d.ENFORCED, d.UNRESOLVED])[0], "unresolved")
        for bad in ({"scheme_privileges": [d.ENFORCED]}, {"fuses": [d.ENFORCED]}, {"switches": d.ENFORCED},
                    {"remote_package": d.ENFORCED}):
            with self.assertRaises(c.ContentError, msg=repr(bad)):
                self.judge(PASEO, PRELOAD, **bad)

    def test_the_key_electron_adds_to_a_guest_is_known(self):
        # spec: electron guest-view-manager at v9.4.4, v19.1.9, v28.3.3 and v44.12.2 makeWebPreferences -- disablePopups
        guest = dict(PASEO_HOOK, partition="x")
        for x in (True, False):
            self.assertEqual(self.judge(PASEO, dict(guest, disablePopups=x), self.fixture, kind="webview"),
                             ("supported", "A9-test-frames"))
        self.assertEqual(self.judge(PASEO, dict(guest, other=1), self.fixture, kind="webview"), ("unresolved", ["other"]))
        self.assertEqual(self.judge(PASEO, dict(PRELOAD, disablePopups=True)), ("unresolved", ["disablePopups"]))

    def switches(self, *values, second=None):
        k = copy.deepcopy(self.enforced)
        for x in k["classes"]:
            x["app"]["switches"] = {"kind": "subset", "values": list(values)}
        if second is not None:
            k["classes"][1]["app"]["switches"]["values"] = second
        return k

    def test_no_class_takes_any_switch(self):
        # spec: grammar.md "Switches whose names cannot be read" -- `any` would let disable-web-security through (T3)
        k = self.switches()
        k["classes"][0]["app"]["switches"] = {"kind": "any"}
        with self.assertRaises(c.ContentError):
            c.validate_classes(k, self.constraints, self.prefs)
        with self.assertRaises(c.ContentError):
            c.check_switch(k, ["A1-sandboxed"], "disable-web-security")
        k["classes"][0]["app"]["switches"] = {"kind": "none"}
        c.validate_classes(k, self.constraints, self.prefs)
        with self.assertRaises(c.ContentError):
            c.check_switch(k, ["A1-sandboxed"], "lang")

    def test_what_a_class_may_list(self):
        # spec: grammar.md "Switches whose names cannot be read" (T4)
        for good in (["lang"], ["disable-features=A"], ["disable-features=A", "disable-features=B"], ["lang="],
                     ["x=a=b"], ["x=A, b"], ["v8-cache-options=code"]):
            c.validate_classes(self.switches(*good), self.constraints, self.prefs)
        for bad in ([""], ["--lang"], ["-lang"], ["Lang"], ["=x"], ["--lang=en"], ["Lang=en"], ["la ng"], ["lang", "lang=en"],
                    ["disable-features"], ["js-flags"], ["lang\n"], ["lang", "lang"]):
            with self.assertRaises(c.ContentError, msg=repr(bad)):
                c.validate_classes(self.switches(*bad), self.constraints, self.prefs)

    def test_a_listed_value_is_the_only_one(self):
        k = self.switches("disable-features=A", "disable-features=B", "lang", "x=", "y=a=b",
                          second=["disable-features=A", "lang=en"])
        one, both = ["A1-sandboxed"], ["A1-sandboxed", "A2-no-preload"]
        for ids, name, value in ((one, "disable-features", "A"), (one, "disable-features", "B"), (one, "lang", "en"),
                                 (one, "lang", None), (one, "lang", "a=b"), (one, "x", None), (one, "x", ""),
                                 (one, "y", "a=b"), (both, "disable-features", "A"), (both, "lang", "en")):
            c.check_switch(k, ids, name, value)
        for ids, name, value in ((one, "disable-features", None), (one, "disable-features", "A,B"),
                                 (one, "disable-features", "a"), (one, "disable-features", "A "), (one, "x", "1"),
                                 (one, "disable-features=A", None), (one, "disable-features=A", ""), (one, "y", "a"),
                                 (one, "y=a", "b"), (both, "disable-features", "B"), (both, "lang", "de"),
                                 (one, "lang", 7), (one, "lang", True)):
            with self.assertRaises(c.ContentError, msg=(ids, name, value)):
                c.check_switch(k, ids, name, value)
        for text in ("--disable-features=A", "-y=a=b", "--x", "--x=", "--lang"):
            c.check_argument(k, one, text)
        for text in ("--disable-features", "--disable-features=A,B", "--disable-features==A", "--y=a", "--x=1"):
            with self.assertRaises(c.ContentError, msg=text):
                c.check_argument(k, one, text)

    def test_a_recorded_switch_and_its_value(self):
        # spec: grammar.md "App-wide records" -- name=value as the app gives it, name= for no value, name for one unread
        k = self.switches("disable-features=A", "lang", "x=")
        for items in (["disable-features=A"], ["lang"], ["lang="], ["lang=en"], ["lang=a", "lang=b=c"], ["x="],
                      ["disable-features=A", "lang=en", d.ENFORCED]):
            self.assertEqual(self.judge(PASEO, PRELOAD, k, switches=items), ("supported", "A1-sandboxed"), items)
        for items in (["disable-features=B"], ["disable-features="], ["disable-features=A", "disable-features=B"], ["x=1"],
                      ["Lang=en"], ["--lang=en"], ["=en"], ["no-sandbox"], ["no-sandbox=", d.ENFORCED],
                      ["disable-features", "no-sandbox"]):
            self.assertEqual(self.judge(PASEO, PRELOAD, k, switches=items), ("unsupported", ["switches"]), items)
        # an unread value is the runtime's to check, where every class the app uses lists the name in some form (U2)
        for items in (["disable-features"], ["x"], ["disable-features", d.ENFORCED]):
            self.assertEqual(self.judge(PASEO, PRELOAD, k, switches=items), ("supported", "A1-sandboxed"), items)
        for items in (["disable-features", d.UNRESOLVED], [d.UNRESOLVED]):
            self.assertEqual(self.judge(PASEO, PRELOAD, k, switches=items), ("unresolved", ["switches"]), items)
        for items in (["disable"], ["disable-features-x"], ["Lang"], [""]):
            self.assertEqual(self.judge(PASEO, PRELOAD, k, switches=items), ("unsupported", ["switches"]), items)
        k = self.switches("disable-features=A", second=["lang"])
        self.assertEqual(self.judge(PASEO, PRELOAD, k, switches=["disable-features"])[0], "supported")
        self.assertEqual(self.judge(PASEO, {}, k, switches=["lang"]), ("supported", "A2-no-preload"))
        self.assertEqual(self.judge(PASEO, {}, k, switches=["disable-features"])[0], "unsupported")
        # and the call is still refused unless the value is the listed one
        c.check_switch(k, ["A1-sandboxed"], "disable-features", "A")
        for value in ("B", "", None):
            with self.assertRaises(c.ContentError, msg=value):
                c.check_switch(k, ["A1-sandboxed"], "disable-features", value)

    def test_the_runtime_checks_each_switch(self):
        k = copy.deepcopy(self.enforced)
        k["classes"][0]["app"]["switches"] = {"kind": "subset", "values": ["force-color-profile", "lang"]}
        k["classes"][1]["app"]["switches"] = {"kind": "subset", "values": ["lang"]}
        c.validate_classes(k, self.constraints, self.prefs)
        c.check_switch(k, ["A1-sandboxed"], "force-color-profile")
        c.check_switch(k, ["A1-sandboxed", "A2-no-preload"], "lang")
        for ids, name in ((["A1-sandboxed", "A2-no-preload"], "force-color-profile"), (["A1-sandboxed"], "no-sandbox"),
                          (["A1-sandboxed"], "--lang"), (["A1-sandboxed"], "Lang"), (["A1-sandboxed"], ""),
                          (["A1-sandboxed"], None), ([], "lang"), (["A7-none"], "lang")):
            with self.assertRaises(c.ContentError, msg=(ids, name)):
                c.check_switch(k, ids, name)

    def test_the_runtime_checks_an_argument_that_is_a_switch(self):
        # spec: chromium 83.0.4103.122 and 152.0.7977.169 base/command_line.cc kSwitchPrefixes -- "--" and "-" on macOS
        k = copy.deepcopy(self.enforced)
        for x in k["classes"]:
            x["app"]["switches"] = {"kind": "subset", "values": ["lang"]}
        for text in ("--lang", "-lang", "--lang=en", "-lang=en=x", "file.txt", "", "a--no-sandbox", "/lang", "lang"):
            c.check_argument(k, ["A1-sandboxed"], text)
        for text in ("--no-sandbox", "-no-sandbox", "-no-sandbox=1", "---lang", "--", "-", "--=x", "--Lang", None, 7):
            with self.assertRaises(c.ContentError, msg=repr(text)):
                c.check_argument(k, ["A1-sandboxed"], text)

    def test_a_listed_switch_is_harmless_whatever_its_value(self):
        for name in ("disable-features", "enable-blink-features", "js-flags"):
            k = copy.deepcopy(self.enforced)
            k["classes"][0]["app"]["switches"] = {"kind": "subset", "values": [name]}
            with self.assertRaises(c.ContentError, msg=name):
                c.validate_classes(k, self.constraints, self.prefs)

    def test_a_name_the_table_lacks_is_unresolved(self):
        # spec: electron v28.3.3 web_contents_preferences.cc reads commandLineSwitches, which its documentation omits
        self.assertEqual(self.judge(V28, dict(PRELOAD, commandLineSwitches=["no-sandbox"])),
                         ("unresolved", ["commandLineSwitches"]))

    def test_app_rules(self):
        for app in ({"remote_package": True}, {"switches": ["disable-web-security"]},
                    {"scheme_privileges": ["bypassCSP"]}, {"switches": ["a", d.UNRESOLVED]}):
            self.assertEqual(self.judge(PASEO, PRELOAD, **app)[0], "unsupported", app)
        for app in ({"remote_package": d.UNRESOLVED}, {"switches": d.UNRESOLVED}, {"switches": [d.UNRESOLVED]}):
            self.assertEqual(self.judge(PASEO, PRELOAD, **app)[0], "unresolved", app)
        # with a preload of its own, whether the session has one too does not matter
        self.assertEqual(self.judge(PASEO, PRELOAD, session_preloads=d.UNRESOLVED), ("supported", "A1-sandboxed"))
        self.assertEqual(self.judge(PASEO, {}, session_preloads=d.UNRESOLVED)[0], "unresolved")
        self.assertEqual(self.judge(PASEO, PRELOAD, enable_sandbox=True, fuses=[f.replace("run_as_node=on", "run_as_node=off") for f in FUSES[PASEO]])[0], "supported")

    def test_a_missing_or_misshapen_record_refuses(self):
        # spec: grammar.md "App-wide records" (N13)
        def run(app, handlers):
            d.classify(self.enforced, self.constraints, self.prefs, self.table, PASEO,
                       {"handlers": handlers, "kind": "browser-window", "preferences": {}, "unknown_keys": False}, app)
        whole = no_app(PASEO)
        run(whole, NO_HANDLERS)
        for n in whole:
            with self.assertRaises(c.ContentError, msg=n):
                run({k: v for k, v in whole.items() if k != n}, NO_HANDLERS)
        for n in NO_HANDLERS:
            with self.assertRaises(c.ContentError, msg=n):
                run(whole, {k: v for k, v in NO_HANDLERS.items() if k != n})
        for bad in ({"no_such_record": True}, {"switches": "x"}, {"switches": ["b", "a"]}, {"remote_package": []},
                    {"enable_sandbox": None}, {"fuses": [1]}):
            with self.assertRaises(c.ContentError, msg=repr(bad)):
                run(dict(whole, **bad), NO_HANDLERS)

    def test_enable_sandbox_that_may_not_be_called(self):
        # spec: Drydock's review of fb33efa, N8
        p = dict(PRELOAD, contextIsolation=True, enableRemoteModule=False)
        self.assertEqual(self.judge(V9, p, enable_sandbox=d.UNRESOLVED), ("unresolved", ["sandbox"]))
        self.assertEqual(self.judge(V9, p, enable_sandbox=False), ("unsupported", ["sandbox"]))
        self.assertEqual(self.judge(V9, p, enable_sandbox=True), ("supported", "A1-sandboxed"))
        for v in (V28, PASEO):
            self.assertEqual(self.judge(v, dict(PRELOAD, sandbox=False), enable_sandbox=d.UNRESOLVED),
                             ("unresolved", ["sandbox"]))

    def test_no_app_wide_record_is_a_set_of_alternatives(self):
        # spec: grammar.md "App-wide records" -- Drydock's re-review of 2c03f3d, G1
        for n, v in (("session_preloads", (True, False)), ("enable_sandbox", (True, False)),
                     ("will_attach_webview", (True, False)), ("switches", ([], ["lang="]))):
            with self.assertRaisesRegex(c.ContentError, "set of alternatives", msg=n):
                self.judge(PASEO, PRELOAD, **{n: d.OneOf(v)})
        self.assertEqual(self.judge(PASEO, PRELOAD, session_preloads=d.UNRESOLVED)[0], "supported")

    def test_every_fuse_of_the_version_is_recorded(self):
        # spec: grammar.md "Fuses"; the counts are electron's build/fuses/fuses.json5 at each
        self.assertEqual([len(FUSES[v]) for v in ALL], [0, 6, 7, 9])
        for v in ALL:
            self.assertEqual(self.judge(v, A1_SET)[0], "supported", v)
            for gone in FUSES[v]:
                with self.assertRaisesRegex(c.ContentError, gone.split("=")[0]):
                    self.judge(v, A1_SET, fuses=[f for f in FUSES[v] if f != gone])
        for v, n in (("11.5.0", 0), ("12.0.0-beta.1", 0), ("12.0.0", 1), ("12.2.3", 1), ("13.0.0", 1), ("13.1.0", 2), ("14.0.0", 2),
                     ("15.0.0", 6), ("20.2.0", 6), ("20.3.0", 7), ("28.3.3", 7), ("29.0.0", 8), ("40.0.0", 8), ("41.0.0", 9),
                     ("45.8.2", 9)):
            every = sorted(x + "=removed" for x in list(c.FUSES)[:n])
            self.assertEqual(c.check_fuses(v, every), ({x: "removed" for x in list(c.FUSES)[:n]}, []), v)
            if n:
                with self.assertRaises(c.ContentError, msg=v):
                    c.check_fuses(v, every[1:])
        full = FUSES[PASEO]
        for bad in (["RunAsNode=on"] + full, full + ["zzz=on"], full + [d.UNRESOLVED], full[:-1] + ["wasm_trap_handlers"],
                    full[:-1] + ["wasm_trap_handlers=1"], full[:-1] + ["wasm_trap_handlers=off", "wasm_trap_handlers=on"],
                    list(reversed(full)), d.UNRESOLVED, None):
            with self.assertRaises(c.ContentError, msg=bad):
                self.judge(PASEO, PRELOAD, fuses=bad)
        with self.assertRaises(c.ContentError):
            self.judge(V28, A1_SET, fuses=full)

    def test_a_fuse_that_a_later_content_learns_of(self):
        # spec: grammar.md "Fuses" -- an older receipt gets the stricter state, and the runtime writes an observation
        self.assertEqual(c.LATER_FUSES, {})
        self.addCleanup(c.LATER_FUSES.clear)
        c.LATER_FUSES["new_fuse"] = ("44.0.0", "off")
        states, observed = c.check_fuses(PASEO, FUSES[PASEO])
        self.assertEqual((states["new_fuse"], states["run_as_node"], observed), ("off", "on", ["new_fuse"]))
        self.assertEqual(c.check_fuses(PASEO, sorted(FUSES[PASEO] + ["new_fuse=on"])), (dict(states, new_fuse="on"), []))
        self.assertNotIn("new_fuse", c.check_fuses(V28, FUSES[V28])[0])
        self.assertEqual(self.judge(PASEO, PRELOAD)[0], "supported")

    def test_a_class_lists_fuses_as_a_receipt_does(self):
        def listed(*values):
            k = copy.deepcopy(self.classes)
            k["classes"][0]["app"]["fuses"] = {"kind": "subset", "values": list(values)}
            c.validate_classes(k, self.constraints, self.prefs)
        listed("run_as_node=off", "run_as_node=removed")
        for bad in ("RunAsNode=off", "run_as_node", "run_as_node=no", "no_such_fuse=on"):
            with self.assertRaises(c.ContentError, msg=bad):
                listed(bad)

    def test_sets_and_precedence(self):
        both = d.one_of(True, False)
        self.assertEqual(self.judge(PASEO, dict(PRELOAD, spellcheck=both)), ("supported", "A1-sandboxed"))
        self.assertEqual(self.judge(PASEO, dict(PRELOAD, sandbox=both))[0], "unsupported")
        # spec: grammar.md "Matching" -- a set that falls in two classes falls in none
        self.assertEqual(self.judge(PASEO, {"preload": d.one_of("/p.js", d.ABSENT)}), ("unsupported", ["preload"]))
        self.assertEqual(self.judge(PASEO, dict(PRELOAD, session=d.UNRESOLVED))[0], "unresolved")
        self.assertEqual(self.judge(PASEO, dict(PRELOAD, session=d.UNRESOLVED, plugins=True))[0], "unsupported")
        self.assertEqual(self.judge(PASEO, PRELOAD, unknown_keys=True)[0], "unresolved")
        self.assertEqual(self.judge(PASEO, dict(PRELOAD, spellcheck=d.UNRESOLVED))[0], "supported")

    def test_native_window_open_is_moot_when_sandboxed(self):
        self.assertEqual(self.judge(V9, dict(A1_SET, nativeWindowOpen=False)), ("supported", "A1-sandboxed"))

    def test_none_is_three_values(self):
        for v in (False, None, []):
            self.assertIs(d.meets({"kind": "none"}, v), True)
        for v in (0, "", {}, True, [1]):
            self.assertIs(d.meets({"kind": "none"}, v), False, repr(v))

    def test_one_of(self):
        k = {"kind": "one-of", "values": ["a", False, None]}
        for v, want in (("a", True), (False, True), (None, True), (0, False), (True, False), (d.UNRESOLVED, None)):
            self.assertIs(d.meets(k, v), want, repr(v))

    def test_overlapping_classes_refuse(self):
        # spec: Drydock's review of fb33efa, N11
        k = copy.deepcopy(self.enforced)
        k["classes"].append(copy.deepcopy(k["classes"][0]))
        k["classes"][-1]["id"] = "A3-overlap"
        k["classes"][-1]["preferences"]["webviewTag"] = {"kind": "any"}
        with self.assertRaises(c.ContentError):
            c.validate_classes(k, self.constraints, self.prefs)
        with self.assertRaises(c.ContentError):
            self.judge(PASEO, PRELOAD, k)


class Recorded(Base):
    """spec: grammar.md "The recorded set" (Drydock's freeze review of c8ffdab, B2)"""
    ROOTS = ("app.asar", "app.asar.unpacked")
    PRE = "/App/Contents/Resources/app.asar/p.js"

    def check(self, records, prefs, kind="browser-window", classes=None, unknown_keys=False, decided=(), version=PASEO,
              runtime=None, **app):
        return d.check_recorded(
            classes or self.fixture, self.constraints, self.prefs, self.table, version,
            {"handlers": NO_HANDLERS, "kind": kind, "preferences": prefs, "unknown_keys": unknown_keys},
            no_app(version, **app), records,
            lambda p: d.payload_path(p, "/App/Contents/Resources", self.ROOTS, lambda p: p), decided, **(runtime or {}))

    def record(self, kind="browser-window", version=PASEO, **values):
        """What Drydock records of a window with these values, everything else the table's."""
        eff = d.effective(self.table, version, {}, app=RECORDS)
        names = [p["name"] for p in self.prefs["preferences"] if p["class"] != "inert" and p["name"] in eff]
        out = {n: {"provenance": "default(%s)" % version, "value": eff[n]} for n in names if n != "session"}
        out["partition"]["value"] = ""
        for n, v in dict({"preload": "app.asar/p.js"}, **values).items():
            out[n] = {"provenance": "unresolved" if v is d.UNRESOLVED else "explicit", "value": v}
        return {"kind": kind, "values": out}

    def later(self, change):
        """A later C, validated whole; what judges the creation is then its preferences and table."""
        new = variant.validated(change)
        self.prefs, self.table = new["preferences.json"], new["defaults-table.json"]

    def default(self, name, value, how="default"):
        def change(new):
            for p in new["defaults-table.json"]["versions"][-1]["preferences"]:
                if p["name"] == name:
                    p[how] = value
        return change

    def test_an_old_record_of_a_name_that_became_inert(self):
        # spec: grammar.md "The recorded set" (Drydock's re-review of eb03d34, C1)
        own, old = {"preload": self.PRE}, [self.record()]
        self.check(old, own)
        def move(new):
            for p in new["preferences.json"]["preferences"]:
                if p["name"] == "webgl":
                    p["class"] = "inert"
        self.later(move)
        self.check(old, own)
        self.check(old, dict(own, webgl=False))
        # what is still compared, and what the content has never heard of, refuse as before
        self.refuses([self.record(partition="x")], own)
        for n in ("session", "noSuch"):
            self.refuses([self.record(**{n: None})], own)

    def test_an_old_record_of_a_default_that_was_corrected(self):
        # spec: grammar.md "The recorded set" (C2)
        own, name = {"preload": self.PRE}, "navigateOnDragDrop"
        old, said = [self.record()], [self.record(**{name: False})]
        self.check(old, own)
        self.check(old, dict(own, **{name: False}))
        self.later(self.default(name, True))
        self.check(old, own)
        # the app's own value must still be the recorded one, whoever decided the other
        self.refuses(old, dict(own, **{name: True}))
        self.refuses(said, dict(own, **{name: True}))
        self.refuses(said, own)
        self.check([self.record(**{name: True})], dict(own, **{name: True}))
        # and one the app sets against the new default is the class's to refuse
        self.refuses(said, dict(own, **{name: False}))

    def test_a_corrected_default_does_not_get_past_the_class(self):
        old, own = [self.record()], {"preload": self.PRE}
        self.later(self.default("webSecurity", False))
        self.refuses(old, own)

    def test_a_popups_inherited_value_is_the_tables(self):
        # spec: grammar.md "Where a value came from" -- default(version) covers what the table inherits
        opener = dict(contextIsolation=True, sandbox=True, nodeIntegration=False)
        for features, given, want in (({}, {}, True), ({"contextIsolation": False}, {}, True),
                                      ({}, {"contextIsolation": True}, False)):
            decided = set()
            d.child(self.table, PASEO, opener, features, {"setWindowOpenHandler": given}, app=RECORDS, decided=decided)
            self.assertEqual("contextIsolation" in decided, want, (features, given))
            self.assertNotIn("partition", decided)
        decided = set()
        d.guest(self.table, PASEO, opener, {"plugins": ""}, [{"javascript": True}], app=RECORDS, decided=decided)
        self.assertTrue({"webSecurity", "contextIsolation"} <= decided)
        self.assertFalse({"plugins", "javascript"} & decided)
        # a value that the table is known to have decided matches a record that says so, and no other
        own, name = {"preload": self.PRE, "navigateOnDragDrop": True}, "navigateOnDragDrop"
        old = [self.record()]
        self.later(self.default(name, True))
        self.check(old, own, decided={name})
        self.refuses(old, own)
        self.refuses([self.record(**{name: False})], own, decided={name})

    def test_a_value_copied_from_the_opener_is_the_apps(self):
        # spec: Drydock's re-review of ff01274, F2 -- a popup at 9.4.4 starts with what the app set on its opener
        name, frames = "nodeIntegrationInSubFrames", self.fixture["classes"][-1]
        frames["creations"].append("window-open")
        enforce(frames)
        strict = dict(contextIsolation=True, sandbox=True, enableRemoteModule=False, nodeIntegration=False, preload=self.PRE)
        said = dict(strict, preload="app.asar/p.js")

        def popup(opener, records):
            decided = set()
            prefs = d.child(self.table, V9, opener, {}, {}, app=RECORDS, decided=decided)
            found = self.check(records, prefs, kind="window-open", decided=decided, version=V9)
            return found, name in decided
        plain = self.record("window-open", V9, **said)
        copied = self.record("window-open", V9, **dict(said, **{name: True}))
        self.assertEqual(plain["values"][name], {"provenance": "default(9.4.4)", "value": False})
        self.assertEqual(popup(strict, [plain]), ("A1-sandboxed", True))
        self.assertEqual(popup(dict(strict, **{name: True}), [copied]), ("A9-test-frames", False))
        with self.assertRaisesRegex(c.ContentError, "recorded set"):
            popup(dict(strict, **{name: True}), [plain])

    def test_what_a_receipt_leaves_out_is_refused_at_the_call(self):
        # spec: Drydock's re-review of ff01274, F1 -- the records are the receipt's, so a call it lacks must not pass
        def runs(calls, prefs, **app):
            for call in calls:
                d.check_app_use(dict(NO_APP, **app), *call)
            return self.check([self.record(preload="app.asar/p.js" if "preload" in prefs else None)], prefs, **app)
        own, bypass = {"preload": self.PRE}, "bypassCSP+secure"
        self.assertEqual(runs([], own), "A1-sandboxed")
        self.assertEqual(runs([], {}), "A2-no-preload")
        for call, prefs in ((("scheme_privileges", bypass), own), (("scheme_privileges", "none"), own),
                            (("remote_package",), own), (("session_preloads",), {}), (("session_preloads", "frame"), {})):
            with self.assertRaisesRegex(c.ContentError, "receipt does not record", msg=call):
                runs([call], prefs)
        # what is recorded passes the call, and the class then judges it; a scheme's list is compared whole
        frames = dict(own, nodeIntegrationInSubFrames=True)
        self.assertEqual(self.check([self.record(nodeIntegrationInSubFrames=True)], frames,
                                    scheme_privileges=[PASEO_SCHEME]), "A9-test-frames")
        d.check_app_use(dict(NO_APP, scheme_privileges=[PASEO_SCHEME]), "scheme_privileges", PASEO_SCHEME)
        for part in ("secure", bypass, "none"):
            with self.assertRaisesRegex(c.ContentError, "receipt does not record", msg=part):
                d.check_app_use(dict(NO_APP, scheme_privileges=[PASEO_SCHEME]), "scheme_privileges", part)
        with self.assertRaisesRegex(c.ContentError, "remote_package"):
            runs([("remote_package",)], own, remote_package=True)
        self.assertEqual(runs([("session_preloads",)], {}, session_preloads=True), "A1-sandboxed")
        self.assertEqual(runs([("session_preloads",)], own, session_preloads=d.UNRESOLVED), "A1-sandboxed")
        # spec: Drydock's re-review of 2c03f3d, O4 -- the record is not about these, so it cannot let one pass
        for has in (True, False, d.UNRESOLVED):
            for kind in ("service-worker", "other"):
                with self.assertRaisesRegex(c.ContentError, "preload of type", msg=(has, kind)):
                    d.check_app_use(dict(NO_APP, session_preloads=has), "session_preloads", kind)
        d.check_app_use(dict(NO_APP, session_preloads=True), "session_preloads", "frame")

    def test_a_record_that_lacks_a_name(self):
        # spec: grammar.md "The recorded set", rule 7 (Drydock's re-review of 2c03f3d, O1)
        own = {"preload": self.PRE}
        self.assertEqual(len(d.MUST_RECORD), 10)
        for n in d.MUST_RECORD:
            r = self.record()
            del r["values"][n]
            with self.assertRaisesRegex(c.ContentError, "lacks .*" + n):
                self.check([r], own)
        for v in ALL:
            self.assertLessEqual(set(d.MUST_RECORD), {p["name"] for p in d.version_row(self.table, v)["preferences"]})
        r, seen = self.record(), set()
        del r["values"]["webgl"]
        self.check([self.record(webviewTag=True), r], own, runtime={"observed": seen})
        self.assertEqual(seen, {"webgl"})
        self.refuses([r], dict(own, webgl=False))

    def test_an_old_record_of_a_name_that_became_constrained(self):
        old, own, seen = [self.record()], {"preload": self.PRE}, set()
        self.assertNotIn("spellcheck", old[0]["values"])

        def move(new):
            for p in new["preferences.json"]["preferences"]:
                if p["name"] == "spellcheck":
                    p["class"] = "constrained"
            for x in new["classes.json"]["classes"]:
                x["preferences"]["spellcheck"] = {"kind": "any"}
        self.later(move)
        for x in self.fixture["classes"]:
            x["preferences"]["spellcheck"] = {"kind": "any"}
        self.assertEqual(self.check(old, own, runtime={"observed": seen}), "A1-sandboxed")
        self.assertEqual(seen, {"spellcheck"})

    def test_what_the_app_has_done_counts(self):
        # spec: grammar.md "The recorded set", rule 1 (Drydock's re-review of 2c03f3d, O2 and O3)
        own, k = {"preload": self.PRE}, copy.deepcopy(self.enforced)
        k["classes"][0]["app"]["switches"] = {"kind": "subset", "values": ["lang"]}
        fr, embedder = {"applied": ["lang=fr"]}, dict(own, webviewTag=True)
        c.check_switch(k, ["A1-sandboxed"], "lang", "fr")
        self.assertEqual(self.check([self.record()], own, classes=k, runtime=fr), "A1-sandboxed")
        self.assertEqual(self.check([self.record(webviewTag=True)], embedder, classes=k), "A3-webview-embedder")
        self.refuses([self.record(webviewTag=True)], embedder, classes=k, runtime=fr)
        for said in (["lang=fr"], ["lang"], [d.ENFORCED]):
            self.assertEqual(self.check([self.record()], own, classes=k, runtime=fr, switches=said), "A1-sandboxed")
            self.refuses([self.record(webviewTag=True)], embedder, classes=k, runtime=fr, switches=said)
        # a class that takes no sandbox must not get a page that Electron would have sandboxed
        loose = copy.deepcopy(self.enforced)
        for x in loose["classes"]:
            x["preferences"]["sandbox"] = {"kind": "equals", "value": x["id"] != "A1-sandboxed"}
        loose["classes"].append(dict(copy.deepcopy(self.enforced["classes"][0]), id="A1-real"))
        page = dict(own, contextIsolation=True, enableRemoteModule=False)
        r = [self.record(version=V9, contextIsolation=True, enableRemoteModule=False)]
        self.assertEqual(self.check(r, page, classes=loose, version=V9), "A1-sandboxed")
        for said in (False, d.UNRESOLVED):
            self.assertEqual(self.check(r, page, classes=loose, version=V9, runtime={"sandboxed": True}, enable_sandbox=said),
                             "A1-real")
        self.assertEqual(self.check(r, page, classes=loose, version=V9, enable_sandbox=True), "A1-real")

    def test_provenance_in_a_record(self):
        own = {"preload": self.PRE}
        for word, value in (("explicit", d.UNRESOLVED), ("unresolved", True), ("enforced", True), ("default(28.3.3)", True),
                            ("default", True), ("guessed", True)):
            r = self.record()
            r["values"]["javascript"] = {"provenance": word, "value": value}
            self.refuses([r], own)
        for r in (self.record(), self.record()):
            r["values"]["javascript"] = True
            self.refuses([r], own)
        # a partition or a preload that the record says nobody set is not any partition or preload
        r = self.record()
        r["values"]["preload"] = {"provenance": "default(%s)" % PASEO, "value": None}
        self.refuses([r], own)
        self.check([r], {})
        self.refuses([r], {"partition": "x"})

    def test_a_partition_of_null_is_the_default_store(self):
        # spec: electron at v9.4.4, v19.1.9, v28.3.3 and v44.12.2 electron_api_web_contents.cc -- options.Get("partition",
        #       &partition) fails for what gin's string converter does not take, and the default session is used
        for v in ALL:
            self.assertEqual(self.eff(v, {"partition": None})["partition"], "default")
        self.check([self.record()], {"preload": self.PRE, "partition": None})
        self.refuses([self.record(partition="x")], {"preload": self.PRE, "partition": None})

    def refuses(self, *a, **k):
        with self.assertRaises(c.ContentError, msg=(a, k)):
            self.check(*a, **k)

    def test_one_record_as_a_whole(self):
        r, own = self.record, {"preload": self.PRE}
        self.assertEqual(self.check([r()], own), "A1-sandboxed")
        self.assertEqual(self.check([r(javascript=True), r(webviewTag=True)], dict(own, webviewTag=True)),
                         "A3-webview-embedder")
        # inert values are not compared
        self.check([r()], dict(own, zoomFactor=2, spellcheck=False))
        self.refuses([], own)
        self.refuses([r(webviewTag=True)], own)
        self.refuses([r("window-open")], own)
        self.check([r("window-open")], own, kind="window-open")
        # never a mix: each value is in one of the two records, and the pair in neither
        two = [r(webviewTag=True, partition="a"), r(webviewTag=False, partition="b")]
        self.check(two, dict(own, webviewTag=True, partition="a"))
        self.refuses(two, dict(own, webviewTag=True, partition="b"))
        self.check([r(partition=d.one_of("a", "b"))], dict(own, partition="b"))
        self.refuses([r(partition=d.one_of("a", "b"))], dict(own, partition="c"))
        # the class decides first, whatever the record says
        self.refuses([r(sandbox=False)], dict(own, sandbox=False))
        self.refuses([r()], dict(own, unknown=1))
        self.refuses([r()], own, unknown_keys=True)

    def test_a_recorded_unresolved_value(self):
        r, own = self.record, {"preload": self.PRE}
        for p in ("", "x", "persist:x"):
            self.check([r(kind="webview", partition=d.UNRESOLVED, nodeIntegrationInSubFrames=True)],
                       dict(own, partition=p, nodeIntegrationInSubFrames=True), kind="webview")
        # one that its class does not accept matches nothing: C = 0's A1 limits the partition, and every A class the sandbox
        self.refuses([r(partition=d.UNRESOLVED)], own, classes=self.enforced)
        self.refuses([r(sandbox=d.UNRESOLVED)], own)
        self.refuses([r(javascript=d.UNRESOLVED)], own)
        self.refuses([r(partition=d.UNRESOLVED)], dict(own, partition="persist:x"), classes=self.enforced)

    def test_the_partition_is_a_name(self):
        r, own = self.record, {"preload": self.PRE, "webviewTag": True}
        def rec(p):
            return [r(webviewTag=True, partition=p)]
        for recorded, given in (("", {}), ("", {"partition": ""}), ("", {"session": {"partition": None}}),
                                ("persist:x", {"partition": "persist:x"}),
                                ("persist:x", {"session": {"partition": "persist:x"}, "partition": "y"}),
                                # contents.session: the object keeps the name of the store it came from
                                ("persist:x", {"session": {"partition": "persist:x"}})):
            self.check(rec(recorded), dict(own, **given))
        for recorded, given in (("persist:x", {"partition": "persist:y"}), ("persist:x", {"partition": "x"}), ("x", {}),
                                ("persist:x", {"partition": "persist:x", "session": {"partition": "y"}}),
                                ("persist:x", {"partition": "persist:X"})):
            self.refuses(rec(recorded), dict(own, **given))
        # a session with no name, as from fromPath, refuses even beside an unresolved record
        for s in ({}, {"partition": d.UNRESOLVED}, d.UNRESOLVED):
            for recorded in (d.UNRESOLVED, "x"):
                self.refuses(rec(recorded), dict(own, session=s))

    def test_a_popup_has_its_openers_store(self):
        opener = {"partition": "persist:x", "webviewTag": True}
        k = copy.deepcopy(self.fixture)
        for x in k["classes"]:
            x["partition"] = {"kind": "any"}
        for given in ({"partition": "persist:y"}, {"session": {"partition": "persist:x"}}, {}):
            p = d.child(self.table, PASEO, opener, {}, {"setWindowOpenHandler": given}, app=RECORDS)
            self.check([self.record("window-open", partition="persist:x", preload=None)], p, kind="window-open", classes=k)
            self.refuses([self.record("window-open", partition="persist:y", preload=None)], p, kind="window-open", classes=k)

    def test_the_preload_is_a_path_in_the_payload(self):
        r = self.record
        self.refuses([r()], {"preload": "/App/Contents/Resources/app.asar/q.js"})
        self.refuses([r()], {})
        self.check([r(preload=None)], {})
        on = dict(session_preloads=True)
        self.check([r(preload=d.UNRESOLVED)], {"preload": self.PRE}, **on)
        self.check([r(preload=d.UNRESOLVED)], {}, **on)
        self.refuses([r(preload=d.UNRESOLVED)], {"preload": "/tmp/p.js"}, **on)
        # without a session preload no class accepts an unread one
        self.refuses([r(preload=d.UNRESOLVED)], {"preload": self.PRE})
        # a session preload's own path is not looked at: the records say only that there is one
        self.check([r(preload=None)], {}, **on)

    def test_payload_path(self):
        def at(p, resolve=lambda p: p):
            return d.payload_path(p, "/R", self.ROOTS, resolve)
        self.assertEqual(at("/R/app.asar/a/p.js"), "app.asar/a/p.js")
        self.assertEqual(at("/R/app.asar.unpacked/p.js"), "app.asar.unpacked/p.js")
        for p in ("/R/app.asar", "/R/other/p.js", "/R/app.asar-x/p.js", "/tmp/p.js", "/R/p.js"):
            self.assertIsNone(at(p), p)
        import tempfile
        with tempfile.TemporaryDirectory() as t:
            root = os.path.join(t, "R")
            os.makedirs(os.path.join(root, "app", "a"))
            os.makedirs(os.path.join(t, "out"))
            for p in ("R/app/p.js", "out/evil.js"):
                open(os.path.join(t, p), "w").close()
            os.symlink(os.path.join(t, "out", "evil.js"), os.path.join(root, "app", "link.js"))
            os.symlink(os.path.join(t, "out"), os.path.join(root, "app", "dir"))
            os.symlink("../p.js", os.path.join(root, "app", "a", "in.js"))
            for p, want in (("app/p.js", "app/p.js"), ("app/a/../p.js", "app/p.js"), ("app/a/in.js", "app/p.js"),
                            ("app/link.js", None), ("app/../../out/evil.js", None), ("app/dir/../R/app/p.js", "app/p.js")):
                self.assertEqual(d.payload_path(os.path.join(root, p), root, ("app",)), want, p)
            # two roots that are one directory: the first by name wins, in whatever order they are given
            os.symlink("app", os.path.join(root, "app.asar"))
            for roots in (("app", "app.asar"), ("app.asar", "app")):
                for r in roots:
                    self.assertEqual(d.payload_path(os.path.join(root, r, "p.js"), root, roots), "app/p.js")

    def test_names_are_the_same_in_nfc(self):
        # spec: grammar.md "The recorded set", rule 6 -- HFS+ gives a name back decomposed, and a receipt's are NFC
        def at(p):
            return d.payload_path(p, "/App/Contents/Resources", self.ROOTS, lambda p: p)
        for name in ("e\u0301", "\u00e9"):
            self.assertEqual(at("/App/Contents/Resources/app.asar/%s/p.js" % name), "app.asar/%s/p.js" % name, "as the disk has it")
        same = (("e\u0301", "\u00e9"), ("s\u0323\u0307", "\u1e69"), ("\u1112\u1161\u11ab", "\ud55c"))
        for a, b in same + tuple((b, a) for a, b in same) + tuple((a, a) for a, _ in same):
            with self.subTest(disk=a, recorded=b):
                self.check([self.record(preload="app.asar/%s/p.js" % b)], {"preload": "/App/Contents/Resources/app.asar/%s/p.js" % a})
        for a, b in (("e\u0301", "e"), ("e\u0301", "\u00c9"), ("\u00df", "ss"), ("a", "A")):
            with self.subTest(disk=a, recorded=b):
                self.refuses([self.record(preload="app.asar/%s/p.js" % b)], {"preload": "/App/Contents/Resources/app.asar/%s/p.js" % a})
        # a store's name is the app's own text, and no name on a disk
        self.refuses([self.record(partition="\u00e9")], {"preload": self.PRE, "partition": "e\u0301"})

    def test_a_name_the_record_lacks(self):
        bare = self.record()
        for n in ("images", "plugins"):
            del bare["values"][n]
        self.check([bare], {"preload": self.PRE})
        # the class check still decides it
        self.refuses([bare], {"preload": self.PRE, "images": False})


class Validator(Base):
    def test_accepts_the_stand_in(self):
        d.validate(self.table, self.prefs, self.constraints)
        self.assertIs(self.table["stand_in"], True)
        self.assertEqual([r["electron"][0][0] for r in self.table["versions"]], list(ALL))

    def test_a_row_stays_on_one_side_of_each_change(self):
        # spec: defaults-table.md "A version's row" (S2, S4)
        def ranges(row, *electron):
            t = copy.deepcopy(self.table)
            t["versions"][row]["electron"] = [list(r) for r in electron]
            if row == 1:
                t["versions"] = t["versions"][:2]
            else:
                t["versions"] = [t["versions"][0], t["versions"][row]]
            cited = json.dumps(t["versions"])
            t["sources"] = {n: s for n, s in t["sources"].items() if json.dumps(n) in cited}
            d.validate(t, self.prefs, self.constraints)
            return t
        ranges(1, ("19.1.9", "19.1.10"))
        ranges(1, ("18.3.15", "18.3.16"), ("19.1.9", "20.0.0-beta.12"))
        ranges(1, ("19.1.9", "20.0.0-beta.11"))
        ranges(1, ("20.0.0-alpha.1", "20.0.0-beta.12"))
        ranges(2, ("28.3.3", "28.3.4"))
        for row, electron in ((1, [("19.1.9", "20.1.0")]), (1, [("19.1.9", "19.1.10"), ("21.0.0", "21.4.4")]),
                              (1, [("19.1.9", "19.1.10"), ("22.1.0", "22.2.0")]), (1, [("19.1.9", "20.0.1")]),
                              (1, [("15.5.7", "19.1.10")]), (1, [("15.5.7", "15.5.8"), ("19.1.9", "19.1.10")]),
                              # spec: electron guest-view-manager.ts createGuest -- beta.12 and beta.13 have no row (U1)
                              (1, [("19.1.9", "20.0.0")]), (1, [("19.1.9", "20.0.0-beta.13")]),
                              (1, [("20.0.0-beta.12", "20.0.0-beta.13")]), (1, [("20.0.0-beta.12", "20.0.0")]),
                              (1, [("20.0.0-beta.13", "20.0.0")]), (1, [("19.1.9", "20.0.0-nightly.20220101")]),
                              (1, [("15.5.7", "16.0.0-alpha.1")]),
                              (2, [("21.4.4", "21.4.5"), ("28.3.3", "28.3.4")]), (2, [("21.4.4", "28.3.4")]),
                              (2, [("22.0.0-alpha.1", "22.0.1")])):
            with self.assertRaisesRegex(c.ContentError, "both sides|prerelease", msg=electron):
                ranges(row, *electron)

    def test_two_betas_of_20_have_no_row(self):
        # spec: electron v20.0.0-beta.11, beta.12, beta.13 and v20.0.0 guest-view-manager.ts createGuest -- the hook runs
        #       before the guest is made from beta.12, and the sandbox rule changed only at 20.0.0 (U1)
        t = copy.deepcopy(self.table)
        t["versions"][1]["electron"] = [["19.1.9", "20.0.0-beta.12"]]
        new = copy.deepcopy(t["versions"][2])
        new["electron"] = [["20.0.0", "20.0.1"]]
        # a stand-in for 20.0.0's own row: 28.3.3's, with what the validator holds a row before 22.0.0 to
        new["link_open"]["inherit"] = copy.deepcopy(new["window_open"]["inherit"])
        at = {p["name"] for p in self.prefs["preferences"] if c.in_ranges(p["electron"], "20.0.0")}
        have = {p["name"] for p in new["preferences"]} | {i["name"] for i in new["ignored"]}
        new["preferences"] = [p for p in new["preferences"] if p["name"] in at]
        old = {p["name"]: p for p in t["versions"][1]["preferences"]}
        new["preferences"] = sorted(new["preferences"] + [copy.deepcopy(old[n]) for n in at - have], key=lambda p: p["name"])
        t["versions"].insert(2, new)
        d.validate(t, self.prefs, self.constraints)
        for v, want in (("19.1.9", "attribute"), ("20.0.0-beta.11", "attribute"), ("20.0.0", "preferences")):
            self.assertEqual(d.version_row(t, v)["webview"]["partition"], want, v)
        for v in ("20.0.0-beta.12", "20.0.0-beta.13", "20.0.0-nightly.20220101"):
            with self.assertRaisesRegex(c.ContentError, "does not cover", msg=v):
                d.effective(t, v, {}, app=RECORDS)

    def test_the_rows_of_16_to_19_say_what_a_preload_does(self):
        # spec: electron 16.0.0 to 19.1.9 shell/browser/web_contents_preferences.cc IsSandboxed (S2)
        def when(t):
            return [p for p in t["versions"][1]["preferences"] if p["name"] == "sandbox"][0]
        for n, f in enumerate((
                lambda p: p["when"][0].update({"if": [k for k in p["when"][0]["if"] if k["name"] != "session_preloads"]}),
                lambda p: p["when"][0].update({"if": [k for k in p["when"][0]["if"] if k["name"] != "preload"]}),
                lambda p: [k.update({"in": [False, True]}) for k in p["when"][0]["if"] if k["name"] == "session_preloads"],
                lambda p: [k.update({"in": [None]}) for k in p["when"][0]["if"] if k["name"] == "session_preloads"],
                lambda p: [k.update({"in": ["no"]}) for k in p["when"][0]["if"] if k["name"] == "session_preloads"],
                lambda p: [k.update(name="switches") for k in p["when"][0]["if"] if k["name"] == "session_preloads"],
                lambda p: p.update(default=True))):
            t = copy.deepcopy(self.table)
            f(when(t))
            self.assertNotEqual(json.dumps(t), json.dumps(self.table), n)
            with self.assertRaises(c.ContentError, msg=n):
                d.validate(t, self.prefs, self.constraints)

    def test_refuses(self):
        def pref(t, name, row=-1):
            return [p for p in t["versions"][row]["preferences"] if p["name"] == name][0]

        def last(t):
            return t["versions"][-1]
        src = pref(self.table, "sandbox")["source"]
        cases = [
            lambda t: t.update(extra=1), lambda t: t.update(format=2), lambda t: t.update(format=True),
            lambda t: t["versions"].reverse(),
            lambda t: t["versions"][0].update(electron=[["4.0.0", None]]),
            lambda t: last(t)["preferences"].reverse(), lambda t: last(t)["preferences"].pop(),
            lambda t: pref(t, "sandbox")["source"].update(document="nowhere"),
            lambda t: pref(t, "sandbox")["source"].update(text=""),
            lambda t: pref(t, "sandbox")["when"][0]["if"][0].update(name="noSuch"),
            lambda t: pref(t, "nodeIntegration")["when"].append(
                {"default": True, "if": [{"in": [True], "name": "sandbox"}], "source": src}),
            lambda t: pref(t, "zoomFactor").update(default=1.5),
            lambda t: last(t)["window_open"].update(base="page"),
            lambda t: last(t)["window_open"]["inherit"].reverse(),
            lambda t: t["versions"][0]["after_defaults"][0].update(set={"noSuch": True}),
            lambda t: last(t)["remote"].update(preference="enableRemoteModule"),
            lambda t: t["sources"].update(unused={"sha256": "0" * 64, "url": "https://example.invalid/"}),
            # spec: Drydock's review of fb33efa, N12
            lambda t: pref(t, "enableRemoteModule", 0).update(default=None),
            lambda t: pref(t, "enableRemoteModule", 0).update(default=""),
            lambda t: pref(t, "sandbox").update(default="yes"), lambda t: pref(t, "sandbox").update(default=None),
            lambda t: pref(t, "nodeIntegration").update(default=0),
            lambda t: pref(t, "sandbox").update(types=["string"]), lambda t: pref(t, "sandbox").update(types=[]),
            lambda t: pref(t, "sandbox").update(types=["bool"]),
            lambda t: [i.update(value=False) for i in last(t)["window_open"]["inherit"] if i["name"] == "sandbox"],
            lambda t: last(t)["window_open"].update(inherit=[]), lambda t: last(t)["webview"].update(inherit=[]),
            lambda t: last(t)["app"][0].update(set={"sandbox": False}), lambda t: last(t)["app"][0].update(set={}),
            lambda t: last(t)["app"].append(copy.deepcopy(last(t)["app"][0])),
            lambda t: pref(t, "sandbox")["when"][0]["if"][0].update({"in": [True, True]}),
            lambda t: pref(t, "sandbox")["when"][0]["if"][0].update({"in": [True, False]}),
            lambda t: pref(t, "sandbox")["when"][0]["if"][0].update({"in": ["true"]}),
            lambda t: pref(t, "sandbox")["when"].append(copy.deepcopy(pref(t, "sandbox")["when"][0])),
            lambda t: pref(t, "sandbox")["when"][0]["if"].append(copy.deepcopy(pref(t, "sandbox")["when"][0]["if"][0])),
            lambda t: t["sources"][src["document"]].update(url=7),
            lambda t: last(t)["window_open"].update(features=["noSuch"]),
            lambda t: last(t)["window_open"].update(handlers=[]),
            lambda t: last(t)["window_open"]["handlers"].append({"name": "x", "preferences": True}),
            lambda t: last(t)["window_open"]["handlers"].append(copy.deepcopy(last(t)["window_open"]["handlers"][0])),
            lambda t: last(t).pop("webview"), lambda t: last(t).pop("link_open"),
            lambda t: last(t)["webview"].update(partition="hook"),
            lambda t: last(t)["webview"]["attributes"].reverse(),
            lambda t: last(t)["webview"]["attributes"][0].update(value="number"),
            lambda t: [a.update(value="flag") for a in last(t)["webview"]["attributes"] if a["name"] == "partition"],
            # spec: Drydock's review of ed409dd, R1, R4 and R6
            lambda t: last(t)["webview"].update(attributes=[]),
            lambda t: [a.update(value="text") for a in last(t)["webview"]["attributes"] if a["name"] == "preload"],
            lambda t: [a.update(value="file-url") for a in last(t)["webview"]["attributes"] if a["name"] == "partition"],
            lambda t: last(t)["webview"].update(
                attributes=[a for a in last(t)["webview"]["attributes"] if a["name"] != "preload"]),
            lambda t: last(t)["webview"].update(partition="attribute"),
            lambda t: t["versions"][1]["webview"].update(partition="preferences"),
            lambda t: t["versions"][1]["window_open"]["handlers"].reverse(),
            lambda t: last(t)["link_open"].update(inherit=[]),
            lambda t: t["versions"][0]["link_open"].update(inherit=[]),
            lambda t: t["versions"][1]["link_open"].update(inherit=[]),
            lambda t: pref(t, "sandbox").pop("null"), lambda t: pref(t, "sandbox").update(null="true"),
            lambda t: pref(t, "preload").update(null="false"),
            lambda t: last(t)["ignored"].reverse(),
            lambda t: last(t)["ignored"].append({"name": "sandbox", "source": src}),
            lambda t: last(t).update(ignored=[i for i in last(t)["ignored"] if i["name"] != "enableWebSQL"])]
        for n, f in enumerate(cases):
            t = copy.deepcopy(self.table)
            f(t)
            self.assertNotEqual(json.dumps(t), json.dumps(self.table), n)
            with self.assertRaises(c.ContentError, msg=n):
                d.validate(t, self.prefs, self.constraints)


if __name__ == "__main__":
    unittest.main()
