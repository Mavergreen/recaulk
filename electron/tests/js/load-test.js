'use strict';
// spec: electron/runtime/js/electron/browser-window.js -- which event settles the promise of loadURL, and how; the host is a
//       stand-in that writes down what it is sent. Each load has a number, which its one end carries (EHEngine.h
//       loadURL:number:); the number is 0 for a load that the page began.
//
// What Electron does is read in its lib/browser/api/web-contents.ts at v44.12.2, _awaitNextLoad and loadURL. UNVERIFIED: no
// genuine run has been asked yet.
//   - The error is `ERR_ABORTED (-3) loading 'url'`, with errno -3, code 'ERR_ABORTED' and url.
//   - A load that another replaces rejects with ERR_ABORTED, and one whose window goes with ERR_FAILED (-2).
//   - The promise has a handler of Electron's own, so an app that ignores it hears of no unhandled rejection.
const assert = require('assert');
const { EventEmitter } = require('events');
const { createBrowserWindow } = require('../../runtime/js/electron/browser-window.js');

const A = 'http://unit.invalid/a';
const B = 'http://unit.invalid/b';

function start() {
  const channel = new EventEmitter();
  const sent = [];
  channel.post = (method, payload) => { sent.push([method, payload]); };
  channel.callSync = () => null;
  channel.call = () => Promise.resolve(null);
  const { BrowserWindow } = createBrowserWindow({ channel, session: null });
  const window = new BrowserWindow({});
  const heard = [];
  window.on('ready-to-show', () => heard.push('ready-to-show'));
  window.on('closed', () => heard.push('closed'));
  window.webContents.on('did-fail-load', (event, code, text, url) => heard.push(`failed ${code} ${text} ${url}`));
  return {
    window, heard, sent,
    host: (name, payload) => channel.emit('event', `window.${name}`, { windowId: window.id, ...payload }),
    // How the load stands, once every promise that can run has
    load: (url) => {
      const load = { state: 'pending' };
      const promise = window.loadURL(url);
      load.id = sent[sent.length - 1][1].loadId;
      promise.then(() => { load.state = 'resolved'; }, (error) => { load.state = 'rejected'; load.error = error; });
      return load;
    },
  };
}
const settled = () => new Promise((resolve) => setImmediate(resolve));
async function is(load, state) { await settled(); assert.strictEqual(load.state, state, load.error && load.error.message); }
async function rejected(load, name, number, url) {
  await is(load, 'rejected');
  const { message, errno, code } = load.error;
  assert.deepStrictEqual({ message, errno, code, url: load.error.url },
    { message: `${name} (${number}) loading '${url}'`, errno: number, code: name, url });
}

const cases = {
  async 'its own end resolves it'() {
    const { host, load, heard } = start();
    const a = load(A);
    host('didStartLoading');
    await is(a, 'pending');
    host('didFinishLoad', { loadId: a.id, url: A });
    await is(a, 'resolved');
    assert.deepStrictEqual(heard, ['ready-to-show']);
  },
  async "the page's own loads leave it pending"() {
    const { host, load } = start();
    const a = load(A);
    host('didFinishLoad', { loadId: 0, url: B });
    await is(a, 'pending');
    host('didFailLoad', { loadId: 0, url: B, errorCode: -1004, errorDescription: 'no' });
    await is(a, 'pending');
    host('didNavigateInPage', { url: `${B}#x` });
    await is(a, 'pending');
    host('didFinishLoad', { loadId: a.id, url: A });
    await is(a, 'resolved');
  },
  async 'an event without a number settles it, as it always has'() {
    const { host, load } = start();
    const a = load(A);
    host('didFailLoad', { url: A, errorCode: -999, errorDescription: 'cancelled' });
    await is(a, 'pending');
    host('didFinishLoad', { url: A });
    await is(a, 'resolved');
    const b = load(B);
    host('didFailLoad', { url: B, errorCode: -1004, errorDescription: 'could not connect' });
    await is(b, 'rejected');
    assert.deepStrictEqual([b.error.message, b.error.code, b.error.errno], ['could not connect', -1004, -1004]);
  },
  async 'another loadURL aborts it, and only its own end settles the other'() {
    const { host, load, heard } = start();
    const a = load(A), b = load(B);
    await rejected(a, 'ERR_ABORTED', -3, B);
    host('didFailLoad', { loadId: a.id, url: A, errorCode: -999, errorDescription: 'cancelled' });
    await is(b, 'pending');
    host('didFinishLoad', { loadId: a.id, url: A });   // no engine does both; neither is b's
    await is(b, 'pending');
    assert.strictEqual(heard[0], `failed -3 ERR_ABORTED ${A}`);
    host('didFinishLoad', { loadId: b.id, url: B });
    await is(b, 'resolved');
  },
  async 'a cancellation aborts it'() {
    const { host, load, heard } = start();
    const a = load(A);
    host('didFailLoad', { loadId: a.id, url: A, errorCode: -999, errorDescription: 'cancelled' });
    await rejected(a, 'ERR_ABORTED', -3, A);
    assert.deepStrictEqual(heard, [`failed -3 ERR_ABORTED ${A}`]);
  },
  async 'an address that is none'() {
    const { window, host, load, heard } = start();
    const bad = load('http://a b/');
    host('didFailLoad', { loadId: bad.id, url: 'http://a b/', errorCode: -1000, errorDescription: 'bad URL' });
    await rejected(bad, 'ERR_INVALID_URL', -300, 'http://a b/');
    assert.deepStrictEqual(heard, ["failed -300 ERR_INVALID_URL http://a b/"]);
    assert.strictEqual(window.webContents.isLoading(), true);   // no page has finished here yet
  },
  async 'another failure keeps its code'() {
    const { window, host, load, heard } = start();
    const a = load(A);
    host('didFailLoad', { loadId: a.id, url: A, errorCode: -1004, errorDescription: 'could not connect' });
    await is(a, 'rejected');
    assert.deepStrictEqual([a.error.message, a.error.code, a.error.errno], ['could not connect', -1004, -1004]);
    assert.deepStrictEqual(heard, [`failed -1004 could not connect ${A}`]);
  },
  // spec: electron/runtime/host/EHEngine.h -- only didCommitURL: says that the page has been replaced
  async 'a load that ends before its page came leaves the one that is there'() {
    const { window, host, load } = start();
    const { webContents } = window;
    const a = load(A);
    host('didStartLoading'); host('didNavigate', { url: A });
    assert.strictEqual(webContents.isLoading(), true);
    host('didFinishLoad', { loadId: a.id, url: A });
    for (const errorCode of [-999, -1004]) {
      const b = load(B);
      host('didStartLoading');
      assert.strictEqual(webContents.isLoading(), true);
      host('didFailLoad', { loadId: b.id, url: B, errorCode, errorDescription: 'no' });
      assert.strictEqual(webContents.isLoading(), false, String(errorCode));
      // stopped, it is at the old address again; one that failed can be asked for again by its own
      assert.strictEqual(webContents.getURL(), errorCode === -999 ? A : B);
    }
    // A link that became a download, and two in a row, of which the first one's end comes late
    host('didStartLoading');
    host('didFailLoad', { loadId: 0, url: B, errorCode: 102, errorDescription: 'interrupted' });
    assert.strictEqual(webContents.isLoading(), false);
    host('didStartLoading'); host('didStartLoading');
    host('didFailLoad', { loadId: 0, url: B, errorCode: -999, errorDescription: 'cancelled' });
    assert.strictEqual(webContents.isLoading(), true);
    host('didFinishLoad', { loadId: 0, url: B });
    assert.strictEqual(webContents.isLoading(), false);
    // One whose page came and didn't finish has replaced it
    const c = load(A);
    host('didStartLoading'); host('didNavigate', { url: A });
    host('didFailLoad', { loadId: c.id, url: A, errorCode: -999, errorDescription: 'cancelled' });
    assert.strictEqual(webContents.isLoading(), true);
  },
  async 'a place in the page resolves it, and the page is as loaded as it was'() {
    const { window, host, load } = start();
    const a = load(A);
    host('didStartLoading');
    host('didFinishLoad', { loadId: a.id, url: A });
    assert.strictEqual(window.webContents.isLoading(), false);
    const place = load(`${A}#x`);
    host('didNavigateInPage', { loadId: place.id, url: `${A}#x` });
    await is(place, 'resolved');
    assert.strictEqual(window.webContents.isLoading(), false);
    const bad = load('http://a b/');
    host('didFailLoad', { loadId: bad.id, url: 'http://a b/', errorCode: -1000, errorDescription: 'bad URL' });
    assert.strictEqual(window.webContents.isLoading(), false);
  },
  async "the window's closing fails it, and it is never ready to show"() {
    const { host, load, heard } = start();
    const a = load(A);
    host('closed');
    await rejected(a, 'ERR_FAILED', -2, A);
    host('didFinishLoad', { loadId: a.id, url: A });
    assert.deepStrictEqual(heard, ['closed']);
  },
  async 'so does destroy()'() {
    const { window, load } = start();
    const a = load(A);
    window.destroy();
    await rejected(a, 'ERR_FAILED', -2, A);
  },
  async 'a window that has gone loads nothing, and says so'() {
    for (const go of [({ window }) => window.destroy(), ({ host }) => host('closed')]) {
      const all = start();
      go(all);
      all.sent.length = 0;
      for (const what of [all.window, all.window.webContents])
        await assert.rejects(Promise.race([what.loadURL(A), settled().then(() => 'pending')]), { message: 'Object has been destroyed' });
      assert.deepStrictEqual(all.sent, []);
    }
  },
  async 'an app that ignores the promise hears nothing'() {
    const { window, host, sent } = start();
    const unhandled = [];
    const listen = (error) => unhandled.push(error.message);
    process.on('unhandledRejection', listen);
    window.loadURL(A);
    window.loadURL(B);
    const gone = start().window;
    gone.destroy();
    gone.loadURL(A);
    host('didFailLoad', { loadId: sent[sent.length - 1][1].loadId, url: B, errorCode: -1004, errorDescription: 'no' });
    await settled();
    await settled();
    process.removeListener('unhandledRejection', listen);
    assert.deepStrictEqual(unhandled, []);
  },
};

(async () => {
  let failed = 0;
  for (const [name, run] of Object.entries(cases)) {
    try { await run(); } catch (error) { failed++; console.error(`FAIL: ${name}: ${error.message}`); }
  }
  if (failed) process.exit(1);
  console.log(`load OK (${Object.keys(cases).length} cases)`);
})();
