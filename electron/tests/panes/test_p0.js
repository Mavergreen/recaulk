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
async function exercise(failed) {
  let now = 5003, xhr;
  const elements = [], window = {addEventListener() {}};
  const document = {
    createElement: () => ({addEventListener() {}}),
    body: {appendChild: e => elements.push(e)},
  };
  class Request {
    constructor() { xhr = this; }
    open() { if (failed) throw Error('open'); }
    send() {}
  }
  vm.runInNewContext(source, {
    document, window, performance: {now: () => now},
    location: {origin, search: '?http=' + origin + '&loop=http://127.0.0.1:4321&leg=control'},
    XMLHttpRequest: Request,
    fetch: () => failed ? Promise.reject(Error('fetch')) : Promise.resolve({text: () => 'p0 data'}),
  });
  const seen = window.p0;
  assert.strictEqual(seen.startedMs, 5003);
  now += 10;
  const [script, frame, loopback, image] = elements;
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
exercise(false).then(() => exercise(true)).then(() => console.log('P0 timing OK')).catch(error => {
  console.error(error);
  process.exitCode = 1;
});
