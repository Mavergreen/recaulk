'use strict';
// Loads a renderer.js the way the host injects it: one string, evaluated in a page whose window, document and
// bridge are fakes. The page is its own vm realm, so a value a test sends from it is made there.
const fs = require('fs');
const vm = require('vm');

// bridge: { send(string), sendSync(string) -> string, log(string) }
function loadRenderer(file, bridge) {
  const intervals = [];
  const listeners = {};
  const page = vm.createContext({
    // platform: a page has no Buffer; this stands in for one an app brings with it
    Buffer,
    console,
    setTimeout,
    setInterval: (fn) => intervals.push(fn),   // the heartbeat, which beats only when a test calls it
    document: { addEventListener(type, fn) { listeners[type] = fn; } },
    HTMLMediaElement: function HTMLMediaElement() {},
    location: { origin: 'file://' },
    localStorage: { setItem() {} },
    addEventListener() {},
    __electronHostBridge: bridge,
  });
  vm.runInContext('var window = this;', page);
  vm.runInContext(fs.readFileSync(file, 'utf8'), page, { filename: 'renderer.js' });
  return {
    window: page,
    intervals,
    listeners,                       // the document's, by event type
    run: (source) => vm.runInContext(source, page, { filename: 'page.js' }),
  };
}

module.exports = { loadRenderer };
