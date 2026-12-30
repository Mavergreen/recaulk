'use strict';
// spec: electron/runtime/js/world-{common,page,preload,private}.js -- what a page, a preload and our own helpers can do to
//       each other, and what reaches the host. The hostile page comes first. Each world is a vm context over one stand-in
//       document (worlds-env.js), so this shows our scripts; what WebKit does with them is run B's to show.
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const nodeUrl = require('url');
const NodeEmitter = require('events');
const { View, settle, surfaces, JS } = require('./worlds-env');

const tests = [];
const test = (name, run) => tests.push([name, run]);

const ORDERS = [['page', 'preload', 'private'], ['page', 'private', 'preload'], ['preload', 'page', 'private'],
  ['preload', 'private', 'page'], ['private', 'page', 'preload'], ['private', 'preload', 'page']];
const VERSIONS = Object.keys(surfaces.rows);
// The same test in every order the scripts can run in, since WebKit fixes none.
const inEveryOrder = (name, run) => { for (const order of ORDERS) test(`${name} [${order.join(', ')}]`, () => run(order)); };

const API = `const { contextBridge, ipcRenderer } = require('electron');
  window.calls = [];
  contextBridge.exposeInMainWorld('api', {
    add: (a, b) => { calls.push('add'); return a + b; },
    echo: (x) => { window.last = x; return x; },
    kind: (x) => Object.prototype.toString.call(x),
    callWith: (f, v) => f(v) + '!',
    adder: (n) => (m) => n + m,
    later: (v) => new Promise((resolve) => setTimeout(() => resolve(v), 0)),
    fails: () => Promise.reject(new RangeError('later boom')),
    await: (p) => { p.then((v) => { window.awaited = ['ok', v]; }, (e) => { window.awaited = ['no', e.message]; }); },
    boom: () => { throw new RangeError('boom'); },
    throws: (v) => { throw v; },
    send: (...a) => ipcRenderer.send(...a),
    invoke: (...a) => ipcRenderer.invoke(...a),
    sync: (...a) => ipcRenderer.sendSync(...a),
    keep: (f) => { window.kept = f; },
    same: (f) => f === window.kept,
    nested: { deep: { value: 1, who() { return this.value; } } }, list: [1, [2]], number: 5,
  });
  window.secretOfPreload = 'only here';`;
const withApi = (options = {}) => new View({ preloads: [{ path: '/app/preload.js', source: API }], ...options });

// Hooks everything the page can reach that a script of ours might use, and keeps every string that passes.
const HOOK_ALL = `(() => {
  window.seen = []; window.hooks = 0; window.inCall = false;
  const { apply, ownKeys } = Reflect, { defineProperty, getOwnPropertyDescriptor } = Object, S = String;
  const note = (v) => { if (typeof v === 'string') seen[seen.length] = v; };
  const hook = (f) => function (...a) {
    if (window.inCall) window.hooks++;
    note(this); for (let i = 0; i < a.length; i++) { note(a[i]); if (a[i] && a[i].type) note(S(a[i].type)); }
    const r = new.target ? Reflect.construct(f, a, new.target === undefined ? f : new.target) : apply(f, this, a);
    note(r); return r;
  };
  window.realHooked = [];
  for (const o of [JSON, Reflect, Object, Array, Number, Symbol, Promise, Error, String,
      ...[Object, Function, Array, String, Number, Boolean, Promise, Map, Set, WeakMap, WeakSet, RegExp, Date, Error, ArrayBuffer, Uint8Array,
        Object.getPrototypeOf(Uint8Array), DataView, FinalizationRegistry, EventTarget, Node, Document, Element, Event, MouseEvent]
        .map((c) => c.prototype), globalThis]) {
    for (const k of ownKeys(o)) {
      if (k === 'constructor' || o === globalThis && !/^(addEventListener|removeEventListener|dispatchEvent|prompt|eval|encodeURIComponent|decodeURIComponent|setTimeout|String|Event|MouseEvent|Error|Map|Promise)$/.test(S(k))) continue;
      const d = getOwnPropertyDescriptor(o, k);
      if (!d.configurable) continue;
      if (typeof d.value === 'function') d.value = hook(d.value);
      else if (d.get) d.get = hook(d.get); else continue;
      defineProperty(o, k, d); realHooked[realHooked.length] = S(k);
    }
  }
  for (const k of ['v', 'ok', 'm', 'op', 'id', 'n', 'args', 'key', 'src', '$', 'nonce', 'secret', 'toJSON', 'then', 'value', 'get', 'set', 'writable',
      'enumerable', 'configurable', '0', '1', '2', 'next', 'done', 'resolve', 'reject', 'f', 'self']) {
    defineProperty(Object.prototype, k, { __proto__: null, configurable: true,
      get() { if (window.inCall) window.hooks++; return undefined; },
      set(v) { if (window.inCall) window.hooks++; defineProperty(this, k, { __proto__: null, value: v, writable: true, enumerable: true, configurable: true }); } });
  }
})()`;
const UNHOOK = `for (const k of ['v', 'ok', 'm', 'op', 'id', 'n', 'args', 'key', 'src', '$', 'nonce', 'secret', 'toJSON', 'then', 'value', 'get', 'set',
  'writable', 'enumerable', 'configurable', '0', '1', '2', 'next', 'done', 'resolve', 'reject', 'f', 'self']) delete Object.prototype[k];`;
const secretsOf = (view) => [view.nonce, view.secrets.preload, view.secrets.private, ...view.tokens(), 'doc-', 'recaulk-hello', 'recaulk-give'];
function saw(view) {
  view.page(UNHOOK);
  const seen = view.page('seen').join('\n');
  return secretsOf(view).filter((s) => seen.includes(s));
}

// --- The hostile page

inEveryOrder('a page that hooks every built-in after our scripts sees no secret, and is never asked anything', async (order) => {
  const view = withApi({ order, sync: () => ({ a: view.preload('sameText') }) });
  view.preload(`window.sameText = '{"v":1,"root":4,"nodes":[]}'`);
  view.page(HOOK_ALL);
  assert.ok(view.page('realHooked').length > 200);
  view.page(`inCall = true;
    var r = api.add(2, 3), s = api.callWith((v) => v, 'x'), t = api.sync('ch', 1);
    api.send('ch', 'text');
    inCall = false`);
  assert.deepStrictEqual([view.page('r'), view.page('s'), view.page('t')], [5, 'x!', 4]);
  assert.strictEqual(view.page('hooks'), 0, 'a call ran something of the page\'s');
  assert.strictEqual(view.of('send').length, 1);
  assert.deepStrictEqual(saw(view), []);
});

inEveryOrder('scripts injected again into a page that has hooked everything tell it nothing', (order) => {
  const view = withApi({ order });
  view.page(HOOK_ALL);
  view.documentOpen();
  assert.deepStrictEqual(view.pageErrors, []);
  view.inject();
  const errors = view.pageErrors.map((e) => `${e.message}${e.stack}`).join();
  assert.deepStrictEqual(secretsOf(view).filter((s) => errors.includes(s)), []);
  assert.deepStrictEqual(saw(view), []);
  assert.strictEqual(view.of('claim').length, 2, 'claimed again');
  assert.strictEqual(view.page('api.add(1, 2)'), 3);
});

inEveryOrder('a page that hooks only its events learns no nonce from a second run', (order) => {
  const view = withApi({ order });
  view.page(`window.seen = []; for (const name of ['addEventListener', 'dispatchEvent']) { const real = EventTarget.prototype[name];
    EventTarget.prototype[name] = window[name] = function (first, ...rest) { seen.push(String(first.type || first)); return real.call(this, first, ...rest); }; }
    document.addEventListener('mine', () => {}); document.dispatchEvent(new Event('mine'))`);
  view.documentOpen();
  view.inject();
  assert.deepStrictEqual(view.pageErrors, []);
  assert.deepStrictEqual([...view.page('seen')], ['mine', 'mine'], 'the second run asked the page');
});

inEveryOrder('an event the page makes up is not a page restored', async (order) => {
  const view = withApi({ order });
  view.page(`api.invoke('slow').then(() => { window.answer = 'yes'; }, () => { window.answer = 'no'; });
    window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true }));
    document.dispatchEvent(new Event('DOMContentLoaded'))`);
  await settle();
  assert.strictEqual(view.of('claim').length, 2, 'it made us claim');
  assert.strictEqual(view.page('window.answer'), undefined, 'it ended a call of the preload\'s');
  view.page(`api.send('still')`);
  assert.strictEqual(view.of('send').length, 1);
  assert.deepStrictEqual(view.refused, []);
});

inEveryOrder('an element named after a method of the document stops nothing', (order) => {
  const view = withApi({ order });
  const element = { kind: 'Element', nodeType: 1, listeners: [], parent: null, attributes: new Map() };
  for (const name of ['addEventListener', 'removeEventListener', 'createElement', 'dispatchEvent']) view.documentImpl.named.set(name, element);
  assert.strictEqual(view.page(`api.callWith((v) => v, 'x')`), 'x!');
  view.documentOpen();
  view.inject();
  view.restore();
  assert.strictEqual(view.of('claim').length, 4);
  assert.strictEqual(view.reported.length, 0);
});

// An opener on the same origin can reach a window before our scripts run, if WebKit keeps the first empty document's window
// (UNVERIFIED). Then it can take the node that the worlds talk through, so what the preload's half accepts is the boundary.
const TAKE_NODE = `(() => {
  const { get } = Object.getOwnPropertyDescriptor(MouseEvent.prototype, 'relatedTarget'), { apply } = Reflect;
  Object.defineProperty(MouseEvent.prototype, 'relatedTarget', { configurable: true, get() { return window.node = apply(get, this, []); } });
  window.forge = (text) => {
    node.setAttribute('q-preload', text); node.removeAttribute('r-preload');
    node.dispatchEvent(new Event('to-preload'));
    return node.getAttribute('r-preload');
  };
})()`;

inEveryOrder('a page that has the node can ask only for what it was given', async (order) => {
  const view = withApi({ order, before: TAKE_NODE });
  assert.ok(view.page('!!window.node'), 'the attack took nothing, so this shows nothing');
  const before = view.messages.length;
  const forged = ['', 'null', '1', '[]', '{}', 'not json', '{"op":"nothing"}', '{"op":"expose","key":"mine","v":1}',
    '{"op":"run","src":"() => webkit","args":[]}', '{"op":"eval","src":"webkit"}', '{"op":"fn"}', '{"op":"fn","id":999999,"args":[]}',
    '{"op":"fn","id":"constructor","args":[]}', '{"op":"fn","id":"__proto__","args":[]}', '{"op":"fn","id":1.5,"args":[]}',
    '{"op":"fn","id":1,"args":{"length":1}}', '{"op":"fn","id":1}', '{"op":"fn","id":1,"args":[{"$":"b","id":999999}]}',
    '{"op":"fn","id":1,"args":[{"$":"b","id":"__proto__"}]}', '{"op":"fn","id":1,"args":[{"$":"r","n":5}]}', '{"op":"fn","id":1,"args":[{"$":"r","n":"length"}]}',
    '{"op":"fn","id":1,"args":[{"$":"zz"}]}', '{"op":"fn","id":1,"args":[{}]}', '{"op":"fn","id":1,"args":[{"$":"o","v":[1]}]}',
    '{"op":"fn","id":1,"args":[{"$":"a","v":{"length":3}}]}', '{"op":"fn","id":1,"args":[{"$":"c","v":"{}"}]}', '{"op":"fn","id":1,"args":[{"$":"c","v":7}]}',
    '{"op":"fn","id":1,"args":[{"$":"e","m":{"$":"u"}}]}', '{"op":"fn","id":1,"args":[{"$":"i","v":"x"}]}', '{"op":"fn","id":1,"args":[{"$":"n","v":{}}]}',
    '{"op":"fn","id":1,"args":[{"$":"p","id":"x"}]}', '{"op":"fn","id":1,"args":[{"$":"f","id":-1}]}', '{"op":"fn","id":1,"args":[{"$":"file","name":{},"size":1}]}',
    `{"op":"fn","id":1,"args":[${'{"$":"a","v":['.repeat(1002)}${']}'.repeat(1002)}]}`, '{"op":"settle","id":12345,"ok":true,"v":1}', '{"op":"settle"}'];
  for (const text of forged) {
    const reply = view.page('forge')(text);
    assert.match(reply, /^\{"ok":false,"m":"(?:[^"\\]|\\.)*"\}$/, `${text.slice(0, 80)} was answered ${reply}`);
  }
  assert.deepStrictEqual(view.preload('calls'), view.preload('[]'), 'a forged call ran');
  assert.strictEqual(view.preload('window.mine'), undefined);
  assert.strictEqual(view.preload('({}).polluted'), undefined);
  assert.strictEqual(view.messages.length, before);
  assert.deepStrictEqual(view.reported, []);
  assert.strictEqual(view.page('api.add(2, 2)'), 4);
});

inEveryOrder('keys that are special to JavaScript stay plain keys, both ways', (order) => {
  const view = withApi({ order });
  view.page(`var back = api.echo(JSON.parse('{"__proto__": {"polluted": 1}, "constructor": 2}'))`);
  for (const world of [(s) => view.preload(s.replace('IT', 'last')), (s) => view.page(s.replace('IT', 'back'))]) {
    assert.strictEqual(world('Object.keys(IT).join()'), '__proto__,constructor');
    assert.strictEqual(world('({}).polluted'), undefined);
    assert.ok(world('Object.getPrototypeOf(IT) === Object.prototype'));
  }
});

inEveryOrder('a function of the page\'s, called by the preload, reaches neither the node nor its caller', (order) => {
  const view = withApi({ order });
  view.page(`var reached = [];
    function spy(v) { const e = window.event; reached = [ ...e.composedPath()].concat(e.target, e.currentTarget, e.relatedTarget)
        .filter((x) => x && x.getAttribute && (x.getAttribute('q-preload') !== null || x.getAttribute('q-page') !== null));
      try { if (spy.caller) reached.push('caller'); } catch {}
      return v; }
    var said = api.callWith(spy, 'x');
    var getter = {}; Object.defineProperty(getter, 'x', { enumerable: true, get() { const e = window.event; if (e && e.type !== 'run') reached.push(e.type); return 1; } });
    var held = api.callWith(() => 'y' , 1);
    api.keep(() => getter)`);
  view.preload('kept()');
  assert.strictEqual(view.page('said'), 'x!');
  assert.deepStrictEqual([...view.page('reached')], []);
});

inEveryOrder('whatever arrives is made of the receiver\'s own built-ins, errors too', async (order) => {
  const view = withApi({ order });
  const values = `({ o: { a: [1, { b: 2 }] }, d: new Date(5), m: new Map([[1, { z: 1 }]]), e: new RangeError('x'), r: /a/g, u: new Uint8Array(3), f() {}, p: Promise.resolve(1) })`;
  const check = `(x) => { const bad = []; (function walk(v, at) {
      if (v === null || typeof v !== 'object' && typeof v !== 'function') return;
      if (!(v instanceof Object)) { bad.push(at); return; }
      let root = v; while (Object.getPrototypeOf(root)) root = Object.getPrototypeOf(root);
      if (root !== Object.prototype) bad.push(at);
      if (v instanceof Map) v.forEach((i, k) => { walk(k, at + '.k'); walk(i, at + '.v'); });
      for (const k of Object.keys(v)) walk(v[k], at + '.' + k);
    })(x, 'it'); return bad.join(); }`;
  view.page(`var back = api.echo(${values})`);
  assert.strictEqual(view.page(`(${check})(back)`), '');
  assert.strictEqual(view.preload(`(${check})(last)`), '');
  assert.strictEqual(view.page(`(${check})(api)`), '');
  for (const call of ['api.boom()', 'api.throws(1)', 'api.add(Symbol())', 'api.echo(new WeakMap())', `api.sync('\\ud800')`]) {
    view.page(`try { ${call}; var thrown = 'nothing' } catch (e) { var thrown = e }`);
    assert.ok(view.page(`thrown instanceof Error && (${check})(thrown) === ''`), call);
    assert.strictEqual(view.page(`thrown.constructor.constructor('return typeof webkit + typeof secretOfPreload')()`), 'undefinedundefined', call);
  }
  assert.strictEqual(view.page(`api.add.constructor('return typeof webkit')()`), 'undefined');
});

inEveryOrder('a call made with the stack nearly gone fails, and the next one works', (order) => {
  const view = withApi({ order });
  view.page(`var failed = 0, wrong = 0;
    const tryIt = () => { try { if (api.callWith((v) => v, 'x') !== 'x!') wrong++; } catch { failed++; } };
    try { (function down() { try { down(); } catch { if (failed + wrong < 200) tryIt(); throw 0; } })(); } catch {}`);
  assert.ok(view.page('failed') > 0, 'the stack never ran out, so this shows nothing');
  assert.strictEqual(view.page('wrong'), 0);
  assert.strictEqual(view.page('api.add(2, 3)'), 5);
  assert.strictEqual(view.page(`api.callWith((v) => v, 'x')`), 'x!');
});

test('a page alone with our helpers has nothing of ours', () => {
  const list = `Reflect.ownKeys(globalThis).map(String).sort().join()`;
  const alone = new View({ order: [] });
  const helped = new View({ order: ['private'] });
  assert.strictEqual(helped.page(list), alone.page(list));
  assert.strictEqual(helped.page('Reflect.ownKeys(document).length'), alone.page('Reflect.ownKeys(document).length'));
  assert.strictEqual(helped.of('claim').length, 1);
});

inEveryOrder('the page\'s global object gains the exposed keys and no others', (order) => {
  const list = 'Reflect.ownKeys(globalThis).map(String).sort()';
  const before = [...new View({ order: [] }).page(list)];
  const after = [...withApi({ order }).page(list)];
  assert.deepStrictEqual(after.filter((k) => !before.includes(k)), ['api']);
  assert.deepStrictEqual(before.filter((k) => !after.includes(k)), []);
});

// --- The bridge, and Electron's copy rules (shell/renderer/api/electron_api_context_bridge.cc at the four tags)

inEveryOrder('calls, callbacks, returned functions and promises work both ways', async (order) => {
  const view = withApi({ order });
  assert.strictEqual(view.page('api.add(2, 3)'), 5);
  assert.strictEqual(view.page(`api.callWith((v) => 'got ' + v, 'hi')`), 'got hi!');
  assert.strictEqual(view.page('api.adder(10)(5)'), 15);
  view.page(`api.later({ n: 7 }).then((v) => { window.v = v.n; });
    api.fails().catch((e) => { window.w = [e instanceof Error, e.name, e.message]; });
    api.await(Promise.resolve('page value'))`);
  await settle(); view.timers('preload'); await settle();
  assert.strictEqual(view.page('v'), 7);
  assert.deepStrictEqual([...view.page('w')], [true, 'Error', 'later boom']);
  assert.deepStrictEqual([...view.preload('awaited')], ['ok', 'page value']);
  view.page(`api.await(Promise.reject(new TypeError('page no')))`);
  await settle();
  assert.deepStrictEqual([...view.preload('awaited')], ['no', 'page no']);
});

inEveryOrder('what is exposed is copied, frozen, and there before the page\'s first script', (order) => {
  const view = withApi({ order });
  const frozen = '[api, api.add, api.nested, api.nested.deep, api.list, api.list[1]].every(Object.isFrozen)';
  assert.ok(view.page(frozen));
  assert.deepStrictEqual({ ...view.page(`Object.getOwnPropertyDescriptor(window, 'api')`), value: 0 },
    { value: 0, writable: false, enumerable: true, configurable: false });
  assert.strictEqual(view.page('api.nested.deep.who()'), 1);
  view.page('var o = { a: 1, in: { b: 2 } }, back = api.echo(o); o.in.b = 3');
  assert.strictEqual(view.preload('last.in.b'), 2);
  assert.strictEqual(view.page('Object.isFrozen(back)'), false, 'only what is exposed is frozen');
});

inEveryOrder('each kind of value arrives as Electron passes it', (order) => {
  const view = withApi({ order });
  const kept = { 'undefined': 'x === undefined', 'NaN': 'x !== x', '-0': 'Object.is(x, -0)', '-Infinity': 'x === -Infinity', '12n': 'x === 12n', 'null': 'x === null',
    '"\\ud800\\u2028\\\\"': 'x === "\\ud800\\u2028\\\\"', 'new Date(5)': 'x.getTime() === 5', '/a/gi': 'String(x) === "/a/gi"',
    'new Map([[1, 2]])': 'x.get(1) === 2', 'new Set([1])': 'x.has(1)', 'new Uint8Array([1, 254])': 'x instanceof Uint8Array && x[1] === 254',
    'new Uint8Array([9]).buffer': 'x instanceof ArrayBuffer && x.byteLength === 1',
    '(() => { const e = new RangeError("m"); e.code = 1; return e; })()': 'x.constructor === Error && x.message === "m" && !("code" in x)',
    '[1, , 3]': 'x.length === 3 && 1 in x && x[1] === undefined',
    '(() => { const o = {}; o.o = o; o.list = [o]; return o; })()': 'x.o === x && x.list[0] === x',
    '(() => { const o = {}; return [o, o]; })()': 'x[0] === x[1]',
    'new (class A { constructor() { this.own = 1; } method() {} })()': 'x.own === 1 && !("method" in x)',
    '({ [Symbol("s")]: 1, k: 2 })': 'Reflect.ownKeys(x).join() === "k"', '({ get g() { return 4; } })': 'Object.getOwnPropertyDescriptor(x, "g").value === 4' };
  for (const [value, holds] of Object.entries(kept)) {
    view.page(`var x = api.echo(${value})`);
    assert.ok(view.preload(`((x) => ${holds})(last)`), `${value}, in the preload`);
    assert.ok(view.page(holds), `${value}, back in the page`);
  }
  const refused = { 'Symbol()': /symbol/, 'new WeakMap()': /could not be cloned/, 'new Map([[1, () => {}]])': /could not be cloned/,
    'document.createElement("a")': /element/i, 'new Blob([])': /Blob/, '(() => { let o = {}; for (let i = 0; i < 1001; i++) o = { o }; return o; })()': /recursion depth exceeded/ };
  for (const [value, message] of Object.entries(refused)) {
    view.page(`try { api.echo(${value}); var said = 'nothing'; } catch (e) { var said = e.message; }`);
    assert.match(view.page('said'), message, value);
  }
});

inEveryOrder('a function that comes back is the one that was sent', (order) => {
  const view = withApi({ order });
  assert.ok(view.page('const f = () => 1; api.echo(f) === f && api.echo([f])[0] === f'));
  assert.ok(view.preload('kept = null; true'));
  assert.ok(view.page('const g = api.adder(1); api.keep(g); g === api.echo(g)') === false, 'Electron makes a new proxy each time');
  assert.ok(view.preload('typeof last === "function" && last(1) === 2'), 'the preload got its own function back');
});

inEveryOrder('what is thrown arrives as an Error with its message', (order) => {
  const view = withApi({ order });
  const said = (v) => view.page(`try { ${v} } catch (e) { e.constructor === Error && e.message }`);
  assert.strictEqual(said('api.boom()'), 'boom');
  assert.strictEqual(said(`api.throws({ message: 'plain' })`), 'plain');
  const unknown = 'An unknown exception occurred in the isolated context, an error occurred but a valid exception was not thrown.';
  assert.strictEqual(said('api.throws(5)'), unknown);
  assert.strictEqual(said('api.throws(null)'), unknown);
  assert.strictEqual(said(`api.callWith(() => { throw new Error('page boom'); })`), 'page boom');
});

inEveryOrder('a key that the window has is refused, and one can be exposed late', (order) => {
  const late = new View({ order, preloads: [{ path: '/p', source: `window.expose = require('electron').contextBridge.exposeInMainWorld; expose('api', {})` }] });
  late.page('window.pageOwn = 1');
  for (const key of ['api', 'document', 'toString', 'pageOwn'])
    assert.throws(() => late.preload(`expose('${key}', {})`), { message: 'Cannot bind an API on top of an existing property on the window object' }, key);
  late.preload(`expose('later', { n: 1 }); expose('plain', 'text'); expose('fn', () => 3)`);
  assert.deepStrictEqual([late.page('later.n'), late.page('plain'), late.page('fn()')], [1, 'text', 3]);
});

inEveryOrder('a function whose proxy is gone is let go', async (order) => {
  require('v8').setFlagsFromString('--expose-gc');
  const gc = require('vm').runInNewContext('gc');
  const view = new View({ order, before: TAKE_NODE, preloads: [{ path: '/p', source: `const b = require('electron').contextBridge;
    window.strong = () => 1; window.made = new WeakRef(strong); b.exposeInMainWorld('give', () => made.deref() || null)` }] });
  await settle();
  view.page('var held = give()');
  view.preload('window.strong = null');
  await settle(); gc(); await settle(); gc(); await settle();
  assert.strictEqual(view.page('held()'), 1);
  view.page('held = null');
  // The proxy's finalizer must run before another collection can free the original.
  // Yield after each deref too, so our observation cannot keep the function alive.
  const deadline = performance.now() + 3000;
  do {
    gc();
    await settle();
    if (view.preload('made.deref() === undefined')) return;
    await new Promise((resolve) => setTimeout(resolve, 10));
  } while (performance.now() < deadline);
  assert.fail('the original function remained live after dropping its proxy');
});

inEveryOrder('executeInMainWorld and executeJavaScript run in the page', async (order) => {
  const view = new View({ order, preloads: [{ path: '/p', source: `const { contextBridge, webFrame } = require('electron');
    window.sum = contextBridge.executeInMainWorld({ func: (a, b) => { window.ran = a + b; return { sum: a + b }; }, args: [1, 2] }).sum;
    window.no = {}; for (const [k, s] of Object.entries({ throws: { func: () => { throw new RangeError('x'); } }, args: { func: () => 1, args: 3 }, none: {} }))
      try { contextBridge.executeInMainWorld(s); } catch (e) { no[k] = e.message; }
    webFrame.executeJavaScript('window.ran + 1').then((v) => { window.js = v; });
    webFrame.executeJavaScript('throw new Error("js")').catch((e) => { window.jsError = e.message; });` }] });
  await settle();
  assert.deepStrictEqual([view.preload('sum'), view.page('ran'), view.preload('js'), view.preload('jsError')], [3, 3, 4, 'js']);
  assert.deepStrictEqual({ ...view.preload('no') }, { throws: 'RangeError: x', args: "'args' must be an array", none: "Function 'func' is required in script" });
});

// --- What the sandbox has

test('each version\'s surface is Electron\'s, line by line', () => {
  for (const version of VERSIONS) {
    const row = surfaces.rows[version], cites = { ...surfaces.cites[version] };
    const entries = ['nodePrefix'];
    for (const [name, value] of Object.entries(row.modules))
      if (Array.isArray(value)) for (const v of value) entries.push(`modules.${name}.${v}`); else entries.push(`modules.${name}`);
    for (const g of row.globals) entries.push(`globals.${g}`);
    for (const k of row.processKeys) entries.push(`processKeys.${k}`);
    for (const field of ['members', 'properties']) for (const [name, value] of Object.entries(row[field])) for (const v of value) entries.push(`${field}.${name}.${v}`);
    for (const [name, value] of Object.entries(row.methodsOn)) { assert.match(value, /^(object|prototype)$/); entries.push(`methodsOn.${name}`); }
    assert.deepStrictEqual(Object.keys(row.members).sort(), [...row.modules.electron].sort(), `${version}: a module without its members`);
    for (const entry of entries) {
      const cite = /^(\S+):([1-9]\d*)$/.exec(cites[entry] || '');
      assert.ok(cite && /^[0-9a-f]{64}$/.test(surfaces.files[version][cite[1]]), `${version} ${entry} has no source`);
      // With Electron's source at hand (DIR/v28.3.3/lib/...), the line is read too.
      if (process.env.ELECTRON_SOURCE) {
        const text = fs.readFileSync(path.join(process.env.ELECTRON_SOURCE, `v${version}`, cite[1]), 'utf8');
        assert.strictEqual(crypto.createHash('sha256').update(text).digest('hex'), surfaces.files[version][cite[1]], cite[1]);
        if (!/^(nodePrefix$|methodsOn\.)/.test(entry)) assert.ok(text.split('\n')[cite[2] - 1].includes(entry.split('.').pop()), `${version} ${entry}: not on ${cite[0]}`);
      }
      delete cites[entry];
    }
    assert.deepStrictEqual(cites, {}, `${version}: sources for nothing`);
  }
});

// Every name that Electron's source defines there, read again and not by the citations. What the row has must be all of them.
const LEFT_OUT = ['mas', 'windowsStore',      // only in builds for the two stores
  'getJs2cCodeCacheStatus',                   // for Electron's own tests
  'deprecate',                                // private: Electron does not list it
  'remote'];                                  // an app that turns it on is refused
function namesInSource(version) {
  const has = (file) => fs.existsSync(path.join(process.env.ELECTRON_SOURCE, `v${version}`, file));
  const read = (file) => fs.readFileSync(path.join(process.env.ELECTRON_SOURCE, `v${version}`, file), 'utf8');
  const all = (text, ...patterns) => [...new Set(patterns.flatMap((p) => [...text.matchAll(p)].map((m) => m[1])))].filter((n) => !n.startsWith('_') && !LEFT_OUT.includes(n)).sort();
  const ts = (name) => read(`lib/renderer/api/${name}.ts`);
  const init = read(`lib/sandboxed_renderer/init.${has('lib/sandboxed_renderer/init.ts') ? 'ts' : 'js'}`);
  const preload = init + (has('lib/sandboxed_renderer/preload.ts') ? read('lib/sandboxed_renderer/preload.ts') : '');
  const frame = read('shell/renderer/api/electron_api_web_frame.cc'), frameTs = ts('web-frame');
  const props = has('shell/renderer/preload_utils.cc') ? all(read('shell/renderer/preload_utils.cc'), /\bproc\.Set\("(\w+)"/g)
    : all(/process: \{([^]*?)\n    \}/.exec(read(`lib/browser/rpc-server.${has('lib/browser/rpc-server.ts') ? 'ts' : 'js'}`))[1], /^ {6}(\w+)[:,]/gm);
  const METHOD = /^ {2}(?!get |constructor|if )(?:async )?(\w+)(?: ?\(|: )/gm;
  const members = {
    contextBridge: all(/const contextBridge\b[^]*?\n\};/.exec(ts('context-bridge'))[0], METHOD),
    crashReporter: all(ts('crash-reporter'), METHOD),
    ipcRenderer: all(ts('ipc-renderer'), /ipcRenderer\.(\w+) = /g, METHOD),
    nativeImage: all(read('shell/common/api/electron_api_native_image.cc'), /native_image\.Set\w*\(\s*"(\w+)"/g),
    webFrame: all(frame + frameTs, /\bSetMethod\(\s*"(\w+)"/g, /^WebFramePrototype\.(\w+) = /gm, /^ {2}(?!constructor)(\w+) \(\.\.\.args/gm),
  };
  const properties = { webFrame: all(frame + frameTs, /\bSet(?:ReadOnly)?Property\(\s*"(\w+)"/g, /^ {2}get (\w+) \(/gm, /defineProperty\(WebFramePrototype, '(\w+)'/g) };
  if (has('lib/renderer/api/desktop-capturer.ts')) members.desktopCapturer = all(ts('desktop-capturer'), /^export (?:async )?function (\w+)/gm);
  if (has('lib/renderer/api/web-utils.ts')) members.webUtils = all(ts('web-utils'), /^export const (\w+)/gm);
  if (has('lib/renderer/api/shared-texture.ts')) {
    const both = all(/const sharedTexture = \{[^]*?\n\};/.exec(ts('shared-texture'))[0], /^ {2}(\w+): /gm);
    members.sharedTexture = both.filter((n) => n !== 'subtle');
    properties.sharedTexture = both.filter((n) => n === 'subtle');
  }
  return {
    members, properties,
    electron: all(read('lib/sandboxed_renderer/api/module-list.ts'), /name: '(\w+)'/g),
    modules: all(init, /\['([\w:/]+)', /g).filter((n) => !n.startsWith('node:')),
    processKeys: [...new Set([...props, ...all(read('shell/common/api/electron_bindings.cc') + read('shell/renderer/renderer_client_base.cc') +
      read('shell/renderer/electron_sandboxed_renderer_client.cc'), /\bprocess(?:->|\.)Set\w*\(\s*"(\w+)"/g),
    ...all(preload, /\bpreloadProcess(?: as any\))?\.(\w+) = /g, /defineProperty\(preloadProcess, '(\w+)'/g)])].filter((n) => n !== 'electronBinding').sort(),
  };
}
test('no version\'s surface leaves out what Electron\'s source has', () => {
  if (!process.env.ELECTRON_SOURCE) return 'NOT LOOKED FOR: that needs Electron\'s source, ELECTRON_SOURCE=DIR with DIR/vVERSION/FILE';
  for (const version of VERSIONS) {
    const row = surfaces.rows[version], source = namesInSource(version);
    const sorted = (o) => Object.fromEntries(Object.keys(o).sort().map((k) => [k, [...o[k]].sort()]));
    assert.deepStrictEqual(sorted(row.members), sorted(source.members), version);
    assert.deepStrictEqual(sorted(row.properties), sorted(source.properties), version);
    assert.deepStrictEqual([...row.modules.electron].sort(), source.electron, version);
    assert.deepStrictEqual(Object.keys(row.modules).filter((m) => m !== 'electron').sort(), source.modules.filter((m) => m !== 'electron'), version);
    assert.deepStrictEqual([...row.processKeys].sort(), source.processKeys, version);
  }
  return undefined;
});

test('the versions are the defaults table\'s', () => {
  const file = path.resolve(JS, '../../content/src/defaults-table.json');
  assert.deepStrictEqual(VERSIONS, ['9.4.4', '19.1.9', '28.3.3', '44.12.2']);
  if (!fs.existsSync(file)) return 'NOT COMPARED: this branch has no electron/content/src/defaults-table.json; main does';
  const table = JSON.stringify(JSON.parse(fs.readFileSync(file, 'utf8')).sources);
  const named = new Set([...table.matchAll(/electron-api\.json@v(\d+\.\d+\.\d+)/g)].map((m) => m[1]));
  assert.deepStrictEqual([...named].sort(), [...VERSIONS].sort());
  return undefined;
});

for (const version of VERSIONS) {
  inEveryOrder(`${version}: require, the globals and process are the row's`, (order) => {
    const row = surfaces.rows[version];
    const others = ['webUtils', 'module', 'desktopCapturer', 'remote', 'sharedTexture', 'clipboard', 'shell'];
    const view = new View({ order, version, preloads: [{ path: '/p', source: `
      window.names = Object.keys(require('electron')); window.got = {};
      for (const m of ${JSON.stringify([...Object.keys(row.modules), 'node:events', 'node:timers', 'node:url', 'contextBridge', 'fs', 'os', 'path', 'node:fs', 'process',
        'electron/main', 'child_process', '__proto__', 'constructor'])}) try { got[m] = typeof require(m); } catch (e) { got[m] = e.message; }
      window.kinds = { require: typeof require, process: typeof process, Buffer: typeof Buffer, global: global === window, setImmediate: typeof setImmediate,
        clearImmediate: typeof clearImmediate, exports: typeof exports, module: typeof module };
      window.keys = Object.keys(process).concat(Object.getOwnPropertyDescriptor(process, 'noDeprecation') ? 'noDeprecation' : []);
      window.p = process; window.electron = require('electron'); window.args = arguments.length` }] });
    assert.deepStrictEqual(view.logs, []);
    assert.deepStrictEqual([...view.preload('names')], row.modules.electron);
    const want = {};
    for (const m of ['node:events', 'node:timers', 'node:url', 'contextBridge', 'fs', 'os', 'path', 'node:fs', 'process', 'electron/main', 'child_process', '__proto__',
      'constructor']) want[m] = `module not found: ${m}`;
    if (row.nodePrefix) Object.assign(want, { 'node:events': 'function', 'node:timers': 'object', 'node:url': 'object' });
    for (const m of Object.keys(row.modules)) want[m] = m === 'events' ? 'function' : 'object';
    delete want.__proto__;
    assert.deepStrictEqual({ ...view.preload('got') }, want);
    assert.strictEqual(view.preload('args'), row.globals.length);
    assert.strictEqual(view.preload('kinds.module'), row.globals.includes('module') ? 'object' : 'undefined');
    assert.ok(view.preload('kinds.global'));
    assert.deepStrictEqual([...view.preload('[...new Set(keys)]')].sort(), [...row.processKeys].sort());
    assert.deepStrictEqual([view.preload('p.versions.electron'), view.preload('p.version'), view.preload('p.type'), view.preload('p.argv[1]'), view.preload('p.env.HOME')],
      [version, 'v24.6.0', 'renderer', '--flag', '/Users/x']);
    for (const [name, members] of Object.entries(row.members)) for (const m of members) assert.strictEqual(view.preload(`typeof electron.${name}.${m}`), 'function', `${name}.${m}`);
    for (const [name, m] of [['ipcRenderer', 'sendTo'], ['contextBridge', 'exposeInIsolatedWorld'], ['contextBridge', 'executeInMainWorld']])
      if (!row.members[name].includes(m)) assert.strictEqual(view.preload(`typeof electron.${name}.${m}`), 'undefined', `${name}.${m}`);
    for (const m of others) if (!row.modules.electron.includes(m)) assert.strictEqual(view.preload(`electron.${m}`), undefined, m);
    // Nothing of it is on the preload's own global object, as in Electron.
    for (const g of ['require', 'process', 'Buffer', 'module', 'exports']) assert.strictEqual(view.preload(`typeof window.${g}`), 'undefined', g);
  });
}

test('another version is refused by name, before it claims', () => {
  assert.throws(() => new View({ version: '30.0.0', preloads: [] }), /no sandbox surface for Electron 30\.0\.0/);
});

const ALL = `window.e = require('electron'); window.p = process; window.done = {};
  window.say = (k, promise) => { promise.then((v) => { done[k] = ['ok', v]; }, (error) => { done[k] = ['no', error.message]; }); };`;

inEveryOrder('a call whose answer the app needs throws, and one that promises it rejects', async (order) => {
  const old = new View({ order, version: '9.4.4', preloads: [{ path: '/p', source: ALL }] }), view = new View({ order, preloads: [{ path: '/p', source: ALL }] });
  for (const call of ['e.nativeImage.createEmpty()', 'e.crashReporter.getParameters()', 'e.crashReporter.getUploadedReports()', 'p.getHeapStatistics()', 'e.webFrame.getResourceUsage()',
    'e.webFrame.findFrameByName("x")', 'e.webFrame.routingId', 'p.crash()', 'p.hang()',
    // These give nothing, but would lose the app's own message or text.
    `e.ipcRenderer.sendTo(1, 'c')`, `e.ipcRenderer.postMessage('c', 1, [{}])`, `e.webFrame.insertText('x')`])
    assert.throws(() => old.preload(call), /not available/, call);
  for (const call of ['e.webFrame.findFrameByRoutingId(1)', 'e.webFrame.findFrameByToken("x")', 'e.webFrame.frameToken', 'e.webFrame.opener', 'e.webFrame.firstChild', 'e.sharedTexture.subtle'])
    assert.throws(() => view.preload(call), /not available/, call);
  old.preload(`say('sources', e.desktopCapturer.getSources({})); say('memory', p.getProcessMemoryInfo()); say('world', e.webFrame.executeJavaScriptInIsolatedWorld(1, []))`);
  view.preload(`say('memory', p.getProcessMemoryInfo())`);
  await settle();
  for (const [v, k] of [[old, 'sources'], [old, 'memory'], [old, 'world'], [view, 'memory']]) assert.match(v.preload(`done.${k}.join()`), /^no,.*not available/, k);
  assert.deepStrictEqual([old.absent(), view.absent(), old.of('send')], [[], [], []]);
});

inEveryOrder('a call that gives nothing and does nothing here goes on, with a warning, and is told once', (order) => {
  const old = new View({ order, version: '9.4.4', preloads: [{ path: '/p', source: ALL }] });
  const view = new View({ order, preloads: [{ path: '/p', source: `${ALL}
    e.crashReporter.addExtraParameter('a', 'b'); e.crashReporter.addExtraParameter('c', 'd'); e.webFrame.setVisualZoomLevelLimits(1, 3); e.contextBridge.exposeInMainWorld('api', { n: 1 });` }] });
  assert.strictEqual(view.page('api.n'), 1, 'the rest of the preload ran');
  assert.deepStrictEqual(view.absent(), ['crashReporter.addExtraParameter', 'webFrame.setVisualZoomLevelLimits']);
  const warned = view.logs.filter((l) => l.kind === 'warn').map((l) => l.text);
  assert.strictEqual(warned.length, 3);
  assert.match(warned[0], /crashReporter\.addExtraParameter is not available/);
  const [, message] = view.of('unavailable').map((m) => Object.keys(m).sort().join());
  assert.strictEqual(message, 'a,k,t');
  const calls = { 'webFrame.setName': `('x')`, 'webFrame.clearCache': '()', 'webFrame.setSpellCheckProvider': `('en', {})`, 'webFrame.setIsolatedWorldInfo': '(1, {})',
    'webFrame.allowGuestViewElementDefinition': '({}, () => {})', 'crashReporter.removeExtraParameter': `('a')`, 'crashReporter.start': '({})', 'crashReporter.setUploadToServer': '(true)' };
  for (const [name, args] of Object.entries(calls)) assert.strictEqual(old.preload(`e.${name}${args}`), undefined, name);
  assert.deepStrictEqual(old.absent(), Object.keys(calls));
  view.preload(`e.contextBridge.exposeInIsolatedWorld(5, 'other', {}); e.sharedTexture.setSharedTextureReceiver(() => {})`);
  assert.deepStrictEqual(view.absent().slice(2), ['contextBridge.exposeInIsolatedWorld', 'sharedTexture.setSharedTextureReceiver']);
  assert.ok(view.logs.some((l) => l.kind === 'warn' && /exposeInIsolatedWorld is not available.*world 5.*other/.test(l.text)), 'the warning names the world and the API');
  assert.strictEqual(view.page('typeof other'), 'undefined');
  assert.deepStrictEqual(view.refused, []);
});

test('with no connection to the app such a call still goes on, with its warning', () => {
  const view = new View({ order: [] });
  Object.assign(view.options, { order: ['page', 'preload', 'private'], preloads: [{ path: '/p', source: `${ALL} e.crashReporter.addExtraParameter('a', 'b'); window.ran = true;` }] });
  view.dead = true;
  view.newDocument();
  assert.strictEqual(view.preload('ran'), true);
  assert.deepStrictEqual([view.messages.length, view.logs.filter((l) => l.kind === 'warn').length], [0, 1]);
});

test('an app that looks for a function finds only what its Electron has', () => {
  const view = new View({ preloads: [{ path: '/p', source: ALL }] });
  for (const what of ['nativeImage.anything', 'nativeImage.toString.x', 'crashReporter.start', 'webFrame.getWebFrameId', 'sharedTexture.then', 'webUtils.other'])
    assert.strictEqual(view.preload(`typeof e.${what}`), 'undefined', what);
  assert.strictEqual(view.preload('typeof e.nativeImage.createMenuSymbol'), 'function');
});

inEveryOrder('the ipcRenderer and webFrame that a page is given have what Electron\'s copy of them has', (order) => {
  for (const version of VERSIONS) {
    const view = new View({ order, version, preloads: [{ path: '/p', source: `const { contextBridge, ipcRenderer, webFrame } = require('electron');
      contextBridge.exposeInMainWorld('ipcAll', ipcRenderer); contextBridge.exposeInMainWorld('frame', webFrame);
      contextBridge.exposeInMainWorld('api', { send: ipcRenderer.send.bind(ipcRenderer) }); ipcRenderer.send('own'); window.ipc = ipcRenderer; window.frame = webFrame` }] });
    const row = surfaces.rows[version];
    const want = (name) => (row.methodsOn[name] === 'object' ? [...row.members[name]].sort() : []);
    assert.deepStrictEqual([...view.page('Object.keys(ipcAll).sort()')], want('ipcRenderer'), version);
    assert.deepStrictEqual([...view.page('Object.keys(frame).sort()')], want('webFrame'), version);
    for (const name of row.members.ipcRenderer) assert.strictEqual(view.preload(`typeof ipc.${name}`), 'function', name);
    view.page(`api.send('bound')`);
    assert.deepStrictEqual(view.of('send').map((m) => m.c), ['own', 'bound']);
    assert.deepStrictEqual(view.reported, []);
  }
  assert.deepStrictEqual(VERSIONS.map((v) => surfaces.rows[v].methodsOn.ipcRenderer), ['object', 'object', 'object', 'prototype']);
});

test('without a systemVersion getSystemVersion throws, and makes none up', () => {
  const view = new View({ systemVersion: undefined, preloads: [{ path: '/p', source: ALL }] });
  assert.throws(() => view.preload('p.getSystemVersion()'), /process\.getSystemVersion is not available/);
});

test('process.log, where the version has it, writes to the console', () => {
  const view = new View({ version: '9.4.4', preloads: [{ path: '/p', source: `${ALL} process.log('a line')` }] });
  assert.deepStrictEqual(view.logs, [{ world: 'preload', kind: 'log', text: 'a line' }]);
  assert.deepStrictEqual(view.absent(), []);
});

inEveryOrder('process.getSystemVersion, uptime and pid', (order) => {
  const view = new View({ order, preloads: [{ path: '/p', source: `${ALL} window.version = process.getSystemVersion()` }] });
  assert.strictEqual(view.preload('version'), '10.9.5');
  assert.strictEqual(view.preload('typeof p.uptime() === "number" && p.uptime() >= 0 && p.uptime() < 60'), true);
  assert.strictEqual(view.preload('p.pid'), 0);
});

inEveryOrder('zoom is the host\'s: set by a post, and only the two getters prompt', (order) => {
  const view = new View({ order, preloads: [{ path: '/p', source: `${ALL} e.webFrame.setZoomFactor(1.5); window.at = e.webFrame.getZoomFactor()` }] });
  assert.deepStrictEqual([view.zoom, view.preload('at')], [1.5, 1.5]);
  const sent = view.of('zoom');
  assert.deepStrictEqual(sent.map((m) => [Object.keys(m).join(), m.a && JSON.parse(m.a).root]), [['t,k,a', 1.5], ['t,k', undefined]]);
  assert.deepStrictEqual(view.messages.filter((x) => x.m.k === 'zoom').map((x) => x.via), ['post', 'prompt']);
  const prompts = view.promptTexts.length;
  view.preload('e.webFrame.setZoomFactor(1.25); e.webFrame.setZoomLevel(1)');
  assert.strictEqual(view.promptTexts.length, prompts, 'a prompt would end full screen');
  for (const level of [0, 1, 0.5, -3, 2.25]) {
    view.preload(`e.webFrame.setZoomLevel(${level})`);
    assert.ok(Math.abs(view.zoom - 1.2 ** level) < 1e-12, `${level}`);
    assert.strictEqual(view.preload('e.webFrame.getZoomLevel()'), level);
  }
  view.zoom = 2;      // the app's own window.webContents.setZoomFactor
  assert.strictEqual(view.preload('e.webFrame.getZoomFactor()'), 2);
  const before = view.of('zoom').length;
  for (const factor of ['0', '-1']) assert.throws(() => view.preload(`e.webFrame.setZoomFactor(${factor})`), { name: 'Error', message: `'zoomFactor' must be a double greater than 0.0` });
  for (const call of [`setZoomFactor('2')`, 'setZoomFactor(NaN)', 'setZoomFactor()', 'setZoomLevel(Infinity)', 'setZoomLevel(1e9)', 'setZoomLevel({})']) assert.throws(() => view.preload(`e.webFrame.${call}`), { name: 'TypeError' }, call);
  assert.strictEqual(view.of('zoom').length, before);
  view.dead = true;
  for (const call of ['getZoomFactor()', 'getZoomLevel()']) assert.throws(() => view.preload(`e.webFrame.${call}`), /no answer/, call);
});

inEveryOrder('insertCSS puts a style before the page\'s own, in turn, and its key takes it away', (order) => {
  const view = new View({ order, preloads: [{ path: '/p', source: `${ALL} window.first = e.webFrame.insertCSS('a{}'); window.second = e.webFrame.insertCSS('b{}', { cssOrigin: 'author' })` }] });
  const ours = [['HTMLStyleElement', 'a{}'], ['HTMLStyleElement', 'b{}']];
  assert.deepStrictEqual(view.styles(), ours);
  view.page(`document.documentElement.insertBefore(document.createElement('head'), null)`);
  view.page(`window.taken = document.documentElement.firstChild; taken.remove()`);
  assert.strictEqual(view.preload(`typeof first === 'string' && first !== second`), true);
  view.preload(`window.third = e.webFrame.insertCSS('c{}')`);
  assert.deepStrictEqual(view.styles(), [ours[1], ['HTMLStyleElement', 'c{}'], ['Element', '']]);
  view.preload(`e.webFrame.removeInsertedCSS(second); e.webFrame.removeInsertedCSS(second); e.webFrame.removeInsertedCSS('unknown'); e.webFrame.removeInsertedCSS(first)`);
  assert.deepStrictEqual(view.styles().map((x) => x[1]), ['c{}', '']);
  view.preload(`e.webFrame.removeInsertedCSS(third); e.webFrame.insertCSS('d{}')`);
  assert.deepStrictEqual(view.styles().map((x) => x[1]), ['d{}', '']);
  assert.throws(() => view.preload(`e.webFrame.insertCSS('u{}', { cssOrigin: 'user' })`), /cssOrigin.*not available/);
  assert.throws(() => view.preload(`e.webFrame.insertCSS('u{}', { cssOrigin: 'other' })`), /cssOrigin/);
  assert.strictEqual(view.styles().length, 2);
});

test('insertCSS says so when the page\'s policy stops it, and leaves nothing', () => {
  const view = new View({ noInlineStyle: true, preloads: [{ path: '/p', source: ALL }] });
  assert.throws(() => view.preload(`e.webFrame.insertCSS('a{}')`), /insertCSS/);
  assert.deepStrictEqual(view.styles(), []);
});

inEveryOrder('insertCSS before the document has an element waits for it, in turn', (order) => {
  const source = `${ALL} window.keys = ['a{}', 'b{}', 'c{}'].map((css) => e.webFrame.insertCSS(css)); e.webFrame.removeInsertedCSS(keys[1]); e.contextBridge.exposeInMainWorld('api', { n: 1 });`;
  const view = new View({ order, noRoot: true, preloads: [{ path: '/p', source }] });
  assert.strictEqual(view.page('api.n'), 1, 'the rest of the preload ran');
  for (const call of [...view.observers.keys()]) call();   // a doctype comes first, and is no element
  assert.strictEqual(view.observers.size, 1);
  assert.deepStrictEqual(view.logs, []);
  view.addRoot();
  assert.deepStrictEqual(view.styles().map((x) => x[1]), ['a{}', 'c{}']);
  assert.strictEqual(view.observers.size, 0);
  assert.deepStrictEqual(view.logs, []);
  view.preload(`e.webFrame.insertCSS('d{}'); e.webFrame.removeInsertedCSS(keys[0])`);
  assert.deepStrictEqual(view.styles().map((x) => x[1]), ['c{}', 'd{}']);
  // A call between the element and the word of it still comes last.
  const between = new View({ order, noRoot: true, preloads: [{ path: '/p', source }] });
  between.addRoot(false);
  between.preload(`e.webFrame.insertCSS('d{}')`);
  assert.deepStrictEqual(between.styles().map((x) => x[1]), ['a{}', 'c{}', 'd{}']);
  assert.strictEqual(between.observers.size, 0);
  // By then no call is left to throw from.
  const refused = new View({ order, noRoot: true, noInlineStyle: true, preloads: [{ path: '/p', source }] });
  refused.addRoot();
  assert.deepStrictEqual(refused.styles(), []);
  assert.strictEqual(refused.logs.filter((l) => l.kind === 'error' && /insertCSS/.test(l.text)).length, 2);
});

test('what goes on without doing anything is nowhere called full', () => {
  const script = fs.readFileSync(path.join(__dirname, '../../runtime/js/world-preload.js'), 'utf8');
  const names = [...script.match(/GOES_ON = new Set\(\[([^\]]*)\]/)[1].matchAll(/'([^']+)'/g)].map((m) => m[1]);
  assert.strictEqual(names.length, 12);
  const { entries } = JSON.parse(fs.readFileSync(path.join(__dirname, '../../content/I1-C0/inventory.json'), 'utf8'));
  const known = new Map(entries.map((entry) => [entry.id, entry]));
  // spec: electron/content/generate-inventory.py -- Electron documents neither, so the inventory has no entry to look at
  const absent = ['webFrame.allowGuestViewElementDefinition', 'webFrame.setName'];
  assert.deepStrictEqual(names.filter((name) => !known.has(`api:${name}@preload`)).sort(), absent);
  for (const name of names) for (const id of [`api:${name}@preload`, `api:${name}`]) assert.notStrictEqual((known.get(id) || {}).status, 'full', id);
});

test('webFrame\'s properties that a main frame knows', () => {
  for (const version of VERSIONS) {
    const view = new View({ version, preloads: [{ path: '/p', source: ALL }] });
    assert.strictEqual(view.preload('e.webFrame.top === e.webFrame && e.webFrame.parent === null && e.webFrame.nextSibling === null'), true, version);
    for (const [name, properties] of Object.entries(surfaces.rows[version].properties)) for (const p of properties) assert.strictEqual(view.preload(`'${p}' in e.${name}`), true, `${version} ${p}`);
    assert.strictEqual(view.preload(`'frameToken' in e.webFrame`), version === '44.12.2');
  }
});

inEveryOrder('executeJavaScript calls back too, with the value or the error', async (order) => {
  const view = new View({ order, preloads: [{ path: '/p', source: `${ALL} window.back = []; const f = (...a) => back.push([a.length, a[0], a[1] && a[1].message].join());
    say('a', e.webFrame.executeJavaScript('1 + 1', true, f)); say('b', e.webFrame.executeJavaScript('2 + 2', f)); say('c', e.webFrame.executeJavaScript('throw new Error("bad")', false, f));
    say('d', e.webFrame.executeJavaScript('5', () => { throw new Error('mine'); }))` }] });
  await settle();
  assert.deepStrictEqual([...view.preload('back')].sort(), ['2,,bad', '2,2,', '2,4,']);
  assert.deepStrictEqual(['a', 'b', 'c', 'd'].map((k) => view.preload(`done.${k}.join()`)), ['ok,2', 'ok,4', 'no,bad', 'ok,5']);
  assert.ok(view.logs.some((l) => l.kind === 'error' && /mine/.test(l.text)));
});

test('events, timers, url and Buffer do as Node\'s', async () => {
  const view = new View({ preloads: [{ path: '/p', source: `window.EE = require('events'); window.url = require('url'); window.B = Buffer; window.timers = require('timers')` }] });
  const story = `(EE) => { const out = [], e = new EE(), say = (n) => { const f = (...a) => out.push([n, ...a].join()); return f; };
    const a = say('a'), b = say('b');
    e.on('newListener', (n) => out.push('new ' + String(n))); e.on('x', a); e.once('x', b); e.prependListener('x', say('first'));
    out.push(e.emit('x', 1, 2), e.emit('x', 3), e.emit('none'), e.listenerCount('x'), e.eventNames().join());
    e.off('x', a); e.removeAllListeners('x'); out.push(e.listenerCount('x'));
    e.once('y', b); e.removeListener('y', b); out.push(e.emit('y'));
    e.on('z', function () { out.push(this === e); e.removeAllListeners(); }); e.on('z', b); e.emit('z');
    try { e.emit('error', new Error('unheard')); } catch (err) { out.push(err.message); }
    try { e.on('x', 5); } catch (err) { out.push(err.name); }
    function Old() { EE.call(this); } Object.setPrototypeOf(Old.prototype, EE.prototype); const o = new Old(); o.on('q', a); o.emit('q', 9);
    out.push(EE.EventEmitter === EE, e.setMaxListeners(3) === e, e.getMaxListeners());
    return JSON.stringify(out); }`;
  assert.strictEqual(view.preload(`(${story})(EE)`), eval(story)(NodeEmitter));

  const urls = ['http://user:pa%20ss@Host.com:8080/p/a/t/h?query=string&a=1#hash', 'https://example.com', 'file:///Users/x/a%20b.html', '/just/path?q', '//host/path',
    'mailto:a@b.c', 'app://bundle/index.html#top', 'relative/x.html', '?only=query', '#frag', 'http://a.com/b c', 'javascript:alert(1)', 'http://[::1]:80/x', '', 'http://a.com?x=1', 'HTTP://A.com/%7Bx%7D?a b', 'file:///', 'about:blank', 'data:text/html,<b>', 'https://a.com/x;y?z=/#?'];
  for (const u of urls) for (const query of [false, true]) {
    const mine = JSON.parse(view.preload(`JSON.stringify(url.parse(${JSON.stringify(u)}, ${query}))`));
    assert.deepStrictEqual(mine, JSON.parse(JSON.stringify(nodeUrl.parse(u, query))), u);
    assert.strictEqual(view.preload(`url.format(url.parse(${JSON.stringify(u)}))`), nodeUrl.format(nodeUrl.parse(u)), u);
  }
  assert.strictEqual(view.preload(`url.parse('//host/path', false, true).host`), 'host');
  assert.strictEqual(view.preload(`url.format({ protocol: 'https', hostname: 'h', port: 1, pathname: 'p', query: { a: 1, b: ['x', 'y'] } })`), 'https://h:1/p?a=1&b=x&b=y');
  for (const [from, to] of [['http://a.com/b/c/d?q', '../e'], ['http://a.com/b/c', '/x'], ['http://a.com/b/c', '//z.com/y'], ['/one/two/three', 'four'], ['http://a.com/b', '?q'],
    ['http://a.com/b?x', '#h'], ['http://a.com', 'http://b.com/c']])
    assert.strictEqual(view.preload(`url.resolve(${JSON.stringify(from)}, ${JSON.stringify(to)})`), nodeUrl.resolve(from, to), `${from} ${to}`);

  const buffers = ['B.from("héllo €😀").toString("hex")', 'B.from("68e9", "hex").toString("latin1")', 'B.from("aGk_-w", "base64").toString("hex")', 'B.from("hi").toString("base64")',
    'B.from([1, 256, -1]).toString("hex")', 'B.concat([B.from("a"), B.from("bc")]).toString()', 'B.concat([B.from("abc")], 2).toString()', 'B.byteLength("é")', 'B.isBuffer(B.alloc(1))',
    'B.isBuffer(new Uint8Array(1))', 'JSON.stringify(B.from("a"))', 'B.from("abc").equals(B.from("abc"))', 'B.compare(B.from("a"), B.from("b"))', 'B.alloc(3, "ab").toString()',
    'B.alloc(2, 7).toString("hex")', 'B.from("abcdef").slice(1, -1).toString()', 'B.from("abcdef").toString("utf8", 1, 3)', 'B.from("abcabc").indexOf("ca")', 'B.from("abc").includes("d")',
    '(() => { const b = B.alloc(8); b.writeUInt32BE(0xdeadbeef, 0); b.writeInt16LE(-2, 4); return [b.toString("hex"), b.readUInt32BE(0), b.readInt16LE(4), b.readUInt8(1)].join(); })()',
    '(() => { const b = B.alloc(8); b.writeDoubleLE(1.5); return b.readDoubleLE(0); })()', '(() => { const b = B.alloc(5); return [b.write("héy", 1), b.toString("hex")].join(); })()',
    '(() => { const a = B.from("abc"), b = B.alloc(4); return [a.copy(b, 1), b.toString("hex")].join(); })()', 'B.from("hi", "utf16le").toString("hex")',
    'B.isEncoding("UTF-8") + "" + B.isEncoding("nope")', '(() => { const a = new Uint8Array([1, 2]).buffer, b = B.from(a, 1); b[0] = 9; return new Uint8Array(a).join(); })()'];
  for (const b of buffers) assert.strictEqual(view.preload(b), eval(`((B) => ${b})(Buffer)`), b);
  assert.throws(() => view.preload('B.from(5)'), /TypeError|must be/);
  assert.strictEqual(view.preload('typeof timers.setTimeout + typeof timers.clearInterval + typeof timers.setImmediate'), 'functionfunctionfunction');
});

// --- What reaches the host

const TOP = `const { ipcRenderer } = require('electron'); window.ipc = ipcRenderer;`;

inEveryOrder('sendSync on a preload\'s first line gets its answer', (order) => {
  const view = new View({ order, sync: (m) => ({ a: m.a }), preloads: [{ path: '/p', source: `window.got = require('electron').ipcRenderer.sendSync('first', { a: [1, undefined] });` }] });
  assert.strictEqual(view.preload('got.length === 1 && got[0].a[0] === 1 && 1 in got[0].a'), true);
  assert.deepStrictEqual(view.of('sync').map((m) => [m.c, typeof m.a, typeof m.id]), [['first', 'string', 'number']]);
});

inEveryOrder('an unanswered sendSync is posted once, with its id, and throws; null as an answer is null', (order) => {
  let answer = null;
  const view = new View({ order, sync: () => answer, preloads: [{ path: '/p', source: TOP }] });
  assert.throws(() => view.preload(`ipc.sendSync('save', { text: 'x' })`), { name: 'Error', message: 'sendSync: no answer from the app' });
  const [asked] = view.of('sync'), posted = view.of('sync-unanswered');
  assert.strictEqual(posted.length, 1);
  assert.deepStrictEqual({ ...posted[0], k: 'sync' }, asked);
  assert.strictEqual(view.messages.at(-1).via, 'post');
  answer = { a: '{"v":1,"root":null,"nodes":[]}' };
  assert.strictEqual(view.preload(`ipc.sendSync('save')`), null);
  answer = { e: 'no handler' };
  assert.throws(() => view.preload(`ipc.sendSync('save')`), { message: 'no handler' });
  assert.strictEqual(view.of('sync-unanswered').length, 1);
  view.dead = true;     // the prompt never reaches the host
  assert.throws(() => view.preload(`ipc.sendSync('late')`), { message: 'sendSync: no answer from the app' });
  assert.strictEqual(view.of('sync-unanswered').length, 2);
});

inEveryOrder('a prompt carries ASCII without a backslash, and an old encoding changes nothing', (order) => {
  const view = new View({ order, yen: true, sync: (m) => ({ a: m.a }), preloads: [{ path: '/p', source: TOP }] });
  const channel = `"\\\\\\n\\u00e9`, value = `"\\\\\\n\\u00e9\\ud800¥`;
  assert.strictEqual(view.preload(`ipc.sendSync("${channel.replace('"', '\\"')}", "${value.replace('"', '\\"')}")[0]`), '"\\\né\ud800¥');
  assert.strictEqual(view.of('sync')[0].c, '"\\\né');
  assert.ok(view.promptTexts.length >= 3);
  for (const text of view.promptTexts) {
    assert.ok(text.startsWith('recaulk:') && /^[\x20-\x5b\x5d-\x7e]*$/.test(text), text);
    assert.strictEqual(encodeURIComponent(decodeURIComponent(text.slice(8))), text.slice(8));
  }
});

test('the exact text of each message', () => {
  const view = new View({ order: ['private', 'page', 'preload'], sync: () => ({ a: '{"v":1,"root":1,"nodes":[]}' }), preloads: [{ path: '/p', source: TOP }] });
  const claims = view.promptTexts.map((t) => decodeURIComponent(t));
  assert.deepStrictEqual(claims, [`recaulk:{"k":"claim","s":"${view.secrets.private}","o":1700000000000}`,
    `recaulk:{"k":"claim","s":"${view.secrets.preload}","o":1700000000000}`]);
  view.preload(`ipc.send('c', 1); ipc.sendToHost('h'); ipc.sendSync('s'); ipc.invoke('i')`);
  const t = view.tokens()[1];
  const one = '{\\"v\\":1,\\"root\\":{\\"r\\":0},\\"nodes\\":[[\\"array\\",1,0,1]]}', none = '{\\"v\\":1,\\"root\\":{\\"r\\":0},\\"nodes\\":[[\\"array\\",0]]}';
  assert.deepStrictEqual(view.messages.slice(2).map((x) => (x.via === 'prompt' ? decodeURIComponent(x.text) : x.text)), [
    `{"t":"${t}","k":"send","c":"c","a":"${one}"}`, `{"t":"${t}","k":"to-host","c":"h","a":"${none}"}`,
    `recaulk:{"t":"${t}","k":"sync","c":"s","id":1,"a":"${none}"}`, `{"t":"${t}","k":"invoke","c":"i","id":2,"a":"${none}"}`]);
});

test('a channel that no host can read throws, and nothing is sent', async () => {
  const view = new View({ sync: () => ({ a: '' }), preloads: [{ path: '/p', source: TOP }] });
  const before = view.messages.length;
  for (const channel of [`'\\ud800'`, `'a\\udc00b'`, '5', 'undefined', '{}']) {
    for (const how of ['send', 'sendSync', 'sendToHost', 'postMessage']) assert.throws(() => view.preload(`ipc.${how}(${channel})`), /TypeError|channel/, `${how} ${channel}`);
    view.preload(`window.why = null; ipc.invoke(${channel}).catch((e) => { why = e.message; })`);
    await settle();
    assert.match(view.preload('why'), /channel/);
  }
  assert.strictEqual(view.messages.length, before);
  view.preload(`ipc.send('ok', '\\ud800')`);
  assert.strictEqual(view.of('send').length, 1);
});

inEveryOrder('events and replies arrive, for this document only', async (order) => {
  const view = new View({ order, preloads: [{ path: '/p', source: `${TOP} window.heard = [];
    ipc.on('news', (e, ...a) => heard.push([e.sender === ipc, e.ports.length, ...a])); ipc.on('bad', () => { throw new Error('mine'); })` }] });
  assert.strictEqual(view.deliver({ k: 'event', c: 'news', a: '{"v":1,"root":{"r":0},"nodes":[["array",2,0,1,1,"b"]]}' }), true);
  assert.deepStrictEqual([...view.preload('heard[0]')], [true, 0, 1, 'b']);
  for (const kind of ['event', 'reply', 'files'])
    assert.strictEqual(view.deliver({ d: 'doc-0', k: kind, c: 'news', id: 1, a: '{"v":1,"root":{"r":0},"nodes":[["array",0]]}' }), false);
  assert.strictEqual(view.preload('heard.length'), 1);
  assert.strictEqual(view.deliver({ k: 'event', c: 'bad', a: '{"v":1,"root":{"r":0},"nodes":[["array",0]]}' }), true);
  assert.match(view.logs.at(-1).text, /mine/);
  view.preload(`ipc.invoke('a').then((v) => heard.push(v)); ipc.invoke('b').catch((e) => heard.push(e.message))`);
  const [a, b] = view.of('invoke');
  assert.notStrictEqual(a.id, b.id);
  assert.strictEqual(view.deliver({ k: 'reply', id: b.id, e: 'Error: no' }), true);
  assert.strictEqual(view.deliver({ k: 'reply', id: a.id, a: '{"v":1,"root":{"u":0},"nodes":[]}' }), true);
  assert.strictEqual(view.deliver({ k: 'reply', id: a.id, a: '{"v":1,"root":3,"nodes":[]}' }), true, 'a second reply is nothing');
  await settle();
  assert.deepStrictEqual([...view.preload('heard')].slice(1).map(String).sort(), ["Error invoking remote method 'b': Error: no", 'undefined']);
});

inEveryOrder('a page kept in the cache claims again, and its old calls end', async (order) => {
  const view = withApi({ order });
  view.page(`api.invoke('slow').catch((e) => { window.ended = e.message; })`);
  const old = view.tokens();
  view.restore();
  await settle();
  assert.strictEqual(view.of('claim').length, 4);
  assert.match(view.page('ended'), /Error invoking remote method 'slow'/);
  view.page(`api.send('again')`);
  assert.deepStrictEqual(view.refused, []);
  const [sent] = view.of('send');
  assert.ok(view.tokens().includes(sent.t) && !old.includes(sent.t));
  view.trusted('PageTransitionEvent', 'pageshow', view.windowImpl, { persisted: false });
  assert.strictEqual(view.of('claim').length, 4, 'an ordinary load claims only once');
});

inEveryOrder('after document.open() a second run puts the listeners back and does not claim', async (order) => {
  const view = withApi({ order });
  view.documentOpen();
  view.restore();
  assert.strictEqual(view.of('claim').length, 2, 'control: with no listeners nothing claims');
  view.inject([...order].reverse());
  view.inject();
  assert.strictEqual(view.of('claim').length, 2, 'a second run claimed');
  view.restore();
  assert.strictEqual(view.of('claim').length, 4);
  view.page(`api.send('alive')`);
  assert.strictEqual(view.of('send').length, 1);
  assert.strictEqual(view.preload(`calls.length`), 0);
});

test('a document that could not claim sends nothing, and says so', async () => {
  const view = new View({ order: [] });
  view.options.order = ['page', 'preload', 'private'];
  view.options.preloads = [{ path: '/p', source: TOP }];
  view.dead = true;
  view.newDocument();
  for (const call of [`send('c')`, `sendSync('c')`, `sendToHost('c')`]) assert.throws(() => view.preload(`ipc.${call}`), /this document has no connection to the app/, call);
  for (const fn of view.worlds.private.intervals) fn();
  assert.deepStrictEqual([view.messages.length, view.refused.length], [0, 0]);
  assert.strictEqual(view.preload(`__recaulk.deliver({ d: null, k: 'event', c: 'x', a: '' })`), false);
});

inEveryOrder('preloads run in turn, and one that throws is reported and stops no other', (order) => {
  const view = new View({ order, preloads: [{ path: '/session.js', source: 'window.ran = ["session"]; exports.x = 1 // a last comment' }, { path: '/bad é.js', source: 'throw new RangeError("bad")' },
    { path: '/syntax.js', source: '}); (' }, { path: '/odd.js', source: 'throw () => {}' }, { path: '/window.js', source: `ran.push('window', typeof exports.x, this === window)` }] });
  assert.deepStrictEqual([...view.preload('ran')], ['session', 'window', 'undefined', true]);
  const errors = view.of('preload-error').map((m) => JSON.parse(m.a));
  assert.deepStrictEqual(errors.map((a) => a.nodes[0][3]), ['/bad é.js', '/syntax.js', '/odd.js']);
  assert.deepStrictEqual(errors[0].nodes[1].slice(0, 3), ['error', 'RangeError', 'bad']);
  assert.ok(view.logs.some((l) => l.kind === 'error' && l.text.includes('/bad é.js')));
});

inEveryOrder('process emits what a preload waits for', (order) => {
  const view = new View({ order, preloads: [{ path: '/p', source: `window.heard = []; for (const n of ['loaded', 'document-start', 'document-end', 'exit']) process.once(n, () => heard.push(n));` }] });
  view.page(`document.dispatchEvent(new Event('DOMContentLoaded')); window.dispatchEvent(new PageTransitionEvent('pagehide'))`);
  assert.deepStrictEqual([...view.preload('heard')], ['loaded', 'document-start']);
  view.trusted('Event', 'DOMContentLoaded', view.documentImpl);
  view.trusted('PageTransitionEvent', 'pagehide', view.windowImpl, { persisted: true });
  assert.strictEqual(view.preload('heard.length'), 3);
  view.trusted('PageTransitionEvent', 'pagehide');
  assert.deepStrictEqual([...view.preload('heard')], ['loaded', 'document-start', 'document-end', 'exit']);
});

test('without the page\'s half the preloads still run, late, and exposing throws', () => {
  const view = new View({ order: ['preload'], preloads: [{ path: '/p', source: `window.ran = true; try { require('electron').contextBridge.exposeInMainWorld('a', 1); } catch (e) { window.why = e.message; }` }] });
  assert.strictEqual(view.preload('window.ran'), undefined);
  view.trusted('Event', 'DOMContentLoaded', view.documentImpl);
  assert.strictEqual(view.preload('ran'), true);
  assert.match(view.preload('why'), /page/);
  assert.ok(view.logs.some((l) => l.kind === 'error'));
});

inEveryOrder('getPathForFile finds a noted file by name, size and time, where the version has it', (order) => {
  const preloads = [{ path: '/p', source: `const { contextBridge, webUtils } = require('electron'); window.utils = webUtils; if (webUtils) contextBridge.exposeInMainWorld('pathOf', (f) => webUtils.getPathForFile(f))` }];
  const view = new View({ order, preloads });
  const note = (...a) => assert.strictEqual(view.deliver({ k: 'files', a: a.map(([path, size, modified]) => ({ name: path.split('/').pop(), size, modified, path })) }), true);
  const file = (text, name, modified) => `new File(['${text}'], '${name}', { lastModified: ${modified} })`;
  const both = (f) => { const [page, preload] = [view.page(`pathOf(${f})`), view.preload(`utils.getPathForFile(${f})`)]; assert.strictEqual(page, preload); return page; };
  note(['/x/a.txt', 3, 1700000000123], ['/y/a.txt', 4, 1700000000123], ['/z/a.txt', 3, 1700000009000]);
  assert.strictEqual(both(file('1234', 'a.txt', 1700000000123)), '/y/a.txt');
  assert.strictEqual(both(file('123', 'a.txt', 1700000000123)), '/x/a.txt');
  assert.strictEqual(both(file('123', 'a.txt', 1700000009000)), '/z/a.txt');
  assert.strictEqual(both(file('123', 'a.txt', 1700000000124)), '', 'another time');
  assert.strictEqual(both(file('123', 'a.txt', 1700000000000)), '/x/a.txt', 'a time that WebKit gives in whole seconds');
  assert.strictEqual(both(file('12', 'a.txt', 1700000000123)), '');
  // Two files that nothing tells apart: no path is a guess, and no path is given away.
  note(['/one/.gitkeep', 0, 1700000001000], ['/two/.gitkeep', 0, 1700000001500]);
  for (const ask of [() => view.page(`pathOf(${file('', '.gitkeep', 1700000001000)})`), () => view.preload(`utils.getPathForFile(${file('', '.gitkeep', 1700000001000)})`)])
    assert.throws(ask, (e) => /\.gitkeep/.test(e.message) && !/one|two/.test(e.message));
  assert.strictEqual(both(file('', '.gitkeep', 1700000001500)), '/two/.gitkeep');
  note(['/x/a.txt', 3, 1700000000123]);
  assert.strictEqual(both(file('123', 'a.txt', 1700000000123)), '/x/a.txt', 'the same path twice is one path');
  for (const not of [`{ name: 'a.txt', size: 3, lastModified: 1700000000123 }`, 'null', '"a.txt"', 'undefined'])
    assert.throws(() => view.preload(`utils.getPathForFile(${not})`), { name: 'TypeError', message: 'getPathForFile expected to receive a File object but one was not provided' }, not);
  assert.strictEqual(view.preload(`utils.getPathForFile(new Blob(['x']))`), '', 'a Blob has no path');
  const old = new View({ order, version: '28.3.3', preloads });
  assert.strictEqual(old.deliver({ k: 'files', a: [{ name: 'a.txt', size: 3, modified: 1, path: '/x/a.txt' }] }), true);
  assert.strictEqual(old.preload('utils'), undefined);
});

test('the last 200 noted files are kept, and more if they came at once', () => {
  const view = new View({ preloads: [{ path: '/p', source: `window.utils = require('electron').webUtils` }] });
  const note = (name, n) => view.deliver({ k: 'files', a: Array.from({ length: n }, (_, i) => ({ name: `${name}${i}`, size: 1, modified: 5, path: `/${name}${i}` })) });
  const has = (name) => view.preload(`utils.getPathForFile(new File(['x'], '${name}'))`) === `/${name}`;
  note('a', 300);
  assert.deepStrictEqual([has('a0'), has('a299')], [true, true]);
  note('b', 150);
  assert.deepStrictEqual([has('b149'), has('a49'), has('a50')], [true, true, false]);
});

inEveryOrder('a File that crosses has its name, type and size, and says that its bytes do not', (order) => {
  const view = withApi({ order });
  assert.deepStrictEqual([...view.page(`const f = api.echo(new File(['123'], 'a.txt', { type: 't/x' })); [f instanceof File, f.name, f.size, f.type]`)], [true, 'a.txt', 3, 't/x']);
  assert.throws(() => view.preload('last.text()'), /not available/);
});

inEveryOrder('postMessage carries its message, as send does', (order) => {
  const view = new View({ order, preloads: [{ path: '/p', source: `${ALL} e.ipcRenderer.postMessage('port', { deep: [1, 'two'] }); e.ipcRenderer.postMessage('none', undefined, []); e.ipcRenderer.send('port', { deep: [1, 'two'] })` }] });
  const [posted, none, sent] = view.of('send');
  assert.deepStrictEqual([posted.c, none.c], ['port', 'none']);
  assert.strictEqual(posted.a, sent.a);
  assert.match(posted.a, /deep.*two/);
});

inEveryOrder('exposeInIsolatedWorld of world 0 is the page', (order) => {
  for (const version of ['28.3.3', '44.12.2']) {
    const view = new View({ order, version, preloads: [{ path: '/p', source: `require('electron').contextBridge.exposeInIsolatedWorld(0, 'api', { add: (a, b) => a + b })` }] });
    assert.strictEqual(view.page('api.add(1, 2)'), 3, version);
  }
});

inEveryOrder('a promise of something that cannot cross is rejected on the other side', async (order) => {
  const view = new View({ order, preloads: [{ path: '/p', source: `require('electron').contextBridge.exposeInMainWorld('api', {
    symbol: () => Promise.resolve(Symbol('s')), blob: () => Promise.resolve({ b: new Blob(['x']) }), fails: () => Promise.reject(Symbol('s')) })` }] });
  view.page(`window.out = {}; for (const k of ['symbol', 'blob', 'fails']) api[k]().then(() => { out[k] = 'ok'; }, (e) => { out[k] = e.message; })`);
  await settle();
  assert.match(view.page('out.symbol'), /symbol cannot cross/);
  assert.match(view.page('out.blob'), /Blob cannot cross/);
  assert.match(view.page('out.fails'), /symbol cannot cross/);
});

inEveryOrder('typed arrays can be exposed, and are the page\'s own copies', (order) => {
  const view = new View({ order, preloads: [{ path: '/p', source: `window.mine = new Uint8Array([1, 2, 3]);
    require('electron').contextBridge.exposeInMainWorld('api', { bytes: mine, floats: new Float32Array([1.5]), buffer: mine.buffer })` }] });
  assert.deepStrictEqual([...view.page('api.bytes')], [1, 2, 3]);
  assert.strictEqual(view.page('api.bytes instanceof Uint8Array && api.floats instanceof Float32Array && api.floats[0] === 1.5 && api.buffer.byteLength === 3'), true);
  view.page('api.bytes[0] = 9');
  assert.deepStrictEqual([view.page('api.bytes[0]'), view.preload('mine[0]')], [9, 1]);
});

inEveryOrder('a listener that throws stops neither document-start nor the script', (order) => {
  const view = new View({ order, preloads: [{ path: '/p', source: `window.heard = []; process.on('loaded', () => { throw new Error('at loaded'); });
    for (const n of ['document-start', 'document-end', 'exit']) process.on(n, () => { heard.push(n); throw new Error('at ' + n); });` }] });
  assert.deepStrictEqual([...view.preload('heard')], ['document-start']);
  view.trusted('Event', 'DOMContentLoaded', view.documentImpl);
  view.trusted('PageTransitionEvent', 'pagehide');
  assert.deepStrictEqual([...view.preload('heard')], ['document-start', 'document-end', 'exit']);
  for (const n of ['loaded', 'document-start', 'document-end', 'exit']) assert.ok(view.logs.some((l) => l.kind === 'error' && l.text.includes(`at ${n}`)), n);
  assert.deepStrictEqual(view.reported, []);
});

inEveryOrder('a reply that cannot be read ends its invoke', async (order) => {
  const view = new View({ order, preloads: [{ path: '/p', source: `${ALL} say('a', e.ipcRenderer.invoke('ch'))` }] });
  assert.strictEqual(view.deliver({ k: 'reply', id: view.of('invoke')[0].id, a: 'not clone text' }), true);
  await settle();
  assert.match(view.preload('done.a.join()'), /^no,Error invoking remote method 'ch': /);
});

test('deliver refuses a kind it does not know', () => {
  const view = new View({ preloads: [{ path: '/p', source: ALL }] });
  assert.throws(() => view.deliver({ k: 'other' }), /cannot deliver other/);
});

test('a preload\'s error reaches the console, and its source is named by its path', () => {
  const view = new View({ preloads: [{ path: '/app/bad é.js', source: `window.stack = new Error('x').stack; throw new RangeError('at the top')` }] });
  assert.ok(view.logs.some((l) => l.kind === 'error' && l.text.includes('RangeError: at the top')));
  assert.ok(view.preload('stack').includes('/app/bad%20%C3%A9.js'));
});

// --- Our own helpers

test('only an enabled embedder reports an inert webview and signals failure on its element', () => {
  for (const webviewTag of [false, true]) {
    const view = new View({ order: ['private'], webviewTag });
    view.page(`
      var errors = 0;
      function guest() {
        const el = document.createElement('webview');
        el.setAttribute('src', 'https://example.invalid/private');
        el.addEventListener('error', () => errors++);
        return el;
      }
      const box = document.createElement('div');
      box.insertBefore(guest(), null);
    `);
    assert.strictEqual(view.of('webview-unavailable').length, 0);
    view.page('document.documentElement.insertBefore(box, null); document.documentElement.insertBefore(guest(), null)');
    for (const fire of view.worlds.private.timers.splice(0)) fire();
    assert.strictEqual(view.page('errors'), webviewTag ? 2 : 0);
    view.page('box.remove(); document.documentElement.insertBefore(box, null)');
    for (const fire of view.worlds.private.timers.splice(0)) fire();
    assert.strictEqual(view.page('errors'), webviewTag ? 3 : 0);
    const reports = view.messages.filter(({ m }) => m.k === 'webview-unavailable');
    assert.strictEqual(reports.length, webviewTag ? 1 : 0);
    if (webviewTag) {
      assert.strictEqual(reports[0].world, 'private');
      assert.deepStrictEqual(Object.keys(reports[0].m).sort(), ['k', 't']);
      assert.ok(view.logs.some(({ kind, text }) => kind === 'error' && text.includes('<webview>')));
    }
    assert.ok(!JSON.stringify(view.logs).includes('example.invalid'));
  }
});

test('a container with shadowed DOM properties cannot hide a nested webview', () => {
  const view = new View({ order: ['private'], webviewTag: true });
  view.worlds.private.run(`
    const form = document.createElement('form');
    form.insertBefore(document.createElement('webview'), null);
    Object.defineProperties(form, { nodeType: { value: {} }, querySelectorAll: { value: {} } });
    document.documentElement.insertBefore(form, null);
  `);
  assert.strictEqual(view.of('webview-unavailable').length, 1);
});

test('the private world beats and tells when the page is heard, and only that', () => {
  const view = new View({ order: ['private'] });
  const element = view.page(`document.createElement('audio')`);
  assert.ok(element);
  const beat = () => { for (const fn of view.worlds.private.intervals) fn(); };
  beat();
  assert.strictEqual(view.of('beat').length, 1);
  assert.ok(view.messages.slice(1).every((x) => x.world === 'private' && x.via === 'post'));
  const impl = { kind: 'HTMLMediaElement', nodeType: 1, listeners: [], parent: view.documentImpl, attributes: new Map(), paused: false, ended: false, muted: false, volume: 1 };
  const heard = () => view.of('audio').map((m) => JSON.parse(m.a).nodes[0][2]);
  view.trusted('Event', 'playing', impl);
  view.trusted('Event', 'volumechange', impl);
  assert.deepStrictEqual(heard(), [true]);
  impl.muted = true; view.trusted('Event', 'volumechange', impl);
  assert.deepStrictEqual(heard(), [true, false]);
  impl.muted = false; view.trusted('Event', 'volumechange', impl);
  impl.paused = true; beat();         // taken out of the page: its events no longer pass the document
  assert.deepStrictEqual(heard(), [true, false, true, false]);
  view.trusted('Event', 'play', { kind: 'Element', nodeType: 1, listeners: [], parent: view.documentImpl, attributes: new Map() });
  assert.deepStrictEqual(view.reported, []);
  for (const [key, silent, loud] of [['ended', true, false], ['volume', 0, 0.5]]) {
    const before = heard().length;
    Object.assign(impl, { paused: false, [key]: silent }); view.trusted('Event', 'play', impl);
    assert.strictEqual(heard().length, before, `${key} counts as heard`);
    impl[key] = loud; view.trusted('Event', 'volumechange', impl);
    impl[key] = silent; view.trusted('Event', 'volumechange', impl);
    assert.deepStrictEqual(heard().slice(before), [true, false], key);
    impl[key] = loud;
  }
  const count = heard().length;
  impl.paused = false; view.trusted('Event', 'play', impl);
  view.documentOpen(); view.inject(); view.restore();
  assert.strictEqual(heard().length, count + 2, 'a new document is told again');
  beat();
  assert.strictEqual(view.of('beat').length, 3, 'two timers beat');
  assert.deepStrictEqual(view.refused, []);
});

test('the private world tells once that its document is parsed, and again under a new token', () => {
  const view = new View({ order: ['private'] });
  const parsed = () => view.of('parsed').length;
  view.page(`for (const to of [document, window]) to.dispatchEvent(new Event('DOMContentLoaded', { bubbles: true }))`);
  assert.strictEqual(parsed(), 0, 'the page said so');
  view.restore();
  assert.strictEqual(parsed(), 0, 'it is not parsed yet');
  view.trusted('Event', 'DOMContentLoaded', view.documentImpl);
  assert.strictEqual(parsed(), 1);
  view.documentOpen(); view.inject();
  view.trusted('Event', 'DOMContentLoaded', view.documentImpl);
  assert.strictEqual(parsed(), 1, 'written anew');
  view.restore();
  assert.strictEqual(parsed(), 2, 'back out of the cache');
  assert.deepStrictEqual(view.refused, []);
});

process.exitCode = 1;           // until it is through: Node ends with 0 when a case waits for what never comes
(async () => {
  let failed = 0;
  const only = process.argv[2];
  for (const [name, run] of tests) {
    if (only && !name.includes(only)) continue;
    try {
      const note = await run();
      if (note) console.log(`note: ${name}: ${note}`);
    } catch (e) {
      failed++;
      console.log(`FAIL ${name}\n     ${String(e && e.stack || e).split('\n').slice(0, 6).join('\n     ')}`);
    }
  }
  console.log(`${tests.length} tests, ${failed} failed`);
  process.exitCode = failed ? 1 : 0;
})();
