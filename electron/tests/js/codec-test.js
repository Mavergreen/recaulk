'use strict';
// spec: electron/runtime/js/codec.js and renderer.js "codec" -- moving IPC's encoding into one codec per side changes
//       nothing: every value, on every path, produces the same bytes and arrives the same as with electron/upstream's
//       JavaScript, where today's result is wrong too. And on every path what arrives is what the codecs returned.
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const vm = require('vm');
const { loadRenderer } = require('./renderer-env');

const ROOT = path.resolve(__dirname, '../../..');
const TREES = {
  upstream: path.join(ROOT, 'electron/upstream/runtime/js'),
  runtime: path.join(ROOT, 'electron/runtime/js'),
};

// The shim reads its debug switches and the user's home from the environment.
for (const name of Object.keys(process.env)) if (name.startsWith('EH_')) delete process.env[name];   // this shell's app may be a converted one
const home = fs.mkdtempSync(path.join(os.tmpdir(), 'codec-test.'));
process.env.HOME = home;
process.on('exit', () => fs.rmSync(home, { recursive: true, force: true }));

// Each value is source, so that it is made in the realm that sends it: the page or the main process.
const VALUES = {
  'Uint8Array': 'new Uint8Array([137, 80])',
  'ArrayBuffer': 'new Uint8Array([137, 80]).buffer',
  'Buffer': 'Buffer.from([137, 80])',
  'Date': 'new Date(86400000)',
  'Map': 'new Map([["a", 1]])',
  'Set': 'new Set([1, 2])',
  'undefined': 'undefined',
  'undefined inside': '({ a: undefined, b: [undefined] })',
  'NaN': 'NaN',
  '-0': '-0',
  'Error': '(function () { var e = new RangeError("boom"); e.stack = "STACK"; return e; })()',
  'Error inside': '(function () { var e = new Error("deep"); e.stack = "STACK"; return { a: [e] }; })()',
  '6 deep': '({ a: { b: { c: { d: { e: { f: new Uint8Array([1]) } } } } } })',
  'Error 6 deep': '(function () { var e = new Error("deep"); e.stack = "STACK"; return [[[[[[e]]]]]]; })()',
  'throwing getter': '({ ok: 1, get bad() { throw new Error("getter"); } })',
  'sparse array': '[1, , 3]',
  'cycle': '(function () { var o = { n: 1 }; o.self = o; return o; })()',
  'U+2028': '"a\\u2028b\\u2029c"',
  'plain': '({ s: "text", n: 1.5, t: true, z: null, list: [1, "2"] })',
  '__error look-alike': '({ __error: true, message: "not an Error" })',
};

// What a value is, not only what JSON would say of it. Works across realms.
function describe(value, seen) {
  if (value === undefined) return 'undefined';
  if (value === null) return 'null';
  if (typeof value === 'number') return Object.is(value, -0) ? '-0' : String(value);
  if (typeof value === 'string') return JSON.stringify(value);
  if (typeof value === 'boolean') return String(value);
  if (typeof value !== 'object') return typeof value;
  seen = seen || [];
  if (seen.includes(value)) return 'cycle';
  const inner = seen.concat([value]);
  const tag = Object.prototype.toString.call(value).slice(8, -1);
  const of = (v) => describe(v, inner);
  if (tag === 'Error') return `Error(${value.name}, ${value.message}, ${value.stack === 'STACK' ? 'STACK' : 'own stack'})`;
  if (tag === 'Date') return `Date(${value.getTime()})`;
  if (tag === 'Map') return `Map(${[...value].map(of).join(',')})`;
  if (tag === 'Set') return `Set(${[...value].map(of).join(',')})`;
  if (tag === 'ArrayBuffer') return `ArrayBuffer(${Array.from(new Uint8Array(value)).join(',')})`;
  if (ArrayBuffer.isView(value)) return `${value.constructor.name}(${Array.from(value).join(',')})`;
  if (Array.isArray(value)) {
    const items = [];
    for (let i = 0; i < value.length; i++) items.push(i in value ? of(value[i]) : 'hole');
    return `[${items.join(',')}]`;
  }
  return `${tag}{${Object.keys(value).map((key) => {
    try { return `${key}:${of(value[key])}`; } catch (err) { return `${key}:throws`; }
  }).join(',')}}`;
}

function thrown(err) { return `threw ${err && err.name}: ${err && err.message}`; }
async function settle() { for (let i = 0; i < 4; i++) await new Promise((resolve) => setImmediate(resolve)); }

// One main process and its windows, joined as the host joins them: a page's message reaches the channel as a
// frame, and a command for a page is evaluated in it as source. Every string that crosses goes into wire.
function makeApp(tree) {
  const wire = [];
  const seen = [];
  const pages = new Map();
  const { Channel } = require(path.join(tree, 'channel.js'));
  const channel = Object.create(Channel.prototype);
  Object.assign(channel, { buffer: '', unfinished: [], lines: [], nextId: 1, pending: new Map(), answers: new Map(), handlers: new Map(), deferred: [] });
  const feed = (frame) => channel.onData(Buffer.from(JSON.stringify(frame) + '\n'));
  let syncReply = null;
  let nextCallId = 1;
  // How a window is made isn't IPC, and differs from upstream's: documents-test.js has it
  channel.callSync = (method) => (method === 'window.create' ? {} : null);
  channel.socket = {
    write(line) {
      const frame = JSON.parse(line);
      if (frame.m === 'window.create') return;
      wire.push(`main ${line}`);
      if (frame.t === 'res') { syncReply = frame; return; }
      const page = frame.p && pages.get(frame.p.windowId);
      if (frame.m === 'window.send') {
        page.run(`window.__electronRuntime.dispatch(${JSON.stringify(frame.p)})`);
      } else if (frame.m === 'window.executeJavaScript') {
        const result = app.answer === undefined ? page.run(frame.p.script) : app.answer;
        wire.push(`eval ${result}`);
        setImmediate(() => feed({ t: 'res', id: frame.id, ok: true, r: result }));
      }
    },
  };
  const electron = require(path.join(tree, 'electron', 'index.js')).build(channel, {
    appPath: home, resourcePath: home, bundlePath: home, appName: 'CodecTest', appVersion: '1',
  });

  function open() {
    const window = new electron.BrowserWindow();
    const bridge = {
      log: (message) => seen.push(`page log ${message}`),
      send(string) {
        wire.push(`page ${string}`);
        feed({ t: 'evt', n: 'ipc.rendererAsync', p: { ...JSON.parse(string), windowId: window.id } });
      },
      sendSync(string) {
        wire.push(`page sync ${string}`);
        syncReply = null;
        feed({ t: 'call', id: nextCallId++, m: 'ipc.rendererSync', p: { ...JSON.parse(string), windowId: window.id } });
        const reply = JSON.stringify({ value: syncReply && syncReply.ok ? syncReply.r : null });
        wire.push(`host ${reply}`);
        return reply;
      },
    };
    const page = loadRenderer(path.join(tree, 'renderer.js'), bridge);
    pages.set(window.id, page);
    return { window, page, ipc: page.window.__electronRuntime.electron.ipcRenderer };
  }

  const app = { electron, wire, seen, open };
  return app;
}

const got = (app, label, ...values) => app.seen.push(`${label} ${values.map((v) => describe(v)).join(' | ')}`);
const inPage = (ctx, source) => ctx.page.run(`(${source})`);
const inMain = (source) => vm.runInThisContext(`(${source})`);

// Each path carries the value and records what arrives; "arrivals" is how many records a delivery makes.
const PATHS = {
  async 'send'(app, a, source) {
    app.electron.ipcMain.on('c', (event, ...args) => got(app, 'main got', ...args));
    a.ipc.send('c', inPage(a, source), 'second');
  },
  async 'sendSync'(app, a, source) {
    app.electron.ipcMain.on('c', (event, ...args) => {
      got(app, 'main got', ...args);
      event.returnValue = inMain(source);
    });
    got(app, 'page got reply', a.ipc.sendSync('c', inPage(a, source)));
  },
  async 'invoke resolved'(app, a, source) {
    app.electron.ipcMain.handle('c', async (event, ...args) => { got(app, 'main got', ...args); return inMain(source); });
    a.ipc.invoke('c', inPage(a, source)).then((v) => got(app, 'page resolved', v), (e) => got(app, 'page rejected', thrown(e)));
  },
  async 'invoke rejected'(app, a, source) {
    app.electron.ipcMain.handle('c', async (event, ...args) => { got(app, 'main got', ...args); throw inMain(source); });
    a.ipc.invoke('c', inPage(a, source)).then((v) => got(app, 'page resolved', v), (e) => got(app, 'page rejected', thrown(e)));
  },
  async 'invoke without a handler'(app, a, source) {
    a.ipc.invoke('c', inPage(a, source)).then((v) => got(app, 'page resolved', v), (e) => got(app, 'page rejected', thrown(e)));
  },
  async 'postMessage'(app, a, source) {
    app.electron.ipcMain.on('c', (event, ...args) => got(app, 'main got', ...args));
    a.ipc.postMessage('c', inPage(a, source));
  },
  async 'webContents.send'(app, a, source) {
    a.ipc.on('c', (event, ...args) => got(app, 'page got', ...args));
    a.window.webContents.send('c', inMain(source), 'second');
  },
  async 'event.reply'(app, a, source) {
    a.ipc.on('r', (event, ...args) => got(app, 'page got', ...args));
    app.electron.ipcMain.on('c', (event) => event.reply('r', inMain(source)));
    a.ipc.send('c');
  },
  async 'MessagePort'(app, a, source) {
    const { port1, port2 } = new app.electron.MessageChannelMain();
    const sent = inMain(source);
    port2.on('message', (event) => { got(app, 'port got', event.data); got(app, 'same object', Object.is(event.data, sent)); });
    port1.postMessage(sent);
  },
  async 'BroadcastChannel'(app, a, source) {
    const b = app.open();
    b.page.window.onBroadcast = (data) => got(app, 'other window got', data);
    b.page.run('new BroadcastChannel("n").onmessage = function (event) { onBroadcast(event.data); }');
    a.page.window.message = inPage(a, source);
    a.page.run('new BroadcastChannel("n").postMessage(message)');
  },
  async 'executeJavaScript'(app, a, source) {
    a.window.webContents.executeJavaScript(source)
      .then((v) => got(app, 'main resolved', v), (e) => got(app, 'main rejected', thrown(e)));
  },
  async 'executeJavaScript promise'(app, a, source) {
    a.window.webContents.executeJavaScript(`Promise.resolve(${source})`)
      .then((v) => got(app, 'main resolved', v), (e) => got(app, 'main rejected', thrown(e)));
  },
  async 'executeJavaScript rejected'(app, a, source) {
    a.window.webContents.executeJavaScript(`Promise.reject(${source})`)
      .then((v) => got(app, 'main resolved', v), (e) => got(app, 'main rejected', thrown(e)));
  },
};

// Messages the runtime sends on its own, and answers to executeJavaScript that its wrapper would not make.
const OWN = {
  async 'heartbeat'(app, a) {
    a.page.intervals.forEach((beat) => beat());
    got(app, 'window has beaten', a.window.rendererInitialized);
  },
  async 'audio state'(app, a) {
    a.window.webContents.on('audio-state-changed', (event) => got(app, 'main got', event));
    const media = new a.page.window.HTMLMediaElement();
    Object.assign(media, { paused: false, ended: false, muted: false, volume: 1 });
    a.page.listeners.play({ target: media });
  },
};
for (const [name, answer] of [['not JSON', 'not json'], ['empty', ''], ['null', 'null']]) {
  OWN[`eval answer ${name}`] = async (app, a) => {
    app.answer = answer;
    a.window.webContents.executeJavaScript('1')
      .then((v) => got(app, 'main resolved', v), (e) => got(app, 'main rejected', thrown(e)));
  };
}

async function run(tree, pathName, source) {
  const logged = [];
  const saved = { warn: console.warn, error: console.error };
  console.warn = console.error = (...args) => logged.push(args.join(' '));
  try {
    const app = makeApp(tree);
    const a = app.open();
    try { await (PATHS[pathName] || OWN[pathName])(app, a, source); } catch (err) { app.seen.push(thrown(err)); }
    await settle();
    return { wire: app.wire, seen: app.seen, logged };
  } finally {
    Object.assign(console, saved);
  }
}

const results = new Map();   // "path / value" -> the runtime tree's run

async function test_same_bytes_and_results_as_upstream() {
  const different = [];
  for (const pathName of Object.keys(PATHS)) {
    for (const [name, source] of Object.entries(VALUES)) {
      const key = `${pathName} / ${name}`;
      const upstream = await run(TREES.upstream, pathName, source);
      const runtime = await run(TREES.runtime, pathName, source);
      results.set(key, runtime);
      try { assert.deepStrictEqual(runtime, upstream); } catch (err) { different.push(`${key}: ${err.message}`); }
    }
  }
  for (const name of Object.keys(OWN)) {
    const upstream = await run(TREES.upstream, name);
    const runtime = await run(TREES.runtime, name);
    results.set(name, runtime);
    try { assert.deepStrictEqual(runtime, upstream); } catch (err) { different.push(`${name}: ${err.message}`); }
  }
  assert.strictEqual(different.length, 0, `${different.length} differ; the first:\n${different[0]}`);
}

// Two runs that delivered nothing are equal too, so the harness is held to delivering, and to today's gaps.
async function test_the_harness_delivers() {
  for (const pathName of Object.keys(PATHS)) {
    const { seen } = results.get(`${pathName} / plain`);
    assert.ok(seen.some((line) => /^(main|page|port|other window)\b.*\b(got|resolved|rejected)\b/.test(line)),
      `${pathName} delivered nothing: ${JSON.stringify(seen)}`);
  }
  const has = (key, part) => {
    const { wire, seen } = results.get(key);
    assert.ok(wire.concat(seen).some((line) => line.includes(part)),
      `${key}: no line with ${part} in ${JSON.stringify({ wire, seen })}`);
  };
  has('heartbeat', 'window has beaten true');
  has('audio state', 'main got Object{audible:true}');
  has('eval answer not JSON', 'main resolved "not json"');
  has('eval answer empty', 'main resolved undefined');
  has('eval answer null', 'main rejected');
  has('send / Uint8Array', '"args":[{"0":137,"1":80},"second"]');
  has('send / Uint8Array', 'main got Object{0:137,1:80} | "second"');
  has('send / Error', 'main got Object{__error:true,name:"RangeError",message:"boom",stack:"STACK"}');
  has('sendSync / Error', 'page got reply Object{}');
  has('sendSync / __error look-alike', 'page got reply Error(Error, not an Error, own stack)');
  has('webContents.send / __error look-alike', 'page got Object{__error:true');
  has('invoke resolved / __error look-alike', 'page resolved Object{__error:true');
  has('invoke resolved / cycle', 'page rejected "threw TypeError');
  has('send / cycle', 'threw TypeError');
  has('invoke resolved / Date', 'page resolved "1970-01-02T00:00:00.000Z"');
  has('BroadcastChannel / plain', 'other window got Object{s:"text"');
  has('MessagePort / Map', 'same object true');
  has('executeJavaScript promise / Set', 'main resolved Object{}');
}

// Most codec functions return their input, so bytes and results cannot show that a path goes through them. In a
// copy of the runtime each one instead marks what it returns: "#side.function" on every string, however deep.
// "name" keys route a broadcast and stay; "audible" is a boolean, so it is negated. ES5, for the page.
const TAG = `
function __tag(value, label) {
  if (typeof value === 'string') return value + '#' + label;
  if (Array.isArray(value)) return value.map(function (v) { return __tag(v, label); });
  if (!value || typeof value !== 'object') return value;
  var out = {};
  for (var key in value) {
    out[key] = key === 'name' ? value[key] : key === 'audible' ? !value[key] : __tag(value[key], label);
  }
  return out;
}
`;

function taggedCopy() {
  const tree = path.join(home, 'tagged');
  fs.cpSync(TREES.runtime, tree, { recursive: true });
  fs.appendFileSync(path.join(tree, 'codec.js'), `${TAG}
for (const fn of Object.keys(module.exports)) {
  const real = module.exports[fn];
  module.exports[fn] = function () { return __tag(real.apply(this, arguments), 'main.' + fn); };
}
`);
  const renderer = path.join(tree, 'renderer.js');
  const source = fs.readFileSync(renderer, 'utf8');
  const marked = source.replace(/\n  var codec = \(function \(\) \{\n[\s\S]*?\n  \}\)\(\);\n/, (block) => `${block}${TAG}
  window.__codecNames = Object.keys(codec);
  window.__codecNames.forEach(function (fn) {
    var real = codec[fn];
    codec[fn] = function () {
      var out = real.apply(this, arguments);
      if (fn !== 'encodeEnvelope') return __tag(out, 'page.' + fn);
      var envelope = JSON.parse(out);          // a suffix would not be JSON, so the envelope gains a field
      envelope.via = 'page.encodeEnvelope';
      return JSON.stringify(envelope);
    };
  });
`);
  assert.notStrictEqual(marked, source, 'renderer.js has no codec to mark');
  fs.writeFileSync(renderer, marked);
  return tree;
}

const PE = '#page.encodeArgs', PD = '#page.decodeArgs', PR = '#page.decodeResult', PS = '#page.decodeSyncReply';
const ME = '#main.encodeArgs', MD = '#main.decodeArgs', MR = '#main.encodeResult', MV = '#main.decodeEvalResult';
const MC = '#main.clonePortMessage';

// Each path, what it does with plain strings, and exactly what must arrive.
const TAGGED = [
  ['send', ['v' + PE + MD], (app, a, arrive) => {
    app.electron.ipcMain.on('c', (event, v) => arrive(v));
    a.ipc.send('c', 'v');
  }],
  ['postMessage', ['v' + PE + MD], (app, a, arrive) => {
    app.electron.ipcMain.on('c', (event, v) => arrive(v));
    a.ipc.postMessage('c', 'v');
  }],
  ['sendSync', ['v' + PE + MD, 'r' + MR + PS], (app, a, arrive) => {
    app.electron.ipcMain.on('c', (event, v) => { arrive(v); event.returnValue = 'r'; });
    arrive(a.ipc.sendSync('c', 'v'));
  }],
  ['invoke resolved', ['v' + PE + MD, 'r' + MR + ME + PR], (app, a, arrive) => {
    app.electron.ipcMain.handle('c', async (event, v) => { arrive(v); return 'r'; });
    a.ipc.invoke('c', 'v').then(arrive);
  }],
  ['invoke rejected', ['v' + PE + MD, 'r' + MR + ME + PR], (app, a, arrive) => {
    app.electron.ipcMain.handle('c', async (event, v) => { arrive(v); throw new Error('r'); });
    a.ipc.invoke('c', 'v').catch((err) => arrive(err.message));
  }],
  ['invoke without a handler', ["no handler registered for 'c'" + MR + ME + PR], (app, a, arrive) => {
    a.ipc.invoke('c').catch((err) => arrive(err.message));
  }],
  ['webContents.send', ['v' + ME + PD], (app, a, arrive) => {
    a.ipc.on('c', (event, v) => arrive(v));
    a.window.webContents.send('c', 'v');
  }],
  ['event.reply', ['v' + ME + PD], (app, a, arrive) => {
    a.ipc.on('r', (event, v) => arrive(v));
    app.electron.ipcMain.on('c', (event) => event.reply('r', 'v'));
    a.ipc.send('c');
  }],
  ['MessagePort', ['v' + MC], (app, a, arrive) => {
    const { port1, port2 } = new app.electron.MessageChannelMain();
    port2.on('message', (event) => arrive(event.data));
    port1.postMessage('v');
  }],
  ['BroadcastChannel', ['v' + PE + MD + ME + PD], (app, a, arrive) => {
    const b = app.open();
    b.page.window.arrive = arrive;
    b.page.run('new BroadcastChannel("n").onmessage = function (event) { arrive(event.data); }');
    a.page.run('new BroadcastChannel("n").postMessage("v")');
  }],
  ['executeJavaScript', ['v' + MV], (app, a, arrive) => {
    a.window.webContents.executeJavaScript('"v"').then(arrive);
  }],
  ['executeJavaScript throwing', ['v' + MV], (app, a, arrive) => {
    a.window.webContents.executeJavaScript('throw new Error("v")').catch((err) => arrive(err.message));
  }],
  ['executeJavaScript promise', ['v' + MD], (app, a, arrive) => {
    a.window.webContents.executeJavaScript('Promise.resolve("v")').then(arrive);
  }],
  ['executeJavaScript rejected', ['v' + MD], (app, a, arrive) => {
    a.window.webContents.executeJavaScript('Promise.reject("v")').catch((err) => arrive(err.message));
  }],
  ['heartbeat', [true], async (app, a, arrive) => {
    a.page.intervals.forEach((beat) => beat());
    arrive(a.window.rendererInitialized);
  }],
  // The window starts audible, so only the mark's negation of "audible: true" makes a change to report.
  ['audio state', [false], (app, a, arrive) => {
    a.window.audible = true;
    a.window.webContents.on('audio-state-changed', (event) => arrive(event.audible));
    const media = new a.page.window.HTMLMediaElement();
    Object.assign(media, { paused: false, ended: false, muted: false, volume: 1 });
    a.page.listeners.play({ target: media });
  }],
];

async function test_every_codec_result_arrives() {
  const tree = taggedCopy();
  const wrong = [];
  const marks = [];                 // every mark seen anywhere it was expected to land
  let names = [];
  const saved = { warn: console.warn, error: console.error };
  console.warn = console.error = () => {};
  try {
    for (const [pathName, expected, drive] of TAGGED) {
      const app = makeApp(tree);
      const a = app.open();
      const arrived = [];
      try { await drive(app, a, (v) => arrived.push(v)); } catch (err) { arrived.push(thrown(err)); }
      await settle();
      try { assert.deepStrictEqual(arrived, expected); }
      catch (err) { wrong.push(`${pathName}: arrived ${JSON.stringify(arrived)}, want ${JSON.stringify(expected)}`); }
      const sent = app.wire.filter((line) => line.startsWith('page '));
      for (const line of sent) {
        if (!line.includes('"via":"page.encodeEnvelope"')) wrong.push(`${pathName}: sent without the codec: ${line}`);
      }
      marks.push(...arrived.map(String), ...sent);
      names = Object.keys(require(path.join(tree, 'codec.js'))).map((fn) => `main.${fn}`)
        .concat(Array.from(a.page.window.__codecNames, (fn) => `page.${fn}`));
    }
  } finally {
    Object.assign(console, saved);
  }
  // A function whose mark lands nowhere is unused, or is on a path this test lacks.
  // main.decodeResult reads what an engine that names its documents gives: documents-test.js.
  for (const name of names) {
    if (name !== 'main.decodeResult' && !marks.some((mark) => mark.includes(name))) wrong.push(`${name} marked nothing that arrived`);
  }
  assert.strictEqual(wrong.length, 0, `\n  ${wrong.join('\n  ')}`);
}

// The text rules beside it: outside the codecs no IPC value is encoded, decoded or passed on as received.
async function test_codec_is_the_only_encoder() {
  const read = (name) => fs.readFileSync(path.join(TREES.runtime, name), 'utf8')
    .split('\n').filter((line) => !/^\s*\/\//.test(line)).join('\n');
  const wrong = [];
  const renderer = read('renderer.js');
  const codec = /\n  var codec = \(function \(\) \{\n[\s\S]*?\n  \}\)\(\);\n/.exec(renderer);
  if (!codec) wrong.push('renderer.js has no codec');
  const rest = codec ? renderer.replace(codec[0], '\n') : renderer;
  for (const pattern of [/bridge\.send(Sync)?\(\s*JSON/, /JSON\.parse\(raw/]) {
    if (pattern.test(rest)) wrong.push(`renderer.js matches ${pattern} outside its codec`);
  }

  const index = read('electron/index.js');
  // The debug log prints the wire's own text, which passes nothing on.
  const passed = index.replace(/codec\.decodeArgs\(payload\.args(, (!!payload\.frame|true))?\)/g, '').replace(/JSON\.stringify\(payload\.args\)/g, '');
  if (/payload\.args/.test(passed)) wrong.push('index.js passes payload.args on without codec.decodeArgs');
  if ((index.match(/codec\.encodeResult\(/g) || []).length !== 4) {
    wrong.push('index.js does not encode the sendSync result and the three of an invoke with codec.encodeResult');
  }

  const browserWindow = read('electron/browser-window.js');
  if (/[{,]\s*args\s*(:\s*args\s*)?\}/.test(browserWindow) || /payload\.args/.test(browserWindow)) {
    wrong.push('browser-window.js passes args on without codec.encodeArgs');
  }
  if (!browserWindow.includes('codec.encodeArgs(args, ctx.attributed)')) wrong.push('browser-window.js never calls codec.encodeArgs');
  if (/JSON\.parse\(raw/.test(browserWindow)) wrong.push('browser-window.js parses an eval result itself');

  if (!read('electron/message-channel.js').includes('codec.clonePortMessage(message)')) {
    wrong.push('message-channel.js passes a port message on without codec.clonePortMessage');
  }
  assert.deepStrictEqual(wrong, []);
}

process.exitCode = 1;           // until it is through: Node ends with 0 when a case waits for what never comes
(async () => {
  let failed = 0;
  for (const test of [test_same_bytes_and_results_as_upstream, test_the_harness_delivers,
    test_every_codec_result_arrives, test_codec_is_the_only_encoder]) {
    try { await test(); console.log(`ok ${test.name}`); }
    catch (err) { failed++; console.log(`FAIL ${test.name}: ${err.message}`); }
  }
  // The shim holds timers, which would keep the process alive.
  process.exit(failed ? 1 : 0);
})();
