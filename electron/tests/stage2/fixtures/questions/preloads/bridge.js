'use strict';
const { contextBridge, ipcRenderer } = require('electron');
const { make, see, failed } = new Function('document', 'Buffer', ipcRenderer.sendSync('values'))(document, Buffer);
const attempt = (f) => { try { return see(f()); } catch (e) { return failed(e); } };
const held = { f: () => 1 };

contextBridge.exposeInMainWorld('api', {
  see: (value) => see(value),
  names: () => Object.keys(make),
  give: (name) => make[name](),
  same: (a, b) => a === b,
  f: () => held.f,
  throws: () => { throw Object.assign(new TypeError('from the preload'), { code: 7 }); },
  rejects: () => Promise.reject(new TypeError('from the preload')),
});
const once = {
  'exposing a key twice': attempt(() => contextBridge.exposeInMainWorld('api', {})),
  'exposing a key the page\'s window has': attempt(() => contextBridge.exposeInMainWorld('fetch', {})),
  'exposing a function itself': attempt(() => contextBridge.exposeInMainWorld('bare', () => 5)),
  'exposing a symbol inside': attempt(() => contextBridge.exposeInMainWorld('withSymbol', { s: Symbol('x') })),
  'executeInMainWorld': typeof contextBridge.executeInMainWorld === 'function'
    ? attempt(() => contextBridge.executeInMainWorld({ func: (a) => [typeof api, a], args: [3] })) : 'not there',
};
ipcRenderer.send('at start', once);
