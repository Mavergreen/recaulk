'use strict';
// Class A3-webview-embedder, every preference that the class names written out. Its popups are A1's.
const path = require('path');

const window = {
  allowRunningInsecureContent: false,
  contextIsolation: true,
  nodeIntegration: false,
  nodeIntegrationInSubFrames: false,
  nodeIntegrationInWorker: false,
  preload: path.join(__dirname, 'preload.js'),
  sandbox: true,
  webSecurity: true,
  webviewTag: true,
};
const child = { ...window, webviewTag: false };
const other = { ...window, partition: 'other' };

module.exports = { window, other, child, webviewChild: window };
