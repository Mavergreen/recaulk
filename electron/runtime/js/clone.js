'use strict';
// A value as text and back, as structured clone would carry it. The page and the main process each run this text, and
// each reads what the other wrote; a page can also write its own, so decode trusts nothing.
//
//   {"v":1,"root":V,"nodes":[N,...]}
//
//   V: a string, boolean, null or number; {"r":i}, node i; {"u":0}, undefined; {"n":"NaN"}, or Infinity, -Infinity, -0;
//      {"b":"12"}, a BigInt.
//   N: ["object", key, V, ...]                     ["map", V, V, ...]           ["set", V, ...]
//      ["array", length, index or name, V, ...]    ["date", V]                  ["regexp", source, flags]
//      ["buffer", base64]                          ["boxed", V]                 ["view", type, V, offset, length]
//      ["error", name, V, V, V]: the message, the stack, and the cause if there is one.
//
// The first V to name a node names the lowest unused number, so no node is missing or left over, and a node's depth is
// known when it is read. Neither side calls itself, so a deep value cannot exhaust the stack.
//
// Where it differs from structured clone, because nothing in the language tells these apart, or not cheaply:
//   - a proxy of a plain object or an array crosses as what it answers. One of a Date, an Error or the like is refused,
//     and so is what looks the same: Object.create(Date.prototype), or an error rebuilt from its prototype, as in
//     Object.assign(Object.create(MyError.prototype), fields). Send the fields as a plain object, or a new MyError;
//   - an old-style error, function MyError() {...} with a prototype from Error's, crosses as a plain object, as in
//     structured clone. So does a proxy of a real Error whose class was compiled to such a function, without its message;
//   - a Map, Set, ArrayBuffer or boxed BigInt whose prototype was set to null crosses only if it has no properties of its
//     own. With some, it crosses as those alone;
//   - a Promise, WeakMap or the like whose prototype was set to null crosses as an empty object.
// Releases of Electron differ in two things. clone.forRelease('44.12.2') gives the {encode, decode} for one; clone's own are
// the strict ones, for a release that isn't known. Only encode differs, and each decode reads both.
//   ONLY A PAGE'S SIDE MAY USE forRelease. The app's side always uses clone.encode: there it would take Node's own objects,
//   such as a MessagePort, for a page's, and send them empty.
//   - What a page's own process holds for it, a DOM node, a Blob, a File or a DOMException, is refused up to Electron 30 and
//     arrives as an empty object from 31.0.0. Measured at 28.3.3 and 44.12.2 only. That it changed at 31.0.0 is read in the
//     source, UNVERIFIED in any release between those two. V8 refuses an object with internal fields (value-serializer.cc,
//     IsHostObject), and Chromium's 04bd00feaa86, "Use v8::Object::Wrap()/Unwrap() instead of internal fields for DOM
//     wrappers", first in 126.0.6438.0, took them from its wrappers. Electron 30.5.1 has Chromium 124, and 31.0.0 has
//     126.0.6478.36.
//     Not quite empty: its own properties cross, such as what a program gave it, or an Event's `isTrusted` as it is. Here
//     a DOMException leaves out where WebKit says it was thrown.
//   - One that answers for items or names by itself is refused at every release. V8 gives an object whose template has an
//     indexed or named handler, or an access check, a type of its own (api-natives.cc, JS_SPECIAL_API_OBJECT_TYPE), and
//     WriteJSReceiver refuses that type without asking IsHostObject, at 126 as at 152. Chromium makes such a handler for
//     every interface with an indexed or named getter in its IDL (bind_gen/interface.py).
//     Measured at 28.3.3 and 44.12.2: NodeList, HTMLCollection, a form's `elements`, `attributes`, FileList, localStorage,
//     sessionStorage and `dataset`, some of them empty, with a property added, or inside an object.
//     By the source only, UNVERIFIED in Electron: every other list, CSSStyleDeclaration, DOMTokenList, a window and its
//     location; also a form, a select, an object and an embed element, though other elements cross.
//     Refused here though V8 would take it: an object that a program made to inherit from one of those.
//     Taken here though V8 would refuse it: a list whose prototype its own page changed, or whose iterator it deleted. The
//     page could send the same as a plain object.
//   - The app's own DOMException arrives as an Error without a message, as at 44.12.2. At 28.3.3 it is an empty object: it
//     became a real Error with Node's e679e38b252e, in 22.20.0 and 24.3.0. Not followed: the exception is lost either way.
// A resizable buffer arrives with a fixed length, though every release measured keeps it resizable: clone-test.js says why.
// An empty object with no prototype is slow to encode, since only trying tells it from such a Map.
// clone-test.js has the others, which are on purpose.
//
// Needs no Node and no DOM. Everything it uses of the built-ins is taken when it loads, and nothing it does later asks a
// prototype: a page that replaces JSON.stringify, or puts a setter on Array.prototype, changes nothing.
const clone = (() => {
  // How much either side takes. What encode writes, decode reads, so both hold to the same. They bound one message's
  // counts, not the memory and time it takes in all, and they don't hide Node's pool from a plain view of a small
  // Buffer's memory. Those two are the host's: a much lower limit on a page's messages, and Buffer.poolSize = 0 before
  // any app code.
  const MAX_TEXT = 2 ** 28;       // characters: 192 MiB of bytes. V8's longest string is twice that
  const MAX_NODES = 2 ** 20;
  const MAX_DEPTH = 2000;         // Node 24's structuredClone runs out of stack at about 2,490 objects
  const MAX_DIGITS = 10000;       // reading a BigInt's digits takes more than linear time

  const { apply } = Reflect;
  const { bind, call } = Function.prototype;
  // f's `this` as its first argument.
  const uncurry = (f) => apply(bind, call, [f]);
  const { create, defineProperty, freeze, getOwnPropertyDescriptor, getPrototypeOf, is, keys, setPrototypeOf } = Object;
  const { isArray } = Array;
  const { isView } = ArrayBuffer;
  const { isError } = Error;
  const { parse, stringify } = JSON;
  const [ArrayBuffer_, BigInt_, Date_, Error_, Map_, Object_, RegExp_, Set_, Uint8Array_] =
    [ArrayBuffer, BigInt, Date, Error, Map, Object, RegExp, Set, Uint8Array];
  const TAG = Symbol.toStringTag;
  const ITERATOR = Symbol.iterator;

  const method = (owner, name) => uncurry(owner[name]);
  const getter = (owner, name) => uncurry(getOwnPropertyDescriptor(owner, name).get);
  const hasOwn = method(Object.prototype, 'hasOwnProperty');
  const kindOf = method(Object.prototype, 'toString');
  const sourceOfFunction = method(Function.prototype, 'toString');
  const charCodeAt = method(String.prototype, 'charCodeAt');
  const indexOf = method(String.prototype, 'indexOf');
  const slice = method(String.prototype, 'slice');
  const startsWith = method(String.prototype, 'startsWith');
  const match = method(RegExp.prototype, 'exec');
  const getTime = method(Date.prototype, 'getTime');
  const mapGet = method(Map.prototype, 'get');
  const mapSet = method(Map.prototype, 'set');
  const mapForEach = method(Map.prototype, 'forEach');
  const mapSize = getter(Map.prototype, 'size');
  const setAdd = method(Set.prototype, 'add');
  const setForEach = method(Set.prototype, 'forEach');
  const setSize = getter(Set.prototype, 'size');
  const numberValue = method(Number.prototype, 'valueOf');
  const stringValue = method(String.prototype, 'valueOf');
  const booleanValue = method(Boolean.prototype, 'valueOf');
  const bigintValue = method(BigInt.prototype, 'valueOf');
  const bufferLength = getter(ArrayBuffer.prototype, 'byteLength');
  const TypedArray = getPrototypeOf(Uint8Array);
  const typedName = getter(TypedArray.prototype, TAG);
  const typedBuffer = getter(TypedArray.prototype, 'buffer');
  const typedOffset = getter(TypedArray.prototype, 'byteOffset');
  const typedLength = getter(TypedArray.prototype, 'length');
  const typedValues = method(TypedArray.prototype, 'values');
  const dataBuffer = getter(DataView.prototype, 'buffer');
  const dataOffset = getter(DataView.prototype, 'byteOffset');
  const dataLength = getter(DataView.prototype, 'byteLength');
  const regexpSource = getter(RegExp.prototype, 'source');
  const { prototype: TypedPrototype } = TypedArray;
  const { prototype: MapPrototype } = Map;
  const { prototype: SetPrototype } = Set;
  const { prototype: BufferPrototype } = ArrayBuffer;
  const { prototype: BigIntPrototype } = BigInt;
  const { prototype: DatePrototype } = Date;
  const { prototype: RegExpPrototype } = RegExp;
  const { prototype: ErrorPrototype } = Error;

  // An array or a table that inherits nothing, so that writing to it runs nobody's setter.
  const list = () => setPrototypeOf([], null);
  const table = (names, make) => {
    const made = create(null);
    for (const name of names) if (make(name)) made[name] = make(name);
    return made;
  };
  const VIEWS = table(['Int8Array', 'Uint8Array', 'Uint8ClampedArray', 'Int16Array', 'Uint16Array', 'Int32Array', 'Uint32Array',
    'Float16Array', 'Float32Array', 'Float64Array', 'BigInt64Array', 'BigUint64Array', 'DataView'], (name) => globalThis[name]);
  const VIEW_SIZES = table(keys(VIEWS), (name) => VIEWS[name].BYTES_PER_ELEMENT || 1);
  const ERRORS = table(['Error', 'EvalError', 'RangeError', 'ReferenceError', 'SyntaxError', 'TypeError', 'URIError'],
    (name) => globalThis[name]);
  const FLAGS = list();
  let flagCount = 0;
  for (const [letter, name] of [['d', 'hasIndices'], ['g', 'global'], ['i', 'ignoreCase'], ['m', 'multiline'], ['s', 'dotAll'],
    ['u', 'unicode'], ['v', 'unicodeSets'], ['y', 'sticky']]) {
    if (getOwnPropertyDescriptor(RegExp.prototype, name)) FLAGS[flagCount++] = { letter, on: getter(RegExp.prototype, name) };
  }

  function flagsOf(regexp) {
    let flags = '';
    for (let i = 0; i < flagCount; i++) if (FLAGS[i].on(regexp)) flags += FLAGS[i].letter;
    return flags;
  }

  const PROPERTY = { __proto__: null, value: undefined, writable: true, enumerable: true, configurable: true };
  function define(object, key, value, enumerable) {
    PROPERTY.value = value;
    PROPERTY.enumerable = enumerable;
    defineProperty(object, key, PROPERTY);
    PROPERTY.value = undefined;
  }

  // The number that a property's name is an array index for, or -1.
  function indexOfKey(key) {
    const index = +key >>> 0;
    return `${index}` === key && index !== 4294967295 ? index : -1;
  }

  // --- encode

  // Electron's own error, whose text apps may compare: an Error with no name of its own. What more there is to say is its cause.
  const cannot = (advice) => {
    const error = new Error_('An object could not be cloned.');
    if (advice) define(error, 'cause', advice, false);
    throw error;
  };

  // Whether a getter or method of a kind of object takes this one. It goes by what the object is, not by what it says.
  function takes(read, value) {
    try { read(value); return true; } catch { return false; }
  }

  // Whether these are the members of a Web interface: enumerable, as nothing of the language's own is, and native, as
  // nothing that a page writes is. (WebAssembly's are both, too. And a page can add a native function of the language's to
  // Promise.prototype: then its Promises cross as empty objects.)
  function isWebInterface(prototype, tag) {
    if (typeof tag !== 'string' || startsWith(tag, 'WebAssembly.')) return false;
    const names = keys(prototype);
    const { length: many } = names;
    for (let i = 0; i < many; i++) {
      if (names[i] === 'constructor') continue;     // every kind of object has one
      const member = getOwnPropertyDescriptor(prototype, names[i]);
      if (!member) continue;                        // a proxy that lists it and then denies it
      const by = hasOwn(member, 'value') ? member.value : member.get;
      if (typeof by === 'function' && indexOf(sourceOfFunction(by), '[native code]') >= 0) return true;
    }
    return false;
  }

  // The Web interfaces with a named getter or an access check, and no items. (HTMLCollection and others have both.)
  const NAMED = table(['Storage', 'DOMStringMap', 'HTMLObjectElement', 'HTMLEmbedElement', 'Window', 'Location'], () => true);

  // Whether a Web interface's objects answer for items or names by themselves. Those with items show it: the standards
  // give each both a `length` and an iterator. A set has a `size` instead, and a text no iterator.
  function isExotic(prototype, tag) {
    return typeof tag === 'string' && NAMED[tag] || hasOwn(prototype, 'length') && hasOwn(prototype, ITERATOR);
  }

  // Promises, iterators, DOM nodes and the like hold what cannot be copied, and would look empty. Each inherits a tag as
  // the standards define theirs, beside a constructor that is not written in JavaScript, or none. All of them are refused,
  // or with `emptied` all but a page's that is not exotic. True for one of those, which may show it only further up: a span
  // adds nothing, and nor does a form's `elements` to HTMLCollection.
  function isEmptied(value, emptied) {
    let refuse = false;
    let page = false;
    for (let p = getPrototypeOf(value); p !== null; p = getPrototypeOf(p)) {
      const tag = getOwnPropertyDescriptor(p, TAG);
      if (!tag || !hasOwn(tag, 'value') || tag.writable || tag.enumerable || !tag.configurable) continue;
      const made = getOwnPropertyDescriptor(p, 'constructor');
      const by = made && hasOwn(made, 'value') ? made.value : undefined;
      if (typeof by !== 'function' || indexOf(sourceOfFunction(by), '[native code]') >= 0) {
        if (!emptied || isExotic(p, tag.value)) cannot();
        if (!page && isWebInterface(p, tag.value)) page = true;
        refuse = true;
      }
    }
    if (refuse && !page) cannot();
    return page;
  }

  // Which properties of a page's object stay behind: what WebKit adds to a DOMException that it throws, since the URL can
  // be a file's.
  function staysBehind(value) {
    let exception = false;
    for (let p = getPrototypeOf(value); p !== null; p = getPrototypeOf(p)) {
      const tag = getOwnPropertyDescriptor(p, TAG);
      if (tag && hasOwn(tag, 'value') && tag.value === 'DOMException') exception = true;
    }
    return (name) => exception && (name === 'line' || name === 'column' || name === 'sourceURL');
  }

  // The built-in prototypes whose objects are more than their properties, and which isEmptied cannot tell by a tag.
  const HOLDERS = table(['Date', 'RegExp', 'Error', 'Number', 'String', 'Boolean', 'TypedArray'], () => true);
  function isHolder(prototype) {
    if (prototype === DatePrototype || prototype === RegExpPrototype || prototype === ErrorPrototype) return true;
    // Another realm's, which only its constructor's name tells.
    const made = getOwnPropertyDescriptor(prototype, 'constructor');
    if (!made || !hasOwn(made, 'value') || typeof made.value !== 'function') return false;
    const name = getOwnPropertyDescriptor(made.value, 'name');
    return !!name && hasOwn(name, 'value') && typeof name.value === 'string' && HOLDERS[name.value] === true
      && indexOf(sourceOfFunction(made.value), '[native code]') >= 0;
  }
  // Called for what is no Date, RegExp, Error and so on. If it inherits from one all the same, it is a proxy of one, whose
  // contents nobody can get at. Except below a prototype that no class made: old-style errors, function MyError() {...}
  // with a prototype from Error's, are plain objects, and cross as such.
  function refuseImpostor(value) {
    for (let p = getPrototypeOf(value); p !== null; p = getPrototypeOf(p)) {
      if (isHolder(p)) {
        cannot('It inherits from a built-in such as Error or Date but is not one, or is a proxy of one.'
          + ' Send a plain object, or make it with the constructor.');
      }
      if (getPrototypeOf(p) === null) return;
      const made = getOwnPropertyDescriptor(p, 'constructor');
      if (!made || !hasOwn(made, 'value') || typeof made.value !== 'function') return;
      const source = sourceOfFunction(made.value);
      if (!startsWith(source, 'class') && indexOf(source, '[native code]') < 0) return;
    }
  }

  // Whether only trying tells what it is: it has no prototype, or is from one of the built-ins that only a tag tells
  // apart, and somebody deleted the tag. Trying is slow, and a database's rows have no prototype either. They have
  // properties, which a Map hardly ever has, so what has any is not tried.
  function mustTry(value) {
    if (getPrototypeOf(value) === null) {
      for (const name in value) return false;
      return true;
    }
    for (let p = getPrototypeOf(value); p !== null; p = getPrototypeOf(p)) {
      if (p === MapPrototype || p === SetPrototype || p === BufferPrototype || p === BigIntPrototype) return true;
    }
    return false;
  }

  function kind(value, emptied) {
    if (isArray(value)) return 'array';
    if (isView(value)) return 'view';
    // Without a tag, the language says which of these it is. With one, only trying tells.
    const tagged = TAG in value;
    const says = tagged ? '' : kindOf(value);
    switch (says) {
      case '[object Object]': if (!mustTry(value)) { refuseImpostor(value); return 'object'; } break;
      case '[object Date]': return 'date';
      case '[object RegExp]': return 'regexp';
      case '[object Error]': return 'error';
      case '[object Number]': case '[object String]': case '[object Boolean]': return 'boxed';
      case '[object Arguments]': return cannot();
      default:
    }
    if (takes(mapSize, value)) return 'map';
    if (takes(setSize, value)) return 'set';
    if (takes(bufferLength, value)) return 'buffer';
    if (takes(bigintValue, value)) return 'boxed';
    // Without a tag, the language has said that it is none of the rest.
    if (!tagged) { refuseImpostor(value); return 'object'; }
    if (takes(getTime, value)) return 'date';
    if (takes(regexpSource, value)) return 'regexp';
    if (takes(numberValue, value) || takes(stringValue, value) || takes(booleanValue, value)) return 'boxed';
    if (isEmptied(value, emptied)) return 'page';
    if (isError && isError(value)) return 'error';
    refuseImpostor(value);
    return 'object';
  }

  // Three bytes are four letters, two for each half of their 24 bits.
  const LETTERS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  const PAIRS = list();
  for (let i = 0; i < 4096; i++) PAIRS[i] = LETTERS[i >> 6] + LETTERS[i & 63];
  function base64(buffer, offset, length) {
    const bytes = new Uint8Array_(buffer, offset, length);
    const whole = length - length % 3;
    let text = '';
    let part = '';
    for (let i = 0; i < whole; i += 3) {
      const bits = bytes[i] << 16 | bytes[i + 1] << 8 | bytes[i + 2];
      part += PAIRS[bits >> 12] + PAIRS[bits & 4095];
      if (i % 12288 === 0) { text += part; part = ''; }
    }
    text += part;
    if (length - whole === 1) text += `${PAIRS[bytes[whole] << 4]}==`;
    if (length - whole === 2) {
      const bits = bytes[whole] << 10 | bytes[whole + 1] << 2;
      text += `${PAIRS[bits >> 6]}${LETTERS[bits & 63]}=`;
    }
    return text;
  }

  // Not of a subclass, as Node's Buffer is. The tag that all typed arrays share is two prototypes above a plain one, and
  // further above those.
  function isPlainView(view) {
    const own = getPrototypeOf(view);
    const parent = own && getPrototypeOf(own);
    return !typedName(view) || parent === TypedPrototype || !!parent && !!getOwnPropertyDescriptor(parent, TAG);
  }

  function encodeAs(root, emptied) {
    let out = '';
    let count = 0;
    const known = new Map_();
    const values = list();
    const kinds = list();
    const depths = list();
    // A buffer's bytes are taken when it is first met, since a getter met later may shorten it or take it away.
    const bytes = list();
    const sizes = list();
    // The length of the bytes' text that is not in `out` yet.
    let waiting = 0;

    const put = (text) => { out += text; if (out.length > MAX_TEXT) cannot(); };
    const putString = (text) => { if (text.length > MAX_TEXT) cannot(); put(stringify(text)); };

    function add(value, what, depth) {
      if (depth > MAX_DEPTH || count === MAX_NODES) cannot();
      values[count] = value;
      kinds[count] = what;
      depths[count] = depth;
      return count++;
    }
    function addBuffer(buffer, offset, length, depth) {
      const index = add(undefined, 'buffer', depth);
      waiting += length / 3 * 4;
      if (out.length + waiting > MAX_TEXT) cannot();
      bytes[index] = base64(buffer, offset, length);
      sizes[index] = length;
      return index;
    }

    // The node of an object. New ones are numbered as they are met, and written in that order.
    function refer(value, depth) {
      let index = mapGet(known, value);
      if (index !== undefined) return index;
      const what = kind(value, emptied);
      if (what === 'buffer') {
        // A view of a buffer that is gone cannot be made, whatever its length says.
        if (!takes((buffer) => new Uint8Array_(buffer), value)) cannot();
        index = addBuffer(value, 0, bufferLength(value), depth);
      } else index = add(value, what, depth);
      mapSet(known, value, index);
      return index;
    }

    function putValue(value, depth) {
      if (value === null || value === true || value === false) return put(`${value}`);
      if (value === undefined) return put('{"u":0}');
      switch (typeof value) {
        case 'string': return putString(value);
        case 'number':
          return put(is(value, -0) ? '{"n":"-0"}' : value - value === 0 ? `${value}` : `{"n":"${value}"}`);
        case 'bigint': {
          // Told by its bits, before the digits are worked out.
          if (value >> 33220n !== 0n && value >> 33220n !== -1n) cannot();
          const digits = `${value}`;
          if (digits.length - (value < 0n ? 1 : 0) > MAX_DIGITS) cannot();
          return put(`{"b":"${digits}"}`);
        }
        case 'object': return put(`{"r":${refer(value, depth)}}`);
        // Functions, symbols, and document.all, whose type says 'undefined'.
        default: return cannot();
      }
    }

    function putView(view, depth) {
      const name = typedName(view);
      let buffer;
      let offset;
      let length;
      try {
        if (name) {
          // Throws if the view's buffer is gone or was cut shorter, when its length only says 0.
          typedValues(view);
          buffer = typedBuffer(view); offset = typedOffset(view); length = typedLength(view);
        } else { buffer = dataBuffer(view); offset = dataOffset(view); length = dataLength(view); }
      } catch { cannot(); }
      if (name && !VIEWS[name]) cannot();
      const size = length * (name ? VIEW_SIZES[name] : 1);
      let index;
      if (isPlainView(view)) {
        index = refer(buffer, depth + 1);
        // It may have grown since its bytes were taken.
        if (offset + size > sizes[index]) cannot();
      } else {
        // Node cuts small Buffers from one pool of 64 KiB. Sending the pool would show a page what else is in it.
        if (!takes(bufferLength, buffer)) cannot();
        index = addBuffer(buffer, offset, size, depth + 1);
        offset = 0;
      }
      put(`["view","${name || 'DataView'}",{"r":${index}},${offset},${length}]`);
    }

    function putError(error, depth) {
      const { name } = error;
      put(`["error","${typeof name === 'string' && ERRORS[name] ? name : 'Error'}",`);
      const message = getOwnPropertyDescriptor(error, 'message');
      if (message && hasOwn(message, 'value')) putString(`${message.value}`); else put('{"u":0}');
      const cause = getOwnPropertyDescriptor(error, 'cause');
      const { stack } = error;
      put(',');
      if (typeof stack === 'string') putString(stack); else put('{"u":0}');
      if (cause && hasOwn(cause, 'value')) { put(','); putValue(cause.value, depth + 1); }
      put(']');
    }

    // What the object has now: a getter may add to it, or take away.
    function putProperties(object, length, depth, left) {
      const names = keys(object);
      const { length: many } = names;
      for (let i = 0; i < many; i++) {
        const name = names[i];
        if (left && left(name) || !hasOwn(object, name)) continue;
        const index = length < 0 ? -1 : indexOfKey(name);
        // Only a proxy has an item past its own length.
        if (index >= length && index >= 0) cannot();
        put(',');
        if (index >= 0) put(`${index}`); else putString(name);
        put(',');
        putValue(object[name], depth + 1);
      }
    }

    function putNode(value, what, depth, text, size) {
      if (what === 'view') return putView(value, depth);
      if (what === 'error') return putError(value, depth);
      put(what === 'page' ? '["object"' : `["${what}"`);
      switch (what) {
        case 'page': putProperties(value, -1, depth, staysBehind(value)); break;
        case 'object': putProperties(value, -1, depth); break;
        case 'array': {
          const { length } = value;
          if (typeof length !== 'number' || length >>> 0 !== length) cannot();
          put(`,${length}`);
          putProperties(value, length, depth);
          break;
        }
        case 'map':
        case 'set': {
          // All of them first, since reading one may change the rest.
          const items = list();
          let many = 0;
          if (what === 'map') mapForEach(value, (item, key) => { items[many++] = key; items[many++] = item; });
          else setForEach(value, (item) => { items[many++] = item; });
          for (let i = 0; i < many; i++) { put(','); putValue(items[i], depth + 1); }
          break;
        }
        case 'date': put(','); putValue(getTime(value), depth); break;
        case 'regexp': put(','); putString(regexpSource(value)); put(`,"${flagsOf(value)}"`); break;
        case 'boxed': {
          let plain;
          if (takes(numberValue, value)) plain = numberValue(value);
          else if (takes(stringValue, value)) plain = stringValue(value);
          else if (takes(booleanValue, value)) plain = booleanValue(value);
          else plain = bigintValue(value);
          put(','); putValue(plain, depth);
          break;
        }
        // A buffer, whose size is known since its text is.
        default: waiting -= size / 3 * 4; put(`,"${text}"`);
      }
      return put(']');
    }

    put('{"v":1,"root":');
    putValue(root, 1);
    put(',"nodes":[');
    for (let i = 0; i < count; i++) {
      if (i > 0) put(',');
      putNode(values[i], kinds[i], depths[i], bytes[i], sizes[i]);
      values[i] = bytes[i] = undefined;
    }
    put(']}');
    return out;
  }

  // --- decode

  const DIGITS = new Uint8Array_(128);
  for (let i = 0; i < 128; i++) DIGITS[i] = 255;
  for (let i = 0; i < 64; i++) DIGITS[charCodeAt(LETTERS, i)] = i;

  // A new array of this length. V8 finds memory at once for all of a length up to 32 Mi items, so an array that will be
  // mostly holes is first made to keep only the items it has: an item far out does that, in V8 and JavaScriptCore.
  function arrayOf(length, items) {
    const array = [];
    if (length > 64 + 2 * items) {
      define(array, '4294967294', 0, true);
      delete array[4294967294];
    }
    array.length = length;
    return array;
  }

  function read(text, refuse) {
    const { length: end } = text;
    let at = 0;
    // Nodes named so far; decode is done when it has read as many.
    let named = 0;
    let depth = 0;
    const depths = list();
    const kinds = list();
    const made = list();
    // The values inside every node, one after another, and where each node's begin. A reference is {index} until all
    // nodes are made; nothing else in here is an object.
    const slots = list();
    let slotCount = 0;
    const starts = list();

    const next = () => (at < end ? charCodeAt(text, at) : -1);
    const accept = (what) => { if (!startsWith(text, what, at)) return false; at += what.length; return true; };
    const expect = (what) => { if (!accept(what)) refuse('unexpected text'); };
    const keep = (value) => { slots[slotCount++] = value; };

    function string() {
      if (next() !== 34) refuse('a string is missing');
      const from = at;
      let to = from;
      let escapes;
      do {
        to = indexOf(text, '"', to + 1);
        if (to < 0) refuse('a string has no end');
        escapes = 0;
        while (charCodeAt(text, to - 1 - escapes) === 92) escapes++;
      } while (escapes % 2 === 1);
      at = to + 1;
      const written = slice(text, from, at);
      const value = parse(written);
      if (stringify(value) !== written) refuse('a string is not as encode writes it');
      return value;
    }

    function number() {
      const from = at;
      for (;;) {
        const c = next();
        if (!(c >= 48 && c <= 57 || c === 45 || c === 43 || c === 46 || c === 101)) break;
        at++;
      }
      const written = slice(text, from, at);
      const value = +written;
      if (`${value}` !== written) refuse('a number is not as encode writes it');
      return value;
    }

    // A length, an offset or an index.
    function whole(limit) {
      const value = number();
      if (!(value >= 0 && value <= limit && value % 1 === 0)) refuse('a number is out of range');
      return value;
    }

    function reference() {
      const index = whole(named);
      if (index === named) {
        if (named === MAX_NODES) refuse('too many objects');
        if (depth === MAX_DEPTH) refuse('too deep');
        depths[named++] = depth + 1;
      }
      return { __proto__: null, index };
    }

    function bigint() {
      const from = at + 1;
      expect('"');
      accept('-');
      const first = at;
      while (next() >= 48 && next() <= 57) at++;
      const many = at - first;
      const zero = charCodeAt(text, first) === 48;
      if (many === 0 || many > MAX_DIGITS || zero && (many > 1 || first !== from)) refuse('a BigInt is malformed');
      const value = BigInt_(slice(text, from, at));
      expect('"');
      return value;
    }

    function value() {
      const c = next();
      if (c === 34) return string();
      if (c !== 123) {
        if (accept('true')) return true;
        if (accept('false')) return false;
        if (accept('null')) return null;
        return number();
      }
      let got;
      if (accept('{"r":')) got = reference();
      else if (accept('{"u":0')) got = undefined;
      else if (accept('{"b":')) got = bigint();
      else if (accept('{"n":"NaN"')) got = NaN;
      else if (accept('{"n":"Infinity"')) got = Infinity;
      else if (accept('{"n":"-Infinity"')) got = -Infinity;
      else if (accept('{"n":"-0"')) got = -0;
      else refuse('a value is of no known kind');
      expect('}');
      return got;
    }

    function letter(i) {
      const c = charCodeAt(text, i);
      return c < 128 ? DIGITS[c] : 255;
    }
    // Straight from the text, which may hold megabytes of it.
    function buffer() {
      expect('"');
      const from = at;
      const to = indexOf(text, '"', from);
      if (to < 0 || (to - from) % 4 !== 0) refuse('base64 is malformed');
      let padding = 0;
      if (to > from && charCodeAt(text, to - 1) === 61) padding = charCodeAt(text, to - 2) === 61 ? 2 : 1;
      const bytes = new ArrayBuffer_((to - from) / 4 * 3 - padding);
      const into = new Uint8Array_(bytes);
      const last = padding ? to - 4 : to;
      // Over 63 once any letter was none.
      let all = 0;
      let n = 0;
      for (let i = from; i < last; i += 4) {
        const a = letter(i);
        const b = letter(i + 1);
        const c = letter(i + 2);
        const d = letter(i + 3);
        all |= a | b | c | d;
        into[n++] = a << 2 | b >> 4;
        into[n++] = b << 4 | c >> 2;
        into[n++] = c << 6 | d;
      }
      if (padding) {
        const a = letter(last);
        const b = letter(last + 1);
        const c = padding === 1 ? letter(last + 2) : 0;
        all |= a | b | c;
        if ((padding === 1 ? c & 3 : b & 15) !== 0) refuse('base64 is malformed');
        into[n++] = a << 2 | b >> 4;
        if (padding === 1) into[n] = b << 4 | c >> 2;
      }
      if (all > 63) refuse('base64 is malformed');
      at = to + 1;
      return bytes;
    }

    function plain(type, orUndefined) {
      const got = value();
      if (typeof got !== type && !(orUndefined && got === undefined)) refuse('a value is of the wrong type');
      return got;
    }

    function regexp() {
      expect(',');
      const source = string();
      expect(',');
      const flags = string();
      const got = new RegExp_(source, flags);
      if (regexpSource(got) !== source || flagsOf(got) !== flags) refuse('a pattern is not as encode writes it');
      return got;
    }

    function error() {
      expect(',');
      const Kind = ERRORS[string()];
      if (!Kind) refuse('an error is of no known kind');
      const got = new Kind();
      expect(',');
      const message = plain('string', true);
      if (message !== undefined) define(got, 'message', message, false);
      expect(',');
      define(got, 'stack', plain('string', true), false);
      if (accept(',')) keep(value());
      return got;
    }

    // Reads a node and makes its object, as yet without what it refers to. A view has to wait for its buffer.
    function node() {
      expect('[');
      const what = string();
      kinds[kinds.length] = what;
      switch (what) {
        case 'object':
          while (accept(',')) { keep(string()); expect(','); keep(value()); }
          return {};
        case 'array': {
          expect(',');
          const length = whole(4294967295);
          const from = slotCount;
          while (accept(',')) {
            if (next() === 34) {
              const name = string();
              if (name === 'length' || indexOfKey(name) >= 0) refuse('an array has a name it cannot have');
              keep(name);
            } else keep(whole(length - 1));
            expect(',');
            keep(value());
          }
          return arrayOf(length, (slotCount - from) / 2);
        }
        case 'map':
          while (accept(',')) { keep(value()); expect(','); keep(value()); }
          return new Map_();
        case 'set':
          while (accept(',')) keep(value());
          return new Set_();
        case 'date': {
          expect(',');
          const time = plain('number');
          const got = new Date_(time);
          if (!is(getTime(got), time)) refuse('a date is out of range');
          return got;
        }
        case 'regexp': return regexp();
        case 'buffer': expect(','); return buffer();
        case 'boxed': {
          expect(',');
          const got = value();
          if (got === undefined || got === null || typeof got === 'object') refuse('a value is of the wrong type');
          return Object_(got);
        }
        case 'error': return error();
        case 'view':
          expect(',');
          keep(string());
          expect(',{"r":');
          keep(reference());
          expect('},');
          keep(whole(MAX_TEXT));
          expect(',');
          keep(whole(MAX_TEXT));
          return undefined;
        default: return refuse('an object is of no known kind');
      }
    }

    function view(from) {
      const type = slots[from];
      const { index } = slots[from + 1];
      const offset = slots[from + 2];
      const length = slots[from + 3];
      if (!VIEWS[type]) refuse('a view is of no known type');
      if (kinds[index] !== 'buffer') refuse('a view is of no buffer');
      const size = VIEW_SIZES[type];
      if (offset % size !== 0 || offset + length * size > bufferLength(made[index])) refuse('a view is outside its buffer');
      return new VIEWS[type](made[index], offset, length);
    }

    const resolve = (slot) => (typeof slot === 'object' && slot !== null ? made[slot.index] : slot);
    // A map takes -0 for 0, so encode never finds it in one.
    const key = (slot) => { if (is(slot, -0)) refuse('a key is minus zero'); return resolve(slot); };

    function fill(object, what, from, to) {
      switch (what) {
        case 'object':
        case 'array':
          for (let i = from; i < to; i += 2) {
            if (hasOwn(object, slots[i])) refuse('a key is there twice');
            define(object, slots[i], resolve(slots[i + 1]), true);
          }
          break;
        case 'map':
          for (let i = from; i < to; i += 2) mapSet(object, key(slots[i]), resolve(slots[i + 1]));
          if (mapSize(object) !== (to - from) / 2) refuse('a key is there twice');
          break;
        case 'set':
          for (let i = from; i < to; i++) setAdd(object, key(slots[i]));
          if (setSize(object) !== to - from) refuse('a key is there twice');
          break;
        case 'error':
          if (from < to) define(object, 'cause', resolve(slots[from]), false);
          break;
        default:
      }
    }

    expect('{"v":1,"root":');
    const root = value();
    expect(',"nodes":[');
    for (let i = 0; i < named; i++) {
      if (i > 0) expect(',');
      depth = depths[i];
      starts[i] = slotCount;
      made[i] = node();
      expect(']');
    }
    starts[named] = slotCount;
    expect(']}');
    if (at !== end) refuse('there is more after the end');
    for (let i = 0; i < named; i++) if (kinds[i] === 'view') made[i] = view(starts[i]);
    for (let i = 0; i < named; i++) fill(made[i], kinds[i], starts[i], starts[i + 1]);
    return resolve(root);
  }

  function decode(text) {
    let why = 'it cannot be made';
    try {
      const refuse = (reason) => { why = reason; throw new Error_(reason); };
      if (typeof text !== 'string') refuse('it is not text');
      if (text.length > MAX_TEXT) refuse('it is too long');
      return read(text, refuse);
    } catch {
      // Ours, or the language's own about a string or a pattern. Neither says more than the reason does.
      throw new Error_(`Unable to deserialize cloned data: ${why}.`);
    }
  }

  // --- the release

  const RELEASE = /^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$/;
  // From 31.0.0, by the source: see the top. Not its own prereleases, some of which are older than the change: refusing says so, and {} doesn't.
  function emptiesPageObjects(release) {
    const parts = typeof release === 'string' && release.length <= 64 ? match(RELEASE, release) : null;
    if (parts === null) return false;
    const major = +parts[1];
    return major > 31 || major === 31 && (parts[2] !== '0' || parts[3] !== '0' || parts[4] === undefined);
  }

  // Of one argument each, so that list.map(clone.encode) means what it says.
  const encode = (value) => encodeAs(value, false);
  const strict = freeze({ encode, decode });
  const emptying = freeze({ encode: (value) => encodeAs(value, true), decode });
  // What `release`, the app's own Electron version, does. The strict one if that is missing or isn't a version.
  const forRelease = (release) => (emptiesPageObjects(release) ? emptying : strict);

  return freeze({ encode, decode, forRelease });
})();
if (typeof module === 'object' && module.exports) module.exports = clone;
