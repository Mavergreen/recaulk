'use strict';
const { ipcRenderer, webFrame } = require('electron');
const got = (f) => { try { return f(); } catch (e) { return `throws ${e.name}: ${e.message}`; } };
const frame = (f) => (f === null || f === undefined ? String(f) : f === webFrame ? 'webFrame itself' : typeof f);

window.addEventListener('load', () => {
  webFrame.setZoomLevel(1);
  const first = [webFrame.getZoomFactor(), webFrame.getZoomLevel()];
  webFrame.setZoomFactor(2);
  ipcRenderer.send('answer', {
    pid: process.pid, execPath: process.execPath, argv: process.argv, type: process.type,
    getSystemVersion: got(() => process.getSystemVersion()),
    versions: process.versions, sandboxed: process.sandboxed, contextIsolated: process.contextIsolated,
    'factor and level after setZoomLevel(1)': first,
    'factor and level after setZoomFactor(2)': [webFrame.getZoomFactor(), webFrame.getZoomLevel()],
    'the main frame\'s': Object.fromEntries(['top', 'parent', 'opener', 'firstChild', 'nextSibling'].map((k) => [k, got(() => frame(webFrame[k]))])),
    'names of webFrame that can be listed': Object.keys(webFrame),
    find: Object.fromEntries(['findFrameByRoutingId', 'findFrameByToken', 'findFrameByName', 'getFrameForSelector']
      .map((k) => [k, typeof webFrame[k]])),
  });
});
