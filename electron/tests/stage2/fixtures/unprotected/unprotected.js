'use strict';
// spec: run_fixtures.py "stage" -- the app's entry when a protection is taken out: these two are the app's own to give away
const { app, ipcMain, session } = require('electron');

const slug = process.argv.find((a) => a.startsWith('fixture=')).slice('fixture='.length);
if (slug.endsWith('-permission')) {
  const allow = (s) => {
    s.setPermissionRequestHandler((_contents, _permission, answer) => answer(true));
    s.setPermissionCheckHandler(() => true);
  };
  app.whenReady().then(() => allow(session.defaultSession));
}
if (slug.endsWith('-closed-document')) {
  // An answer goes to every call of that window that still waits, and to whatever document it shows by then.
  const handle = ipcMain.handle;
  const waiting = new Map();
  ipcMain.handle = (channel, f) => handle.call(ipcMain, channel, channel !== 'slow' ? f : ({ sender }, ...values) => {
    const { id } = sender;
    return new Promise((resolve) => {
      waiting.set(id, (waiting.get(id) || []).concat(resolve));
      f({ sender }, ...values).then((reply) => {
        const all = waiting.get(id) || [];
        waiting.delete(id);
        for (const one of all) one(reply);
        if (!sender.isDestroyed()) sender.send('tell', reply);
      });
    });
  });
}
if (slug.endsWith('-no-address')) {
  // platform: Electron 44 runs no sandboxed preload in a document that was never committed
  //           (electron_sandboxed_renderer_client.cc), so a leaking preload would show nothing there. The app itself puts
  //           the names in such a child.
  app.on('browser-window-created', (_event, win) => setTimeout(() => {
    const frame = !win.isDestroyed() && win.webContents.mainFrame;
    if (!frame || !['', 'about:blank'].includes(frame.url)) return;
    frame.executeJavaScript('window.require = window.process = () => {};'
      + 'window.webkit = { messageHandlers: { recaulk: { postMessage() {} } } }; 0').catch(() => {});
  }, 400));
}
require('./main.js');
