'use strict';
// spec: electron/runtime/js/clone.js -- a value crosses as text and arrives as structured clone would leave it, whatever
//       realm made it and whatever the page has done to the built-ins; and text that encode cannot have made is refused
//       whole. "The same" is this Node's own structuredClone, except where DIFFERENCES says otherwise.
//
// Genuine Electron's own answers, 28.3.3 and 44.12.2, are in electron/tests/stage2/expected (its question "clone"), and agree
// with this file but for what DIFFERENCES and the header of clone.js name: a Buffer arrives as a Uint8Array both ways; an
// Error subclass as the built-in error its name is, or as Error, without its own fields but with its cause; an array keeps
// its named properties; and what cannot cross throws a plain Error, "An object could not be cloned.", in both directions.
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const { types } = require('util');

const FILE = path.resolve(__dirname, '../../runtime/js/clone.js');
const TEXT = fs.readFileSync(FILE, 'utf8');

// A realm of its own with a codec of its own, as the page's process and the main process have. It cannot make code from
// strings, so a codec that tried would throw.
function realm(before) {
  const context = vm.createContext({}, { codeGeneration: { strings: false, wasm: false } });
  const run = (source) => vm.runInContext(source, context);
  if (before) run(before);
  run(TEXT);
  return { run, make: (source) => run(`(${source})`), clone: run('clone') };
}
const HERE = { make: (source) => vm.runInThisContext(`(${source})`), clone: require(FILE) };
globalThis.Buffer = Buffer;

// What a program can see of a value: kinds, contents, order, holes, identity, and where a view lies in its buffer.
function see(value) {
  const seen = new Map();
  const walk = (v) => {
    if (typeof v === 'string') return JSON.stringify(v);
    if (typeof v === 'bigint') return `${v}n`;
    if (Object.is(v, -0)) return '-0';
    if (typeof v !== 'object' || v === null) return String(v);
    if (seen.has(v)) return `#${seen.get(v)}`;
    seen.set(v, seen.size);
    const props = (skip) => Reflect.ownKeys(v).filter((k) => !skip(String(k))).map((k) => {
      const d = Reflect.getOwnPropertyDescriptor(v, k);
      return `${String(k)}${d.enumerable ? '' : '!'}=${walk(v[k])}`;
    }).join();
    const none = () => false;
    if (Array.isArray(v)) return `Array(${v.length})[${props((k) => k === 'length')}]`;
    if (types.isMap(v)) return `Map{${[...Map.prototype.entries.call(v)].map(([k, x]) => `${walk(k)}=>${walk(x)}`)}}`;
    if (types.isSet(v)) return `Set{${[...Set.prototype.values.call(v)].map(walk)}}`;
    if (types.isDate(v)) return `Date(${Date.prototype.getTime.call(v)})${props(none)}`;
    if (types.isRegExp(v)) return `RegExp(${v.source},${v.flags},${v.lastIndex})`;
    if (types.isArrayBuffer(v)) return `ArrayBuffer(${Buffer.from(v).toString('hex')})`;
    if (ArrayBuffer.isView(v)) {
      const name = types.isDataView(v) ? 'DataView' : v[Symbol.toStringTag];
      return `${name}(${v.byteOffset},${v.byteLength},${walk(v.buffer)})`;
    }
    if (types.isNativeError(v)) {
      return `Error(${v.name},${Object.prototype.hasOwnProperty.call(v, 'message') ? walk(v.message) : 'none'},`
        + `${walk(v.stack)},${Object.prototype.hasOwnProperty.call(v, 'cause') ? walk(v.cause) : 'none'})`
        + Reflect.ownKeys(v).filter((k) => !['stack', 'message', 'cause'].includes(k)).join();
    }
    if (types.isBoxedPrimitive(v)) return `Boxed(${walk(v.valueOf())})`;
    return `{${props(none)}}`;
  };
  return walk(value);
}

// Each value is source, so that it is made in the realm that sends it.
const VALUES = {
  'primitives': '[1, -1.5, 1e21, 5e-324, 0, -0, NaN, Infinity, -Infinity, "", "a", true, false, null, undefined]',
  'strings': '["\\u0000\\u001f\\"\\\\/", "\\u2028\\u2029", "\\ud83d\\ude00", "\\ud800", "x\\udc00y", "\\u007f\\u00e9"]',
  'BigInt': '[0n, -1n, 123456789012345678901234567890n, -(2n ** 200n)]',
  'object': '({ b: 1, a: { c: [1, { d: 2 }] }, 7: "seven", "": 0, "a b": 1 })',
  'an own __proto__': 'JSON.parse(\'{"__proto__":{"polluted":1},"constructor":{"prototype":{"polluted":1}},"toString":3}\')',
  'no prototype': 'Object.assign(Object.create(null), { a: 1 })',
  'class instance': 'new (class A { constructor() { this.x = 1; } get y() { return 2; } })()',
  'class with a tag': 'new (class A { constructor() { this.x = 1; } get [Symbol.toStringTag]() { return "Map"; } })()',
  'an own tag': '({ [Symbol.toStringTag]: "Promise", a: 1 })',
  'symbol and hidden keys': 'Object.defineProperty({ [Symbol()]: 1, a: 2 }, "z", { value: () => 1 })',
  'getter': '({ get a() { return { b: 3 }; } })',
  'a getter that deletes and adds': '({ get a() { delete this.b; this.c = 1; return 1; }, b: 2 })',
  'array': '[1, [2, [3]], "x"]',
  'sparse array': '(() => { const a = [1, , 3, undefined]; a.length = 7; return a; })()',
  'long sparse array': '(() => { const a = []; a.length = 4294967295; a[4294967290] = 1; return a; })()',
  'array with names': 'Object.assign([1], { foo: 2, "-1": 3, "01": 4, 4294967295: 5, __proto: 6 })',
  'a match': '"xay".match(/(?<n>a)/)',
  'dates': '[new Date(0), new Date(-1), new Date(8.64e15), new Date(NaN), Object.assign(new Date(1), { q: 1 })]',
  'map': 'new Map([["a", 1], [NaN, { b: 2 }], [-0, 3], [{}, new Map()], ["__proto__", 4]])',
  'a map its own getter changes': '(() => { const m = new Map(); m.set({ get a() { m.set("late", 1); return 1; } }, 2);'
    + ' m.set("x", 3); return m; })()',
  'set': 'new Set([1, "1", NaN, {}, new Set([undefined])])',
  'regexp': '[/a\\/b\\n[/]/giu, /x/dgimsy, new RegExp("[a--b]", "v"), new RegExp(""), new RegExp("\\n/")]',
  'used regexp': '(() => { const r = /a/g; r.exec("aaa"); r.extra = 1; return r; })()',
  'buffers': '[new ArrayBuffer(0), new Uint8Array([1]).buffer, new Uint8Array([1, 2]).buffer, new Uint8Array([1, 2, 255]).buffer]',
  'typed arrays': '[Int8Array, Uint8Array, Uint8ClampedArray, Int16Array, Uint16Array, Int32Array, Uint32Array, Float32Array,'
    + ' Float64Array].map((T) => new T([1, 200, 3.5])).concat([BigInt64Array, BigUint64Array].map((T) => new T([1n, 2n ** 63n])))',
  'Float16Array': 'typeof Float16Array === "function" ? new Float16Array([1.5]) : 0',
  'views of one buffer': '(() => { const b = new Uint8Array([...Array(24).keys()]).buffer; return { u: new Uint8Array(b, 2, 4),'
    + ' d: new DataView(b, 8), f: new Float64Array(b, 8, 1), e: new Uint8Array(b, 24), b }; })()',
  'typed array with a name': 'Object.assign(new Uint8Array(2), { q: 1 })',
  'cycles': '(() => { const o = { a: [] }; o.self = o; o.a.push(o, o.a); o.m = new Map([[o, o]]); o.s = new Set([o]); return o; })()',
  'one object twice': '(() => { const s = { a: 1 }, d = new Date(5); return [s, s, { s }, d, d]; })()',
  'errors': '[new Error("m"), new TypeError("t"), new RangeError(), new SyntaxError("s"), new ReferenceError("r"),'
    + ' new EvalError("e"), new URIError("u")]',
  'Error subclass': 'new (class E extends TypeError { constructor(m) { super(m); this.name = "E"; this.code = 7; } })("m")',
  'Error subclass by its parent\'s name': 'new (class E extends TypeError {})("m")',
  'AggregateError': 'new AggregateError([1], "m")',
  'error with a cause': '(() => { const c = { a: 1 }; return [c, new Error("m", { cause: c }), new Error("m", { cause: undefined })]; })()',
  'an error that causes itself': '(() => { const e = new Error("m"); e.cause = e; return e; })()',
  'odd errors': '[Object.assign(new Error("m"), { name: "RangeError" }), Object.assign(new Error("m"), { message: 5, stack: 9 }),'
    + ' Object.defineProperty(new Error("m"), "message", { get() { return "got"; } }),'
    + ' Object.defineProperty(new Error("m"), "message", { value: { toString() { return "ts"; }, valueOf() { return "vo"; } } })]',
  'boxed': '[Object(1), Object("ab"), Object(true), Object(2n), Object(-0), Object(NaN), Object.assign(new String("ab"), { z: 1 })]',
  'built-ins with no prototype': '[new Map([[1, 2]]), new Set([3]), new Uint8Array([4]).buffer, new Date(5), /6/g, Object(7n), Object("8"),'
    + ' new Uint8Array([9]), [10], { a: 11 }].map((v) => Object.setPrototypeOf(v, null))',
  'rows of a database': '[{ id: 1, name: "a", score: 0.5, note: null, data: new Uint8Array([1]) }, { id: 2 }, {}]'
    + '.map((row) => Object.assign(Object.create(null), row))',
  'old-style errors': '(() => { function Old(m) { this.message = m; } Old.prototype = Object.create(Error.prototype);'
    + ' function Named(m) { this.message = m; } Named.prototype = Object.create(Error.prototype, { constructor: { value: Named } });'
    + ' return [new Old("m"), new Named("n")]; })()',
  'built-in namespaces': '[Math, JSON]',
};

function test_arrives_as_structured_clone_leaves_it() {
  const [a, b] = [realm(), realm()];
  const wrong = [];
  for (const [name, source] of Object.entries(VALUES)) {
    for (const [way, from, to] of [['realm to realm', a, b], ['and back', b, a], ['page to main', a, HERE], ['main to page', HERE, b]]) {
      try {
        // Twice, since some of these values change as they are read.
        const want = see(structuredClone(from.make(source)));
        // A stack names the line that made it, so both are taken from the one value where that is safe.
        const value = from.make(source);
        const steady = /new \w*Error|new \(class E/.test(source) ? see(structuredClone(value)) : want;
        const got = see(to.clone.decode(from.clone.encode(value)));
        if (got !== steady) wrong.push(`${name}, ${way}:\n  got  ${got}\n  want ${steady}`);
      } catch (err) { wrong.push(`${name}, ${way}: ${err && err.stack}`); }
    }
  }
  assert.deepStrictEqual(wrong, []);
}

// What arrives belongs to the realm it arrives in, so that `instanceof` works there.
function test_arrives_in_the_receivers_realm() {
  const [a, b] = [realm(), realm()];
  const all = '({ Object: {}, Array: [], Map: new Map(), Set: new Set(), Date: new Date(0), RegExp: /x/, Error: new Error("m"),'
    + ' RangeError: new RangeError("m"), ArrayBuffer: new ArrayBuffer(1), Uint8Array: new Uint8Array(1),'
    + ' DataView: new DataView(new ArrayBuffer(1)), Number: Object(1) })';
  const value = b.clone.decode(a.clone.encode(a.make(all)));
  for (const [name, v] of Object.entries(value)) {
    assert.strictEqual(Object.getPrototypeOf(v), b.run(`${name}.prototype`), name);
  }
}

// DIFFERENCES from Node's structuredClone, each on purpose.
function test_differences_from_structured_clone() {
  const page = realm();
  const cross = (value) => page.clone.decode(HERE.clone.encode(value));

  // Node carves small Buffers out of one pool, and structuredClone sends all of it: other people's bytes, which a page
  // must not get. A view of a subclass, as Buffer is, takes only its own bytes along.
  const secret = Buffer.from('secret from the pool');
  const buffer = Buffer.from('ab');
  assert.ok(buffer.buffer.byteLength > 1000 && structuredClone(buffer).buffer.byteLength > 1000, 'Node pools no more');
  const text = HERE.clone.encode([secret, buffer, buffer]);
  assert.ok(text.length < 300, `${text.length} characters`);
  const [, got, again] = cross([secret, buffer, buffer]);
  assert.strictEqual(got, again);
  assert.strictEqual(Object.getPrototypeOf(got), page.run('Uint8Array.prototype'));
  assert.strictEqual(see(got), 'Uint8Array(0,2,ArrayBuffer(6162))');

  // A resizable buffer arrives with its bytes and a fixed length. Electron keeps it resizable (28.3.3 and 44.12.2). But then
  // a page could name the longest length it may grow to, and a few letters would claim that much of the main process.
  const resizable = new ArrayBuffer(4, { maxByteLength: 8 });
  assert.strictEqual(see(cross([new Uint8Array(resizable), resizable])), 'Array(2)[0=Uint8Array(0,4,ArrayBuffer(00000000)),1=#2]');
  assert.strictEqual(cross(resizable).resizable, false);

  // No page can tell a proxy by asking it, so one crosses as what it answers. structuredClone refuses it.
  assert.strictEqual(see(cross(new Proxy({ a: 1 }, {}))), '{a=1}');
  assert.throws(() => structuredClone(new Proxy({ a: 1 }, {})));
  // Its keys come in any order it likes, and still arrive.
  const keys = new Proxy({ b: 1, 1: 2 }, { ownKeys: () => ['b', '1'] });
  assert.strictEqual(see(cross(keys)), '{1=2,b=1}');
  // A proxy of anything that is more than its properties would arrive empty, so those are refused, as structuredClone
  // does: they inherit from a built-in without being one. Object.create(Date.prototype) looks the same, and is refused too.
  const other = realm();
  for (const [name, source] of Object.entries({
    'Date': 'new Date(1)', 'RegExp': '/x/', 'Error': 'new Error("m")', 'TypeError': 'new TypeError("m")',
    'Error subclass': 'new (class E extends Error {})("m")', 'Date subclass': 'new (class D extends Date {})(1)',
    'Number': 'Object(1)', 'String': 'Object("a")', 'Boolean': 'Object(true)', 'BigInt': 'Object(1n)', 'Map': 'new Map([[1, 2]])',
    'Set': 'new Set([1])', 'ArrayBuffer': 'new ArrayBuffer(2)', 'Uint8Array': 'new Uint8Array(2)', 'DataView': 'new DataView(new ArrayBuffer(2))',
  })) {
    for (const from of [page, other, HERE]) {
      const proxy = from.make(`new Proxy(${source}, {})`);
      assert.throws(() => structuredClone(proxy), undefined, `a proxy of ${name} does cross in Node`);
      refused(page.clone, proxy, `a proxy of ${name}`);
      refused(page.clone, [{ a: proxy }], `a proxy of ${name}, deeper`);
    }
  }
  // An error rebuilt from its prototype looks like a proxy too. structuredClone copies its properties. Here the error's
  // cause says what to send instead, since its message is Electron's; and both of those do cross.
  const advice = 'It inherits from a built-in such as Error or Date but is not one, or is a proxy of one.'
    + ' Send a plain object, or make it with the constructor.';
  class MyError extends Error {}
  const fields = { message: 'm', code: 7 };
  for (const value of [Object.create(Date.prototype), Object.assign(Object.create(MyError.prototype), fields),
    Object.assign(Object.create(Error.prototype), fields), new Proxy(new Error('m'), {})]) {
    assert.throws(() => HERE.clone.encode([value]), (err) => isCloneError(err, HERE.clone) && err.cause === advice);
  }
  assert.strictEqual(see(cross({ ...Object.assign(Object.create(MyError.prototype), fields) })), '{message="m",code=7}');
  assert.strictEqual(cross(new MyError('m')).message, 'm');
  // What has no prototype but has properties is taken for the plain object it nearly always is, as a database's rows are:
  // to try what else it may be is slow. So a Map like that crosses as its properties. Without any, it is a Map (VALUES).
  assert.strictEqual(see(cross(Object.assign(Object.setPrototypeOf(new Map([[1, 2]]), null), { a: 1 }))), '{a=1}');
  // Properties that would not cross do not count.
  const hidden = Object.defineProperty(Object.setPrototypeOf(new Map([[1, 2]]), null), 'a', { value: 1 });
  assert.strictEqual(see(cross(hidden)), 'Map{1=>2}');

  // A Promise with no prototype cannot be told from an empty object without calling it. structuredClone throws.
  assert.strictEqual(see(cross(Object.setPrototypeOf(Promise.resolve(1), null))), '{}');

  // One that lies about being an array's length is refused, not passed on.
  refused(HERE.clone, new Proxy([1, 2], { get: (t, k) => (k === 'length' ? 1 : t[k]) }), 'a lying array');
  refused(HERE.clone, new Proxy([1, 2], { get: (t, k) => (k === 'length' ? -1 : t[k]) }), 'a lying array');
}

function isCloneError(err, clone) {
  // As Electron's: `invoke` puts this text into its own error, name and all.
  return String(err) === 'Error: An object could not be cloned.' && err.constructor.name === 'Error'
    && !Object.prototype.hasOwnProperty.call(err, 'name') && Object.keys(err).length === 0 && (clone !== HERE.clone || err instanceof Error);
}
function refused(clone, value, name) {
  let text;
  try { text = clone.encode(value); } catch (err) {
    assert.ok(isCloneError(err, clone), `${name}: ${err && err.stack}`);
    return;
  }
  assert.fail(`${name} was encoded: ${text.slice(0, 100)}`);
}

// The shape every host object has in WebKit and V8: a constructor that is native code, and WebIDL's kind of tag.
const DOM = `(() => { const HTMLDivElement = function () {}.bind();
  const Node = Object.defineProperty({ constructor: HTMLDivElement }, Symbol.toStringTag, { value: 'HTMLDivElement', configurable: true });
  return Object.create(Object.create(Node)); })()`;

const CANNOT = {
  'function': '() => 1', 'class': 'class A {}', 'symbol': 'Symbol("q")', 'boxed symbol': 'Object(Symbol())',
  'WeakMap': 'new WeakMap()', 'WeakSet': 'new WeakSet()', 'WeakRef': 'new WeakRef({})', 'Promise': 'Promise.resolve(1)',
  'Promise subclass': 'new (class P extends Promise {})(() => {})', 'generator': '(function* () {})()',
  'array iterator': '[].values()', 'map iterator': 'new Map().entries()', 'arguments': '(function () { return arguments; })(1)',
  'Intl': 'new Intl.NumberFormat()', 'SharedArrayBuffer': 'new SharedArrayBuffer(4)',
  'view of a SharedArrayBuffer': 'new Uint8Array(new SharedArrayBuffer(4))', 'DOM node': DOM,
  'detached buffer': '(() => { const b = new ArrayBuffer(4); b.transfer(); return b; })()',
  'detached view': '(() => { const b = new ArrayBuffer(4), u = new Uint8Array(b); b.transfer(); return u; })()',
  'detached DataView': '(() => { const b = new ArrayBuffer(4), u = new DataView(b); b.transfer(); return u; })()',
  'view cut off': '(() => { const b = new ArrayBuffer(8, { maxByteLength: 16 }), u = new Uint8Array(b, 4, 4); b.resize(2); return u; })()',
};

function test_what_cannot_cross_throws_however_deep() {
  const wraps = {
    'alone': (s) => s, 'in an object': (s) => `({ a: ${s} })`, 'in an array': (s) => `[[[${s}]]]`,
    'as a map\'s key': (s) => `new Map([[${s}, 1]])`, 'as a map\'s value': (s) => `new Map([[1, ${s}]])`,
    'in a set': (s) => `new Set([${s}])`, 'as a cause': (s) => `new Error("m", { cause: ${s} })`,
    'fifty deep': (s) => `(() => { let v = ${s}; for (let i = 0; i < 50; i++) v = i % 2 ? [v] : { v }; return v; })()`,
  };
  const a = realm();
  for (const [name, source] of Object.entries(CANNOT)) {
    assert.throws(() => structuredCloneOrSerialize(a.make(source)), undefined, `${name} does cross in Node`);
    for (const [where, wrap] of Object.entries(wraps)) {
      const value = a.make(wrap(source));
      refused(a.clone, value, `${name} ${where}`);
      refused(HERE.clone, value, `${name} ${where}, from another realm`);
    }
  }
  // document.all: its typeof is 'undefined', and it is not undefined. V8 makes one only in its own tests' shell, so a
  // page has to show this one (Task 13); here is only that undefined itself still crosses.
  assert.strictEqual(a.clone.decode(a.clone.encode(undefined)), undefined);
}
// Node's structuredClone shares a SharedArrayBuffer; between processes, as v8.serialize has it, it cannot cross. Neither
// can say anything of a view of one (v8.serialize copies any view's bytes) or of the DOM's stand-in.
function structuredCloneOrSerialize(value) {
  if (String(value) === '[object HTMLDivElement]' || types.isSharedArrayBuffer(value.buffer)) throw new Error('not for Node to say');
  require('v8').deserialize(require('v8').serialize(value));
  return structuredClone(value);
}

// What a page's process holds for it, as the standards shape it: like DOM, and with members that are native and enumerable.
const WEB = `(() => { const native = () => function () {}.bind();
  const make = (tag, member, parent = Object.prototype) => Object.create(parent, { constructor: { value: native() },
    [Symbol.toStringTag]: { value: tag, configurable: true }, [member]: { get: native(), enumerable: true, configurable: true } });
  const Element = make('HTMLElement', 'title'), Exception = make('DOMException', 'code', Error.prototype);
  // An element whose own interface adds nothing, as HTMLSpanElement does.
  const Span = Object.create(Element, { constructor: { value: native() }, [Symbol.toStringTag]: { value: 'HTMLSpanElement', configurable: true } });
  return { element: Object.create(Element), span: Object.create(Span), blob: Object.create(make('Blob', 'size')),
    exception: Object.setPrototypeOf(new Error('m'), Exception),
    holder: Object.assign(Object.create(Element), { f() {} }) }; })()`;

// Page objects that answer for items or names by themselves, as the standards shape their interfaces, and two that do not.
const EXOTIC = `(() => { const native = () => function () {}.bind();
  const get = (enumerable = true) => ({ get: native(), enumerable, configurable: true });
  const make = (tag, parent, items) => Object.create(parent, { constructor: { value: native() }, member: get(),
    [Symbol.toStringTag]: { value: tag, configurable: true },
    ...(items && { length: get(), [Symbol.iterator]: { value: Array.prototype.values, writable: true, configurable: true } }) });
  const top = Object.prototype;
  const NodeList = make('NodeList', top, true), Collection = make('HTMLCollection', top, true), Element = make('HTMLElement', make('Node', top));
  const made = { NodeList, HTMLCollection: Collection, RadioNodeList: make('RadioNodeList', NodeList),
    HTMLFormControlsCollection: make('HTMLFormControlsCollection', Collection), HTMLOptionsCollection: make('HTMLOptionsCollection', Collection),
    HTMLFormElement: make('HTMLFormElement', Element, true), HTMLSelectElement: make('HTMLSelectElement', Element, true),
    AListThatNoStandardHas: make('AListThatNoStandardHas', top, true) };
  for (const tag of ['FileList', 'NamedNodeMap', 'CSSStyleDeclaration', 'DOMTokenList', 'DataTransferItemList', 'StyleSheetList', 'DOMRectList'])
    made[tag] = make(tag, top, true);
  // These have names only, or guard every access.
  for (const tag of ['Storage', 'DOMStringMap', 'Window', 'Location']) made[tag] = make(tag, top);
  for (const tag of ['HTMLObjectElement', 'HTMLEmbedElement']) made[tag] = make(tag, Element);
  // Not of that kind: a set has an iterator and a size, a text a length.
  const plain = { set: make('CustomStateSet', top), text: make('CharacterData', make('Node', top)) };
  Object.defineProperties(plain.set, { size: get(), [Symbol.iterator]: { value: Set.prototype.values, writable: true, configurable: true } });
  Object.defineProperty(plain.text, 'length', get());
  return { made, plain }; })()`;

// Measured at 28.3.3 and 44.12.2 (run 51949593053): refused at both are NodeList, HTMLCollection, HTMLFormControlsCollection,
// NamedNodeMap, FileList, empty or not, Storage and DOMStringMap. The others are by the same rule of V8's: see clone.js.
function test_a_page_object_with_items_or_names_of_its_own_is_refused() {
  for (const a of [realm(), realm()]) {
    const { made, plain } = a.make(EXOTIC);
    for (const by of [a, HERE]) {                 // HERE: as from a frame, whose Array is not the codec's
      for (const release of ['30.5.1', '31.0.0', '44.12.2']) {
        const { encode } = by.clone.forRelease(release);
        for (const [tag, prototype] of Object.entries(made)) {
          const it = Object.create(prototype);
          refused({ encode }, it, `an empty ${tag} at ${release}`);
          refused({ encode }, { list: [it] }, `a ${tag} inside an object at ${release}`);
          refused({ encode }, Object.assign(Object.create(prototype), { 0: 1, token: 'private' }), `a ${tag} with something in it at ${release}`);
        }
      }
      const { encode, decode } = by.clone.forRelease('44.12.2');
      for (const [name, prototype] of Object.entries(plain)) assert.strictEqual(see(decode(encode(Object.create(prototype)))), '{}', name);
      // A tag is not enough: a program may call its own objects what it likes.
      const own = a.make("Object.assign(Object.create({ [Symbol.toStringTag]: 'NodeList', length: 1, [Symbol.iterator]: null }), { a: 1 })");
      assert.strictEqual(see(decode(encode(own))), '{a=1}');
    }
  }
}

// Electron 28.3.3 refuses these and 44.12.2 sends an empty object (the records' "page-objects"). That it changed at 31.0.0
// is by the source, and unmeasured: see clone.js.
function test_what_a_page_holds_crosses_as_the_release_has_it() {
  const a = realm();
  const web = a.make(WEB);
  const strict = [undefined, null, '', 'x', '31', '31.0', '031.0.0', '31.0.0.0', 'v31.0.0', '31.0.0+1', ' 31.0.0', '31.0.0\n', '44.12.2 ', '9'.repeat(80) + '.0.0',
    44, 31, {}, ['44.12.2'], { toString: () => '44.12.2' }, Symbol('44.12.2'), '4.0.0', '28.3.3', '28.0.0-webkit', '30.0.0', '30.5.1', '30.10.44',
    // A prerelease of 31.0.0 may be older than the change or newer. Refusing is the safe side: it says so, and {} doesn't.
    '31.0.0-alpha.1', '31.0.0-beta.10', '31.0.0-nightly.20240430'];
  const lenient = ['31.0.0', '31.0.1', '31.7.7', '31.1.0-beta.1', '32.0.0-alpha.1', '40.0.0', '44.12.2', '100.0.0'];
  for (const release of strict) {
    const { encode } = a.clone.forRelease(release);
    for (const [name, value] of Object.entries(web)) refused({ encode }, [value], `${name} at ${String(release)}`);
  }
  for (const release of lenient) {
    const { encode, decode } = a.clone.forRelease(release);
    const { element, span, blob, exception } = web;
    assert.strictEqual(see(decode(encode([element, { span }, blob, exception, element]))), 'Array(5)[0={},1={span={}},2={},3={},4=#1]', release);
    // V8 writes the properties that a program gave such an object. 0 is one of them here, for an element has no items.
    assert.strictEqual(see(decode(encode(Object.assign(Object.create(element), { mark: [1], 0: 2 })))), '{0=2,mark=Array(1)[0=1]}', release);
    refused({ encode }, web.holder, `an element with a function of its own at ${release}`);
  }
  // Where WebKit says that an exception was thrown stays behind, since it can be a file's path; also for an interface that
  // inherits from DOMException.
  const { encode: at44 } = a.clone.forRelease('44.12.2');
  const kept = a.make(`(() => { const web = ${WEB}; const native = () => function () {}.bind();
    const make = (tag, parent) => Object.create(parent, { constructor: { value: native() },
      [Symbol.toStringTag]: { value: tag, configurable: true }, member: { get: native(), enumerable: true } });
    const thrown = { line: 1, column: 2, sourceURL: 'file:///private/x.html', mark: 3 };
    const Exception = make('DOMException', Error.prototype);
    return { exception: Object.assign(Object.create(Exception), thrown),
      quota: Object.assign(Object.create(make('QuotaExceededError', Exception)), thrown),
      element: Object.assign(web.element, { line: 1 }),
      // An Event has it of its own, through a getter: false for one that a script made, true for a person's click.
      events: [true, false].map((is) => Object.defineProperty(Object.create(make('PointerEvent', make('Event', Object.prototype))),
        'isTrusted', { get: () => is, enumerable: true })) }; })()`);
  assert.strictEqual(see(HERE.clone.decode(at44(kept))), '{exception={mark=3},quota={mark=3},element={line=1},events=Array(2)[0={isTrusted=true},1={isTrusted=false}]}');
  // The same names of a plain object are its own affair.
  assert.strictEqual(see(HERE.clone.decode(at44({ line: 1, sourceURL: 'x', 0: 2 }))), '{0=2,line=1,sourceURL="x"}');
  // A prototype that lists a member and then denies it.
  const liar = a.make(`(() => { let asked = 0; const target = { x: 1, [Symbol.toStringTag]: 0 };
    Object.defineProperty(target, Symbol.toStringTag, { value: 'Blob', writable: false, enumerable: false, configurable: true });
    delete target.constructor;
    return Object.create(new Proxy(target, { getOwnPropertyDescriptor: (t, k) => (k === 'x' && asked++ ? undefined : Reflect.getOwnPropertyDescriptor(t, k)) })); })()`);
  refused({ encode: at44 }, liar, 'an object whose prototype lies');

  // The language's own still throw, as they do in Electron at both releases. DOM has no member that says it is a page's.
  const { encode } = a.clone.forRelease('44.12.2');
  for (const [name, source] of Object.entries({ ...CANNOT, 'WebAssembly.Memory': 'new WebAssembly.Memory({ initial: 0 })',
    'a proxy of a Map': 'new Proxy(new Map(), {})', 'a proxy of an Error': 'new Proxy(new Error("m"), {})' })) refused({ encode }, a.make(source), `${name} at 44.12.2`);
  // Also with a method that a page has added to it.
  a.run('Promise.prototype.done = function () {}; WeakMap.prototype.size = 0');
  refused({ encode }, a.make('Promise.resolve(1)'), 'a Promise with an added method');
  refused({ encode }, a.make('new WeakMap()'), 'a WeakMap with an added property');

  // Everything else is the same text, and either reads the other's.
  for (const [name, source] of Object.entries(VALUES)) {
    if (/getter/.test(name)) continue;    // these change as they are read
    const value = a.make(source);
    assert.strictEqual(encode(value), a.clone.encode(value), name);
  }
  // Nobody makes the strict one lenient by an argument, as in list.map(clone.encode).
  assert.throws(() => a.clone.encode(web.blob, true));
  for (const release of ['30.5.1', '44.12.2', undefined]) {
    const made = a.clone.forRelease(release);
    assert.ok(Object.isFrozen(made) && Object.keys(made).join() === 'encode,decode');
  }
  // The app's own DOMException is Node's, and arrives as an Error, as at 44.12.2.
  const text = HERE.clone.forRelease('44.12.2').encode(new DOMException('m', 'AbortError'));
  assert.strictEqual(a.run('Object.prototype.toString').call(a.clone.decode(text)), '[object Error]');
}

function test_a_getters_own_error_is_passed_on() {
  const a = realm();
  for (const source of ['({ get a() { throw mine; } })', '[{ b: { get a() { throw mine; } } }]',
    'Object.defineProperty(new Error("m"), "name", { get() { throw mine; } })',
    'Object.defineProperty(new Error("m"), "stack", { get() { throw mine; } })',
    'new Proxy({}, { ownKeys() { throw mine; } })']) {
    a.run('var mine = new RangeError("mine")');
    let got;
    try { a.clone.encode(a.make(source)); } catch (err) { got = err; }
    assert.strictEqual(got, a.run('mine'), source);
  }
}

// A getter can change what is still to be read. The text must stay one that decode takes.
function test_a_value_that_changes_under_the_encoder() {
  const cases = {
    'a buffer that grows between two views': `(() => { const b = new ArrayBuffer(4, { maxByteLength: 64 });
      return [b, { get x() { b.resize(64); return 1; } }, [new Uint8Array(b)]]; })()`,
    'a buffer that shrinks': `(() => { const b = new ArrayBuffer(64, { maxByteLength: 64 });
      return [new Uint8Array(b), { get x() { b.resize(1); return 1; } }, [new Uint8Array(b, 8, 8)]]; })()`,
    'a buffer that goes away': `(() => { const b = new ArrayBuffer(64);
      return [b, { get x() { b.transfer(); return 1; } }, [new Uint8Array(b)]]; })()`,
    'an array that shrinks': '(() => { const a = [{ get x() { a.length = 1; return 1; } }, 2, 3]; return [a[0], a]; })()',
    'an array that grows': '(() => { const a = [1, 2]; Object.defineProperty(a, 0, { get() { a.push(1); return 1; } }); return a; })()',
    'encode inside encode': '({ get a() { return clone.encode({ b: [1] }); }, c: 2 })',
  };
  const a = realm();
  for (const [name, source] of Object.entries(cases)) {
    let text;
    try { text = a.clone.encode(a.make(source)); } catch (err) {
      assert.ok(isCloneError(err, a.clone), `${name}: ${err.stack}`);
      continue;
    }
    HERE.clone.decode(text);
  }
}

// The wire form of the plan, so that a change to it is seen.
function test_the_wire_form() {
  const a = realm();
  const wire = (source) => a.clone.encode(a.make(source));
  const nodes = (root, list) => `{"v":1,"root":${root},"nodes":[${list}]}`;
  assert.strictEqual(wire('1'), nodes('1', ''));
  assert.strictEqual(wire('[undefined, NaN, -0, 5n]'),
    nodes('{"r":0}', '["array",4,0,{"u":0},1,{"n":"NaN"},2,{"n":"-0"},3,{"b":"5"}]'));
  assert.strictEqual(wire('({ a: new Uint8Array([1, 2]), b: [, 1] })'),
    nodes('{"r":0}', '["object","a",{"r":1},"b",{"r":2}],["view","Uint8Array",{"r":3},0,2],["array",2,1,1],["buffer","AQI="]'));
  assert.strictEqual(wire('[new Date(5), new Map([[1, 2]]), new Set([3]), /a/g, Object("s")]'), nodes('{"r":0}',
    '["array",5,0,{"r":1},1,{"r":2},2,{"r":3},3,{"r":4},4,{"r":5}],["date",5],["map",1,2],["set",3],["regexp","a","g"],["boxed","s"]'));
  assert.strictEqual(wire('Object.assign(new TypeError("m"), { stack: "s", cause: 1 })'), nodes('{"r":0}', '["error","TypeError","m","s",1]'));
}

const N = (...list) => `{"v":1,"root":{"r":0},"nodes":[${list.join()}]}`;
const V = (root) => `{"v":1,"root":${root},"nodes":[]}`;
const MALFORMED = {
  'nothing': '', 'not JSON': 'x', 'null': 'null', 'an array': '[]', 'no version': '{"root":1,"nodes":[]}',
  'version 2': '{"v":2,"root":1,"nodes":[]}', 'version "1"': '{"v":"1","root":1,"nodes":[]}',
  'a trailing byte': `${V('1')} `, 'a trailing zero byte': `${V('1')}\0`, 'a leading space': ` ${V('1')}`,
  'a space inside': '{"v":1, "root":1,"nodes":[]}', 'two texts': V('1') + V('1'), 'fields out of order': '{"v":1,"nodes":[],"root":1}',
  'an extra field': '{"v":1,"root":1,"nodes":[],"x":1}', '__proto__ as a field': '{"v":1,"root":1,"nodes":[],"__proto__":{"a":1}}',
  'an unknown kind': N('["function","a"]'), 'a kind named __proto__': N('["__proto__"]'), 'a kind named constructor': N('["constructor"]'),
  'a kind that is no string': N('[1]'), 'an empty node': N('[]'), 'a node that is an object': N('{}'),
  'a missing node': N('["array",1,0,{"r":1}]'), 'no node at all': N(), 'a node nobody refers to': N('["object"]', '["object"]'),
  'a node beside a plain root': '{"v":1,"root":1,"nodes":[["object"]]}', 'a reference that skips one': N('["array",1,0,{"r":2}]', '["object"]', '["object"]'),
  'a root that is not node 0': '{"v":1,"root":{"r":1},"nodes":[["object"],["object"]]}',
  'a negative reference': N('["array",1,0,{"r":-1}]'), 'a fractional reference': N('["array",1,0,{"r":0.5}]'),
  'a reference by name': N('["array",1,0,{"r":"length"}]'), 'a reference to __proto__': N('["array",1,0,{"r":"__proto__"}]'),
  'an unknown value': V('{"x":0}'), 'an empty value': V('{}'), 'a value with two fields': V('{"u":0,"r":0}'), 'undefined 1': V('{"u":1}'),
  'a plain array as a value': V('[1]'), 'an unknown number name': V('{"n":"nan"}'), 'a number under n': V('{"n":1}'),
  'a number spelled otherwise': V('1.0'), 'a big number spelled out': V('1000000000000000000000'), 'a number too big': V('1e999'),
  'minus zero as a number': V('-0'), 'a leading zero': V('01'), 'a plus': V('+1'), 'hexadecimal': V('0x1'), 'NaN bare': V('NaN'), 'no value': V(''),
  'an unended string': '{"v":1,"root":"a', 'a string ending in a backslash': '{"v":1,"root":"a\\"', 'a bad escape': V('"\\x41"'),
  'an escape encode never makes': V('"\\u0041"'), 'an escaped slash': V('"\\/"'), 'a bare control character': V('"\n"'), 'a bare lone surrogate': V('"\ud800"'),
  'an empty BigInt': V('{"b":""}'), 'a BigInt of minus': V('{"b":"-"}'), 'BigInt minus zero': V('{"b":"-0"}'), 'BigInt 01': V('{"b":"01"}'),
  'BigInt with a space': V('{"b":" 1"}'), 'BigInt in hexadecimal': V('{"b":"0x10"}'), 'BigInt as a number': V('{"b":1}'), 'BigInt 1.5': V('{"b":"1.5"}'),
  'a BigInt too long': V(`{"b":"${'9'.repeat(10001)}"}`),
  'an object with a key and no value': N('["object","a"]'), 'an object with a numeric key': N('["object",1,1]'),
  'an object with a key twice': N('["object","a",1,"a",2]'), 'an object with __proto__ twice': N('["object","__proto__",1,"__proto__",2]'),
  'an array with no length': N('["array"]'), 'an array too long': N('["array",4294967296]'), 'an array of negative length': N('["array",-1]'),
  'an array of fractional length': N('["array",1.5]'), 'an index past the end': N('["array",1,1,0]'), 'a fractional index': N('["array",2,0.5,0]'),
  'an index twice': N('["array",1,0,1,0,2]'), 'an index as a string': N('["array",2,"0",1]'), 'a length by name': N('["array",1,"length",5]'),
  'an array name twice': N('["array",0,"a",1,"a",2]'), 'an index as a reference': N('["array",1,{"r":0},1]'),
  'a date out of range': N('["date",8640000000000001]'), 'a fractional date': N('["date",0.5]'), 'a date of minus zero': N('["date",{"n":"-0"}]'),
  'an infinite date': N('["date",{"n":"Infinity"}]'), 'a date as text': N('["date","2026"]'), 'a date of a reference': N('["date",{"r":0}]'), 'two dates': N('["date",1,2]'),
  'a map with half a pair': N('["map",1]'), 'a map with a key twice': N('["map",1,1,1,2]'), 'a map with NaN twice': N('["map",{"n":"NaN"},1,{"n":"NaN"},2]'),
  'a map with a key of minus zero': N('["map",{"n":"-0"},1]'), 'a set with an item twice': N('["set","a","a"]'), 'a set of minus zero': N('["set",{"n":"-0"}]'),
  'a bad pattern': N('["regexp","(",""]'), 'an unknown flag': N('["regexp","a","q"]'), 'a flag twice': N('["regexp","a","gg"]'),
  'flags out of order': N('["regexp","a","ig"]'), 'u and v': N('["regexp","a","uv"]'), 'an empty pattern': N('["regexp","",""]'), 'a bare slash': N('["regexp","/",""]'),
  'a pattern without flags': N('["regexp","a"]'), 'a pattern as a number': N('["regexp",1,""]'),
  'base64 cut short': N('["buffer","AQ"]'), 'base64 with spare bits': N('["buffer","AR=="]'), 'base64 with spare bits, 2': N('["buffer","AQJ="]'),
  'base64 with a bad letter': N('["buffer","A-=="]'), 'base64 with a wide letter': N('["buffer","A\u0141=="]'), 'base64 of padding': N('["buffer","===="]'),
  'base64 padded early': N('["buffer","AQ==AQ=="]'), 'base64 padded thrice': N('["buffer","A==="]'), 'base64 with an escape': N('["buffer","A\\u0041=="]'),
  'base64 unended': '{"v":1,"root":{"r":0},"nodes":[["buffer","AAAA', 'a buffer as a number': N('["buffer",4]'), 'a buffer with more': N('["buffer","",1]'),
  'a view past its buffer': N('["view","Uint8Array",{"r":1},0,3]', '["buffer","AQI="]'), 'a view starting past it': N('["view","Uint8Array",{"r":1},3,0]', '["buffer","AQI="]'),
  'a view whose end wraps': N('["view","Uint8Array",{"r":1},1,9007199254740991]', '["buffer","AQI="]'), 'a DataView past it': N('["view","DataView",{"r":1},1,2]', '["buffer","AQI="]'),
  'a misaligned view': N('["view","Uint16Array",{"r":1},1,0]', '["buffer","AQI="]'), 'items past the end': N('["view","Uint16Array",{"r":1},0,2]', '["buffer","AQI="]'),
  'a view of a negative offset': N('["view","Uint8Array",{"r":1},-1,1]', '["buffer","AQI="]'), 'a view of a fractional length': N('["view","Uint8Array",{"r":1},0,0.5]', '["buffer","AQI="]'),
  'a view of unknown type': N('["view","Array",{"r":1},0,1]', '["buffer","AQI="]'), 'a view named constructor': N('["view","constructor",{"r":1},0,1]', '["buffer","AQI="]'),
  'a view of an object': N('["view","Uint8Array",{"r":1},0,0]', '["object"]'), 'a view of itself': N('["view","Uint8Array",{"r":0},0,0]'), 'a view of a number': N('["view","Uint8Array",8,0,8]'),
  'an error of unknown name': N('["error","AggregateError","m","s"]'), 'an error named __proto__': N('["error","__proto__","m","s"]'), 'an error named constructor': N('["error","constructor","m","s"]'),
  'an error with a numeric message': N('["error","Error",1,"s"]'), 'an error with a numeric stack': N('["error","Error","m",1]'), 'an error without a stack': N('["error","Error","m"]'),
  'an error with more': N('["error","Error","m","s",1,2]'), 'boxed nothing': N('["boxed"]'), 'boxed null': N('["boxed",null]'), 'boxed undefined': N('["boxed",{"u":0}]'),
  'boxed object': N('["boxed",{"r":0}]'), 'boxed twice': N('["boxed",1,2]'), 'a node cut off': '{"v":1,"root":{"r":0},"nodes":[["object"',
};

function isRefusal(err) {
  return err.name === 'Error' && /^Unable to deserialize cloned data: [A-Za-z0-9 ]+\.$/.test(err.message) && Object.keys(err).length === 0;
}
function decodeOrRefuse(clone, text, name) {
  let value;
  try { value = clone.decode(text); } catch (err) {
    assert.ok(isRefusal(err), `${name}: ${err && err.stack}`);
    return undefined;
  }
  return { value };
}

function test_malformed_text_is_refused_cleanly() {
  const a = realm();
  for (const [name, text] of Object.entries(MALFORMED)) {
    assert.strictEqual(decodeOrRefuse(a.clone, text, name), undefined, `${name} was taken`);
  }
  // These the language would refuse too, or something later would. The codec is to know why.
  for (const [name, why] of [['a view past its buffer', 'outside its buffer'], ['a misaligned view', 'outside its buffer'],
    ['a view of an object', 'of no buffer'], ['a view of unknown type', 'of no known type'], ['an unknown kind', 'of no known kind']]) {
    assert.throws(() => a.clone.decode(MALFORMED[name]), (err) => err.message.includes(why), name);
  }
  let asked = 0;
  const sly = { toString() { asked++; return V('1'); }, valueOf() { asked++; return V('1'); } };
  for (const odd of [undefined, null, 1, {}, sly, Object(V('1')), [V('1')], Symbol('x')]) {
    assert.strictEqual(decodeOrRefuse(a.clone, odd, typeof odd), undefined, `${typeof odd} was taken`);
  }
  assert.strictEqual(asked, 0);
}

const RICH = `(() => { const o = { "__proto__x": 1, s: "a\\n\\u2028\\"\\\\", n: [1.5, -0, NaN, 12n, undefined, null, true, , 1e21], d: new Date(5),
  r: /a\\/b/gi, m: new Map([["k", { deep: [new Set([1, "2"])] }]]), u: new Uint16Array([1, 2, 3]), v: new DataView(new ArrayBuffer(5), 1, 3),
  e: Object.assign(new RangeError("m"), { stack: "RangeError: m", cause: 3 }), b: Object("boxed") }; o.self = o; return o; })()`;

function test_cut_and_changed_text() {
  const a = realm();
  const text = a.clone.encode(a.make(RICH));
  for (let i = 0; i < text.length; i++) {
    assert.strictEqual(decodeOrRefuse(a.clone, text.slice(0, i), `cut at ${i}`), undefined, `cut at ${i} was taken`);
  }
  // xorshift32 from a fixed seed: the same changes on every run.
  let seed = 20261225;
  const random = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; };
  const letters = '{}[]",:0123456789-+.eurnvb\\= ANa_\u0000\ud800\uffff';
  let taken = 0;
  for (let i = 0; i < 20000; i++) {
    let changed = text;
    for (let k = random(3); k >= 0; k--) {
      const at = random(changed.length);
      const from = random(changed.length);
      const what = [letters[random(letters.length)], '', changed.slice(from, from + random(30))][random(3)];
      changed = changed.slice(0, at) + what + changed.slice(at + random(3));
    }
    const got = decodeOrRefuse(a.clone, changed, JSON.stringify(changed));
    if (!got) continue;
    taken++;
    // Taken, so encode could have made it: a second trip changes nothing.
    assert.strictEqual(see(HERE.clone.decode(HERE.clone.encode(got.value))), see(got.value), JSON.stringify(changed));
  }
  assert.ok(taken > 50, `only ${taken} changed texts were taken, so the second trip showed little`);
}

function test_keys_do_not_reach_a_prototype() {
  const a = realm();
  const before = a.run('Object.getOwnPropertyNames(Object.prototype).join() + Object.getOwnPropertyNames(Array.prototype).join()');
  for (const key of ['__proto__', 'constructor', 'prototype', 'toString', '__defineGetter__']) {
    for (const kind of ['["object"', '["array",0']) {
      const value = a.clone.decode(N(`${kind},"${key}",{"r":1}]`, '["object","polluted",1]'));
      const own = Object.getOwnPropertyDescriptor(value, key);
      assert.ok(own && own.writable && own.enumerable && own.configurable, `${kind} ${key}`);
      assert.strictEqual(own.value.polluted, 1);
      assert.strictEqual(Object.getPrototypeOf(value), a.run(kind.includes('array') ? 'Array.prototype' : 'Object.prototype'));
    }
  }
  assert.strictEqual(a.run('({}).polluted'), undefined);
  assert.strictEqual(a.run('Object.getOwnPropertyNames(Object.prototype).join() + Object.getOwnPropertyNames(Array.prototype).join()'), before);
}

function test_bounds() {
  const DEEP = 2000, NODES = 2 ** 20, LENGTH = 2 ** 28;
  // Depth. Node's own limit is its stack's: about 2,490 objects.
  const chain = (n) => { let o = {}; for (let i = 1; i < n; i++) o = { o }; return o; };
  const chainText = (n) => N(...Array.from({ length: n }, (_, i) => (i === n - 1 ? '["object"]' : `["object","o",{"r":${i + 1}}]`)));
  assert.strictEqual(HERE.clone.encode(chain(DEEP)), chainText(DEEP));
  HERE.clone.decode(chainText(DEEP));
  refused(HERE.clone, chain(DEEP + 1), 'one level too deep');
  assert.strictEqual(decodeOrRefuse(HERE.clone, chainText(DEEP + 1), 'one level too deep'), undefined);
  assert.strictEqual(decodeOrRefuse(HERE.clone, `{"v":1,"root":${'['.repeat(1e6)}`, 'a million brackets'), undefined);

  // Objects.
  const many = Array.from({ length: NODES - 1 }, () => ({}));
  HERE.clone.decode(HERE.clone.encode(many));
  many.push({});
  refused(HERE.clone, many, 'too many objects');
  const refs = Array.from({ length: NODES }, (_, i) => `${i},{"r":${i + 1}}`).join();
  assert.strictEqual(decodeOrRefuse(HERE.clone, `${N(`["array",${NODES},${refs}]`).slice(0, -2)}${',["object"]'.repeat(NODES)}]}`, 'too many'), undefined);

  // Length. Refused before it is read, or written.
  assert.throws(() => HERE.clone.decode('x'.repeat(LENGTH + 1)), (err) => isRefusal(err) && err.message.includes('it is too long'));
  refused(HERE.clone, 'x'.repeat(LENGTH), 'a string too long');
  refused(HERE.clone, Array(200).fill('x'.repeat(LENGTH / 128)), 'strings too long together');
  refused(HERE.clone, new ArrayBuffer(LENGTH), 'a buffer too long');
  // Either would do alone. The second is refused before its 200 MB are turned into text.
  const start = Date.now();
  refused(HERE.clone, [new ArrayBuffer(3), new ArrayBuffer(LENGTH / 4 * 3 - 3)], 'buffers too long together');
  assert.ok(Date.now() - start < 1000, `refused after ${Date.now() - start} ms`);
  refused(HERE.clone, 10n ** 10000n, 'a BigInt too long');
  assert.strictEqual(HERE.clone.decode(HERE.clone.encode(-(10n ** 9999n))), -(10n ** 9999n));
}

// A few letters must not buy much memory. An array's length is the way to try: V8 gives a new array of 33,000,000 its
// 264 MB at once. And reading takes time in proportion to the text.
function test_little_text_costs_little() {
  const lengths = ['4294967295', '33554432', '33000000', '1000000', '100000', '2000'];
  const count = 5000;
  const list = [];
  for (let i = 0; i < count; i++) list.push(`["array",${lengths[i % lengths.length]}]`);
  const text = N(`["array",${count},${list.map((_, i) => `${i},{"r":${i + 1}}`).join()}]`, ...list);
  const before = process.memoryUsage();
  const start = process.hrtime.bigint();
  const value = HERE.clone.decode(text);
  const ms = Number(process.hrtime.bigint() - start) / 1e6;
  const mb = (process.memoryUsage().heapUsed - before.heapUsed) / 1e6;
  value.forEach((a, i) => assert.strictEqual(a.length, Number(lengths[i % lengths.length])));
  assert.ok(mb < 100, `${text.length} characters took ${mb.toFixed()} MB`);
  assert.ok(ms < 5000, `${text.length} characters took ${ms.toFixed()} ms`);
  for (const slow of [`{"v":1,"root":"${'\\\\'.repeat(5e5)}`, `{"v":1,"root":"${'\\"'.repeat(5e5)}`, `{"v":1,"root":${'9'.repeat(1e6)}`,
    `{"v":1,"root":{"b":"${'9'.repeat(1e6)}"},"nodes":[]}`]) {
    const from = process.hrtime.bigint();
    assert.strictEqual(decodeOrRefuse(HERE.clone, slow, 'a slow one'), undefined);
    const took = Number(process.hrtime.bigint() - from) / 1e6;
    assert.ok(took < 1000, `${slow.slice(0, 30)}… took ${took.toFixed()} ms`);
  }
}

// After the codec has loaded, everything a page can reach is replaced: each method and accessor of each built-in throws,
// and Object.prototype and Array.prototype have setters where a careless codec would write.
const TAMPER = `(() => {
  const defineProperty = Object.defineProperty, ownKeys = Reflect.ownKeys, get = Object.getOwnPropertyDescriptor;
  const parent = Object.getPrototypeOf, F = Function.prototype;
  const global = globalThis;
  const things = ownKeys(global).map((k) => [k, get(global, k).value]).filter(([k, v]) => k !== 'value' && k !== 'other' && v && /function|object/.test(typeof v) && v !== global);
  const Tampered = class { constructor(m) { this.tampered = m; } };
  const bad = function () { throw new Tampered('used'); };
  const targets = [F, parent(Uint8Array), parent(Uint8Array).prototype];
  for (const [, v] of things) { targets.push(v); if (typeof v === 'function' && v.prototype) targets.push(v.prototype); }
  const seen = new Set(targets), all = [];
  seen.forEach((t) => all[all.length] = t);
  for (let i = 0; i < all.length; i++) {
    const t = all[i], keys = ownKeys(t);
    for (let j = 0; j < keys.length; j++) {
      const k = keys[j], d = get(t, k);
      if (!d.configurable || k === 'constructor') continue;
      if (typeof k === 'symbol' && k === Symbol.toStringTag) { delete t[k]; continue; }
      if (d.get || d.set) defineProperty(t, k, { get: bad, set: bad, configurable: true });
      else if (typeof d.value === 'function') defineProperty(t, k, { value: bad, configurable: true, writable: true });
    }
  }
  // No for-of from here on: the arrays' own iterator throws by now.
  for (let i = 0; i < things.length; i++) {
    const k = things[i][0];
    if (typeof things[i][1] === 'function') defineProperty(global, k, { value: bad, configurable: true, writable: true });
  }
  const O = parent(parent(bad)), A = parent([]);
  // Null-prototype descriptors, or the first of these setters would spoil the next one's.
  const trap = { __proto__: null, get: bad, set: bad, configurable: true };
  const names = ['toJSON', 'get', 'set', 'value', 'writable', 'r', 'cause', 'length', 'index', '0', '1', '2'];
  for (let i = 0; i < names.length; i++) {
    defineProperty(O, names[i], trap);
    if (names[i] !== 'length') defineProperty(A, names[i], trap);
  }
})()`;

function test_built_ins_replaced_after_loading() {
  const values = { ...VALUES, RICH };
  // The one's own getter calls Map's set, and the others are what is replaced.
  for (const name of ['a map its own getter changes', 'built-in namespaces']) delete values[name];
  const wrong = [];
  const clean = realm();
  for (const [name, source] of Object.entries(values)) {
    const a = realm();
    a.run(`var value = (${source})`);
    a.run(`var other = (${source})`);
    const value = a.run('value');
    const text = clean.clone.encode(a.run('other'));
    a.run(TAMPER);
    try {
      const got = a.clone.encode(value);
      if (!/Error/.test(source) && got !== text) wrong.push(`${name}: encoded as ${got}, not ${text}`);
      const back = a.clone.decode(text);
      // Its encode has just been held to the untouched realm's, so it can say what arrived.
      if (a.clone.encode(back) !== text) wrong.push(`${name}: decoded to something else`);
    } catch (err) { wrong.push(`${name}: ${err.tampered ? 'used a replaced built-in' : err.stack}`); }
  }
  // A refusal is still a refusal.
  const a = realm('var bad = { a: [() => 1] };');
  const bad = a.run('bad');
  a.run(TAMPER);
  for (const [act, says] of [[() => a.clone.encode(bad), 'An object could not be cloned.'],
    [() => a.clone.decode('x'), 'Unable to deserialize cloned data: unexpected text.']]) {
    let err;
    try { act(); } catch (e) { err = e; }
    const message = err && Object.getOwnPropertyDescriptor(err, 'message');
    if (!message || message.value !== says) wrong.push(`a refusal became ${err && (err.tampered || err)}`);
  }
  if (a.clone.forRelease('31.0.0').encode === a.clone.forRelease('30.5.1').encode) wrong.push('a release was misread');
  // Nor can anyone replace the codec's own two functions.
  if (!Object.isFrozen(a.clone)) wrong.push('the codec is not frozen');
  assert.deepStrictEqual(wrong, []);
}

function test_eight_mebibytes() {
  const page = realm();
  const bytes = new Uint8Array(8 * 1024 * 1024);
  for (let i = 0; i < bytes.length; i++) bytes[i] = (i * 2654435761) >>> 24;
  for (const [way, from, to] of [['main to page', HERE, page], ['page to main', page, HERE]]) {
    const times = [process.hrtime.bigint()];
    const text = from.clone.encode({ bytes });
    times.push(process.hrtime.bigint());
    const got = to.clone.decode(text).bytes;
    times.push(process.hrtime.bigint());
    assert.strictEqual(Buffer.compare(Buffer.from(got.buffer), Buffer.from(bytes.buffer)), 0);
    const [encode, decode] = [times[1] - times[0], times[2] - times[1]].map((t) => (Number(t) / 1e6).toFixed());
    console.log(`   8 MiB, ${way}: encode ${encode} ms, decode ${decode} ms, ${text.length} characters`);
  }
}

// Paseo's app takes an attachment's bytes only as a Uint8Array (its writeAttachmentBytes refuses what JSON leaves).
function test_typed_arrays_in_a_message() {
  const page = realm();
  const args = page.make('["attachment-1", { bytes: new Uint8Array([137, 80, 78, 71, 0, 255]), part: new Uint8Array([1, 2, 3, 4]).subarray(1, 3) }]');
  const [id, { bytes, part }] = HERE.clone.decode(page.clone.encode(args));
  assert.strictEqual(id, 'attachment-1');
  assert.ok(bytes instanceof Uint8Array && part instanceof Uint8Array);
  assert.deepStrictEqual([[...bytes], [...part]], [[137, 80, 78, 71, 0, 255], [2, 3]]);
}

let failed = 0;
for (const test of [test_arrives_as_structured_clone_leaves_it, test_arrives_in_the_receivers_realm, test_differences_from_structured_clone,
  test_what_cannot_cross_throws_however_deep,
  test_a_page_object_with_items_or_names_of_its_own_is_refused,
  test_what_a_page_holds_crosses_as_the_release_has_it, test_a_getters_own_error_is_passed_on, test_a_value_that_changes_under_the_encoder,
  test_the_wire_form, test_malformed_text_is_refused_cleanly, test_cut_and_changed_text, test_keys_do_not_reach_a_prototype, test_bounds,
  test_little_text_costs_little, test_built_ins_replaced_after_loading, test_eight_mebibytes, test_typed_arrays_in_a_message]) {
  const start = Date.now();
  try { test(); console.log(`ok ${test.name} (${Date.now() - start} ms)`); }
  catch (err) { failed++; console.log(`FAIL ${test.name}: ${err.stack}`); }
}
process.exit(failed ? 1 : 0);
