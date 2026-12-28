'use strict';
// spec: ../test_flows.py -- as much of Electron and of a page as the fixtures' own flows need, on Node's vm, so that a slip
//       in a fixture is found without an Electron. What it answers was written here: it is no evidence of what Electron or
//       WebKit does. It protects what the classes promise, as far as each window's preferences ask, so that a flow can be
//       seen to notice a protection that is gone. For the questions it only has to run
const { EventEmitter } = require('events');
const fs = require('fs');
const { socketPath } = require('./local');
const http = require('http');
const https = require('https');
const Module = require('module');
const path = require('path');
const vm = require('vm');

const { fileURLToPath, pathToFileURL } = require('url');

// spec: ../test_flows.py -- faults to plant, by name: what a runtime could get wrong and a fixture must notice; and what
//       genuine Electron does otherwise than our design
const FAULTS = new Set((process.env.STAND_IN_FAULTS || '').split(',').filter(Boolean));
let strayed = false;
const VERSION = process.env.STAND_IN_VERSION || '44.12.2';
const APP = path.resolve(process.argv.slice(2).find((a) => !a.startsWith('-')));
Object.defineProperty(process.versions, 'electron', { value: VERSION });
process.execPath = path.join(__dirname, 'electron.sh');

let data = null;
const stores = {};
const secureHost = (host) => host === '127.0.0.1' || host === 'localhost';
const cloned = (v) => {
  try {
    return structuredClone(v);
  } catch (e) {
    throw new Error('An object could not be cloned.');
  }
};

// ---- the app's side

const switches = new Set();
let sandboxAll = false;
let ready = false;
setImmediate(() => { ready = true; app.emit('ready', {}); });
const app = Object.assign(new EventEmitter(), {
  setPath: (_name, to) => { data = to; },
  isReady: () => ready,
  whenReady: () => new Promise((resolve) => { setImmediate(resolve); }),
  quit() {
    let stopped = false;
    app.emit('before-quit', { preventDefault: () => { stopped = true; } });
    if (stopped) return;
    app.emit('will-quit', {});
    app.emit('quit', {}, process.exitCode || 0);
    process.exit();
  },
  exit: (status) => process.exit(status),
  enableSandbox: () => { sandboxAll = true; },
  isPackaged: false,
  commandLine: { appendSwitch: (name) => switches.add(name), appendArgument() {}, hasSwitch: (name) => switches.has(name) },
});
// It shows nothing: a box that waits is answered at once.
const dialog = {
  showMessageBoxSync: () => 0,
  showMessageBox: ({ signal }) => new Promise((resolve) => { signal.addEventListener('abort', () => resolve({ response: 0 })); }),
};

// Each window's preferences with what it left out.
function whole(given) {
  const prefs = Object.fromEntries(Object.entries(given || {}).filter(([, v]) => v !== undefined && v !== null));
  const node = prefs.nodeIntegration || prefs.nodeIntegrationInWorker;
  if (FAULTS.has('plugins') && prefs.plugins === undefined) prefs.plugins = true;
  const all = { contextIsolation: true, sandbox: !node, webSecurity: true, ...prefs };
  if (sandboxAll) all.sandbox = true;
  if (switches.has('disable-web-security')) all.webSecurity = false;
  if (FAULTS.has('no-sandbox-default') && prefs.sandbox === undefined) all.sandbox = false;
  return { allowRunningInsecureContent: !all.webSecurity, ...all };
}

const handlers = new Map();
const ipcMain = Object.assign(new EventEmitter(), {
  handle(channel, f) {
    if (handlers.has(channel)) throw new Error(`Attempted to register a second handler for '${channel}'`);
    handlers.set(channel, f);
  },
});

function protocolOf() {
  const all = new Map();
  const taken = new Map();
  return {
    all,
    handle: (name, f) => { if (all.has(name)) throw new Error('Failed to register protocol'); all.set(name, f); },
    unhandle: (name) => { if (!all.delete(name)) throw new Error('Failed to unhandle protocol'); },
    isProtocolHandled: (name) => all.has(name),
    registerStringProtocol: (name, f) => {
      if (all.has(name)) return false;
      all.set(name, async (request) => new Response(await new Promise((resolve) => { f(request, (got) => resolve(got.data)); })));
      return true;
    },
    registerSchemesAsPrivileged() {},
    interceptStringProtocol: (name, f) => { taken.set(name, f); return true; },
    isProtocolRegistered: (name) => all.has(name),
    isProtocolIntercepted: (name) => taken.has(name),
    unregisterProtocol: (name) => all.delete(name),
    uninterceptProtocol: (name) => taken.delete(name),
  };
}

function fromPartition(name) {
  if (stores[name]) return stores[name];
  const file = name === '' && data && path.join(data, 'store.json');
  const kept = file && fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')) : { cookies: {}, local: {}, database: {} };
  // The directory comes with what is kept in it.
  const save = () => { if (place) fs.mkdirSync(place, { recursive: true }); if (file) fs.writeFileSync(file, JSON.stringify(kept)); };
  const watch = new EventEmitter();
  const marks = {};
  // A session whose first use takes a while, and events that come after their call has settled.
  let opening = null;
  const opened = async () => { if (FAULTS.has('slow-cookies')) await (opening = opening || new Promise((resolve) => { setTimeout(resolve, 900); })); };
  const late = FAULTS.has('late-changed') ? 1000 : FAULTS.has('slow-cookies') ? 5 : 0;
  const changed = (...what) => { if (late) setTimeout(() => watch.emit('changed', {}, ...what), late); else watch.emit('changed', {}, ...what); };
  const persistent = name.startsWith('persist:') && data;
  // As a disk that ignores case has it.
  const place = persistent ? path.join(data, 'Partitions', encodeURIComponent(name.slice(8).toLowerCase().normalize('NFC'))) : null;
  const ses = Object.assign(new EventEmitter(), {
    storagePath: place, protocol: protocolOf(),
    kept, watch, preloads: [], asks: null, checks: null, verify: null,
    cookies: {
      flushStore: async () => save(),
      on: (event, f) => watch.on(event, f),
      set: async ({ url, name: k, value, httpOnly = false, expirationDate }) => {
        await opened();
        const at = new URL(url).hostname;
        const all = kept.cookies[at] = kept.cookies[at] || {};
        if (expirationDate < Date.now() / 1000) {
          if (k in all) { delete all[k]; changed({ name: k, value }, 'expired-overwrite', true); }
          return;
        }
        all[k] = value;
        marks[k] = { httpOnly, session: !expirationDate, expirationDate };
        changed({ name: k, value }, 'explicit', false);
      },
      remove: async (url, k) => { await opened(); const all = kept.cookies[new URL(url).hostname] || {}; if (!(k in all)) return; delete all[k]; changed({ name: k, value: '' }, 'explicit', true); },
      get: async ({ name: k }) => (await opened(), Object.values(kept.cookies)).flatMap((all) => Object.entries(all)).filter(([n]) => !k || n === k).map(([name, value]) => ({ name, value, ...marks[name] })),
    },
    flushStorageData: save,
    ...(parseInt(VERSION, 10) >= 35 ? { registerPreloadScript: ({ filePath }) => { ses.preloads.push(filePath); } }
      : { setPreloads: (files) => { ses.preloads = files; } }),
    setPermissionRequestHandler: (f) => { ses.asks = f; },
    setPermissionCheckHandler: (f) => { ses.checks = f; },
    setCertificateVerifyProc: (f) => { ses.verify = f; },
  });
  stores[name] = ses;
  return ses;
}
const protocol = new Proxy({}, { get: (_t, name) => fromPartition('').protocol[name] });
const session = { fromPartition, get defaultSession() { return fromPartition(''); } };

// What a page or a server sets: a name and a value, or an end.
function writeCookie({ kept, watch }, at, text) {
  const [, k, v] = /^([^=]*)=([^;]*)/.exec(text);
  const over = /max-age=0/i.test(text);
  const all = kept.cookies[at] = kept.cookies[at] || {};
  if (over) delete all[k]; else all[k] = v;
  watch.emit('changed', {}, { name: k, value: v }, over ? 'expired' : 'explicit', over);
}

// {status, headers, body}, or an exception
async function load(url, ses) {
  const own = ses.protocol && ses.protocol.all.get(new URL(url).protocol.slice(0, -1));
  if (own) return { status: 200, headers: {}, body: Buffer.from(await (await own({ url })).arrayBuffer()) };
  if (url.startsWith('file:')) return { status: 200, headers: {}, body: fs.readFileSync(fileURLToPath(url)) };
  return new Promise((resolve, reject) => {
    const get = url.startsWith('https:') ? https.get : http.get;
    get(url, { socketPath: socketPath(url), rejectUnauthorized: !ses.verify, agent: false }, (response) => {
      const parts = [];
      response.on('data', (d) => parts.push(d));
      for (const text of (ses.watch && response.headers['set-cookie']) || []) writeCookie(ses, new URL(url).hostname, text);
      response.on('end', () => resolve({ status: response.statusCode, headers: response.headers, body: Buffer.concat(parts) }));
    }).on('error', reject);
  });
}

// ---- contextBridge's copies: `to` is a realm's own constructors

const REALM = `({ Array, Object, Promise, Error, Uint8Array, wrap: (f) => (...values) => f(...values) })`;
function copy(value, to, back) {
  if (typeof value === 'function') return to.wrap((...values) => copy(value(...values.map((v) => copy(v, back, to))), to, back));
  if (typeof value !== 'object' || value === null) return value;
  const tag = Object.prototype.toString.call(value).slice(8, -1);
  if (tag === 'Promise') {
    return new to.Promise((resolve, reject) => { value.then((v) => resolve(copy(v, to, back)), (e) => reject(copy(e, to, back))); });
  }
  if (tag === 'Error') return new to.Error(value.message);
  if (tag === 'Array') return to.Array.from(value, (v) => copy(v, to, back));
  if (tag === 'Uint8Array') return new to.Uint8Array(value);
  if (tag !== 'Object') return value;
  const made = new to.Object();
  for (const [k, v] of Object.entries(value)) {
    if (v !== value) Object.defineProperty(made, k, { value: copy(v, to, back), enumerable: true, configurable: true, writable: true });
  }
  return made;
}

// ---- a document

class Page extends EventEmitter {
  constructor({ url, prefs, ses, contents, opener = null, parent = null, policy = '' }) {
    super();
    Object.assign(this, { url, prefs, ses, contents, opener, parent, isolated: prefs.contextIsolation !== false });
    this.setMaxListeners(0);
    this.waiting = new Map();
    this.window = vm.createContext({}, { codeGeneration: { strings: !policy, wasm: false } });
    this.realm = vm.runInContext(REALM, this.window);
    this.document = this.makeDocument();
    this.fill(this.window);
    this.frames = [];
    Object.defineProperty(this.window, 'frames', { get: () => this.frames.map((f) => f.window), configurable: true });
    this.window.opener = opener;
    const go = (to) => { contents.loadURL(new URL(to, url).href); };
    this.window.location = Object.create(null, {
      href: { get: () => url, set: go }, protocol: { get: () => new URL(url).protocol } });
    this.ownFill();
  }

  get origin() { return this.url.startsWith('http') ? new URL(this.url).origin : this.opener || this.parent ? this.url : 'null'; }
  get secure() { return this.url.startsWith('https:') || secureHost(new URL(this.url).hostname) || this.url.startsWith('file:'); }

  makeDocument() {
    const page = this;
    const host = () => new URL(page.url).hostname;
    const body = { appendChild: (e) => page.append(e), textContent: '' };
    const document = {
      title: '', readyState: 'loading', characterSet: 'windows-1252', visibilityState: 'hidden', queryCommandSupported: () => !!page.prefs.enableDeprecatedPaste, body, head: body, documentElement: { outerHTML: '' }, styleSheets: [], all: undefined,
      createElement: (tag) => page.element(tag),
      querySelector: () => page.picked,
      addEventListener: (name, f) => page.on(name, f),
      get cookie() { return Object.entries(page.ses.kept.cookies[host()] || {}).map(([k, v]) => `${k}=${v}`).join('; '); },
      set cookie(text) { writeCookie(page.ses, host(), text); },
    };
    return document;
  }

  element(tag) {
    const e = { tag, style: {}, getBoundingClientRect: () => ({ height: this.prefs.minimumFontSize || 2 }), remove: () => { e.gone = true; }, files: [], sheet: {} };
    if (tag === 'iframe') {
      const frame = new Page({ url: 'about:blank', prefs: this.prefs, ses: this.ses, contents: this.contents, parent: this });
      Object.assign(e, { contentWindow: frame.window });
    }
    if (tag === 'canvas') {
      let drawn = null;
      e.getContext = (kind) => (kind === 'webgl' && this.prefs.webgl === false ? null : { drawImage: (i) => { drawn = i; }, getImageData: () => {
        if (drawn.tainted) throw Object.assign(new Error('tainted'), { name: 'SecurityError' });
        return { data: [0, 0, 0, 0] };
      } });
    }
    if (tag === 'webview' && this.prefs.webviewTag) {
      e[Symbol.toStringTag] = 'WebView';
      e.setAttribute = (k, v) => { e[k] = v; };
    }
    if (tag === 'a') {
      e.dispatchEvent = () => { this.contents.opens(this, e.href, '', '', 'link'); };
      e.click = (isTrusted = false) => {
        this.emit('click', { isTrusted });
        const to = new URL(e.href, this.url).href;
        if (e.target) this.contents.opens(this, to, '', e.target, 'target', /noopener/.test(e.rel) || e.target === '_blank' && e.rel !== 'opener');
        else this.contents.loadURL(to);
      };
    }
    return e;
  }

  append(e) {
    if (e.tag === 'a') this.link = e;
    if (e.tag === 'webview') this.contents.attach(e);
    else if (e.src) this.fetchFor(e);
    return e;
  }

  async fetchFor(e) {
    const url = new URL(e.src, this.url).href;
    try {
      if (e.tag !== 'img') this.allowed(url);
      const got = await load(url, this.ses);
      const foreign = new URL(url).origin !== this.origin && this.prefs.webSecurity !== false;
      if (e.tag === 'script') vm.runInContext(got.body.toString(), this.window);
      if (e.tag === 'iframe') e.contentDocument = foreign ? null : { body: { textContent: got.body.toString() } };
      e.tainted = foreign;
      if (e.onload) e.onload();
    } catch (error) {
      if (e.onerror) e.onerror(error);
    }
  }

  allowed(url) {
    const to = new URL(url);
    if (this.url.startsWith('https:') && to.protocol === 'http:' && !secureHost(to.hostname) && !this.prefs.allowRunningInsecureContent) {
      throw new TypeError('mixed content');
    }
  }

  async read(url, { mode } = {}) {
    const at = new URL(url, this.url).href;
    this.allowed(at);
    const got = await load(at, this.ses);
    const foreign = new URL(at).origin !== this.origin && got.headers['access-control-allow-origin'] !== '*'
      && this.prefs.webSecurity !== false;
    if (foreign && mode !== 'no-cors') throw new TypeError('Failed to fetch');
    return { status: got.status, statusText: '', ok: true, type: 'basic', url: at, headers: [],
      text: async () => (foreign ? '' : got.body.toString()) };
  }

  // What the page's window and the preload's both have.
  fill(window) {
    const page = this;
    Object.assign(window, {
      document: this.document, console, clearTimeout, performance, URL, Blob, File, DOMException, structuredClone,
      setTimeout: (f, ms) => setTimeout(() => {
        try {
          f();
        } catch (e) {
          if (!page.emit('error', { message: e.message })) throw e;
        }
      }, ms),
      addEventListener: (name, f) => this.on(name, f),
      getComputedStyle: (e) => ({ color: '', marginTop: '', fontSize: e && e.tag === 'pre' ? '13px' : '16px',
        resize: page.prefs.textAreasAreResizable === false ? 'none' : 'both' }),
      crypto: this.secure ? crypto : {},
      isSecureContext: this.secure,
    });
    window.window = window;
    window.self = window;
    return page;
  }

  // What only the page's has. The preload's would have most of it too.
  ownFill() {
    const page = this;
    const own = { ...this.ses.kept.local[this.origin] };
    this.ses.kept.local[this.origin] = own;
    const later = (request, value) => { request.result = value; setImmediate(() => request.onsuccess && request.onsuccess()); return request; };
    const database = this.ses.kept.database;
    const local = () => (page.ses.kept.local[page.origin] = page.ses.kept.local[page.origin] || {});
    // As the fixture reads it: the text is in the event at 44, and the third value at 28.
    const say = (level) => (message) => { if (!FAULTS.has('silent-page')) this.contents.emit('console-message', ...(parseInt(VERSION, 10) >= 35 ? [{ message }] : [{}, level, message])); };
    Object.assign(this.window, {
      console: { log: say(1), warn: say(2), error: say(3) },
      origin: this.origin, Notification: { requestPermission: () => this.permission('notifications') },
      open: (url, _name, features) => this.contents.opens(this, url && new URL(url, this.url).href, features || ''),
      MouseEvent: class {},
      prompt: () => { throw new Error('prompt() is not supported.'); },
      fetch: (url, options) => this.read(url, options),
      localStorage: { getItem: (k) => (k in local() ? local()[k] : null), setItem: (k, v) => { local()[k] = v; } },
      navigator: {
        sendBeacon: (to) => {
          const url = new URL(to, this.url);
          http.request(url, { socketPath: socketPath(url), method: 'POST' }).on('error', () => {}).end();
          return true;
        },
        userActivation: { hasBeenActive: false },
        plugins: this.prefs.plugins ? [1] : [],
        permissions: { query: async ({ name }) => ({ state: (page.ses.checks ? page.ses.checks() : FAULTS.has('grants')) ? 'granted' : 'prompt', name }) },
        geolocation: { getCurrentPosition: (yes, no) => this.permission('geolocation').then((how) => {
          if (how === 'granted') yes({});
          else if (page.ses.asks || !FAULTS.has('silent-position')) no({ code: !page.ses.asks && FAULTS.has('no-position') ? 2 : 1 });
        }) },
      },
      indexedDB: { open: () => {
        const fresh = !database[page.origin];
        const rows = database[page.origin] = database[page.origin] || {};
        const request = { result: {
          createObjectStore() {}, close() {},
          transaction() {
            const t = { objectStore: () => ({
              put: (v, k) => { rows[k] = v; return {}; }, get: (k) => ({ result: rows[k] }) }) };
            setImmediate(() => t.oncomplete());
            return t;
          } } };
        setImmediate(() => { if (fresh) request.onupgradeneeded(); later(request, request.result); });
        return request;
      } },
    });
    if (this.prefs.webviewTag) this.window.WebView = class WebView {};
    if (this.prefs.nodeIntegration && !this.isolated && !this.prefs.sandbox) {
      const electron = this.renderer();
      Object.assign(this.window, { require: (name) => (name === 'electron' ? electron : require(name)), process, Buffer, module: {} });
    }
    this.window.Image = function Image() {
      const image = page.element('img');
      Object.defineProperty(image, 'src', { set(url) {
        Object.defineProperty(image, 'src', { value: url });
        page.fetchFor(image);
      }, configurable: true });
      return image;
    };
    this.window.XMLHttpRequest = class {
      open(_method, url) { this.url = url; }
      send() { page.read(this.url).then(async (r) => { this.responseText = await r.text(); this.onload(); }, () => this.onerror()); }
    };
  }

  permission(name) {
    return new Promise((resolve) => {
      if (this.ses.asks) this.ses.asks(this.contents, name, (yes) => resolve(yes ? 'granted' : 'denied'));
      else resolve(FAULTS.has('grants') || FAULTS.has(`grants-${name}`) ? 'granted' : 'denied');
    });
  }

  // ---- the preload's side

  renderer() {
    this.electron = this.electron || this.electronOfPage();
    return this.electron;
  }

  electronOfPage() {
    const event = { sender: null };
    const ask = (channel, values, returns) => {
      if (typeof channel !== 'string') throw new TypeError('channel');
      let value;
      const main = { sender: this.contents, senderFrame: this.parent ? this.frame : this.contents.mainFrame, reply: (...sent) => this.contents.send(...sent), set returnValue(v) { value = cloned(v); }, get returnValue() { return value; } };
      ipcMain.emit(channel, main, ...values.map(cloned));
      return returns ? value : undefined;
    };
    this.ipc = Object.assign(new EventEmitter(), {
      send: (channel, ...values) => ask(channel, values),
      sendSync: (channel, ...values) => ask(channel, values, true),
      invoke: (channel, ...values) => new Promise((resolve, reject) => {
        const sent = values.map(cloned);
        const number = this.calls = (this.calls || 0) + 1;
        this.waiting.set(number, { resolve, reject });
        const deliver = (how, what) => {
          const page = FAULTS.has('reply-by-number') ? this.contents.page : this;
          const one = page.waiting.get(number);
          page.waiting.delete(number);
          if (one) one[how](what);
        };
        (async () => {
          const f = handlers.get(channel);
          if (!f) throw new Error(`No handler registered for '${channel}'`);
          return cloned(await f({ sender: this.contents }, ...sent));
        })().then((v) => deliver('resolve', v), (e) => deliver('reject', new Error(`Error invoking remote method '${channel}': ${e}`)));
      }),
    });
    this.tell = (channel, ...values) => { this.ipc.emit(channel, event, ...values.map(cloned)); };
    const expose = (key, value) => {
      if (!this.isolated) throw new Error('contextBridge API can only be used when contextIsolation is enabled');
      if (key in this.window) throw new Error(`Cannot bind an API on top of an existing property on the window object`);
      this.window[key] = copy(value, this.realm, this.preloadRealm);
    };
    const webFrame = {
      executeJavaScript: async (code) => vm.runInContext(code, this.window),
      executeJavaScriptInIsolatedWorld: async () => 'nothing',
      insertCSS: () => 'key', removeInsertedCSS() {}, setZoomLevel() {}, setZoomFactor() {}, getZoomLevel: () => 0, getZoomFactor: () => 1,
      getWebPreference: (name) => this.prefs[name],
    };
    return { contextBridge: { exposeInMainWorld: expose }, ipcRenderer: this.ipc, webFrame,
      webUtils: { getPathForFile: () => '' }, crashReporter: { addExtraParameter() {} } };
  }

  preload(files) {
    if (!files.length) return;
    const electron = this.renderer();
    const world = this.isolated ? this.fill(vm.createContext({})) && this.lastWorld : this.window;
    this.preloadRealm = vm.runInContext(REALM, world);
    if (this.isolated) Object.assign(world, { location: this.window.location, fetch: (url, options) => this.read(url, options) });
    const modules = { electron, events: require('events'), timers: require('timers'), url: require('url'), ...(this.prefs.sandbox ? {} : { fs }) };
    const own = { argv: process.argv, pid: process.pid, execPath: process.execPath, type: 'renderer', versions: process.versions, sandboxed: this.prefs.sandbox,
      contextIsolated: this.isolated, isMainFrame: !this.parent };
    for (const file of files) {
      const text = fs.readFileSync(file, 'utf8');
      try {
        vm.runInContext(`(function (require, process, Buffer, global) {${text}\n})`, world, { filename: file })((name) => {
          if (!(name in modules)) throw new Error(`module not found: ${name}`);
          return modules[name];
        }, own, Buffer, world);
      } catch (e) {
        this.contents.emit('preload-error', {}, file, e);
      }
    }
  }

  async start(text) {
    // spec: Electron 44.12.2's electron_sandboxed_renderer_client.cc runs no preload in a document that was never committed
    const never = this.url === 'about:blank' && parseInt(VERSION, 10) >= 44 && this.prefs.sandbox !== false;
    if (!never) this.preload(this.preloads());
    const title = /<title>(.*?)<\/title>/.exec(text);
    if (title) this.document.title = title[1];
    const body = /<body>([^<]*)<\/body>/.exec(text);
    if (body) this.document.body.textContent = body[1];
    for (const [, code] of text.matchAll(/<script>(.*?)<\/script>/g)) vm.runInContext(code, this.window);
    if (this.prefs.javascript !== false) for (const [, src] of text.matchAll(/<script src=["'](.*?)["']>/g)) {
      const got = await load(new URL(src, this.url.startsWith('about:') ? this.parent.url : this.url).href, this.ses);
      vm.runInContext(got.body.toString(), this.window);
    }
    for (const [, src] of text.matchAll(/<script async src="(.*?)">/g)) await load(new URL(src, this.url).href, this.ses);
    for (const [, how, what] of text.matchAll(/<iframe (src|srcdoc)="(.*?)">/g)) {
      const inner = how === 'src' ? '' : what.replace(/&lt;/g, '<').replace(/&gt;/g, '>');
      const url = how === 'src' ? new URL(what, this.url).href : 'about:srcdoc';
      const frame = new Page({ url, prefs: this.prefs, ses: this.ses, contents: this.contents, parent: this });
      this.frames.push(frame);
      await frame.start(inner || (await load(url, this.ses)).body.toString());
    }
    for (const [, src] of text.matchAll(/<img src=["'](.*?)["']>/g)) await load(new URL(src, this.url).href, this.ses);
    this.document.readyState = 'complete';
    this.emit('DOMContentLoaded');
    this.emit('load');
  }

  preloads() {
    if (this.parent && !this.prefs.nodeIntegrationInSubFrames) return [];
    return this.ses.preloads.concat(path.isAbsolute(this.prefs.preload || '') ? this.prefs.preload : []);
  }
}
// Fills a new world, and remembers it: the page's own fill gives the page back.
const { fill } = Page.prototype;
Page.prototype.fill = function filled(window) { this.lastWorld = window; return fill.call(this, window); };

// ---- a window

let contents = 0;
class Contents extends EventEmitter {
  constructor(prefs, ses) {
    super();
    this.given = prefs;
    this.prefs = whole(prefs);
    this.ses = ses || prefs.session || fromPartition(prefs.partition || '');
    this.id = contents += 1;
    this.loading = false;
    this.debugger = { attach() {}, detach() {}, sendCommand: async (name, { files } = {}) => {
      if (files) this.page.picked = { files: files.map((f) => new File([fs.readFileSync(f)], path.basename(f))) };
      return { root: { nodeId: 1 }, nodeId: 2 };
    } };
  }
  get session() { return this.ses; }
  getLastWebPreferences() { return this.given; }
  stop() {}
  attach(e) {
    // Late enough to come while the next guest waits for its own.
    const late = FAULTS.has('late-hook') && e.preload ? { 'file:///a%zzb.js': 1700, 'file:///a/../b/./c.js': 400 }[e.preload] : 0;
    if (late) setTimeout(() => this.attachNow(e), late); else this.attachNow(e);
  }
  attachNow(e) {
    const given = { nodeIntegration: 'nodeintegration' in e, partition: e.partition, ...(e.preload ? { preload: e.preload } : {}) };
    let stopped = false;
    this.emit('will-attach-webview', { preventDefault: () => { stopped = true; } }, given, { src: e.src });
    if (stopped) return;
    const guest = new Contents(given);
    guest.loadURL(e.src);
    this.emit('did-attach-webview', {}, guest);
  }
  // false: the page stays.
  leave() {
    if (!this.page) return true;
    let stays = false;
    this.page.emit('beforeunload', { preventDefault: () => { stays = true; } });
    if (stays) this.emit('will-prevent-unload', { preventDefault: () => { stays = false; } });
    if (stays) return false;
    for (const name of ['pagehide', 'visibilitychange', 'unload']) this.page.emit(name);
    return true;
  }
  async loadURL(url, opener = null) {
    if (!URL.canParse(url)) throw Object.assign(new Error(`ERR_INVALID_URL (-300) loading '${url}'`), { code: 'ERR_INVALID_URL', errno: -300 });
    if (FAULTS.has('stray-exception') && this.given.partition === 'memory') setTimeout(() => { throw new Error('a stray one'); }, 0);
    if (FAULTS.has('stray-exception') && this.given.partition === 'memory' || FAULTS.has('stuck-page') && this.given.partition === 'memory') await new Promise(() => {});
    if (!this.leave()) await new Promise(() => {});
    this.loading = true;
    const make = (policy) => { this.page = new Page({ url, prefs: this.prefs, ses: this.ses, contents: this, opener, policy }); };
    // A child's window must be there before its text is.
    if (opener) make('');
    const got = url === 'about:blank' ? { headers: {}, body: '' } : await load(url, this.ses);
    if (!opener) make(got.headers['content-security-policy']);
    this.emit('did-navigate', {}, url);
    await this.page.start(got.body.toString());
    this.emit('dom-ready');
    if (opener && !FAULTS.has('silent-finish') && !(url === 'about:blank' && FAULTS.has('silent-blank')))
      this.emit('did-finish-load');
    if (!FAULTS.has('late-stop')) this.loading = false;
    else setTimeout(() => { this.loading = false; this.emit('did-stop-loading', {}, url); }, 80);
  }
  get mainFrame() {
    const contents = this;
    this.frame = this.frame || { get url() { return contents.page ? contents.page.url : ''; }, executeJavaScript: (code) => this.executeJavaScript(code), send: (...sent) => this.send(...sent) };
    return this.frame;
  }
  isOffscreen() { return !!this.prefs.offscreen; }
  downloadURL(url) {
    const item = Object.assign(new EventEmitter(), { state: 'progressing', paused: false, pause: () => { item.paused = true; }, resume: () => { item.paused = false; },
      cancel: () => { item.state = 'cancelled'; setImmediate(() => item.emit('done', {}, item.state)); }, isPaused: () => item.paused, canResume: () => { if (FAULTS.has('throwing-item')) throw new Error('a stray one'); return true; },
      getState: () => item.state, getReceivedBytes: () => 0, getTotalBytes: () => 0, setSavePath: (to) => { item.to = to; } });
    if (FAULTS.has('stray-beside') && !strayed) { strayed = true; setTimeout(() => { throw new Error('a stray one'); }, 0); }
    load(url, this.ses).then((got) => {
      let stopped = false;
      this.ses.emit('will-download', { preventDefault: () => { stopped = true; } }, item, this);
      const go = () => {
        if (stopped || item.state !== 'progressing') return;
        if (item.paused) { setTimeout(go, 50); return; }
        fs.writeFileSync(item.to, got.body);
        item.state = 'completed';
        item.emit('done', {}, item.state);
      };
      setImmediate(go);
    });
  }
  reload() { if (this.page) this.loadURL(this.page.url); }
  getURL() { return this.page ? this.page.url : ''; }
  isLoading() { return this.loading; }
  isDestroyed() { return !!this.gone; }
  send(channel, ...values) { if (this.page.tell) this.page.tell(channel, ...values); }
  async insertCSS() { return 'key'; }
  async executeJavaScript(code, gesture) { if (gesture && this.page.window.navigator) this.page.window.navigator.userActivation.hasBeenActive = true; return cloned(await vm.runInContext(code, this.page.window)); }
  setWindowOpenHandler(f) { this.opensBy = f; }
  sendInputEvent({ type }) {
    if (type !== 'mouseUp' || FAULTS.has('deaf-hidden') && !this.shown) return;
    setTimeout(() => { if (this.page.link && !this.gone) this.page.link.click(true); }, FAULTS.has('late-hidden') && !this.shown ? 1300 : 0);
  }
  opens(page, url, features, frameName, how = 'open', alone = false) {
    let said;
    try {
      said = this.opensBy({ url, frameName: frameName || '', features, disposition: { open: 'new-window', link: 'background-tab', target: 'foreground-tab' }[how] });
    } catch (e) {
      setImmediate(() => { throw e; });
      return null;
    }
    if (!said || said.action !== 'allow') {
      if (!said || said.action !== 'deny') console.error('no action');
      return null;
    }
    const own = said.overrideBrowserWindowOptions || {};
    const asked = Object.fromEntries([...features.matchAll(/(contextIsolation|nodeIntegration|webviewTag)=(yes|no)/g)].map(([, k, v]) => [k, v === 'yes']));
    // What the opener lacks the page can't ask for.
    if (this.prefs.contextIsolation) asked.contextIsolation = true;
    for (const name of ['nodeIntegration', 'webviewTag']) if (!this.prefs[name]) asked[name] = false;
    const options = { ...own, webPreferences: { ...asked, ...(this.prefs.sandbox ? { sandbox: true } : {}), ...own.webPreferences } };
    if (options.webPreferences.webviewTag && !FAULTS.has('webview-popup')) return null;
    if (!url && FAULTS.has('null-child')) return null;
    if (!url && FAULTS.has('throwing-child')) throw new Error('no child');
    const its = how === 'link' && parseInt(VERSION, 10) < 44;
    let ses = FAULTS.has('child-store') && !its ? this.ses : null;
    if (options.webPreferences.partition === 'other') {
      if (FAULTS.has('throwing-other')) throw new Error('no child');
      if (FAULTS.has('child-database')) ses = { ...this.ses, kept: { cookies: {}, local: {}, database: this.ses.kept.database } };
    }
    const win = new BrowserWindow(options, ses);
    win.webContents.loadURL(url || 'about:blank', alone ? null : page.window);
    this.emit('did-create-window', win);
    // Until its page is there a real one has the first empty document: this gives the page's window at once.
    return alone ? null : win.webContents.page.window;
  }
}

class BrowserWindow extends EventEmitter {
  constructor({ webPreferences = {} }, ses) {
    super();
    this.webContents = new Contents(webPreferences, ses);
    app.emit('web-contents-created', {}, this.webContents);
    app.emit('browser-window-created', {}, this);
  }
  loadURL(url) { return this.webContents.loadURL(url); }
  loadFile(file) { return this.webContents.loadURL(pathToFileURL(file).href); }
  destroy() { this.webContents.gone = true; }
  showInactive() { this.webContents.shown = true; }
  close() { this.emit('close', {}); if (this.webContents.leave()) { this.destroy(); this.emit('closed'); } }
  isDestroyed() { return this.webContents.isDestroyed(); }
}

process.getSystemVersion = () => '0';
const real = Module._load;
Module._load = (name, ...rest) => (name === 'electron' ? { app, BrowserWindow, dialog, ipcMain, protocol, session } : real(name, ...rest));
const { main } = JSON.parse(fs.readFileSync(path.join(APP, 'package.json'), 'utf8'));
if (main.endsWith('.mjs')) import(pathToFileURL(path.join(APP, main)).href); else require(path.join(APP, main));
