'use strict';
// Stands in for one WKWebView with its three worlds, and for the host behind it. Each world is a vm context with its own
// built-ins and its own wrappers of one shared document, as WKContentWorld gives them. It shows what the scripts do, not
// what WebKit does: every claim about WebKit itself is run B's.
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const JS = path.resolve(__dirname, '../../runtime/js');
const read = (name) => fs.readFileSync(path.join(JS, name), 'utf8');
const surfaces = JSON.parse(read('sandbox-surface.json'));

// The text the engine injects. module is a parameter, so that clone.js hands itself to nobody.
function scriptText(world, argument) {
  return `(function (module) {\n${read('clone.js')}\n${read('world-common.js')}\nreturn (\n${read(`world-${world}.js`)}\n)(${
    JSON.stringify(argument)});\n})()`;
}

// The DOM, run inside each world so that its classes are that world's. `host` is the test's; no world reaches it. What
// two worlds share is an impl: a bare object that no world sees.
function DOM(host, hasHandler) {
  'use strict';
  // As WebKit's own code would, none of this asks what the page can replace.
  const { apply } = Reflect, { create, defineProperty } = Object, { bind, call } = Function.prototype;
  const uncurry = (f) => apply(bind, call, [f]);
  const impls = new WeakMap(), wrappers = new WeakMap(), TOKEN = {};
  const wget = uncurry(WeakMap.prototype.get), wset = uncurry(WeakMap.prototype.set);
  const isNode = (i) => i.nodeType !== undefined, isBlob = (i) => i.kind === 'Blob' || i.kind === 'File', is = (kind) => (i) => i.kind === kind;
  const impl = (o, test) => {
    const i = o === undefined || o === null || o === globalThis ? host.windowImpl : typeof o === 'object' ? wget(impls, o) : undefined;
    if (!i || test && !test(i)) throw new TypeError('Illegal invocation');
    return i;
  };
  const kinds = create(null);
  const fixed = (o, key, value) => defineProperty(o, key, { __proto__: null, value, enumerable: true });
  const own = (w, i) => { wset(impls, w, i); wset(wrappers, i, w); return w; };
  function wrap(i) {
    if (i === null || i === undefined) return null;
    if (i === host.windowImpl) return globalThis;
    const known = wget(wrappers, i);
    if (known) return known;
    let w = create(kinds[i.kind].prototype);
    if (i.kind === 'HTMLDocument') {
      wset(impls, w, i);
      // An element's name hides the document's own properties, in every world.
      w = new Proxy(w, { __proto__: null, get: (t, k) => (host.named(k) ? wrap(host.named(k)) : t[k]), has: (t, k) => !!host.named(k) || k in t });
    }
    if (i.trusted !== undefined) fixed(w, 'isTrusted', i.trusted);
    return own(w, i);
  }
  const illegal = (t) => { if (t !== TOKEN) throw new TypeError('Illegal constructor'); };

  let current;
  class EventTarget {
    addEventListener(type, fn, capture) {
      host.add(impl(this), `${type}`, fn, !!capture, (event, at) => {
        const before = current;
        current = wrap(event);
        try { apply(fn, wrap(at), [current]); }
        catch (e) { host.report(e); }
        finally { current = before; }
      });
    }
    removeEventListener(type, fn, capture) { host.remove(impl(this), `${type}`, fn, !!capture); }
    dispatchEvent(event) { return host.dispatch(impl(this), impl(event)); }
  }
  class Node extends EventTarget {
    constructor(t) { super(); illegal(t); }
    get nodeType() { return impl(this, isNode).nodeType; }
    get parentNode() { return wrap(impl(this, isNode).parent); }
    get firstChild() { return wrap(impl(this, isNode).children[0]); }
    get nextSibling() { const i = impl(this, isNode); return i.parent && i.parent.children ? wrap(i.parent.children[i.parent.children.indexOf(i) + 1]) : null; }
    get textContent() { return impl(this, isNode).text; }
    set textContent(v) { impl(this, isNode).text = `${v}`; }
    insertBefore(node, next) { host.insert(impl(this, isNode), impl(node, isNode), next === null ? null : impl(next, isNode)); return node; }
  }
  class Document extends Node {
    createElement(tag) { return wrap(host.element(`${tag}`)); }
    get documentElement() { return wrap(host.root()); }
  }
  class HTMLDocument extends Document {}
  class Element extends Node {
    get localName() { return impl(this, isNode).tag; }
    get namespaceURI() { return 'http://www.w3.org/1999/xhtml'; }
    querySelectorAll(name) {
      const found = [];
      for (let n = this.firstChild; n; n = n.nextSibling) {
        if (n.localName === name) found.push(n);
        found.push(...n.querySelectorAll(name));
      }
      return found;
    }
    getAttribute(n) { return host.attribute(impl(this, isNode), `${n}`); }
    setAttribute(n, v) { host.setAttribute(impl(this, isNode), `${n}`, `${v}`); }
    removeAttribute(n) { host.removeAttribute(impl(this, isNode), `${n}`); }
    remove() { host.unlink(impl(this, isNode)); }
    hasAttribute(n) { return host.attribute(impl(this, isNode), `${n}`) !== null; }
  }
  class HTMLStyleElement extends Element {
    get sheet() { return host.styled(impl(this, is('HTMLStyleElement'))) ? {} : null; }
  }
  class HTMLMediaElement extends Element {
    get paused() { return impl(this, is('HTMLMediaElement')).paused; }
    get ended() { return impl(this, is('HTMLMediaElement')).ended; }
    get muted() { return impl(this, is('HTMLMediaElement')).muted; }
    get volume() { return impl(this, is('HTMLMediaElement')).volume; }
  }
  class Event {
    constructor(type, init) {
      own(this, host.event(new.target.name, `${type}`, init, impl));
      fixed(this, 'isTrusted', false);
    }
    get type() { return impl(this).type; }
    get target() { return wrap(impl(this).target); }
    get currentTarget() { return wrap(impl(this).at); }
    composedPath() {
      const { path } = impl(this), out = [];
      for (let i = 0; i < path.length; i++) defineProperty(out, i, { __proto__: null, value: wrap(path[i]), writable: true, enumerable: true, configurable: true });
      return out;
    }
  }
  class MouseEvent extends Event { get relatedTarget() { return wrap(impl(this, is('MouseEvent')).relatedTarget); } }
  class PageTransitionEvent extends Event { get persisted() { return impl(this, is('PageTransitionEvent')).persisted; } }
  class Blob {
    constructor(parts, name, more) { own(this, host.file(new.target.name, parts, name, more)); }
    get size() { return impl(this, isBlob).size; }
    get type() { return impl(this, isBlob).mime; }
  }
  class File extends Blob {
    get name() { return impl(this, is('File')).name; }
    get lastModified() { return impl(this, is('File')).lastModified; }
  }
  class MutationObserver {
    #call;
    constructor(fn) { this.#call = (node) => fn([{ addedNodes: [wrap(node)] }], this); }
    observe(node, { childList, subtree }) { if (childList && impl(node) === host.documentImpl) host.observe(this.#call, subtree); }
    disconnect() { host.unobserve(this.#call); }
  }
  class TextEncoder { encode(s) { return Uint8Array.from(host.utf8(String(s))); } }
  class TextDecoder { decode(b) { return host.text(b); } }
  Object.assign(kinds, { EventTarget, Node, Document, HTMLDocument, Element, HTMLStyleElement, HTMLMediaElement, Event, MouseEvent, PageTransitionEvent, Blob, File });
  const define = (name, value, more) => Object.defineProperty(globalThis, name, { value, writable: true, configurable: true, ...more });
  for (const name of Object.keys(kinds)) define(name, kinds[name]);
  for (const name of ['addEventListener', 'removeEventListener', 'dispatchEvent']) define(name, EventTarget.prototype[name]);
  define('MutationObserver', MutationObserver);
  define('TextEncoder', TextEncoder); define('TextDecoder', TextDecoder);
  define('window', globalThis, { writable: false, configurable: false });
  define('document', wrap(host.documentImpl), { writable: false, configurable: false });
  Object.defineProperty(globalThis, 'event', { get: () => current, configurable: true });
  define('performance', { timeOrigin: 1700000000000 });
  define('prompt', function prompt(text) { const r = host.prompt(`${text}`); return r; });
  define('setTimeout', (fn, ms, ...rest) => host.timeout(() => fn(...rest), ms));
  define('clearTimeout', (id) => host.clear(id));
  define('setInterval', (fn) => host.interval(fn));
  define('clearInterval', () => {});
  define('console', { log: (...a) => host.log('log', a.map(String)), error: (...a) => host.log('error', a.map(String)),
    warn: (...a) => host.log('warn', a.map(String)) });
  if (hasHandler) define('webkit', { messageHandlers: { recaulk: { postMessage: (text) => { host.post(`${text}`); } } } });
}

const hex = () => require('crypto').randomBytes(16).toString('hex');
const loneSurrogate = (s) => typeof s === 'string' && !s.isWellFormed();

// A File's third argument takes the size and lastModified that a real one would have. options: order, the worlds in the order their scripts run; version; preloads; before, page code that an opener ran in
// this window first; sync(message), the app's answer; noInlineStyle, the page's policy; noRoot, a
// document with no element yet. dead: prompt gives null.
class View {
  constructor(options = {}) {
    this.options = { order: ['page', 'preload', 'private'], version: '44.12.2', systemVersion: '10.9.5', preloads: [], ...options };
    this.nonce = hex();
    this.secrets = { preload: hex(), private: hex() };
    this.viewId = 7;
    this.messages = [];       // every message that arrived, decoded: {via, world, text, m}
    this.refused = [];
    this.promptTexts = [];
    this.logs = [];
    this.reported = [];
    this.pageErrors = [];
    this.documents = 0;
    this.newDocument();
  }

  // A commit: the old document's tokens die, and the next document may be claimed.
  commit() {
    this.document = { id: `doc-${++this.documents}`, claimed: new Set(), tokens: new Map() };
  }

  newDocument() {
    this.commit();
    const target = (kind, more) => ({ kind, listeners: [], parent: null, ...more });
    this.windowImpl = target('Window', {});
    this.documentImpl = target('HTMLDocument', { nodeType: 9, named: new Map(), parent: this.windowImpl, children: [] });
    this.root = null;
    this.observers = new Map();
    if (!this.options.noRoot) this.addRoot();
    this.zoom = 1;
    this.worlds = {};
    for (const world of new Set(['page', ...this.options.order])) this.worlds[world] = this.makeWorld(world);
    if (this.options.before) this.page(this.options.before);
    this.inject();
  }

  // The parser makes the document's element, and tells who watches the document for it.
  addRoot(tell = true) {
    this.root = { kind: 'Element', nodeType: 1, listeners: [], attributes: new Map(), children: [], text: '', parent: this.documentImpl };
    if (tell) for (const call of [...this.observers.keys()]) call(this.root);
  }

  makeWorld(world) {
    const view = this;
    const context = vm.createContext({}, { name: world });
    const w = { context, intervals: [], timers: [] };
    const host = {
      windowImpl: this.windowImpl, documentImpl: this.documentImpl, report: (e) => { let m; try { m = `${e && e.message || e}`; } catch { m = 'unprintable'; } this.reported.push(m); },
      named: (k) => this.documentImpl.named.get(k),
      attribute: (i, n) => (i.attributes.has(n) ? i.attributes.get(n) : null), setAttribute: (i, n, v) => { i.attributes.set(n, v); }, removeAttribute: (i, n) => { i.attributes.delete(n); },
      element: (tag) => ({ tag, kind: /^(audio|video)$/.test(tag) ? 'HTMLMediaElement' : tag === 'style' ? 'HTMLStyleElement' : 'Element', nodeType: 1, children: [], text: '', listeners: [], parent: null,
        attributes: new Map(), paused: true, ended: false, muted: false, volume: 1 }),
      root: () => this.root, observe: (call, subtree) => { this.observers.set(call, subtree); }, unobserve: (call) => { this.observers.delete(call); },
      unlink: (i) => { if (i.parent) i.parent.children = i.parent.children.filter((c) => c !== i); i.parent = null; },
      insert(into, i, next) {
        this.unlink(i);
        const at = next === null ? into.children.length : into.children.indexOf(next);
        if (at < 0) throw new Error('NotFoundError');
        into.children.splice(at, 0, i);
        i.parent = into;
        let root = into;
        while (root && root !== view.documentImpl) root = root.parent;
        if (root) for (const [call, subtree] of [...view.observers]) if (subtree) call(i);
      },
      styled: (i) => i.parent !== null && !this.options.noInlineStyle,
      event: (kind, type, init, impl) => ({ kind, type, trusted: false, target: null, at: null, path: [],
        relatedTarget: init && init.relatedTarget ? impl(init.relatedTarget) : null, persisted: !!(init && init.persisted) }),
      file: (kind, parts, name, more) => ({ kind, size: parts.reduce((n, p) => n + p.length, 0), name, mime: more && more.type || '', lastModified: more && more.lastModified || 5 }),
      utf8: (s) => Buffer.from(s, 'utf8'), text: (b) => new TextDecoder().decode(b),
      add(i, type, fn, capture, call) {
        if (!i.listeners.some((l) => l.type === type && l.fn === fn && l.capture === capture)) i.listeners.push({ type, fn, capture, call });
      },
      remove(i, type, fn, capture) {
        i.listeners = i.listeners.filter((l) => !(l.type === type && l.fn === fn && l.capture === capture));
      },
      dispatch: (i, event) => this.dispatch(i, event),
      prompt: (text) => view.prompt(world, text),
      post: (text) => view.post(world, text),
      timeout: (fn) => w.timers.push(fn), clear: (id) => { w.timers[id - 1] = null; }, interval: (fn) => w.intervals.push(fn),
      log: (kind, args) => this.logs.push({ world, kind, text: args.join(' ') }),
    };
    vm.runInContext(`(${DOM})`, context, { filename: 'dom.js' })(host, world !== 'page');
    w.run = (source) => vm.runInContext(source, context, { filename: `${world}-code.js` });
    return w;
  }

  dispatch(target, event) {
    const up = [];
    for (let i = target; i; i = i.parent) up.push(i);
    event.target = target;
    event.path = up;
    const at = (i, capture) => {
      event.at = i;
      for (const l of [...i.listeners]) if (l.type === event.type && l.capture === capture) l.call(event, i);
    };
    for (const i of [...up].reverse()) at(i, true);
    at(target, false);      // none of these events bubbles
    event.at = null;
    event.path = [];
    return true;
  }

  // What WebKit itself sends.
  trusted(kind, type, target = this.windowImpl, more = {}) {
    this.dispatch(target, { kind, type, trusted: true, relatedTarget: null, persisted: false, target: null, at: null, path: [], ...more });
  }

  inject(order = this.options.order) {
    const { version, preloads, surface = surfaces.rows[version] } = this.options;
    const { nonce, viewId } = this;
    const argument = {
      page: { nonce },
      preload: { secret: this.secrets.preload, nonce, viewId, surface, versions: { electron: version, node: '24.6.0' },
        argv: ['/App/Helper', '--flag'], env: { HOME: '/Users/x' }, systemVersion: this.options.systemVersion, preloads },
      private: { secret: this.secrets.private, viewId, webviewTag: this.options.webviewTag },
    };
    for (const world of order) {
      // In a page that has replaced everything a second run may fail, which WebKit reports and passes over.
      try { this.worlds[world].run(scriptText(world, argument[world])); }
      catch (e) { if (world !== 'page') throw e; this.pageErrors.push(e); }
    }
  }

  // document.open(): the same window and document, with none of their listeners.
  documentOpen() { this.windowImpl.listeners = []; this.documentImpl.listeners = []; }
  // The page comes back from WebKit's cache, under a new commit.
  restore() { this.commit(); this.trusted('PageTransitionEvent', 'pageshow', this.windowImpl, { persisted: true }); }

  page(source) { return this.worlds.page.run(source); }
  preload(source) { return this.worlds.preload.run(source); }
  timers(world) { const all = this.worlds[world].timers.splice(0); for (const fn of all) if (fn) fn(); }

  // --- the host

  prompt(world, sent) {
    const { yen = false } = this.options;
    const text = yen ? sent.replaceAll('\\', '¥') : sent;
    this.promptTexts.push(sent);
    if (this.dead || !text.startsWith('recaulk:')) return null;
    const m = JSON.parse(decodeURIComponent(text.slice(8)));
    if (Object.values(m).some(loneSurrogate)) throw new Error('Foundation cannot read a lone surrogate');
    let answer;
    if (m.k === 'claim') answer = this.claim(m);
    else {
      const from = this.take('prompt', world, sent, m);
      if (!from) return null;
      // The factor as clone.encode has a number: as it is.
      if (m.k === 'zoom' && m.a === undefined) { answer = { a: JSON.stringify({ v: 1, root: this.zoom, nodes: [] }) }; }
      else if (m.k === 'sync') answer = this.options.sync ? this.options.sync(m, this) : null;
      else throw new Error(`prompt carried ${m.k}`);
    }
    if (!answer) return null;
    const out = encodeURIComponent(JSON.stringify(answer));
    return yen ? out.replaceAll('\\', '¥') : out;
  }

  claim(m) {
    const world = Object.keys(this.secrets).find((w) => this.secrets[w] === m.s);
    this.messages.push({ via: 'prompt', world, m });
    if (!world || this.document.claimed.has(world)) return null;
    this.document.claimed.add(world);
    const token = hex();
    this.document.tokens.set(token, world);
    return { t: token, d: this.document.id };
  }

  post(world, text) {
    const m = JSON.parse(text);
    if (this.take('post', world, text, m) && m.k === 'zoom') this.zoom = JSON.parse(m.a).root;
  }

  take(via, world, text, m) {
    if (Object.values(m).some(loneSurrogate)) throw new Error('Foundation cannot read a lone surrogate');
    if (this.document.tokens.get(m.t) !== world) { this.refused.push({ via, world, m }); return false; }
    this.messages.push({ via, world, text, m });
    return true;
  }

  of(kind) { return this.messages.filter((x) => x.m.k === kind).map((x) => x.m); }
  // The texts of what was reported once as not available.
  absent() { return this.of('unavailable').map((m) => JSON.parse(m.a).root); }
  styles() { return this.root.children.map((i) => [i.kind, i.text]); }
  tokens() { return [...this.document.tokens.keys()]; }
  deliver(message) {
    return this.preload(`__recaulk.deliver(${JSON.stringify({ d: this.document.id, ...message })})`);
  }
}

// Lets promises settle, across worlds.
const settle = async () => { for (let i = 0; i < 5; i++) await new Promise((resolve) => setImmediate(resolve)); };

module.exports = { View, settle, surfaces, scriptText, JS };
