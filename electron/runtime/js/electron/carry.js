'use strict';
// What JSON can hold of a value that the app gave, or what the value is instead. The host refuses what can't be carried, so it never goes
// as null, which would say that the app gave nothing.
const util = require('util');

// Of a value inside another, and of all values in one preference. EHJSON.h takes more of both.
const DEEPEST = 32, MOST = 10000;

class Uncarried extends Error {}
const isText = (value) => typeof value === 'string' && value.isWellFormed() && !value.includes('\0');       // platform: 10.9's NSJSONSerialization, and C
const isRoot = (object) => Object.getPrototypeOf(object) === null && Object.hasOwn(object, 'hasOwnProperty');   // of any realm

function isPlain(object) {
  const parent = Object.getPrototypeOf(object);
  return parent === null || isRoot(parent);
}

// What a value is, for the app's developer.
function whatIs(value) {
  if (typeof value === 'string') return 'text that is cut or has a NUL in it';
  if (typeof value === 'number' || typeof value === 'bigint') return `the ${typeof value} ${value}`;
  if (typeof value !== 'object') return `a ${typeof value}`;
  if (util.types.isProxy(value)) return 'a Proxy';
  const kind = Object.prototype.toString.call(value).slice(8, -1);
  if (kind === 'Object') return isPlain(value) ? 'an object' : 'an object of a class';
  return `${/^[AEIO]/.test(kind) ? 'an' : 'a'} ${kind}`;
}

// The value as JSON has it. undefined is null there, as it is to EHAcceptCreation.
function carried(value, depth, count) {
  if (value === undefined || value === null) return null;
  if (typeof value === 'boolean' || (typeof value === 'number' && Number.isFinite(value))) return value;
  if (isText(value)) return value;
  if (typeof value !== 'object' || util.types.isProxy(value)) throw new Uncarried(whatIs(value));
  if (depth > DEEPEST) throw new Uncarried('nested too deeply');
  const more = () => { if (++count.values > MOST) throw new Uncarried('too large'); };
  if (Array.isArray(value)) {
    const list = [];
    for (let i = 0; i < value.length; i++) { more(); list.push(carried(value[i], depth + 1, count)); }
    return list;
  }
  if (!isPlain(value)) throw new Uncarried(whatIs(value));
  const object = Object.create(null);
  for (const name of Object.getOwnPropertyNames(value)) {
    more();
    if (!isText(name)) throw new Uncarried('an object with a name that is cut or has a NUL in it');
    object[name] = carried(value[name], depth + 1, count);
  }
  return object;
}

module.exports = { Uncarried, carried, isRoot, isText, whatIs };
