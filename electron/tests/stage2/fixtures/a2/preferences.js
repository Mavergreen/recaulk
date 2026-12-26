'use strict';
// Class A2-no-preload, every preference that the class names written out.

const window = {
  allowRunningInsecureContent: false,
  contextIsolation: true,
  nodeIntegration: false,
  nodeIntegrationInSubFrames: false,
  nodeIntegrationInWorker: false,
  sandbox: true,
  webSecurity: true,
  webviewTag: false,
};
const other = { ...window, partition: 'other' };

module.exports = { window, other, child: window, otherChild: other };
