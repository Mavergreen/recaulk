'use strict';
// spec: electron/runtime/js/sandbox-surface.json -- one row of it, as this Electron has it
const { ipcRenderer } = require('electron');
const got = (f) => { try { return f(); } catch (e) { return `throws ${e.name}: ${e.message}`; } };
const has = (name) => { try { require(name); return true; } catch (e) { return false; } };
const electron = require('electron');

const modules = { electron: Object.keys(electron).sort() };
for (const name of ['electron/common', 'electron/renderer', 'events', 'timers', 'url']) modules[name] = has(name);
const refused = {};
for (const name of ['contextBridge', 'fs', 'os', 'path', 'electron/main', 'node:fs', './surface.js']) {
  refused[name] = got(() => typeof require(name));
}

const plain = new Set(Object.getOwnPropertyNames(Object.prototype).concat(Object.getOwnPropertyNames(require('events').prototype)));
const members = {};
const properties = {};
const methodsOn = {};
for (const name of modules.electron) {
  const functions = { object: [], prototype: [] };
  const others = [];
  let where = 'object';
  for (let o = electron[name]; o && o !== Object.prototype && o !== Function.prototype && o !== require('events').prototype;
    o = Object.getPrototypeOf(o)) {
    for (const [key, d] of Object.entries(Object.getOwnPropertyDescriptors(o))) {
      if (plain.has(key) || key.startsWith('_')) continue;
      if (typeof d.value === 'function') functions[where].push(key);
      else others.push(key);
    }
    where = 'prototype';
  }
  members[name] = functions.object.concat(functions.prototype).sort();
  properties[name] = others.sort();
  methodsOn[name] = { object: functions.object.length, prototype: functions.prototype.length };
}

const keys = (name) => Object.getOwnPropertyNames(require(name)).sort();
ipcRenderer.send('answer', {
  modules, refused, members, properties, methodsOn,
  nodePrefix: has('node:events') && has('node:timers') && has('node:url'),
  globals: {
    require: typeof require, process: typeof process, Buffer: typeof Buffer, global: typeof global,
    setImmediate: typeof setImmediate, clearImmediate: typeof clearImmediate, exports: typeof exports, module: typeof module,
    __dirname: typeof __dirname, __filename: typeof __filename,
  },
  'global is the window': got(() => global === window),
  processKeys: Object.keys(process).sort(),
  'keys of events': keys('events'), 'keys of timers': keys('timers'), 'keys of url': keys('url'),
  'keys of Buffer': Object.getOwnPropertyNames(Buffer).sort(),
  'keys of Buffer.prototype': Object.getOwnPropertyNames(Buffer.prototype).sort(),
  'extra names of the preload\'s world': Object.getOwnPropertyNames(globalThis).filter((n) => /^_*(require|process|buffer|global$|electron|webpack|node)/i.test(n)),
});
