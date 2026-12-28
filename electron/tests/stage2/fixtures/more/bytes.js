'use strict';
const { contextBridge, ipcRenderer } = require('electron');
const tag = (v) => Object.prototype.toString.call(v).slice(8, -1);
const about = (v) => {
  const inner = ArrayBuffer.isView(v) ? v.buffer : v;
  return inner && typeof inner.byteLength === 'number' ? `${tag(v)} of ${tag(inner)}(${inner.byteLength})` : `${typeof v} ${tag(v)}`;
};
const attempt = (f) => { try { return f(); } catch (e) { return `throws ${e.name}: ${e.message}`; } };
contextBridge.exposeInMainWorld('bytes', {
  about,
  write: (v) => attempt(() => { new Uint8Array(ArrayBuffer.isView(v) ? v.buffer : v)[0] = 7; return 'written'; }),
  send: (v) => attempt(() => ipcRenderer.sendSync('bytes', v)),
  invoke: (v) => ipcRenderer.invoke('bytes', v).catch((e) => `rejects ${e.message}`),
  made: () => attempt(() => new SharedArrayBuffer(2)),
  world: () => ({ SharedArrayBuffer: typeof SharedArrayBuffer, isolated: String(globalThis.crossOriginIsolated) }),
});
