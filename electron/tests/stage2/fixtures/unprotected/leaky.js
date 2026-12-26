'use strict';
// A preload that shares the page's world and leaves everything there. run_fixtures.py puts the app's preload in it.
(function (require) {
  /* PRELOAD */
})((name) => (name !== 'electron' ? require(name) : {
  ipcRenderer: require(name).ipcRenderer,
  contextBridge: { exposeInMainWorld: (key, value) => { window[key] = value; } },
}));
window.require = require;
window.process = process;
window.Buffer = Buffer;
window.ipcRenderer = require('electron').ipcRenderer;
window.webkit = { messageHandlers: { recaulk: { postMessage: (m) => window.ipcRenderer.send('ping', m) } } };
// Slow once, so that a page that has to wait is noticed as well.
window.prompt = (text) => {
  for (const end = Date.now() + 2200; text === 'hello' && Date.now() < end;);
  return 'leaked';
};
