'use strict';
// spec: electron/runtime/content/EHAccept.h EHAcceptCreation -- what the app gave for a window or view that it is about to make,
//       as the host's acceptance takes it: read from the app's own object, once, with the name of each value that can't be
//       carried and what it is. So nothing that the app gave is left out unseen.
const path = require('path');
const util = require('util');

// Of a value inside another, and of all values in one preference. EHJSON.h takes more of both.
const DEEPEST = 32, MOST = 10000;

class Uncarried extends Error {}
const isText = (text) => text.isWellFormed() && !text.includes('\0');       // platform: 10.9's NSJSONSerialization, and C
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
  if (typeof value === 'string' && isText(value)) return value;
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

// Every name that Electron, which asks for each preference by its name, could find a value at.
function namesIn(given) {
  const names = new Set();
  for (let at = given; at !== null && !isRoot(at); at = Object.getPrototypeOf(at))
    for (const name of Object.getOwnPropertyNames(at)) if (at === given || name !== 'constructor') names.add(name);
  for (const name in given) names.add(name);         // also what was added to Object.prototype
  return names;
}

// Of webPreferences: {explicit, store, preload}, where preload is still a path of the disk's, and "" one that isn't absolute;
// uncarried, by name; and session, the object that the app gave. storeOf(session) is its partition, or false if it isn't one.
function preferencesOf(given, storeOf) {
  const said = { explicit: Object.create(null), store: null, preload: null, uncarried: Object.create(null) };
  let session = null;
  if (given === undefined || given === null) return { said, session };
  if (typeof given !== 'object' || util.types.isProxy(given)) said.uncarried.webPreferences = whatIs(given);
  if (typeof given !== 'object') return { said, session };
  for (const name of namesIn(given)) {
    const value = given[name];
    const none = value === undefined || value === null;
    if (name === 'session') {
      session = none ? null : value;
      said.store = none ? null : storeOf(value);
    } else if (name === 'preload' && (none || (typeof value === 'string' && isText(value)))) {
      said.preload = none ? null : path.isAbsolute(value) ? value : '';
    } else if (!isText(name)) {
      said.uncarried['(a name that is cut or has a NUL in it)'] = 'not a name';
    } else {
      try {
        if (name === 'preload') throw new Uncarried(whatIs(value));
        said.explicit[name] = carried(value, 0, { values: 0 });
      } catch (error) {
        if (!(error instanceof Uncarried)) throw error;      // the app's own getter threw it
        said.uncarried[name] = error.message;
      }
    }
  }
  return { said, session };
}

module.exports = { preferencesOf };
