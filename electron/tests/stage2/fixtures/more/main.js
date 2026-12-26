'use strict';
// spec: ../../questions.json -- the questions that the first run with genuine Electron left. They are an app of their own, so
//       that no file changes that the answers already recorded are the answers of
const { BrowserWindow, ipcMain, session } = require('electron');
const fs = require('fs');
const net = require('net');
const path = require('path');
const { run } = require('./run.js');
const { ownAddress, serve } = require('./server.js');
const { ask, child, until, wait } = require('./windows.js');
const { slow } = require('./slow.js');
const { ended, program } = require('./other-program.js');
const { describe } = require('./describe.js');

const { windows, popups, preloads, visible } = JSON.parse(fs.readFileSync(path.join(__dirname, 'windows.json'), 'utf8'));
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
  promise.then(() => 'resolves', (e) => ({ rejects: String(e.code), number: String(e.errno), message: e.message, url: String(e.url) })),
  wait(ms).then(() => `still pending after ${ms} ms`)]);

// An address of this machine where nobody listens any more.
async function closed() {
  const server = net.createServer();
  await new Promise((resolve, reject) => { server.once('error', reject); server.listen(0, '127.0.0.1', resolve); });
  const { port } = server.address();
  await new Promise((resolve) => { server.close(resolve); });
  return `http://127.0.0.1:${port}/`;
}

const EVENTS = ['did-start-loading', 'did-start-navigation', 'did-navigate', 'did-navigate-in-page', 'did-fail-provisional-load',
  'did-fail-load', 'did-finish-load', 'did-stop-loading', 'destroyed'];

// In a page that has checks.
const FACTS = `(() => {
  const size = (tag) => { const e = document.body.appendChild(document.createElement(tag)); const got = getComputedStyle(e).fontSize; e.remove(); return got; };
  return { node: ['require', 'process', 'Buffer', 'module'].filter((n) => typeof window[n] !== 'undefined'), WebView: 'WebView' in window,
    text: size('div'), mono: size('pre'), leaked: 'leaked' in window, webSQL: 'openDatabase' in window };
})()`;

// By the preference that each shows.
const SEEN = `(async () => {
  const shown = (tag, style, text) => { const e = document.body.appendChild(document.createElement(tag)); e.style.cssText = style; e.textContent = text; return e; };
  const small = shown('span', 'font-size: 2px', 'x').getBoundingClientRect().height;
  let sound = 'none';
  try { const c = new AudioContext(); await new Promise((resolve) => { setTimeout(resolve, 300); }); sound = c.state; } catch (e) { sound = e.name; }
  const image = await new Promise((resolve) => { const i = new Image(); i.onload = () => resolve('loaded'); i.onerror = () => resolve('refused');
    setTimeout(() => resolve('silent'), 800); i.src = '/dot.png'; });
  return { images: image, javascript: typeof window.checks, webgl: String(!!document.createElement('canvas').getContext('webgl')),
    textAreasAreResizable: getComputedStyle(shown('textarea', '', '')).resize, minimumFontSize: small > 10 ? 'larger' : 'as asked',
    enableWebSQL: 'openDatabase' in window, plugins: [navigator.plugins.length, String(navigator.pdfViewerEnabled)], autoplayPolicy: sound,
    backgroundThrottling: document.visibilityState, experimentalFeatures: Object.getOwnPropertyNames(window).length,
    enableDeprecatedPaste: document.queryCommandSupported('paste') };
})()`;

run({
  // Each case has a window and a server of its own: Chromium lets one request at a time wait for an address, in all windows.
  async loads(r) {
    const file = path.join(__dirname, 'pages', 'here.html');
    // [whether a page is there first, what is loaded, ms, what comes in its way]. It comes that long after the server was asked
    // for what it then still owes, or in the same turn. {page: ...} is done by the page that is there, which asks the server
    // itself: executeJavaScript would wait until the load is over.
    const cases = {
      'nothing in its way': [false, 'slow', 100, null],
      'loadURL, in the same turn': [false, 'slow', 0, (win, at) => win.loadURL(at('quick'))],
      'loadURL': [false, 'slow', 100, (win, at) => win.loadURL(at('quick'))],
      'loadURL, over a page': [true, 'slow', 100, (win, at) => win.loadURL(at('quick'))],
      'loadURL of the same address': [false, 'slow', 100, (win, at) => win.loadURL(at('slow'))],
      'loadURL, once its document is there': [false, 'unfinished', 100, (win, at) => win.loadURL(at('quick'))],
      'loadFile': [false, 'slow', 100, (win) => win.loadFile(file)],
      'reload, over a page': [true, 'slow', 100, (win) => win.webContents.reload()],
      'reload, over no page': [false, 'slow', 100, (win) => win.webContents.reload()],
      'stop': [false, 'slow', 100, (win) => win.webContents.stop()],
      'stop, once its document is there': [false, 'unfinished', 100, (win) => win.webContents.stop()],
      'a fragment of the page that is there': [true, 'slow', 100, (win, at) => win.loadURL(at('quick?first#part'))],
      'the page goes itself': [true, 'slow', 100, { page: `location.href = '/quick?itself'` }],
      'the page goes to a fragment': [true, 'slow', 100, { page: `location.hash = 'itself'` }],
      'a page whose script moves on': [false, 'moves?to=/quick', 0, null],
      'a page whose script moves on to a slow one': [false, 'moves?to=/slow', 0, null],
      'a page whose script moves to a fragment': [false, 'moves?to=%23itself', 0, null],
      'close': [false, 'slow', 100, (win) => win.close()],
      'close, over a page': [true, 'slow', 100, (win) => win.close()],
      'destroy': [false, 'slow', 100, (win) => win.destroy()],
      'only a fragment': [true, 'quick?first#part', 300, null],
      'an address that is none': [false, 'no address', 0, null],
      'no answer from the server': [false, null, 0, null],
      'a page that is missing': [false, 'missing', 0, null],
    };
    const got = await r.cases(Object.keys(cases), async (name) => {
      const [first, what, ms, inTheWay] = cases[name];
      const site = await slow();
      const at = (one) => `${site.origin}/${one}`;
      const address = what === null ? await closed() : name === 'an address that is none' ? what : at(what);
      const win = make();
      const { webContents } = win;
      try {
        if (first) {
          await win.loadURL(at('quick?first'));
          // The promise comes with did-finish-load, and did-stop-loading may come after it.
          await until('the first page to be done', () => !webContents.isLoading(), 2500);
          await new Promise((resolve) => { setImmediate(resolve); });
        }
        const events = [];
        for (const event of EVENTS) {
          webContents.on(event, (_event, ...values) => { events.push([event, ...values.filter((v) => ['boolean', 'number', 'string'].includes(typeof v)).slice(0, 4)]); });
        }
        const start = (f) => {
          try {
            const its = f();
            return its && its.then ? outcome(its, 3500) : Promise.resolve('no promise');
          } catch (e) { return Promise.resolve(`throws ${e.message}`); }
        };
        if (inTheWay && inTheWay.page) await ask(win, `void (async () => {
          while (!(await (await fetch('/owed')).text()).includes('/slow')) await new Promise((resolve) => { setTimeout(resolve, 30); });
          setTimeout(() => { navigator.sendBeacon('/said/moves'); ${inTheWay.page}; }, ${ms});
        })()`);
        const its = start(() => win.loadURL(address));
        let settled = false;
        its.then(() => { settled = true; });
        const owed = what === 'unfinished' ? '/never' : '/slow';
        if (typeof inTheWay === 'function' && ms) await until('the server to be asked', () => site.waiting.has(owed), 2500);
        if (ms) await wait(ms);
        if (typeof inTheWay === 'function' && ms && (settled || !site.waiting.has(owed))) throw new Error('it is not certain that it was still loading');
        const other = typeof inTheWay === 'function' ? start(() => inTheWay(win, at)) : null;
        const answer = { its: await its, ...(other ? { other: await other } : {}) };
        await wait(inTheWay && inTheWay.page ? 400 : 100);
        if (inTheWay && inTheWay.page && !(site.meanwhile.moves || []).includes('/slow')) throw new Error('it is not certain that it was still loading');
        return JSON.parse(JSON.stringify({ ...answer, events: events.slice(0, 24) }).split(site.origin).join('SITE').split(address.slice(0, -1)).join(what === null ? 'NOBODY' : address.slice(0, -1)));
      } finally {
        if (!win.isDestroyed()) win.destroy();
      }
    }, { atOnce: 7, ms: 8000 });
    r.control('a load with nothing in its way', (got['nothing in its way'] || {}).its, 'resolves');
  },

  async endings(r, { scratch }) {
    const names = ['app.quit', 'app.quit, with an exitCode', 'app.quit, with a window', 'app.exit', 'process.exit', 'process.exit, with a window',
      'process.exit, with an exitCode', 'process.exit in before-quit', 'process.exit in a window\'s close', 'app.quit, and a window refuses', 'process.exit before ready', 'the last window closes',
      'the last window closes, and somebody listens', 'nothing left to do', 'an unhandled rejection', 'an exception', 'an exception before ready'];
    const got = await r.cases(names, (how) => ended(how, scratch, { ms: 4500 }), { atOnce: 3, ms: 7000 });
    r.control('an app that quits starts first', got['app.quit'] && got['app.quit'].said[0], 'ready');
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
    const got = await r.cases(Object.keys(cases), async (name) => {
      const one = await ended(cases[name][0], scratch, { ms: 5000, ...cases[name][1] });
      return { ...one, errors: one.errors.map((line) => line.replace(/(ws:\/\/127\.0\.0\.1:\d+\/).*/, '$1ID')) };
    }, { atOnce: 3, ms: 7500 });
    r.control('without a signal it goes on', got['no signal'] && got['no signal'].ended, 9);
  },

  // Nobody answers a box that waits: a signal ends its app, or it is killed, and what was said until then is the answer.
  async boxes(r, { scratch }) {
    const signal = (...names) => ({ now: async (one) => { for (const name of names) { await wait(900); one.kill(name); } } });
    const cases = { 'a box that waits': {}, 'a box that does not wait': {}, 'a box that waits, and SIGTERM': signal('SIGTERM'),
      'a box that waits, and SIGTERM twice': signal('SIGTERM', 'SIGTERM') };
    await r.cases(Object.keys(cases), async (name) => {
      const site = await slow();
      const how = name.includes('SIGTERM') ? 'a box that waits, for a signal' : name;
      const got = await ended(how, scratch, { ms: 5000, words: [`site=${site.origin}`], ...cases[name] });
      return { ...got, 'the page said': site.said };
    }, { ms: 7500 });
  },

  // spec: ../../table_answers.py -- held against the content's defaults table once a run has answered
  async defaults(r) {
    const [site, other] = [await serve(), await serve()];
    const partitions = { memory: session.fromPartition('memory') };
    const ran = {};
    ipcMain.on('ran', (event, one) => { (ran[event.sender.id] = ran[event.sender.id] || []).push(one); });
    const names = { [`${site.origin}/frames.html`]: 'the page', [`${site.origin}/page.html`]: 'a frame', 'about:srcdoc': 'a srcdoc frame' };
    for (const one of windows) {
      await r.case(one.name, async () => {
        const win = make('given' in one ? { webPreferences: preferences(one) } : {});
        const reports = ran[win.webContents.id] = [];
        try {
          await win.loadURL(`${site.origin}/frames.html`);
          const page = await ask(win, FACTS);
          const foreign = await ask(win, `checks.read(${JSON.stringify(`${other.origin}/secret`)})`);
          const own = reports.find((x) => x.main);
          const where = reports.map((x) => names[x.at] || x.at).sort();
          const before = reports.length;
          await ask(win, `void document.body.appendChild(document.createElement('iframe'))`);
          await wait(150);
          return { page, foreign, session: sessionOf(win.webContents, partitions), last: last(win.webContents),
            preload: own ? { sandboxed: own.sandboxed, isolated: own.isolated, zoom: own.zoom, fs: own.fs, webFrame: own.webFrame } : null,
            'the preload ran in': where, 'a frame with no address got a preload': reports.length > before };
        } finally {
          win.destroy();
        }
      });
    }
    await r.case('the encoding of a page that names none', async () => {
      const plain = make();
      await plain.loadURL(`${(await slow()).origin}/quick`);
      return ask(plain, 'document.characterSet');
    });
  },

  // spec: ../../table_answers.py "seen" -- each preference left out, given as the table has its default, and given otherwise.
  //       Left out has to look as the default does. If otherwise looks the same too, it can't be seen this way
  async 'defaults-seen'(r) {
    const site = await serve();
    const cases = {};
    for (const { name, default: usual, other } of visible) Object.assign(cases, { [`${name}: usual`]: { [name]: usual }, [`${name}: other`]: { [name]: other } });
    cases['left out'] = {};
    await r.cases(['left out', ...Object.keys(cases).filter((name) => name !== 'left out')], async (name) => {
      const win = make({ webPreferences: cases[name] });
      const contents = win.webContents;
      let sized = false;
      contents.on('preferred-size-changed', () => { sized = true; });
      try {
        await win.loadURL(`${site.origin}/page.html`);
        // Not ask(): that says a person is there, who may start sounds.
        const page = await Promise.race([contents.executeJavaScript(SEEN), wait(3000).then(() => 'silent')]);
        return { ...(typeof page === 'object' ? page : { 'the page': page }), enablePreferredSizeMode: sized, offscreen: contents.isOffscreen() };
      } finally {
        win.destroy();
      }
    }, { atOnce: 4 });
  },

  // The runner makes a certificate for a name that ends so.
  async 'defaults-insecure-content'(r, { scratch }) {
    const secure = await serve({ secure: { key: fs.readFileSync(path.join(scratch, 'key.pem')), cert: fs.readFileSync(path.join(scratch, 'cert.pem')) } });
    const insecure = await serve({ host: ownAddress() });
    session.defaultSession.setCertificateVerifyProc((_request, answer) => answer(0));
    const cases = { 'no webPreferences at all': {}, 'no webSecurity': { webPreferences: { webSecurity: false } } };
    const secured = {};
    await r.cases(Object.keys(cases), async (name) => {
      const win = make(cases[name]);
      await win.loadURL(`${secure.origin}/page.html`);
      secured[name] = await ask(win, 'location.protocol');
      return ask(win, `checks.load('script', ${JSON.stringify(`${insecure.origin}/insecure.js`)}).then((how) => [how, typeof insecureRan])`);
    }, { ms: 8000 });
    for (const name of Object.keys(cases)) r.control(`${name}: the page is secure`, secured[name], 'https:');
  },

  async popups(r) {
    const site = await serve();
    const partitions = { memory: session.fromPartition('memory'), other: session.fromPartition('other') };
    for (const one of popups) await r.case(one.name, async () => {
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
      win.destroy();
      return answer;
    });
    // As the fixture popup-asks-webviewtag has it, whose popup shows only that it opened.
    let opener = 'no window';
    await r.case('popup-asks-webviewtag', async () => {
      const win = make({ webPreferences: { preload: PRELOAD, webviewTag: true } });
      await win.loadURL(`${site.origin}/page.html`);
      const has = (w) => (w ? ask(w, `'WebView' in window`) : 'no window');
      opener = await has(win);
      const without = await child(win, `${site.origin}/page.html?plain`, { preload: PRELOAD, webviewTag: false });
      const asks = await child(win, `${site.origin}/page.html?asks`, { preload: PRELOAD, webviewTag: true });
      return { 'does not ask': await has(without.win), asks: await has(asks.win) };
    }, 9000);
    r.control('the opener of popup-asks-webviewtag has it', opener, true);
  },

  // What each <webview> is by the time of the hook, which cancels all but the last.
  async guests(r) {
    const site = await serve();
    const win = make({ webPreferences: { webviewTag: true } });
    // By the guest's own address, so that a hook that comes late is no other guest's.
    const heard = new Map();
    const missed = [];
    let count = 0;
    let keep = '';
    let guest = null;
    win.webContents.on('will-attach-webview', (event, given, params) => {
      heard.set(params.src, simply(given));
      if (params.src !== keep) event.preventDefault();
    });
    win.webContents.on('did-attach-webview', (_event, contents) => { guest = contents; });
    await win.loadURL(`${site.origin}/page.html`);
    const add = async (attributes, kept) => {
      const src = `${site.origin}/page.html?guest=${count += 1}`;
      if (kept) keep = src;
      await ask(win, `(() => { const e = document.createElement('webview');
        for (const [k, v] of Object.entries(${JSON.stringify({ src, ...attributes })})) e.setAttribute(k, v);
        document.body.appendChild(e); })()`);
      await until('the hook', () => heard.has(src), 1500).catch(() => {});
      return src;
    };
    // That it has no hook is only known once a plain guest, added after it, has had one.
    const attach = async (attributes, kept) => {
      const src = await add(attributes, kept);
      if (heard.has(src)) return heard.get(src);
      if (!heard.has(await add({}))) throw new Error('no hook came, and none for a plain guest after it');
      if (heard.has(src)) return heard.get(src);
      missed.push(src);
      return 'no hook, though a plain guest after it had one';
    };
    for (const [name, preload] of Object.entries(preloads)) {
      await r.case(`a preload: ${name}`, async () => {
        const got = await attach({ preload });
        return typeof got === 'string' ? got : { preload: String(got.preload) };
      });
    }
    await r.case('every flag, bare', () => attach({ nodeintegration: '', nodeintegrationinsubframes: '', disablewebsecurity: '', plugins: '', partition: 'memory' }));
    await r.case('webpreferences', () => attach({ webpreferences: 'contextIsolation=no, sandbox=0, webSecurity=false, nodeIntegration, javascript=yes' }));
    await r.case('no attribute', () => attach({}, true));
    await r.case('the guest', async () => {
      await until('the guest', () => guest && guest.getURL() === keep && !guest.isLoading());
      return { session: sessionOf(guest), last: last(guest), page: await guest.executeJavaScript(FACTS) };
    });
    r.note('hooks that came after "no hook" was said', missed.filter((src) => heard.has(src)).map((src) => heard.get(src)));
  },

  async switches(r, { scratch }) {
    const [site, other] = [await serve(), await serve()];
    const got = await r.cases(['no switch', 'the switch disable-web-security', 'the argument --disable-web-security', 'app.enableSandbox', 'no app.enableSandbox'],
      (how) => ended(how, scratch, { ms: 6000, words: [`site=${site.origin}`, `other=${other.origin}`] }), { atOnce: 3, ms: 8500 });
    r.control('with no switch another site is closed', got['no switch'] && got['no switch'].said[1], 'refused: TypeError');
  },

  // Not a packaged app, whose rules for NODE_OPTIONS are stricter.
  async nodes(r, { scratch }) {
    const sees = path.join(__dirname, 'node-sees.js');
    await r.case('run as Node', () => program([sees], { env: { ELECTRON_RUN_AS_NODE: '1' } }));
    await r.case('a worker thread', () => ended('a worker thread', scratch));
    await r.case('NODE_OPTIONS', () => ended('node options', scratch, { env: { NODE_OPTIONS: '--max-http-header-size=12345 --no-warnings' } }));
    const site = await serve();
    await r.case('a web worker with Node', async () => {
      const win = make({ webPreferences: { nodeIntegrationInWorker: true } });
      await win.loadURL(`${site.origin}/page.html`);
      return ask(win, `new Promise((resolve) => {
      if (typeof Worker === 'undefined') return resolve('no Worker');
      const text = "const has = {}; for (const n of ['require', 'process', 'Buffer']) has[n] = typeof self[n];"
        + "try { has.electron = Object.getOwnPropertyNames(require('electron')).sort(); } catch (e) { has.electron = 'throws ' + e.message; }"
        + "try { has.members = Object.getOwnPropertyNames(process).sort(); has.type = process.type; } catch (e) {} postMessage(has);";
      const worker = new Worker(URL.createObjectURL(new Blob([text])));
      worker.onmessage = (e) => resolve(e.data);
      worker.onerror = (e) => resolve('error ' + e.message);
      setTimeout(() => resolve('silent'), 4000);
    })`);
    });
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
    const there = (name) => fs.existsSync(of(name).storagePath);
    const place = (name) => { const { dev, ino } = fs.statSync(of(name).storagePath); return `${dev} ${ino}`; };
    const keep = async (name, kept) => {
      await of(name).cookies.set({ url: 'http://127.0.0.1/', name: kept, value: 'one', expirationDate: 4e9 });
      await of(name).cookies.flushStore();
    };
    for (const [what, one, other] of [['differ in case', 'persist:Name', 'persist:name'], ['differ in Unicode form', 'persist:\u00e9', 'persist:e\u0301'],
      ['differ', 'persist:one', 'persist:other']]) {
      const both = [one, other];
      const early = both.map(there);
      await r.case(`two that ${what}: a cookie of the one is there for the other`, async () => {
        await keep(one, 'kept');
        return { one: (await of(one).cookies.get({ name: 'kept' })).length, other: (await of(other).cookies.get({ name: 'kept' })).length };
      });
      // A session has only the name of its directory until something is kept in it.
      await r.case(`two that ${what}: are they in one directory`, async () => {
        for (const name of both) await keep(name, 'to make it');
        await until('their directories', () => both.every(there), 3000).catch(() => {});
        const now = both.map(there);
        return { 'there before any cookie': early, 'there after one in each': now, 'one directory': now.every(Boolean) ? place(one) === place(other) : 'not known' };
      });
    }
    const changes = async (name, work) => {
      const { cookies } = session.fromPartition(name);
      const heard = [];
      cookies.on('changed', (_event, cookie, cause, removed) => { heard.push([cookie.name, cookie.value, cause, removed]); });
      const set = (kept, value) => cookies.set({ url: 'http://127.0.0.1/', name: kept, value });
      await work(cookies, set, heard);
      await wait(500);
      return heard;
    };
    await r.case('"changed", for two cookies in one turn', () => changes('two', (_c, set) => Promise.all([set('a', '1'), set('b', '2')])));
    await r.case('"changed", for one cookie twice in one turn', () => changes('twice', (_c, set) => Promise.all([set('a', '1'), set('a', '2')])));
    await r.case('"changed", for a cookie that is set again as it was', () => changes('same', async (_c, set) => { await set('a', '1'); await set('a', '1'); }));
    await r.case('"changed", for one that is set and removed in one turn', () => changes('removed', (cookies, set) => Promise.all([set('a', '1'), cookies.remove('http://127.0.0.1/', 'a')])));
  },

  // A scheme has one handler, or refuses the second, or changes it.
  async schemes(r, { scratch }) {
    const attempt = (f) => { try { return f(); } catch (e) { return `throws ${e.name}: ${e.message}`; } };
    const load = async (ses, address) => {
      const win = make({ webPreferences: { session: ses } });
      try {
        const how = await outcome(win.loadURL(address), 1500);
        return how === 'resolves' ? await Promise.race([ask(win, 'document.body.textContent'), wait(1000).then(() => 'the page is silent')]) : how;
      } catch (e) { return `rejects ${e.code || e.message}`; } finally { win.destroy(); }
    };
    await r.case('protocol.handle twice', async () => {
      const ses = session.fromPartition('handled');
      const { protocol } = ses;
      const answer = (text) => () => new Response(`<body>${text}</body>`, { headers: { 'Content-Type': 'text/html' } });
      const got = { first: attempt(() => protocol.handle('kept', answer('first'))), again: attempt(() => protocol.handle('kept', answer('second'))),
        'the page has': await load(ses, 'kept://host/'), 'is handled': attempt(() => protocol.isProtocolHandled('kept')) };
      got.unhandle = attempt(() => protocol.unhandle('kept'));
      got['the page then has'] = await load(ses, 'kept://host/');
      got.anew = attempt(() => protocol.handle('kept', answer('third')));
      got['the page at last has'] = await load(ses, 'kept://host/');
      got['unhandle one that is not there'] = attempt(() => protocol.unhandle('none'));
      return got;
    }, 9000);
    await r.case('registerStringProtocol twice', async () => {
      const ses = session.fromPartition('registered');
      const { protocol } = ses;
      if (!protocol.registerStringProtocol) return 'no such method';
      const answer = (text) => (_request, reply) => reply({ mimeType: 'text/html', data: `<body>${text}</body>` });
      return { first: attempt(() => protocol.registerStringProtocol('kept', answer('first'))), again: attempt(() => protocol.registerStringProtocol('kept', answer('second'))),
        'then protocol.handle': attempt(() => protocol.handle('kept', () => new Response('third'))), 'the page has': await load(ses, 'kept://host/') };
    });
    await r.cases(['privileged schemes, in one call', 'privileged schemes, in two calls', 'no privileged schemes'],
      (how) => ended(how, scratch, { ms: 6000 }), { atOnce: 3, ms: 8500 });
  },

  // Each sets a path first, or a panel would open.
  async downloads(r, { scratch }) {
    const inside = {
      'left alone': () => {},
      'cancelled inside': (item) => item.cancel(),
      'refused by preventDefault': (_item, event) => event.preventDefault(),
      'paused and resumed inside': (item) => { item.pause(); item.resume(); },
      'paused inside, and resumed later': (item, _event, say, own) => { item.pause(); setTimeout(own(() => { say(['resume', item.isPaused(), item.canResume()]); item.resume(); }), 900); },
      'paused inside, and cancelled later': (item, _event, say, own) => { item.pause(); setTimeout(own(() => { say(['cancel', item.isPaused()]); item.cancel(); }), 300); },
    };
    const names = Object.keys(inside);
    await r.cases(names, async (name, own) => {
      const site = await slow();
      const ses = session.fromPartition(`download ${names.indexOf(name)}`);
      const win = make({ webPreferences: { session: ses } });
      const to = path.join(scratch, `download-${names.indexOf(name)}`);
      const order = [];
      const say = (what) => { if (order.length < 30) order.push(what); };
      let over = false;
      ses.on('will-download', own((event, item) => {
        say(['will-download', item.getState(), item.getReceivedBytes() > 0 ? 'has bytes' : 'no bytes', item.getTotalBytes()]);
        item.setSavePath(to);
        // Progress may be told any number of times.
        item.on('updated', own((_event, state) => { const now = ['updated', state, item.isPaused()]; if (String(order[order.length - 1]) !== String(now)) say(now); }));
        item.on('done', own((_event, state) => { say(['done', state, item.getState()]); over = true; }));
        inside[name](item, event, say, own);
        say(['the listener returns', item.getState(), item.isPaused()]);
      }));
      await win.loadURL(`${site.origin}/quick`);
      win.webContents.downloadURL(`${site.origin}/file`);
      say(['downloadURL returned']);
      await until('the end', () => over, 3500).catch(() => say(['no "done" after 3500 ms']));
      await wait(100);
      const answer = { order, 'bytes on the disk': fs.existsSync(to) ? fs.statSync(to).size : 'no file' };
      win.destroy();
      return answer;
    }, { atOnce: 3 });
  },

  // spec: a plan of the runtime's -- what a message's event is once its document is gone
  async senders(r) {
    const attempt = (f) => { try { return f(); } catch (e) { return `throws ${e.name}: ${e.message}`; } };
    const far = ownAddress();
    const [site, other] = [await serve(), await serve({ host: far })];
    const spell = (value) => JSON.parse(JSON.stringify(value).split(site.origin).join('SITE').split(other.origin).join('OTHER'));
    const about = (event, contents) => {
      const frame = attempt(() => event.senderFrame);
      if (frame === null || typeof frame !== 'object') return String(frame);
      return { url: attempt(() => frame.url), main: attempt(() => frame === contents.mainFrame), parent: attempt(() => String(frame.parent && frame.parent.url)),
        destroyed: attempt(() => (frame.isDestroyed ? frame.isDestroyed() : 'no such method')), detached: attempt(() => String(frame.detached)) };
    };
    const ways = { 'to the same site': `${site.origin}/page.html?second`, 'to another site': `${other.origin}/page.html?second`, 'a reload': null };
    const old = {};
    const heard = {};
    const got = {};
    ipcMain.on('hello', (event, one) => {
      const { id } = event.sender;
      (heard[id] = heard[id] || []).push({ ...one, 'as it arrives': about(event, event.sender) });
      (old[id] = old[id] || []).push(event);
    });
    ipcMain.on('got', (event, one) => { (got[event.sender.id] = got[event.sender.id] || []).push(one); });
    for (const [name, to] of Object.entries(ways)) await r.case(name, async () => {
      const win = make({ webPreferences: { preload: path.join(__dirname, 'mail.js') } });
      const { webContents } = win;
      await win.loadURL(`${site.origin}/page.html?first`);
      await until('the first page', () => (heard[webContents.id] || []).length);
      // Asked for now, and kept: event.senderFrame may be looked up anew each time.
      const kept = attempt(() => old[webContents.id][0].senderFrame);
      if (to) await win.loadURL(to); else { webContents.reload(); await until('the page again', () => heard[webContents.id].filter((x) => x.why === 'start').length > 1); }
      await wait(200);
      const [event] = old[webContents.id];
      const answer = { arrived: heard[webContents.id], 'the first message, later': about(event, webContents), 'its frame, kept': about({ senderFrame: kept }, webContents) };
      answer.calls = { 'event.reply': String(attempt(() => event.reply('mail', 'event.reply'))), 'event.sender.send': String(attempt(() => event.sender.send('mail', 'event.sender.send'))),
        'the kept frame\'s send': String(attempt(() => kept.send('mail', 'the kept frame\'s send'))) };
      await wait(400);
      answer['what reached a page'] = got[webContents.id] || [];
      win.destroy();
      answer['the window destroyed'] = { sender: attempt(() => String(event.sender.isDestroyed())), frame: about(event, webContents),
        reply: String(attempt(() => event.reply('mail', 'late'))), send: String(attempt(() => event.sender.send('mail', 'late'))) };
      return spell(answer);
    });
  },

  async starts(r, { scratch }) {
    await r.cases(['an ES module', 'an ES module that waits', 'an ES module that waits for nothing'],
      (how) => ended(how, scratch, { ms: 5000, entry: 'ended-module' }), { atOnce: 3, ms: 7500 });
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
    const sent = { 'a shared buffer': 'new SharedArrayBuffer(2)', 'a view of a shared buffer': 'new Uint8Array(new SharedArrayBuffer(4), 1, 2)',
      'a buffer': 'new ArrayBuffer(2)' };
    for (const [name, made] of Object.entries(sent)) await r.case(name, async () => {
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
      return { got, 'the app heard': [...heard] };
    });
    await r.case('a shared buffer from the preload', () => ask(win, `(() => { try { return Object.prototype.toString.call(bytes.made()); } catch (e) { return 'throws ' + e.message; } })()`));
    win.destroy();
    // A page with Node, in the preload's own world: the only page that has a Buffer.
    await r.case('a Buffer from a page with Node', async () => {
      const node = make({ webPreferences: { nodeIntegration: true, contextIsolation: false } });
      await node.loadURL(`${site.origin}/quick`);
      heard.length = 0;
      const got = await ask(node, `(async () => {
      const { ipcRenderer } = require('electron');
      const about = (v) => v.constructor.name + ' ' + v.byteLength;
      return { sendSync: about(ipcRenderer.sendSync('bytes', Buffer.from('ab'))), invoke: about(await ipcRenderer.invoke('bytes', Buffer.from('ab'))) };
    })().catch((e) => 'throws ' + e.message)`);
      return { got, 'the app heard': [...heard] };
    });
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
      said[name] = await r.case(`from the preload: ${name}`, async () => {
        heard = 'nothing';
        const got = JSON.parse(await ask(win, `objects.send(${JSON.stringify(name)})`));
        return { ...got, 'the app got': heard };
      }, 3000);
    }
    // There the page's own world is the preload's too, and so is its element.
    await r.case('from a preload that is not isolated: an element with a property that the page added', async () => {
      const one = await opened({ contextIsolation: false });
      heard = 'nothing';
      const got = JSON.parse(await ask(one, `objects.send('an element with a property that the page added')`));
      return { ...got, 'the app got': heard };
    });
    for (const name of Object.keys(own)) {
      await r.case(`from the app: ${name}`, async () => ({ it: describe(own[name]()), ...JSON.parse(await ask(win, `objects.get(${JSON.stringify(name)})`)) }), 3000);
    }
    const plain = said['an ordinary object'];
    r.control('an ordinary object arrives with its property', plain && plain['the app got'].own, { a: 'number 1' });
  },

  // The other questions' http: pages are on 127.0.0.1, which counts as secure.
  async 'ordinary-http'(r) {
    const [far, near] = [await serve({ host: ownAddress() }), await serve()];
    const facts = `(async () => ({ secure: isSecureContext, crypto: [typeof crypto, typeof crypto.subtle, typeof crypto.randomUUID],
      serviceWorker: 'serviceWorker' in navigator, clipboard: 'clipboard' in navigator, mediaDevices: 'mediaDevices' in navigator,
      SharedArrayBuffer: typeof SharedArrayBuffer, Notification: typeof Notification,
      geolocation: await navigator.permissions.query({ name: 'geolocation' }).then((x) => x.state, (e) => 'rejects ' + e.name) }))()`;
    for (const [name, site] of Object.entries({ 'another address': far, 'the loopback': near })) await r.case(name, async () => {
      const win = make({ webPreferences: { preload: path.join(__dirname, 'bytes.js') } });
      await win.loadURL(`${site.origin}/page.html`);
      const answer = { page: await ask(win, facts), bridge: await ask(win, 'typeof bytes') };
      win.destroy();
      return answer;
    });
  },
});
