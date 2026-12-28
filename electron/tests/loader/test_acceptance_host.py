# platform: macOS-only -- it runs acceptance_host, which tests/electron/acceptance-host.sh builds, and starts it on 10.9 only
# spec: electron/runtime/host/EHAcceptance.h -- the whole way: an app's JavaScript asks, the host decides by a real receipt, the
#       app is told, and the line is written. What the class decides is in test_acceptance.py
#   usage: PROGRAMS=DIRECTORY NODE=FILE python3 test_acceptance_host.py
import json
import os
import re
import shutil
import subprocess
import tempfile
import time
import unittest

import test_acceptance as t
from test_acceptance import HOOK, ID, POPUP, WINDOW, created, error, record, recorded, refused

BOOTSTRAP = os.path.join(t.TESTS, "..", "runtime", "js", "bootstrap.js")
APP = """
const { app, BrowserWindow, BrowserView, WebContentsView, session, protocol, utilityProcess, ipcMain } = require('electron');
const fs = require('fs'), path = require('path');
const report = (name, value) => console.log('REPORT ' + JSON.stringify([name, value]));
const tried = (name, make) => { try { const made = make(); report(name, 'ok'); return made; } catch (error) { report(name, error.message); } };
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const inApp = (name) => path.join(__dirname, name);
const page = (webPreferences) => ({ show: false, webPreferences: { preload: inApp('preload.js'), ...webPreferences } });
app.whenReady().then(async () => { %s
}).catch((error) => report('failed', error.stack)).then(() => app.quit());
"""
KINDS = ("browser-window", "browser-view", "web-contents-view")


def of_kind(kind, base=WINDOW, **k):
    return dict(recorded(base, **k), kind=kind)


class Host(unittest.TestCase):
    def setUp(self):
        self.home = os.path.realpath(tempfile.mkdtemp(prefix="ah."))
        self.addCleanup(shutil.rmtree, self.home)
        # A panel makes a Documents there that nobody may delete; cleanups run last to first
        self.addCleanup(subprocess.run, ["/bin/chmod", "-RN", self.home], check=True)
        self.resources = os.path.join(self.home, "Test.app", "Contents", "Resources")
        self.app = os.path.join(self.resources, "app.asar")
        os.makedirs(self.app)
        self.write(self.app, "preload.js", "// MARK-own")

    def write(self, directory, name, text):
        with open(os.path.join(directory, name), "w") as f:
            f.write(text)

    def run_app(self, body, *creations, **k):
        """What the app reported, by name; the calls to stand-ins; and the events written."""
        self.write(self.app, "index.js", APP % body)
        how, alerts, env, outside = k.pop("how", None), k.pop("alerts", 0), k.pop("env", {}), k.pop("outside", False)
        if how is None:
            how = os.path.join(self.home, "receipt.json")
            app = dict(t.t.no_app(t.t.PASEO), **k)
            r = t.receipts.whole(t.t.PASEO, {n: t.receipts.record(v) for n, v in app.items()}, creations or [WINDOW], content=1)
            self.write(self.home, "receipt.json", t.p.c.canonical(r).decode("utf-8"))
        done = subprocess.run([os.path.join(t.PROGRAMS, "acceptance_host"), os.environ["NODE"], BOOTSTRAP, self.resources, self.app, ID, how],
                              env=dict({"HOME": self.home, "CFFIXED_USER_HOME": self.home, "PATH": "/usr/bin:/bin", "TMPDIR": self.home}, **env),
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True, timeout=60)
        self.said = done.stdout + done.stderr
        self.assertEqual(done.returncode, 0, self.said)
        self.calls = re.findall(r"^CALL (.*)$", done.stdout, re.M)
        self.calls = [c for c in self.calls if c != "outside NSUserNotificationCenter defaultUserNotificationCenter"]    # each start asks for it
        self.assertEqual(outside, any(c.startswith("outside ") for c in self.calls), self.said)
        self.alerts = [c[len("alert "):] for c in self.calls if c.startswith("alert ")]
        self.assertEqual(len(self.alerts), alerts, self.said)
        self.reports = dict(json.loads(x) for x in re.findall(r"^REPORT (.*)$", done.stdout, re.M))
        self.assertNotIn("failed", self.reports, self.said)
        name = os.path.join(self.home, "Library", "Logs", ID, "drydock-electron", "observations.jsonl")
        if not os.path.exists(name):
            return []
        with open(name, "rb") as f:
            return [t.p.read_line(x)["event"] for x in f.read().splitlines(True)]

    def made(self):
        return [c for c in self.calls if c.startswith("engine createView")]

    # -- creations

    def test_each_kind_is_accepted(self):
        lines = self.run_app("""
          tried('window', () => new BrowserWindow(page()));
          tried('view', () => new BrowserView(page()));
          tried('contents view', () => new WebContentsView(page()));
        """, *[of_kind(k) for k in KINDS])
        self.assertEqual(self.reports, {"window": "ok", "view": "ok", "contents view": "ok"}, self.said)
        self.assertEqual(lines, [created(t.A1, k) for k in KINDS], self.said)
        self.assertEqual(len(self.made()), 3)

    def test_the_engine_gets_the_accepted_embedder_preferences(self):
        lines = self.run_app("""
          const win = new BrowserWindow(page({ webviewTag: true, zoomFactor: 1.25 }));
          win.loadURL('test:preferences').catch(() => {});
          await wait(300);
        """, recorded(cls=t.A3, webviewTag=True))
        self.assertEqual(lines, [created(t.A3)], self.said)
        pairs = [json.loads(c[len("preferences "):]) for c in self.calls if c.startswith("preferences ")]
        self.assertEqual(len(pairs), 1, self.said)
        accepted, engine = pairs[0]
        self.assertIs(accepted["webviewTag"], True)
        self.assertIs(accepted["sandbox"], True)
        self.assertEqual(accepted["zoomFactor"], 1.25)
        self.assertEqual(json.dumps(engine, sort_keys=True), json.dumps(accepted, sort_keys=True))

    def test_each_kind_is_refused(self):
        lines = self.run_app("""
          const off = () => page({ webSecurity: false });
          tried('browser-window', () => new BrowserWindow(off()));
          tried('browser-view', () => new BrowserView(off()));
          tried('web-contents-view', () => new WebContentsView(off()));
          tried('utility-process', () => utilityProcess.fork(inApp('preload.js')));
          report('windows', BrowserWindow.getAllWindows().length);
        """, *[of_kind(k) for k in KINDS])
        self.assertEqual(self.reports.pop("windows"), 0)
        self.assertIn("utility-process", self.reports.pop("utility-process"))
        self.assertEqual(self.reports, {k: "This %s isn't available in this converted app because of: allowRunningInsecureContent, webSecurity" % k
                                        for k in KINDS}, self.said)
        self.assertEqual(lines[:3], [refused("allowRunningInsecureContent", "webSecurity", creation=k) for k in KINDS])
        self.assertEqual([(x["kind"], x["creation"]) for x in lines[3:]], [("configuration-refused", "utility-process")])
        self.assertEqual(self.made(), [])

    def test_what_the_engine_does_not_make(self):
        """The class accepts it, and the engine then refuses the view: the app gets that as an error, and no line says it was created."""
        lines = self.run_app("""
          tried('browser-window', () => new BrowserWindow(page()));
          tried('browser-view', () => new BrowserView(page()));
          tried('web-contents-view', () => new WebContentsView(page()));
          report('windows', BrowserWindow.getAllWindows().length);
        """, *[of_kind(k) for k in KINDS], env={"ENGINE_MAKES_NONE": "1"})
        self.assertEqual(self.reports, dict({k: "This %s can't be made" % k for k in KINDS}, windows=0), self.said)
        self.assertEqual(lines, [], self.said)
        self.assertEqual(len(self.made()), 3, self.said)       # each was asked for

    def test_a_page_asks_while_the_app_waits_for_the_host(self):
        """The page's question is there before each answer, and its listener asks the host too."""
        began = time.time()
        lines = self.run_app("""
          const first = new BrowserWindow(page());
          ipcMain.on('ask', (event) => { event.returnValue = new BrowserWindow(page()).id; });
          const nested = (name, make) => { first.loadURL('test:ask').catch(() => {}); return tried(name, make); };
          const outer = nested('window', () => new BrowserWindow(page()));
          nested('process', () => utilityProcess.fork(inApp('preload.js')));
          nested('partition', () => session.fromPartition('x'));
          nested('use', () => app.enableSandbox());
          nested('argument', () => app.commandLine.appendArgument('plain'));
          report('windows', BrowserWindow.getAllWindows().length);
          report('outer', BrowserWindow.fromId(outer.id) === outer);
        """, recorded(), recorded(partition="x"))
        self.assertIn("utility-process", self.reports.pop("process"))
        self.assertEqual(self.reports, {"window": "ok", "partition": "ok", "use": "ok", "argument": "ok", "windows": 7, "outer": True}, self.said)
        self.assertEqual(len([c for c in self.calls if c.startswith("page got {\"value\"")]), 5, self.said)
        self.assertEqual(len(self.made()), 7)
        self.assertEqual(sorted(x["kind"] for x in lines), ["configuration-created"] * 7 + ["configuration-refused"], self.said)
        self.assertLess(time.time() - began, 10)

    def test_the_app_can_keep_what_a_person_closes(self):
        """The button and the menu's Quit through AppKit, and close() and quit(), in the order of genuine Electron's endings."""
        self.run_app("""
          const heard = [], first = new BrowserWindow(page()), second = new BrowserWindow(page());
          let keeps = true;
          const hear = (from, name, as) => from.on(name, (event) => { heard.push(as); if (keeps && event && event.preventDefault) event.preventDefault(); });
          for (const [window, n] of [[first, 1], [second, 2]]) {
            for (const name of ['close', 'closed']) hear(window, name, name + n);
            hear(window.webContents, 'destroyed', 'destroyed' + n);
          }
          for (const name of ['before-quit', 'will-quit', 'quit']) hear(app, name, name);
          const after = async (name, act) => { act(); await wait(150); report(name, [heard.splice(0), BrowserWindow.getAllWindows().length]); };
          const person = (what) => first.loadURL('test:' + what).catch(() => {});
          await after('close', () => second.close());
          await after('press', () => person('press'));
          await after('quit', () => app.quit());
          await after('menu', () => person('quit'));
          keeps = false;
          await after('close, let', () => second.close());
          app.on('quit', () => report('the end', heard));
          person('quit');
          await wait(20000);
        """)
        order = ["before-quit", "close1", "destroyed1", "closed1", "will-quit", "quit"]
        self.assertEqual(self.reports, {"close": [["close2"], 2], "press": [["close1"], 2], "quit": [["before-quit"], 2],
                                        "menu": [["before-quit"], 2], "close, let": [["close2", "destroyed2", "closed2"], 1],
                                        "the end": order}, self.said)

    def test_the_last_window_that_a_person_closes_ends_the_app(self):
        self.run_app("""
          const heard = [], window = new BrowserWindow(page());
          for (const name of ['before-quit', 'will-quit']) app.on(name, () => heard.push(name));
          window.on('closed', () => heard.push('closed'));
          app.on('quit', () => report('the end', heard));
          window.loadURL('test:press').catch(() => {});
          await wait(20000);
        """)
        self.assertEqual(self.reports, {"the end": ["closed", "before-quit", "will-quit"]}, self.said)

    def test_nothing_gets_outside(self):
        """The stand-ins of outside.m, by the host's own ways to show, start or change something."""
        self.run_app("""
          const { dialog, shell, clipboard, safeStorage, globalShortcut, powerSaveBlocker, ShareMenu, Tray } = require('electron');
          const window = new BrowserWindow(page()), save = inApp('x');
          const tray = new Tray(save); tray.setTitle('t'); tray.destroy();
          report('one button', dialog.showMessageBoxSync(window, { message: 'a', buttons: ['one'] }));
          report('sheet', dialog.showMessageBoxSync(window, { message: 'a', buttons: ['one', 'two', 'three'] }));
          dialog.showOpenDialogSync(window, {}); dialog.showOpenDialogSync({}); dialog.showSaveDialogSync(window, { defaultPath: save });
          window.minimize(); window.moveTop(); window.setFullScreen(true); window.flashFrame(true); shell.beep(); shell.showItemInFolder(save);
          app.dock.bounce(); app.dock.setBadge('1'); app.showAboutPanel(); window.show(); app.hide(); app.addRecentDocument(save);
          window.webContents.print({ silent: true });
          new ShareMenu({ texts: ['a'] }).popup({ window });
          report('secret', safeStorage.decryptString(safeStorage.encryptString('a secret')));
          app.relaunch(); app.setLoginItemSettings({ openAtLogin: true });
          globalShortcut.register('Cmd+Shift+F11', () => {}); powerSaveBlocker.start('prevent-display-sleep');
          clipboard.writeText('acceptance'); report('clipboard', clipboard.readText());
          app.dock.downloadFinished(save); await session.defaultSession.clearAuthCache();
          await wait(300);
        """, outside=True)
        said = {c[len("outside "):] for c in self.calls if c.startswith("outside ")}
        for each in ("NSAlert beginSheetModalForWindow:modalDelegate:didEndSelector:contextInfo:", "NSOpenPanel beginSheetModalForWindow:completionHandler:",
                     "NSOpenPanel runModal", "NSSavePanel beginSheetModalForWindow:completionHandler:", "NSBeep", "SecKeychainFindGenericPassword",
                     "SecKeychainAddGenericPassword", "LSSharedFileListInsertItemURL", "RegisterEventHotKey",
                     "IOPMAssertionCreateWithName", "NSTask launchedTaskWithLaunchPath:arguments:", "NSDockTile setBadgeLabel:",
                     "NSSharingServicePicker showRelativeToRect:ofView:preferredEdge:", "NSDocumentController noteNewRecentDocumentURL:",
                     "NSWorkspace selectFile:inFileViewerRootedAtPath:", "NSSystemStatusBar statusItemWithLength:", "NSSystemStatusBar removeStatusItem:"):
            self.assertIn(each, said, self.said)
        for each in ("runModalForWindow:", "requestUserAttention:", "orderFrontStandardAboutPanel:", "hide:", "miniaturize:", "makeKeyAndOrderFront:"):
            self.assertTrue(any(c.endswith(" " + each) for c in said), (each, self.said))
        self.assertEqual(self.reports, {"one button": 0, "sheet": 1, "secret": "a secret", "clipboard": "acceptance"}, self.said)

    def test_it_does_not_start_in_the_users_own_home(self):
        done = subprocess.run([os.path.join(t.PROGRAMS, "acceptance_host"), "/none", "/none", self.resources, self.app, ID, "none"],
                              env={"HOME": self.home, "PATH": "/usr/bin:/bin", "TMPDIR": self.home}, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, universal_newlines=True, timeout=30)
        self.assertEqual((done.returncode, "the user's own home directory" in done.stderr), (2, True), done.stderr)

    def popup(self, handler, how, *creations):
        return self.run_app("""
          const window = new BrowserWindow(page());
          %s
          window.loadURL('test:%s').catch(() => {});
          await wait(500);
        """ % (handler, how), recorded(), *creations)

    def test_a_window_that_a_page_opens(self):
        for how in ("open", "link"):
            before = len(self.popup("", how, recorded(POPUP)))
            self.assertIn("browser http://unit.invalid/new", self.calls, self.said)
            lines = self.popup("", how)
            self.assertNotIn("browser http://unit.invalid/new", self.calls, self.said)
            # Of window.open, the engine isn't told the window's name; a link has none
            unknown = [{"kind": "entry-used", "entry": "api:WebContents#setWindowOpenHandler", "status": "unverified"}] if how == "open" else []
            self.assertEqual([x["kind"] for x in lines[before:]], ["configuration-created"] + [x["kind"] for x in unknown] + ["configuration-refused"], self.said)
            self.assertEqual([x for x in lines[before:] if x["kind"] == "entry-used"], unknown)
            self.assertEqual("that isn't known here: setWindowOpenHandler" in self.said, how == "open", self.said)
            self.assertEqual(lines[-1]["creation"], "window-open")

    def test_child_registration_with_a_receipt(self):
        child = dict(recorded(POPUP), handlers=dict(POPUP["handlers"], window_open=t.receipts.record(True)))
        before = 0
        for partition in ("", "other"):
            lines = self.run_app("""
              const opener = new BrowserWindow(page());
              const contents = opener.webContents;
              contents.setWindowOpenHandler(() => ({ action: 'allow', overrideBrowserWindowOptions:
                { show: false, webPreferences: { partition: %s } } }));
              contents.once('did-create-window', (win, details) => {
                report('child', [win.id, BrowserWindow.fromId(win.id) === win,
                                 win.webContents.session === contents.session, details.url]);
              });
              opener.loadURL('test:open').catch(() => {});
              await wait(500);
            """ % json.dumps(partition), recorded(), child, env={"ENGINE_CHILDREN": "1"})
            self.assertNotIn("browser http://unit.invalid/new", self.calls, self.said)
            # The observation log appends to the first launch's in this home.
            made = [line for line in lines[before:] if line["kind"] == "configuration-created"]
            before = len(lines)
            if partition:
                self.assertIn("window-open refused: partition", self.said)
                self.assertNotIn("child", self.reports, self.said)
                self.assertEqual(len(self.made()), 1, self.said)
                self.assertEqual(len(made), 1, self.said)
            else:
                self.assertEqual(self.reports.get("child"), [2, True, True, "http://unit.invalid/new"], self.said)
                self.assertEqual(len(self.made()), 2, self.said)
                self.assertEqual(made, [created(t.A1), created(t.A2, "window-open")], self.said)

    def test_popup_checks_the_override_even_when_the_hook_removes_itself(self):
        handler = """
          window.webContents.setWindowOpenHandler(() => {
            window.webContents.setWindowOpenHandler(null);
            return { action: 'allow', overrideBrowserWindowOptions: { webPreferences: %s } };
          });
        """
        # grammar.md, Handlers. The handler flags are unconstrained here.
        # A hook that ran still contributes its preference overrides.
        for options in ("{}", "{ nodeIntegration: true }"):
            lines = self.popup(handler % options, "open", recorded(POPUP))
            self.assertEqual("browser http://unit.invalid/new" in self.calls, options == "{}", self.said)
            if options != "{}":
                self.assertEqual(lines[-1], refused("nodeIntegration", creation="window-open"), self.said)

    def test_a3_popup_refusal_names_the_preference(self):
        child = dict(recorded(POPUP, cls=t.A1, preload=t.PRELOAD, webviewTag=False),
                     handlers=dict(POPUP["handlers"], window_open=t.receipts.record(True)))
        lines = self.run_app("""
          const opener = new BrowserWindow(page({ webviewTag: true }));
          opener.webContents.setWindowOpenHandler(() => ({
            action: 'allow', overrideBrowserWindowOptions: page({ webviewTag: true })
          }));
          opener.loadURL('test:open').catch(() => {});
          await wait(500);
        """, recorded(cls=t.A3, webviewTag=True), child, env={"ENGINE_CHILDREN": "1"})
        self.assertEqual([e for e in lines if e["kind"].startswith("configuration-")],
                         [created(t.A3), refused("webviewTag", creation="window-open")], self.said)

    def test_what_a_window_open_handler_gives_is_checked(self):
        """The receipt's handlers are what the app had: one for windows that a page opens."""
        handler = "window.webContents.setWindowOpenHandler(() => ({ action: 'allow', overrideBrowserWindowOptions: { webPreferences: %s } }));"
        having = {"handlers": dict(POPUP["handlers"], window_open=t.receipts.record(True))}
        for given, names in (("{ nodeIntegration: true }", ("nodeIntegration",)), ("{ webSecurity: () => {} }", ("allowRunningInsecureContent", "webSecurity"))):
            lines = self.popup(handler % given, "open", dict(recorded(POPUP), **having))
            self.assertNotIn("browser http://unit.invalid/new", self.calls, self.said)
            self.assertEqual(lines[-1], refused(*names, creation="window-open"), self.said)
        self.popup(handler % "{}", "open", dict(recorded(POPUP), **having))
        self.assertIn("browser http://unit.invalid/new", self.calls, self.said)

    def test_a_value_that_cannot_be_carried(self):
        lines = self.run_app("""
          tried('looked at', () => new BrowserWindow(page({ webSecurity: () => {} })));
          tried('not looked at', () => new BrowserWindow(page({ zoomFactor: () => {} })));
          tried('partition', () => session.fromPartition({}));
        """)
        self.assertIn("webSecurity, which is a function", self.reports["looked at"])
        self.assertIn("zoomFactor, which is a function", self.reports["not looked at"])
        self.assertIn("name, which is an object", self.reports["partition"])
        self.assertEqual(lines, [refused("allowRunningInsecureContent", "webSecurity")])     # a use has no line for it, by a ruling

    # -- uses

    def test_a_refused_switch_ends_the_app_with_its_line_written(self):
        for call in ("appendSwitch('no-sandbox')", "appendArgument('--no-sandbox')"):
            shutil.rmtree(os.path.join(self.home, "Library"), ignore_errors=True)
            lines = self.run_app("""
              report('before', 1);
              try { app.commandLine.%s; } catch (error) { report('caught', error.message); }
              report('after', 1);
            """ % call, alerts=1)
            self.assertEqual(self.reports, {"before": 1}, self.said)
            self.assertEqual(lines, [record("switches")])
        shutil.rmtree(os.path.join(self.home, "Library"))
        self.assertEqual(self.run_app("tried('plain', () => app.commandLine.appendArgument('plain'));"), [])
        self.assertEqual(self.reports, {"plain": "ok"})

    def test_a_refused_switch_is_final_whatever_the_app_does(self):
        for exits in (False, True):
            shutil.rmtree(os.path.join(self.home, "Library"), ignore_errors=True)
            lines = self.run_app("""
              report('pid', process.pid);
              const make = (name) => {
                tried(name, () => new BrowserWindow(page()));
                tried(name + ' use', () => session.fromPartition('x'));
              };
              %s
              tried('switch', () => app.commandLine.appendSwitch('no-sandbox'));
              report('has it', app.commandLine.hasSwitch('no-sandbox'));
              make('at once');
              setInterval(() => {}, 1000);
              await wait(1000);
              make('later');
            """ % ("process.on('exit', () => make('in exit'));" if exits else "process.exit = () => {};"),
                recorded(), recorded(partition="x"), alerts=1)
            pid = self.reports.pop("pid")
            why = "The command-line switch no-sandbox isn't available in this converted app"
            self.assertEqual(self.alerts, ["This app can\u2019t go on. " + why])
            # The host answers no more once it has ended its side
            names = ("in exit", "in exit use") if exits else ("switch", "at once", "at once use", "has it")
            self.assertEqual(sorted(self.reports), sorted(names), self.said)
            self.assertFalse(self.reports.pop("has it", False), self.said)
            self.assertEqual(self.reports.get("switch", why), why)
            for name, said in self.reports.items():
                self.assertTrue(said == why or "there is no answer" in said, self.said)
            self.assertEqual((lines, self.made()), ([record("switches")], []), self.said)
            for _ in range(50):
                try:
                    os.kill(pid, 0)
                except OSError:
                    break
                time.sleep(0.1)
            else:
                self.fail("the app's process goes on")

    def test_a_session_preload(self):
        body = """
          fs.writeFileSync(inApp('session.js'), '// MARK-session');
          tried('session', () => session.defaultSession.registerPreloadScript({ type: 'frame', filePath: inApp('session.js') }));
          const show = async (name) => {
            const window = tried(name, () => new BrowserWindow(page()));
            window.loadURL('test:preloads').catch(() => {});
            await wait(200);
          };
          await show('first');
          fs.unlinkSync(inApp('session.js'));
          fs.writeFileSync(path.join(process.env.HOME, 'outside.js'), '// MARK-outside');
          fs.symlinkSync(path.join(process.env.HOME, 'outside.js'), inApp('session.js'));
          await show('second');
          await show('third');
          tried('worker', () => session.defaultSession.registerPreloadScript({ type: 'service-worker', filePath: inApp('session.js') }));
        """
        lines = self.run_app(body, session_preloads=True)
        self.assertEqual([c.split(" ", 2)[2] for c in self.calls if c.startswith("preload ")],
                         ["MARK-session", "MARK-own", "MARK-outside", "MARK-own", "MARK-outside", "MARK-own"], self.said)
        self.assertEqual((self.reports["session"], "service-worker" in self.reports["worker"]), ("ok", True))
        kinds = [x["kind"] for x in lines]      # one line for the path, once it leads outside the app
        self.assertEqual(kinds, ["configuration-created", "outside-preload", "configuration-created", "configuration-created", "failure"], self.said)
        self.assertEqual(lines[-1], error("cap:service-worker-preload"))

    def test_an_open_window_keeps_its_own_preload(self):
        """An open window's scripts are read again whenever its session gets one."""
        lines = self.run_app("""
          const window = tried('window', () => new BrowserWindow(page()));
          const again = async (name) => {
            tried(name, () => session.defaultSession.registerPreloadScript({ type: 'frame', filePath: inApp('session.js') }));
            window.loadURL('test:preloads').catch(() => {});
            await wait(200);
          };
          fs.writeFileSync(inApp('session.js'), '// MARK-session');
          fs.writeFileSync(inApp('preload.js'), '// MARK-changed');
          await again('changed');
          fs.unlinkSync(inApp('preload.js'));
          await again('missing');
          fs.writeFileSync(path.join(process.env.HOME, 'outside.js'), '// MARK-outside');
          fs.symlinkSync(path.join(process.env.HOME, 'outside.js'), inApp('preload.js'));
          await again('outside');
          await again('outside again');
        """, session_preloads=True)
        self.assertEqual(set(self.reports.values()), {"ok"}, self.said)
        own = [c.split(" ", 2)[2] for c in self.calls if c.startswith("preload ") and "session" not in c]
        self.assertEqual(own, ["MARK-changed"] * 4, self.said)
        self.assertEqual([x["kind"] for x in lines], ["configuration-created", "outside-preload"], self.said)

    def test_a_session_preload_that_the_receipt_lacks(self):
        lines = self.run_app("""
          tried('session', () => session.defaultSession.setPreloads([inApp('preload.js')]));
          report('kept', session.defaultSession.getPreloads());
        """)
        self.assertIn("wasn't found when the app was converted", self.reports["session"])
        self.assertEqual((self.reports["kept"], lines), ([], [record("session_preloads")]))

    def test_no_persist_partition(self):
        lines = self.run_app("""
          tried('session', () => session.fromPartition('persist:x'));
          tried('preference', () => new BrowserWindow(page({ partition: 'persist:x' })));
          tried('path', () => session.fromPath('/tmp/x'));
          tried('memory', () => session.fromPartition('x'));
        """, recorded(), recorded(partition="x"))
        self.assertIn("persist:", self.reports["session"])
        self.assertIn("partition", self.reports["preference"])
        self.assertIn("fromPath", self.reports["path"])
        self.assertEqual(self.reports["memory"], "ok")
        self.assertEqual(lines, [error("cap:partition-persist"), refused("partition"), error("api:session.fromPath")], self.said)

    def test_the_other_uses(self):
        body = """
          tried('sandbox', () => app.enableSandbox());
          tried('remote', () => require('@electron/remote/main'));
        """
        self.assertEqual(self.run_app(body), [record("remote_package")], self.said)
        self.assertEqual((self.reports["sandbox"], "@electron/remote" in self.reports["remote"]), ("ok", True))

    # -- without a receipt

    def test_without_a_receipt_only_a_choice_accepts(self):
        body = """
          tried('window', () => new BrowserWindow(page({ webSecurity: false })));
          tried('session', () => session.fromPartition('persist:x'));
        """
        self.assertEqual(self.run_app(body, how="none"), [])
        self.assertEqual(self.reports, {"window": "Nothing can be created now", "session": "Nothing can be used now"}, self.said)
        self.assertEqual(self.run_app(body, how="test"), [])
        self.assertEqual(self.reports, {"window": "ok", "session": "ok"}, self.said)


if __name__ == "__main__":
    unittest.main()
