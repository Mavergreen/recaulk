'use strict';
// One way for an app to end, or one thing that only a fresh app can be asked. Says what happens as it happens.
const { app, BrowserWindow, dialog, ipcMain, protocol } = require('electron');
const fs = require('fs');
const path = require('path');
const { Worker } = require('worker_threads');

const args = Object.fromEntries(process.argv.map((a) => /^(how|data|site|other)=(.*)$/s.exec(a)).filter(Boolean).map((m) => m.slice(1)));
// A pipe is written at once, so nothing said is lost with the process.
const say = (what) => { fs.writeSync(1, `said ${JSON.stringify(what)}\n`); };
const wait = (ms) => new Promise((resolve) => { setTimeout(resolve, ms); });
const window = (webPreferences = {}) => new BrowserWindow({ show: false, webPreferences });

app.setPath('userData', args.data);
app.on('before-quit', () => say('before-quit'));
app.on('will-quit', () => say('will-quit'));
app.on('quit', (_event, status) => say(`quit ${status}`));
let before = 0;
process.on('beforeExit', (status) => { before += 1; if (before <= 3) say(`beforeExit ${status}`); });
process.on('exit', (status) => say(`exit ${status}`));

const goesOn = async (ms = 700) => { setTimeout(() => say('a timer ran'), 100); await wait(ms); say('still here'); app.exit(9); };
const watched = async () => {
  const win = window();
  win.on('close', () => say('close'));
  win.on('closed', () => say('closed'));
  await win.loadURL('about:blank');
  return win;
};
const page = async () => {
  ipcMain.on('sync', (event) => { say('the app is asked'); event.returnValue = 'an answer'; });
  const win = window({ preload: path.join(__dirname, 'preload.js') });
  await win.loadURL(`${args.site}/quick`);
  win.webContents.send('go');
};
const reads = async (webPreferences) => {
  const win = window(webPreferences);
  await win.loadURL(`${args.site}/page.html`);
  return win.webContents.executeJavaScript(`checks.read(${JSON.stringify(`${args.other}/secret`)})`);
};

const WAYS = {
  'app.quit': () => app.quit(),
  'app.quit, with an exitCode': () => { process.exitCode = 3; app.quit(); },
  'app.quit, with a window': async () => { await watched(); app.quit(); },
  'app.exit': () => { app.exit(4); say('after app.exit'); },
  'process.exit': () => { process.exit(5); say('after process.exit'); },
  'process.exit, with a window': async () => { await watched(); process.exit(5); say('after process.exit'); },
  'process.exit, with an exitCode': () => { process.exitCode = 3; process.exit(); say('after process.exit'); },
  'process.exit in before-quit': () => { app.on('before-quit', () => { process.exit(6); say('after process.exit'); }); app.quit(); },
  'process.exit in a window\'s close': async () => {
    const win = await watched();
    win.on('close', () => { process.exit(7); say('after process.exit'); });
    win.close();
    await goesOn();
  },
  'app.quit, and a window refuses': async () => {
    (await watched()).on('close', (event) => { say('refused'); event.preventDefault(); });
    app.quit();
    await goesOn();
  },
  'the last window closes': async () => { (await watched()).close(); await goesOn(1500); },
  'the last window closes, and somebody listens': async () => {
    app.on('window-all-closed', () => say('window-all-closed'));
    (await watched()).close();
    await goesOn();
  },
  'nothing left to do': () => {},
  'an unhandled rejection': () => { Promise.reject(new Error('nobody handles this')); return goesOn(); },
  'an exception': () => { setTimeout(() => { throw new Error('nobody catches this'); }, 50); return goesOn(1000); },

  waits: async () => { say('now'); await wait(1500); say('nothing ended it'); app.exit(9); },
  'waits, with a listener': async () => {
    for (const name of ['SIGTERM', 'SIGINT', 'SIGHUP']) process.on(name, () => say(`heard ${name}`));
    say('now');
    await wait(900);
    app.exit(9);
  },
  'waits, and will not quit': async () => {
    app.on('before-quit', (event) => event.preventDefault());
    say('now');
    await wait(2000);
    say('nothing ended it');
    app.exit(9);
  },

  'a box that waits': async () => {
    await page();
    setTimeout(() => say('a timer ran'), 100);
    say('the box');
    dialog.showMessageBoxSync({ message: 'a question of the fixtures' });
    say('the box is gone');
    app.exit(0);
  },
  // Whoever started it sends a signal once the box has had time to come.
  'a box that waits, for a signal': async () => {
    setTimeout(() => say('a timer ran'), 100);
    await wait(50);
    say('now');
    dialog.showMessageBoxSync({ message: 'a question of the fixtures' });
    say('the box is gone');
    await wait(1000);
    say('still here');
    app.exit(9);
  },
  'a box that does not wait': async () => {
    await page();
    setTimeout(() => say('a timer ran'), 100);
    const stop = new AbortController();
    setTimeout(() => stop.abort(), 1200);
    say('the box');
    const box = dialog.showMessageBox({ message: 'a question of the fixtures', signal: stop.signal });
    say('the call returned');
    await box;
    say('the box is gone');
    app.exit(0);
  },

  'no switch': async () => { say(await reads()); app.exit(0); },
  'the switch disable-web-security': 'no switch',
  'the argument --disable-web-security': 'no switch',
  'app.enableSandbox': async () => {
    ipcMain.on('ran', (_event, got) => say({ sandboxed: got.sandboxed, fs: got.fs }));
    await reads({ sandbox: false, preload: path.join(__dirname, '..', 'report.js') });
    app.exit(0);
  },
  'no app.enableSandbox': 'app.enableSandbox',

  'privileged schemes, in one call': async () => {
    for (const name of ['one', 'two']) {
      protocol.handle(name, () => new Response('<!doctype html><body>here</body>', { headers: { 'Content-Type': 'text/html' } }));
      const win = window();
      const got = await win.loadURL(`${name}://host/`).then(() => win.webContents.executeJavaScript(
        `({ origin: location.origin, secure: isSecureContext, stores: (() => { try { return typeof localStorage; } catch (e) { return e.name; } })() })`), (e) => `rejects ${e.code}`);
      say({ [name]: got });
    }
    app.exit(0);
  },
  'privileged schemes, in two calls': 'privileged schemes, in one call',
  'no privileged schemes': 'privileged schemes, in one call',

  'node options': () => {
    say({ execArgv: process.execArgv, header: require('http').maxHeaderSize, options: String(process.env.NODE_OPTIONS), packaged: app.isPackaged });
    app.exit(0);
  },
  'a worker thread': async () => {
    const worker = new Worker(fs.readFileSync(path.join(__dirname, '..', 'node-sees.js'), 'utf8'), { eval: true });
    worker.on('message', (got) => { say(got); app.exit(0); });
    worker.on('error', (e) => { say(`error ${e.message}`); app.exit(0); });
    await wait(2500);
    app.exit(9);
  },
};

const { how } = args;
if (how === 'the switch disable-web-security') app.commandLine.appendSwitch('disable-web-security');
if (how === 'the argument --disable-web-security') app.commandLine.appendArgument('--disable-web-security');
if (how.includes('disable-web-security')) say({ hasSwitch: app.commandLine.hasSwitch('disable-web-security') });
if (how === 'app.enableSandbox') app.enableSandbox();
const scheme = (name) => ({ scheme: name, privileges: { standard: true, secure: true } });
if (how === 'privileged schemes, in one call') protocol.registerSchemesAsPrivileged([scheme('one'), scheme('two')]);
if (how === 'privileged schemes, in two calls') {
  for (const name of ['one', 'two']) {
    try { protocol.registerSchemesAsPrivileged([scheme(name)]); } catch (e) { say(`${name} throws ${e.message}`); }
  }
}
if (how === 'process.exit before ready') { process.exit(5); say('after process.exit'); }
if (how === 'an exception before ready') setImmediate(() => { throw new Error('nobody catches this'); });
app.whenReady().then(() => {
  say('ready');
  const way = typeof WAYS[how] === 'string' ? WAYS[WAYS[how]] : WAYS[how] || (() => goesOn());
  return way();
}).catch((e) => { say(`failed: ${e.message}`); app.exit(8); });
