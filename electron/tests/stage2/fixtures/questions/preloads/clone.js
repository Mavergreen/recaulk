'use strict';
const { ipcRenderer } = require('electron');
const { make, see, failed } = new Function('document', 'Buffer', ipcRenderer.sendSync('values'))(document, Buffer);

window.addEventListener('load', async () => {
  const toApp = {};
  const back = {};
  for (const name of Object.keys(make)) {
    const value = make[name]();
    toApp[name] = { sent: see(value) };
    try {
      toApp[name].arrived = await ipcRenderer.invoke('see', value);
    } catch (e) {
      Object.assign(toApp[name], failed(e));
    }
  }
  for (const name of await ipcRenderer.invoke('names')) {
    try {
      back[name] = { arrived: see(await ipcRenderer.invoke('give', name)) };
    } catch (e) {
      back[name] = failed(e);
    }
  }
  const sync = {};
  for (const name of ['buffer', 'typeError', 'undefinedItself', 'function']) {
    try {
      sync[name] = { arrived: see(ipcRenderer.sendSync('give-sync', name)) };
    } catch (e) {
      sync[name] = failed(e);
    }
  }
  ipcRenderer.send('answer', { 'from the preload to the app': toApp, 'from the app to the preload': back,
    'from the app, by sendSync': sync });
});
