# platform: macOS-only -- Mac OS X 10.9 with Aqua WebKit, openssl35 and libcxx22 installed: it starts the core that
#           tests/electron/core-build.sh built, under the loader. Everywhere else core-build.sh says that it didn't
# spec: electron/runtime/core/EHCore.m, electron/runtime/loader/loader.h -- the core's entry: what it refuses, that no code of the app's
#       runs then and no line says that it was launched, and then an app that goes the whole way. Nothing shows on the screen
#       and nothing of a page's is kept: electron/tests/loader/core_stand_ins.m, which core-build.sh looks for before it runs this
#   usage: PROGRAMS=DIRECTORY NODE=PREFIX python3 test_core.py
#          PROGRAMS has runtime.dylib, core.dylib, js, start, libnode-lacks.dylib; PREFIX is a node24 that can run from where it is
import json
import os
import plistlib
import re
import shutil
import subprocess
import unittest

import run  # noqa: E402
from test_acceptance import A3, WINDOW, recorded  # noqa: E402

PROGRAMS, NODE = os.environ["PROGRAMS"], os.environ["NODE"]
WEBKIT = "/System/Library/Frameworks/WebKit.framework/Versions/A/Resources/Info.plist"
APP = """
const { app, BrowserWindow, ipcMain } = require('electron');
const report = (name, value) => console.log('REPORT ' + JSON.stringify([name, value]));
report('began', true);
app.whenReady().then(async () => { %s
}).catch((error) => report('failed', error.stack)).then(() => app.quit());
"""


class Core(run.Base):
    of, put, write_info = run.Loader.of, run.Loader.put, run.Loader.write_info
    write_app_info = run.Loader.write_app_info
    write_receipt, write_webkit = run.Loader.write_receipt, run.Loader.write_webkit

    def setUp(self):
        run.Base.setUp(self)
        for name in ("runtime.dylib", "core.dylib"):
            os.link(os.path.join(PROGRAMS, name), os.path.join(self.home, name))
        shutil.copytree(os.path.join(PROGRAMS, "js"), os.path.join(self.home, "js"))
        self.app = os.path.join(self.home, "Some.app")
        self.resources = os.path.join(self.app, "Contents", "Resources")
        self.z = os.path.join(self.app, "Contents", "MacOS", "z")
        self.payload = os.path.join(self.resources, "app.asar")
        os.makedirs(os.path.dirname(self.z))
        os.makedirs(self.payload)
        shutil.copy(os.path.join(PROGRAMS, "start"), self.z)
        self.write_app_info(CFBundleIdentifier=run.ID, LSBackgroundOnly=True)       # no Dock icon
        self.write("package.json", json.dumps({"name": "some-app", "productName": "Some App", "version": "4.5.6", "main": "other.js"}))
        self.write("main.js", APP % "")
        self.write("other.js", "console.log('REPORT [\"began\", \"the wrong script\"]')")
        self.receipt = self.of(run.t.PASEO, WINDOW)
        self.write_receipt()
        self.prefix = os.path.join(self.home, "prefixes", "node24")
        os.makedirs(os.path.dirname(self.prefix))
        shutil.copytree(NODE, self.prefix, symlinks=True, copy_function=os.link)      # libnode is large. No test writes to one of these files
        self.webkit = os.path.join(self.home, "WebKit.plist")
        with open(WEBKIT, "rb") as f:
            self.write_webkit(plistlib.load(f)["CFBundleVersion"])
        self.shown, self.called = os.path.join(self.home, "dialog"), os.path.join(self.home, "calls")

    def write(self, name, text):
        with open(os.path.join(self.payload, name), "w") as f:
            f.write(text)

    def start(self, *args, **env):
        """Its status; and in self what the app reported, the dialogs, the calls to stand-ins and the events written"""
        for f in (self.shown, self.called):
            if os.path.exists(f):
                os.remove(f)
        env = dict({"HOME": self.home, "CFFIXED_USER_HOME": self.home, "TMPDIR": self.home, "PATH": "/usr/bin:/bin",
                    "LOADER_TEST_RUNTIME": os.path.join(self.home, "runtime.dylib"), "LOADER_TEST_WEBKIT": self.webkit,
                    "LOADER_TEST_DIALOG": self.shown, "LOADER_TEST_CALLS": self.called, "LOADER_TEST_PREFIXES": os.path.dirname(self.prefix)}, **env)
        r = subprocess.run([self.z] + list(args), cwd="/", env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           universal_newlines=True, timeout=60)
        self.stdout, self.stderr = r.stdout, r.stderr
        self.said = r.stdout + r.stderr

        def lines(name):
            if not os.path.exists(name):
                return []
            with open(name, encoding="utf-8") as f:
                return f.read().splitlines()
        self.dialogs, self.calls = lines(self.shown), lines(self.called)
        self.reports = dict(json.loads(x) for x in re.findall(r"^REPORT (.*)$", r.stdout, re.M))
        self.written = [json.loads(x)["event"] for x in lines(self.file)]
        shown = re.findall(r"outside (?!NSUserNotificationCenter defaultUserNotificationCenter)\S+ .*", self.said)       # each start asks for that
        self.assertEqual(shown, [], self.said)
        return r.returncode

    def refuses(self, *why, **how):
        """By the loader or the core: with one dialog, no code of the app's, and no line that says it was launched"""
        requirement, status = how.pop("requirement", None), how.pop("status", 78)
        self.assertEqual(self.start(), status, self.said)
        alerts = [x for x in self.calls if x.startswith("alert ")]
        self.assertEqual(len(self.dialogs) + len(alerts), 1, self.said)
        for w in why:
            self.assertIn(w, (self.dialogs + alerts)[0])
        self.assertEqual(self.reports, {}, self.said)
        self.assertEqual(self.written, [{"kind": "requirement-refused", "requirement": requirement}] if requirement else [], self.said)

    # -- the loader refuses, and the core is never asked

    def test_permission_windows_need_the_fresh_guest(self):
        self.assertEqual(self.start("fixture=browser-window-permission",
                                   LOADER_TEST_GUEST_WINDOWS="1", RECAULK_ELECTRON_PROBES="true",
                                   RECAULK_DISPOSABLE_GUEST="1"), 73, self.said)
        self.assertEqual(self.reports, {})

    def test_certificate_pin_needs_the_fresh_guest(self):
        self.assertEqual(self.start("fixture=browser-window-insecure-content",
                                   LOADER_TEST_GUEST_CERT="AA==", RECAULK_ELECTRON_PROBES="true",
                                   RECAULK_DISPOSABLE_GUEST="1"), 73, self.said)
        self.assertEqual(self.reports, {})

    def test_no_receipt(self):
        shutil.rmtree(os.path.join(self.resources, "drydock-electron"))
        self.refuses("receipt")

    def test_a_wrong_receipt(self):
        self.write_receipt(digest="0" * 64)
        self.refuses("receipt")

    def test_no_libnode(self):
        os.remove(os.path.join(self.prefix, "lib", "libnode.137.dylib"))
        # spec: electron/runtime/loader/EHNodeFacts.c -- the loader reads libnode for the C++ library that it would load, so it is that which it can't find first
        self.refuses("Node", "none that can be read", requirement="cxx-runtime")
        shutil.rmtree(self.prefix)
        os.remove(self.file)
        self.refuses("Node", requirement="node")

    def test_a_libnode_without_one_export(self):
        os.remove(os.path.join(self.prefix, "lib", "libnode.137.dylib"))
        self.put("libnode-lacks.dylib", os.path.join(self.prefix, "lib", "libnode.137.dylib"))
        self.refuses("Node", "doesn't have _uv_version", requirement="node")

    # -- the core refuses

    def test_another_webkit_than_the_installed_one(self):
        self.write_webkit("9625.99")
        self.refuses("WebKit", "9625.99", requirement="webkit")

    def test_no_main_script(self):
        os.remove(os.path.join(self.payload, "main.js"))
        self.refuses("the app", "main.js")

    def test_scripts_that_are_not_there(self):
        os.remove(os.path.join(self.home, "js", "world-page.js"))
        self.refuses("Recaulk's Electron runtime", "world-page.js")

    def test_a_node_that_does_not_start(self):
        node = os.path.join(self.prefix, "bin", "node")
        os.remove(node)
        self.refuses("Node", requirement="node")

    def test_a_node_that_ends_before_it_asks(self):
        node = os.path.join(self.prefix, "bin", "node")
        os.remove(node)
        with open(node, "w") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(node, 0o755)
        self.refuses("Its Node ended before the app began", status=0)

    # -- and it goes the whole way

    def test_an_app_starts(self):
        self.write("main.js", APP % """
          report('versions', [process.versions.electron, process.versions.chrome, process.versions.node]);
          report('app', [app.getName(), app.getVersion(), app.getAppPath(), process.resourcesPath, app.isPackaged]);
          report('argv', process.argv);
          report('environment', Object.keys(process.env).filter((name) => /^(EH_|RECAULK)/.test(name)));
          report('agent', app.userAgentFallback);
        """)
        self.assertEqual(self.start("--one", "two", EH_START_URL="http://unit.invalid/", RECAULK_ENGINE="webkit1"), 0, self.said)
        presented = self.receipt["environment"]
        electron, chrome = presented["process.versions.electron"], presented["process.versions.chrome"]
        self.assertEqual(self.dialogs + [x for x in self.calls if x.startswith("alert ")], [], self.said)
        self.assertEqual(self.reports["versions"][:2], [electron, chrome], self.said)
        self.assertEqual(self.reports["app"], ["Some App", "4.5.6", self.payload, self.resources, True])
        self.assertEqual(self.reports["argv"], [self.z, "--one", "two"])
        self.assertEqual(self.reports["environment"], ["RECAULK_ENGINE"])      # the core doesn't know the name, and takes nothing for it
        self.assertEqual(self.reports["agent"], "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) "
                         "SomeApp/4.5.6 Chrome/%s Electron/%s Safari/537.36" % (chrome, electron))
        self.assertEqual(self.written[0]["kind"], "launched")
        self.assertIs(self.written[0]["snapshot"], False)       # the pinned pkg's files have none before they are installed
        self.assertEqual([x["kind"] for x in self.written].count("launched"), 1)
        self.assertIn("store of an app", self.calls)

    def test_form_post_to_a_session_scheme(self):
        self.write("preload.js", "// No page API needed")
        self.write("main.js", APP % """
          const { session } = require('electron');
          const partition = 'form';
          const preload = require('path').join(__dirname, 'preload.js');
          let finish;
          const posted = new Promise(resolve => { finish = resolve; });
          session.fromPartition(partition).protocol.handle('unit', async request => {
            if (request.method === 'POST') {
              report('posted', [Buffer.from(await request.clone().arrayBuffer()).toString('hex')]);
              report('text', typeof request.text === 'function' ? await request.text() : null);
              return { url: 'sink://other/landing' };
            }
            return { mimeType: 'text/html', data: '<form method="post" action="unit://app/submit"><input name="key" value="a b"></form>' };
          });
          session.fromPartition(partition).protocol.handle('sink', async request => {
            finish([request.method, !!request.uploadData, Object.keys(request.headers)]);
            return { mimeType: 'text/html', data: 'posted' };
          });
          const win = new BrowserWindow({ show: false, webPreferences: { partition, preload } });
          await win.loadURL('unit://app/index.html');
          await win.webContents.executeJavaScript('setTimeout(() => document.forms[0].submit(), 0); true');
          report('redirect', await posted);
        """)
        self.receipt = self.of(run.t.PASEO, recorded(partition="form", preload="app.asar/preload.js"))
        self.write_receipt()
        self.assertEqual(self.start(), 0, self.said)
        self.assertEqual(self.reports["redirect"], ["GET", False, []], self.said)
        self.assertEqual(self.reports["text"], "key=a+b", self.said)
        self.assertEqual(self.reports["posted"], [b"key=a+b".hex()], self.said)

    def test_fixture_progress_uses_only_phase_names(self):
        self.write("preload.js", "// No page API needed")
        self.write("main.js", APP % """
          const preload = require('path').join(__dirname, 'preload.js');
          const win = new BrowserWindow({ show: false, webPreferences: { partition: 'trace', preload } });
          await win.loadURL('data:text/html,<body>private-page');
          await win.webContents.executeJavaScript("window.checks = { where: () => 'private-answer' }; true");
          report('answer', await win.webContents.executeJavaScript('checks.where()'));
        """)
        self.receipt = self.of(run.t.PASEO, recorded(partition="trace", preload="app.asar/preload.js"))
        self.write_receipt()
        permission = "fixture=browser-window-permission"
        other = "fixture=browser-window-other"
        for args in [(permission,), ("fixture=browser-window-insecure-content",), (other,), (other, permission)]:
            self.assertEqual(self.start(*args), 0, self.said)
            self.assertEqual(self.reports.get("answer"), "private-answer", self.said)
            self.assertNotIn("fixture-phase ", self.stdout)
            phases = [line for line in self.stderr.splitlines() if "fixture-phase " in line]
            if other in args:
                self.assertEqual(phases, [])
                continue
            expected = ["fixture-phase navigation-start", "fixture-phase navigation-commit", "fixture-phase navigation-finish",
                        "fixture-phase evaluate", "fixture-phase result", "fixture-phase where", "fixture-phase result",
                        "fixture-phase leave"]
            self.assertEqual(phases[:len(expected)], expected)
            closing = ["fixture-phase navigation-start", "fixture-phase navigation-commit", "fixture-phase navigation-finish"]
            self.assertEqual(phases[len(expected):], closing[:len(phases) - len(expected)])

    def test_same_scheme_in_two_sessions(self):
        self.write("preload.js", "// No page API needed")
        self.write("main.js", APP % """
          const { session } = require('electron');
          const names = ['first', 'second'];
          for (const name of names) {
            const protocol = session.fromPartition(name).protocol;
            session.fromPartition(name).setUserAgent('Session/' + name);
            protocol.handle('unit', async () => ({ mimeType: 'text/html', data: '<body>' + name + '</body>' }));
          }
          const preload = require('path').join(__dirname, 'preload.js');
          const windows = names.map(partition => new BrowserWindow({ show: false, webPreferences: { partition, preload } }));
          const read = async (window) => {
            await window.loadURL('unit://app/index.html');
            return window.webContents.executeJavaScript('document.body.textContent');
          };
          report('pages', await Promise.all(windows.map(read)));
          report('agents', await Promise.all(windows.map(w => w.webContents.executeJavaScript('navigator.userAgent'))));
          session.fromPartition('second').protocol.unhandle('unit');
          report('remaining', await read(windows[0]));
        """)
        self.receipt = self.of(run.t.PASEO, *(recorded(partition=name, preload="app.asar/preload.js") for name in ("first", "second")))
        self.write_receipt()
        self.assertEqual(self.start(), 0, self.said)
        self.assertEqual(self.reports.get("pages"), ["first", "second"], self.said)
        self.assertEqual(self.reports.get("agents"), ["Session/first", "Session/second"], self.said)
        self.assertEqual(self.reports.get("remaining"), "first", self.said)

    def test_navigation_messages_reach_the_app_once(self):
        self.check_closing_messages("await win.loadFile(path.join(__dirname, 'two.html'));")

    def test_window_close_messages_reach_the_app_once(self):
        self.check_closing_messages("""
          app.on('window-all-closed', () => {});
          const closed = new Promise(resolve => win.once('closed', resolve));
          win.close();
          await closed;
        """)

    def test_reload_messages_reach_the_app_once(self):
        self.check_closing_messages("""
          const loaded = new Promise(resolve => win.webContents.once('did-finish-load', resolve));
          win.webContents.reload();
          await loaded;
          report('finishedAfterPreload', reloaded);
        """)
        self.assertIs(self.reports.get("distinct"), True, self.said)
        self.assertIs(self.reports.get("finishedAfterPreload"), True, self.said)

    def check_closing_messages(self, leave):
        self.write("one.html", "<body>one</body>")
        self.write("two.html", "<body>two</body>")
        self.write("preload.js", """
          const { ipcRenderer } = require('electron');
          if (location.pathname.endsWith('/one.html')) {
            const reply = ipcRenderer.sendSync('control', 40);
            if (reply !== 'reload') for (const name of ['beforeunload', 'pagehide']) {
              addEventListener(name, () => {
                try { ipcRenderer.sendSync('save', name, reply); }
                catch (error) { ipcRenderer.send('unanswered', name, error.message); }
              });
            }
          }
        """)
        self.write("main.js", APP % ("""
          const path = require('path');
          const saved = [], unanswered = [];
          let firstFrame, reloaded = false;
          ipcMain.on('control', (event, value) => {
            if (firstFrame) {
              reloaded = true;
              report('distinct', event.senderFrame !== firstFrame);
              event.returnValue = 'reload';
            } else {
              firstFrame = event.senderFrame;
              event.returnValue = value + 2;
            }
          });
          ipcMain.on('save', (event, name, reply) => {
            saved.push([name, reply, path.basename(event.senderFrame.url),
                        event.sender === win.webContents, event.senderFrame === firstFrame]);
            event.returnValue = 'saved';
          });
          ipcMain.on('unanswered', (event, name, reason) => unanswered.push([name, reason, event.senderFrame === firstFrame]));
          const win = new BrowserWindow({ show: false, webPreferences: { preload: path.join(__dirname, 'preload.js') } });
          await win.loadFile(path.join(__dirname, 'one.html'));
          app.once('will-quit', () => {
            report('saved', saved);
            report('unanswered', unanswered);
          });
          %s
          report('completed', true);
        """ % leave))
        self.receipt = self.of(run.t.PASEO, recorded(preload="app.asar/preload.js"))
        self.write_receipt()
        self.assertEqual(self.start(), 0, self.said)
        self.assertIs(self.reports.get("completed"), True, self.said)
        names = ["beforeunload", "pagehide"]
        self.assertEqual(self.reports.get("saved"), [[name, 42, "one.html", True, True] for name in names], self.said)
        self.assertEqual(self.reports.get("unanswered"),
                         [[name, "sendSync: no answer from the app", True] for name in names], self.said)
        self.assertEqual([x for x in self.written if x["kind"] == "sync-unanswered"],
                         [{"kind": "sync-unanswered", "count": 1, "origin": "file"}] * 2)

    def test_embedder_observes_a_refused_webview_without_creating_a_guest(self):
        self.write("preload.js", "// No guest preload")
        self.write("index.html", """
          <body><script>
            window.result = new Promise(resolve => {
              const tag = document.createElement('webview');
              tag.addEventListener('error', () => resolve('error'));
              tag.setAttribute('src', 'about:blank');
              document.body.appendChild(tag);
              setTimeout(() => resolve('silent'), 3000);
            });
          </script></body>
        """)
        self.write("main.js", APP % """
          const path = require('path');
          const win = new BrowserWindow({ show: false, webPreferences: {
            webviewTag: true, preload: path.join(__dirname, 'preload.js')
          } });
          await win.loadFile(path.join(__dirname, 'index.html'));
          report('attach', await win.webContents.executeJavaScript('window.result'));
        """)
        self.receipt = self.of(run.t.PASEO, recorded(cls=A3, webviewTag=True, preload="app.asar/preload.js"))
        self.write_receipt()
        self.assertEqual(self.start(), 0, self.said)
        self.assertEqual(self.reports.get("attach"), "error", self.said)
        self.assertEqual([x for x in self.written if x["kind"] == "configuration-created"],
                         [{"kind": "configuration-created", "creation": "browser-window", "class": A3}])
        self.assertEqual([x for x in self.written if x.get("entry") == "api:WebviewTag@renderer"],
                         [{"kind": "entry-used", "entry": "api:WebviewTag@renderer", "status": "unverified"}])

    def test_a_window_whose_preload_and_page_talk_to_the_app(self):
        """The preload is the app's own text alone: WebKit1's renderer.js, which would come before it, is in no core."""
        self.write("preload.js", """
          const { contextBridge, ipcRenderer } = require('electron');
          ipcRenderer.send('preload', [typeof window.__electronRuntime, typeof window.__electronHostBridge, process.type, process.versions.electron]);
          contextBridge.exposeInMainWorld('api', { ask: (value) => ipcRenderer.invoke('ask', value) });
        """)
        self.write("index.html", "<script>api.ask(20).then((sum) => api.ask([sum, typeof require, typeof ipcRenderer]));</script>")
        self.write("main.js", APP % """
          const path = require('path');
          ipcMain.on('preload', (event, seen) => report('preload', seen));
          const asked = [];
          const done = new Promise((resolve) => ipcMain.handle('ask', (event, value) => {
            asked.push(value);
            if (asked.length === 2) resolve();
            return value + 1;
          }));
          const window = new BrowserWindow({ show: false, webPreferences: { preload: path.join(__dirname, 'preload.js') } });
          await window.loadFile(path.join(__dirname, 'index.html'));
          await done;
          report('asked', asked);
        """)
        self.receipt = self.of(run.t.PASEO, recorded(preload="app.asar/preload.js"))
        self.write_receipt()
        self.assertEqual(self.start(), 0, self.said)
        self.assertEqual(self.reports.get("asked"), [20, [21, "undefined", "undefined"]], self.said)
        self.assertEqual(self.reports.get("preload"), ["undefined", "undefined", "renderer", self.receipt["environment"]["process.versions.electron"]])
        self.assertIn({"kind": "configuration-created", "creation": "browser-window", "class": "A1-sandboxed"}, self.written)


if __name__ == "__main__":
    unittest.main()
