'use strict';
// spec: questions.json blank-popup -- listen before the opener asks, including events before did-create-window.
const { app, BrowserWindow } = require('electron');
const { run } = require('./run.js');
const { serve } = require('./server.js');
const { ask, wait, until } = require('./windows.js');

run({
  async 'blank-popup'(r) {
    const site = await serve();
    const opener = new BrowserWindow({ show: false });
    const control = site.origin + '/page.html?control';
    try {
      await opener.loadURL(site.origin + '/page.html');
      opener.webContents.setWindowOpenHandler(() => ({ action: 'allow', overrideBrowserWindowOptions: { show: false } }));
      for (const [name, args] of [['omitted', ''], ['empty', "''"], ['about:blank', "'about:blank'"], ['page', JSON.stringify(control)]]) {
        const seen = new Map();
        let child;
        const start = Date.now();
        function watch(contents) {
          if (seen.has(contents)) return;
          const events = [];
          seen.set(contents, events);
          for (const event of ['did-start-loading', 'did-navigate', 'dom-ready', 'did-finish-load', 'did-stop-loading', 'did-fail-load'])
            contents.on(event, () => events.push([event, Date.now() - start]));
        }
        const observe = (_event, contents) => watch(contents);
        const made = (win) => { child = win; watch(win.webContents); };
        app.on('web-contents-created', observe);
        opener.webContents.once('did-create-window', made);
        try {
          const opened = await ask(opener, '!!window.open(' + args + ')');
          await until('child', () => child, 3000);
          await wait(1500);
          const events = seen.get(child.webContents);
          r.control(name + ' opened', opened, true);
          if (name === 'page') r.control('ordinary page finished', events.some(([e]) => e === 'did-finish-load'), true);
          r.note(name, { events, elapsed: Date.now() - start, loading: child.webContents.isLoading() });
        } finally {
          app.removeListener('web-contents-created', observe);
          opener.webContents.removeListener('did-create-window', made);
          if (child && !child.isDestroyed()) child.destroy();
        }
      }
    } finally {
      opener.destroy();
      site.close();
    }
  },
});
