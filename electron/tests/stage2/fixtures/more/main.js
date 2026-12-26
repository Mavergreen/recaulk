'use strict';
// spec: ../../questions.json -- the questions that the first run with genuine Electron left. They are an app of their own, so
//       that no file changes that the answers already recorded are the answers of
const { BrowserWindow, ipcMain, session } = require('electron');
const fs = require('fs');
const path = require('path');
const { run } = require('./run.js');
const { ownAddress, serve } = require('./server.js');
const { ask, child, until, wait } = require('./windows.js');
const { slow } = require('./slow.js');
const { each, ended, program } = require('./other-program.js');
const { describe } = require('./describe.js');

const { windows, popups, preloads } = JSON.parse(fs.readFileSync(path.join(__dirname, 'windows.json'), 'utf8'));
const PRELOAD = path.join(__dirname, 'report.js');
const make = (options = {}) => new BrowserWindow({ show: false, width: 800, height: 600, ...options });
const preferences = ({ given = {}, unset = [] }) => ({
  ...given, ...(given.preload === 'PRELOAD' ? { preload: PRELOAD } : {}), ...Object.fromEntries(unset.map((name) => [name, undefined])) });
// A session in them is no JSON.
const simply = (got) => Object.fromEntries(Object.entries(got).map(([k, v]) => [k, v && typeof v === 'object' && !Array.isArray(v) ? 'an object' : v]));
const last = (contents) => {
  if (!contents.getLastWebPreferences) return 'no such method';
  const got = contents.getLastWebPreferences();
  return got ? simply(got) : String(got);
};
const sessionOf = (contents, others = {}) => (contents.session === session.defaultSession ? 'default'
  : Object.keys(others).find((name) => contents.session === others[name]) || 'another');
const outcome = (promise, ms) => Promise.race([
  promise.then(() => 'resolves', (e) => ({ rejects: String(e.code), number: String(e.errno), message: e.message })),
  wait(ms).then(() => 'still pending')]);
const record = (r, answers) => { for (const [name, value] of Object.entries(answers)) r.note(name, value); };

const EVENTS = ['did-start-loading', 'did-start-navigation', 'did-navigate', 'did-navigate-in-page', 'did-fail-provisional-load',
  'did-fail-load', 'did-finish-load', 'did-stop-loading', 'destroyed'];

// In a page that has checks.
const FACTS = `(() => {
  const size = (tag) => { const e = document.body.appendChild(document.createElement(tag)); const got = getComputedStyle(e).fontSize; e.remove(); return got; };
  return { node: ['require', 'process', 'Buffer', 'module'].filter((n) => typeof window[n] !== 'undefined'), WebView: 'WebView' in window,
    text: size('div'), mono: size('pre'), leaked: 'leaked' in window, webSQL: 'openDatabase' in window };
})()`;

run({
  // Each case has a window of its own, and some of them load at once.
  async loads(r) {
    const site = await slow();
    const [far, near, unfinished] = ['slow', 'quick', 'unfinished'].map((name) => `${site.origin}/${name}`);
    const file = path.join(__dirname, 'pages', 'here.html');
    // [whether a page is there first, what is loaded, for how long, what comes in its way]
    const cases = {
      'nothing in its way': [false, far, 200, null],
      'loadURL, in the same turn': [false, far, 0, (win) => win.loadURL(near)],
      'loadURL': [false, far, 200, (win) => win.loadURL(near)],
      'loadURL, over a page': [true, far, 200, (win) => win.loadURL(near)],
      'loadURL of the same address': [false, far, 200, (win) => win.loadURL(far)],
      'loadURL, once its document is there': [false, unfinished, 100, (win) => win.loadURL(near)],
      'loadFile': [false, far, 200, (win) => win.loadFile(file)],
      'reload, over a page': [true, far, 200, (win) => win.webContents.reload()],
      'reload, over no page': [false, far, 200, (win) => win.webContents.reload()],
      'stop': [false, far, 200, (win) => win.webContents.stop()],
      'stop, once its document is there': [false, unfinished, 100, (win) => win.webContents.stop()],
      'a fragment of the page that is there': [true, far, 200, (win) => win.loadURL(`${near}#part`)],
      'the page goes itself': [true, far, 200, (win) => ask(win, `void (location.href = '/quick?itself')`)],
      'the page goes to a fragment': [true, far, 200, (win) => ask(win, `void (location.hash = 'itself')`)],
      'close': [false, far, 200, (win) => win.close()],
      'close, over a page': [true, far, 200, (win) => win.close()],
      'destroy': [false, far, 200, (win) => win.destroy()],
      'only a fragment': [true, `${near}#part`, 300, null],
      'an address that is none': [false, 'no address', 0, null],
      'no answer from the server': [false, 'http://127.0.0.1:1/', 0, null],
      'a page that is missing': [false, `${site.origin}/missing`, 0, null],
    };
    const got = await each(Object.keys(cases), async (name) => {
      const [first, address, ms, inTheWay] = cases[name];
      const win = make();
      const { webContents } = win;
      if (first) await win.loadURL(near);
      const events = [];
      for (const event of EVENTS) {
        webContents.on(event, (_event, ...values) => { events.push([event, ...values.filter((v) => ['number', 'string'].includes(typeof v)).slice(0, 3)]); });
      }
      const start = (f) => { try { return outcome(Promise.resolve(f()), 3500); } catch (e) { return Promise.resolve(`throws ${e.message}`); } };
      const its = start(() => win.loadURL(address));
      if (address === unfinished) await until('its document', () => events.some(([event]) => event === 'did-navigate'));
      if (ms) await wait(ms);
      const other = inTheWay ? start(() => inTheWay(win)) : null;
      const answer = { its: await its, ...(other ? { other: await other } : {}) };
      await wait(100);
      const told = JSON.stringify({ ...answer, events: events.slice(0, 24) });
      if (!win.isDestroyed()) win.destroy();
      return JSON.parse(told.split(site.origin).join('SITE'));
    }, 7);
    record(r, got);
    r.control('a load with nothing in its way', got['nothing in its way'].its, 'resolves');
  },

  async endings(r, { scratch }) {
    const names = ['app.quit', 'app.quit, with an exitCode', 'app.quit, with a window', 'app.exit', 'process.exit', 'process.exit, with a window',
      'process.exit, with an exitCode', 'process.exit in before-quit', 'process.exit before ready', 'the last window closes',
      'the last window closes, and somebody listens', 'nothing left to do', 'an unhandled rejection', 'an exception', 'an exception before ready'];
    const got = await each(names, (how) => ended(how, scratch, { ms: 5000 }));
    record(r, got);
    r.control('an app that quits starts first', got['app.quit'].said[0], 'ready');
  },

  async signals(r, { scratch }) {
    const send = (...names) => ({ now: async (one) => { for (const name of names) { one.kill(name); await wait(600); } } });
    const cases = {
      SIGTERM: ['waits', send('SIGTERM')], SIGINT: ['waits', send('SIGINT')], SIGHUP: ['waits', send('SIGHUP')], SIGUSR1: ['waits', send('SIGUSR1')],
      'SIGTERM, and somebody listens': ['waits, with a listener', send('SIGTERM')],
      'SIGINT, and somebody listens': ['waits, with a listener', send('SIGINT')],
      'SIGTERM twice, and it will not quit': ['waits, and will not quit', send('SIGTERM', 'SIGTERM')],
      'no signal': ['waits', {}],
    };
    const got = await each(Object.keys(cases), (name) => ended(cases[name][0], scratch, { ms: 5000, ...cases[name][1] }));
    for (const one of Object.values(got)) one.errors = (one.errors || []).map((line) => line.replace(/(ws:\/\/127\.0\.0\.1:\d+\/).*/, '$1ID'));
    record(r, got);
    r.control('without a signal it goes on', got['no signal'].ended, 9);
  },

  // The first box is never answered: its app is killed, and what its page could say until then is the answer.
  async boxes(r, { scratch }) {
    record(r, await each(['a box that waits', 'a box that does not wait'], async (how) => {
      const site = await slow();
      const got = await ended(how, scratch, { ms: 5000, words: [`site=${site.origin}`] });
      return { ...got, 'the page said': site.said };
    }, 1));
  },

  // spec: ../../table_answers.py -- held against the content's defaults table once a run has answered
  async defaults(r) {
    const [site, other] = [await serve(), await serve()];
    const partitions = { memory: session.fromPartition('memory') };
    const ran = {};
    ipcMain.on('ran', (event, one) => { (ran[event.sender.id] = ran[event.sender.id] || []).push(one); });
    const names = { [`${site.origin}/frames.html`]: 'the page', [`${site.origin}/page.html`]: 'a frame', 'about:srcdoc': 'a srcdoc frame' };
    for (const one of windows) {
      const win = make('given' in one ? { webPreferences: preferences(one) } : {});
      const reports = ran[win.webContents.id] = [];
      await win.loadURL(`${site.origin}/frames.html`);
      const page = await ask(win, FACTS);
      const foreign = await ask(win, `checks.read(${JSON.stringify(`${other.origin}/secret`)})`);
      const own = reports.find((x) => x.main);
      const where = reports.map((x) => names[x.at] || x.at).sort();
      const before = reports.length;
      await ask(win, `void document.body.appendChild(document.createElement('iframe'))`);
      await wait(150);
      r.note(one.name, { page, foreign, session: sessionOf(win.webContents, partitions), last: last(win.webContents),
        preload: own ? { sandboxed: own.sandboxed, isolated: own.isolated, zoom: own.zoom, fs: own.fs, webFrame: own.webFrame } : null,
        'the preload ran in': where, 'a frame with no address got a preload': reports.length > before });
      win.destroy();
    }
    const plain = make();
    await plain.loadURL(`${(await slow()).origin}/quick`);
    r.note('the encoding of a page that names none', await ask(plain, 'document.characterSet'));
    plain.destroy();
  },

  // The runner makes a certificate for a name that ends so.
  async 'defaults-insecure-content'(r, { scratch }) {
    const secure = await serve({ secure: { key: fs.readFileSync(path.join(scratch, 'key.pem')), cert: fs.readFileSync(path.join(scratch, 'cert.pem')) } });
    const insecure = await serve({ host: ownAddress() });
    session.defaultSession.setCertificateVerifyProc((_request, answer) => answer(0));
    for (const [name, options] of Object.entries({ 'no webPreferences at all': {}, 'no webSecurity': { webPreferences: { webSecurity: false } } })) {
      const win = make(options);
      await win.loadURL(`${secure.origin}/page.html`);
      r.control(`${name}: the page is secure`, await ask(win, 'location.protocol'), 'https:');
      r.note(name, await ask(win, `checks.load('script', ${JSON.stringify(`${insecure.origin}/insecure.js`)}).then((how) => [how, typeof insecureRan])`));
      win.destroy();
    }
  },

  async popups(r) {
    const site = await serve();
    const partitions = { memory: session.fromPartition('memory'), other: session.fromPartition('other') };
    for (const one of popups) {
      const win = make({ webPreferences: { ...one.opener } });
      await win.loadURL(`${site.origin}/page.html`);
      let made = null;
      let asked = null;
      win.webContents.on('did-create-window', (w) => { made = w; });
      win.webContents.setWindowOpenHandler(({ disposition, features }) => {
        asked = { disposition, features };
        return { action: 'allow', overrideBrowserWindowOptions: { show: false, ...(one.handler ? { webPreferences: { ...one.handler } } : {}) } };
      });
      const features = ['popup', ...Object.entries(one.features).map(([k, v]) => `${k}=${v ? 'yes' : 'no'}`)].join();
      const address = JSON.stringify(`${site.origin}/page.html?child`);
      const got = await ask(win, one.how === 'link_open'
        ? `(() => { const a = document.createElement('a'); a.href = ${address}; document.body.appendChild(a);
            a.dispatchEvent(new MouseEvent('click', { metaKey: true, bubbles: true, cancelable: true, view: window })); return 'clicked'; })()`
        : `(() => { try { return window.open(${address}, '_blank', ${JSON.stringify(features)}) ? 'opened' : 'null'; } catch (e) { return 'throws ' + e.message; } })()`);
      await until('the popup', () => made, 2000).catch(() => {});
      const answer = { got, asked, window: !!made };
      if (made) {
        await until('its page', () => made.webContents.getURL().endsWith('?child') && !made.webContents.isLoading());
        Object.assign(answer, { page: await ask(made, FACTS), session: sessionOf(made.webContents, partitions), last: last(made.webContents) });
        made.destroy();
      }
      r.note(one.name, answer);
      win.destroy();
    }
    // As the fixture popup-asks-webviewtag has it, whose popup shows only that it opened.
    const preload = PRELOAD;
    const win = make({ webPreferences: { preload, webviewTag: true } });
    await win.loadURL(`${site.origin}/page.html`);
    const has = (w) => (w ? ask(w, `'WebView' in window`) : 'no window');
    const without = await child(win, `${site.origin}/page.html?plain`, { preload, webviewTag: false });
    const asks = await child(win, `${site.origin}/page.html?asks`, { preload, webviewTag: true });
    r.control('the opener has it', await has(win), true);
    r.note('popup-asks-webviewtag', { 'does not ask': await has(without.win), asks: await has(asks.win) });
  },

  // What each <webview> is by the time of the hook, which cancels all but the last.
  async guests(r) {
    const site = await serve();
    const win = make({ webPreferences: { webviewTag: true } });
    let heard = null;
    let keep = false;
    let guest = null;
    win.webContents.on('will-attach-webview', (event, given) => {
      heard = simply(given);
      if (!keep) event.preventDefault();
    });
    win.webContents.on('did-attach-webview', (_event, contents) => { guest = contents; });
    await win.loadURL(`${site.origin}/page.html`);
    const attach = async (attributes) => {
      heard = null;
      await ask(win, `(() => { const e = document.createElement('webview');
        for (const [k, v] of Object.entries(${JSON.stringify({ src: `${site.origin}/page.html?guest`, ...attributes })})) e.setAttribute(k, v);
        document.body.appendChild(e); })()`);
      await until('the hook', () => heard, 1500).catch(() => {});
      return heard || 'no hook';
    };
    for (const [name, preload] of Object.entries(preloads)) {
      const got = await attach({ preload });
      r.note(`a preload: ${name}`, got === 'no hook' ? got : { preload: String(got.preload) });
    }
    r.note('every flag, bare', await attach({ nodeintegration: '', nodeintegrationinsubframes: '', disablewebsecurity: '', plugins: '', partition: 'memory' }));
    r.note('webpreferences', await attach({ webpreferences: 'contextIsolation=no, sandbox=0, webSecurity=false, nodeIntegration, javascript=yes' }));
    keep = true;
    r.note('no attribute', await attach({}));
    await until('the guest', () => guest && guest.getURL().endsWith('?guest') && !guest.isLoading()).catch(() => {});
    r.note('the guest', guest ? { session: sessionOf(guest), last: last(guest), page: await guest.executeJavaScript(FACTS) } : 'none');
  },

  async switches(r, { scratch }) {
    const [site, other] = [await serve(), await serve()];
    const got = await each(['no switch', 'the switch disable-web-security', 'the argument --disable-web-security', 'app.enableSandbox', 'no app.enableSandbox'],
      (how) => ended(how, scratch, { ms: 6000, words: [`site=${site.origin}`, `other=${other.origin}`] }));
    record(r, got);
    r.control('with no switch another site is closed', got['no switch'].said[1], 'refused: TypeError');
  },

  // Not a packaged app, whose rules for NODE_OPTIONS are stricter.
  async nodes(r, { scratch }) {
    const sees = path.join(__dirname, 'node-sees.js');
    r.note('run as Node', await program([sees], { env: { ELECTRON_RUN_AS_NODE: '1' } }));
    r.note('a worker thread', await ended('a worker thread', scratch));
    r.note('NODE_OPTIONS', await ended('node options', scratch, { env: { NODE_OPTIONS: '--max-http-header-size=12345 --no-warnings' } }));
    const site = await serve();
    const win = make({ webPreferences: { nodeIntegrationInWorker: true } });
    await win.loadURL(`${site.origin}/page.html`);
    r.note('a web worker with Node', await ask(win, `new Promise((resolve) => {
      if (typeof Worker === 'undefined') return resolve('no Worker');
      const text = "const has = {}; for (const n of ['require', 'process', 'Buffer']) has[n] = typeof self[n];"
        + "try { has.electron = Object.getOwnPropertyNames(require('electron')).sort(); } catch (e) { has.electron = 'throws ' + e.message; }"
        + "try { has.members = Object.getOwnPropertyNames(process).sort(); has.type = process.type; } catch (e) {} postMessage(has);";
      const worker = new Worker(URL.createObjectURL(new Blob([text])));
      worker.onmessage = (e) => resolve(e.data);
      worker.onerror = (e) => resolve('error ' + e.message);
      setTimeout(() => resolve('silent'), 4000);
    })`));
  },

  async stores(r) {
    const of = (name) => session.fromPartition(name);
    const same = (a, b) => of(a) === of(b);
    r.note('persist: with no name is the default session', of('persist:') === session.defaultSession);
    r.note('an empty name is the default session', of('') === session.defaultSession);
    r.note('two that differ in case are one', same('persist:Name', 'persist:name'));
    r.note('two that differ in Unicode form are one', same('persist:\u00e9', 'persist:e\u0301'));
    r.note('with persist: and without are one', same('persist:name', 'name'));
    r.note('where each is kept', Object.fromEntries(['', 'name', 'persist:', 'persist:Name', 'persist:name', 'persist:\u00e9', 'persist:e\u0301',
      'persist:a/b c'].map((name) => [name, String(of(name).storagePath)])));
    // Whether two sessions are one store on a disk that takes both names for one.
    const kept = async (name) => (await of(name).cookies.get({ name: 'kept' })).length;
    await of('persist:Name').cookies.set({ url: 'http://127.0.0.1/', name: 'kept', value: 'upper', expirationDate: 4e9 });
    r.note('a cookie of the one is there for the other', await kept('persist:name'));
    r.control('the one has it', await kept('persist:Name'), 1);
  },

  // The other questions' page has neither a Buffer nor a SharedArrayBuffer to send.
  async bytes(r) {
    const heard = [];
    const about = (v) => `${Object.prototype.toString.call(v).slice(8, -1)}${v && typeof v === 'object' && 'byteLength' in v ? `(${v.byteLength})` : ''}`;
    ipcMain.on('bytes', (event, v) => { heard.push(about(v)); event.returnValue = v; });
    ipcMain.handle('bytes', (_event, v) => { heard.push(about(v)); return v; });
    const site = await slow();
    const win = make({ webPreferences: { preload: path.join(__dirname, 'bytes.js') } });
    await win.loadURL(`${site.origin}/isolated`);
    r.note('the page', await ask(win, `({ SharedArrayBuffer: typeof SharedArrayBuffer, isolated: String(window.crossOriginIsolated) })`));
    r.note('the preload', await ask(win, 'bytes.world()'));
    for (const [name, made] of Object.entries({ 'a shared buffer': 'new SharedArrayBuffer(2)', 'a view of a shared buffer': 'new Uint8Array(new SharedArrayBuffer(4), 1, 2)',
      'a buffer': 'new ArrayBuffer(2)' })) {
      heard.length = 0;
      const got = await ask(win, `(async () => {
        const about = (v) => (v && typeof v === 'object' ? Object.prototype.toString.call(v).slice(8, -1) : String(v));
        const attempt = async (f) => { try { return await f(); } catch (e) { return 'throws ' + e.name + ': ' + e.message; } };
        const v = await attempt(() => ${made});
        if (typeof v === 'string') return v;
        return { 'the preload saw': await attempt(() => bytes.about(v)), 'the preload wrote': await attempt(() => bytes.write(v)),
          'the page then has': new Uint8Array(v.buffer || v)[0], 'sendSync': await attempt(async () => about(bytes.send(v))),
          'invoke': await attempt(async () => about(await bytes.invoke(v))) };
      })()`);
      r.note(name, { got, 'the app heard': [...heard] });
    }
    r.note('a shared buffer from the preload', await ask(win, `(() => { try { return Object.prototype.toString.call(bytes.made()); } catch (e) { return 'throws ' + e.message; } })()`));
    win.destroy();
    // A page with Node, in the preload's own world: the only page that has a Buffer.
    const node = make({ webPreferences: { nodeIntegration: true, contextIsolation: false } });
    await node.loadURL(`${site.origin}/quick`);
    heard.length = 0;
    r.note('a Buffer from a page with Node', await ask(node, `(async () => {
      const { ipcRenderer } = require('electron');
      const about = (v) => v.constructor.name + ' ' + v.byteLength;
      return { sendSync: about(ipcRenderer.sendSync('bytes', Buffer.from('ab'))), invoke: about(await ipcRenderer.invoke('bytes', Buffer.from('ab'))) };
    })().catch((e) => 'throws ' + e.message)`));
    r.note('the app heard of a Buffer', heard);
  },

  // What a page's own objects are by invoke. The app gives each back as it came, and has a few of its own kind to give.
  async 'page-objects'(r, { scratch }) {
    let heard = 'nothing';
    ipcMain.handle('object', (_event, value) => { heard = describe(value); return value; });
    const thrown = (f) => { try { f(); } catch (e) { return e; } return 'nothing was thrown'; };
    const own = {
      'an Event': () => new Event('made', { bubbles: true }),
      'an Event with a property added': () => Object.assign(new Event('made'), { added: 'later' }),
      'a DOMException that was made': () => new DOMException('m', 'AbortError'),
      'a DOMException from atob': () => thrown(() => atob('%')),
      'a DOMException from structuredClone': () => thrown(() => structuredClone(() => {})),
    };
    ipcMain.handle('object of the app', (_event, name) => own[name]());
    const preload = path.join(scratch, 'objects.js');
    fs.writeFileSync(preload, `'use strict';\n${describe}\n${fs.readFileSync(path.join(__dirname, 'objects.js'), 'utf8')}`);
    const site = await slow();
    const opened = async (webPreferences) => {
      const win = make({ webPreferences: { preload, ...webPreferences } });
      await win.loadURL(`${site.origin}/quick`);
      await ask(win, `(() => { const e = document.body.appendChild(document.createElement('div')); e.id = 'of-the-page'; e.ofThePage = 'word'; })()`);
      return win;
    };
    const win = await opened({});
    const said = {};
    for (const name of await ask(win, 'objects.names()')) {
      heard = 'nothing';
      const got = JSON.parse(await ask(win, `objects.send(${JSON.stringify(name)})`));
      said[name] = { ...got, 'the app got': heard };
      r.note(`from the preload: ${name}`, said[name]);
    }
    // There the page's own world is the preload's too, and so is its element.
    const one = await opened({ contextIsolation: false });
    heard = 'nothing';
    const got = JSON.parse(await ask(one, `objects.send('an element with a property that the page added')`));
    r.note('from a preload that is not isolated: an element with a property that the page added', { ...got, 'the app got': heard });
    for (const name of Object.keys(own)) {
      const got = JSON.parse(await ask(win, `objects.get(${JSON.stringify(name)})`));
      r.note(`from the app: ${name}`, { it: describe(own[name]()), ...got });
    }
    r.control('an ordinary object arrives with its property', said['an ordinary object']['the app got'].own, { a: 'number 1' });
  },

  // The other questions' http: pages are on 127.0.0.1, which counts as secure.
  async 'ordinary-http'(r) {
    const [far, near] = [await serve({ host: ownAddress() }), await serve()];
    const facts = `(async () => ({ secure: isSecureContext, crypto: [typeof crypto, typeof crypto.subtle, typeof crypto.randomUUID],
      serviceWorker: 'serviceWorker' in navigator, clipboard: 'clipboard' in navigator, mediaDevices: 'mediaDevices' in navigator,
      SharedArrayBuffer: typeof SharedArrayBuffer, Notification: typeof Notification,
      geolocation: await navigator.permissions.query({ name: 'geolocation' }).then((x) => x.state, (e) => 'rejects ' + e.name) }))()`;
    for (const [name, site] of Object.entries({ 'another address': far, 'the loopback': near })) {
      const win = make({ webPreferences: { preload: path.join(__dirname, 'bytes.js') } });
      await win.loadURL(`${site.origin}/page.html`);
      r.note(name, { page: await ask(win, facts), bridge: await ask(win, 'typeof bytes') });
      win.destroy();
    }
  },
});
