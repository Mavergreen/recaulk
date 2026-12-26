'use strict';
const { ipcRenderer } = require('electron');
const say = (text) => fetch(`/said/${encodeURIComponent(text)}`);
ipcRenderer.on('go', () => setTimeout(() => {
  say('the page asks');
  let got;
  try { got = ipcRenderer.sendSync('sync', 1); } catch (e) { got = `throws ${e.message}`; }
  say(`the page was answered: ${got}`);
}, 300));
