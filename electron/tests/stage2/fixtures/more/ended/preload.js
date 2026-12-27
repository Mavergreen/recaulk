'use strict';
const { ipcRenderer } = require('electron');
const say = (text) => fetch(`/said/${encodeURIComponent(text)}`);
ipcRenderer.on('go', () => setTimeout(async () => {
  // It is heard before sendSync holds the page, unless the network waits too.
  await Promise.race([say('the page asks'), new Promise((resolve) => { setTimeout(resolve, 700); })]);
  let got;
  try { got = ipcRenderer.sendSync('sync', 1); } catch (e) { got = `throws ${e.message}`; }
  say(`the page was answered: ${got}`);
}, 300));
