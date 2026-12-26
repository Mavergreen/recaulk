'use strict';
const { ipcRenderer } = require('electron');
const { see, failed } = new Function('document', 'Buffer', ipcRenderer.sendSync('values'))(document, Buffer);
const settle = (p) => p.then((v) => ({ resolves: see(v) }), failed);

window.addEventListener('load', async () => {
  const answers = {};
  for (const how of ['undefined', 'null', 'throws an error', 'throws text', 'throws an object']) {
    answers[`invoke: the handler gives ${how}`] = await settle(ipcRenderer.invoke('answer-with', how));
  }
  answers['invoke: no handler'] = await settle(ipcRenderer.invoke('nobody'));
  answers['invoke: gives a promise at once'] = see(ipcRenderer.invoke('answer-with', 'null'));
  for (const how of ['undefined', 'null']) answers[`sendSync: ${how}`] = see(ipcRenderer.sendSync('sync-with', how));
  answers['send gives'] = see(ipcRenderer.send('nobody'));
  ipcRenderer.send('answer', answers);
});
