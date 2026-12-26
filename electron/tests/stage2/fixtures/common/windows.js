'use strict';
const { BrowserWindow, ipcMain } = require('electron');

const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function open(url, webPreferences) {
  const win = new BrowserWindow({ show: false, width: 800, height: 600, webPreferences });
  await win.loadURL(url);
  return win;
}

// The value of an expression in the page's own world; a promise is waited for.
const ask = (win, expression) => win.webContents.executeJavaScript(expression, true);

// What reaches the app, and the app's answers.
function ipc() {
  const heard = { ping: [], ask: [], pair: [], slow: [] };
  ipcMain.on('ping', (_event, value) => { heard.ping.push(value); });
  ipcMain.on('pair', (event, value) => { heard.pair.push(value); event.returnValue = value; });
  ipcMain.on('sync', (event, value) => { event.returnValue = value && value.first === 'line' ? 'first answer' : value; });
  ipcMain.on('sync-null', (event) => { event.returnValue = null; });
  ipcMain.handle('ask', (_event, value) => {
    heard.ask.push(value);
    if (value instanceof Uint8Array) return Uint8Array.from(value, (b) => 255 - b);
    return { answer: value };
  });
  ipcMain.handle('refuse', () => { throw new Error('the app said no'); });
  ipcMain.handle('slow', () => new Promise((resolve) => { heard.slow.push(resolve); }));
  return heard;
}

async function until(what, test, ms = 5000) {
  for (const end = Date.now() + ms; !test();) {
    if (Date.now() > end) throw new Error(`waited ${ms} ms for ${what}`);
    await wait(20);
  }
}

// The window that the page's window.open makes. null: refused, by null or an exception in the page and no window here.
async function child(win, url, webPreferences) {
  win.webContents.setWindowOpenHandler(() => ({ action: 'allow',
    overrideBrowserWindowOptions: { show: false, width: 400, height: 300, webPreferences } }));
  let made = null;
  const note = (w) => { made = w; };
  win.webContents.on('did-create-window', note);
  const got = await ask(win, `(() => {
    window.child = null;
    try { window.child = window.open(${url === null ? '' : JSON.stringify(url)}); } catch (e) { return 'throws ' + e.name; }
    return window.child ? 'opened' : 'null';
  })()`);
  await wait(got === 'opened' ? 0 : 500);
  if (got === 'opened') await until('the child window', () => made);
  win.webContents.removeListener('did-create-window', note);
  // The first empty document, whose address says nothing about when it is done.
  const empty = url === null || url === 'about:blank';
  if (made && !empty) {
    await until('the child\'s page', () => made.webContents.getURL() === url && !made.webContents.isLoading());
  } else if (made) {
    await wait(1000);
  }
  return { got, win: made };
}

module.exports = { ask, child, ipc, open, until, wait };
