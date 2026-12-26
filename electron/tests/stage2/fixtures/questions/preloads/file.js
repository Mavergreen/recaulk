'use strict';
const { contextBridge, ipcRenderer, webUtils } = require('electron');
const got = (f) => { try { return f(); } catch (e) { return `throws ${e.name}: ${e.message}`; } };
const see = (f) => ({ tag: Object.prototype.toString.call(f), own: got(() => String(f.path)), name: got(() => f.name),
  size: got(() => f.size), modified: got(() => f.lastModified),
  getPathForFile: webUtils ? got(() => webUtils.getPathForFile(f)) : 'no webUtils' });
contextBridge.exposeInMainWorld('api', {
  see,
  picked: () => see(document.querySelector('input').files[0]),
  text: (f) => f.text().catch((e) => `rejects ${e.name}: ${e.message}`),
});
