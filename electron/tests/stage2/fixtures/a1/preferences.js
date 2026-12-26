'use strict';
// Class A1-sandboxed, every preference that the class names written out.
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
  webviewTag: false,
};
const other = { ...window, partition: 'other' };

module.exports = { window, other, child: window, otherChild: other };
