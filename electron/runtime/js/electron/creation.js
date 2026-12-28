'use strict';
// spec: electron/runtime/content/EHAccept.h EHAcceptCreation -- what the app gave for a window or view that it is about to make,
//       as the host's acceptance takes it: read from the app's own object, once, with the name of each value that can't be
//       carried and what it is. So nothing that the app gave is left out unseen.
const path = require('path');
const util = require('util');
const { Uncarried, carried, isRoot, isText, whatIs } = require('./carry');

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
    } else if (name === 'preload' && (none || isText(value))) {
      said.preload = none ? null : path.isAbsolute(value) ? value : '';
    } else if (!isText(name)) {
      said.uncarried['(a name that is cut or has a NUL in it)'] = 'not a name';
    } else {
      try {
        if (name === 'preload') throw new Uncarried(whatIs(value));
        said.explicit[name] = carried(value, 0, { values: 0 });
      } catch (error) {
        if (!(error instanceof Uncarried)) throw error;      // the app's own getter threw it
        // A function that it inherits is its class's method, or what a library added to every object: not given here
        if (typeof value !== 'function' || Object.hasOwn(given, name)) said.uncarried[name] = error.message;
      }
    }
  }
  return { said, session };
}

module.exports = { preferencesOf };
