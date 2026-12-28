// platform: host-agnostic -- Node, no listeners or real requests
// spec: pages/p0/page.html -- keep the resource observations apart from callbacks and elapsed time.
'use strict';
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const html = fs.readFileSync(path.join(__dirname, 'pages/p0/page.html'), 'utf8');
const source = html.split('<script>')[1].split('</script>')[0];
const origin = 'http://p0.recaulk.test:1234';
async function exercise(failed, interrupt) {
  let now = 5003, xhr, tick, dom, parentLoad, navigation = [], resources = [];
  const elements = [], window = {addEventListener(name, fn) { if (name === 'load') parentLoad = fn; }};
  const document = {
    readyState: 'loading',
    addEventListener(name, fn) { if (name === 'DOMContentLoaded') dom = fn; },
    createElement: name => {
      if (interrupt === name) throw Error('stopped');
      return {addEventListener() {}};
    },
    body: {appendChild: e => elements.push(e)},
  };
  class Request {
    constructor() { xhr = this; }
    open() { if (failed) throw Error('open'); }
    send() {}
  }
  const run = () => vm.runInNewContext(source, {
    setTimeout: fn => { tick = fn; },
    document, window, performance: {now: () => now, getEntriesByName: () => resources, getEntriesByType: type => type === 'navigation' ? navigation : []},
    location: {origin, search: '?http=' + origin + '&loop=http://127.0.0.1:4321&leg=control'},
    XMLHttpRequest: Request,
    fetch: () => failed ? Promise.reject(Error('fetch')) : Promise.resolve({text: () => 'p0 data'}),
  });
  if (interrupt) {
    assert.throws(run, /stopped/);
    assert.deepStrictEqual(Array.from(window.p0.launched), interrupt === 'script' ? [] : ['script']);
    const evidence = JSON.parse(JSON.stringify(window.p0));
    assert.strictEqual(evidence.settled, 0);
    assert.deepStrictEqual(evidence.setupError, {
      operation: interrupt === 'script' ? 'script' : 'frame', name: 'Error', message: 'stopped',
    });
    return;
  }
  run();
  const seen = window.p0;
  if (failed) {
    assert.deepStrictEqual(JSON.parse(JSON.stringify(seen.setupError)),
      {operation: 'xhr.open', name: 'Error', message: 'open'});
  } else assert.strictEqual(seen.setupError, null);
  const launches = ['script', 'frame', 'loopback', 'image', 'fetch'];
  if (!failed) launches.push('xhr');
  assert.deepStrictEqual(Array.from(seen.launched), launches);
  assert.strictEqual(seen.turnMs, null);
  assert.strictEqual(seen.parserTail, false);
  assert.strictEqual(seen.domReady, false);
  assert.strictEqual(seen.responseEnd, null);
  navigation = [{responseEnd: 0}];
  assert.strictEqual(seen.responseEnd, 0);
  vm.runInNewContext(html.split('<script>')[2].split('</script>')[0], {window});
  assert.strictEqual(seen.parserTail, true);
  assert.strictEqual(seen.domReady, false);
  navigation[0].responseEnd = 5003.5;
  assert.strictEqual(JSON.parse(JSON.stringify(seen)).responseEnd, 5003.5);
  dom();
  assert.strictEqual(seen.domReady, true);
  assert.strictEqual(seen.settled, failed ? 1 : 0);
  document.readyState = 'interactive';
  now += 1;
  tick();
  assert.strictEqual(seen.turnMs, 1);
  assert.strictEqual(JSON.parse(JSON.stringify(seen)).readyState, 'interactive');
  now -= 1;
  assert.strictEqual(seen.startedMs, 5003);
  now += 10;
  const [script, frame, loopback, image] = elements;
  frame.isConnected = true;
  frame.contentDocument = {URL: 'about:blank', readyState: 'complete'};
  document.readyState = 'complete';
  const status = () => JSON.parse(JSON.stringify(seen)).frameStatus;
  assert.deepStrictEqual(status(), {src: origin + '/p0/frame.html?leg=control', connected: true,
    documentURL: 'about:blank', readyState: 'complete', entries: 0, parentLoaded: false});
  parentLoad();
  assert.strictEqual(status().parentLoaded, true);
  assert.strictEqual(seen.timing.frame, null);
  resources = [{}];
  frame.contentDocument = null;  // Cross-origin child.
  assert.strictEqual(status().documentURL, null);
  assert.strictEqual(status().entries, 1);
  script.onload();
  script.onerror();
  frame.onload();
  loopback.onerror();
  if (!failed) { xhr.responseText = 'p0 data'; xhr.onload(); xhr.onloadend(); }
  await new Promise(resolve => setImmediate(resolve));
  assert.strictEqual(seen.settled, 5);
  assert.strictEqual(seen.timing.image, null);
  const early = JSON.parse(JSON.stringify(seen));
  assert.strictEqual(early.observedMs, 10);
  assert.strictEqual(early.timing.image, null);
  assert.strictEqual(seen.timing.script.event, 'load');
  assert.strictEqual(seen.timing.script.ms, 10);
  assert.strictEqual(seen.timing.loopback.event, 'error');
  assert.strictEqual(seen.timing.fetch.event, failed ? 'error' : 'response');
  assert.strictEqual(seen.timing.xhr.event, failed ? 'throw' : 'loadend');
  assert.strictEqual(seen.xhr, !failed);
  assert.strictEqual(seen.fetch, !failed);
  assert.strictEqual(seen.script, false);
  assert.strictEqual(seen.frame, false);
  now += 4000;
  image.onerror();
  assert.strictEqual(seen.settled, 6);
  assert.strictEqual(seen.timing.image.ms, 4010);
  assert.strictEqual(JSON.parse(JSON.stringify(seen)).observedMs, 4010);
}
exercise(false).then(() => exercise(true))
  .then(() => exercise(false, 'script'))
  .then(() => exercise(false, 'iframe'))
  .then(() => console.log('P0 timing OK')).catch(error => {
  console.error(error);
  process.exitCode = 1;
});
