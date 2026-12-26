'use strict';
// spec: ../../questions.json -- what the second run with genuine Electron left open. package.json's "over" puts these files over
//       those of ../more, none of which may change: recorded answers are theirs
const { app, BrowserWindow, ipcMain, session } = require('electron');
const fs = require('fs');
const path = require('path');
const { run } = require('./run.js');
const { serve } = require('./server.js');
const { describe } = require('./describe.js');
const { ask, until, wait } = require('./windows.js');
const { site } = require('./site.js');

const make = (options = {}) => new BrowserWindow({ show: false, width: 800, height: 600, ...options });
const outcome = (promise, ms) => Promise.race([
  promise.then(() => 'resolves', (e) => ({ rejects: String(e.code), number: String(e.errno), message: e.message, url: String(e.url) })),
  wait(ms).then(() => `still pending after ${ms} ms`)]);
const attempt = (f) => { try { return f(); } catch (e) { return `throws ${e.name}: ${e.message}`; } };

// The events of a load, in order, with the plain values that came with each.
function listen({ webContents }, names) {
  const events = [];
  for (const name of names) {
    webContents.on(name, (_event, ...values) => {
      if (events.length < 24) events.push([name, ...values.filter((v) => ['boolean', 'number', 'string'].includes(typeof v)).slice(0, 4)]);
    });
  }
  return events;
}

const LOADING = ['did-start-loading', 'did-start-navigation', 'did-navigate', 'dom-ready', 'did-fail-provisional-load', 'did-fail-load',
  'did-finish-load', 'did-stop-loading'];

// What goes wrong while `work` runs, in the app: what nothing caught, and what is written on the console. run.js would take the
// first for a fault of the case, so its listeners are away meanwhile: only one case may run at a time.
async function overhear(heard, work) {
  const say = (where, ...what) => { if (heard.length < 12) heard.push([where, ...what.map((v) => (v instanceof Error ? `${v.name}: ${v.message}` : String(v)))]); };
  const names = ['uncaughtException', 'unhandledRejection'];
  const usual = names.map((name) => process.listeners(name));
  const [mine, own] = [names.map((name) => (error) => say(name, error)), { ...console }];
  // Electron's own code might have a console of its own, which ends here.
  const streams = ['stderr', 'stdout'].map((name) => [process[name], process[name].write, name]);
  names.forEach((name, i) => { process.on(name, mine[i]); usual[i].forEach((f) => process.removeListener(name, f)); });
  for (const name of ['error', 'warn', 'log']) console[name] = (...values) => say(`console.${name}`, ...values);
  for (const [stream, , name] of streams) stream.write = (text) => { say(name, text); return true; };
  try {
    return await work(say);
  } finally {
    Object.assign(console, own);
    for (const [stream, write] of streams) stream.write = write;
    names.forEach((name, i) => { usual[i].forEach((f) => process.on(name, f)); process.removeListener(name, mine[i]); });
  }
}

// One window.open for each of `handlers`, by name: what the page gets, whether a window comes, and where a complaint goes.
async function opened(r, handlers) {
  const its = await site();
  const shown = { overrideBrowserWindowOptions: { show: false } };
  const all = { 'it allows': () => ({ action: 'allow', ...shown }), 'it denies': () => ({ action: 'deny' }), ...handlers };
  const got = await r.cases(Object.keys(all), async (name) => {
    const [win, heard, made] = [make(), [], []];
    let asked = 0;
    let created = 0;
    const note = (_event, one) => { made.push(one); };
    try {
      await win.loadURL(`${its.origin}/quick`);
      app.on('browser-window-created', note);
      win.webContents.on('did-create-window', () => { created += 1; });
      win.webContents.setWindowOpenHandler(() => { asked += 1; return all[name](); });
      return await overhear(heard, async (say) => {
        // platform: the message is the third value at 28, and the event's own at 44 (read, not measured)
        win.webContents.on('console-message', (event, _level, message) => say('the page\'s console', event && typeof event.message === 'string' ? event.message : message));
        const page = await outcome(ask(win, `(() => {
          window.errors = [];
          addEventListener('error', (event) => { errors.push(event.message); });
          try { window.child = window.open('/quick?child'); } catch (e) { return 'throws ' + e.name + ': ' + e.message; }
          return child === null ? 'null' : typeof child === 'object' ? 'a window' : typeof child;
        })()`).then((value) => { throw Object.assign(new Error(value), { code: 'its value' }); }), 2500);
        await wait(700);
        return { 'window.open gives': page.rejects === 'its value' ? page.message : page, 'the handler was asked': asked,
          'windows made': made.length, 'did-create-window': created, heard: [...heard],
          'later, in the page': await Promise.race([ask(win, `({ errors, closed: window.child ? child.closed : 'no child' })`), wait(1000).then(() => 'no answer')]) };
      });
    } finally {
      app.removeListener('browser-window-created', note);
      for (const one of [...made, win]) if (!one.isDestroyed()) one.destroy();
    }
  }, { ms: 8000 });
  const windows = (name) => (got[name] || {})['windows made'];
  r.control('a window comes if it is allowed, and none if it is denied', [windows('it allows'), windows('it denies')], [1, 0]);
}

run({
  // A page that owes nothing is done before it leaves. These aren't.
  async 'moves-on'(r) {
    const cases = { 'nothing owed, after 300 ms': ['nothing', 300], 'an image owed, after 300 ms': ['image', 300],
      'a script owed, after 300 ms': ['script', 300], 'an async script owed, after 300 ms': ['async script', 300],
      'a frame owed, after 300 ms': ['frame', 300], 'an image owed, at once': ['image', 0], 'a frame owed, at once': ['frame', 0] };
    const got = await r.cases(Object.keys(cases), async (name) => {
      const [what, ms] = cases[name];
      const its = await site();
      const win = make();
      const events = listen(win, LOADING);
      try {
        const how = await outcome(win.loadURL(`${its.origin}/owes?what=${encodeURIComponent(what)}&ms=${ms}&to=/quick`), 3500);
        await until('the page to move on', () => its.said.includes('moves'), 1500);
        await until('the next page', () => win.webContents.getURL().endsWith('/quick'), 1500).catch(() => {});
        await wait(200);
        const owed = its.owed.moves.length > 0;
        if (ms && owed !== (what !== 'nothing')) throw new Error('it is not certain what the page still waited for');
        return JSON.parse(JSON.stringify({ its: how, 'the server had been asked, as it moved': owed, 'it is then at': win.webContents.getURL(), events }).split(its.origin).join('SITE'));
      } finally {
        win.destroy();
      }
    }, { atOnce: 4, ms: 8000 });
    r.control('a page that owes nothing moves on once it is done', (got['nothing owed, after 300 ms'] || {}).its, 'resolves');
  },

  // spec: ../more/main.js "defaults", which had all three so at once
  async 'off-alone'(r) {
    const [near, other] = [await serve(), await serve()];
    const ran = {};
    ipcMain.on('ran', (event, one) => { if (one.main) ran[event.sender.id] = one; });
    const cases = { 'all left out': {}, 'nodeIntegration, sandbox left out': { nodeIntegration: true },
      'nodeIntegration, sandbox true': { nodeIntegration: true, sandbox: true } };
    for (const value of [undefined, null]) {
      for (const name of ['contextIsolation', 'sandbox', 'webSecurity']) cases[`${name} ${value}`] = { [name]: value };
      cases[`nodeIntegration, sandbox ${value}`] = { nodeIntegration: true, sandbox: value };
      cases[`nodeIntegration, not isolated, sandbox ${value}`] = { nodeIntegration: true, contextIsolation: false, sandbox: value };
    }
    const got = await r.cases(Object.keys(cases), async (name) => {
      const win = make({ webPreferences: { preload: path.join(__dirname, 'report.js'), ...cases[name] } });
      const { webContents } = win;
      try {
        await win.loadURL(`${near.origin}/page.html`);
        await until('its preload', () => ran[webContents.id], 1500);
        const { sandboxed, isolated, fs } = ran[webContents.id];
        const last = webContents.getLastWebPreferences ? webContents.getLastWebPreferences() || {} : {};
        return { preload: { sandboxed, isolated, fs }, leaked: await ask(win, `'leaked' in window`),
          node: await ask(win, `['require', 'process', 'Buffer', 'module'].filter((n) => typeof window[n] !== 'undefined')`),
          foreign: await ask(win, `checks.read(${JSON.stringify(`${other.origin}/secret`)})`),
          last: Object.fromEntries(['contextIsolation', 'sandbox', 'webSecurity', 'nodeIntegration', 'allowRunningInsecureContent'].map((n) => [n, last[n]])) };
      } finally {
        win.destroy();
      }
    }, { atOnce: 4 });
    const usual = got['all left out'] || {};
    r.control('left out, all three are on', [usual.leaked, usual.preload && usual.preload.fs, usual.foreign], [false, 'refused', 'refused: TypeError']);
  },

  // What each method gives or throws, for a scheme with a handler and for one without. A promise is told from its value.
  async handlers(r) {
    const text = (_request, reply) => reply({ mimeType: 'text/html', data: 'here' });
    const call = async (protocol, method, ...values) => {
      if (typeof protocol[method] !== 'function') return 'no such method';
      const got = attempt(() => protocol[method](...values));
      return got && typeof got.then === 'function' ? { 'a promise of': await outcome(got.then((v) => { throw Object.assign(new Error(String(v)), { code: 'its value' }); }), 1000) } : got;
    };
    const schemes = { 'no handler': () => {}, 'by handle': (p) => p.handle('kept', () => new Response('here')),
      'by registerStringProtocol': (p) => p.registerStringProtocol('kept', text), 'by interceptStringProtocol': (p) => p.interceptStringProtocol('http', text) };
    const names = Object.keys(schemes);
    await r.cases(names, async (name) => {
      const answer = {};
      for (const method of ['isProtocolHandled', 'isProtocolRegistered', 'isProtocolIntercepted', 'unregisterProtocol', 'uninterceptProtocol', 'unhandle']) {
        const { protocol } = session.fromPartition(`${name}, ${method}`);
        const scheme = name === 'by interceptStringProtocol' ? 'http' : 'kept';
        const added = attempt(() => schemes[name](protocol));
        answer[method] = { added: String(added), gives: await call(protocol, method, scheme), 'and once more': await call(protocol, method, scheme),
          'then it is handled': await call(protocol, 'isProtocolHandled', scheme) };
      }
      return answer;
    });
    await r.case('isProtocolHandled, of others', async () => {
      const { protocol } = session.fromPartition('of others');
      protocol.handle('kept', () => new Response('here'));
      const answer = {};
      for (const one of ['kept', 'KEPT', 'kept://host/', 'kept:', 'http', 'file', 'none', '']) answer[one] = await call(protocol, 'isProtocolHandled', one);
      return answer;
    });
  },

  // spec: ../more/main.js "stores" -- there the app sets each cookie itself
  async 'page-cookies'(r) {
    // Each step is a load of the server's, with its Set-Cookie headers, or what the page's own script does.
    const page = (code) => ({ page: code });
    const server = (...set) => ({ server: set });
    const cases = {
      'a page sets one': [page(`document.cookie = 'a=1'`)],
      'a page sets one again as it was': [page(`document.cookie = 'a=1'`), page(`document.cookie = 'a=1'`)],
      'a page changes one': [page(`document.cookie = 'a=1'`), page(`document.cookie = 'a=2'`)],
      'a page sets one twice in one turn': [page(`document.cookie = 'a=1'; document.cookie = 'a=2'`)],
      'a page removes one': [page(`document.cookie = 'a=1'`), page(`document.cookie = 'a=; max-age=0'`)],
      'a page sets and removes one in one turn': [page(`document.cookie = 'a=1'; document.cookie = 'a=; max-age=0'`)],
      'a server sets two': [server('a=1', 'b=2; HttpOnly')],
      'a server sets one again as it was': [server('a=1'), server('a=1')],
      'a server changes one': [server('a=1'), server('a=2')],
      'a server removes one': [server('a=1'), server('a=; Max-Age=0')],
      'a page changes a server\'s': [server('a=1'), page(`document.cookie = 'a=2'`)],
      'the app changes a page\'s': [page(`document.cookie = 'a=1'`), { app: '2' }],
    };
    const its = await site();
    const names = Object.keys(cases);
    const got = await r.cases(names, async (name) => {
      const ses = session.fromPartition(`cookies ${names.indexOf(name)}`);
      const heard = [];
      let step = 0;
      ses.cookies.on('changed', (_event, cookie, cause, removed) => { heard.push([step, cookie.name, cookie.value, cause, removed]); });
      const win = make({ webPreferences: { session: ses } });
      try {
        await win.loadURL(`${its.origin}/cookies`);
        for (const one of cases[name]) {
          step += 1;
          if (one.page) await ask(win, `void (() => { ${one.page}; })()`);
          else if (one.server) await win.loadURL(`${its.origin}/cookies?${one.server.map((s) => `set=${encodeURIComponent(s)}`).join('&')}`);
          else await ses.cookies.set({ url: its.origin, name: 'a', value: one.app });
          await wait(600);
        }
        return { heard, 'in the end': (await ses.cookies.get({})).map((c) => [c.name, c.value]).sort() };
      } finally {
        win.destroy();
      }
    }, { atOnce: 4 });
    r.control('a page can set a cookie here', (got['a page sets one'] || {})['in the end'], [['a', '1']]);
  },

  // spec: ../more/main.js "page-objects" -- the same of elements that have items or names of their own, beside one that has none
  async elements(r, { scratch }) {
    let heard = 'nothing';
    ipcMain.handle('object', (_event, value) => { heard = describe(value); return value; });
    const preload = path.join(scratch, 'elements.js');
    fs.writeFileSync(preload, `'use strict';\n${describe}\n${fs.readFileSync(path.join(__dirname, 'elements.js'), 'utf8')}`);
    const win = make({ webPreferences: { preload } });
    await win.loadURL(`${(await site()).origin}/quick`);
    const got = await r.cases(await ask(win, 'elements.names()'), async (name) => {
      heard = 'nothing';
      const answer = JSON.parse(await ask(win, `elements.send(${JSON.stringify(name)})`));
      return { ...answer, 'the app got': heard };
    }, { ms: 3000 });
    const plain = got['an ordinary object'];
    r.control('an ordinary object arrives with its property', plain && plain['the app got'].own, { a: 'number 1' });
  },

  // A page that would rather stay. Nothing here may use ask(), which counts as a person's gesture: only the cases with one do.
  // platform: Electron's own close handler calls NotifyUserActivation() before beforeunload (read: electron_api_browser_window.cc,
  //       v28.3.3:187, v44.12.2:171), so no `close` is without a gesture: that a page stops one says nothing of Chromium's rule.
  // platform: Chromium lets a page go that hasn't answered beforeunload in 500 ms (read: kUnloadTimeout), except by the page's
  //       own move. Where the app listens, a page that stays, after a gesture or by `close`, and that went without a
  //       will-prevent-unload, may have been only slow. Where nobody listens, compare the case with the one that listens
  async unloads(r) {
    const ways = {
      close: (win) => { win.close(); return null; },
      reload: (win) => { win.webContents.reload(); return null; },
      loadURL: (win, at) => win.loadURL(at),
      'the page goes itself': (win, at) => { win.webContents.executeJavaScript(`void setTimeout(() => { location.href = ${JSON.stringify(at)}; }, 0)`).catch(() => {}); return null; },
    };
    const cases = {};
    for (const way of Object.keys(ways)) {
      cases[`${way}: the page lets it go`] = { way, stays: false, gesture: true, app: 'listens' };
      for (const gesture of [false, true]) {
        for (const app of ['has no listener', 'listens', 'lets it go']) {
          cases[`${way}: ${gesture ? 'after a gesture' : way === 'close' ? 'no gesture but Electron\'s own' : 'no gesture'}, and the app ${app}`] = { way, stays: true, gesture, app };
        }
      }
    }
    const got = await r.cases(Object.keys(cases), async (name) => {
      const { way, stays, gesture, app } = cases[name];
      const its = await site();
      const win = make();
      const { webContents } = win;
      try {
        await win.loadURL(`${its.origin}/quick?first`);
        const active = await webContents.executeJavaScript(`addEventListener('beforeunload', (event) => {
          navigator.sendBeacon('/said/beforeunload'); ${stays ? `event.preventDefault(); event.returnValue = 'stay';` : ''} });
          navigator.userActivation.hasBeenActive`, gesture);
        const events = [];
        const say = (what) => { if (events.length < 24) events.push(what); };
        for (const one of ['close', 'closed']) win.on(one, () => say(one));
        for (const one of ['did-start-navigation', 'did-navigate', 'did-fail-load', 'destroyed']) webContents.on(one, () => say(one));
        if (app !== 'has no listener') webContents.on('will-prevent-unload', (event) => { say('will-prevent-unload'); if (app === 'lets it go') event.preventDefault(); });
        const load = ways[way](win, `${its.origin}/quick?second`);
        const how = load ? await outcome(load, 1500) : 'no promise';
        if (!load) await wait(1500);
        const gone = win.isDestroyed();
        return JSON.parse(JSON.stringify({ 'the page had a gesture': active, 'beforeunload came': its.said.length, its: how, events,
          'the window is there': !gone, 'it is at': gone ? 'none' : webContents.getURL() }).split(its.origin).join('SITE'));
      } finally {
        if (!win.isDestroyed()) win.destroy();
      }
    }, { atOnce: 4, ms: 7000 });
    r.control('a page that lets it go is closed', (got['close: the page lets it go'] || {})['the window is there'], false);
  },

  async 'open-throws'(r) {
    await opened(r, { 'it throws': () => { throw new Error('the handler failed'); } });
  },

  async 'open-no-action'(r) {
    await opened(r, { 'it gives undefined': () => undefined, 'it gives null': () => null, 'it gives {}': () => ({}),
      'it gives an unknown action': () => ({ action: 'maybe' }) });
  },

  // Each link by a click as a person's, by the page's own click(), and by that during a gesture.
  async 'link-clicks'(r) {
    const links = { '_blank': { target: '_blank' }, '_blank, noopener': { target: '_blank', rel: 'noopener' }, '_blank, opener': { target: '_blank', rel: 'opener' },
      'a name': { target: 'other' }, 'a name, noopener': { target: 'other', rel: 'noopener' }, 'no target, noopener': { rel: 'noopener' } };
    const cases = {};
    for (const link of Object.keys(links)) for (const how of ['sendInputEvent', 'click()', 'click() with a gesture']) cases[`${link}: ${how}`] = [links[link], how];
    const got = await r.cases(Object.keys(cases), async (name) => {
      const [link, how] = cases[name];
      const its = await site();
      const [win, asked, made] = [make(), [], []];
      const { webContents } = win;
      try {
        await win.loadURL(`${its.origin}/quick`);
        webContents.on('did-create-window', (one) => { made.push(one); });
        webContents.setWindowOpenHandler((details) => { asked.push(details); return { action: 'allow', overrideBrowserWindowOptions: { show: false } }; });
        const plainly = (code) => webContents.executeJavaScript(code, false);
        await plainly(`(() => {
          window.clicks = [];
          document.addEventListener('click', (event) => { clicks.push(event.isTrusted); navigator.sendBeacon('/said/click'); });
          const a = window.link = document.createElement('a');
          Object.assign(a, ${JSON.stringify(link)}, { href: '/quick?child', textContent: 'link' });
          Object.assign(a.style, { position: 'fixed', left: '0', top: '0', width: '100%', height: '100%', display: 'block' });
          document.body.appendChild(a);
        })()`);
        const active = await plainly('navigator.userActivation.hasBeenActive');
        const press = () => {
          for (const type of ['mouseMove', 'mouseDown', 'mouseUp']) webContents.sendInputEvent({ type, x: 100, y: 100, ...(type === 'mouseMove' ? {} : { button: 'left', clickCount: 1 }) });
        };
        let shown = false;
        if (how === 'sendInputEvent') {
          await wait(200);
          press();
          await until('the click', () => its.said.length, 1000).catch(() => {});
          // A hidden window may take no input at all.
          if (!its.said.length) { shown = true; win.showInactive(); await wait(500); press(); }
        } else await webContents.executeJavaScript('void link.click()', how !== 'click()');
        await until('the handler or a window', () => asked.length || made.length, 1200).catch(() => {});
        await wait(500);
        const child = made[0] && !made[0].isDestroyed() ? await Promise.race([wait(1000).then(() => 'no answer'),
          made[0].webContents.executeJavaScript('({ opener: !!window.opener, name: window.name, at: location.href })')]) : 'no window';
        return JSON.parse(JSON.stringify({ asked, 'windows made': made.length, child, 'the window had to be shown': shown, 'a gesture before it': active,
          'the opener is at': webContents.getURL(), 'clicks, and if trusted': webContents.getURL().endsWith('?child') ? 'the page is gone' : await plainly('clicks'), 'clicks heard': its.said.length }).split(its.origin).join('SITE'));
      } finally {
        for (const one of [...made, win]) if (!one.isDestroyed()) one.destroy();
      }
    }, { atOnce: 3 });
    const one = got['_blank: sendInputEvent'] || {};
    r.control('a click as a person\'s reaches the link', one['clicks, and if trusted'], [true]);
  },
});
