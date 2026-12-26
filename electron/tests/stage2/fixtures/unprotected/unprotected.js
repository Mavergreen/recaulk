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
  const handle = ipcMain.handle;
  ipcMain.handle = (channel, f) => handle.call(ipcMain, channel, channel !== 'slow' ? f : async (event, ...values) => {
    const { sender } = event;
    const reply = await f(event, ...values);
    if (!sender.isDestroyed()) sender.send('tell', reply);
    return reply;
  });
}
require('./main.js');
