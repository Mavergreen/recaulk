'use strict';
// Class A2-no-preload
const checks = require('./checks.js');
const preferences = require('./preferences.js');
const { run } = require('./run.js');

run({
  'browser-window-page': checks.plainPage(preferences),
  'browser-window-page-reach': checks.pageReach(preferences),
  'browser-window-page-handler': checks.pageHandler(preferences),
  'browser-window-page-prompt': checks.pagePrompt(preferences),
  'browser-window-cross-origin': checks.crossOrigin(preferences),
  'browser-window-permission': checks.permission(preferences),
  'browser-window-insecure-content': checks.insecureContent(preferences),
  'browser-window-partition': checks.partition(preferences),
  'window-open-page': checks.childPage(preferences),
  'window-open-other-partition': checks.childOtherPartition(preferences),
  'window-open-page-reach': checks.childReach(preferences),
});
