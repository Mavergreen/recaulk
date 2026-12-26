'use strict';
// The values that are sent across, and what a program can see of one that arrived. The same text runs in the preload, which
// has no files to require, and in the app: it is the body of a function that is given {document, Buffer}.
const make = {
  buffer: () => Buffer.from('ab'),
  bytesInALargerBuffer: () => new Uint8Array(new ArrayBuffer(64), 8, 4),
  errorSubclass: () => { class Mine extends TypeError {} return Object.assign(new Mine('m', { cause: 'c' }), { name: 'Mine', code: 7 }); },
  typeError: () => Object.assign(new TypeError('m', { cause: { deep: 1 } }), { code: 7 }),
  oldStyleError: () => {
    function Old(m) { this.message = m; }
    Old.prototype = Object.create(Error.prototype);
    return new Old('m');
  },
  domException: () => new DOMException('m', 'AbortError'),
  date: () => new Date(5),
  invalidDate: () => new Date(NaN),
  map: () => new Map([[1, { a: 1 }]]),
  set: () => new Set([1, 'x']),
  regexp: () => /a+/gi,
  match: () => /b(.)/.exec('abc'),
  sparse: () => { const a = [1]; a[3] = 4; return a; },
  minusZero: () => -0,
  notANumber: () => NaN,
  undefinedItself: () => undefined,
  undefinedProperty: () => ({ a: undefined }),
  bigint: () => 12345678901234567890n,
  noPrototype: () => Object.assign(Object.create(null), { a: 1 }),
  mapWithNoPrototype: () => Object.setPrototypeOf(new Map([[1, 2]]), null),
  classInstance: () => { class C { constructor() { this.a = 1; } get b() { return 2; } } return new C(); },
  getter: () => ({ get a() { return 1; } }),
  proxy: () => new Proxy({ a: 1 }, {}),
  proxyOfDate: () => new Proxy(new Date(5), {}),
  inheritsFromDate: () => Object.create(Date.prototype),
  boxed: () => [Object('s'), Object(1), Object(true), Object(3n)],
  sameTwice: () => { const o = { a: 1 }; return [o, o]; },
  cycle: () => { const o = { a: 1 }; o.self = o; return o; },
  twoViewsOfOneBuffer: () => { const b = new ArrayBuffer(4); return [new Uint8Array(b), new Uint8Array(b, 2)]; },
  resizableBuffer: () => new ArrayBuffer(2, { maxByteLength: 8 }),
  protoKey: () => JSON.parse('{"__proto__": 1}'),
  loneSurrogate: () => '\ud800',
  symbolKey: () => ({ [Symbol('k')]: 1, a: 2 }),
  function: () => () => 1,
  functionInside: () => ({ a: { f() {} } }),
  symbol: () => Symbol('s'),
  weakMap: () => new WeakMap(),
  promise: () => Promise.resolve(1),
  sharedBuffer: () => (typeof SharedArrayBuffer === 'undefined' ? 'this world has none' : new SharedArrayBuffer(2)),
};
if (typeof document !== 'undefined') {
  Object.assign(make, {
    element: () => document.body,
    documentAll: () => document.all,
    blob: () => new Blob(['ab']),
    file: () => new File(['ab'], 'n.txt', { lastModified: 5 }),
  });
}

function see(value) {
  const seen = new Map();
  const walk = (v, depth) => {
    if (typeof v === 'string') return JSON.stringify(v);
    if (typeof v === 'bigint') return `${v}n`;
    if (Object.is(v, -0)) return '-0';
    if ((typeof v !== 'object' && typeof v !== 'function') || v === null) return String(v);
    if (seen.has(v)) return `<${seen.get(v)}>`;
    seen.set(v, seen.size);
    if (depth > 4) return '...';
    if (typeof v === 'function') return 'function';
    const proto = Object.getPrototypeOf(v);
    const name = proto === null ? 'no prototype' : (proto.constructor && proto.constructor.name) || 'unnamed';
    const tag = Object.prototype.toString.call(v).slice(8, -1);
    const parts = [];
    if (ArrayBuffer.isView(v)) {
      const buffer = walk(v.buffer, depth + 1);
      return `${name}/${tag}(${[...new Uint8Array(v.buffer, v.byteOffset, v.byteLength)]} at ${v.byteOffset} of ${v.buffer.byteLength} ${buffer})`;
    }
    if (tag === 'ArrayBuffer') return `${name}(${v.byteLength}${v.resizable ? ' resizable' : ''})`;
    if (tag === 'Date') return `Date(${Date.prototype.getTime.call(v)})`;
    if (tag === 'RegExp') return `RegExp(${String(v)})`;
    if (tag === 'Map') Map.prototype.forEach.call(v, (x, k) => parts.push(`${walk(k, depth + 1)}=>${walk(x, depth + 1)}`));
    if (tag === 'Set') Set.prototype.forEach.call(v, (x) => parts.push(walk(x, depth + 1)));
    if (['Number', 'String', 'Boolean', 'BigInt'].includes(tag)) parts.push(`holds ${String(v)}`);
    if (v instanceof Error || tag === 'Error' || tag === 'DOMException') {
      parts.push(`name ${v.name}`, `message ${v.message}`, 'cause' in v ? `cause ${walk(v.cause, depth + 1)}` : 'no cause');
    }
    if (tag === 'Array') parts.push(`length ${v.length}`);
    for (const k of Object.keys(v).slice(0, 20)) parts.push(`${k}: ${walk(v[k], depth + 1)}`);
    return `${name}/${tag}{${parts.join(', ')}}`;
  };
  try {
    return walk(value, 0);
  } catch (e) {
    return `can't be seen: ${e.message}`;
  }
}

const failed = (e) => ({ throws: `${(e && e.constructor && e.constructor.name) || typeof e}: ${(e && e.message) || e}` });

return { make, see, failed };
