'use strict';
// spec: electron/runtime/js/electron/browser-window.js -- which event settles the promise of loadURL, and how; the host is a
//       stand-in that writes down what it is sent. Each load has a number, which its one end carries (EHEngine.h
//       loadURL:number:); the number is 0 for a load that the page began.
//
// GENUINE: what Electron 28.3.3 and 44.12.2 did, alike, in GitHub run 51949593053 (questions.loads.notes; the pages are
// electron/tests/stage2/fixtures/more/slow.js on electron-s2-fixtures). Each case of it here has its name there. `its` is the
// first loadURL's promise, `other` that of the second.
//   - The error is `ERR_ABORTED (-3) loading 'url'`, with errno -3, code 'ERR_ABORTED' and url.
//   - A load that another replaces rejects with ERR_ABORTED and the other's address; one that is stopped before its page came,
//     or whose window goes, with ERR_FAILED (-2) and its own.
// Not as there: did-start-navigation, which this runtime doesn't have; and the two at
// DIFFERS. UNVERIFIED, by its source alone: the promise has a handler of Electron's own, so an app that ignores it hears of no
// unhandled rejection; and a load that becomes a download ends as a stopped one.
const assert = require('assert');
for (const name of Object.keys(process.env)) if (name.startsWith('EH_')) delete process.env[name];   // this shell's app may be a converted one
const { EventEmitter } = require('events');
const { createBrowserWindow } = require('../../runtime/js/electron/browser-window.js');

const A = 'http://unit.invalid/a';
const B = 'http://unit.invalid/b';

function start() {
  const channel = new EventEmitter();
  const sent = [];
  channel.post = (method, payload) => { sent.push([method, payload]); };
  const answers = { 'window.create': {} };
  channel.callSync = (method) => answers[method] || null;
  channel.call = () => Promise.resolve(null);
  const { BrowserWindow } = createBrowserWindow({ channel, session: null, applySessionSettings() {}, windowClosed() {} });
  const window = new BrowserWindow({});
  const heard = [];
  window.on('ready-to-show', () => heard.push('ready-to-show'));
  window.on('closed', () => heard.push('closed'));
  window.webContents.on('did-fail-load', (event, code, text, url, main) => heard.push(`failed ${code} ${text} ${url}${main === true ? '' : ' ' + main}`));
  // As the genuine record lists them
  const events = [];
  for (const name of ['did-start-loading', 'did-navigate', 'did-navigate-in-page', 'did-fail-provisional-load', 'did-fail-load', 'did-finish-load', 'did-stop-loading'])
    window.webContents.emit = ((emit) => function (event, ...args) {
      if (event === name) events.push([name.slice(4), ...args.slice(1).filter((each) => !(name === 'did-navigate' && each !== args[1]) && each !== 0)]);
      return emit.call(this, event, ...args);
    })(window.webContents.emit);
  return {
    window, heard, sent, events, answers,
    host: (name, payload) => channel.emit('event', `window.${name}`, { windowId: window.id, ...payload }),
    // How the load stands, once every promise that can run has
    load: (url, begin = () => window.loadURL(url)) => {
      const load = { state: 'pending' };
      const promise = begin();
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

const SLOW = 'http://unit.invalid/slow', QUICK = 'http://unit.invalid/quick', FIRST = `${QUICK}?first`;
const MOVES = 'http://unit.invalid/moves', UNFINISHED = 'http://unit.invalid/unfinished';
const STARTS = ['start-loading'], FINISHES = ['finish-load'], STOPS = ['stop-loading'];
const CANCELLED = { errorCode: -999, errorDescription: 'cancelled' };
function starts(host, loadId, url) { host('willNavigate', { url }); host('didStartLoading', { loadId }); }
function arrives(host, load, url) {
  starts(host, load.id, url);
  host('didNavigate', { url });
  host('didFinishLoad', { loadId: load.id, url });
}
function page() {
  const all = start();
  arrives(all.host, all.load(FIRST), FIRST);
  all.events.length = all.heard.length = 0;
  return all;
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
    await rejected(b, 'ERR_CONNECTION_REFUSED', -102, B);
  },
  async 'another loadURL aborts it, and only its own end settles the other'() {
    const { host, load } = start();
    const a = load(A), b = load(B);
    await rejected(a, 'ERR_ABORTED', -3, B);
    host('didFailLoad', { loadId: a.id, url: A, errorCode: -999, errorDescription: 'cancelled' });
    await is(b, 'pending');
    host('didFinishLoad', { loadId: a.id, url: A });   // no engine does both; neither is b's
    await is(b, 'pending');
    host('didFinishLoad', { loadId: b.id, url: B });
    await is(b, 'resolved');
  },
  async 'a failure that has no name of Electron\'s here keeps its code'() {
    const { host, load, heard } = start();
    const a = load(A);
    host('didStartLoading', { loadId: a.id });
    host('didFailLoad', { loadId: a.id, url: A, errorCode: -1005, errorDescription: 'connection lost' });
    await is(a, 'rejected');
    assert.deepStrictEqual([a.error.message, a.error.code, a.error.errno, a.error.url], ['connection lost', -1005, -1005, A]);
    assert.deepStrictEqual(heard, [`failed -1005 connection lost ${A}`]);
  },
  // spec: electron/runtime/host/EHEngine.h -- only didCommitURL: says that the page has been replaced
  async 'a load that ends before its page came leaves the one that is there'() {
    const { window, host, load } = start();
    const { webContents } = window;
    const a = load(A);
    host('didStartLoading', { loadId: a.id }); host('didNavigate', { url: A });
    assert.strictEqual(webContents.isLoading(), true);
    host('didFinishLoad', { loadId: a.id, url: A });
    for (const errorCode of [-999, -1004]) {
      const b = load(B);
      host('didStartLoading', { loadId: b.id });
      assert.strictEqual(webContents.isLoading(), true);
      if (errorCode === -999) webContents.stop();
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
    host('didStartLoading', { loadId: c.id }); host('didNavigate', { url: A });
    host('didFailLoad', { loadId: c.id, url: A, errorCode: -999, errorDescription: 'cancelled' });
    assert.strictEqual(webContents.isLoading(), false);
    assert.strictEqual(webContents.getURL(), A);
  },
  async 'a place in the page resolves it, and the page is as loaded as it was'() {
    const { window, host, load } = start();
    const a = load(A);
    host('didStartLoading', { loadId: a.id });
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
  // --- GENUINE. page: one that is there. The engine's events are WebKit1's, whose cancellations come before the next start; where
  // EHEngine.h allows the other order too, both are asked.

  async "nothing in its way"() {
    const { host, load, events } = start();
    const its = load(SLOW);
    arrives(host, its, SLOW);
    await is(its, 'resolved');
    assert.deepStrictEqual(events, [STARTS, ['navigate', SLOW], FINISHES, STOPS]);
  },
  async 'a page that is missing'() {      // for the engine it is a page like others
    const { window, host, load } = start();
    const told = [];
    for (const name of ['did-frame-navigate', 'did-navigate']) window.webContents.on(name, (event, ...rest) => told.push([name, ...rest]));
    const its = load(A);
    starts(host, its.id, A);
    host('didNavigate', { url: A, status: 404 });
    host('didFinishLoad', { loadId: its.id, url: A });
    await is(its, 'resolved');
    // The order is first-message's, in run 52016099374
    assert.deepStrictEqual(told, [['did-frame-navigate', A, 404, 'Not Found', true, 0], ['did-navigate', A, 404, 'Not Found']]);
    for (const [status, ...says] of [[200, 200, 'OK'], [undefined, 200, 'OK'], [299, 299, '']]) {
      host('didNavigate', { url: B, status });
      assert.deepStrictEqual(told.pop(), ['did-navigate', B, ...says]);
    }
  },
  async 'a page whose script moves on'() {        // and owes nothing: the engine finishes it
    for (const late of [false, true]) {
      const { host, load, events, heard } = start();
      const its = load(MOVES);
      const ends = () => host('didFinishLoad', { loadId: its.id, url: MOVES });
      starts(host, its.id, MOVES);
      host('didNavigate', { url: MOVES });
      if (!late) { ends(); assert.deepStrictEqual(events.pop(), STOPS); }   // Electron doesn't stop in between; we can't know what comes
      host('willNavigate', { url: QUICK });
      host('didStartLoading');
      if (!late) assert.deepStrictEqual(events.pop(), STARTS);
      if (late) ends();
      // to a slow one: it has resolved, and nothing more is told
      await is(its, 'resolved');
      assert.deepStrictEqual(events, [STARTS, ['navigate', MOVES], FINISHES]);
      host('didNavigate', { url: QUICK });
      host('didFinishLoad', { loadId: 0, url: QUICK });
      assert.deepStrictEqual(events.slice(3), [['navigate', QUICK], FINISHES, STOPS]);
      assert.deepStrictEqual(heard, ['ready-to-show']);
    }
  },
  async 'a page whose script moves to a fragment'() {
    const { host, load, events } = start();
    const its = load(MOVES);
    starts(host, its.id, MOVES);
    host('didNavigate', { url: MOVES });
    host('willNavigate', { url: `${MOVES}#itself` });
    host('didNavigateInPage', { url: `${MOVES}#itself` });
    await is(its, 'pending');
    host('didFinishLoad', { loadId: its.id, url: `${MOVES}#itself` });
    await is(its, 'resolved');
    assert.deepStrictEqual(events, [STARTS, ['navigate', MOVES], ['navigate-in-page', `${MOVES}#itself`, true], FINISHES, STOPS]);
  },
  async 'an address that is none'() {
    for (const over of [false, true]) {
      const { window, host, load, events } = over ? page() : start();
      const its = load('http://a b/');
      host('didFailLoad', { loadId: its.id, url: 'http://a b/', errorCode: -1000, errorDescription: 'bad URL' });
      await rejected(its, 'ERR_INVALID_URL', -300, '');
      // A listener that comes now must not hear of the page that is there, as one that comes after its end does
      let late = 0;
      window.webContents.on('did-finish-load', () => late++);
      await settled();
      assert.strictEqual(late, 0);
      assert.deepStrictEqual(events, [['fail-load', -300, 'ERR_INVALID_URL', '', true]]);
      assert.strictEqual(window.webContents.isLoading(), false);
      assert.strictEqual(window.webContents.getURL(), over ? FIRST : 'http://a b/');
    }
  },
  async 'loadURL, loadURL in the same turn, of the same address, loadFile, over a page'() {
    for (const begin of [start, page]) for (const url of [QUICK, SLOW, 'file:///pages/here.html']) for (const started of [true, false]) {
      const { window, host, load, events } = begin();
      const its = load(SLOW);
      if (started) starts(host, its.id, SLOW);
      const other = load(url, url.startsWith('file:') ? () => window.loadFile('/pages/here.html') : undefined);
      host('willNavigate', { url });
      host('didFailLoad', { loadId: its.id, url: SLOW, ...CANCELLED });
      arrives(host, other, url);
      await rejected(its, 'ERR_ABORTED', -3, url);
      await is(other, 'resolved');
      assert.deepStrictEqual(events, [STARTS, ['navigate', url], FINISHES, STOPS]);
    }
  },
  async 'loadURL, once its document is there'() {
    for (const late of [false, true]) {
      const { host, load, events } = start();
      const its = load(UNFINISHED);
      starts(host, its.id, UNFINISHED);
      host('didNavigate', { url: UNFINISHED });
      const other = load(QUICK);
      host('willNavigate', { url: QUICK });
      if (late) host('didStartLoading', { loadId: other.id });
      host('didFailLoad', { loadId: its.id, url: UNFINISHED, ...CANCELLED });
      if (!late) host('didStartLoading', { loadId: other.id });
      host('didNavigate', { url: QUICK });
      host('didFinishLoad', { loadId: other.id, url: QUICK });
      await rejected(its, 'ERR_ABORTED', -3, QUICK);
      // DIFFERS: there the second one rejects with the first one's failure, though its page comes
      await is(other, 'resolved');
      const failed = ['fail-load', -3, '', UNFINISHED, true];
      assert.deepStrictEqual(events, [STARTS, ['navigate', UNFINISHED], failed, ['navigate', QUICK], FINISHES, STOPS]);
    }
  },
  async 'a queued replay cannot satisfy the next load or call a removed listener'() {
    for (const next of ['none', 'reload', 'load', 'already arrived', 'removed']) {
      const { window, host, load } = page();
      const wc = window.webContents;
      let once = 0, ongoing = 0;
      const count = () => { ongoing++; };
      wc.once('did-finish-load', () => { once++; });
      wc.on('did-finish-load', count);
      if (next === 'removed') {
        wc.removeListener('did-finish-load', count);
        wc.removeAllListeners('did-finish-load');
      }
      if (next === 'reload') wc.reload();
      const other = next === 'load' && load(QUICK);
      if (next === 'already arrived') arrives(host, load(QUICK), QUICK);
      await settled();
      const expected = ['none', 'already arrived'].includes(next) ? 1 : 0;
      assert.deepStrictEqual([once, ongoing], [expected, expected], next);
      if (other || next === 'reload') {
        arrives(host, other || { id: 0 }, other ? QUICK : FIRST);
        await settled();
        assert.deepStrictEqual([once, ongoing], [1, 1], next);
      }
    }
  },
  async 'a late listener can still hear a page that refused an idle reload'() {
    const { window, host } = page();
    window.webContents.reload();
    host('pagePreventsUnload', { requestId: 1 });
    let heard = 0;
    window.webContents.once('did-finish-load', () => { heard++; });
    await settled();
    assert.strictEqual(heard, 1);
  },
  async 'replay counts live registrations of the same callback'() {
    for (const copies of [1, 2]) {
      const { window: { webContents: wc } } = page();
      let heard = 0;
      const count = () => { heard++; };
      wc.on('did-finish-load', count);
      wc.off('did-finish-load', count);
      for (let i = 0; i < copies; i++) wc.on('did-finish-load', count);
      await settled();
      assert.strictEqual(heard, copies);
      wc.on('did-finish-load', count);
      wc.off('did-finish-load', count);
      await settled();
      assert.strictEqual(heard, copies);
    }
  },
  async 'reload, over a page'() {
    for (const reload of ['reload', 'reloadIgnoringCache', 'forcefullyCrashRenderer']) {
      const { window, host, load, events } = page();
      const its = load(SLOW);
      starts(host, its.id, SLOW);
      if (window.webContents[reload]) window.webContents[reload](); else window.webContents.reload();
      host('willNavigate', { url: FIRST });
      host('didFailLoad', { loadId: its.id, url: SLOW, ...CANCELLED });
      host('didStartLoading');
      host('didNavigate', { url: FIRST });
      host('didFinishLoad', { loadId: 0, url: FIRST });
      await rejected(its, 'ERR_ABORTED', -3, FIRST);
      assert.deepStrictEqual(events, [STARTS, ['navigate', FIRST], FINISHES, STOPS]);
    }
    // Asked for before the start of the load is told; and one that is refused, or stopped, ends what was under way
    for (const then of ['starts', 'nothing', 'stop', 'another load']) {
      const { window, host, load, events } = page();
      const its = load(SLOW);
      window.webContents.reload();
      starts(host, its.id, SLOW);
      host('willNavigate', { url: FIRST });
      if (then === 'stop') window.webContents.stop();
      const other = then === 'another load' && load(QUICK);
      host('didFailLoad', { loadId: its.id, url: SLOW, ...CANCELLED });
      if (then === 'starts') host('didStartLoading');
      if (other) arrives(host, other, QUICK);
      const ended = then === 'stop' || !!other;
      assert.strictEqual(window.webContents.isLoading(), !ended, then);
      await new Promise((resolve) => setTimeout(resolve, 300));
      assert.strictEqual(window.webContents.isLoading(), then === 'starts', then);
      assert.deepStrictEqual(events, [STARTS, ...(other ? [['navigate', QUICK], FINISHES] : []), ...(then === 'starts' ? [] : [STOPS])], then);
    }
    // Nothing was under way
    const { window, host, events } = page();
    window.webContents.reload();
    starts(host, 0, FIRST);
    host('didFailLoad', { loadId: 0, url: FIRST, errorCode: -1005, errorDescription: 'connection lost' });
    assert.strictEqual(events.at(-1)[0], 'stop-loading');
  },
  async 'reload, over no page'() {
    const { window, host, load } = start();
    const its = load(SLOW);
    starts(host, its.id, SLOW);
    window.webContents.reload();
    await rejected(its, 'ERR_ABORTED', -3, SLOW);
    host('didNavigate', { url: SLOW });      // there is nothing to reload: the first load goes on
    host('didFinishLoad', { loadId: its.id, url: SLOW });
    assert.strictEqual(window.webContents.isLoading(), false);
  },
  async 'stop'() {
    const { window, host, load, events } = page();
    const its = load(SLOW);
    starts(host, its.id, SLOW);
    window.webContents.stop();
    host('didFailLoad', { loadId: its.id, url: SLOW, ...CANCELLED });
    await rejected(its, 'ERR_FAILED', -2, SLOW);
    assert.deepStrictEqual(events, [STARTS, STOPS]);
    assert.strictEqual(window.webContents.isLoading(), false);
  },
  async 'stop, once its document is there'() {
    for (const asked of [null, QUICK]) {      // also if the page was about to go elsewhere
      const { window, host, load, events } = start();
      const its = load(UNFINISHED);
      starts(host, its.id, UNFINISHED);
      host('didNavigate', { url: UNFINISHED });
      if (asked) host('willNavigate', { url: asked });
      window.webContents.stop();
      host('didFailLoad', { loadId: its.id, url: UNFINISHED, ...CANCELLED });
      await rejected(its, '', -3, UNFINISHED);
      assert.deepStrictEqual(events, [STARTS, ['navigate', UNFINISHED], ['fail-load', -3, '', UNFINISHED, true], STOPS]);
    }
  },
  async 'a fragment of the page that is there, and only a fragment'() {
    for (const over of [true, false]) {
      const { host, load, events } = page();
      const its = over && load(SLOW);
      if (over) starts(host, its.id, SLOW);
      const other = load(`${FIRST}#part`);
      if (over) host('didFailLoad', { loadId: its.id, url: SLOW, ...CANCELLED });
      host('didNavigateInPage', { loadId: other.id, url: `${FIRST}#part` });
      if (over) await rejected(its, 'ERR_FAILED', -2, SLOW);
      await is(other, 'resolved');
      assert.deepStrictEqual(events, [STARTS, ['navigate-in-page', `${FIRST}#part`, true], STOPS]);
    }
  },
  async 'the page goes itself'() {
    for (const order of ['cut short before the question', 'before the start', 'after']) {
      const { host, load, events } = page();
      const its = load(SLOW);
      const ends = () => host('didFailLoad', { loadId: its.id, url: SLOW, ...CANCELLED });
      starts(host, its.id, SLOW);
      if (order === 'cut short before the question') { ends(); await is(its, 'pending'); }
      host('willNavigate', { url: QUICK });
      if (order === 'before the start') ends();
      host('didStartLoading');
      if (order === 'after') ends();
      await rejected(its, 'ERR_ABORTED', -3, QUICK);
      host('didNavigate', { url: QUICK });
      host('didFinishLoad', { loadId: 0, url: QUICK });
      assert.deepStrictEqual(events, [STARTS, ['navigate', QUICK], FINISHES, STOPS]);
    }
  },
  // DIFFERS: WebKit1 ends the load for that (engine_webkit1.m page_goes_elsewhere), so there it rejects. This is an engine that doesn't.
  async 'the page goes to a fragment'() {
    {
      const { window, host, load, events } = page();
      const its = load(SLOW);
      starts(host, its.id, SLOW);
      host('willNavigate', { url: `${FIRST}#itself` });
      host('didFailLoad', { loadId: its.id, url: SLOW, ...CANCELLED });
      host('didNavigateInPage', { url: `${FIRST}#itself` });
      await rejected(its, 'ERR_ABORTED', -3, `${FIRST}#itself`);
      assert.strictEqual(window.webContents.isLoading(), false);
      assert.deepStrictEqual(events, [STARTS, STOPS, ['navigate-in-page', `${FIRST}#itself`, true]]);
    }
    const { host, load } = page();
    const its = load(SLOW);
    starts(host, its.id, SLOW);
    host('willNavigate', { url: `${FIRST}#itself` });
    host('didNavigateInPage', { url: `${FIRST}#itself` });
    await is(its, 'pending');
    host('didNavigate', { url: SLOW });
    host('didFinishLoad', { loadId: its.id, url: SLOW });
    await is(its, 'resolved');
  },
  async 'no answer from the server'() {
    const { window, host, load, events, heard } = start();
    const its = load(A);
    starts(host, its.id, A);
    host('didFailLoad', { loadId: its.id, url: A, errorCode: -1004, errorDescription: 'Could not connect to the server.' });
    await rejected(its, 'ERR_CONNECTION_REFUSED', -102, A);
    const failure = [-102, 'ERR_CONNECTION_REFUSED', A, true];
    assert.deepStrictEqual(events, [STARTS, ['fail-provisional-load', ...failure], ['fail-load', ...failure], FINISHES, STOPS]);
    assert.strictEqual(window.webContents.isLoading(), false);
    assert.strictEqual(heard.length, 1);
  },
  // GENUINE for an image, run 52016099374, moves-on. For an ordinary script it resolves there; the engine doesn't tell which it is
  async 'a page that waits for something, and moves on'() {
    for (const late of [false, true]) {
      const { host, load, events } = start();
      const its = load(UNFINISHED);
      const ends = () => host('didFailLoad', { loadId: its.id, url: UNFINISHED, ...CANCELLED });
      starts(host, its.id, UNFINISHED);
      host('didNavigate', { url: UNFINISHED });
      host('willNavigate', { url: QUICK });
      if (!late) ends();
      host('didStartLoading');
      if (late) ends();
      await rejected(its, 'ERR_ABORTED', -3, QUICK);
      host('didNavigate', { url: QUICK });
      host('didFinishLoad', { loadId: 0, url: QUICK });
      assert.deepStrictEqual(events, [STARTS, ['navigate', UNFINISHED], ['fail-load', -3, '', UNFINISHED, true], ['navigate', QUICK], FINISHES, STOPS]);
    }
  },
  // GENUINE, run 52016099374, `unloads`: loadURL after a gesture, whether or not the app listens. The error is each release's
  async 'a page that stays when the app loads another'() {
    const { electron } = process.versions;
    try {
      for (const [release, name, number] of [['28.3.3', 'ERR_FAILED', -2], ['39.2.3', 'ERR_FAILED', -2], ['39.2.4', 'ERR_ABORTED', -3],
        ['40.0.0', 'ERR_ABORTED', -3], ['44.12.2', 'ERR_ABORTED', -3]]) {
        process.versions.electron = release;
        const { window, host, load, events } = page();
        const its = load(QUICK);
        host('willNavigate', { url: QUICK });
        host('didFailLoad', { loadId: its.id, url: QUICK, ...CANCELLED });
        await is(its, 'pending');
        await new Promise((resolve) => setTimeout(resolve, 300));
        await rejected(its, name, number, QUICK);
        assert.deepStrictEqual(events, number === -3 ? [['fail-load', -3, 'ERR_ABORTED', QUICK, true]] : [], release);
        assert.deepStrictEqual([window.webContents.getURL(), window.webContents.isLoading()], [FIRST, false]);
      }
      // One that had started, or an address that is no page: not the page's doing
      for (const url of [SLOW, 'javascript:0']) {
        const { host, load, events } = page();
        const its = load(url);
        if (url === SLOW) starts(host, its.id, url);
        host('didFailLoad', { loadId: its.id, url, ...CANCELLED });
        await new Promise((resolve) => setTimeout(resolve, 300));
        await rejected(its, 'ERR_FAILED', -2, url);
        assert.deepStrictEqual(events, url === SLOW ? [STARTS, STOPS] : []);
      }
    } finally { process.versions.electron = electron; }
  },
  // GENUINE, run 52016099374, `moves-on`: dom-ready comes if and only if the parsing ended before the page was left. An engine that has
  // told of a parsed document tells of each; of one that never has, the end of the load is taken for it
  async 'dom-ready comes once for a document that was parsed, and never for another'() {
    const begin = () => {
      const all = start(), { host, load, window: { webContents } } = all, order = [];
      for (const name of ['did-navigate', 'dom-ready', 'did-fail-load', 'did-finish-load']) webContents.on(name, () => order.push(name));
      const loads = (url) => { const its = load(url); starts(host, its.id, url); host('didNavigate', { url }); return its; };
      return { ...all, webContents, loads, heardOf: () => order.splice(0) };
    };
    const NAVIGATE = 'did-navigate', READY = 'dom-ready', FINISH = 'did-finish-load', FAIL = 'did-fail-load';
    {
      const { host, load, loads, webContents, heardOf } = begin();
      let its = loads(A);                                             // an engine that doesn't tell
      host('didFinishLoad', { loadId: its.id, url: A });
      assert.deepStrictEqual(heardOf(), [NAVIGATE, READY, FINISH]);
      its = loads(UNFINISHED);                                        // it does; its image never comes
      host('domReady'); host('domReady');
      assert.deepStrictEqual([heardOf(), webContents.isLoading()], [[NAVIGATE, READY], true]);
      let late = 0;
      webContents.on('dom-ready', () => late++);                      // one who comes now hears it, as after the end
      webContents.on('did-finish-load', () => late += 10);
      await settled();
      assert.strictEqual(late, 1);
      host('didFailLoad', { loadId: its.id, url: UNFINISHED, ...CANCELLED });
      assert.deepStrictEqual(heardOf(), [FAIL]);
      its = loads(A);
      host('domReady'); host('didFinishLoad', { loadId: its.id, url: A });
      assert.deepStrictEqual(heardOf(), [NAVIGATE, READY, FINISH]);
      its = loads(MOVES);                                             // it moves before it is parsed, and finishes
      host('didFinishLoad', { loadId: its.id, url: MOVES });
      assert.deepStrictEqual(heardOf(), [NAVIGATE, FINISH]);
      late = 0;
      webContents.on('dom-ready', () => late++);
      await settled();
      assert.strictEqual(late, 0);
      host('didStartLoading'); host('didNavigate', { url: QUICK }); host('domReady'); host('didFinishLoad', { loadId: 0, url: QUICK });
      assert.deepStrictEqual(heardOf(), [NAVIGATE, READY, FINISH]);
      load(B);                                                        // the page that is there isn't what the app asked for
      late = 0;
      webContents.on('dom-ready', () => late++);
      await settled();
      assert.strictEqual(late, 0);
    }
    {
      const { host, loads, webContents, heardOf } = begin();          // a page that is parsed as the app loads another
      const its = loads(A);
      webContents.loadURL(B);
      host('domReady');
      assert.deepStrictEqual(heardOf(), [NAVIGATE, READY]);
      let late = 0;
      webContents.on('dom-ready', () => late++);
      await settled();
      assert.strictEqual(late, 0);
      host('didFailLoad', { loadId: its.id, url: A, ...CANCELLED });
    }
    for (const leaves of [false, true]) {                             // its end has a number that its start didn't
      const { host, load, webContents } = begin(), its = load(A);
      host('didNavigate', { url: A }); host('domReady'); host('didFinishLoad', { loadId: its.id, url: A });
      if (leaves) host('didStartLoading');                            // and one that is being left tells no more
      let late = 0;
      webContents.on('dom-ready', () => late++);
      await settled();
      assert.strictEqual(late, leaves ? 0 : 1);
    }
  },
  async 'a page that stays when it would go itself leaves nothing behind for the next load'() {
    const { window, host, load, events } = page();
    host('willNavigate', { url: B });
    host('pagePreventsUnload', { requestId: 1 });
    assert.deepStrictEqual([events, window.webContents.isLoading(), window.webContents.getURL()], [[], false, FIRST]);
    const its = load(SLOW);
    host('didFailLoad', { loadId: its.id, url: SLOW, ...CANCELLED });
    await new Promise((resolve) => setTimeout(resolve, 300));
    await is(its, 'rejected');
    assert.strictEqual(its.error.url, SLOW);
  },
  // Not asked there either
  async 'a load that ends, and nobody says why'() {
    const { window, host, load, events } = page();
    const its = load(SLOW);
    starts(host, its.id, SLOW);
    host('didFailLoad', { loadId: its.id, url: SLOW, ...CANCELLED });
    await is(its, 'pending');
    await new Promise((resolve) => setTimeout(resolve, 300));
    await rejected(its, 'ERR_FAILED', -2, SLOW);
    assert.deepStrictEqual(events, [STARTS, STOPS]);
    assert.strictEqual(window.webContents.getURL(), FIRST);
    assert.strictEqual(window.webContents.isLoading(), false);
    // The app's next load has nothing to do with it
    const cut = load(SLOW);
    starts(host, cut.id, SLOW);
    host('didFailLoad', { loadId: cut.id, url: SLOW, ...CANCELLED });
    const next = load(B);
    await rejected(cut, 'ERR_ABORTED', -3, B);
    await new Promise((resolve) => setTimeout(resolve, 300));
    await is(next, 'pending');
  },
  async 'where the page goes is heard a while after its load was cut short'() {
    const { window, host, load } = page();
    // An earlier stop, and a step within the page, say nothing about this load
    const before = load(SLOW);
    starts(host, before.id, SLOW);
    window.webContents.stop();
    host('didFailLoad', { loadId: before.id, url: SLOW, ...CANCELLED });
    await is(before, 'rejected');
    const its = load(SLOW);
    starts(host, its.id, SLOW);
    host('willNavigate', { url: `${FIRST}#x` });
    host('didNavigateInPage', { url: `${FIRST}#x` });
    host('didFailLoad', { loadId: its.id, url: SLOW, ...CANCELLED });
    await is(its, 'pending');
    await new Promise((resolve) => setTimeout(resolve, 50));     // sooner than CUT_LOAD_WAITS, however busy this machine is
    host('willNavigate', { url: QUICK });
    await rejected(its, 'ERR_ABORTED', -3, QUICK);
  },
  async "the app's load ends itself, though the page's own had started before it"() {
    const { window, host, load, events } = page();
    host('willNavigate', { url: B });
    host('didStartLoading');
    const its = load(SLOW);
    starts(host, its.id, SLOW);
    host('didFailLoad', { loadId: its.id, url: SLOW, errorCode: -1004, errorDescription: 'no' });
    await is(its, 'rejected');
    assert.strictEqual(window.webContents.isLoading(), false);
    assert.deepStrictEqual(events.at(-1), STOPS);
  },
  async 'a link that becomes a download is no failure'() {
    const { window, host, events } = page();
    host('willNavigate', { url: B });
    host('didStartLoading');
    host('didFailLoad', { loadId: 0, url: B, errorCode: 102, errorDescription: 'Frame load interrupted' });
    assert.deepStrictEqual(events, [STARTS, STOPS]);
    assert.strictEqual(window.webContents.getURL(), FIRST);
  },
  async 'a redirect is not another load'() {
    for (const url of [A, B]) {     // whichever the engine says it was
      const { window, host, load } = start();
      const its = load(A);
      starts(host, its.id, A);
      host('willNavigate', { url: B });
      host('willRedirect', { url: B });
      window.webContents.stop();
      host('didFailLoad', { loadId: its.id, url, ...CANCELLED });
      await rejected(its, 'ERR_FAILED', -2, url);
    }
  },
  async 'a load that was refused before its start'() {
    const { host, load, events } = start();
    const its = load(A);
    host('willNavigate', { url: A });
    host('didFailLoad', { loadId: its.id, url: A, ...CANCELLED });
    await rejected(its, 'ERR_FAILED', -2, A);
    assert.deepStrictEqual(events, []);
  },
  async 'a page that stops itself, one that the app reloads, and one of its own that goes on and is stopped'() {
    const { window, host, load, events } = start();
    const its = load(UNFINISHED);
    starts(host, its.id, UNFINISHED);
    host('didNavigate', { url: UNFINISHED });
    host('didFailLoad', { loadId: its.id, url: UNFINISHED, ...CANCELLED });
    const failed = ['fail-load', -3, '', UNFINISHED, true];
    assert.deepStrictEqual(events, [STARTS, ['navigate', UNFINISHED], failed, STOPS]);
    await rejected(its, '', -3, UNFINISHED);

    const again = load(UNFINISHED);
    starts(host, again.id, UNFINISHED);
    host('didNavigate', { url: UNFINISHED });
    events.length = 0;
    window.webContents.reload();
    host('didStartLoading');
    host('didFailLoad', { loadId: again.id, url: UNFINISHED, ...CANCELLED });
    assert.deepStrictEqual(events, [failed]);
    await rejected(again, 'ERR_ABORTED', -3, UNFINISHED);

    host('didNavigate', { url: UNFINISHED });
    host('willNavigate', { url: SLOW });
    host('didStartLoading');
    events.length = 0;
    host('didFailLoad', { loadId: 0, url: SLOW, ...CANCELLED });
    assert.deepStrictEqual(events, [STOPS]);
  },
  // spec: electron/runtime/host/EHApp.m window.navigation -- the answer names the page that is there, moved or not
  async 'a step through a history that has none is no step'() {
    const { window, host, load, events, answers } = start();
    const its = load(UNFINISHED);
    starts(host, its.id, UNFINISHED);
    host('didNavigate', { url: UNFINISHED });
    events.length = 0;
    for (const step of ['goBack', 'goForward']) {
      for (const answer of [{ ok: false, url: UNFINISHED }, null]) {     // null: the host didn't answer in time
        answers['window.navigation'] = answer;
        window.webContents[step]();
        assert.deepStrictEqual(events, []);
      }
    }
    // Nor has the app left the page: its own script goes on, as if nobody had asked
    host('willNavigate', { url: QUICK });
    host('didFailLoad', { loadId: its.id, url: UNFINISHED, ...CANCELLED });
    await rejected(its, 'ERR_ABORTED', -3, QUICK);
    events.length = 0;
    answers['window.navigation'] = { ok: true, url: FIRST };
    window.webContents.goBack();
    assert.deepStrictEqual(events, [['navigate', FIRST]]);
    assert.strictEqual(window.webContents.getURL(), FIRST);
  },
  async 'a step that the host takes leaves the page, which then did not move on by itself'() {
    const { window, host, load, answers } = start();
    const its = load(UNFINISHED);
    starts(host, its.id, UNFINISHED);
    host('didNavigate', { url: UNFINISHED });
    answers['window.navigation'] = { ok: true, url: FIRST };
    window.webContents.goBack();
    host('willNavigate', { url: FIRST });
    host('didFailLoad', { loadId: its.id, url: UNFINISHED, ...CANCELLED });
    await rejected(its, '', -3, UNFINISHED);
  },
  // A reload that never starts: the shim waits for it a while (CUT_LOAD_WAITS)
  async 'one reload that never starts ends the loading, but not the wait for a later one, nor in a window that is gone'() {
    const wait = () => new Promise((resolve) => setTimeout(resolve, 300));
    const cutByReload = () => {
      const it = start();
      const its = it.load(UNFINISHED);
      starts(it.host, its.id, UNFINISHED);
      it.host('didNavigate', { url: UNFINISHED });
      it.window.webContents.reload();
      it.host('didFailLoad', { loadId: its.id, url: UNFINISHED, ...CANCELLED });
      it.events.length = 0;
      return it;
    };
    const [once, twice, gone] = [cutByReload(), cutByReload(), cutByReload()];
    twice.window.webContents.reload();
    gone.window.destroy();
    await wait();
    assert.deepStrictEqual([once.events, twice.events, gone.events], [[STOPS], [], []]);
    assert.strictEqual(twice.window.webContents.isLoading(), true);
  },
  async 'a load is under way from the call to its end, at its own address'() {
    const { window, host, load } = page();
    const its = load(A);
    assert.strictEqual(window.webContents.isLoading(), true);
    const other = load(B);
    host('didFailLoad', { loadId: its.id, url: A, ...CANCELLED });
    assert.strictEqual(window.webContents.getURL(), B);
    assert.strictEqual(window.webContents.isLoading(), true);
    arrives(host, other, B);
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

process.exitCode = 1;           // until it is through: Node ends with 0 when a case waits for what never comes
(async () => {
  let failed = 0;
  for (const [name, run] of Object.entries(cases)) {
    try { await run(); } catch (error) { failed++; console.error(`FAIL: ${name}: ${error.stack}`); }
  }
  if (failed) process.exit(1);
  process.exitCode = 0;
  console.log(`load OK (${Object.keys(cases).length} cases)`);
})();
