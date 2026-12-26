'use strict';
const { contextBridge, ipcRenderer } = require('electron');
const firstLine = ipcRenderer.sendSync('sync', { first: 'line' });

const told = [];
const listeners = [];
ipcRenderer.on('tell', (_event, ...values) => {
  told.push(values);
  for (const f of listeners) f(...values);
});
globalThis.preloadsRan = (globalThis.preloadsRan || []).concat('window');
const ran = globalThis.preloadsRan.slice();

contextBridge.exposeInMainWorld('api', {
  firstLine: () => firstLine,
  ran: () => ran,
  has: () => [typeof require, typeof process, typeof Buffer, typeof ipcRenderer],
  add: (a, b) => a + b,
  each: (values, f) => values.map((v) => f(v)),
  later: (value) => Promise.resolve(value),
  ping: (value) => ipcRenderer.send('ping', value),
  ask: (value) => ipcRenderer.invoke('ask', value),
  slow: () => ipcRenderer.invoke('slow'),
  refuse: () => ipcRenderer.invoke('refuse').then(() => 'resolved', (e) => e.message),
  sync: (value) => ipcRenderer.sendSync('sync', value),
  syncNull: () => ipcRenderer.sendSync('sync-null'),
  pairs: (n) => {
    for (let i = 0; i < n; i += 1) {
      ipcRenderer.send('pair', `send ${i}`);
      ipcRenderer.sendSync('pair', `sync ${i}`);
    }
  },
  onTell: (f) => { listeners.push(f); },
  told: () => told,
});
