'use strict';
// The class's preferences with the one protection taken out that the fixture is about.
const path = require('path');
const prefs = require('./class-preferences.js');

const slug = process.argv.find((a) => a.startsWith('fixture=')).slice('fixture='.length);
const about = slug.replace(/^(browser-window|window-open)-/, '');
const leaky = { contextIsolation: false, preload: path.join(__dirname, 'leaky.js') };
const CHANGES = {
  'page-handler': leaky,
  'page-prompt': leaky,
  'page-reach': leaky,
  'no-address': leaky,
  'subframe': { ...leaky, nodeIntegrationInSubFrames: true },
  'cross-origin': { webSecurity: false },
  'insecure-content': { allowRunningInsecureContent: true },
};

module.exports = Object.fromEntries(Object.entries(prefs).map(([k, v]) => [k, { ...v, ...CHANGES[about] }]));
if (about === 'partition') module.exports.other = module.exports.window;
if (about === 'other-partition') module.exports.otherChild = module.exports.child;
