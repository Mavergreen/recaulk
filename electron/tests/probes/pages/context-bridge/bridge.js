// spec: probe.m "context-bridge" -- the two halves of a contextBridge, one file. The host evaluates it as the body
//       of `function (recaulkRole, recaulkNonce)`, with a nonce of its own making:
//   - role "preload": injected at document start, main frame only, into the world "preload". It creates a
//     detached element, the channel node, held only in closures, and waits for one handshake;
//   - role "page": injected right after it, at document start, main frame only, into the page world, so before
//     any page script; or, where that is unavailable, evaluated by the host in the page world when the
//     preload's "expose" message arrives (in the late control view, its "parsed" message). It sends a "hello" event on document named by
//     the nonce; the preload answers at once with a MouseEvent whose relatedTarget is the node, after writing the
//     exposed keys and function names into the node's attribute k. The page half installs one stub per function.
//   - a call writes its JSON request into the node's attribute q-<receiver> and dispatches "to-<receiver>" on
//     the node, which is synchronous; the receiver's listener writes its JSON reply into r-<receiver> before
//     dispatchEvent returns. Functions and promises cross as ids in the sender's table; a promise settles by a
//     later "settle" request.
// The page-world half captures every built-in it uses when it is installed, and calls them with the captured
// Reflect.apply, so that page tampering after that never runs in a call. Installed before any page script, no
// page tampering comes before it. It calls page functions inside a dispatch on a throwaway element, so that
// window.event, which a page callback can read, is never the channel's event. Both halves are strict, so a page
// function's .caller is null.
// platform: measured on the dev box's Aqua WebKit 9625.2.8.11.9.3 (Task 4 report's mutants): a page callback's
//   window.event is the throwaway's event; without the throwaway it is the channel's, and the page forges calls.
//   The guest passed this mode on 9625.2.8.11.9.1 and 9625.2.8.11.9.3 (run 51791824941), without the mutants
//   (UNVERIFIED there).
(function () {
  'use strict';

  function side(role, nonce, exposed, noted) {
    'use strict';
    var apply = Reflect.apply, gopd = Object.getOwnPropertyDescriptor, getProto = Object.getPrototypeOf;
    var defineProperty = Object.defineProperty, keysOf = Object.keys, freeze = Object.freeze;
    var hasOwn = Object.prototype.hasOwnProperty;
    var toStr = Object.prototype.toString, stringify = JSON.stringify, parse = JSON.parse;
    var ET = EventTarget.prototype, El = Element.prototype;
    var dispatch = ET.dispatchEvent, listen = ET.addEventListener, unlisten = ET.removeEventListener;
    var setAttr = El.setAttribute, getAttr = El.getAttribute, delAttr = El.removeAttribute, hasAttr = El.hasAttribute;
    var create = Document.prototype.createElement, doc = document, win = window;
    var Ev = Event, MouseEv = MouseEvent, relatedTarget = gopd(MouseEvent.prototype, 'relatedTarget').get;
    var DateC = Date, getTime = Date.prototype.getTime, ErrorC = Error, TypeErrorC = TypeError;
    var Buffer = ArrayBuffer, Bytes = Uint8Array, bytesLength = gopd(getProto(Uint8Array.prototype), 'length').get;
    var PromiseC = Promise, then = Promise.prototype.then, StringC = String, isFinite_ = isFinite;
    var other = role === 'page' ? 'preload' : 'page';
    var node = null, fns = Object.create(null), pending = Object.create(null), nextId = 1;

    function own(object, name, value) {
      defineProperty(object, name, {__proto__: null, value: value, writable: true, enumerable: true,
                                    configurable: true});
    }
    function str(text) {
      return stringify(StringC(text));  // a primitive string: stringify reads no toJSON
    }

    // Values to JSON text, built as text: no intermediate object meets a page-world toJSON or setter.
    function enc(x) {
      var t = typeof x, i, n, out, ks;
      if (x === null) return 'null';
      if (t === 'undefined') return '{"$":"u"}';
      if (t === 'boolean') return x ? 'true' : 'false';
      if (t === 'number') return isFinite_(x) ? StringC(x) : 'null';
      if (t === 'string') return str(x);
      if (t === 'function') {
        n = nextId++;
        fns[n] = x;
        return '{"$":"f","id":' + n + '}';
      }
      if (t !== 'object') return '{"$":"u"}';  // symbols and bigints are dropped
      var kind = apply(toStr, x, []);
      if (kind === '[object Promise]') {
        n = nextId++;
        apply(then, x, [function (v) { settle(n, true, v); }, function (e) { settle(n, false, e); }]);
        return '{"$":"p","id":' + n + '}';
      }
      if (kind === '[object Date]') return '{"$":"d","v":' + StringC(apply(getTime, x, [])) + '}';
      if (kind === '[object Error]') return '{"$":"e","m":' + str(x.message) + '}';
      if (kind === '[object ArrayBuffer]') {
        var bytes = new Bytes(x), length = apply(bytesLength, bytes, []);
        out = '';
        for (i = 0; i < length; i++) out += (i ? ',' : '') + StringC(bytes[i]);
        return '{"$":"b","v":[' + out + ']}';
      }
      if (kind === '[object Array]') {
        out = '';
        for (i = 0, n = x.length; i < n; i++) out += (i ? ',' : '') + enc(x[i]);
        return '{"$":"a","v":[' + out + ']}';
      }
      out = '';
      ks = keysOf(x);
      for (i = 0; i < ks.length; i++) out += (i ? ',' : '') + str(ks[i]) + ':' + enc(x[ks[i]]);
      return '{"$":"o","v":{' + out + '}}';
    }
    function encArgs(args) {
      var out = '', i;
      for (i = 0; i < args.length; i++) out += (i ? ',' : '') + enc(args[i]);
      return '[' + out + ']';
    }

    // JSON values back to this world's values; objects and arrays arrive frozen, as Electron's copies do.
    function dec(v) {
      var i, out, ks;
      if (v === null || typeof v !== 'object') return v;
      var tag = v.$;
      if (tag === 'u') return undefined;
      if (tag === 'f') return proxy(v.id);
      if (tag === 'p') {
        var id = v.id;
        return new PromiseC(function (resolve, reject) {
          pending[id] = {__proto__: null, resolve: resolve, reject: reject};
        });
      }
      if (tag === 'd') return new DateC(v.v);
      if (tag === 'e') return new ErrorC(v.m);
      if (tag === 'b') {
        var buffer = new Buffer(v.v.length), bytes = new Bytes(buffer);
        for (i = 0; i < v.v.length; i++) bytes[i] = v.v[i];
        return buffer;
      }
      if (tag === 'a') {
        out = [];
        for (i = 0; i < v.v.length; i++) own(out, i, dec(v.v[i]));
        return freeze(out);
      }
      out = {};
      ks = keysOf(v.v);
      for (i = 0; i < ks.length; i++) own(out, ks[i], dec(v.v[ks[i]]));
      return freeze(out);
    }
    function decArgs(list) {
      var out = [], i;
      for (i = 0; i < list.length; i++) own(out, i, dec(list[i]));
      return out;
    }

    // One synchronous request to the other world; its reply, or what it threw, thrown here.
    function request(text) {
      apply(setAttr, node, ['q-' + other, text]);
      apply(delAttr, node, ['r-' + other]);
      apply(dispatch, node, [new Ev('to-' + other)]);
      var reply = apply(getAttr, node, ['r-' + other]);
      apply(delAttr, node, ['r-' + other]);
      if (reply === null) throw new TypeErrorC('contextBridge: the other world did not answer');
      var r = parse(reply);
      if (r.ok === true) return dec(r.v);
      throw dec(r.e);
    }
    function proxy(id) {
      return function () {
        return request('{"op":"fn","id":' + StringC(id) + ',"args":' + encArgs(arguments) + '}');
      };
    }
    function settle(id, ok, value) {
      request('{"op":"settle","id":' + StringC(id) + ',"ok":' + (ok ? 'true' : 'false') + ',"v":' + enc(value) +
              '}');
    }

    function handle(m) {
      if (m.op === 'call' && role === 'preload') {
        var target = apply(hasOwn, exposed, [m.key]) ? exposed[m.key] : null;
        if (!target || !apply(hasOwn, target, [m.name]) || typeof target[m.name] !== 'function')
          throw new TypeErrorC('contextBridge: no such function');
        return apply(target[m.name], target, decArgs(m.args));
      }
      if (m.op === 'fn') {
        if (typeof fns[m.id] !== 'function') throw new TypeErrorC('contextBridge: no such function');
        return apply(fns[m.id], undefined, decArgs(m.args));
      }
      if (m.op === 'settle') {
        var p = pending[m.id];
        delete pending[m.id];
        if (p) apply(m.ok ? p.resolve : p.reject, undefined, [dec(m.v)]);
        return undefined;
      }
      throw new TypeErrorC('contextBridge: refused');
    }
    function answer() {
      var out;
      try {
        out = '{"ok":true,"v":' + enc(handle(parse(apply(getAttr, node, ['q-' + role])))) + '}';
      } catch (e) {
        out = '{"ok":false,"e":' + enc(e !== null && typeof e === 'object' ? e : new ErrorC(StringC(e))) + '}';
      }
      apply(setAttr, node, ['r-' + role, out]);
    }
    // In the page world, page code runs only inside a dispatch on a throwaway element.
    function shielded() {
      var throwaway = apply(create, doc, ['span']);
      apply(listen, throwaway, ['run', answer]);
      apply(dispatch, throwaway, [new Ev('run')]);
    }

    var hello = 'recaulk-hello-' + nonce, give = 'recaulk-give-' + nonce;
    // The two halves' document-start scripts run in no fixed order (measured: Task 4 report), so whichever comes
    // second completes the handshake: the preload offers the node at once and again on each hello, until the
    // page half has taken it (and removed k).
    if (role === 'preload') {
      node = apply(create, doc, ['span']);
      apply(listen, node, ['to-preload', answer]);
      var offer = function () {
        var names = {}, ks = keysOf(exposed), k;
        for (k = 0; k < ks.length; k++) names[ks[k]] = keysOf(exposed[ks[k]]);
        apply(setAttr, node, ['k', stringify(names)]);
        apply(dispatch, doc, [new MouseEv(give, {relatedTarget: node})]);
        return !apply(hasAttr, node, ['k']);
      };
      // One handshake, then the nonce opens nothing.
      var onHello = function () {
        if (!offer()) return;
        apply(unlisten, doc, [hello, onHello, true]);
        noted('handshake');
      };
      if (offer()) noted('page-half-first');
      else apply(listen, doc, [hello, onHello, true]);
      return;
    }
    var onGive = function (e) {
      if (node) return;
      node = apply(relatedTarget, e, []);
      if (!node) return;
      apply(unlisten, doc, [give, onGive, true]);
      expose();
    };
    apply(listen, doc, [give, onGive, true]);
    apply(dispatch, doc, [new Ev(hello)]);
    return node ? 'installed' : 'waiting for the preload';

    // Installs one stub per exposed function, from the keys the preload wrote into k.
    function expose() {
      var keys = parse(apply(getAttr, node, ['k']));
      apply(delAttr, node, ['k']);
      apply(listen, node, ['to-page', shielded]);
      var ks = keysOf(keys), k, j;
      for (k = 0; k < ks.length; k++) {
        var api = {}, names = keys[ks[k]];
        for (j = 0; j < names.length; j++) {
          own(api, names[j], (function (key, name) {
            return function () {
              return request('{"op":"call","key":' + str(key) + ',"name":' + str(name) + ',"args":' +
                             encArgs(arguments) + '}');
            };
          })(ks[k], names[j]));
        }
        // writable and configurable, as electron/upstream/runtime/js/renderer.js:123-128 leaves them
        defineProperty(win, ks[k], {__proto__: null, value: freeze(api), writable: true, enumerable: true,
                                    configurable: true});
      }
    }
  }

  if (recaulkRole === 'page') return side('page', recaulkNonce, null, null);

  // The preload: what the probe's page calls, and what it records of what arrived here. order is what it saw
  // happen, first to last; sentinel counts every call of sentinel(tag), all of them and by tag.
  var facts = {sentinel_calls: 0, sentinel_tags: {}, kinds: {}, page_promise: false, polluted: false, order: [],
               handshakes: 0};
  function noted(step) {
    facts.order.push(step);
  }
  // Only the handshake itself counts one: the page may mark('handshake') into order, never into handshakes.
  function handshook(step) {
    facts.handshakes++;
    noted(step);
  }
  noted('preload');
  var held = null;
  function kindOf(x, want) {
    if (x instanceof Date) return x.getTime() === want.getTime() ? 'Date' : 'Date:wrong';
    if (x instanceof Error) return x.message === want.message ? 'Error' : 'Error:wrong';
    if (x instanceof ArrayBuffer) {
      var a = new Uint8Array(x), b = new Uint8Array(want);
      return a.length === b.length && a.every(function (v, i) { return v === b[i]; }) ? 'ArrayBuffer' : 'ArrayBuffer:wrong';
    }
    if (Array.isArray(x) || (x !== null && typeof x === 'object'))
      return JSON.stringify(x) === JSON.stringify(want) ? 'equal' : 'different';
    return typeof x;
  }
  function notePollution(x) {
    // the page world's Object.prototype, toJSON and JSON must not show here, on a value or on this world
    var seen = ({}).polluted !== undefined || ({}).toJSON !== undefined || JSON.parse('1') !== 1 ||
        (x !== null && typeof x === 'object' && ('polluted' in x || 'toJSON' in x));
    if (seen) facts.polluted = true;
  }
  var expected = {date: new Date(86400000), error: new Error('boom'),
                  array_buffer: new Uint8Array([1, 2, 254]).buffer, nested: [1, [2, {c: [3, {d: 'e'}]}]]};
  var exposed = {
    add: function (a, b) { notePollution(null); return a + b; },
    mutate: function (o) {
      facts.frozen = Object.isFrozen(o) && Object.isFrozen(o.inner);
      try { o.a = 99; } catch (e) {}
      held = o;
      return o;
    },
    peek: function () { return held.inner.b; },
    echo: function (name, x) { facts.kinds[name] = kindOf(x, expected[name]); return x; },
    thrower: function () { throw new Error('boom'); },
    callWith: function (cb, v) { return cb(v) + '!'; },
    makeAdder: function (n) { return function (m) { return n + m; }; },
    later: function (v) { return new Promise(function (resolve) { setTimeout(function () { resolve(v); }, 0); }); },
    awaitIt: function (p) {
      p.then(function (v) { facts.page_promise = v === 'page-value'; });
      return true;
    },
    inspect: function (x) { notePollution(x); return true; },
    sentinel: function (tag) {
      facts.sentinel_calls++;
      tag = String(tag);
      facts.sentinel_tags[tag] = (facts.sentinel_tags[tag] || 0) + 1;
      return 'sentinel';
    },
    mark: function (step) { noted(String(step)); return true; },  // order only
    finish: function () {
      window.webkit.messageHandlers.bridge.postMessage({kind: 'done', facts: facts}).catch(function () {});
      return true;
    },
  };

  side('preload', recaulkNonce, {api: exposed}, handshook);
  // After this script's turn: the host installs the page half now only where it could not at document start.
  Promise.resolve().then(function () {
    noted('preload-microtask');
    window.webkit.messageHandlers.bridge.postMessage({kind: 'expose'}).catch(function () {});
  });
  // After every script the parser ran: the late control view's install waits for this, so that it is late.
  document.addEventListener('DOMContentLoaded', function () {
    noted('parsed');
    window.webkit.messageHandlers.bridge.postMessage({kind: 'parsed'}).catch(function () {});
  });
})();
