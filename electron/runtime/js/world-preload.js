// The preload's world: what Electron's sandbox gives a preload, then the app's preloads in turn. Run as world-common.js says,
// with {secret, nonce, viewId, surface, versions, systemVersion, argv, env, preloads: [{path, source}]}. surface is the row of
// sandbox-surface.json for the app's own Electron version; systemVersion is what process.getSystemVersion gives.
//
// The host's side: `a` is the text of clone.encode, of the list of arguments, or of the one value of a reply. `e`, in a reply or
// a sync's answer, is text: String(error). preload-error's `a` is [path, error].
//   unavailable: `a` is the name of a call that gives the app nothing and did nothing, once for each name and document. In the
//   inventory it is api:NAME@preload.
//   zoom, by post: `a` is the factor to set. By prompt, without `a`: the answer's `a` is the factor that the view has.
//   files, to here: `a` is no clone text but [{name, size, modified, path}]. modified is whole milliseconds since 1970, cut and
//   not rounded, from stat's st_mtimespec.
function ({ secret, nonce, viewId, surface, versions, systemVersion, argv, env, preloads }) {
  const MARK = '__recaulk';
  if (MARK in window) { window[MARK].again(); return; }
  if (!surface) throw new Error(`no sandbox surface for Electron ${versions.electron}`);
  const { bridgeHalf, createElement, dispatch, getAttribute, getter, hostChannel, isCrossed, listen, own, unlisten } = worlds;
  const { apply } = Reflect;
  const { console, encodeURI, encodeURIComponent, setTimeout, clearTimeout, setInterval, clearInterval, Function: Function_ } = window;
  const started = Date.now();

  // --- The host

  const invokes = new Map();       // {channel, resolve, reject} by id
  let nextId = 1;
  const host = hostChannel(secret, () => {
    // The host has ended the old document, and what it held.
    const ended = [...invokes.values()];
    invokes.clear();
    for (const { channel, reject } of ended) reject(remoteError(channel, 'Error: the page was left before the app replied'));
  });
  const remoteError = (channel, e) => new Error(`Error invoking remote method '${channel}': ${e}`);

  // What this runtime cannot do. An answer that the app needs is never made up: the call throws, or where Electron gives a promise,
  // rejects. In GOES_ON belongs only a call that gives the app nothing and loses nothing of the app's: throwing at the top of a
  // preload would cost the app everything after it, so it warns, and the host is told. So ipcRenderer.sendTo, postMessage with
  // ports and webFrame.insertText, which would lose the app's own message or text, throw. So do process.crash and hang, from
  // which the app expects no return.
  const REJECTS = new Set(['desktopCapturer.getSources', 'process.getProcessMemoryInfo', 'webFrame.executeJavaScriptInIsolatedWorld']);
  const GOES_ON = new Set(['contextBridge.exposeInIsolatedWorld', 'crashReporter.addExtraParameter', 'crashReporter.removeExtraParameter',
    'crashReporter.setUploadToServer', 'crashReporter.start', 'sharedTexture.setSharedTextureReceiver',
    'webFrame.allowGuestViewElementDefinition', 'webFrame.clearCache', 'webFrame.setIsolatedWorldInfo',
    'webFrame.setName', 'webFrame.setSpellCheckProvider', 'webFrame.setVisualZoomLevelLimits']);
  const told = new Set();
  // detail is for the warning only: what it names is the app's.
  function unavailable(what, detail = '') {
    const message = `${what} is not available in a sandboxed preload here`;
    if (REJECTS.has(what)) return Promise.reject(new Error(message));
    if (!GOES_ON.has(what)) throw new Error(message);
    console.warn(`${message}, and did nothing${detail}`);
    if (told.has(what) || !host.connected()) return undefined;
    told.add(what);
    try { host.post('unavailable', undefined, undefined, clone.encode(what)); } catch (e) { console.error(e); }
    return undefined;
  }

  // Foundation reads no JSON that has half a surrogate pair in it, which encodeURIComponent refuses too.
  function checked(channel) {
    if (typeof channel !== 'string') throw new TypeError('the channel must be a string');
    try { encodeURIComponent(channel); } catch { throw new TypeError('the channel is not well-formed text'); }
    return channel;
  }

  const ipcMethods = {
    send(channel, ...args) { host.post('send', checked(channel), undefined, clone.encode(args)); },
    sendToHost(channel, ...args) { host.post('to-host', checked(channel), undefined, clone.encode(args)); },
    sendSync(channel, ...args) {
      const id = nextId++;
      const message = [checked(channel), id, clone.encode(args)];
      const answer = host.ask('sync', ...message);
      if (answer === null) {
        // As when the page is closing, where WebKit gives no prompt (UNVERIFIED: F2). The app still gets the message.
        try { host.post('sync-unanswered', ...message); } catch (e) { console.error(e); }
        throw new Error('sendSync: no answer from the app');
      }
      if ('e' in answer) throw new Error(answer.e);
      return clone.decode(answer.a);
    },
    invoke(channel, ...args) {
      return new Promise((resolve, reject) => {
        const id = nextId++;
        host.post('invoke', checked(channel), id, clone.encode(args));
        invokes.set(id, { channel, resolve, reject });
      });
    },
    postMessage(channel, message, transfer) {
      checked(channel);
      if (transfer && transfer.length) unavailable('ipcRenderer.postMessage with a transfer');
      else ipcMethods.send(channel, message);
    },
    sendTo() { unavailable('ipcRenderer.sendTo'); },
  };

  let files = [];
  function deliver({ d, k, c, id, a, e }) {
    if (!host.connected() || d !== host.documentId()) return false;
    if (k === 'event') {
      // What a listener throws goes to the console, not to the page's own error event.
      try { ipcRenderer.emit(c, { sender: ipcRenderer, senderId: 0, ports: [] }, ...clone.decode(a)); } catch (error) { console.error(error); }
    } else if (k === 'reply') {
      const invoked = invokes.get(id);
      invokes.delete(id);
      if (invoked && e !== undefined) invoked.reject(remoteError(invoked.channel, e));
      else if (invoked) {
        try { invoked.resolve(clone.decode(a)); } catch (error) { invoked.reject(remoteError(invoked.channel, error)); }
      }
    } else if (k === 'files') files = [...a, ...files].slice(0, Math.max(a.length, 200));
    else throw new TypeError(`cannot deliver ${k}`);
    return true;
  }

  // --- What require gives: events, timers and url as the packages of those names that Electron bundles have them

  function EventEmitter() { EventEmitter.init.call(this); }
  const listenersOf = (emitter, name) => (emitter._events && emitter._events.get(name)) || [];
  function add(emitter, name, fn, first, once) {
    if (typeof fn !== 'function') throw new TypeError(`The "listener" argument must be of type Function. Received type ${typeof fn}`);
    if (!emitter._events) EventEmitter.init.call(emitter);
    if (emitter._events.has('newListener')) emitter.emit('newListener', name, fn);
    let entry = fn;
    if (once) {
      entry = function (...args) { emitter.removeListener(name, entry); return apply(fn, emitter, args); };
      entry.listener = fn;
    }
    const all = listenersOf(emitter, name);
    emitter._events.set(name, first ? [entry, ...all] : [...all, entry]);
    return emitter;
  }
  Object.assign(EventEmitter, {
    EventEmitter,
    defaultMaxListeners: 10,
    listenerCount: (emitter, name) => emitter.listenerCount(name),
    init() { for (const [key, value] of [['_events', new Map()], ['_maxListeners', undefined]]) {
      Object.defineProperty(this, key, { value, writable: true, configurable: true });
    } },
    once: (emitter, name) => new Promise((resolve, reject) => {
      const failed = (error) => { emitter.removeListener(name, done); reject(error); };
      const done = (...args) => { emitter.removeListener('error', failed); resolve(args); };
      emitter.once(name, done);
      if (name !== 'error') emitter.once('error', failed);
    }),
  });
  Object.assign(EventEmitter.prototype, {
    on(name, fn) { return add(this, name, fn, false, false); },
    addListener(name, fn) { return add(this, name, fn, false, false); },
    prependListener(name, fn) { return add(this, name, fn, true, false); },
    once(name, fn) { return add(this, name, fn, false, true); },
    prependOnceListener(name, fn) { return add(this, name, fn, true, true); },
    removeListener(name, fn) {
      const all = listenersOf(this, name);
      const at = all.findLastIndex((entry) => entry === fn || entry.listener === fn);
      if (at < 0) return this;
      const rest = all.filter((_, i) => i !== at);
      if (rest.length) this._events.set(name, rest); else this._events.delete(name);
      if (this._events.has('removeListener')) this.emit('removeListener', name, fn);
      return this;
    },
    off(name, fn) { return this.removeListener(name, fn); },
    removeAllListeners(name) {
      for (const each of name === undefined ? this.eventNames() : [name]) {
        if (each === 'removeListener' && name === undefined) continue;
        for (const fn of [...listenersOf(this, each)].reverse()) this.removeListener(each, fn);
      }
      if (name === undefined && this._events) this._events.clear();
      return this;
    },
    emit(name, ...args) {
      const all = listenersOf(this, name);
      if (name === 'error' && !all.length) {
        if (args[0] instanceof Error) throw args[0];
        throw new Error(`Unhandled error. (${args[0]})`);
      }
      for (const fn of all) apply(fn, this, args);
      return all.length > 0;
    },
    listeners(name) { return listenersOf(this, name).map((entry) => entry.listener || entry); },
    rawListeners(name) { return [...listenersOf(this, name)]; },
    listenerCount(name) { return listenersOf(this, name).length; },
    eventNames() { return this._events ? [...this._events.keys()] : []; },
    setMaxListeners(n) { this._maxListeners = n; return this; },
    getMaxListeners() { return this._maxListeners === undefined ? EventEmitter.defaultMaxListeners : this._maxListeners; },
  });

  const setImmediate = (fn, ...args) => setTimeout(fn, 0, ...args);
  const clearImmediate = (id) => clearTimeout(id);
  const timers = {
    setTimeout: (...args) => setTimeout(...args), clearTimeout: (id) => clearTimeout(id),
    setInterval: (...args) => setInterval(...args), clearInterval: (id) => clearInterval(id), setImmediate, clearImmediate,
  };

  // Node's older URL functions. An address that they and new URL() read in two ways is read as they do.
  const url = (() => {
    const SLASHED = /^(?:https?|ftp|gopher|file|wss?):$/;
    const FIELDS = ['protocol', 'slashes', 'auth', 'host', 'port', 'hostname', 'hash', 'search', 'query', 'pathname', 'path', 'href'];
    function Url() { for (const field of FIELDS) this[field] = null; }
    const unescaped = (text) => { try { return decodeURIComponent(text.replace(/\+/g, ' ')); } catch { return text; } };
    function parseQuery(text) {
      const query = Object.create(null);
      for (const part of text ? text.split('&') : []) {
        if (!part) continue;
        const at = part.indexOf('=');
        const [key, value] = at < 0 ? [unescaped(part), ''] : [unescaped(part.slice(0, at)), unescaped(part.slice(at + 1))];
        if (key in query) query[key] = [].concat(query[key], value); else query[key] = value;
      }
      return query;
    }
    const escaped = (value) => (typeof value === 'string' || Number.isFinite(value) || typeof value === 'boolean' ? encodeURIComponent(value) : '');
    const formatQuery = (query) => Object.keys(query)
      .flatMap((key) => [].concat(query[key]).map((value) => `${escaped(key)}=${escaped(value)}`)).join('&');
    function parse(address, withQuery, slashesMeanHost) {
      if (address instanceof Url) return address;
      if (typeof address !== 'string') throw new TypeError(`Parameter 'url' must be a string, not ${typeof address}`);
      const out = new Url();
      const cut = address.trim().search(/[?#]/);
      const trimmed = address.trim();
      let rest = cut < 0 ? trimmed.replace(/\\/g, '/') : trimmed.slice(0, cut).replace(/\\/g, '/') + trimmed.slice(cut);
      const protocol = /^[a-z0-9.+-]+:/i.exec(rest);
      if (protocol) { out.protocol = protocol[0].toLowerCase(); rest = rest.slice(protocol[0].length); }
      const script = out.protocol === 'javascript:';
      const slashes = rest.startsWith('//') && !script && (slashesMeanHost || protocol || /^\/\/[^@/]+@[^@/]+/.test(rest));
      if (slashes) { out.slashes = true; rest = rest.slice(2); }
      if (slashes || (protocol && !script && !SLASHED.test(out.protocol))) {
        const end = rest.search(/[/?#]/);
        let host = end < 0 ? rest : rest.slice(0, end);
        rest = end < 0 ? '' : rest.slice(end);
        const at = host.lastIndexOf('@');
        if (at >= 0) { out.auth = decodeURIComponent(host.slice(0, at)); host = host.slice(at + 1); }
        const port = /:([0-9]*)$/.exec(host);
        if (port) { if (port[1]) [, out.port] = port; host = host.slice(0, port.index); }
        host = host.toLowerCase();
        out.host = host + (out.port ? `:${out.port}` : '');
        out.hostname = /^\[.*\]$/.test(host) ? host.slice(1, -1) : host;
      }
      if (!script) rest = rest.replace(/[\s<>"`{}|\\^']/g, (c) => encodeURIComponent(c).replace("'", '%27'));
      const hash = rest.indexOf('#');
      if (hash >= 0) { out.hash = rest.slice(hash); rest = rest.slice(0, hash); }
      const query = rest.indexOf('?');
      if (query >= 0) { out.search = rest.slice(query); out.query = rest.slice(query + 1); rest = rest.slice(0, query); }
      if (withQuery) out.query = parseQuery(out.query);
      if (rest) out.pathname = rest;
      if (SLASHED.test(out.protocol || '') && out.hostname && !out.pathname) out.pathname = '/';
      if (out.pathname || out.search) out.path = (out.pathname || '') + (out.search || '');
      out.href = format(out);
      return out;
    }
    function format(from) {
      const it = typeof from === 'string' ? parse(from) : from;
      let protocol = it.protocol || '';
      if (protocol && !protocol.endsWith(':')) protocol += ':';
      const auth = it.auth ? `${encodeURIComponent(it.auth).replace(/%3A/i, ':')}@` : '';
      const name = it.hostname && it.hostname.includes(':') ? `[${it.hostname}]` : it.hostname;
      let host = it.host ? auth + it.host : name ? auth + name + (it.port ? `:${it.port}` : '') : '';
      let pathname = it.pathname || '';
      const query = it.query !== null && typeof it.query === 'object' ? formatQuery(it.query) : '';
      let search = it.search || (query && `?${query}`) || '';
      if (search && !search.startsWith('?')) search = `?${search}`;
      let hash = it.hash || '';
      if (hash && !hash.startsWith('#')) hash = `#${hash}`;
      if (it.slashes || SLASHED.test(protocol)) {
        if (it.slashes || host) {
          host = `//${host}`;
          if (pathname && !pathname.startsWith('/')) pathname = `/${pathname}`;
        } else if (protocol === 'file:') host = '//';
      }
      return protocol + host + pathname.replace(/[?#]/g, encodeURIComponent) + search.replace(/#/g, '%23') + hash;
    }
    function resolve(from, to) {
      const base = parse(from, false, true);
      const there = parse(to, false, true);
      if (there.protocol && there.protocol !== base.protocol) return there.href;
      if (there.host) { there.protocol = base.protocol; return format(there); }
      const out = Object.assign(new Url(), base, { hash: there.hash });
      if (there.pathname || there.search) { out.search = there.search; out.query = there.query; }
      if (there.pathname) {
        const parts = (there.pathname.startsWith('/') ? there.pathname : (base.pathname || '').replace(/[^/]*$/, '') + there.pathname).split('/');
        const kept = [];
        parts.forEach((part, i) => {
          const last = i === parts.length - 1;
          if (part === '..') { if (kept.length > 1 || (kept.length && kept[0] !== '')) kept.pop(); if (last) kept.push(''); }
          else if (part === '.') { if (last) kept.push(''); }
          else kept.push(part);
        });
        out.pathname = kept.join('/');
        if (out.host && !out.pathname.startsWith('/')) out.pathname = `/${out.pathname}`;
      }
      return format(out);
    }
    return { Url, parse, format, resolve, resolveObject: (from, to) => parse(resolve(from, to)) };
  })();

  // Node's Buffer, as far as preloads use it. A method that is not here is undefined, so a call to it throws.
  const NUMBERS = { UInt8: 1, Int8: 1, UInt16: 2, Int16: 2, UInt32: 4, Int32: 4, Float: 4, Double: 8, BigInt64: 8, BigUInt64: 8 };
  const VIEWED = { UInt8: 'Uint8', UInt16: 'Uint16', UInt32: 'Uint32', Float: 'Float32', Double: 'Float64', BigUInt64: 'BigUint64' };
  const ENCODINGS = { utf8: 'utf8', 'utf-8': 'utf8', hex: 'hex', base64: 'base64', base64url: 'base64url', latin1: 'latin1', binary: 'latin1',
    ascii: 'ascii', ucs2: 'utf16le', 'ucs-2': 'utf16le', utf16le: 'utf16le', 'utf-16le': 'utf16le' };
  const LETTERS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  const encodingOf = (name = 'utf8') => {
    const known = Object.hasOwn(ENCODINGS, String(name).toLowerCase()) && ENCODINGS[String(name).toLowerCase()];
    if (!known) throw new TypeError(`Unknown encoding: ${name}`);
    return known;
  };
  function bytesOf(text, encoding) {
    switch (encodingOf(encoding)) {
      case 'utf8': return new TextEncoder().encode(text);
      case 'hex': return Uint8Array.from((/^(?:[0-9a-f]{2})*/i.exec(text)[0].match(/../g) || []), (pair) => parseInt(pair, 16));
      case 'utf16le': return Uint8Array.from({ length: text.length * 2 }, (_, i) => text.charCodeAt(i >> 1) >> (i % 2 * 8));
      case 'base64': case 'base64url': {
        const digits = text.replace(/=[^]*$/, '').replace(/-/g, '+').replace(/_/g, '/').replace(/[^A-Za-z0-9+/]/g, '');
        const out = new Uint8Array(digits.length * 6 >> 3);
        let bits = 0;
        for (let i = 0, at = 0; i < digits.length; i++) {
          bits = (bits << 6 | LETTERS.indexOf(digits[i])) & 0xffffff;
          if (i % 4) out[at++] = bits >> (6 - i % 4 * 2);
        }
        return out;
      }
      default: return Uint8Array.from(text, (c) => c.charCodeAt(0));
    }
  }
  class Buffer extends Uint8Array {
    static from(value, encodingOrOffset, length) {
      if (typeof value === 'string') { const bytes = bytesOf(value, encodingOrOffset); return new Buffer(bytes.buffer, bytes.byteOffset, bytes.length); }
      if (value instanceof ArrayBuffer) return new Buffer(value, encodingOrOffset, length);
      if (value === null || typeof value !== 'object') throw new TypeError('The first argument must be a string, an ArrayBuffer, a Buffer, or an array');
      const items = value.type === 'Buffer' && Array.isArray(value.data) ? value.data : value;
      const out = new Buffer(items.length >>> 0);
      for (let i = 0; i < out.length; i++) out[i] = items[i];
      return out;
    }
    static alloc(size, fill, encoding) { const out = new Buffer(size); return fill === undefined ? out : out.fill(fill, 0, size, encoding); }
    static allocUnsafe(size) { return new Buffer(size); }
    static isBuffer(value) { return value instanceof Buffer; }
    static isEncoding(name) { return Object.hasOwn(ENCODINGS, String(name).toLowerCase()); }
    static byteLength(value, encoding) { return typeof value === 'string' ? bytesOf(value, encoding).length : value.byteLength; }
    static concat(all, length = all.reduce((n, each) => n + each.length, 0)) {
      const out = new Buffer(length);
      let at = 0;
      for (const each of all) { if (at >= length) break; out.set(each.subarray(0, length - at), at); at += each.length; }
      return out;
    }
    static compare(a, b) {
      for (let i = 0; i < a.length && i < b.length; i++) if (a[i] !== b[i]) return a[i] < b[i] ? -1 : 1;
      return Math.sign(a.length - b.length);
    }
    toString(encoding, start = 0, end = this.length) {
      const part = this.subarray(start, end);
      const each = (f) => { let out = ''; for (let i = 0; i < part.length; i++) out += f(part[i], i); return out; };
      switch (encodingOf(encoding)) {
        case 'utf8': return new TextDecoder('utf-8', { ignoreBOM: true }).decode(part);
        case 'hex': return each((byte) => (byte < 16 ? '0' : '') + byte.toString(16));
        case 'ascii': return each((byte) => String.fromCharCode(byte & 127));
        case 'utf16le': return each((byte, i) => (i % 2 ? String.fromCharCode(part[i - 1] | byte << 8) : ''));
        case 'latin1': return each((byte) => String.fromCharCode(byte));
        default: {
          let out = '';
          for (let i = 0; i < part.length; i += 3) {
            const bits = part[i] << 16 | part[i + 1] << 8 | part[i + 2];
            out += LETTERS[bits >> 18] + LETTERS[bits >> 12 & 63] + (i + 1 < part.length ? LETTERS[bits >> 6 & 63] : '=') + (i + 2 < part.length ? LETTERS[bits & 63] : '=');
          }
          return encodingOf(encoding) === 'base64' ? out : out.replace(/\+/g, '-').replace(/\//g, '_').replace(/=/g, '');
        }
      }
    }
    toJSON() { return { type: 'Buffer', data: Array.from(this) }; }
    equals(other) { return Buffer.compare(this, other) === 0; }
    compare(other) { return Buffer.compare(this, other); }
    slice(start, end) { return this.subarray(start, end); }
    fill(value, start, end, encoding) {
      if (typeof value !== 'string') return super.fill(value, start, end);
      const bytes = bytesOf(value, encoding);
      for (let i = start || 0; i < (end === undefined ? this.length : end); i++) this[i] = bytes.length ? bytes[(i - (start || 0)) % bytes.length] : 0;
      return this;
    }
    copy(target, targetStart = 0, start = 0, end = this.length) {
      const part = this.subarray(start, Math.min(end, start + target.length - targetStart));
      target.set(part, targetStart);
      return part.length;
    }
    write(text, offset = 0, length = this.length - offset, encoding = 'utf8') {
      if (typeof offset === 'string') return this.write(text, 0, this.length, offset);
      if (typeof length === 'string') return this.write(text, offset, this.length - offset, length);
      let bytes = bytesOf(text, encoding);
      const room = Math.min(length, this.length - offset);
      if (bytes.length > room) {
        let end = room;
        if (encodingOf(encoding) === 'utf8') while (end > 0 && (bytes[end] & 0xc0) === 0x80) end--;      // no half of a character
        bytes = bytes.subarray(0, end);
      }
      this.set(bytes, offset);
      return bytes.length;
    }
    indexOf(value, from = 0, encoding = 'utf8') {
      if (typeof value === 'number') return super.indexOf(value & 255, from);
      const bytes = typeof value === 'string' ? bytesOf(value, encoding) : value;
      for (let i = from < 0 ? Math.max(0, this.length + from) : from; i <= this.length - bytes.length; i++) {
        if (bytes.every((byte, j) => this[i + j] === byte)) return i;
      }
      return -1;
    }
    includes(value, from, encoding) { return this.indexOf(value, from, encoding) >= 0; }
  }
  for (const [name, size] of Object.entries(NUMBERS)) for (const end of size === 1 ? [''] : ['LE', 'BE']) {
    const viewed = VIEWED[name] || name;
    const view = (buffer, offset) => {
      if (offset < 0 || offset + size > buffer.length) throw new RangeError('The value of "offset" is out of range.');
      return new DataView(buffer.buffer, buffer.byteOffset, buffer.length);
    };
    Buffer.prototype[`read${name}${end}`] = function (offset = 0) { return view(this, offset)[`get${viewed}`](offset, end === 'LE'); };
    Buffer.prototype[`write${name}${end}`] = function (value, offset = 0) { view(this, offset)[`set${viewed}`](offset, value, end === 'LE'); return offset + size; };
  }

  // --- The electron module

  // A module's functions, of those that this Electron has. Where they are on a prototype contextBridge gives the page none of them,
  // since it copies an object's own.
  function withMethods(name, methods, base = Object.prototype) {
    const holder = Object.create(base);
    for (const method of surface.members[name]) holder[method] = methods[method] || (() => unavailable(`${name}.${method}`));
    return holder;
  }
  const ipcRenderer = new EventEmitter();
  if (surface.methodsOn.ipcRenderer === 'prototype') Object.setPrototypeOf(ipcRenderer, withMethods('ipcRenderer', ipcMethods, EventEmitter.prototype));
  else Object.assign(ipcRenderer, withMethods('ipcRenderer', ipcMethods));

  // The bridge's text of a script and its arguments; the page's half checks nothing about them.
  const bridge = bridgeHalf('preload', 'page', window, null, null);
  const exposeInMainWorld = (key, api) => { bridge.request(`{"op":"expose","key":${JSON.stringify(String(key))},"v":${bridge.encode(api)}}`); };
  const bridgeMethods = {
    exposeInMainWorld,
    exposeInIsolatedWorld(world, key, api) { if (world === 0) exposeInMainWorld(key, api); else unavailable('contextBridge.exposeInIsolatedWorld', `: world ${String(world)} gets no ${String(key)}`); },
    executeInMainWorld(script) {
      if (script === null || typeof script !== 'object') throw new TypeError('Invalid script');
      if (typeof script.func !== 'function') throw new TypeError("Function 'func' is required in script");
      if (script.args !== undefined && !Array.isArray(script.args)) throw new TypeError("'args' must be an array");
      const source = Function_.prototype.toString.call(script.func);
      return bridge.request(`{"op":"run","src":${JSON.stringify(source)},"args":${bridge.encodeAll(script.args || [])}}`);
    },
  };

  // The view's zoom, which the app's main process sets too. Electron's level is the power of 1.2. Only asking takes a prompt,
  // which ends full screen and a pointer lock (UNVERIFIED: F15); a post before it arrives first (UNVERIFIED: F3).
  function zoom() {
    const answer = host.ask('zoom');
    if (answer === null) throw new Error('webFrame: no answer from the app about the zoom');
    if ('e' in answer) throw new Error(answer.e);
    return clone.decode(answer.a);
  }
  function setZoom(given, factor) {
    if (typeof given !== 'number' || !Number.isFinite(factor)) throw new TypeError('the zoom must be a finite number');
    if (factor < Number.EPSILON) throw new Error("'zoomFactor' must be a double greater than 0.0");
    host.post('zoom', undefined, undefined, clone.encode(factor));
  }

  // insertCSS is a style element before all that the page has, so that the page's own rules win over an equal one, as in Electron.
  // One that comes before the document has an element waits for it.
  const styles = new Map();        // by key, in the order they came
  const rootOf = getter(Document.prototype, 'documentElement');
  function place(style) {
    const root = rootOf(document);
    const last = [...styles.values()].filter((each) => each.parentNode === root).pop();
    root.insertBefore(style, last ? last.nextSibling : root.firstChild);
    if (style.sheet) return;
    style.remove();
    throw new Error('webFrame.insertCSS: the page does not allow the style');
  }
  const waiting = new Set();
  const forRoot = new MutationObserver(placeWaiting);
  function placeWaiting() {
    if (rootOf(document) === null) return;
    forRoot.disconnect();
    for (const key of waiting) try { place(styles.get(key)); } catch (error) { styles.delete(key); console.error(error); }
    waiting.clear();
  }
  function insertCSS(css, options) {
    const { cssOrigin = 'author' } = options || {};
    if (cssOrigin === 'user') unavailable('webFrame.insertCSS with cssOrigin user');
    if (cssOrigin !== 'author') throw new TypeError(`webFrame.insertCSS: no cssOrigin ${cssOrigin}`);
    const style = createElement(document, 'style');
    style.textContent = String(css);
    const key = `recaulk-css-${nextId++}`;
    if (rootOf(document) === null) {
      waiting.add(key);
      forRoot.observe(document, { childList: true });
    } else {
      placeWaiting();
      place(style);
    }
    styles.set(key, style);
    return key;
  }
  function removeInsertedCSS(key) {
    waiting.delete(key);
    if (styles.has(key)) styles.get(key).remove();
    styles.delete(key);
  }

  const frameMethods = {
    executeJavaScript(code, ...rest) {
      const result = new Promise((resolve) => { resolve(bridge.request(`{"op":"eval","src":${JSON.stringify(String(code))}}`)); });
      const callback = typeof rest[0] === 'boolean' ? rest[1] : rest[0];
      if (typeof callback === 'function') result.then((value) => callback(value, undefined), (error) => callback(undefined, error)).catch((e) => console.error(e));
      return result;
    },
    // A page cannot be pinched larger here, which is what apps ask for with 1, 1.
    setVisualZoomLevelLimits(least, most) { if (least !== 1 || most !== 1) unavailable('webFrame.setVisualZoomLevelLimits'); },
    setZoomFactor(factor) { setZoom(factor, factor); },
    setZoomLevel(level) { setZoom(level, 1.2 ** level); },
    getZoomFactor: () => zoom(),
    getZoomLevel: () => Math.round(Math.log(zoom()) / Math.log(1.2) * 1e9) / 1e9 + 0,
    insertCSS,
    removeInsertedCSS,
  };

  const [sizeOf, nameOf, modifiedOf] = [getter(Blob.prototype, 'size'), getter(File.prototype, 'name'), getter(File.prototype, 'lastModified')];
  const webUtils = {
    // As the host noted them: by name, size and time, which is all that a File tells. Files that share all three have no path here.
    getPathForFile(file) {
      if (!(file instanceof Blob)) throw new TypeError('getPathForFile expected to receive a File object but one was not provided');
      if (!(file instanceof File)) return '';
      const [name, size, modified] = isCrossed(file) ? [file.name, file.size, file.lastModified] : [nameOf(file), sizeOf(file), modifiedOf(file)];
      // WebKit's File tells its time in whole seconds, by reading WebCore/fileapi/File.cpp (UNVERIFIED). So every file of that
      // second is meant.
      const sameTime = (noted) => noted === modified || (modified % 1000 === 0 && noted - noted % 1000 === modified);
      const paths = new Set(files.filter((noted) => noted.name === name && noted.size === size && sameTime(noted.modified)).map((noted) => noted.path));
      if (paths.size > 1) throw new Error(`webUtils.getPathForFile: cannot tell which file ${name} is, of ${paths.size} with its name, size and time`);
      return paths.size ? [...paths][0] : '';
    },
  };

  const METHODS = { contextBridge: bridgeMethods, webFrame: frameMethods, webUtils };
  // The preloads run in the main frame only, which has nothing above it or beside it.
  const PROPERTIES = { 'webFrame.top': (frame) => frame, 'webFrame.parent': () => null, 'webFrame.nextSibling': () => null };
  function moduleOf(name) {
    if (name === 'ipcRenderer') return ipcRenderer;
    const methods = withMethods(name, METHODS[name] || {});
    const module = surface.methodsOn[name] === 'prototype' ? Object.create(methods) : methods;
    for (const property of surface.properties[name] || []) {
      const what = `${name}.${property}`;
      Object.defineProperty(methods, property, { get: () => (PROPERTIES[what] ? PROPERTIES[what](module) : unavailable(what)), configurable: true });
    }
    return module;
  }
  const electron = Object.fromEntries(surface.modules.electron.map((name) => [name, moduleOf(name)]));

  const process = new EventEmitter();
  const known = {
    argv, env, versions, version: `v${versions.node}`, arch: 'x64', platform: 'darwin', execPath: argv[0] || '', type: 'renderer', sandboxed: true,
    isMainFrame: true, contextIsolated: true, contextId: `${viewId}-${host.documentId()}`, noDeprecation: undefined,
    pid: 0,      // no public API gives the page's process
    log: (message) => { console.log(String(message)); },
    getSystemVersion: () => (systemVersion === undefined ? unavailable('process.getSystemVersion') : systemVersion),
    uptime: () => (Date.now() - started) / 1000,
  };
  for (const key of surface.processKeys) own(process, key, key in known ? known[key] : () => unavailable(`process.${key}`));

  const builtins = { electron, events: EventEmitter, timers, url };
  const modules = new Map();
  for (const name of Object.keys(surface.modules)) modules.set(name, builtins[name.split('/')[0]]);
  if (surface.nodePrefix) for (const name of ['events', 'timers', 'url']) modules.set(`node:${name}`, builtins[name]);
  function require(name) {
    if (!modules.has(name)) throw new Error(`module not found: ${name}`);
    return modules.get(name);
  }

  // --- The preloads

  function report(path, error) {
    console.error(`Unable to load preload script: ${path}`);
    console.error(error);
    let a;
    try { a = clone.encode([path, error]); } catch { a = clone.encode([path, new Error(String(error))]); }
    if (host.connected()) host.post('preload-error', undefined, undefined, a);
  }
  // A listener that throws stops no other event, and its error is the preload's and not the page's.
  function emit(name) { try { process.emit(name); } catch (error) { console.error(error); } }
  function runPreloads() {
    for (const { path, source } of preloads) {
      const exports = {};
      const given = { require, process, Buffer, global: window, setImmediate, clearImmediate, exports, module: { exports } };
      try {
        const run = Function_(...surface.globals, `${source}\n//# sourceURL=${encodeURI(path)}`);
        apply(run, undefined, surface.globals.map((name) => given[name]));
      } catch (error) { report(path, error); }
    }
    emit('loaded');
    emit('document-start');
  }

  // The preloads run as soon as the page's half is there, whose script may run before this one or after it. Then what they
  // expose is in the page at once, and exposing a key that the page has can throw.
  const GIVE = `recaulk-give-${nonce}`;
  const HELLO = `recaulk-hello-${nonce}`;
  const node = createElement(document, 'span');
  let ran = false;
  function start() {
    if (ran) return;
    dispatch(document, new MouseEvent(GIVE, { relatedTarget: node }));
    if (getAttribute(node, 'taken') === null) return;
    ran = true;
    unlisten(document, HELLO, start, true);
    bridge.attach(node);
    runPreloads();
  }
  const onParsed = (event) => {
    if (!event.isTrusted) return;
    if (!ran) {
      ran = true;
      unlisten(document, HELLO, start, true);
      console.error('contextBridge: the page\'s half never ran, so nothing can be exposed');
      runPreloads();
    }
    emit('document-end');
  };
  const persisted = getter(PageTransitionEvent.prototype, 'persisted');
  const onPagehide = (event) => { if (event.isTrusted && !persisted(event)) emit('exit'); };
  function hear() {
    listen(document, 'DOMContentLoaded', onParsed, true);
    listen(window, 'pagehide', onPagehide, true);
  }

  Object.defineProperty(window, MARK, { value: Object.freeze({ deliver, again() { host.again(); hear(); } }) });
  hear();
  listen(document, HELLO, start, true);
  start();
}
