'use strict';
// spec: world-preload.js "unavailable" -- the calls that go on there with a warning: does each return, here, and what?
const { ipcRenderer } = require('electron');
const electron = require('electron');
const calls = {
  'crashReporter.addExtraParameter': ['k', 'v'],
  'crashReporter.removeExtraParameter': ['k'],
  'webFrame.setName': ['main'],
  'webFrame.clearCache': [],
  'webFrame.setSpellCheckProvider': ['en-US', { spellCheck(_words, done) { done([]); } }],
  'webFrame.setIsolatedWorldInfo': [1001, { name: 'fixture' }],
  'webFrame.setVisualZoomLevelLimits': [1, 3],
  'contextBridge.exposeInIsolatedWorld': [1001, 'isolated', { a: 1 }],
  'sharedTexture.setSharedTextureReceiver': [() => {}],
};
const answers = {};
for (const [name, values] of Object.entries(calls)) {
  const [module, method] = name.split('.');
  const owner = electron[module];
  if (!owner || typeof owner[method] !== 'function') {
    answers[name] = 'not there';
  } else {
    try {
      const value = owner[method](...values);
      answers[name] = value instanceof Promise ? 'a promise' : String(value);
    } catch (e) {
      answers[name] = `throws ${e.name}: ${e.message}`;
    }
  }
}
window.addEventListener('load', async () => {
  answers['what world 1001 sees of it'] = await electron.webFrame.executeJavaScriptInIsolatedWorld(1001,
    [{ code: 'typeof isolated === "undefined" ? "nothing" : JSON.stringify(isolated)' }]).catch((e) => `rejects ${e.message}`);
  ipcRenderer.send('answer', answers);
});
