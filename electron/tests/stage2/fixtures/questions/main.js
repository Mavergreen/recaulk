'use strict';
// spec: ../../questions.json -- what is assumed of genuine Electron and what has no other source, asked. Answers are notes:
//       nothing here is right or wrong, but a control that fails makes the answer worth nothing
const { BrowserWindow, ipcMain, session } = require('electron');
const fs = require('fs');
const path = require('path');
const { pathToFileURL } = require('url');
const { run } = require('./run.js');
const { serve } = require('./server.js');
const { ask, until, wait } = require('./windows.js');

const VALUES = fs.readFileSync(path.join(__dirname, 'values.js'), 'utf8');
const { make, see } = new Function('document', 'Buffer', VALUES)(undefined, Buffer);

const PREFERENCES = {
  allowRunningInsecureContent: false, contextIsolation: true, nodeIntegration: false, nodeIntegrationInSubFrames: false,
  nodeIntegrationInWorker: false, sandbox: true, webSecurity: true, webviewTag: false,
};

function window(preload, before) {
  const webPreferences = preload ? { ...PREFERENCES, preload: path.join(__dirname, 'preloads', preload) } : PREFERENCES;
  const win = new BrowserWindow({ show: false, width: 800, height: 600, webPreferences });
  if (before) before(win);
  return win;
}

// The one answer of a preload that asks by itself.
async function answered(url, preload) {
  let answer = null;
  ipcMain.on('answer', (_event, value) => { answer = value; });
  const win = window(preload);
  await win.loadURL(url);
  await until('the preload\'s answer', () => answer, 15000);
  return { answer, win };
}

function values() {
  ipcMain.on('values', (event) => { event.returnValue = VALUES; });
  ipcMain.handle('see', (_event, value) => see(value));
  ipcMain.handle('names', () => Object.keys(make));
  ipcMain.handle('give', (_event, name) => make[name]());
  ipcMain.on('give-sync', (event, name) => {
    try {
      event.returnValue = make[name]();
    } catch (e) {
      event.returnValue = `the app got ${e.name}: ${e.message}`;
    }
  });
}

function record(r, answer) {
  for (const [name, value] of Object.entries(answer)) r.note(name, value);
}

const simply = (preload, file = 'page.html') => async (r) => {
  const site = await serve();
  const { answer } = await answered(`${site.origin}/${file}`, preload);
  record(r, answer);
};

run({
  surface: simply('surface.js'),
  quiet: simply('quiet.js'),
  style: simply('style.js'),

  async process(r) {
    const site = await serve();
    const { answer } = await answered(`${site.origin}/frames.html`, 'process.js');
    record(r, answer);
    r.note('in the app', { pid: process.pid, execPath: process.execPath, argv: process.argv,
      getSystemVersion: process.getSystemVersion() });
  },

  async clone(r) {
    values();
    const site = await serve();
    const { answer } = await answered(`${site.origin}/page.html`, 'clone.js');
    record(r, answer);
    r.control('a plain value crossed', answer['from the preload to the app'].bigint.arrived, '12345678901234567890n');
  },

  async answers(r) {
    values();
    const give = (how) => {
      if (how === 'throws an error') throw Object.assign(new TypeError('the text'), { code: 7 });
      if (how === 'throws text') throw 'only text';
      if (how === 'throws an object') throw { a: 1 };
      return how === 'null' ? null : undefined;
    };
    ipcMain.handle('answer-with', (_event, how) => give(how));
    ipcMain.on('sync-with', (event, how) => { event.returnValue = give(how); });
    const site = await serve();
    const { answer } = await answered(`${site.origin}/page.html`, 'answers.js');
    record(r, answer);
  },

  async bridge(r) {
    values();
    let start = null;
    ipcMain.on('at start', (_event, value) => { start = value; });
    const site = await serve();
    const win = window('bridge.js');
    await win.loadURL(`${site.origin}/page.html`);
    await until('the preload', () => start);
    record(r, start);
    r.control('the bridge answers', await ask(win, 'api.same(1, 1)'), true);
    await ask(win, `void (window.v = new Function('document', 'Buffer', ${JSON.stringify(VALUES)})(document, undefined))`);
    const each = (names, expression) => ask(win, `(() => {
      const all = {};
      for (const name of ${names}) { try { all[name] = v.see(${expression}); } catch (e) { all[name] = v.failed(e); } }
      return all;
    })()`);
    r.note('from the preload to the page', await each('api.names()', 'api.give(name)'));
    r.note('from the page to the preload, as the preload saw it', await each('Object.keys(v.make)', 'api.see(v.make[name]())'));
    r.note('others', await ask(win, `(async () => {
      const caught = (f) => { try { return f(); } catch (e) { return v.see(e); } };
      const o = {};
      return {
        'one object given twice is one there': api.same(o, o),
        'one function got twice is one here': api.f() === api.f(),
        'an exposed function that throws': caught(() => api.throws()),
        'an exposed function that rejects': await api.rejects().catch((e) => v.see(e)),
        'the exposed object is frozen': Object.isFrozen(api),
        'it is described as': JSON.stringify(Object.getOwnPropertyDescriptor(window, 'api'), ['writable', 'configurable', 'enumerable']),
        'setting it': (() => { try { window.api = 1; } catch (e) { return e.name; } return typeof window.api; })(),
        'an exposed function itself': typeof bare === 'function' ? bare() : 'not there',
        'an exposed symbol': typeof withSymbol === 'undefined' ? 'not there' : v.see(withSymbol),
      };
    })()`));
  },

  async preloads(r) {
    const order = [];
    const errors = [];
    const lines = [];
    ipcMain.on('order', (_event, text) => { order.push(text); });
    const filePath = path.join(__dirname, 'preloads', 'first.js');
    const ses = session.defaultSession;
    if (ses.registerPreloadScript) ses.registerPreloadScript({ type: 'frame', filePath });
    else ses.setPreloads([filePath]);
    const site = await serve();
    const win = window('order.js', ({ webContents }) => {
      webContents.on('preload-error', (_event, file, e) => { errors.push([path.basename(file), e.name, e.message]); });
      webContents.on('console-message', (event, _level, message) => { lines.push(message === undefined ? event.message : message); });
      webContents.on('dom-ready', () => { order.push('dom-ready, in the app'); });
    });
    await win.loadURL(`${site.origin}/page.html`);
    await wait(700);
    r.note('order', order);
    r.note('preload-error', errors);
    r.note('console', lines);
    r.note('errors the page heard', await ask(win, 'checks.errors'));
    r.control('the window\'s preload ran', order.some((o) => o.startsWith('the window\'s preload')), true);
  },

  async policy(r) {
    const site = await serve();
    const policy = encodeURIComponent('default-src \'none\'; script-src \'self\'; style-src \'self\'; connect-src \'self\'');
    const { answer, win } = await answered(`${site.origin}/page.html?csp=${policy}`, 'policy.js');
    record(r, answer);
    r.note('webContents.executeJavaScript', await ask(win, '1 + 1').catch((e) => `rejects ${e.message}`));
    r.note('webContents.insertCSS', await win.webContents.insertCSS('body { margin-top: 9px }').then(() =>
      ask(win, 'getComputedStyle(document.body).marginTop'), (e) => `rejects ${e.message}`));
    const types = await serve();
    const trusted = encodeURIComponent('require-trusted-types-for \'script\'');
    ipcMain.removeAllListeners('answer');
    r.note('where the page requires trusted types', (await answered(`${types.origin}/page.html?csp=${trusted}`, 'policy.js')).answer);
    r.control('the policy stops the page', await ask(win, 'checks.evaluates()'), 'EvalError');
  },

  async files(r, { scratch }) {
    const file = path.join(scratch, 'picked \u00e9.txt');
    fs.writeFileSync(file, 'picked');
    fs.utimesSync(file, 1700000000.5, 1700000000.5);
    const site = await serve();
    const win = window('file.js');
    await win.loadURL(`${site.origin}/page.html`);
    await ask(win, 'void document.body.appendChild(Object.assign(document.createElement("input"), { type: "file" }))');
    const { debugger: tools } = win.webContents;
    tools.attach('1.3');
    const { root } = await tools.sendCommand('DOM.getDocument');
    const { nodeId } = await tools.sendCommand('DOM.querySelector', { nodeId: root.nodeId, selector: 'input' });
    await tools.sendCommand('DOM.setFileInputFiles', { nodeId, files: [file] });
    tools.detach();
    r.control('the page has the file', await ask(win, 'document.querySelector("input").files.length'), 1);
    r.note('the file', { path: file, modified: fs.statSync(file).mtimeMs });
    const tries = {
      'as the preload reads it from the input': 'api.picked()',
      'as the page sees it': '(({ name, size, lastModified, path }) => ({ name, size, lastModified, path }))(document.querySelector("input").files[0])',
      'handed over the bridge': 'api.see(document.querySelector("input").files[0])',
      'its text, asked for over the bridge': 'api.text(document.querySelector("input").files[0])',
      'a file the page made': 'api.see(new File(["x"], "made.txt", { lastModified: 5 }))',
      'a blob': 'api.see(new Blob(["x"]))',
      'no file at all': 'api.see({ name: "x" })',
    };
    const tryAll = async () => {
      const all = {};
      for (const [name, code] of Object.entries(tries)) {
        all[name] = await ask(win, `(async () => { try { return await ${code}; } catch (e) { return e.name + ': ' + e.message; } })()`);
      }
      return all;
    };
    record(r, await tryAll());
    fs.writeFileSync(file, 'changed since');
    r.note('after the file changed', await tryAll());
  },

  // One document for each way to leave it, and what it could still send and be told.
  async closing(r) {
    const site = await serve();
    const other = await serve();
    let way = null;
    const reached = [];
    const answers = [];
    ipcMain.on('way', (event) => { event.returnValue = way; });
    ipcMain.on('closing', (event, m) => { reached.push([m.way, m.name]); event.returnValue = `answer to ${m.name}`; });
    ipcMain.on('closed', (_event, m) => { answers.push([m.way, m.name, m.got]); });
    const ways = {
      'to a page of the same site': (win) => win.loadURL(`${site.origin}/page.html?next`),
      'to another site': (win) => win.loadURL(`${other.origin}/page.html`),
      'the page goes itself': (win) => ask(win, 'void setTimeout(() => { location.href = "/page.html?itself"; }, 0)'),
      reload: (win) => win.webContents.reload(),
      close: (win) => win.close(),
      destroy: (win) => win.destroy(),
    };
    for (const [name, leave] of Object.entries(ways)) {
      way = name;
      const win = window('closing.js');
      await win.loadURL(`${site.origin}/page.html`);
      await leave(win);
      await wait(1000);
      const of = (list) => list.filter((m) => m[0] === name).map((m) => m.slice(1));
      r.note(name, { 'the app heard, by sendSync': of(reached), 'the page was answered, and could still send': of(answers) });
      if (!win.isDestroyed()) win.destroy();
      await wait(100);
    }
    r.control('leaving was heard at all', reached.length > 0, true);
  },

  async 'fetch-file'(r, { scratch }) {
    const here = path.join(scratch, 'pages');
    fs.mkdirSync(path.join(here, 'below'), { recursive: true });
    for (const name of ['page.js', 'here.html']) fs.copyFileSync(path.join(__dirname, 'pages', name), path.join(here, name));
    const texts = { 'data.txt': 'text', 'data.json': '{"a":1}', 'data.unknownkind': 'unknown', 'a b\u00e9.txt': 'named',
      'script.js': 'window.insecureRan = true;', 'below/data.txt': 'below' };
    for (const [name, text] of Object.entries(texts)) fs.writeFileSync(path.join(here, name), text);
    fs.writeFileSync(path.join(scratch, 'above.txt'), 'above');
    const url = (name) => pathToFileURL(path.join(here, name)).href;
    const site = await serve();
    const tries = {
      'a text file': [url('data.txt')],
      'json': [url('data.json')],
      'a type with no name': [url('data.unknownkind')],
      'a name with a space and an accent': [url('a b\u00e9.txt')],
      'below the page': [url('below/data.txt')],
      'above the page': [url('../above.txt')],
      'with a query': [`${url('data.txt')}?a=1#b`],
      'missing': [url('missing.txt')],
      'a directory': [url('below/')],
      'by HEAD': [url('data.txt'), { method: 'HEAD' }],
      'by POST': [url('data.txt'), { method: 'POST', body: 'x' }],
      'a range': [url('data.txt'), { headers: { Range: 'bytes=1-2' } }],
      'no-cors': [url('data.txt'), { mode: 'no-cors' }],
      'same-origin': [url('data.txt'), { mode: 'same-origin' }],
    };
    for (const [from, start] of [['a file: page', url('here.html')], ['an http: page', `${site.origin}/page.html`]]) {
      const win = window(null);
      await win.loadURL(start);
      const all = { origin: await ask(win, 'origin'), secure: await ask(win, 'isSecureContext') };
      for (const [name, args] of Object.entries(tries)) all[name] = await ask(win, `checks.fetched(...${JSON.stringify(args)})`);
      const data = JSON.stringify(url('data.txt'));
      all.XMLHttpRequest = await ask(win, `checks.xhr(${data})`);
      all['a frame\'s document'] = await ask(win, `checks.frameText(${data})`);
      all['a script'] = await ask(win, `checks.load('script', ${JSON.stringify(url('script.js'))}).then((how) => [how, typeof insecureRan])`);
      r.note(`from ${from}`, all);
      r.control(`${from} reaches a server that allows it`, await ask(win, `checks.read(${JSON.stringify(`${site.origin}/open`)})`), 'open');
      win.destroy();
    }
  },
});
