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
for (const name of Object.keys(process.env)) if (name.startsWith('EH_')) delete process.env[name];   // this shell's app may be a converted one
const home = fs.mkdtempSync(path.join(os.tmpdir(), 'documents-test.'));
process.env.HOME = home;
process.on('exit', () => fs.rmSync(home, { recursive: true, force: true }));

const { Channel } = require(path.join(ROOT, 'js/channel.js'));
const { loadRenderer } = require('./renderer-env');
const { build } = require(path.join(ROOT, 'js/electron/index.js'));
// spec: electron/runtime/host/EHApp.m createWindow: -- a host that accepts all; the partition is the session's, or else the one named
const { askUse } = require(path.join(ROOT, 'js/electron/ask-host.js'));
const accepts = {
  'window.create': ({ windowId, creation: { store, explicit } }) => ({ windowId, partition: store || (store === null && explicit.partition) || '' }),
  'app.accept': () => ({}),
  'app.start': () => ({}),
  'process.accept': () => ({}),
};
const settle = async () => { for (let i = 0; i < 4; i++) await new Promise((resolve) => setImmediate(resolve)); };

// The whole of our electron module on a channel whose other end is this test. sent: every frame but callSync's; asked: callSync's
// methods and payloads, which answers[method] answers.
function start(told = {}) {
  const channel = Object.create(Channel.prototype);
  Object.assign(channel, { unfinished: [], lines: [], nextId: 1, pending: new Map(), answers: new Map(), handlers: new Map(), deferred: [] });
  const host = { channel, sent: [], asked: [], answers: { ...accepts } };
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
    appPath: home, resourcePath: home, bundlePath: home, appName: 'DocumentsTest', appVersion: '1', ...told,
  });
  return host;
}

// An engine that says which document speaks, as EHWKEngine.h writes its messages: arguments and values are clone.js's text.
// A page of it: say(mode, channel, args) sends as that document, and got is what the host was given for the view.
const clone = require(path.join(ROOT, 'js/clone.js'));
const startAttributed = () => start({ attributed: true });
function documentOf(host, windowId, documentId, url) {
  const frame = { documentId, frameId: 'main', isMainFrame: true, url, origin: new URL(url).origin, attributed: true };
  const payload = (mode, channel, args, requestId) => ({
    channel, mode, args: clone.encode(args), windowId, frame: { ...frame }, ...(requestId === undefined ? {} : { requestId }),
  });
  return {
    frame,
    say: (mode, channel, args, requestId) => host.emit('ipc.rendererAsync', payload(mode, channel, args, requestId)),
    ask: (channel, args) => host.channel.handlers.get('ipc.rendererSync')(payload('sendSync', channel, args)),
  };
}
// What the host was told to create, as it reads it, which is then forgotten
function createdBy(host) {
  const asked = host.asked.filter(([method]) => method === 'window.create').map(([, payload]) => payload);
  host.asked = host.asked.filter(([method]) => method !== 'window.create');
  return JSON.parse(JSON.stringify([...host.take('window.create').map((frame) => frame.p), ...asked]));
}
const sentTo = (host) => host.take('window.send').map(({ p }) => ({
  ...p, ...(p.args === undefined ? {} : { args: clone.decode(p.args) }), ...(p.ok ? { value: clone.decode(p.value) } : {}),
}));

// A real Channel. What it writes goes to sent; what is written to `end` is what callSync reads.
function wired() {
  const file = path.join(home, `wire${wired.next = (wired.next || 0) + 1}`);
  const end = fs.openSync(file, 'w'), fd = fs.openSync(file, 'r');
  const channel = Object.create(Channel.prototype);
  const sent = [];
  Object.assign(channel, { fd, unfinished: [], lines: [], nextId: 1, pending: new Map(), answers: new Map(), handlers: new Map(), deferred: [] });
  channel.socket = { pause() {}, resume() {}, write: (line) => sent.push(JSON.parse(line)) };
  return { channel, end, sent };
}

// bootstrap.js itself in a child, with this app and a real socket on fd 3, whose other end is this test: hears(frame, write)
// gets each frame the child sends. The app calls report(value) once; that's the result.
let apps = 0;
let sentByLastApp = [], saidByLastApp = '';
// asksFirst(frame): what the host asks the app before it answers that frame, if anything
// also: more of what the host tells it. answers: how the host answers, by method
function runApp(main, hears, environment = {}, asksFirst = () => null, also = {}, answers = accepts) {
  sentByLastApp = [];
  const appPath = path.join(home, `app${++apps}`);
  fs.mkdirSync(appPath);
  fs.writeFileSync(path.join(appPath, 'index.js'),
    `const report = (value) => console.log('REPORT ' + JSON.stringify(value));\n(${main})(require('electron'), report);\n`);
  const told = { appPath, resourcePath: home, bundlePath: home, appName: 'Unit', userAgent: 'UnitAgent', attributed: true, ipcFd: 3, ...also };
  const child = spawn(process.execPath, [path.join(ROOT, 'js/bootstrap.js'), JSON.stringify(told)], {
    stdio: ['ignore', 'pipe', 'pipe', 'pipe'],
    env: { ...process.env, HOME: home, ...environment },
  });
  const socket = child.stdio[3];
  const write = (frame) => socket.write(`${JSON.stringify(frame)}\n`);
  let frames = '';
  socket.setEncoding('utf8');
  socket.on('error', () => {});
  socket.on('data', (text) => {
    const lines = (frames + text).split('\n');
    frames = lines.pop();
    for (const line of lines) {
      const frame = JSON.parse(line);
      sentByLastApp.push(frame);
      const question = asksFirst(frame);
      if (question) write(question);
      if (answers[frame.m]) write({ t: 'res', id: frame.id, ok: true, r: answers[frame.m](frame.p) });
      hears(frame, write, child);
    }
  });
  let said = saidByLastApp = '';
  return new Promise((resolve, reject) => {
    const end = (how, value) => { clearTimeout(timer); socket.destroy(); child.kill(); how(value); };
    const timer = setTimeout(() => end(reject, new Error(`no report in 15 s: ${said}`)), 15000);
    child.stderr.on('data', (text) => { said += text; });
    child.stdout.on('data', (text) => {
      said += text;
      const report = /^REPORT (.*)\n/m.exec(said);
      saidByLastApp = said;
      if (report) end(resolve, JSON.parse(report[1]));
    });
    child.on('exit', (code) => end(reject, new Error(`it exited: ${code}: ${said}`)));
  });
}

// A window, and what it and its page tell of its end
function watched(host, heard = [], prefix = '') {
  const window = new host.electron.BrowserWindow();
  for (const name of ['close', 'closed']) window.on(name, () => heard.push(prefix + name));
  window.webContents.on('destroyed', () => heard.push(`${prefix}destroyed`));
  return { window, heard };
}
// The messages of what reaches the app's uncaughtException while act runs, and soon after
async function uncaught(act) {
  const before = process.listeners('uncaughtException'), errors = [];
  process.removeAllListeners('uncaughtException');
  process.on('uncaughtException', (error) => errors.push(error.message));
  try { act(); await settle(); } finally {
    process.removeAllListeners('uncaughtException');
    for (const each of before) process.on('uncaughtException', each);
  }
  return errors;
}

const cases = {
  // spec: electron/runtime/host/EHMainProcess.h startWithEntry: -- by an argument, which the app doesn't see. main.m clears the EH_*
  //       variables, and here they are of another app that started this one
  async 'what the app is told of itself comes from its own host'() {
    const foreign = Object.fromEntries(['APP_PATH', 'RESOURCE_PATH', 'BUNDLE_PATH', 'DEFAULT_UA', 'APP_NAME', 'APP_VERSION', 'IPC_FD', 'DEBUG', 'TRACE']
      .map((name) => [`EH_${name}`, '/another']));
    const report = await runApp(({ app, session }, report) => {
      report({ name: app.getName(), path: app.getAppPath(), agent: app.userAgentFallback, session: session.defaultSession.getUserAgent(),
        argv: process.argv.slice(2), main: require('path').basename(process.argv[1]) });
    }, () => {}, foreign);
    assert.deepStrictEqual(report, { name: 'Unit', path: path.join(home, `app${apps}`), agent: 'UnitAgent', session: 'UnitAgent', argv: [], main: 'bootstrap.js' });
    assert.deepStrictEqual(saidByLastApp.split('\n').filter((line) => line && !/^(REPORT |\[main\] Unit )/.test(line)), [], 'a switch was on');

    const names = [];
    for (const name of fs.readdirSync(path.join(ROOT, 'js'), { recursive: true })) {
      if (name.endsWith('.js') && /process\.env\.EH_|env\[['"`]EH_/.test(fs.readFileSync(path.join(ROOT, 'js', name), 'utf8'))) names.push(name);
    }
    assert.deepStrictEqual(names, [], 'these read a variable of a host');
  },

  // spec: electron/runtime/host/EHEnvironment.h -- main clears them before anything else runs, and tells our JavaScript what it reads
  async 'main clears the environment first, and tells all that bootstrap.js reads'() {
    const main = fs.readFileSync(path.join(ROOT, 'host/main.m'), 'utf8');
    assert.match(main, /int main\([^)]*\) \{\s*@autoreleasepool \{\s*(\/\/[^\n]*\s*)*EHSetSwitches\(EHTakeEnvironment\(\)\);/);
    const told = /startWithEntry:bootstrapPath values:@\{([\s\S]*?)\}/.exec(main)[1];
    for (const name of ['appPath', 'resourcePath', 'bundlePath', 'appName', 'appVersion', 'userAgent', 'debug', 'trace']) {
      assert.ok(told.includes(`@"${name}"`), `main.m doesn't tell ${name}`);
    }
  },

  // spec: electron/runtime/host/EHApp.h willStart -- the host writes that the app was launched when it answers, so the app's code
  //       can't be before that; and what it says of the snapshot is Node's own word
  async 'the app begins when the host has said yes, and is told the versions of its receipt'() {
    const events = [];
    const also = { asksToStart: true, electron: '44.12.2', chrome: '152.0.1.2', argv: ['/the app/MacOS/It', '--one'] };
    const report = await runApp((_, report) => { report([process.versions.electron, process.versions.chrome, process.argv]); },
      (frame) => { events.push(frame.m); }, {}, () => null, also);
    assert.deepStrictEqual(report, ['44.12.2', '152.0.1.2', ['/the app/MacOS/It', '--one']]);
    const asked = sentByLastApp.find((frame) => frame.m === 'app.start');
    assert.deepStrictEqual(asked.p, { snapshot: process.features.cached_builtins });
    assert.strictEqual(typeof process.features.cached_builtins, 'boolean');
  },
  async 'no code of the app runs when the host refuses, says nothing, or is gone'() {
    const main = (_, report) => { report('it ran'); };
    const also = { asksToStart: true };
    const refuses = { ...accepts, 'app.start': () => ({ refused: 'not this one' }) };
    await assert.rejects(runApp(main, () => {}, {}, () => null, also, refuses), /^Error: it exited: 78: .*isn't started: not this one/s);
    await assert.rejects(runApp(main, () => {}, {}, () => null, also, { ...accepts, 'app.start': () => null }), /it exited: 78: .*there is no answer/s);
    await assert.rejects(runApp(main, (frame, write, child) => { if (frame.m === 'app.start') child.stdio[3].destroy(); }, {}, () => null, also,
      { ...accepts, 'app.start': undefined }), /it exited: 78: /);
  },
  async 'the entry is the one that the host found'() {
    const other = path.join(home, 'other.js');
    fs.writeFileSync(other, `console.log('REPORT "the other"');`);
    assert.strictEqual(await runApp((_, report) => { report('index.js'); }, () => {}, {}, () => null, { entry: other }), 'the other');
  },

  // spec: electron/runtime/host/EHMainProcess.h didReceiveCommand: -- the app waits only for what is answered before that returns
  async 'no command that the host may answer late is sent by callSync'() {
    const sync = new Set();
    for (const name of fs.readdirSync(path.join(ROOT, 'js'), { recursive: true })) {
      if (!name.endsWith('.js') || name === 'channel.js' || name === 'electron/ask-host.js') continue;
      const text = fs.readFileSync(path.join(ROOT, 'js', name), 'utf8');
      const named = [...text.matchAll(/(?:callSync\(|askHost\([^,']*,)\s*'([^']+)'/g)].map((match) => match[1]);
      assert.strictEqual((text.match(/callSync\(|askHost\(/g) || []).length, named.length, `${name} hides which command it sends`);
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
    protocol.unhandle('mine');
    protocol.handle('mine', () => { asked++; return { data: 'x' }; });
    host.answers['protocol.register'] = () => 0;
    assert.strictEqual(protocol.registerStringProtocol('mine', () => { asked = -9; }), false);
    host.emit('protocol.request', { requestId: 1, scheme: 'mine', url: 'mine://x' });
    await settle();
    assert.strictEqual(asked, 1);
  },

  async 'registerSchemesAsPrivileged forwards the exact privilege list to protocol.register'() {
    const host = start();
    const { protocol } = host.electron;
    const seen = [];
    host.answers['app.accept'] = () => ({});
    host.answers['protocol.register'] = (p) => { seen.push(p); return 1; };
    protocol.registerSchemesAsPrivileged([
      { scheme: 'Paseo', privileges: { standard: true, secure: true, supportFetchAPI: true, corsEnabled: true } },
      { scheme: 'Plain', privileges: {} },
    ]);
    assert.strictEqual(protocol.registerFileProtocol('paseo', () => {}), true);
    assert.strictEqual(protocol.registerFileProtocol('plain', () => {}), true);
    assert.deepStrictEqual(seen, [
      { scheme: 'paseo', privileged: true, privileges: 'corsEnabled+secure+standard+supportFetchAPI', partition: undefined },
      { scheme: 'plain', privileged: true, privileges: 'none', partition: undefined },
    ]);
  },

  // Genuine 28.3.3 and 44.12.2 (run 51949593053, schemes). They weren't asked what the older calls answer, or isProtocolHandled for a
  // scheme without a handler
  async 'protocol.handle, unhandle and isProtocolHandled answer as Electron does'() {
    const host = start();
    const { protocol } = host.electron;
    host.answers['protocol.register'] = () => 1;
    assert.strictEqual(protocol.isProtocolHandled('kept'), false);
    assert.strictEqual(protocol.handle('kept', () => {}), undefined);
    assert.strictEqual(protocol.isProtocolHandled('kept'), true);
    assert.throws(() => protocol.unhandle('none'), { name: 'Error', message: 'Failed to unhandle protocol: none' });
    assert.deepStrictEqual(host.take('protocol.unregister'), []);
    assert.strictEqual(protocol.unhandle('kept'), undefined);
    assert.deepStrictEqual(host.take('protocol.unregister').map((frame) => frame.p.scheme), ['kept']);
    assert.strictEqual(protocol.isProtocolHandled('kept'), false);
    assert.throws(() => protocol.unhandle('kept'), /Failed to unhandle protocol: kept/);
  },
  // GENUINE: 28.3.3 and 44.12.2 alike, run 52016099374, `handlers`; its names are the record's
  async 'what was registered and what was intercepted are apart'() {
    const calls = ['isProtocolHandled', 'isProtocolIntercepted', 'isProtocolRegistered', 'unhandle', 'uninterceptProtocol', 'unregisterProtocol'];
    const by = {
      'by handle': ['kept', 'handle', [true, false, true, undefined, false, true]],
      'by handle, of http': ['http', 'handle', [true, true, false, undefined, true, false]],
      'by interceptStringProtocol': ['http', 'interceptStringProtocol', [true, true, false, undefined, true, false]],
      'by registerStringProtocol': ['kept', 'registerStringProtocol', [true, false, true, undefined, false, true]],
      // By the source and the reviewer's reading of it, not asked: the scheme decides, not how it was added
      'by interceptStringProtocol, of kept': ['kept', 'interceptStringProtocol', [false, true, false, 'throws', true, false]],
      'by registerStringProtocol, of http': ['http', 'registerStringProtocol', [false, false, true, 'throws', false, true]],
    };
    for (const [name, [scheme, add, gives]] of Object.entries(by)) for (const [i, call] of calls.entries()) {
      const host = start(), { protocol } = host.electron;
      host.answers['protocol.register'] = () => 1;
      const handled = () => protocol.isProtocolRegistered(scheme) || protocol.isProtocolIntercepted(scheme);
      const tries = () => { try { return protocol[call](scheme); } catch (error) { assert.strictEqual(error.message, `Failed to unhandle protocol: ${scheme}`); return 'throws'; } };
      assert.strictEqual(protocol[add](scheme, () => {}), add === 'handle' ? undefined : true);
      const removes = i > 2 && (gives[i] === true || gives[i] === undefined);
      assert.strictEqual(tries(), gives[i], `${name}: ${call}`);
      assert.strictEqual(handled(), !removes, `${name}: ${call}, then`);
      assert.deepStrictEqual(host.take('protocol.unregister').map((frame) => frame.p.scheme), removes ? [scheme] : []);
      assert.strictEqual(tries(), i < 3 ? gives[i] : call === 'unhandle' ? 'throws' : false, `${name}: ${call}, and once more`);
    }
    const host = start(), { protocol, session } = host.electron;
    host.answers['protocol.register'] = () => 1;
    protocol.handle('kept', () => {});
    for (const other of ['', 'KEPT', 'file', 'http', 'kept:', 'kept://host/', 'none']) assert.strictEqual(protocol.isProtocolHandled(other), false, other);
    // Another session's name is its own
    const { protocol: others } = session.fromPartition('x');
    assert.strictEqual(others.isProtocolHandled('kept'), false);
    others.handle('kept', () => {});
    protocol.unhandle('kept');
    assert.strictEqual(others.isProtocolHandled('kept'), true);
  },
  async 'the engine has a scheme for as long as it has a handler of either kind, and never a name that no address has'() {
    const host = start(), { protocol } = host.electron, heard = [];
    host.answers['protocol.register'] = () => 1;
    const asked = () => host.asked.splice(0).filter(([method]) => method === 'protocol.register').map(([, payload]) => payload.scheme);
    const answers = (name) => (request, callback) => { heard.push(name); callback({ data: name }); };
    const request = async () => { host.emit('protocol.request', { requestId: 1, scheme: 'mine', url: 'mine://x' }); await settle(); return heard.splice(0); };
    protocol.registerStringProtocol('mine', answers('registered'));
    assert.strictEqual(protocol.registerStringProtocol('mine', answers('second')), false);
    assert.throws(() => protocol.handle('mine', () => {}), { message: 'Failed to register protocol: mine' });
    protocol.interceptStringProtocol('mine', answers('intercepted'));
    assert.deepStrictEqual([asked(), await request()], [['mine'], ['intercepted']]);
    protocol.uninterceptProtocol('mine');
    assert.deepStrictEqual([host.take('protocol.unregister'), await request()], [[], ['registered']]);
    protocol.unregisterProtocol('mine');
    assert.deepStrictEqual([host.take('protocol.unregister').length, await request()], [1, []]);
    for (const name of ['MINE', 'mine:']) {
      assert.strictEqual(protocol.registerStringProtocol(name, answers(name)), true);
      assert.strictEqual(protocol.unregisterProtocol(name), true);
    }
    assert.deepStrictEqual([asked(), host.take('protocol.unregister')], [[], []]);
  },

  // Regression for Task 10 M2. Preserve binary uploads in both handler interfaces.
  async 'scheme uploads stay in the originating session'() {
    const host = start({ attributed: true }), { protocol, session } = host.electron;
    host.answers['protocol.register'] = () => 1;
    const seen = [];
    protocol.registerBufferProtocol('mine', (request, callback) => {
      seen.push(['legacy', request.uploadData[0].bytes, request.bodyBase64]);
      callback(Buffer.from('ok'));
    });
    session.fromPartition('x').protocol.handle('mine', async (request) => {
      seen.push(['fetch', Buffer.from(await request.arrayBuffer()), request.bodyBase64]);
      return { data: 'ok' };
    });
    for (const [partition, requestId, bodyBase64] of [['', 1, 'AP8='], ['x', 2, '/wA=']])
      host.emit('protocol.request', { requestId, scheme: 'mine', url: 'mine://x/', method: 'POST', partition, bodyBase64 });
    await settle();
    assert.deepStrictEqual(seen, [['legacy', Buffer.from([0, 255]), undefined], ['fetch', Buffer.from([255, 0]), undefined]]);
  },

  // GENUINE: the same record, H11 of its reading: a name that one session has taken can still be taken in another, and ends in one alone.
  // spec: EHEngine.h startedSchemeRequest: -- "partition", "" for the default session
  async 'a request is answered by its own session, or by nobody'() {
    const host = start({ attributed: true }), { protocol, session } = host.electron;
    host.answers['protocol.register'] = () => 1;
    const x = session.fromPartition('x').protocol, answers = (name) => (request, callback) => callback({ data: name });
    const request = async (partition) => {
      host.emit('protocol.request', { requestId: 7, scheme: 'mine', url: 'mine://x', ...(partition === undefined ? {} : { partition }) });
      await settle();
      const [{ p: { requestId, data, error } }] = host.take('protocol.respond');
      assert.strictEqual(requestId, 7);
      return data === undefined ? error : Buffer.from(data, 'base64').toString();
    };
    const NOBODY = 'no handler registered for mine:', ended = () => host.take('protocol.unregister').map((frame) => frame.p.partition);
    protocol.registerStringProtocol('mine', answers('default'));
    assert.deepStrictEqual([await request(''), await request('x'), await request('y')], ['default', NOBODY, NOBODY]);
    x.registerStringProtocol('mine', answers('x'));
    assert.deepStrictEqual([await request(''), await request('x'), await request('y')], ['default', 'x', NOBODY]);
    protocol.interceptStringProtocol('mine', answers('default, intercepted'));
    assert.deepStrictEqual([await request(''), await request('x'), await request()], ['default, intercepted', 'x', 'default, intercepted']);
    protocol.uninterceptProtocol('mine');
    assert.strictEqual(await request(), 'x');                 // of an engine that doesn't say: the latest
    x.unregisterProtocol('mine');
    assert.deepStrictEqual([await request(''), await request('x'), ended()], ['default', NOBODY, ['x']]);
  },
  // spec: electron/runtime/host/EHWebKit1Engine.m dataStoreForPartition: -- one store, whose schemes are every session's
  async 'an engine whose sessions share a scheme keeps it until the last of them ends it'() {
    const host = start(), { protocol, session } = host.electron, x = session.fromPartition('x').protocol;
    host.answers['protocol.register'] = () => 1;
    for (const [first, second] of [[protocol, x], [x, protocol]]) {
      for (const each of [first, second]) each.handle('kept', () => {});
      first.unhandle('kept');
      assert.deepStrictEqual([host.take('protocol.unregister'), second.isProtocolHandled('kept')], [[], true]);
      first.handle('kept', () => {});
      first.unhandle('kept'); second.unhandle('kept');
      assert.strictEqual(host.take('protocol.unregister').length, 1);
    }
  },

  // spec: electron/runtime/host/EHApp.m partitionOf -- a command that names no partition is about the default session
  async 'each session names itself in its commands, and the default one names none'() {
    const host = start();
    const { session, net, BrowserWindow, BrowserView } = host.electron;
    host.answers['protocol.register'] = () => 1;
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
      'protocol.unregister'];
    const a = session.fromPartition('persist:a');
    const wanted = (partition) => Object.fromEntries(names.map((name) => [name,
      Array(['cookies.get', 'session.clearStorageData', 'download.start'].includes(name) ? 2 : 1).fill(partition)]));
    const sorted = (of) => Object.fromEntries(names.map((name) => [name, of[name]]));
    assert.deepStrictEqual(sorted(await use(a, { session: a })), wanted('persist:a'));
    assert.deepStrictEqual(sorted(await use(a, { partition: 'persist:a' })), wanted('persist:a'));
    assert.deepStrictEqual(sorted(await use(session.defaultSession, {})), wanted(undefined));
    assert.deepStrictEqual(sorted(await use(session.fromPartition(''), { session: session.defaultSession })), wanted(undefined));
    assert.deepStrictEqual(sorted(await use(session.fromPath('/p'), { session: session.fromPath('/p') })), wanted('path:/p'));
  },

  async 'session options cannot select another store'() {
    const host = start();
    const { defaultSession } = host.electron.session;
    const options = Object.freeze({ partition: 'persist:other', name: 'n' });
    for (const [method, pending] of [['cookies.get', defaultSession.cookies.get(options)],
      ['cookies.set', defaultSession.cookies.set(options)], ['session.clearStorageData', defaultSession.clearStorageData(options)]]) {
      const [frame] = host.take(method);
      assert.deepStrictEqual(frame.p, { name: 'n' });
      host.answer(frame, []);
      await pending;
    }
  },

  async 'a window has the session of its partition'() {
    const { session, BrowserWindow } = start().electron;
    const of = (webPreferences) => new BrowserWindow({ webPreferences }).webContents.session;
    assert.strictEqual(session.fromPartition('persist:'), session.defaultSession);
    assert.strictEqual(of({ partition: 'persist:' }), session.defaultSession);
    assert.notStrictEqual(session.fromPartition('persist:A'), session.fromPartition('persist:a'));
    assert.strictEqual(of({ partition: 'persist:a' }), session.fromPartition('persist:a'));
    assert.strictEqual(of({ partition: 'x', session: session.fromPartition('persist:a') }), session.fromPartition('persist:a'));
    assert.strictEqual(of({}), session.defaultSession);
    assert.strictEqual(of(undefined), session.defaultSession);
  },

  // spec: electron/runtime/content/EHAccept.h EHAcceptCreation -- which can refuse only what it sees
  async 'a window is created with all that the app gave, and the name of what can not be carried'() {
    const host = start();
    const { session, BrowserWindow } = host.electron;
    const said = (webPreferences) => {
      new BrowserWindow({ webPreferences });
      const { creation, options } = createdBy(host).pop();
      assert.strictEqual(options.webPreferences, undefined);     // what is made comes from the acceptance alone
      assert.strictEqual(creation.kind, 'browser-window');
      const { explicit, store, preload, uncarried } = creation;
      return { explicit, ...(store === null ? {} : { store }), ...(preload === null ? {} : { preload }),
        ...(Object.keys(uncarried).length ? { uncarried } : {}) };
    };
    const is = (webPreferences, wanted) => assert.deepStrictEqual(said(webPreferences), wanted);
    is(undefined, { explicit: {} });
    is(null, { explicit: {} });
    is({ sandbox: true, zoomFactor: 1.5, defaultEncoding: 'x', nodeIntegration: null, contextIsolation: undefined, notAPreference: 0 },
      { explicit: { sandbox: true, zoomFactor: 1.5, defaultEncoding: 'x', nodeIntegration: null, contextIsolation: null, notAPreference: 0 } });
    is({ additionalArguments: ['--a', '--b'], defaultFontFamily: { standard: 'x', more: [1, { deep: undefined }] } },
      { explicit: { additionalArguments: ['--a', '--b'], defaultFontFamily: { standard: 'x', more: [1, { deep: null }] } } });
    is({ session: session.fromPartition('persist:a'), partition: 'b' }, { explicit: { partition: 'b' }, store: 'persist:a' });
    is({ session: session.defaultSession }, { explicit: {}, store: '' });
    is({ session: undefined, preload: undefined }, { explicit: {} });
    for (const strange of [{}, 'persist:a', true]) is({ session: strange }, { explicit: {}, store: false });
    is({ preload: '/a/p.js' }, { explicit: {}, preload: '/a/p.js' });
    is({ preload: 'p.js' }, { explicit: {}, preload: '' });

    const cycle = {}; cycle.self = cycle;
    const uncarried = {
      sandbox: [new Date(0), 'a Date'], nodeIntegration: [() => {}, 'a function'], webSecurity: [Symbol('x'), 'a symbol'],
      zoomFactor: [NaN, 'the number NaN'], minimumFontSize: [5n, 'the bigint 5'], a: [new Map(), 'a Map'], b: [[new Date(0)], 'a Date'],
      c: [{ d: [() => {}] }, 'a function'], d: [cycle, 'nested too deeply'], e: ['\ud800', 'text that is cut or has a NUL in it'],
      f: ['a\0b', 'text that is cut or has a NUL in it'], g: [new (class A {})(), 'an object of a class'], h: [new Array(1e9), 'too large'],
      i: [Buffer.from('x'), 'a Uint8Array'], j: [new Proxy({}, {}), 'a Proxy'], k: [new Boolean(false), 'a Boolean'],
      preload: [new URL('file:///p.js'), 'a URL'],
    };
    is(Object.fromEntries(Object.entries(uncarried).map(([name, [value]]) => [name, value])),
      { explicit: {}, uncarried: Object.fromEntries(Object.entries(uncarried).map(([name, [, what]]) => [name, what])) });
    is({ preload: { a: 1 } }, { explicit: {}, uncarried: { preload: 'an object' } });
    is({ preload: '/a\0b' }, { explicit: {}, uncarried: { preload: 'text that is cut or has a NUL in it' } });
    is('text', { explicit: {}, uncarried: { webPreferences: 'text that is cut or has a NUL in it' } });
    is(new Proxy({ sandbox: true }, {}), { explicit: { sandbox: true }, uncarried: { webPreferences: 'a Proxy' } });
  },

  // spec: electron/content/grammar.md "A class record" -- the kinds; a class is for some of them
  async 'each constructor creates its own kind'() {
    const host = start();
    const { BrowserWindow, BrowserView, WebContentsView } = host.electron;
    let reads = 0;
    const options = { get webPreferences() { reads++; return { sandbox: false }; } };
    class Mine extends BrowserWindow {}
    for (const [make, kind] of [[BrowserWindow, 'browser-window'], [Mine, 'browser-window'], [BrowserView, 'browser-view'], [WebContentsView, 'web-contents-view']]) {
      reads = 0;
      new make(options, { kind: 'browser-window-of-an-app' });
      const { creation } = createdBy(host).pop();
      assert.deepStrictEqual([creation.kind, creation.explicit, reads], [kind, { sandbox: false }, 1]);
      if (make !== BrowserWindow && make !== Mine) { new make(); new make(null); }
    }
  },

  // spec: electron/runtime/host/EHApp.m window:open:answer: -- the host has these accepted with the opener's
  async 'the host hears what a window-open handler gives for the page, and of none if it throws'() {
    const host = start();
    const { session, BrowserWindow } = host.electron;
    const { id, webContents } = new BrowserWindow();
    const asked = () => JSON.parse(JSON.stringify(host.channel.handlers.get('window.openRequest')({ windowId: id, url: 'http://unit.invalid/' })));
    const handlers = { navigation: false, permission: false, window_open: false };
    assert.deepStrictEqual(asked(), { action: 'allow', handlers, hooks: {} });
    const answers = (decision) => { webContents.setWindowOpenHandler(() => decision); return asked(); };
    const hook = (given) => ({ action: 'allow', handlers: { ...handlers, window_open: true }, hooks: {
      setWindowOpenHandler: { explicit: {}, store: null, preload: null, uncarried: {}, ...given } } });
    assert.deepStrictEqual(answers({ action: 'allow' }), hook());
    assert.deepStrictEqual(answers({ action: 'allow', overrideBrowserWindowOptions: { width: 1 } }), hook());
    assert.deepStrictEqual(answers({ action: 'allow', overrideBrowserWindowOptions: { webPreferences: {
      nodeIntegration: true, sandbox: new Date(0), preload: '/p.js', session: session.fromPartition('x') } } }),
    hook({ explicit: { nodeIntegration: true }, uncarried: { sandbox: 'a Date' }, preload: '/p.js', store: 'x' }));
    const denied = { action: 'deny' };
    assert.deepStrictEqual(answers({ action: 'deny', overrideBrowserWindowOptions: {} }), denied);
    // Genuine, run 52016099374, open-throws: no window, and the app's uncaughtException hears of it
    const mine = () => { throw new Error('mine'); };
    webContents.setWindowOpenHandler(mine);
    assert.deepStrictEqual(await uncaught(() => assert.deepStrictEqual(asked(), denied)), ['mine']);
    const strangest = { action: 'allow', get overrideBrowserWindowOptions() { return mine(); } };
    assert.deepStrictEqual(await uncaught(() => assert.deepStrictEqual(answers(strangest), denied)), ['mine']);
    // spec: Electron v28.3.3 and v44.12.2, lib/browser/api/web-contents.ts _callWindowOpenHandler, read
    const mustBe = 'The window open handler response must be an object';
    const noAction = `${mustBe} with an 'action' property of 'allow' or 'deny'.`;
    const said = [], { error } = console;
    console.error = (text) => said.push(text);
    try {
      for (const [strange, why] of [[undefined, `${mustBe}, but was instead of type 'undefined'.`], ['allow', `${mustBe}, but was instead of type 'string'.`],
        [Object.assign(() => {}, { action: 'allow' }), `${mustBe}, but was instead of type 'function'.`], [null, `${mustBe}, but was instead null.`],
        [{}, noAction], [{ action: 'Allow' }, noAction], [{ action: true }, noAction]]) {
        said.length = 0;
        assert.deepStrictEqual(answers(strange), denied);
        assert.deepStrictEqual(said, [why]);
      }
    } finally { console.error = error; }
    assert.deepStrictEqual(answers({ action: 'allow', overrideBrowserWindowOptions: 'text' }), hook());
    // _blank is no name (HTML, "the rules for choosing a navigable")
    for (const [target, frameName] of [['mine', 'mine'], ['_BLANK', ''], ['', ''], [undefined, '']]) {
      let given = null;
      webContents.setWindowOpenHandler((details) => { given = details; return { action: 'deny' }; });
      host.channel.handlers.get('window.openRequest')({ windowId: id, url: 'http://unit.invalid/', frameName: target });
      assert.deepStrictEqual(given, { url: 'http://unit.invalid/', frameName, features: '', disposition: 'foreground-tab',
        referrer: { url: '', policy: 'strict-origin-when-cross-origin' } });
    }
    // Genuine: a link (link-clicks), and window.open with `popup` (popups). The rest is by Chromium's create_window.cc, read
    for (const [viaLink, features, disposition] of [[true, {}, 'foreground-tab'], [false, {}, 'foreground-tab'], [false, { width: 300 }, 'new-window'],
      [false, { resizable: true }, 'new-window'], [true, { width: 300 }, 'foreground-tab']]) {
      let given = null;
      webContents.setWindowOpenHandler((details) => { given = details; return { action: 'deny' }; });
      host.channel.handlers.get('window.openRequest')({ windowId: id, url: 'http://unit.invalid/', viaLink, features });
      assert.strictEqual(given.disposition, disposition, JSON.stringify([viaLink, features]));
    }
    BrowserWindow.fromId(id).destroy();
    assert.deepStrictEqual(asked(), denied);
  },

  async 'creation counts handlers after reading the window options'() {
    const host = startAttributed(), { BrowserWindow, session } = host.electron;
    new BrowserWindow({ get backgroundColor() {
      session.defaultSession.setPermissionRequestHandler(() => {});
      return 'test';
    } });
    assert.strictEqual(createdBy(host)[0].creation.handlers.permission, true);
  },

  async 'a popup reports handler changes made by the hook and its option getters'() {
    const host = startAttributed(), { BrowserWindow, session } = host.electron;
    const { id, webContents } = new BrowserWindow();
    const ask = () => host.channel.handlers.get('window.openRequest')({ windowId: id, url: 'about:blank', child: true });
    const listener = () => {};
    for (const enabled of [true, false]) {
      webContents.setWindowOpenHandler(() => {
        if (enabled) webContents.on('will-navigate', listener);
        else webContents.off('will-navigate', listener);
        return { action: 'allow', overrideBrowserWindowOptions: {
          get width() {
            session.defaultSession.setPermissionRequestHandler(enabled ? listener : null);
            return 400;
          },
        } };
      });
      assert.deepStrictEqual(ask().handlers, { navigation: enabled, permission: enabled, window_open: true });
    }
    webContents.setWindowOpenHandler(() => {
      webContents.setWindowOpenHandler(null);
      return { action: 'allow', overrideBrowserWindowOptions: { webPreferences: { sandbox: true } } };
    });
    const answer = ask();
    assert.strictEqual(answer.handlers.window_open, false);
    assert.strictEqual(answer.hooks.setWindowOpenHandler.explicit.sandbox, true);
  },

  async 'only an allowed child reserves an id, carrying just window settings alongside the preference hook'() {
    const host = start(), { BrowserWindow } = host.electron;
    const { id, webContents } = new BrowserWindow();
    const ask = () => JSON.parse(JSON.stringify(host.channel.handlers.get('window.openRequest')({
      windowId: id, child: true, url: 'about:blank' })));
    const handlers = { navigation: false, permission: false, window_open: false };
    assert.deepStrictEqual(ask(), { action: 'allow', handlers, hooks: {}, childId: id + 1, options: {} });
    assert.strictEqual(BrowserWindow.fromId(id + 1), null);     // the host needn't accept
    webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
    assert.deepStrictEqual(ask(), { action: 'deny' });
    const reads = [];
    webContents.setWindowOpenHandler(() => ({
      get action() { reads.push('action'); return 'allow'; },
      get overrideBrowserWindowOptions() {
        reads.push('override');
        return {
          show: false, height: 300, title: 'Child',
          get width() { reads.push('width'); return 400; },
          get webPreferences() { reads.push('preferences'); return { partition: 'other' }; },
          get hostedInWindowId() { throw new Error('not a window setting'); },
        };
      },
    }));
    assert.deepStrictEqual(ask(), { action: 'allow', handlers: { ...handlers, window_open: true },
      hooks: { setWindowOpenHandler: { explicit: { partition: 'other' }, store: null, preload: null, uncarried: {} } },
      childId: id + 2, options: { show: false, width: 400, height: 300, title: 'Child' } });
    assert.deepStrictEqual(reads.sort(), ['action', 'override', 'preferences', 'width']);
    webContents.setWindowOpenHandler(() => ({ action: 'allow', overrideBrowserWindowOptions: {
      show: 'false', width: Infinity, height: -1, title: { text: 'Child' } } }));
    assert.deepStrictEqual(ask().options, {});
    assert.strictEqual(new BrowserWindow().id, id + 4);
  },

  async 'a confirmed child is registered once before its first load without asking to create another window'() {
    const host = start(), { app, BrowserWindow, session, webContents } = host.electron;
    const partition = 'persist:mine', opener = new BrowserWindow({ webPreferences: { partition } });
    const url = 'http://unit.invalid/child', options = { width: 400, height: 300, title: 'Child' };
    const popup = { url, frameName: '_blank', viaLink: false, features: { width: 400 } };
    opener.webContents.setWindowOpenHandler(() => ({ action: 'allow', overrideBrowserWindowOptions: options }));
    const { childId } = host.channel.handlers.get('window.openRequest')({ windowId: opener.id, child: true, ...popup });
    const preferences = { partition, sandbox: true, contextIsolation: true };
    const confirmation = { windowId: childId, openerId: opener.id, partition, options, preferences, ...popup };
    const other = new BrowserWindow({}, confirmation, confirmation);
    assert.strictEqual(other.id, opener.id + 2);
    assert.deepStrictEqual(createdBy(host).map(({ windowId }) => windowId), [opener.id, other.id]);
    await settle();
    const heard = [], created = [];
    app.on('web-contents-created', (_, contents) => created.push(contents));
    app.on('browser-window-created', (_, window) => created.push(window));
    opener.webContents.on('did-create-window', (child, details) => {
      heard.push([child, details]);
      child.webContents.once('did-finish-load', () => heard.push(child.webContents.getURL()));
    });
    host.emit('window.childCreated', confirmation);
    host.emit('window.childCreated', confirmation);
    const child = BrowserWindow.fromId(childId);
    assert.ok(child instanceof BrowserWindow);
    assert.strictEqual(child.getTitle(), 'Child');
    assert.deepStrictEqual(child.webContents.getLastWebPreferences(), preferences);
    assert.deepStrictEqual(child.webContents.getWebPreferences(), preferences);
    assert.strictEqual(webContents.fromId(childId), child.webContents);
    assert.strictEqual(child.webContents.session, session.fromPartition(partition));
    assert.deepStrictEqual(createdBy(host), []);
    host.emit('window.didFinishLoad', { windowId: childId, url, loadId: 0 });
    await settle();
    assert.deepStrictEqual(created, [child.webContents, child]);
    assert.deepStrictEqual(heard, [[child, { url, frameName: '', options, disposition: 'new-window',
      referrer: { url: '', policy: 'strict-origin-when-cross-origin' } }], url]);
    host.emit('window.closed', { windowId: childId });
    assert.strictEqual(BrowserWindow.fromId(childId), null);
  },

  async 'a child confirmed after its opener closed is destroyed at the host'() {
    const host = start(), { BrowserWindow } = host.electron;
    const opener = new BrowserWindow(), url = 'about:blank';
    const { childId } = host.channel.handlers.get('window.openRequest')({ windowId: opener.id, child: true, url });
    host.emit('window.closed', { windowId: opener.id });
    host.emit('window.childCreated', { windowId: childId, openerId: opener.id, partition: '', options: {}, url, frameName: '', viaLink: false });
    assert.deepStrictEqual(BrowserWindow.getAllWindows(), []);
    assert.deepStrictEqual(host.take('window.destroy').map(({ p }) => p), [{ windowId: opener.id + 1 }]);
  },

  // spec: electron/runtime/host/EHApp.m answerToUse: -- and a refusal leaves everything as it was
  async 'the app asks before it uses what may be refused, and a refusal changes nothing'() {
    const host = start();
    const { app, net, protocol, session, BrowserWindow } = host.electron;
    const asked = () => host.asked.splice(0).filter(([method]) => method === 'app.accept').map(([, payload]) => payload);
    const refuse = (refuses) => { host.answers['app.accept'] = refuses ? () => ({ refused: 'not in this app' }) : accepts['app.accept']; };
    host.answers['protocol.register'] = () => 1;
    const privileged = (scheme) => {
      protocol.registerStringProtocol(scheme, () => {});
      protocol.unregisterProtocol(scheme);
      return host.asked.filter(([method]) => method === 'protocol.register').pop()[1].privileged;
    };
    // What it asks; and what must be as before if it is refused
    const schemes = [{ scheme: 'One', privileges: { standard: true, secure: 1, stream: false } }, { scheme: 'two' },
      { scheme: 'https', privileges: { bypassCSP: true } }, { scheme: 'three', privileges: Object.assign(Object.create({ codeCache: true }), { mine: 1 }) }];
    const uncarried = {};
    const uses = [
      [() => session.fromPartition('persist:p'), [{ what: 'partition', name: 'persist:p', uncarried }]],
      [() => session.fromPath('/p'), [{ what: 'path', uncarried }]],
      [() => net.request({ url: 'http://unit.invalid/', partition: 'persist:n' }), [{ what: 'partition', name: 'persist:n', uncarried }]],
      [() => protocol.registerSchemesAsPrivileged(schemes),
        ['secure+standard', 'none', 'built-in', 'codeCache+mine'].map((item) => ({ what: 'use', name: 'scheme_privileges', item, uncarried }))],
      [() => app.enableSandbox(), [{ what: 'use', name: 'enable_sandbox', uncarried }]],
    ];
    for (const [use, wanted] of uses) {
      refuse(true);
      asked();
      assert.throws(use, { message: 'not in this app' });
      assert.deepStrictEqual(asked(), wanted.slice(0, 1));
      host.answers['app.accept'] = () => null;
      assert.throws(use, /no answer/);
      asked();
    }
    // The later ones are asked for before the first takes effect
    host.answers['app.accept'] = ({ item }) => (item === 'codeCache+mine' ? { refused: 'not in this app' } : {});
    assert.throws(() => protocol.registerSchemesAsPrivileged(schemes), { message: 'not in this app' });
    refuse(false);
    assert.deepStrictEqual(['one', 'two'].map(privileged), [false, false]);
    for (const [use, wanted] of uses) {
      asked();
      const got = use();
      assert.deepStrictEqual(asked(), wanted);
      if (wanted[0].what === 'partition' && got.cookies) { assert.strictEqual(use(), got); assert.deepStrictEqual(asked(), []); }   // nothing new
    }
    assert.deepStrictEqual(['one', 'two'].map(privileged), [true, true]);
    asked();
    session.fromPartition('');
    new BrowserWindow({ webPreferences: { partition: 'made' } });
    session.fromPartition('made');           // accepted with its window
    assert.deepStrictEqual(asked(), []);
    refuse(true);
    const cut = 'text that is cut or has a NUL in it';
    for (const [strange, what] of [['\ud800', cut], ['a\0b', cut], [5, 'the number 5'], [{}, 'an object'], [5n, 'the bigint 5']]) {
      assert.throws(() => session.fromPartition(strange), { message: 'not in this app' });
      assert.deepStrictEqual(asked(), [{ what: 'partition', uncarried: { name: what } }]);
    }
  },

  // spec: electron/runtime/host/EHAcceptor.h acceptSessionPreload: -- each before any of a call is kept
  async 'a session keeps the preload scripts that are accepted'() {
    const host = start();
    const { session } = host.electron;
    const one = session.fromPartition('x'), other = session.defaultSession;
    const kept = () => host.take('session.setPreloads').map((frame) => frame.p);
    const scripts = (type, ...paths) => paths.map((path) => ({ path, ...type }));
    const asked = () => host.asked.splice(0).filter(([, { what }]) => what === 'sessionPreload').map(([, { path, type }]) => [path, type]);
    one.setPreloads(['/a.js', '/b.js']);
    assert.deepStrictEqual([asked(), kept(), one.getPreloads(), other.getPreloads()],
      [[['/a.js', undefined], ['/b.js', undefined]], [{ partition: 'x', scripts: scripts({}, '/a.js', '/b.js') }], ['/a.js', '/b.js'], []]);
    const id = one.registerPreloadScript({ type: 'frame', filePath: '/c.js' });
    assert.strictEqual(one.registerPreloadScript({ type: 'frame', filePath: '/d.js', id: 'mine' }), 'mine');
    assert.deepStrictEqual([asked(), kept().pop().scripts], [[['/c.js', 'frame'], ['/d.js', 'frame']],
      [...scripts({}, '/a.js', '/b.js'), ...scripts({ type: 'frame' }, '/c.js', '/d.js')]]);
    assert.deepStrictEqual(one.getPreloadScripts(), [{ id, type: 'frame', filePath: '/c.js' }, { id: 'mine', type: 'frame', filePath: '/d.js' }]);
    one.unregisterPreloadScript(id);
    one.setPreloads([]);
    assert.deepStrictEqual(kept().pop(), { partition: 'x', scripts: scripts({ type: 'frame' }, '/d.js') });
    asked();
    assert.throws(() => one.registerPreloadScript({ type: 'frame', filePath: '/e.js', id: 'mine' }), /'mine'/);
    assert.throws(() => one.unregisterPreloadScript(id));
    assert.throws(() => one.registerPreloadScript({ type: 'service-worker', filePath: '/e.js' }), /service-worker/);
    assert.deepStrictEqual(asked(), [['/e.js', 'service-worker']]);
    host.answers['app.accept'] = ({ path }) => (path === '/ok.js' ? {} : { refused: 'not in this app' });
    assert.throws(() => one.setPreloads(['/ok.js', '/bad.js']), { message: 'not in this app' });
    assert.throws(() => one.registerPreloadScript({ type: 'frame', filePath: '/bad.js' }), { message: 'not in this app' });
    assert.deepStrictEqual([kept(), one.getPreloads()], [[], ['/d.js']]);
    host.answers['app.accept'] = accepts['app.accept'];
    other.setPreloads(['/z.js']);
    assert.deepStrictEqual([kept(), one.getPreloads()], [[{ scripts: scripts({}, '/z.js') }], ['/d.js']]);
  },

  // spec: Electron v44.12.2, shell/browser/api/electron_api_session.cc RegisterPreloadScript, read; v28.3.3's SetPreloads keeps any,
  //       and says nothing
  async "a session's preload script with a relative path is refused, or kept and never run"() {
    const host = start();
    const { defaultSession } = host.electron.session;
    const kept = () => host.take('session.setPreloads').map((frame) => frame.p.scripts);
    const asked = () => host.asked.splice(0).filter(([, { what }]) => what === 'sessionPreload').length;
    assert.throws(() => defaultSession.registerPreloadScript({ type: 'frame', filePath: 'a/b.js' }),
      { message: 'Preload script must have absolute path: a/b.js' });
    assert.deepStrictEqual([kept(), asked(), defaultSession.getPreloadScripts()], [[], 0, []]);
    const said = [], { error } = console;
    console.error = (text) => said.push(text);
    try { defaultSession.setPreloads(['r.js', '/a.js']); } finally { console.error = error; }
    assert.deepStrictEqual([said, kept(), asked(), defaultSession.getPreloads()],
      [['preload script must have absolute path: r.js'], [[{ path: '/a.js' }]], 1, ['r.js', '/a.js']]);
  },

  // spec: electron/content/grammar.md "Switches whose names cannot be read" -- the app terminates at the call
  async 'a switch or argument that is refused ends the app at the call'() {
    const host = start();
    const { commandLine } = host.electron.app;
    const { exit } = process;
    const ends = [], uncarried = {};
    process.exit = (code) => { ends.push(code); throw new Error('ended'); };
    const asked = () => host.asked.splice(0).map(([, payload]) => payload);
    try {
      let reads = 0;
      commandLine.appendSwitch({ toString: () => `name${++reads}` }, 5);
      commandLine.appendSwitch('alone');
      commandLine.appendArgument('--argument');
      assert.deepStrictEqual(asked(), [{ what: 'switch', name: 'name1', value: '5', uncarried }, { what: 'switch', name: 'alone', value: undefined, uncarried },
        { what: 'argument', value: '--argument', uncarried }]);
      assert.deepStrictEqual([commandLine.getSwitchValue('name1'), commandLine.hasSwitch('alone'), commandLine.getArguments()], ['5', true, ['--argument']]);
      for (const answer of [{ refused: 'not in this app' }, null]) {
        host.answers['app.accept'] = () => answer;
        assert.throws(() => commandLine.appendSwitch('bad', 'x'), /ended/);
        assert.throws(() => commandLine.appendArgument('--bad'), /ended/);
      }
      asked();
      assert.throws(() => commandLine.appendSwitch('cut', '\ud800'), /ended/);      // not as if it had no value
      assert.deepStrictEqual(asked(), [{ what: 'switch', name: 'cut', uncarried: { value: 'text that is cut or has a NUL in it' } }]);
      assert.deepStrictEqual([commandLine.hasSwitch('bad'), commandLine.hasSwitch('cut'), commandLine.getArguments()], [false, false, ['--argument']]);
      assert.deepStrictEqual(ends, [1, 1, 1, 1, 1]);
      process.exit = () => {};       // an app's own, which does nothing, or does it later
      host.answers['app.accept'] = () => ({ refused: 'not in this app' });
      assert.throws(() => commandLine.appendSwitch('bad'), { message: 'not in this app' });
      assert.throws(() => commandLine.appendArgument('--bad'), { message: 'not in this app' });
      assert.deepStrictEqual([commandLine.hasSwitch('bad'), commandLine.getArguments()], [false, ['--argument']]);
    } finally { process.exit = exit; }
  },

  // spec: Task 8B -- a large queued frame before callSync must still drain in order without stalling or spinning
  async 'a large frame before callSync drains in order over a real socketpair'() {
    const script = `
      const { Channel } = require(process.argv[1]);
      const ch = new Channel(3);
      const big = 'x'.repeat(131072);
      process.stdout.write('READY\\n');
      const cpu0 = process.cpuUsage();
      const t0 = Date.now();
      ch.post('window.send', { seq: 1, data: big });
      const r = ch.callSync('window.state', { seq: 2, windowId: 1, what: 'isVisible' }, 5000);
      const wall = Date.now() - t0;
      const cpu = process.cpuUsage(cpu0);
      console.log(JSON.stringify({ r, wall, cpuMs: Math.round((cpu.user + cpu.system) / 1000), pending: ch.outQueue.length - ch.outHead }));
      process.exit(0);
    `;
    const child = spawn(process.execPath, ['-e', script, path.join(ROOT, 'js/channel.js')], {
      stdio: ['ignore', 'pipe', 'pipe', 'pipe'],
    });
    const peer = child.stdio[3];
    peer.on('error', () => {});
    peer.pause();
    const received = [];
    let readyResolve;
    const ready = new Promise((resolve) => { readyResolve = resolve; });
    const childDone = new Promise((resolve, reject) => {
      let out = '', err = '', sawReady = false;
      child.stdout.on('data', (d) => {
        out += d;
        if (!sawReady && out.includes('READY\n')) {
          sawReady = true;
          out = out.replace('READY\n', '');
          readyResolve();
        }
      });
      child.stderr.on('data', (d) => { err += d; });
      child.on('close', (code) => {
        readyResolve();
        if (code !== 0) reject(new Error(`exit ${code}: ${err}`));
        else resolve(JSON.parse(out.trim()));
      });
    });
    await ready;
    await new Promise((resolve) => setTimeout(resolve, 200));
    let buf = '';
    peer.on('data', (chunk) => {
      buf += chunk.toString('utf8');
      const lines = buf.split('\n');
      buf = lines.pop();
      for (const line of lines) {
        if (!line) continue;
        const frame = JSON.parse(line);
        received.push({ seq: frame.p.seq, len: frame.p.data ? frame.p.data.length : 0 });
        if (frame.id) peer.write(`${JSON.stringify({ t: 'res', id: frame.id, ok: true, r: true })}\n`);
      }
    });
    peer.resume();
    try {
      const res = await childDone;
      assert.strictEqual(res.r, true);
      assert.strictEqual(res.pending, 0);
      assert.ok(res.wall >= 150, `reader did not actually pause before drain: ${res.wall}ms`);
      assert.ok(res.cpuMs < 80, `high CPU under backpressure: ${res.cpuMs}ms during ${res.wall}ms wall`);
      assert.deepStrictEqual(received, [{ seq: 1, len: 131072 }, { seq: 2, len: 0 }]);
    } finally {
      peer.destroy();
      child.kill();
    }
  },

  // spec: Task 8B -- window lifecycle getters are seeded at creation and updated by events without polling window.state
  async 'window lifecycle state is event-driven across transitions, close, and multiple windows'() {
    const host = start();
    const { BrowserWindow } = host.electron;
    host.answers['window.create'] = ({ windowId }) => ({
      windowId, partition: '',
      state: windowId === 1
        ? { isVisible: true, isFocused: true, isMinimized: false, isMaximized: false, isFullScreen: false }
        : { isVisible: false, isFocused: false, isMinimized: false, isMaximized: false, isFullScreen: false },
    });
    const first = new BrowserWindow();
    const second = new BrowserWindow();
    const seen = [];
    for (const ev of ['show', 'hide', 'focus', 'blur', 'minimize', 'restore', 'maximize', 'unmaximize', 'enter-full-screen', 'leave-full-screen']) {
      first.on(ev, () => seen.push(`1:${ev}`));
      second.on(ev, () => seen.push(`2:${ev}`));
    }
    const readAll = (w) => ({
      v: w.isVisible(), f: w.isFocused(), min: w.isMinimized(), max: w.isMaximized(), fs: w.isFullScreen(),
    });
    host.asked = [];
    assert.deepStrictEqual(readAll(first), { v: true, f: true, min: false, max: false, fs: false });
    assert.deepStrictEqual(readAll(second), { v: false, f: false, min: false, max: false, fs: false });
    assert.strictEqual(first.isNormal(), true);

    host.emit('window.blur', { windowId: first.id });
    host.emit('window.show', { windowId: second.id });
    host.emit('window.show', { windowId: second.id });   // duplicate event does not double-emit
    host.emit('window.focus', { windowId: second.id });
    host.emit('window.minimize', { windowId: first.id });
    host.emit('window.maximize', { windowId: second.id });
    host.emit('window.enterFullScreen', { windowId: second.id });
    assert.deepStrictEqual(readAll(first), { v: true, f: false, min: true, max: false, fs: false });
    assert.deepStrictEqual(readAll(second), { v: true, f: true, min: false, max: true, fs: true });
    assert.strictEqual(first.isNormal(), false);
    assert.strictEqual(second.isNormal(), false);

    host.emit('window.restore', { windowId: first.id });
    host.emit('window.unmaximize', { windowId: second.id });
    host.emit('window.leaveFullScreen', { windowId: second.id });
    second.hide();
    host.emit('window.hide', { windowId: second.id });   // host confirmation does not double-emit
    assert.deepStrictEqual(readAll(first), { v: true, f: false, min: false, max: false, fs: false });
    assert.deepStrictEqual(readAll(second), { v: false, f: false, min: false, max: false, fs: false });

    // window.resize carries authoritative isMaximized state to avoid manual-drag drift.
    host.emit('window.resize', { windowId: first.id, isMaximized: true });
    assert.strictEqual(first.isMaximized(), true);
    host.emit('window.resize', { windowId: first.id, isMaximized: false });
    assert.strictEqual(first.isMaximized(), false);

    // minimize clears stale focus.
    host.emit('window.focus', { windowId: first.id });
    assert.strictEqual(first.isFocused(), true);
    host.emit('window.minimize', { windowId: first.id });
    assert.strictEqual(first.isFocused(), false);
    assert.strictEqual(first.isMinimized(), true);

    // show/hide are no-ops on destroyed windows and windowless views (guarded even if invoked via prototype).
    const view = new host.electron.BrowserView();
    host.sent = [];
    assert.strictEqual(view.show, undefined);
    assert.strictEqual(view.hide, undefined);
    host.emit('window.show', { windowId: view.id });
    assert.deepStrictEqual(host.sent.filter((f) => f.m === 'window.show' || f.m === 'window.hide'), []);

    // window.childCreated seeds lifecycle state.
    const { childId } = host.channel.handlers.get('window.openRequest')({ windowId: second.id, child: true, url: 'about:blank' });
    host.emit('window.childCreated', {
      windowId: childId, openerId: second.id, partition: '', options: {}, url: 'about:blank', frameName: '', viaLink: false,
      state: { isVisible: true, isFocused: true, isMinimized: false, isMaximized: false, isFullScreen: false },
    });
    const adopted = BrowserWindow.fromId(childId);
    assert.deepStrictEqual(readAll(adopted), { v: true, f: true, min: false, max: false, fs: false });

    host.emit('window.closed', { windowId: first.id });
    host.sent = [];
    first.show();
    first.hide();
    assert.deepStrictEqual(host.sent.filter((f) => f.m === 'window.show' || f.m === 'window.hide'), []);
    assert.deepStrictEqual(readAll(first), { v: false, f: false, min: false, max: false, fs: false });
    assert.deepStrictEqual(readAll(second), { v: false, f: false, min: false, max: false, fs: false });
    assert.deepStrictEqual(host.asked.filter(([m]) => m === 'window.state'), []);
    assert.deepStrictEqual(seen, [
      '1:blur', '2:show', '2:focus', '1:minimize', '2:maximize', '2:enter-full-screen',
      '1:restore', '2:unmaximize', '2:leave-full-screen', '2:blur', '2:hide',
      '1:focus', '1:blur', '1:minimize',
    ]);
  },

  // spec: electron/runtime/host/EHMainProcess.h stopWithCompletion: -- the host asks for it by closing the channel
  async "the app's process ends with the channel, whatever the app has for process.exit"() {
    let code = null;
    await assert.rejects(runApp(`() => { process.exit = () => {}; setInterval(() => {}, 1000); new (require('electron').BrowserWindow)(); }`, (frame, write, child) => {
      child.on('exit', (status) => { code = status; });
      child.stdio[3].end();
      setTimeout(() => child.kill('SIGKILL'), 3000);
    }), /it exited/);
    assert.strictEqual(code, 0);
  },

  async 'a utility process starts once it is accepted, and the host hears that it has'() {
    const host = start();
    const { utilityProcess } = host.electron;
    const started = path.join(home, 'started'), script = path.join(home, 'child.js');
    fs.writeFileSync(script, `require('fs').writeFileSync(${JSON.stringify(started)}, 'yes')`);
    const child_process = require('child_process'), { fork } = child_process;
    let forks = 0;
    child_process.fork = (...args) => { forks++; return fork(...args); };
    try {
      for (const [answer, says] of [[{ refused: 'not in this app' }, /^not in this app$/], [null, /no answer/]]) {
        host.answers['process.accept'] = () => answer;
        assert.throws(() => utilityProcess.fork(script), { message: says });
      }
    } finally { child_process.fork = fork; }
    assert.strictEqual(forks, 0);
    const told = () => host.sent.splice(0).filter(({ m }) => m.startsWith('process.')).map(({ m, p }) => [m, p.processId]);
    assert.deepStrictEqual(told(), [['process.notMade', 1], ['process.notMade', 2]]);     // the answer may only have been late
    host.answers['process.accept'] = accepts['process.accept'];
    host.asked = [];
    const child = utilityProcess.fork(script);
    await new Promise((resolve) => child.on('exit', resolve));
    assert.strictEqual(fs.readFileSync(started, 'utf8'), 'yes');
    assert.deepStrictEqual(JSON.parse(JSON.stringify(host.asked)), [['process.accept', { processId: 3, creation: { kind: 'utility-process',
      handlers: { navigation: false, permission: false, window_open: false }, explicit: {}, store: null, preload: null, uncarried: {} } }]]);
    assert.deepStrictEqual(told(), [['process.made', 3]]);
    // One that never starts: at once, and later
    assert.throws(() => utilityProcess.fork(script, [], { cwd: 5 }), { code: 'ERR_INVALID_ARG_TYPE' });
    const lost = utilityProcess.fork(script, [], { cwd: path.join(home, 'nowhere') });
    assert.deepStrictEqual(told(), [['process.notMade', 4]]);
    await new Promise((resolve) => lost.once('error', resolve));
    await settle();
    assert.deepStrictEqual(told(), [['process.notMade', 5]]);
    // Not before the child runs, which it doesn't yet when fork returns
    const running = utilityProcess.fork(script);
    assert.deepStrictEqual(told(), []);
    await new Promise((resolve) => running.child.once('spawn', resolve));
    await settle();
    assert.deepStrictEqual(told(), [['process.made', 6]]);
    // An error of a child that has started isn't that it hasn't
    running.once('error', () => {});
    running.child.emit('error', new Error('mine'));
    assert.deepStrictEqual(told(), []);
    await new Promise((resolve) => running.child.once('exit', resolve));
  },

  async '@electron/remote is asked for before the app gets it'() {
    const got = await runApp(`(electron, report) => {
      const tries = [];
      for (const name of ['@electron/remote', '@electron/remote/main']) try { tries.push(typeof require(name).enable); } catch (error) { tries.push(error.message); }
      report(tries);
    }`, () => {});
    assert.deepStrictEqual(got, ['function', 'function']);
    assert.deepStrictEqual(sentByLastApp.filter((frame) => frame.m === 'app.accept').map((frame) => frame.p),
      Array(2).fill({ what: 'use', name: 'remote_package', uncarried: {} }));
    const { 'app.accept': accept } = accepts;
    accepts['app.accept'] = () => ({ refused: 'not in this app' });
    try {
      assert.deepStrictEqual(await runApp(`(electron, report) => {
        try { require('@electron/remote'); report('it has it'); } catch (error) { report(error.message); }
      }`, () => {}), 'not in this app');
    } finally { accepts['app.accept'] = accept; }
  },

  // spec: electron/runtime/host/EHMainProcess.h didReceiveCommand: -- as after an exception in the host
  'an error of the host allows nothing'() {
    const { channel, end } = wired();
    fs.writeSync(end, `${JSON.stringify({ t: 'res', id: 1, ok: false, e: 'NSInvalidArgumentException: no' })}\n`);
    assert.throws(() => askUse(channel, 'use', { name: 'remote_package' }), /there is no answer/);
  },

  // import finds the package's own module if nobody stands in the way; and what else an app imports is as it was
  async 'an import of @electron/remote is asked for too'() {
    const app = `(electron, report) => {
      const fs = require('fs'), path = require('path');
      const its = path.join(__dirname, 'node_modules/@electron/remote');
      fs.mkdirSync(path.join(its, 'main'), { recursive: true });
      for (const at of [its, path.join(its, 'main')]) fs.writeFileSync(path.join(at, 'index.js'), "exports.enable = 1;");
      fs.writeFileSync(path.join(__dirname, 'other.cjs'), 'exports.other = 1; exports.filename = __filename;');
      fs.writeFileSync(path.join(__dirname, 'app.mjs'), [
        "import { other, filename } from './other.cjs'; import fs, { readFileSync } from 'node:fs'; import { createRequire } from 'module';",
        "const tries = [other, filename.endsWith('other.cjs'), fs.readFileSync === readFileSync, import.meta.url.endsWith('app.mjs')];",
        "for (const name of ['@electron/remote', '@electron/remote/main', '@electron/remote/main/index.js']) {",
        "  try { const got = await import(name); tries.push(typeof got.enable, typeof got.default.enable); } catch (error) { tries.push(error.message); }",
        "}",
        "try { tries.push(typeof createRequire(import.meta.url)('@electron/remote').enable); } catch (error) { tries.push(error.message); }",
        "export default tries;"].join(''));
      // Where it is isn't a use
      for (const name of ['@electron/remote/main', '@electron/remote']) {
        const at = require.resolve(name);
        if (!at.endsWith(path.join(name, 'index.js'))) return report(at);
      }
      import(path.join(__dirname, 'app.mjs')).then((got) => report(got.default), (error) => report(error.stack));
    }`;
    const names = () => sentByLastApp.filter((frame) => frame.m === 'app.accept').map((frame) => frame.p.name);
    assert.deepStrictEqual(await runApp(app, () => {}), [1, true, true, true, 'function', 'function', 'function', 'function', 'function', 'function', 'function']);
    assert.deepStrictEqual(names(), Array(4).fill('remote_package'));
    const { 'app.accept': accept } = accepts;
    accepts['app.accept'] = () => ({ refused: 'not in this app' });
    try { assert.deepStrictEqual(await runApp(app, () => {}), [1, true, true, true, ...Array(4).fill('not in this app')]); }
    finally { accepts['app.accept'] = accept; }
  },

  async 'a preference is found wherever Electron would find it, and read once'() {
    const host = start();
    const { BrowserWindow } = host.electron;
    const explicit = (webPreferences) => { new BrowserWindow({ webPreferences }); return createdBy(host).pop().creation.explicit; };
    class Base { get sandbox() { return false; } }
    class Mine extends Base { constructor() { super(); this.webviewTag = true; } }
    assert.deepStrictEqual(explicit(new Mine()), { webviewTag: true, sandbox: false });
    const hidden = Object.defineProperty({}, 'nodeIntegration', { value: true });
    assert.deepStrictEqual(explicit(hidden), { nodeIntegration: true });
    let reads = 0;
    assert.deepStrictEqual(explicit({ get nodeIntegration() { return ++reads > 1; } }), { nodeIntegration: false });
    assert.strictEqual(reads, 1);
    Object.prototype.webviewTag = true;
    try { assert.deepStrictEqual(explicit({}), { webviewTag: true }); } finally { delete Object.prototype.webviewTag; }
    // A function that it inherits isn't something that the app gave here: it is a class's method, or a library's addition to every
    // object. Its own is, and so is anything else that it inherits
    class Methods { constructor() { this.sandbox = true; } asked() {} static x() {} }
    Object.prototype.later = function later() {};
    try {
      for (const given of [{ sandbox: true }, new Methods()]) {
        new BrowserWindow({ webPreferences: given });
        const { explicit: named, uncarried } = createdBy(host).pop().creation;
        assert.deepStrictEqual([named, uncarried], [{ sandbox: true }, {}]);
      }
      new BrowserWindow({ webPreferences: { later: () => {} } });
      new BrowserWindow({ webPreferences: Object.create({ sandbox: new Date(0) }) });
      assert.deepStrictEqual(createdBy(host).map(({ creation }) => creation.uncarried), [{ later: 'a function' }, { sandbox: 'a Date' }]);
    } finally { delete Object.prototype.later; }
  },

  // spec: electron/content/grammar.md "Handlers"
  async 'a creation says which handlers the app has now'() {
    const host = start();
    const { session, BrowserWindow } = host.electron;
    const handlers = () => { const window = new BrowserWindow(); const { creation } = createdBy(host).pop(); window.destroy(); return creation.handlers; };
    const none = { navigation: false, permission: false, window_open: false };
    assert.deepStrictEqual(handlers(), none);
    const { webContents } = new BrowserWindow(), listener = () => {};
    for (const event of ['will-navigate', 'will-frame-navigate', 'will-redirect']) {
      webContents.on(event, listener);
      assert.deepStrictEqual(handlers(), { ...none, navigation: true }, event);
      webContents.off(event, listener);
    }
    webContents.setWindowOpenHandler(listener);
    assert.deepStrictEqual(handlers(), { ...none, window_open: true });
    webContents.setWindowOpenHandler(null);
    webContents.on('new-window', listener);
    assert.deepStrictEqual(handlers(), { ...none, window_open: true });
    webContents.off('new-window', listener);
    for (const set of ['setPermissionRequestHandler', 'setPermissionCheckHandler', 'setDevicePermissionHandler', 'setBluetoothPairingHandler',
      'setDisplayMediaRequestHandler', 'setUSBProtectedClassesHandler']) {
      session.fromPartition('x')[set](listener);
      assert.deepStrictEqual(handlers(), { ...none, permission: true }, set);
      session.fromPartition('x')[set](null);
      assert.deepStrictEqual(handlers(), none, set);
    }
  },

  // spec: EHEngine.h dataStoreForPartition: -- "nil if it can't be kept apart, and then the window must be refused"
  // spec: electron/runtime/host/EHAcceptor.h -- and so must one that isn't accepted, or that nobody answers for
  async 'a window or view that is refused throws in the app and leaves nothing'() {
    const host = start();
    const { app, session, webContents, BrowserWindow, BrowserView, WebContentsView } = host.electron;
    const told = [];
    for (const name of ['web-contents-created', 'browser-window-created']) app.on(name, () => told.push(name));
    const intervals = [], { setInterval } = global;
    global.setInterval = (...args) => { intervals.push(args); return setInterval(...args); };
    const of = (partition) => ({ webPreferences: { partition } });
    try {
      for (const [answer, says] of [[{ refused: 'because of: sandbox' }, /^because of: sandbox$/], [null, /no answer/]]) {
        host.answers['window.create'] = () => answer;
        for (const make of [() => new BrowserWindow(of('x')), () => new BrowserWindow(), () => new BrowserView(of('x')), () => new WebContentsView(of('x'))]) {
          assert.throws(make, { message: says });
          assert.deepStrictEqual(host.take('window.destroy').length, 1);    // it may have been made too late to answer
        }
      }
      await settle();
      assert.deepStrictEqual([BrowserWindow.getAllWindows(), webContents.getAllWebContents(), told, intervals, host.sent], [[], [], [], [], []]);
      host.answers['window.create'] = accepts['window.create'];
      const window = new BrowserWindow(of('y'));
      assert.deepStrictEqual(BrowserWindow.getAllWindows(), [window]);
      assert.strictEqual(window.webContents.session, session.fromPartition('y'));
    } finally { global.setInterval = setInterval; }
  },

  // What an app sets in one session is no other's, and what the host asks is answered by the session that it is about
  async 'each session has its own handlers and settings'() {
    const host = start({ userAgent: 'Unit' }), { session, BrowserWindow } = host.electron;
    const windowIn = (webPreferences) => new BrowserWindow({ webPreferences });
    const x = session.fromPartition('x'), y = session.fromPartition('y'), other = session.defaultSession, heard = [];
    const inX = windowIn({ partition: 'x' }), inY = windowIn({ partition: 'y' }), inOther = windowIn({});

    const permission = (window, requestId) => {
      host.emit('window.asksPermission', { windowId: window.id, requestId, permission: 'media', url: 'https://a.example/', isMainFrame: true });
      return host.take('window.answerPermission').map((frame) => frame.p);
    };
    const answered = (window, requestId, allow) => [{ windowId: window.id, requestId, allow }];
    assert.deepStrictEqual(permission(inX, 1), answered(inX, 1, false));       // no handler: grammar.md "Handlers"
    x.setPermissionRequestHandler((contents, ...rest) => { heard.push([contents.id, rest[0], rest[2]]); rest[1](true); });
    assert.deepStrictEqual(permission(inX, 2), answered(inX, 2, true));
    assert.deepStrictEqual(heard.splice(0), [[inX.webContents.id, 'media', { requestingUrl: 'https://a.example/', isMainFrame: true }]]);
    for (const window of [inY, inOther]) assert.deepStrictEqual(permission(window, 3), answered(window, 3, false));
    let later = null;
    other.setPermissionRequestHandler((contents, kind, callback) => { later = callback; });
    assert.deepStrictEqual([permission(inOther, 4), permission(inX, 5), permission(inY, 6)], [[], answered(inX, 5, true), answered(inY, 6, false)]);
    later(true);
    assert.deepStrictEqual(host.take('window.answerPermission').map((frame) => frame.p), answered(inOther, 4, true));
    other.setPermissionRequestHandler(null);
    assert.deepStrictEqual([permission(inX, 7), permission(inOther, 8)], [answered(inX, 7, true), answered(inOther, 8, false)]);
    x.setPermissionRequestHandler(() => { throw new Error('mine'); });
    assert.deepStrictEqual(await uncaught(() => assert.deepStrictEqual(permission(inX, 9), [])), ['mine']);
    // one session's handler counts, whatever another gives up
    y.setPermissionCheckHandler(() => true); other.setPermissionCheckHandler(null); x.setPermissionRequestHandler(null);
    createdBy(host);
    windowIn({});
    assert.strictEqual(createdBy(host)[0].creation.handlers.permission, true);
    y.setPermissionCheckHandler(null);
    windowIn({});
    assert.strictEqual(createdBy(host)[0].creation.handlers.permission, false);

    heard.length = 0;
    const filters = () => host.take('webRequest.setFilters').map((frame) => frame.p);
    const dispatch = (told) => host.channel.handlers.get('webRequest.dispatch')({ stage: 'beforeRequest', url: 'https://a.example/', ...told });
    x.webRequest.onBeforeRequest({ urls: ['*'] }, (details, callback) => callback({ cancel: true }));
    assert.deepStrictEqual([dispatch({ partition: 'x' }), dispatch({ partition: 'y' }), dispatch({})], [{ cancel: true }, {}, {}]);
    other.webRequest.onBeforeRequest((details, callback) => callback({ redirectURL: 'https://b.example/' }));
    assert.deepStrictEqual([dispatch({ partition: 'x' }), dispatch({})], [{ cancel: true }, { redirectURL: 'https://b.example/' }]);
    other.webRequest.onBeforeRequest(null);
    assert.deepStrictEqual([dispatch({ partition: 'x' }), dispatch({})], [{ cancel: true }, {}]);
    assert.deepStrictEqual(filters(), [{ stage: 'beforeRequest', patterns: ['*'], partition: 'x' }, { stage: 'beforeRequest', patterns: [] },
      { stage: 'beforeRequest', patterns: null }]);
    for (const [one, name] of [[x, 'x'], [other, '']]) one.webRequest.onCompleted(() => heard.push(name));
    host.emit('webRequest.event', { stage: 'completed', partition: 'x' });
    host.emit('webRequest.event', { stage: 'completed' });
    host.emit('webRequest.event', { stage: 'completed', partition: 'y' });
    assert.deepStrictEqual(heard.splice(0), ['x', '']);

    for (const [one, name] of [[x, 'x'], [other, '']]) one.on('will-download', (event, item, contents) => heard.push([name, contents && contents.id]));
    x.setDownloadPath('/x'); other.setDownloadPath('/other');
    const paths = [{ partition: 'x' }, { partition: 'y' }, {}].map((told, i) =>
      host.channel.handlers.get('download.willDownload')({ downloadId: i + 1, filename: 'f', ...told }).savePath);
    assert.deepStrictEqual([paths, heard.splice(0)], [['/x/f', null, '/other/f'], [['x', inX.webContents.id], ['', inOther.webContents.id]]]);

    x.setUserAgent('X');
    assert.deepStrictEqual([x, y, other].map((one) => one.getUserAgent()), ['X', 'Unit', 'Unit']);
    host.take('window.setSpellChecking');
    x.setSpellCheckerEnabled(false);
    assert.deepStrictEqual([host.take('window.setSpellChecking').map((frame) => frame.p.windowId), x.isSpellCheckerEnabled(), other.isSpellCheckerEnabled()],
      [[inX.id], false, true]);

    const nextWindow = windowIn({ session: x }), named = windowIn({ partition: 'x' });
    windowIn({ partition: 'y' });
    windowIn({});
    assert.deepStrictEqual(host.take('window.setUserAgent').map((frame) => frame.p),
      [nextWindow, named].map(({ id }) => ({ windowId: id, userAgent: 'X' })));
    assert.deepStrictEqual(host.take('window.setSpellChecking').map((frame) => frame.p),
      [nextWindow, named].map(({ id }) => ({ windowId: id, enabled: false })));
    x.setUserAgent('next');
    assert.deepStrictEqual([inX, nextWindow, named, windowIn({ partition: 'x' })].map((w) => w.webContents.getUserAgent()),
      ['Unit', 'X', 'X', 'next']);
    nextWindow.webContents.setUserAgent('override');
    assert.strictEqual(nextWindow.webContents.getUserAgent(), 'override');
  },

  // Regression for Task 10 M1. Require whole labels even when the engine matches substrings.
  async 'cookie domains include the domain and its subdomains only'() {
    const host = start();
    const jar = host.electron.session.fromPartition('one').cookies;
    await assert.rejects(jar.get({ domain: 7 }), TypeError);
    assert.deepStrictEqual(host.take('cookies.get'), []);
    const entries = ['example.com', '.Example.COM', 'a.example.com', 'badexample.com', 'example.com.evil.net']
      .map((domain) => ({ domain, name: 'n' }));
    for (const domain of ['example.com', '.EXAMPLE.com']) {
      const filter = Object.freeze({ domain, name: 'n' });
      const pending = jar.get(filter);
      const [frame] = host.take('cookies.get');
      host.answer(frame, entries);
      assert.deepStrictEqual(await pending, entries.slice(0, 3));
      assert.deepStrictEqual(frame.p, { name: 'n', partition: 'one' });
    }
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
    const [one, two] = [{ name: 'one', value: '1' }, { name: 'two', value: '2' }];
    host.emit('cookies.changed', { cookie: one, cause: 'explicit', partition: 'persist:a' });
    host.emit('cookies.changed', { cookie: two, cause: 'overwrite', removed: true });
    host.emit('cookies.changed', { cookie: one, cause: 'explicit', partition: 'persist:nobody' });
    assert.deepStrictEqual(heard, [['a', one, 'explicit', false], ['a again', one, 'explicit', false], ['default', two, 'overwrite', true]]);
  },

  // As Electron: set gives nothing, or rejects with the engine's reason
  async 'cookies.set rejects for a cookie that is not set'() {
    const host = start();
    const { cookies } = host.electron.session.defaultSession;
    const said = (tell) => { const set = cookies.set({ url: 'http://a', name: 'n' }); tell(host.take('cookies.set')[0]); return set; };
    assert.strictEqual(await said((frame) => host.answer(frame, null)), undefined);
    await assert.rejects(said((frame) => host.fail(frame, 'no such cookie')), /no such cookie/);
  },

  // spec: EHEngine.h setCookieObserver: -- the engine says what happened, and the app hears its own release's name for it. Genuine
  //       28.3.3 and 44.12.2 (run 51949593053, stores); the boundary, 41.0.0, and what keeps its value and changes otherwise, by reading
  async 'a cookie\'s change is told in the words of the app\'s release'() {
    const host = start();
    const heard = [];
    host.electron.session.defaultSession.cookies.on('changed', (event, cookie, cause, removed) => heard.push([cookie, cause, removed]));
    const before = Object.getOwnPropertyDescriptor(process.versions, 'electron');
    const said = (version, change) => {
      Object.defineProperty(process.versions, 'electron', { value: version, configurable: true });
      heard.length = 0;
      host.emit('cookies.changed', { cookie: { name: 'a', value: '1' }, ...change });
      assert.strictEqual(heard.length, 1);
      return heard[0];
    };
    try {
      const old = ['explicit', 'explicit', 'explicit', 'explicit'];
      const now = ['inserted', 'inserted-no-change-overwrite', 'inserted-no-value-change-overwrite', 'inserted'];
      for (const [version, names] of [['28.3.3', old], ['40.10.5', old], ['28.0.0-webkit', old], [undefined, old],
        ['41.0.0', now], ['44.12.2', now], ['100.0.0', now]]) {
        const causes = ['explicit', 'unchanged', 'unchanged-value', 'constructor'];     // the last is none that an engine may give
        assert.deepStrictEqual(causes.map((cause) => said(version, { cause })[1]), names, version);
        for (const [cause, name] of [['explicit', 'explicit'], ['overwrite', 'overwrite'], ['constructor', 'explicit'], [undefined, 'explicit']])
          assert.deepStrictEqual(said(version, { cause, removed: true }), [{ name: 'a', value: '1' }, name, true]);
        assert.strictEqual(said(version, { cause: 'overwrite' })[1], 'overwrite');      // WebKit1's
      }
      assert.deepStrictEqual(said('44.12.2', { cookie: { name: 'a' }, cause: 'explicit', removed: true }), [{ name: 'a', value: '' }, 'explicit', true]);
    } finally {
      delete process.versions.electron;
      if (before) Object.defineProperty(process.versions, 'electron', before);
    }
  },

  async 'an invoke is answered to the document that asked'() {
    const host = startAttributed();
    const { ipcMain, BrowserWindow } = host.electron;
    const { id } = new BrowserWindow();
    const waiting = [];
    ipcMain.handle('ask', (event, name) => new Promise((resolve) => waiting.push(() => resolve(`${name}'s`))));
    const one = documentOf(host, id, 'd1', 'http://one.invalid/'), two = documentOf(host, id, 'd2', 'http://two.invalid/');
    one.say('invoke', 'ask', ['one'], 1);
    two.say('invoke', 'ask', ['two'], 1);       // the same id, in the document that replaced it
    await settle();
    waiting[1](); waiting[0]();
    await settle();
    assert.deepStrictEqual(sentTo(host), [
      { windowId: id, documentId: 'd2', requestId: 1, ok: true, value: "two's" },
      { windowId: id, documentId: 'd1', requestId: 1, ok: true, value: "one's" },   // the engine drops it: that one has gone
    ]);
  },

  // spec: Electron 44.12.2, lib/browser/api/web-contents.ts, by reading: a handler's error crosses as its text
  async 'an invoke that fails says why, whatever failed'() {
    const host = startAttributed();
    const { ipcMain, BrowserWindow } = host.electron;
    const { id } = new BrowserWindow();
    const page = documentOf(host, id, 'd', 'http://a.invalid/');
    ipcMain.handle('throws', () => { throw new RangeError('no'); });
    ipcMain.handle('text', () => { throw 'just text'; });
    ipcMain.handle('function', () => () => {});
    ['throws', 'text', 'function', 'nobody'].forEach((channel, at) => page.say('invoke', channel, [], at));
    host.emit('ipc.rendererAsync', { channel: 'throws', mode: 'invoke', requestId: 9, args: 'not clone text', windowId: id, frame: page.frame });
    await settle();
    const answers = new Map(sentTo(host).map((each) => [each.requestId, each]));
    for (const [at, why] of [[0, /^RangeError: no$/], [1, /^just text$/], [2, /could not be cloned/], [3, /^Error: No handler registered for 'nobody'$/], [9, /deserialize/]]) {
      assert.strictEqual(answers.get(at).ok, false, String(at));
      assert.match(answers.get(at).value, why);
    }
  },

  // spec: Electron 44.12.2, by reading: event.reply goes to the frame that sent, event.sender.send to the page there is now
  async 'event.reply answers the document that sent, event.sender.send the one that is there'() {
    const host = startAttributed();
    const { ipcMain, BrowserWindow } = host.electron;
    const { id } = new BrowserWindow();
    const page = documentOf(host, id, 'd1', 'http://one.invalid/a');
    let event = null;
    ipcMain.on('hello', (given) => { event = given; });
    page.say('send', 'hello', []);
    host.emit('window.didNavigate', { windowId: id, documentId: 'd2', url: 'http://two.invalid/' });
    event.reply('to', 1);
    event.sender.send('to', 2);
    event.senderFrame.send('to', 3);
    assert.deepStrictEqual(sentTo(host), [
      { windowId: id, documentId: 'd1', channel: 'to', args: [1] },
      { windowId: id, channel: 'to', args: [2] },
      { windowId: id, documentId: 'd1', channel: 'to', args: [3] },
    ]);
    // The sender is as it was then, though the page has moved on
    assert.strictEqual(event.senderFrame.url, 'http://one.invalid/a');
    assert.strictEqual(event.senderFrame.origin, 'http://one.invalid');
    assert.strictEqual(event.sender.mainFrame.url, 'http://two.invalid/');
    assert.strictEqual(event.frameId, event.senderFrame.routingId);
    event.senderFrame.executeJavaScript('1').catch(() => {});
    event.sender.executeJavaScript('2').catch(() => {});
    assert.deepStrictEqual(host.take('window.executeJavaScript').map(({ p }) => [p.script, p.documentId]), [['1', 'd1'], ['2', undefined]]);
  },

  // spec: electron/tests/stage2, genuine run 51949593053, questions.senders -- senderFrame === sender.mainFrame as a message from the
  //       main frame arrives, at 28.3.3 and 44.12.2
  async "a document's frame is one object, and mainFrame while the document is there"() {
    const host = startAttributed();
    const { ipcMain, BrowserWindow } = host.electron;
    const window = new BrowserWindow();
    const { id, webContents } = window;
    const navigate = (documentId, url) => host.emit('window.didNavigate', { windowId: id, documentId, url });
    const from = [];
    const hear = (event) => { from.push([event.senderFrame, event.senderFrame === event.sender.mainFrame]); event.returnValue = 1; };
    ipcMain.on('x', hear);
    ipcMain.handle('x', hear);
    const held = webContents.mainFrame;
    const all = (page) => {
      from.length = 0;
      page.say('send', 'x', []); page.say('invoke', 'x', [], 1); page.ask('x', []);
      return from.slice();
    };
    const one = documentOf(host, id, 'd1', 'http://one.invalid/'), two = documentOf(host, id, 'd2', 'http://two.invalid/');
    navigate('d1', 'http://one.invalid/');
    const first = all(one);
    assert.deepStrictEqual(first.map(([frame, same]) => [frame === held, same]), [[true, true], [true, true], [true, true]]);
    // The page moves within itself: the same document
    host.emit('window.didNavigateInPage', { windowId: id, url: 'http://one.invalid/#x' });
    assert.strictEqual(held.url, 'http://one.invalid/#x');
    assert.ok(all(one).every(([frame, same]) => frame === held && same));
    // The app asks for another page: the one that is there still speaks as itself
    window.loadURL('http://two.invalid/');
    assert.ok(all(one).every(([frame, same]) => frame === held && same && frame.url === 'http://one.invalid/'));

    // The next document's first message comes before the news of it. It isn't there yet, and is once it's named
    const before = all(two);
    assert.ok(before.every(([frame, same]) => frame === before[0][0] && !same && frame.isDestroyed() && frame.url === 'http://two.invalid/'));
    assert.strictEqual(webContents.mainFrame, held);
    navigate('d2', 'http://two.invalid/');
    const second = all(two)[0];
    assert.ok(second[1] && second[0] !== held && second[0] === before[0][0] && !second[0].isDestroyed());
    assert.ok(all(two).every(([frame, same]) => frame === second[0] && same));
    // What the old one still says is its own
    assert.ok(all(one).every(([frame, same]) => frame === held && !same));
    assert.deepStrictEqual([held.url, held.isDestroyed(), webContents.mainFrame.isDestroyed()], ['http://one.invalid/', true, false]);

    navigate('d3', 'http://two.invalid/');     // reloaded
    assert.notStrictEqual(webContents.mainFrame, second[0]);
    assert.strictEqual(second[0].isDestroyed(), true);
    const third = all(documentOf(host, id, 'd3', 'http://two.invalid/'))[0];
    assert.ok(third[1] && third[0] !== second[0]);

    navigate('d4', 'http://two.invalid/');     // and again
    assert.notStrictEqual(webContents.mainFrame, third[0]);
    const fourth = all(documentOf(host, id, 'd4', 'http://two.invalid/'))[0];

    // Two frames of one page
    const frames = ['f1', 'f2'].map((frameId) => {
      const sub = documentOf(host, id, 'd4', 'http://ads.invalid/');
      Object.assign(sub.frame, { isMainFrame: false, frameId });
      return all(sub);
    });
    assert.ok(frames.every((said) => said.every(([frame, same]) => frame === said[0][0] && !same)));
    assert.notStrictEqual(frames[0][0][0], frames[1][0][0]);
    // However many there have been, the page that is there keeps its own
    for (let i = 0; i < 100; i++) {
      const sub = documentOf(host, id, `s${i}`, 'http://ads.invalid/');
      Object.assign(sub.frame, { isMainFrame: false, frameId: `s${i}` });
      sub.say('send', 'x', []);
    }
    assert.ok(webContents.frames.size <= 64, String(webContents.frames.size));
    assert.ok(all(documentOf(host, id, 'd4', 'http://two.invalid/')).every(([frame, same]) => frame === fourth[0] && same));
  },

  async 'a page that speaks once the next one is there is not that one'() {
    // Two pages may have one address
    for (const [first, second] of [['http://one.invalid/', 'http://two.invalid/#a'], ['http://two.invalid/', 'http://two.invalid/']]) {
      const host = startAttributed();
      const { ipcMain, BrowserWindow } = host.electron;
      const { id, webContents } = new BrowserWindow();
      const navigate = (documentId, url) => host.emit('window.didNavigate', { windowId: id, documentId, url });
      let event = null;
      ipcMain.on('x', (given) => { event = given; });
      const says = (page) => { page.say('send', 'x', []); return event.senderFrame; };
      const one = documentOf(host, id, 'd1', first), two = documentOf(host, id, 'd2', second);
      navigate('d1', first);       // it only listens
      const silent = webContents.mainFrame;
      navigate('d2', second);
      const { mainFrame } = webContents;
      assert.deepStrictEqual([silent === mainFrame, silent.isDestroyed(), silent.url], [false, true, first]);
      const late = says(one);                // from its pagehide
      assert.deepStrictEqual([late === silent, late.isDestroyed(), late.url], [true, true, first]);
      assert.strictEqual(webContents.mainFrame, mainFrame);
      webContents.mainFrame.send('to', 1);
      event.reply('to', 2);
      webContents.send('to', 3);
      assert.deepStrictEqual(sentTo(host).map((each) => [each.documentId, each.args]), [['d2', [1]], ['d1', [2]], [undefined, [3]]]);
      assert.strictEqual(says(two), mainFrame);
      assert.strictEqual(says(one), late);
      // Reloaded: the old one has gone at once, not when the new one speaks
      navigate('d3', second);
      assert.notStrictEqual(webContents.mainFrame, mainFrame);
      assert.strictEqual(mainFrame.isDestroyed(), true);
      // A step back can bring the very page
      navigate('d2', second);
      assert.deepStrictEqual([webContents.mainFrame === mainFrame, mainFrame.isDestroyed(), says(two) === mainFrame], [true, false, true]);
      // An engine that names none has said nothing to take a page's word for
      navigate(undefined, second);
      for (const page of [one, two, documentOf(host, id, 'd9', second)]) assert.notStrictEqual(says(page), webContents.mainFrame);
      assert.strictEqual(webContents.mainFrame.isDestroyed(), false);
    }
  },

  // spec: EHWKBridge.m on electron-s2-wk -- a message's address is NSURL's text, "" if it takes none; didNavigate has WebKit's own
  async 'a page is there whatever its messages say its address is'() {
    for (const [url, its] of [['http://x.invalid/?q=a|b', ''], ['http://x.invalid/a%zz', ''], ['http://x.invalid/?a[0]=1', 'http://x.invalid/?a%5B0%5D=1']]) {
      const host = startAttributed();
      const { ipcMain, BrowserWindow } = host.electron;
      const { id, webContents } = new BrowserWindow();
      let frame = null;
      ipcMain.on('x', (event) => { frame = event.senderFrame; });
      const page = documentOf(host, id, 'd1', 'http://x.invalid/');
      page.frame.url = its;
      host.emit('window.didNavigate', { windowId: id, documentId: 'd1', url });
      for (let i = 0; i < 2; i++) {
        page.say('send', 'x', []);
        assert.deepStrictEqual([frame === webContents.mainFrame, frame.isDestroyed(), frame.url, frame.origin], [true, false, its || url, 'http://x.invalid']);
      }
      // A sandboxed page's origin isn't its address's, and stays known when a message doesn't tell it
      for (const origin of ['null', '']) {
        page.frame.origin = origin;
        page.say('send', 'x', []);
        assert.strictEqual(frame.origin, 'null');
      }
    }
  },

  async "a window's first page may speak before the news of it"() {
    const host = startAttributed();
    const { ipcMain, BrowserWindow } = host.electron;
    const { id, webContents } = new BrowserWindow();
    const navigate = (documentId) => host.emit('window.didNavigate', { windowId: id, documentId, url: 'http://one.invalid/' });
    let frame = null;
    ipcMain.on('x', (event) => { frame = event.senderFrame; });
    const says = (documentId) => { documentOf(host, id, documentId, 'http://one.invalid/').say('send', 'x', []); return frame; };
    const { mainFrame } = webContents;
    assert.strictEqual(says('d1'), mainFrame);
    navigate('d1');
    assert.strictEqual(webContents.mainFrame, mainFrame);
    assert.deepStrictEqual([says('d1') === mainFrame, mainFrame.isDestroyed()], [true, false]);
    // The same address again, and the new page speaks first
    const second = says('d2');
    assert.deepStrictEqual([second === mainFrame, second.isDestroyed(), webContents.mainFrame === mainFrame], [false, true, true]);
    navigate('d2');
    assert.deepStrictEqual([webContents.mainFrame === second, second.isDestroyed(), mainFrame.isDestroyed()], [true, false, true]);
    // The page that spoke first of all wasn't the one that came
    const other = new BrowserWindow();
    documentOf(host, other.id, 'e1', 'http://one.invalid/').say('send', 'x', []);
    const early = frame;
    host.emit('window.didNavigate', { windowId: other.id, documentId: 'e2', url: 'http://one.invalid/' });
    assert.deepStrictEqual([early === other.webContents.mainFrame, early.isDestroyed()], [false, true]);
  },

  async 'a message from a subframe is not one from the main frame'() {
    const host = startAttributed();
    const { ipcMain, BrowserWindow, webFrameMain } = host.electron;
    const { id } = new BrowserWindow();
    const page = documentOf(host, id, 'd', 'http://ads.invalid/');
    const events = [];
    ipcMain.on('x', (event) => events.push(event));
    page.say('send', 'x', []);
    Object.assign(page.frame, { isMainFrame: false, frameId: 'f7' });
    page.say('send', 'x', []);
    const [main, sub] = events;
    assert.strictEqual(main.senderFrame.parent, null);
    assert.strictEqual(webFrameMain.fromId(main.processId, main.frameId), main.sender.mainFrame);
    assert.notStrictEqual(sub.senderFrame.parent, null);
    assert.notStrictEqual(sub.frameId, main.frameId);
    assert.strictEqual(sub.frameId, sub.senderFrame.routingId);
    assert.strictEqual(webFrameMain.fromId(sub.processId, sub.frameId), null);
  },

  // spec: Paseo's writeAttachmentBytes, which sends a file's bytes to the main process
  async 'bytes arrive as bytes, both ways'() {
    const host = startAttributed();
    const { ipcMain, BrowserWindow } = host.electron;
    const { id, webContents } = new BrowserWindow();
    const page = documentOf(host, id, 'd', 'http://a.invalid/');
    const bytes = Uint8Array.of(137, 80, 0, 255);
    const heard = [];
    ipcMain.handle('writeAttachmentBytes', (event, input) => { heard.push(input.bytes); return input.bytes; });
    ipcMain.on('sync', (event, given) => { heard.push(given); event.returnValue = given; });
    ipcMain.on('send', (event, given) => { heard.push(given); event.reply('back', given); });
    page.say('invoke', 'writeAttachmentBytes', [{ name: 'a.png', bytes }], 1);
    assert.deepStrictEqual(clone.decode(page.ask('sync', [bytes])), bytes);
    page.say('send', 'send', [bytes]);
    await settle();
    webContents.send('unasked', bytes, new Map([[1, undefined]]));
    for (const each of heard) assert.ok(each instanceof Uint8Array, String(each));
    assert.deepStrictEqual(heard, [bytes, bytes, bytes]);
    const sent = sentTo(host);
    assert.deepStrictEqual(sent.find((each) => each.requestId === 1).value, bytes);
    assert.deepStrictEqual(sent.find((each) => each.channel === 'back').args, [bytes]);
    assert.deepStrictEqual(sent.find((each) => each.channel === 'unasked').args, [bytes, new Map([[1, undefined]])]);
    assert.strictEqual(clone.decode(page.ask('nobody', [])), null);
    assert.throws(() => webContents.send('x', () => {}), /could not be cloned/);
    assert.throws(() => { ipcMain.once('f', (event) => { event.returnValue = () => {}; }); page.ask('f', []); }, /could not be cloned/);
  },

  // spec: electron/runtime/host/EHWKEngine.h -- it awaits a promise itself, and gives the value's text or an error
  async 'a script gives its value, or its error'() {
    const host = startAttributed();
    const { webContents } = new host.electron.BrowserWindow();
    const value = webContents.executeJavaScript('new Set([1])');
    const thrown = webContents.executeJavaScript('nobody');
    const [first, second] = host.take('window.executeJavaScript');
    assert.deepStrictEqual([first.p.script, first.p.reports], ['new Set([1])', true]);
    host.answer(first, clone.encode(new Set([1])));
    host.fail(second, 'ReferenceError: nobody');
    assert.deepStrictEqual(await value, new Set([1]));
    await assert.rejects(thrown, { message: 'ReferenceError: nobody' });
  },

  async "the runtime's own messages are not the app's"() {
    const host = startAttributed();
    const { ipcMain, BrowserWindow } = host.electron;
    const window = new BrowserWindow();
    const page = documentOf(host, window.id, 'd', 'http://a.invalid/');
    const heard = [];
    ipcMain.emit = (channel) => { heard.push(channel); };
    window.webContents.on('audio-state-changed', (event) => heard.push(event.audible));
    page.say('send', '__electron_heartbeat', []);
    page.say('send', '__electron_audio_state', [{ audible: true }]);
    await settle();
    assert.strictEqual(window.rendererInitialized, true);
    assert.deepStrictEqual(heard, [true]);
  },

  async 'the frame of a page that spoke early is its frame, however many frames the page before it has'() {
    const host = startAttributed();
    const { ipcMain, BrowserWindow } = host.electron;
    const { id, webContents } = new BrowserWindow();
    const navigate = (documentId) => host.emit('window.didNavigate', { windowId: id, documentId, url: 'http://one.invalid/' });
    let frame = null;
    ipcMain.on('x', (event) => { frame = event.senderFrame; });
    navigate('d1');
    for (let i = 0; i < 70; i++) {
      const { frame: said, say } = documentOf(host, id, 'd1', 'http://one.invalid/');
      Object.assign(said, { frameId: `f${i}`, isMainFrame: false });
      say('send', 'x', []);
    }
    documentOf(host, id, 'd2', 'http://one.invalid/').say('send', 'x', []);
    const early = frame;
    navigate('d2');
    assert.strictEqual(early, webContents.mainFrame);
    // and those of the page that is gone don't stay
    documentOf(host, id, 'd2', 'http://one.invalid/').say('send', 'x', []);
    assert.strictEqual(frame, early);
    assert.ok(webContents.frames.size <= 64, String(webContents.frames.size));
  },

  // spec: UTF-8 -- a character may be cut in two by the end of what one read gave
  async 'a character that comes in two parts is one character'() {
    const { channel, end } = wired();
    const heard = [];
    channel.on('event:x', (payload) => heard.push(payload.text));
    const frame = (text) => Buffer.from(JSON.stringify({ t: 'evt', n: 'x', p: { text } }) + '\n');
    for (const byte of frame('caf\u00e9 \ud83d\ude00')) channel.onData(Buffer.of(byte));
    // One starts in what the socket gave, and ends in what callSync reads
    const cut = frame('\ud83d\ude00').indexOf(0x98);
    channel.onData(frame('\ud83d\ude00').subarray(0, cut));
    fs.writeSync(end, Buffer.concat([frame('\ud83d\ude00').subarray(cut), Buffer.from('{"t":"res","id":1,"ok":true,"r":"\u00e9"}\n')]));
    assert.strictEqual(channel.callSync('y'), '\u00e9');
    await settle();
    assert.deepStrictEqual(heard, ['caf\u00e9 \ud83d\ude00', '\ud83d\ude00']);
  },

  async 'one read ends a frame and starts the next, whoever does the next read'() {
    const { channel, end } = wired();
    const heard = [];
    channel.on('event:x', (payload) => heard.push(payload.text));
    const frame = (text) => `${JSON.stringify({ t: 'evt', n: 'x', p: { text } })}\n`;
    const cut = (text, at) => [text.slice(0, at), text.slice(at)];
    const [a, b] = cut(frame('one'), 9), [c, d] = cut(frame('two'), 9), [e, f] = cut(frame('three'), 9);
    for (const read of [a, b + c, d + e]) channel.onData(Buffer.from(read));
    const [g, h] = cut(frame('four'), 9);
    fs.writeSync(end, `${f}{"t":"res","id":1,"ok":true,"r":5}\n${g}`);
    assert.strictEqual(channel.callSync('y'), 5);
    channel.onData(Buffer.from(h));
    await settle();
    assert.deepStrictEqual(heard, ['one', 'two', 'three', 'four']);
  },

  // A frame may have 2 ** 28 characters, and comes 65536 bytes at a time
  async 'what has been looked at once is not looked at again'() {
    const { channel, end } = wired();
    const heard = [];
    channel.on('event:x', (payload) => heard.push(payload.text.length));
    const size = 8e6;
    const frame = Buffer.from(JSON.stringify({ t: 'evt', n: 'x', p: { text: 'x'.repeat(size) } }) + '\n');
    const own = {};
    let looked = 0;
    for (const name of ['indexOf', 'includes', 'split', 'slice', 'search', 'match']) {
      own[name] = String.prototype[name];
      String.prototype[name] = function (...args) { looked += this.length; return own[name].apply(this, args); };
    }
    try {
      for (let at = 0; at < frame.length; at += 65536) channel.onData(frame.subarray(at, at + 65536));
      fs.writeSync(end, Buffer.concat([frame, Buffer.from('{"t":"res","id":1,"ok":true,"r":1}\n')]));
      assert.strictEqual(channel.callSync('y'), 1);
    } finally { Object.assign(String.prototype, own); }
    await settle();
    assert.deepStrictEqual(heard, [size, size]);
    assert.ok(looked >= 2 * size && looked < 5 * size, `${looked} characters, of ${2 * size}`);
  },

  // What a handler asks of the host while more has been read already: nothing is lost, and the order stays
  async 'frames that came together with a question are not lost while its handler asks back'() {
    const { channel, end } = wired();
    const heard = [];
    channel.on('event', (name) => heard.push(name));
    channel.handle('ask', () => channel.callSync('y'));
    fs.writeSync(end, '{"t":"evt","n":"third"}\n{"t":"res","id":1,"ok":true,"r":5}\n');
    channel.onData(Buffer.from('{"t":"evt","n":"first"}\n{"t":"call","id":7,"m":"ask"}\n{"t":"evt","n":"second"}\n'));
    await settle();
    assert.deepStrictEqual(heard, ['first', 'second', 'third']);
  },

  // spec: electron/runtime/js/channel.js callSync -- the host answers in the order that it runs what was sent, which is that of the
  //       ids unless a question of its own came between
  async 'each callSync inside another gets its own answer, in whatever order they come'() {
    for (const order of [[1, 2, 3], [3, 2, 1], [2, 3, 1], [3, 1, 2]]) {
      const { channel, end } = wired();
      const got = {}, write = channel.socket.write;
      const say = (...frames) => fs.writeSync(end, frames.map((frame) => `${JSON.stringify(frame)}\n`).join(''));
      const answers = () => say(...order.map((id) => ({ t: 'res', id, ok: true, r: `answer ${id}` })));
      channel.socket.write = (line) => {
        write(line);
        const { t, id } = JSON.parse(line);
        if (t === 'cmd') { if (id < 3) say({ t: 'evt', n: `x${id}` }, { t: 'call', id: 10 + id, m: 'ask' }); else answers(); }
      };
      const heard = [];
      channel.on('event', (name) => heard.push(name));
      const ask = () => { const id = channel.nextId; got[id] = channel.callSync('y'); return got[id]; };
      channel.handle('ask', ask);
      ask();
      assert.deepStrictEqual(got, { 1: 'answer 1', 2: 'answer 2', 3: 'answer 3' }, String(order));
      await settle();
      assert.deepStrictEqual(heard, ['x1', 'x2']);
    }
  },

  // The same with the whole shim: a page asks while the app waits for each call that the host may refuse, and the listener makes a
  // window for it
  async 'what the app is making is made, also if a listener makes a window meanwhile'() {
    let questions = 0;
    const began = Date.now();
    const report = await runApp(`({ app, BrowserWindow, ipcMain, session, utilityProcess }, report) => {
      const first = new BrowserWindow();
      ipcMain.on('ask', (event) => { event.returnValue = new BrowserWindow({ title: 'inner' }).id; });
      const made = [() => new BrowserWindow({ title: 'outer' }).id, () => typeof utilityProcess.fork('/nonexistent/x.js').on,
        () => session.fromPartition('x') === session.fromPartition('x'), () => app.enableSandbox(),
        () => app.commandLine.appendSwitch('plain')].map((make) => { try { return make() ?? 'none'; } catch (error) { return error.message; } });
      report([made, BrowserWindow.getAllWindows().length]);
      setTimeout(() => process.exit(0), 100);
    }`, () => {}, {}, (frame) => {
      const outer = frame.m === 'window.create' ? frame.p.options.title === 'outer' : ['process.accept', 'app.accept'].includes(frame.m);
      return outer ? { t: 'call', id: ++questions, m: 'ipc.rendererSync', p: { windowId: 1, channel: 'ask', args: clone.encode([]), mode: 'sendSync',
        frame: { documentId: 'd', frameId: 'main', isMainFrame: true, url: 'http://unit.invalid/', origin: 'http://unit.invalid', attributed: true } } } : null;
    });
    assert.deepStrictEqual(report, [[2, 'function', true, 'none', 'none'], 7]);
    assert.strictEqual(questions, 5);
    assert.ok(Date.now() - began < 5000);
  },

  async 'an answer that comes after its callSync gave up is nobody\'s'() {
    const { channel, end } = wired();
    assert.strictEqual(channel.callSync('y', {}, 1), null);
    fs.writeSync(end, '{"t":"res","id":1,"ok":true,"r":"late"}\n{"t":"res","id":2,"ok":true,"r":"own"}\n');
    assert.strictEqual(channel.callSync('y'), 'own');
    channel.onData(Buffer.from('{"t":"res","id":1,"ok":true,"r":"late"}\n'));
    await settle();
    assert.strictEqual(channel.answers.size, 0);
  },

  // bootstrap.js reports what a listener of the app's throws, and the app goes on. The host may wait for the question for 30 s
  async 'a listener that throws holds up nothing that came with its event or after it'() {
    const { channel, end, sent } = wired();
    const heard = [];
    channel.on('event', (name) => { heard.push(name); if (name.startsWith('bad')) throw new Error(name); });
    channel.handle('ask', () => { heard.push('ask'); return 1; });
    const lines = (...names) => names.map((name) => (name === 'ask' ? '{"t":"call","id":7,"m":"ask"}\n' : `{"t":"evt","n":"${name}"}\n`)).join('');
    const thrown = [], listeners = process.listeners('uncaughtException');
    process.removeAllListeners('uncaughtException');
    process.on('uncaughtException', (error) => thrown.push(error.message));
    try {
      fs.writeSync(end, `${lines('bad1', 'a', 'bad2', 'b')}{"t":"res","id":1,"ok":true,"r":5}\n`);
      assert.strictEqual(channel.callSync('y'), 5);
      assert.throws(() => channel.onData(Buffer.from(lines('c', 'bad3', 'd', 'ask', 'e'))), { message: 'bad1' });
      await settle();
      assert.deepStrictEqual(heard, ['bad1', 'a', 'bad2', 'b', 'c', 'bad3', 'd', 'ask', 'e']);
      assert.deepStrictEqual(thrown, ['bad2', 'bad3']);
      assert.strictEqual(sent.filter((frame) => frame.t === 'res').length, 1);
      // and if nothing more is read
      fs.writeSync(end, `${lines('bad4', 'f')}{"t":"res","id":2,"ok":true,"r":5}\n`);
      assert.strictEqual(channel.callSync('y'), 5);
      await settle();
      assert.deepStrictEqual([heard.splice(9), thrown.splice(2)], [['bad4', 'f'], ['bad4']]);
      // and with nothing left of a callSync's
      assert.throws(() => channel.onData(Buffer.from(lines('bad5', 'g', 'ask'))), { message: 'bad5' });
      await settle();
      assert.deepStrictEqual(heard.splice(9), ['bad5', 'g', 'ask']);
    } finally {
      process.removeAllListeners('uncaughtException');
      for (const listener of listeners) process.on('uncaughtException', listener);
    }
  },

  // spec: electron/runtime/js/channel.js limit -- the caller sees that a message is too long, whoever the caller is
  async 'what is too long to cross is refused to whoever sent it'() {
    const { channel, sent } = wired();
    assert.strictEqual(channel.limit, 2 ** 28);
    channel.limit = 300;
    const long = 'x'.repeat(300);
    assert.throws(() => channel.post('window.send', { args: [long] }), /too long/);
    assert.throws(() => channel.callSync('window.send', { args: [long] }), /too long/);
    await assert.rejects(channel.call('window.send', { args: [long] }), /too long/);
    assert.strictEqual(channel.pending.size, 0);
    assert.deepStrictEqual(sent, []);
    channel.handle('now', () => long);
    channel.handle('later', async () => long);
    channel.handle('fails', () => { throw new Error('no'); });
    channel.handle('fails at length', () => { throw new Error(long); });
    ['now', 'later', 'fails', 'fails at length'].forEach((m, id) => channel.route({ t: 'call', id, m }));
    await settle();
    sent.sort((a, b) => a.id - b.id);
    assert.deepStrictEqual(sent.map(({ id, ok, refused }) => [id, ok, refused]),
      [[0, false, true], [1, false, true], [2, false, undefined], [3, false, true]]);
    assert.match(sent[0].e, /too long/);
    channel.limit = 100;
    const text = (length) => 'y'.repeat(length - JSON.stringify({ t: 'cmd', m: 'x', p: { text: '' } }).length);
    assert.throws(() => channel.post('x', { text: text(100) }), /too long/);
    channel.post('x', { text: text(99) });
    assert.strictEqual(JSON.stringify(sent.pop()).length, 99);
  },

  async 'an invoke whose answer is too long is told so'() {
    const host = startAttributed();
    const { ipcMain, BrowserWindow } = host.electron;
    const { id } = new BrowserWindow();
    ipcMain.handle('long', () => 'x'.repeat(500));
    ipcMain.handle('fails at length', () => { throw new Error('x'.repeat(500)); });
    const { post } = host.channel;
    host.channel.post = (method, payload) => {
      if (JSON.stringify(payload).length > 400) throw new Error('window.send: the message is too long');
      post.call(host.channel, method, payload);
    };
    for (const channel of ['long', 'fails at length']) {
      documentOf(host, id, 'd', 'http://a.invalid/').say('invoke', channel, [], 1);
      host.emit('ipc.rendererAsync', { channel, mode: 'invoke', args: [], requestId: 2, windowId: id });   // WebKit1's
      await settle();
      const [first, second] = host.take('window.send').map(({ p }) => p);
      assert.deepStrictEqual([first.requestId, first.ok, first.value], [1, false, 'Error: window.send: the message is too long']);
      assert.strictEqual(second.channel, '__electron_invoke_reply');
      assert.deepStrictEqual(clone.decode(second.args).slice(0, 2), [2, false]);
      assert.match(JSON.stringify(second.args), /too long/);
    }
  },

  // spec: electron/runtime/js/renderer.js encodeEnvelope -- in the page too, before the host would drop it
  async 'a page is told that its message is too long'() {
    const sent = [];
    let reply = null;
    const page = loadRenderer(path.join(ROOT, 'js/renderer.js'), { log() {}, send: (text) => sent.push(text), sendSync: () => reply });
    const ipc = page.window.__electronRuntime.electron.ipcRenderer;
    reply = '{"error":"sendSync: the answer is too long"}';
    assert.throws(() => ipc.sendSync('x'), { message: 'sendSync: the answer is too long' });
    for (const none of [null, undefined, 'null', '', '{']) { reply = none; assert.strictEqual(ipc.sendSync('x'), undefined); }
    reply = '{"value":{"error":"the app\'s own"}}';
    assert.strictEqual(ipc.sendSync('x').error, "the app's own");
    page.run('var real = JSON.stringify; JSON.stringify = function () { return { length: 268435456 }; }');
    assert.throws(() => ipc.send('x'), /too long/);
    assert.throws(() => ipc.sendSync('x'), /too long/);
    await assert.rejects(ipc.invoke('x'), /too long/);
    assert.deepStrictEqual(sent, []);
    page.run('JSON.stringify = function () { return { length: 268435455 }; }');
    ipc.send('x');
    assert.strictEqual(sent.length, 1);
  },

  // spec: electron/runtime/js/bootstrap.js -- a small Buffer is a view of a pool. clone.js sends a Buffer's own bytes only, but
  //       of a plain view it sends the whole of what it is a view of
  async "a message carries no other Buffer's bytes"() {
    const [text] = await runApp(`({ ipcMain, BrowserWindow }, report) => {
      const { webContents } = new BrowserWindow();
      Buffer.from('the password of someone else');
      const plain = (buffer) => new Uint8Array(buffer.buffer, buffer.byteOffset, buffer.length);
      webContents.send('x', ...[Buffer.from('mine'), Buffer.concat([Buffer.from('m')]), Buffer.allocUnsafe(3).fill(1)].map(plain));
      ipcMain.on('seen', () => report(1));
    }`, (frame, write) => {
      if (frame.m === 'window.send') write({ t: 'evt', n: 'ipc.rendererAsync', p: { windowId: frame.p.windowId, channel: 'seen', args: [] } });
    }).then(() => sentByLastApp.filter((frame) => frame.m === 'window.send').map((frame) => frame.p.args));
    assert.deepStrictEqual(clone.decode(text).map((each) => [Buffer.from(each).toString('latin1'), each.buffer.byteLength]),
      [['mine', 4], ['m', 1], ['\x01\x01\x01', 3]]);
  },

  // spec: electron/runtime/js/renderer.js getPathForFile -- a File tells the time that its file has now, the note the one it had
  async 'a file that was saved again keeps its path, unless it could be another'() {
    const now = {};       // the time that each file has, for the host
    const { window: page } = loadRenderer(path.join(ROOT, 'js/renderer.js'),
      { log() {}, send() {}, sendSync() {}, timeOfNotedPath: (where) => now[where] });
    const pathOf = (name, size, lastModified) => page.__electronRuntime.electron.webUtils.getPathForFile({ name, size, lastModified });
    const note = (...files) => page.__electronNoteFilePaths(files.map(([where, size, modified]) => {
      now[where] = modified;
      return { path: where, name: where.split('/').pop(), size, modified };
    }));
    note(['/x/a.txt', 3, 1700000000123]);
    assert.strictEqual(pathOf('a.txt', 3, 1700000050000), '', 'one that the page made, or that was never noted');
    // To the second, if the File tells no more; 1700000000000 is one
    assert.strictEqual(pathOf('a.txt', 3, 1700000000000), '/x/a.txt');
    assert.strictEqual(pathOf('a.txt', 3, 1700000000122), '');
    assert.strictEqual(pathOf('a.txt', 3, 1700000001000), '');
    now['/x/a.txt'] = 1700000050000;
    assert.strictEqual(pathOf('a.txt', 3, 1700000050000), '/x/a.txt', 'saved again');
    assert.strictEqual(pathOf('a.txt', 3, 1700000000123), '/x/a.txt', 'a File that tells the time it had');
    assert.strictEqual(pathOf('a.txt', 4, 1700000000123), '');
    assert.strictEqual(pathOf('b.txt', 3, 1700000000123), '');
    note(['/x/a.txt', 3, 1700000050000]);
    assert.strictEqual(pathOf('a.txt', 3, 1700000050000), '/x/a.txt', 'one path, noted twice');
    note(['/y/a.txt', 3, 1700000070000]);
    assert.strictEqual(pathOf('a.txt', 3, 1700000070000), '/y/a.txt', 'the time tells two apart');
    assert.strictEqual(pathOf('a.txt', 3, 1700000050000), '/x/a.txt');
    assert.strictEqual(pathOf('a.txt', 3, 1700000090000), '');
    now['/x/a.txt'] = 1700000070000;        // the other one, copied over it with its time
    assert.throws(() => pathOf('a.txt', 3, 1700000070000), /cannot tell which file a.txt is, of 2/);
    now['/x/a.txt'] = undefined;            // gone
    assert.strictEqual(pathOf('a.txt', 3, 1700000070000), '/y/a.txt');
    note(['/z/a.txt', 3, 1700000070000]);
    assert.throws(() => pathOf('a.txt', 3, 1700000070000), /cannot tell which file a.txt is, of 2/);
  },

  // GENUINE: Electron 28.3.3 and 44.12.2 alike, run 52016099374. `unloads`: close, the page's beforeunload, destroyed, closed.
  // `endings`: "app.quit, with a window" and "app.quit, and a window refuses". The host is the stand-in: what it is sent is what it
  // would do, and its events are EHWindow.m's.
  async "a window's close is asked of the app first, whoever asks for it, and the page only if the app lets it"() {
    for (const person of [false, true]) {
      const host = start(), { window, heard } = watched(host);
      const ask = () => (person ? host.emit('window.close', { windowId: window.id }) : window.close());
      const sent = () => host.take('window.close').map((frame) => frame.p);
      const keep = (event) => { event.preventDefault(); assert.strictEqual(event.defaultPrevented, true); window.hide(); };
      window.on('close', keep);
      ask();
      assert.deepStrictEqual([sent(), heard.splice(0), window.isDestroyed()], [[], ['close'], false]);
      window.removeListener('close', keep);
      ask();                                                           // the page is asked, and stays
      assert.deepStrictEqual([sent(), heard.splice(0)], [[{ windowId: window.id }], ['close']]);
      host.emit('window.stays', { windowId: window.id });
      assert.strictEqual(window.isDestroyed(), false);
      ask();
      host.emit('window.closed', { windowId: window.id });
      host.emit('window.closed', { windowId: window.id });
      assert.deepStrictEqual([sent().length, heard.splice(0)], [1, ['close', 'destroyed', 'closed']]);
      ask(); window.destroy();
      await settle();
      assert.deepStrictEqual([sent(), heard, host.take('window.destroy')], [[], [], []]);
    }
  },
  // GENUINE: the same run, `unloads`: "after a gesture, and the app has no listener", "... listens", "... lets it go", for close, reload,
  // loadURL and the page's own move. The engine asks for all four in one way, and then goes on or not by the answer
  async 'a page that would stay is left if the app prevents that'() {
    const host = start(), { window, heard } = watched(host), { webContents } = window;
    let next = 0;
    const answered = () => {
      host.emit('window.pagePreventsUnload', { windowId: window.id, requestId: ++next });
      const [{ requestId, windowId, leaves }, ...more] = host.take('window.answerUnload').map((frame) => frame.p);
      assert.deepStrictEqual([requestId, windowId, more], [next, window.id, []]);
      return leaves;
    };
    assert.strictEqual(answered(), false);                     // no listener
    webContents.on('will-prevent-unload', () => heard.push('will-prevent-unload'));
    assert.deepStrictEqual([answered(), heard.splice(0)], [false, ['will-prevent-unload']]);
    webContents.once('will-prevent-unload', () => { throw new Error('mine'); });
    assert.deepStrictEqual(await uncaught(() => assert.strictEqual(answered(), false)), ['mine']);
    webContents.on('will-prevent-unload', (event) => event.preventDefault());
    heard.length = 0;
    window.close();
    assert.strictEqual(answered(), true);
    host.emit('window.closed', { windowId: window.id });
    assert.deepStrictEqual(heard, ['close', 'will-prevent-unload', 'destroyed', 'closed']);
  },
  // A page's process stands still while the app decides, so the silence is the app's own
  async 'a page that waits for will-prevent-unload is not unresponsive'() {
    const host = start(), { window } = watched(host);
    const { now } = Date;
    host.emit('ipc.rendererAsync', { channel: '__electron_heartbeat', windowId: window.id });
    try {
      window.webContents.on('will-prevent-unload', () => { const then = now() + 60000; Date.now = () => then; });
      host.emit('window.pagePreventsUnload', { windowId: window.id, requestId: 7 });
      assert.strictEqual(window.lastHeartbeat, Date.now());
    } finally { Date.now = now; }
  },
  async 'destroy() gives closed and no close, also from inside close'() {
    const host = start();
    host.electron.app.on('window-all-closed', () => {});
    for (const inside of [false, true]) {
      const { window, heard } = watched(host);
      if (inside) { window.on('close', () => window.destroy()); window.close(); } else window.destroy();
      assert.deepStrictEqual(heard, [...(inside ? ['close'] : []), 'closed']);
      assert.strictEqual(window.isDestroyed() && window.webContents.isDestroyed(), true);
      host.emit('window.closed', { windowId: window.id });       // the host's own, of the command
      await settle();
      assert.deepStrictEqual(heard.slice(-2), ['closed', 'destroyed']);
      assert.deepStrictEqual([host.take('window.close').length, host.take('window.destroy').length], [0, 1]);
    }
  },
  // By reading: the exception is its uncaughtException, and nobody has prevented anything
  async 'a listener that throws keeps no window, and the app hears of its error'() {
    const host = start(), { window, heard } = watched(host);
    const errors = await uncaught(() => {
      window.on('close', () => { throw new Error('mine'); });
      window.close();
      window.webContents.on('destroyed', () => { throw new Error('its'); });
      host.emit('window.closed', { windowId: window.id });
    });
    assert.deepStrictEqual([errors, heard], [['mine', 'its'], ['close', 'destroyed', 'closed']]);
    assert.strictEqual(host.take('window.close').length, 1);
  },
  async 'app.quit asks before-quit, each window, will-quit, and then ends'() {
    for (const person of [false, true]) {
      const host = start(), { app, BrowserView } = host.electron, all = [];
      const first = watched(host, all, '1 '), second = watched(host, all, '2 ');
      new BrowserView();
      for (const name of ['before-quit', 'will-quit', 'quit']) app.on(name, (event, ...rest) => all.push([name, ...rest].join(' ')));
      const quit = () => (person ? host.emit('app.beforeQuit') : app.quit());
      quit();
      assert.deepStrictEqual(all.splice(0), ['before-quit', '2 close', '1 close']);
      quit();                                                          // it is under way
      host.emit('window.closed', { windowId: second.window.id });
      assert.deepStrictEqual([all.splice(0), host.take('app.quit').length], [['2 destroyed', '2 closed'], 0]);
      host.emit('window.closed', { windowId: first.window.id });
      assert.deepStrictEqual(all, ['1 destroyed', '1 closed', 'will-quit', 'quit 0']);
      assert.deepStrictEqual([host.take('app.quit').length, host.take('app.stays').length], [1, 0]);
      quit();
      assert.deepStrictEqual([all.length, host.sent.filter((frame) => /^app/.test(frame.m))], [4, []]);
    }
    for (const view of [false, true]) {                  // and with no window; a view is none
      const host = start(), { app, BrowserView } = host.electron;
      if (view) new BrowserView();
      app.quit();
      assert.strictEqual(host.take('app.quit').length, 1);
    }
  },
  async 'any of them can call the quit off, and it can be asked for again'() {
    for (const who of ['before-quit', 'close', 'the page', 'will-quit']) {
      const host = start(), { app } = host.electron, all = [];
      const first = watched(host, all, '1 '), second = watched(host, all, '2 ');
      const refuses = (event) => event.preventDefault();
      app.on('window-all-closed', () => all.push('all closed'));
      const by = who === 'close' ? second.window : app;
      if (who !== 'the page') by.once(who, refuses);
      app.quit();
      if (who === 'the page') host.emit('window.stays', { windowId: second.window.id });
      if (who === 'will-quit') for (const { window } of [first, second]) host.emit('window.closed', { windowId: window.id });
      assert.deepStrictEqual([host.take('app.quit').length, host.take('app.stays').length], [0, 1], who);
      if (who === 'close') assert.deepStrictEqual(all, ['2 close', '1 close']);
      if (who !== 'will-quit') {
        host.emit('window.closed', { windowId: first.window.id });
        assert.ok(!all.includes('all closed'));
        host.emit('window.closed', { windowId: second.window.id });   // closing the rest later doesn't quit
      }
      assert.strictEqual(all.filter((each) => each === 'all closed').length, who === 'will-quit' ? 0 : 1, who);
      assert.strictEqual(host.take('app.quit').length, 0, who);
      app.quit();
      assert.strictEqual(host.take('app.quit').length, 1, who);
    }
    // Neither a window nor its page that stays while nobody quits is told of; nor does a listener that asks again go round for ever
    const host = start(), { app } = host.electron, { window } = watched(host);
    window.once('close', (event) => event.preventDefault());
    window.close();
    host.emit('window.stays', { windowId: window.id });
    assert.deepStrictEqual(host.take('app.stays'), []);
    let asked = 0;
    app.on('before-quit', () => { asked++; app.quit(); });
    app.on('quit', () => new host.electron.BrowserWindow().destroy());      // so late, it ends nothing again
    window.on('close', () => window.destroy());
    app.quit();
    assert.deepStrictEqual([asked, host.take('app.quit').length, host.take('app.stays').length], [1, 1, 0]);
  },

  // DIFFERS, on purpose. By Electron's browser.cc (read, both releases) such a quit stays under way for good: a later one returns at
  // once, until the new window closes. Here the system may be waiting for an answer.
  async 'a quit is over once the windows that it asked are gone, though there are others'() {
    for (const person of [false, true]) for (const where of ['close', 'closed']) {
      const host = start(), { app, BrowserWindow } = host.electron, all = [];
      for (const name of ['before-quit', 'will-quit', 'quit', 'window-all-closed']) app.on(name, () => all.push(name));
      const quit = () => (person ? host.emit('app.beforeQuit') : app.quit());
      const told = () => [host.take('app.quit').length, host.take('app.stays').length];
      let made = 0;
      const again = (window) => window.on(where, () => { if (made++ < 50) again(watched(host, all).window); });     // each time
      const asked = () => host.take('window.close').map((frame) => frame.p.windowId);
      again(watched(host, all).window);
      const other = watched(host).window;
      for (let time = 1; time <= 3; time++) {
        const before = BrowserWindow.getAllWindows().map((window) => window.id);
        quit();
        assert.deepStrictEqual(asked(), [...before].reverse());                  // those that are open, and each once
        quit();                                                                  // it is under way still
        assert.deepStrictEqual([asked(), told()], [[], [0, 0]]);
        for (const windowId of before) host.emit('window.closed', { windowId });
        assert.deepStrictEqual([told(), made, BrowserWindow.getAllWindows().length], [[0, 1], time, 1], `${where}, ${time}`);
        assert.ok(other.isDestroyed() && !all.includes('will-quit') && !all.includes('window-all-closed'));
      }
      made = 50;                                                                 // no more of them, and it ends
      quit();
      for (const windowId of asked()) host.emit('window.closed', { windowId });
      assert.deepStrictEqual([told(), all.slice(-2)], [[1, 0], ['will-quit', 'quit']]);
    }
    for (const person of [false, true]) for (const where of ['before-quit', 'will-quit']) for (const keeps of [false, true]) {
      const host = start(), { app, BrowserWindow } = host.electron;
      const told = () => [host.take('app.quit').length, host.take('app.stays').length];
      app.once(where, (event) => { watched(host); if (keeps) event.preventDefault(); });
      if (person) host.emit('app.beforeQuit'); else app.quit();
      const windows = BrowserWindow.getAllWindows();
      assert.strictEqual(windows.length, 1);
      if (keeps) assert.deepStrictEqual(told(), [0, 1]);
      else if (where === 'will-quit') assert.deepStrictEqual(told(), [1, 0]);    // so late, as in Electron, it goes with the app
      else assert.deepStrictEqual([told(), host.take('window.close').length], [[0, 0], 1]);   // it is asked like any other
      if (keeps) app.quit();
      if (!keeps && where === 'will-quit') continue;
      host.emit('window.closed', { windowId: windows[0].id });
      assert.deepStrictEqual(told(), [1, 0]);
    }
  },
  async 'windows that come and go inside will-quit or quit neither end the app twice nor call it off'() {
    for (const where of ['will-quit', 'quit']) for (const stay of [false, true]) {
      const host = start(), { app, BrowserWindow } = host.electron;
      let times = 0;
      app.on(where, () => { times++; if (stay) new BrowserWindow(); new BrowserWindow().destroy(); });
      app.quit();
      assert.deepStrictEqual([times, host.take('app.quit').length, host.take('app.stays').length], [1, 1, 0], where);
    }
  },
  // By the source, native_window.cc NotifyWindowCloseButtonClicked and browser.cc Quit, read at both releases: the inner request is one
  // of its own, which nobody prevented, so the window closes; and the outer one, prevented, calls the quit off
  async 'a close listener that closes or quits, and then prevents, keeps nothing'() {
    for (const inner of ['close', 'quit']) {
      const host = start(), { app } = host.electron, { window, heard } = watched(host);
      app.on('window-all-closed', () => heard.push('window-all-closed'));
      window.once('close', (event) => { if (inner === 'quit') app.quit(); else window.close(); event.preventDefault(); });
      window.close();
      assert.deepStrictEqual([heard, host.take('window.close').length, host.take('app.stays').length], [['close', 'close'], 1, inner === 'quit' ? 1 : 0]);
      host.emit('window.closed', { windowId: window.id });
      assert.deepStrictEqual([heard.slice(2), host.take('app.quit').length], [['destroyed', 'closed', 'window-all-closed'], 0]);
    }
  },
  // GENUINE: 28.3.3 and 44.12.2 alike, run 52016099374, `endings`: "the last window closes", "the last window closes, and somebody
  // listens", "nothing left to do". What isn't there is by the source: init.ts and window_list.cc
  async 'the last window that closes ends an app that does not listen for it'() {
    const ENDS = ['before-quit', 'will-quit', 'quit'], STAYS = ['window-all-closed'];
    const begin = () => {
      const host = start(), { app } = host.electron, all = [];
      for (const name of ENDS) app.on(name, () => all.push(name));
      const listen = () => app.on('window-all-closed', () => all.push('window-all-closed'));
      return { host, app, all, listen, quits: () => host.take('app.quit').length };
    };
    for (const listens of [false, true]) for (const by of ['a person', 'destroy()']) {
      const { host, all, listen, quits } = begin();
      if (listens) listen();
      const first = watched(host, all), second = watched(host, all);
      const { BrowserView } = host.electron;
      new BrowserView();                                               // a view is no window
      const ends = ({ window }) => (by === 'destroy()' ? window.destroy() : host.emit('window.closed', { windowId: window.id }));
      const destroyed = by === 'destroy()', gone = destroyed ? ['closed'] : ['destroyed', 'closed'];
      ends(first);
      await settle();
      assert.deepStrictEqual([all.splice(0), quits()], [destroyed ? ['closed', 'destroyed'] : gone, 0]);
      ends(second);
      const [before, ...rest] = ENDS;                  // `destroyed` comes a turn after destroy(), but not after the app's end
      const then = listens ? STAYS : [before, ...(destroyed ? ['destroyed'] : []), ...rest];
      assert.deepStrictEqual([all.splice(0), quits()], [[...gone, ...then], listens ? 0 : 1], by);
      await settle();
      assert.deepStrictEqual(all.splice(0), listens && destroyed ? ['destroyed'] : []);
      if (!listens) continue;
      ends(watched(host));                                             // and each time that there is none again
      assert.deepStrictEqual([all.splice(0), quits()], [STAYS, 0]);
    }
    {
      const { host, app, all, quits } = begin();                        // one that never had a window, and one that has a view only
      host.emit('app.ready');
      new host.electron.BrowserView().destroy();
      await settle();
      assert.deepStrictEqual([all, quits()], [[], 0]);
      new host.electron.BrowserWindow();
      app.quit();                                                       // the quit goes on by itself
      app.on('window-all-closed', () => all.push('window-all-closed'));
      host.emit('window.closed', { windowId: host.electron.BrowserWindow.getAllWindows().find((window) => !window.isView).id });
      assert.deepStrictEqual([all, quits()], [ENDS, 1]);
    }
    for (const where of ['window-all-closed', 'closed']) {             // a window is made in the listener
      const { host, app, all, listen, quits } = begin(), { window } = watched(host);
      let made;
      const makes = () => { made = made || watched(host).window; };
      if (where === 'closed') window.on('closed', makes); else app.on('window-all-closed', makes);
      host.emit('window.closed', { windowId: window.id });
      assert.deepStrictEqual([all, quits(), made.isDestroyed()], [[], 0, false], where);
      listen();
      host.emit('window.closed', { windowId: made.id });
      assert.deepStrictEqual([all, quits()], [STAYS, 0], where);
    }
    {
      const { host, app, all, quits } = begin();                        // called off, it runs on without a window
      app.once('before-quit', (event) => event.preventDefault());
      watched(host).window.destroy();
      assert.deepStrictEqual([all.splice(0), quits()], [['before-quit'], 0]);
      app.once('window-all-closed', () => { throw new Error('mine'); });
      assert.deepStrictEqual([await uncaught(() => watched(host).window.destroy()), all, quits()], [['mine'], [], 0]);
    }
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

process.exitCode = 1;           // until it is through: Node ends with 0 when a case waits for what never comes
(async () => {
  let failed = 0;
  for (const [name, run] of Object.entries(cases)) {
    try { await run(); console.log(`ok ${name}`); }
    catch (err) { failed++; console.log(`FAIL ${name}: ${err && err.stack}`); }
  }
  process.exit(failed ? 1 : 0);   // the shim holds timers
})();
