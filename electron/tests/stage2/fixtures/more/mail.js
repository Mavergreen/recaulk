'use strict';
// Says where it is, as it starts and as it goes, and what reaches it.
const { ipcRenderer } = require('electron');
ipcRenderer.on('mail', (_event, how) => ipcRenderer.send('got', { how, at: location.pathname + location.search }));
for (const name of ['pagehide', 'unload']) window.addEventListener(name, () => ipcRenderer.send('hello', { why: name, at: location.pathname + location.search }));
ipcRenderer.send('hello', { why: 'start', at: location.pathname + location.search });
