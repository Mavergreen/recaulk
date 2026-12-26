'use strict';
const { contextBridge, ipcRenderer, webFrame } = require('electron');
const got = (f) => { try { return f(); } catch (e) { return `throws ${e.name}: ${e.message}`; } };
const answers = {
  'eval in the preload\'s world': got(() => (0, eval)('1 + 1')),
  'new Function in the preload\'s world': got(() => new Function('return 1 + 1')()),
  executeInMainWorld: contextBridge.executeInMainWorld
    ? got(() => contextBridge.executeInMainWorld({ func: () => 1 + 1 })) : 'not there',
};
window.addEventListener('load', async () => {
  answers['webFrame.executeJavaScript'] = await webFrame.executeJavaScript('1 + 1').catch((e) => `rejects ${e.message}`);
  answers.insertCSS = got(() => typeof webFrame.insertCSS('body { color: rgb(1, 2, 3) }'));
  answers['the colour after it'] = getComputedStyle(document.body).color;
  ipcRenderer.send('answer', answers);
});
