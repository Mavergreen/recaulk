'use strict';
const { ipcRenderer } = require('electron');
const way = ipcRenderer.sendSync('way');
for (const [target, name] of [[window, 'beforeunload'], [window, 'pagehide'], [document, 'visibilitychange'], [window, 'unload']]) {
  target.addEventListener(name, () => {
    let got;
    try {
      got = ipcRenderer.sendSync('closing', { way, name });
    } catch (e) {
      got = `throws ${e.name}: ${e.message}`;
    }
    ipcRenderer.send('closed', { way, name, got: got === undefined ? 'undefined' : got });
  });
}
