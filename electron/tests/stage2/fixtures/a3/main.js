'use strict';
// Class A3-webview-embedder
const checks = require('./checks.js');
const preferences = require('./preferences.js');
const { run } = require('./run.js');

run({
  'browser-window-bridge': checks.bridge(preferences),
  'browser-window-sync': checks.sync(preferences),
  'browser-window-session-preload': checks.sessionPreload(preferences),
  'browser-window-default-store': checks.defaultStore(preferences),
  'browser-window-page-handler': checks.pageHandler(preferences),
  'browser-window-page-prompt': checks.pagePrompt(preferences),
  'browser-window-page-reach': checks.pageReach(preferences),
  'browser-window-subframe': checks.subframe(preferences),
  'browser-window-closed-document': checks.closedDocument(preferences),
  'browser-window-cross-origin': checks.crossOrigin(preferences),
  'browser-window-permission': checks.permission(preferences),
  'browser-window-insecure-content': checks.insecureContent(preferences),
  'browser-window-partition': checks.partition(preferences),
  'browser-window-popup-asks-webviewtag': checks.popupAsksWebviewTag(preferences),
});
