'use strict';
// What the scripts of a WKWebView's three worlds share: contextBridge's two halves, and the way to the host.
//
// The engine injects, for each world, one text:
//   (function (module) { CLONE.JS WORLD-COMMON.JS return (WORLD-NAME.JS)(ARGUMENT); })()
// so that clone and worlds are names that only the world's own script sees. module is there to be undefined: clone.js would
// hand itself to a page's own `module`.
//
// The page owns its world: every prototype and global, once our script has run. So the page's half takes each built-in it uses
// when it loads, and calls it bound; it writes text and not objects, since a page can put toJSON and setters on
// Object.prototype; and once loaded it runs no for-of, spread or RegExp method. The secrets and tokens are never in this world.
// An opener on the same origin may have been here before our script (UNVERIFIED), and learnt the nonce and the node. So neither
// is the boundary: what the preload's half accepts is.
const worlds = (() => {
  const { apply } = Reflect;
  const { bind, call } = Function.prototype;
  // f's `this` as its first argument.
  const uncurry = (f) => apply(bind, call, [f]);
  const method = (owner, name) => uncurry(owner[name]);
  const { create, defineProperty, freeze, getOwnPropertyDescriptor, keys, setPrototypeOf } = Object;
  const getter = (owner, name) => uncurry(getOwnPropertyDescriptor(owner, name).get);
  const { isArray } = Array;
  const { isView } = ArrayBuffer;
  const { parse, stringify } = JSON;
  const [BigInt_, Error_, Event_, File_, Map_, Promise_, String_, TypeError_] =
    [BigInt, Error, Event, File, Map, Promise, String, TypeError];
  const kindOf = method(Object.prototype, 'toString');
  const slice = method(String.prototype, 'slice');
  const then = method(Promise.prototype, 'then');
  const mapGet = method(Map.prototype, 'get');
  const mapSet = method(Map.prototype, 'set');
  const weakGet = method(WeakMap.prototype, 'get');
  const weakSet = method(WeakMap.prototype, 'set');
  const register = method(FinalizationRegistry.prototype, 'register');
  const listen = method(EventTarget.prototype, 'addEventListener');
  const unlisten = method(EventTarget.prototype, 'removeEventListener');
  const dispatch = method(EventTarget.prototype, 'dispatchEvent');
  const getAttribute = method(Element.prototype, 'getAttribute');
  const setAttribute = method(Element.prototype, 'setAttribute');
  const removeAttribute = method(Element.prototype, 'removeAttribute');
  // A document's own properties give way to an element's name in it, so nothing is called as document.x().
  const createElement = method(Document.prototype, 'createElement');
  const nodeType = getter(Node.prototype, 'nodeType');
  const blobSize = getter(Blob.prototype, 'size');
  const blobType = getter(Blob.prototype, 'type');
  const fileName = getter(File.prototype, 'name');
  const fileModified = getter(File.prototype, 'lastModified');
  const Registry = FinalizationRegistry;
  const WeakMap_ = WeakMap;

  const quote = (text) => stringify(text);      // of a string only: then stringify asks no toJSON
  const list = () => setPrototypeOf([], null);  // writing to it runs nobody's setter
  function own(object, key, value) {
    defineProperty(object, key, { __proto__: null, value, writable: true, enumerable: true, configurable: true });
  }
  function takes(read, value) {
    try { read(value); return true; } catch { return false; }
  }

  // --- contextBridge
  //
  // The two worlds share an element that is in no document. A call writes its text into the attribute q-WORLD and sends the
  // element the event to-WORLD, which runs the other world's half before dispatchEvent returns; the answer is in r-WORLD.
  // No object crosses, so neither world ever holds the other's. The rules of what is copied and how are Electron's, from
  // shell/renderer/api/electron_api_context_bridge.cc at v28.3.3 and v44.12.2.
  //
  //   call:   {"op":"fn","id":n,"args":[V...]}    {"op":"settle","id":n,"ok":bool,"v":V}    {"op":"drop","id":n}
  //           and to the page only: {"op":"expose","key":s,"v":V}  {"op":"run","src":s,"args":[V...]}  {"op":"eval","src":s}
  //   answer: {"ok":true,"v":V} or {"ok":false,"m":message}
  //   V:      a JSON string, boolean, null or number, or by its $: u undefined; n a number JSON lacks; i a BigInt; o an object;
  //           a an array; f a function of the sender's, by id; b one of the receiver's own; p a promise of the sender's; e an
  //           error; c what clone.js carries; file a File without its bytes; r the nth object of this message.
  const MAX_DEPTH = 1000;
  const TOO_DEEP = 'Electron contextBridge recursion depth exceeded.  Nested objects deeper than 1000 are not supported.';
  const UNKNOWN = 'An unknown exception occurred in the isolated context, an error occurred but a valid exception was not thrown.';
  // What Electron does not copy key by key, by the name the language gives it.
  const CLONED = create(null);
  for (const name of ['Arguments', 'ArrayBuffer', 'BigInt', 'Boolean', 'DataView', 'Date', 'Generator', 'Map', 'Map Iterator', 'Number', 'RegExp',
    'Set', 'Set Iterator', 'SharedArrayBuffer', 'String', 'Symbol', 'WeakMap', 'WeakRef', 'WeakSet', 'WebAssembly.Memory', 'WebAssembly.Module'])
    CLONED[name] = true;

  function messageOf(thrown) {
    try {
      const message = thrown !== null && (typeof thrown === 'object' || typeof thrown === 'function') ? thrown.message : undefined;
      if (typeof message === 'string') return message;
    } catch { /* a getter of the page's */ }
    return UNKNOWN;
  }

  // A File's name, type and size. Its bytes stay behind, and reading them says so.
  const crossed = new WeakMap_();
  function fileWithoutBytes({ name, type, size, lastModified }) {
    const file = create(File_.prototype);
    own(file, 'name', name); own(file, 'type', type); own(file, 'size', size); own(file, 'lastModified', lastModified);
    weakSet(crossed, file, true);
    for (let i = 0; i < READS.length; i++) {
      own(file, READS[i], () => { throw new Error_(`File.${READS[i]} is not available for a File that crossed contextBridge`); });
    }
    return freeze(file);
  }
  const isCrossed = (value) => weakGet(crossed, value) === true;
  const READS = freeze(['arrayBuffer', 'bytes', 'slice', 'stream', 'text']);

  // One half. serve(message, half) answers the calls that only this world takes; wrap(run) runs the other world's calls.
  function bridgeHalf(me, other, self, wrap, serve) {
    const [ASK, REPLY, TO] = [`q-${other}`, `r-${other}`, `to-${other}`];
    const [ASKED, REPLIED] = [`q-${me}`, `r-${me}`];
    const functions = create(null);           // ours that the other world was given: {f, self} by id
    const pending = create(null);             // promises made here for the other world's: {resolve, reject} by its id
    const theirs = new WeakMap_();            // functions made here for the other world's, and their ids
    const drops = new Registry((id) => { try { request(`{"op":"drop","id":${id}}`); } catch { /* the page is going */ } });
    let nextId = 1;
    let node = null;

    // V as text. One encoder for each message, since the numbers of its objects are the message's own.
    function encoder() {
      const seen = new Map_();
      let count = 0;
      const enc = (x, parent, depth) => {
        if (x === null) return 'null';
        const type = typeof x;
        if (type === 'undefined') return '{"$":"u"}';
        if (type === 'boolean') return x ? 'true' : 'false';
        if (type === 'string') return quote(x);
        if (type === 'number') return x - x === 0 && (x !== 0 || 1 / x > 0) ? `${x}` : `{"$":"n","v":"${x === 0 ? '-0' : x}"}`;
        if (type === 'bigint') return `{"$":"i","v":"${x}"}`;
        if (type === 'symbol') throw new TypeError_('contextBridge: a symbol cannot cross');
        if (depth >= MAX_DEPTH) throw new TypeError_(TOO_DEEP);
        const known = mapGet(seen, x);
        if (known !== undefined) return `{"$":"r","n":${known}}`;
        mapSet(seen, x, count++);
        if (type === 'function') {
          const id = weakGet(theirs, x);
          if (id !== undefined) return `{"$":"b","id":${id}}`;
          functions[nextId] = { __proto__: null, f: x, self: parent };
          return `{"$":"f","id":${nextId++}}`;
        }
        if (isArray(x)) {
          const { length } = x;
          let out = '';
          for (let i = 0; i < length; i++) out += (i ? ',' : '') + enc(x[i], x, depth + 1);
          return `{"$":"a","v":[${out}]}`;
        }
        const says = kindOf(x);
        const kind = slice(says, 8, says.length - 1);
        if (kind === 'Promise') {
          const id = nextId++;
          then(x, (v) => settle(id, true, v), (e) => settle(id, false, e));
          return `{"$":"p","id":${id}}`;
        }
        if (kind === 'Error') return `{"$":"e","m":${quote(messageOf(x))}}`;
        if (isView(x) || CLONED[kind]) return `{"$":"c","v":${quote(clone.encode(x))}}`;
        const file = weakGet(crossed, x) ? x : takes(fileName, x) &&
          { __proto__: null, name: fileName(x), type: blobType(x), size: blobSize(x), lastModified: fileModified(x) };
        if (file) return `{"$":"file","name":${quote(file.name)},"type":${quote(file.type)},"size":${file.size},"lastModified":${file.lastModified}}`;
        if (takes(blobSize, x)) throw new TypeError_('contextBridge: a Blob cannot cross');
        if (takes(nodeType, x) && nodeType(x) === 1) throw new TypeError_('contextBridge: an element cannot cross');
        const names = keys(x);
        let out = '';
        for (let i = 0; i < names.length; i++) out += `${i ? ',' : ''}${quote(names[i])}:${enc(x[names[i]], x, depth + 1)}`;
        return `{"$":"o","v":{${out}}}`;
      };
      return enc;
    }
    function encodeAll(values) {
      const enc = encoder();
      let out = '';
      for (let i = 0; i < values.length; i++) out += (i ? ',' : '') + enc(values[i], self, 0);
      return `[${out}]`;
    }

    // V as this world's value. In the preload's world the text may be the page's own, so nothing about it is believed.
    const refuse = () => { throw new TypeError_('contextBridge: refused'); };
    const idOf = (id) => (typeof id === 'number' && id >>> 0 === id && id > 0 ? id : refuse());
    const textOf = (text) => (typeof text === 'string' ? text : refuse());
    function decoder(freezing) {
      const made = list();
      let count = 0;
      const keep = (value) => { made[count++] = value; return value; };
      const seal = (value) => (freezing ? freeze(value) : value);
      const dec = (v, depth) => {
        if (v === null || typeof v !== 'object') return v;
        if (depth > MAX_DEPTH) refuse();
        switch (v.$) {
          case 'u': return undefined;
          case 'n': return v.v === 'NaN' ? NaN : v.v === '-0' ? -0 : v.v === 'Infinity' ? Infinity : v.v === '-Infinity' ? -Infinity : refuse();
          case 'i': return BigInt_(textOf(v.v));
          case 'r': return typeof v.n === 'number' && v.n >>> 0 === v.n && v.n < count ? made[v.n] : refuse();
          case 'f': return seal(keep(proxy(idOf(v.id))));
          case 'b': return keep((functions[idOf(v.id)] || refuse()).f);
          case 'p': {
            const id = idOf(v.id);
            if (pending[id]) refuse();
            return seal(keep(new Promise_((resolve, reject) => { pending[id] = { __proto__: null, resolve, reject }; })));
          }
          case 'e': return seal(keep(new Error_(textOf(v.m))));
          case 'c': {
            const value = keep(clone.decode(textOf(v.v)));
            return isView(value) ? value : seal(value);
          }
          case 'file':
            if (typeof v.size !== 'number' || typeof v.lastModified !== 'number') refuse();
            textOf(v.name); textOf(v.type);
            return keep(fileWithoutBytes(v));
          case 'a': {
            if (!isArray(v.v)) refuse();
            const out = keep([]);
            for (let i = 0; i < v.v.length; i++) own(out, i, dec(v.v[i], depth + 1));
            return seal(out);
          }
          case 'o': {
            if (v.v === null || typeof v.v !== 'object' || isArray(v.v)) refuse();
            const out = keep({});
            const names = keys(v.v);
            for (let i = 0; i < names.length; i++) own(out, names[i], dec(v.v[names[i]], depth + 1));
            return seal(out);
          }
          default: return refuse();
        }
      };
      return dec;
    }
    function decodeAll(values) {
      if (!isArray(values)) refuse();
      const dec = decoder(false);
      const out = [];
      for (let i = 0; i < values.length; i++) own(out, i, dec(values[i], 0));
      return out;
    }

    // One call to the other world, and what it gave, or threw.
    function request(text) {
      if (node === null) throw new Error_('contextBridge: this document\'s page is not connected');
      setAttribute(node, ASK, text);
      removeAttribute(node, REPLY);
      dispatch(node, new Event_(TO));
      const reply = getAttribute(node, REPLY);
      removeAttribute(node, REPLY);
      if (reply === null) throw new Error_('contextBridge: the other world did not answer');
      const r = parse(reply);
      if (r.ok !== true) throw new Error_(textOf(r.m));
      return decoder(false)(r.v, 0);
    }
    function proxy(id) {
      const f = (...args) => request(`{"op":"fn","id":${id},"args":${encodeAll(args)}}`);
      weakSet(theirs, f, id);
      register(drops, f, id);
      return f;
    }
    function settle(id, ok, value) {
      let how;
      try { how = `${ok ? 'true' : 'false'},"v":${encoder()(value, self, 0)}`; }
      catch (e) { how = `false,"v":{"$":"e","m":${quote(messageOf(e))}}`; }
      try { request(`{"op":"settle","id":${id},"ok":${how}}`); } catch { /* the page is going */ }
    }

    function handle(m) {
      if (m === null || typeof m !== 'object') refuse();
      switch (m.op) {
        case 'fn': {
          const { f, self: receiver } = functions[idOf(m.id)] || refuse();
          return apply(f, receiver, decodeAll(m.args));
        }
        case 'settle': {
          const id = idOf(m.id);
          const promise = pending[id] || refuse();
          delete pending[id];
          let value;
          try { value = decoder(false)(m.v, 0); } catch (e) { promise.reject(e); return undefined; }
          if (m.ok === true) promise.resolve(value); else promise.reject(value);
          return undefined;
        }
        case 'drop': delete functions[idOf(m.id)]; return undefined;
        default: return serve ? serve(m, half) : refuse();
      }
    }
    // Throws only if the stack is gone: what an event listener throws WebKit reports, and the page may listen for that.
    function answer() {
      let out;
      try { out = `{"ok":true,"v":${encoder()(handle(parse(getAttribute(node, ASKED))), self, 0)}}`; }
      catch (e) { out = `{"ok":false,"m":${quote(messageOf(e))}}`; }
      setAttribute(node, REPLIED, out);
    }

    const half = {
      __proto__: null,
      attach(element) { node = element; listen(node, `to-${me}`, wrap ? () => wrap(answer) : answer); },
      request, refuse, textOf, decodeAll, encodeAll,
      encode: (value) => encoder()(value, self, 0),
      decodeFrozen: (v) => decoder(true)(v, 0),
    };
    return half;
  }

  // --- The host, from the preload's world and the private one, which the page cannot reach.

  // renewed() is called when WebKit has brought a page back from its cache, under a new token.
  function hostChannel(secret, renewed) {
    const { performance, prompt } = window;
    const { decodeURIComponent, encodeURIComponent } = window;
    const persisted = getter(PageTransitionEvent.prototype, 'persisted');
    let token = null;
    let id = null;

    // Percent-encoded both ways, so that it is ASCII without a backslash: a page in an old Japanese encoding has WebKit turn
    // each one into a yen sign (UNVERIFIED: F14). null if the host did not answer.
    function ask(text) {
      const answer = apply(prompt, window, [`recaulk:${encodeURIComponent(text)}`]);
      return answer === null || answer === undefined ? null : parse(decodeURIComponent(answer));
    }
    function claim() {
      token = id = null;
      const answer = ask(`{"k":"claim","s":${quote(secret)},"o":${performance.timeOrigin}}`);   // o: when this document began
      if (answer !== null) ({ t: token, d: id } = answer);
    }
    // The page can send this window a pageshow of its own making.
    const onPageshow = (event) => { if (event.isTrusted && persisted(event)) { claim(); renewed(); } };
    function again() { listen(window, 'pageshow', onPageshow, true); }

    // {t, k, c, id, a}, without what is undefined.
    function text(kind, channel, number, a) {
      if (token === null) throw new Error_('this document has no connection to the app');
      return `{"t":${quote(token)},"k":${quote(kind)}${channel === undefined ? '' : `,"c":${quote(channel)}`}${
        number === undefined ? '' : `,"id":${number}`}${a === undefined ? '' : `,"a":${quote(a)}`}}`;
    }
    // A handler looked up each time is the current one, whatever became of the document.
    const post = (kind, channel, number, a) => { window.webkit.messageHandlers.recaulk.postMessage(text(kind, channel, number, a)); };

    claim();
    again();
    return { __proto__: null, again, ask: (...message) => ask(text(...message)), post, connected: () => token !== null, documentId: () => id };
  }

  return { __proto__: null, bridgeHalf, hostChannel, getter, listen, unlisten, dispatch, createElement, getAttribute, setAttribute, own, isCrossed };
})();
