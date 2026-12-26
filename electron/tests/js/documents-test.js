'use strict';
// spec: electron/runtime/host/EHMainProcess.h, electron/runtime/js/channel.js -- what our JavaScript puts on fd 3 and makes of
//       what comes: which commands wait for a person, which the host may answer late, whose session a command is about,
//       and which document a message came from and goes to. The host is a stand-in. What Electron does is by reading where a case
//       says so, and UNVERIFIED: no genuine run has been asked.
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const ROOT = path.resolve(__dirname, '../../runtime');
for (const name of ['EH_DEBUG', 'EH_TRACE', 'EH_DEFAULT_UA']) delete process.env[name];
const home = fs.mkdtempSync(path.join(os.tmpdir(), 'documents-test.'));
process.env.HOME = home;
process.on('exit', () => fs.rmSync(home, { recursive: true, force: true }));

const { Channel } = require(path.join(ROOT, 'js/channel.js'));
const { loadRenderer } = require('./renderer-env');
const { build } = require(path.join(ROOT, 'js/electron/index.js'));
const settle = async () => { for (let i = 0; i < 4; i++) await new Promise((resolve) => setImmediate(resolve)); };

// The whole of our electron module on a channel whose other end is this test. sent: every frame but callSync's; asked: callSync's
// methods and payloads, which answers[method] answers.
function start() {
  const channel = Object.create(Channel.prototype);
  Object.assign(channel, { buffer: '', nextId: 1, pending: new Map(), handlers: new Map(), deferred: [] });
  const host = { channel, sent: [], asked: [], answers: {} };
  channel.socket = { write: (line) => host.sent.push(JSON.parse(line)) };
  channel.callSync = (method, payload) => {
    host.asked.push([method, payload]);
    return host.answers[method] ? host.answers[method](payload) : null;
  };
  const feed = (frame) => channel.onData(Buffer.from(`${JSON.stringify(frame)}\n`));
  host.emit = (n, p) => feed({ t: 'evt', n, p });
  host.answer = (frame, r) => feed({ t: 'res', id: frame.id, ok: true, r });
  host.fail = (frame, e) => feed({ t: 'res', id: frame.id, ok: false, e });
  host.take = (method) => {       // the frames of that method so far, which are then forgotten
    const taken = host.sent.filter((frame) => frame.m === method);
    host.sent = host.sent.filter((frame) => frame.m !== method);
    return taken;
  };
  host.electron = build(channel, {
    appPath: home, resourcePath: home, bundlePath: home, appName: 'DocumentsTest', appVersion: '1',
  });
  return host;
}

// bootstrap.js itself in a child, with this app and a real socket on fd 3, whose other end is this test: hears(frame, write)
// gets each frame the child sends. The app calls report(value) once; that's the result.
let apps = 0;
function runApp(main, hears) {
  const appPath = path.join(home, `app${++apps}`);
  fs.mkdirSync(appPath);
  fs.writeFileSync(path.join(appPath, 'index.js'),
    `const report = (value) => console.log('REPORT ' + JSON.stringify(value));\n(${main})(require('electron'), report);\n`);
  const child = spawn(process.execPath, [path.join(ROOT, 'js/bootstrap.js')], {
    stdio: ['ignore', 'pipe', 'pipe', 'pipe'],
    env: { ...process.env, HOME: home, EH_APP_PATH: appPath, EH_RESOURCE_PATH: home, EH_BUNDLE_PATH: home, EH_APP_NAME: 'Unit' },
  });
  const socket = child.stdio[3];
  const write = (frame) => socket.write(`${JSON.stringify(frame)}\n`);
  let frames = '';
  socket.setEncoding('utf8');
  socket.on('error', () => {});
  socket.on('data', (text) => {
    const lines = (frames + text).split('\n');
    frames = lines.pop();
    for (const line of lines) hears(JSON.parse(line), write);
  });
  let said = '';
  return new Promise((resolve, reject) => {
    const end = (how, value) => { clearTimeout(timer); socket.destroy(); child.kill(); how(value); };
    const timer = setTimeout(() => end(reject, new Error(`no report in 15 s: ${said}`)), 15000);
    child.stderr.on('data', (text) => { said += text; });
    child.stdout.on('data', (text) => {
      said += text;
      const report = /^REPORT (.*)\n/m.exec(said);
      if (report) end(resolve, JSON.parse(report[1]));
    });
    child.on('exit', () => end(reject, new Error(`it exited: ${said}`)));
  });
}

const cases = {
  // spec: electron/runtime/host/EHMainProcess.h didReceiveCommand: -- the app waits only for what is answered before that returns
  async 'no command that the host may answer late is sent by callSync'() {
    const sync = new Set();
    for (const name of fs.readdirSync(path.join(ROOT, 'js'), { recursive: true })) {
      if (!name.endsWith('.js') || name === 'channel.js') continue;
      const text = fs.readFileSync(path.join(ROOT, 'js', name), 'utf8');
      const named = [...text.matchAll(/callSync\(\s*'([^']+)'/g)].map((match) => match[1]);
      assert.strictEqual((text.match(/callSync\(/g) || []).length, named.length, `${name} hides which command it sends`);
      named.forEach((method) => sync.add(method));
    }
    const host = fs.readFileSync(path.join(ROOT, 'host/EHApp.m'), 'utf8');
    const asks = /\n- \(BOOL\)askEngine:[\s\S]*?\n}\n/.exec(host)[0];
    const late = [...asks.matchAll(/\[method isEqualToString:@"([^"]+)"\]/g)].map((match) => match[1]);
    assert.ok(sync.has('window.state') && late.includes('window.executeJavaScript'), 'it reads neither list');
    assert.deepStrictEqual(late.filter((method) => sync.has(method)), []);
  },

  async 'a page is searched, captured and made a PDF while the app goes on'() {
    const host = start();
    const { webContents } = new host.electron.BrowserWindow();
    const heard = [];
    webContents.on('found-in-page', (event, { requestId, matches }) => heard.push(`find ${requestId}: ${matches}`));
    assert.deepStrictEqual([webContents.findInPage('a'), webContents.findInPage('b')], [1, 2]);
    webContents.capturePage().then((image) => heard.push(`image ${image.toPNG()}`));
    webContents.printToPDF().then((pdf) => heard.push(`pdf ${pdf}`));
    webContents.printToPDF().catch((error) => heard.push(error.message));
    await settle();
    assert.deepStrictEqual(heard, []);
    const [a, b] = host.take('window.findInPage'), [image] = host.take('window.capturePage'), pdfs = host.take('window.printToPDF');
    host.answer(a, { found: true });
    await settle();
    host.answer(b, { found: false });
    host.answer(image, { png: Buffer.from('png').toString('base64') });
    host.answer(pdfs[0], { pdf: Buffer.from('pdf').toString('base64') });
    host.answer(pdfs[1], { pdf: '' });
    await settle();
    assert.deepStrictEqual(heard.sort(), ['find 1: 1', 'find 2: 0', 'image png', 'pdf pdf', 'the page could not be rendered to PDF']);
  },

  // spec: EHMainProcess.h callSync: -- an engine's completion doesn't come while the host waits for the app, so an app that
  //       waited for one inside a handler would hold both up until a timeout
  async 'a search inside will-download holds up neither the download nor the app'() {
    const began = [];
    let find = null;
    const report = await runApp(`({ BrowserWindow, session }, report) => {
      const window = new BrowserWindow();
      window.webContents.on('found-in-page', (event, result) => report(result.matches));
      session.defaultSession.on('will-download', (event, item) => { window.webContents.findInPage('x'); item.setSavePath('/there'); });
      setTimeout(() => window.setTitle('ready'), 0);
    }`, (frame, write) => {
      if (frame.m === 'window.setTitle') {
        began.push(Date.now());
        write({ t: 'call', id: 1, m: 'download.willDownload', p: { downloadId: 1, filename: 'x' } });
      } else if (frame.m === 'window.findInPage') find = frame;
      else if (frame.t === 'res' && frame.id === 1) {
        began.push(Date.now(), frame.r.savePath);
        setTimeout(() => write({ t: 'res', id: find.id, ok: true, r: { found: true } }), 200);   // the engine is slow
      }
    });
    assert.strictEqual(report, 1);
    assert.strictEqual(began[2], '/there');
    assert.ok(began[1] - began[0] < 5000, `the handler returned after ${began[1] - began[0]} ms`);
  },

  // spec: EHApp.m resumeDownload:reply: -- the host answers once it knows, which may take as long as the engine takes to pause
  async 'a download is resumed without waiting, and is paused again if it could not be'() {
    const host = start();
    let item = null;
    host.electron.session.defaultSession.on('will-download', (event, given) => { item = given; });
    host.channel.handlers.get('download.willDownload')({ downloadId: 1, filename: 'x' });
    host.answers['download.pause'] = () => ({ paused: true });
    item.pause();
    assert.strictEqual(item.isPaused(), true);
    item.resume();
    assert.strictEqual(item.isPaused(), false);
    let [frame] = host.take('download.resume');
    host.answer(frame, { resumed: true });
    await settle();
    assert.strictEqual(item.isPaused(), false);

    item.pause();
    item.resume();
    [frame] = host.take('download.resume');
    host.answer(frame, { resumed: false });
    await settle();
    assert.strictEqual(item.isPaused(), true, 'it was not resumed');

    // The answer to an earlier resume says nothing about a later one
    item.resume();
    item.pause();
    item.resume();
    const [first, second] = host.take('download.resume');
    host.answer(first, { resumed: false });
    await settle();
    assert.strictEqual(item.isPaused(), false);
    host.fail(second, 'x');
    await settle();
    assert.strictEqual(item.isPaused(), true, 'it was not resumed either');

    host.answers['download.pause'] = () => ({ paused: false });
    item.pause();
    assert.strictEqual(item.isPaused(), false, 'it can not be paused');
  },

  // spec: electron/runtime/host/EHEngine.h registerScheme:privileges: -- "the app must be told of a NO". Electron 44.12.2,
  //       lib/browser/api/protocol.ts, by reading: handle gives nothing, so it throws; the others give false
  async 'a scheme that the engine refuses is refused to the app'() {
    const host = start();
    const { protocol } = host.electron;
    host.answers['protocol.register'] = ({ scheme }) => (scheme === 'mine' ? 1 : 0);
    assert.strictEqual(protocol.registerFileProtocol('mine', () => {}), true);
    assert.strictEqual(protocol.isProtocolRegistered('mine'), true);
    for (const name of ['File', 'String', 'Buffer', 'Http', 'Stream']) {
      assert.strictEqual(protocol[`register${name}Protocol`]('https', () => {}), false, name);
      assert.strictEqual(protocol[`intercept${name}Protocol`]('https', () => {}), false, name);
    }
    assert.throws(() => protocol.handle('https', () => {}), /https/);
    assert.strictEqual(protocol.isProtocolRegistered('https'), false);

    // The handler that was there stays
    let asked = 0;
    protocol.handle('mine', () => { asked++; return { data: 'x' }; });
    host.answers['protocol.register'] = () => 0;
    assert.strictEqual(protocol.registerStringProtocol('mine', () => { asked = -9; }), false);
    host.emit('protocol.request', { requestId: 1, scheme: 'mine', url: 'mine://x' });
    await settle();
    assert.strictEqual(asked, 1);
  },

  // spec: electron/runtime/host/EHApp.m partitionOf -- a command that names no partition is about the default session
  async 'each session names itself in its commands, and the default one names none'() {
    const host = start();
    const { session, net, BrowserWindow, BrowserView } = host.electron;
    host.answers['protocol.register'] = () => 1;
    host.answers['window.create'] = () => ({});
    const use = async (one, webPreferences) => {
      host.sent = []; host.asked = [];
      one.cookies.get({}); one.cookies.set({ url: 'http://a' }); one.cookies.remove('http://a', 'n'); one.cookies.flushStore();
      one.clearCache(); one.getCacheSize(); one.clearAuthCache(); one.clearData({}); one.clearStorageData();
      one.resolveProxy('http://a'); one.downloadURL('http://a');
      one.protocol.handle('mine', () => {}); one.protocol.unhandle('mine');
      new BrowserWindow({ webPreferences }).webContents.downloadURL('http://a');
      new BrowserView({ webPreferences });
      net.request({ url: 'http://unit.invalid/', ...webPreferences }).on('error', () => {}).end();
      await settle();
      const all = [...host.sent.map((frame) => [frame.m, frame.p]), ...host.asked];
      const of = {};
      for (const [method, payload] of all) (of[method] = of[method] || []).push(payload.partition);
      return of;
    };
    const names = ['cookies.get', 'cookies.set', 'cookies.remove', 'cookies.flushStore', 'session.clearCache', 'session.getCacheSize',
      'session.clearAuthCache', 'session.clearStorageData', 'session.resolveProxy', 'download.start', 'protocol.register',
      'protocol.unregister', 'window.create'];
    const a = session.fromPartition('persist:a');
    const wanted = (partition) => Object.fromEntries(names.map((name) => [name,
      Array(['cookies.get', 'session.clearStorageData', 'download.start', 'window.create'].includes(name) ? 2 : 1).fill(partition)]));
    const sorted = (of) => Object.fromEntries(names.map((name) => [name, of[name]]));
    assert.deepStrictEqual(sorted(await use(a, { session: a })), wanted('persist:a'));
    assert.deepStrictEqual(sorted(await use(a, { partition: 'persist:a' })), wanted('persist:a'));
    assert.deepStrictEqual(sorted(await use(session.defaultSession, {})), wanted(undefined));
    assert.deepStrictEqual(sorted(await use(session.fromPartition(''), { session: session.defaultSession })), wanted(undefined));
    assert.deepStrictEqual(sorted(await use(session.fromPath('/p'), { session: session.fromPath('/p') })), wanted('path:/p'));
  },

  async 'a window has the session of its partition'() {
    const { session, BrowserWindow } = start().electron;
    const of = (webPreferences) => new BrowserWindow({ webPreferences }).webContents.session;
    assert.strictEqual(of({ partition: 'persist:a' }), session.fromPartition('persist:a'));
    assert.strictEqual(of({ partition: 'x', session: session.fromPartition('persist:a') }), session.fromPartition('persist:a'));
    assert.strictEqual(of({}), session.defaultSession);
    assert.strictEqual(of(undefined), session.defaultSession);
  },

  // spec: EHEngine.h dataStoreForPartition: -- "nil if it can't be kept apart, and then the window must be refused"
  async 'a window whose session can not be kept apart is refused'() {
    const host = start();
    const { BrowserWindow } = host.electron;
    host.answers['window.create'] = () => ({ refused: 'the session "x" can not be kept apart' });
    assert.throws(() => new BrowserWindow({ webPreferences: { partition: 'x' } }), /the session "x"/);
    assert.deepStrictEqual(BrowserWindow.getAllWindows(), []);
    host.answers['window.create'] = () => ({ windowId: 2 });
    new BrowserWindow({ webPreferences: { partition: 'y' } });
    assert.strictEqual(BrowserWindow.getAllWindows().length, 1);
  },

  // spec: EHApp.m tellOfCookiesIn: -- the host tells a session of its changes once the app listens to it
  async 'each session hears of its own cookies'() {
    const host = start();
    const { session } = host.electron;
    const heard = [];
    const listen = (one, name) => one.cookies.on('changed', (event, cookie, cause, removed) => heard.push([name, cookie, cause, removed]));
    const a = session.fromPartition('persist:a');
    assert.deepStrictEqual(host.take('cookies.observe'), []);
    listen(a, 'a'); listen(a, 'a again');
    listen(session.defaultSession, 'default');
    assert.deepStrictEqual(host.take('cookies.observe').map((frame) => frame.p), [{ partition: 'persist:a' }]);
    host.emit('cookies.changed', { cookie: 1, cause: 'explicit', partition: 'persist:a' });
    host.emit('cookies.changed', { cookie: 2, cause: 'overwrite', removed: true });
    host.emit('cookies.changed', { cookie: 3, cause: 'explicit', partition: 'persist:nobody' });
    assert.deepStrictEqual(heard, [['a', 1, 'explicit', false], ['a again', 1, 'explicit', false], ['default', 2, 'overwrite', true]]);
  },

  // spec: electron/runtime/js/renderer.js getPathForFile -- a File tells the time that its file has now, the note the one it had
  async 'a file that was saved again keeps its path, unless it could be another'() {
    const { window: page } = loadRenderer(path.join(ROOT, 'js/renderer.js'), { log() {}, send() {}, sendSync() {} });
    const pathOf = (name, size, lastModified) => page.__electronRuntime.electron.webUtils.getPathForFile({ name, size, lastModified });
    const note = (...files) => page.__electronNoteFilePaths(files.map(([where, size, modified]) =>
      ({ path: where, name: where.split('/').pop(), size, modified })));
    note(['/x/a.txt', 3, 1700000000123]);
    assert.strictEqual(pathOf('a.txt', 3, 1700000050000), '/x/a.txt');
    assert.strictEqual(pathOf('a.txt', 4, 1700000000123), '');
    assert.strictEqual(pathOf('b.txt', 3, 1700000000123), '');
    note(['/x/a.txt', 3, 1700000050000]);
    assert.strictEqual(pathOf('a.txt', 3, 1700000090000), '/x/a.txt', 'one path, noted twice');
    note(['/y/a.txt', 3, 1700000070000]);
    assert.strictEqual(pathOf('a.txt', 3, 1700000070000), '/y/a.txt', 'the time tells two apart');
    assert.strictEqual(pathOf('a.txt', 3, 1700000050000), '/x/a.txt');
    assert.throws(() => pathOf('a.txt', 3, 1700000090000), /cannot tell which file a.txt is, of 2/);
    note(['/z/a.txt', 3, 1700000070000]);
    assert.throws(() => pathOf('a.txt', 3, 1700000070000), /cannot tell which file a.txt is, of 2/);
  },

  // spec: electron/runtime/host/EHChannel.m nextCommand -- it leaves these queued while the host waits for the app
  async 'a command that waits for a person says so, unless the app waits with it'() {
    const host = start();
    const { dialog, BrowserWindow } = host.electron;
    const options = { message: 'x', certificate: { data: '' } };
    for (const name of ['showMessageBox', 'showOpenDialog', 'showSaveDialog', 'showCertificateTrustDialog']) {
      dialog[name](options);
      const frames = host.take(`dialog.${name}`);
      assert.deepStrictEqual(frames.map((frame) => frame.waits), [true], name);
    }
    const { webContents } = new BrowserWindow();
    webContents.print();
    webContents.print({ silent: true });
    assert.deepStrictEqual(host.take('window.print').map((frame) => frame.waits), [true, undefined]);
    assert.deepStrictEqual(host.sent.filter((frame) => frame.waits), []);
  },
};

(async () => {
  let failed = 0;
  for (const [name, run] of Object.entries(cases)) {
    try { await run(); console.log(`ok ${name}`); }
    catch (err) { failed++; console.log(`FAIL ${name}: ${err && err.stack}`); }
  }
  process.exit(failed ? 1 : 0);   // the shim holds timers
})();
