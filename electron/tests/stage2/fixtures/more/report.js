'use strict';
const { ipcRenderer, webFrame } = require('electron');
globalThis.leaked = true;
let files = 'required';
try { require('fs'); } catch (e) { files = 'refused'; }
const preference = (name) => { try { return webFrame.getWebPreference(name); } catch (e) { return `throws ${e.message}`; } };
ipcRenderer.send('ran', {
  main: process.isMainFrame, at: location.href, sandboxed: process.sandboxed === true, isolated: process.contextIsolated === true,
  zoom: webFrame.getZoomFactor(), fs: files, webFrame: { nodeIntegration: preference('nodeIntegration'), webviewTag: preference('webviewTag') },
});
