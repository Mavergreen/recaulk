'use strict';
// A value's kind and its own properties, by name. Its text goes into objects.js too, so it uses nothing from outside.
function describe(value) {
  if (typeof value !== 'object' || value === null) return `${typeof value} ${String(value)}`;
  const short = (v) => (typeof v === 'object' && v !== null ? Object.prototype.toString.call(v) : typeof v === 'function' ? 'function' : `${typeof v} ${String(v)}`);
  const proto = Object.getPrototypeOf(value);
  const own = {};
  for (const key of Reflect.ownKeys(value).slice(0, 20)) {
    const one = Object.getOwnPropertyDescriptor(value, key);
    if (one) own[String(key)] = `${'value' in one ? short(one.value) : 'accessor'}${one.enumerable ? '' : ', not enumerable'}`;
  }
  return { tag: Object.prototype.toString.call(value), prototype: proto === null ? 'none' : String(proto.constructor && proto.constructor.name),
    ...(/Error\]$|Exception\]$/.test(Object.prototype.toString.call(value)) ? { name: value.name, message: value.message } : {}), own };
}

module.exports = { describe };
