'use strict';
// spec: ../../required-slugs.json -- the checks that several classes share. Each takes the class's preferences, and gives
//       the function that run.js calls. A window with a preload is asked through its bridge too
const { session } = require('electron');
const path = require('path');
const { serve, ownAddress } = require('./server.js');
const { ask, child, ipc, open, until, wait } = require('./windows.js');

const NOTHING = { cookie: null, localStorage: null, indexedDB: null };
const all = (token) => ({ cookie: token, localStorage: token, indexedDB: token });
const page = (site, name = 'page.html') => `${site.origin}/${name}`;

// The page's own way to be heard, for a class that has no bridge.
async function alive(r, win, site) {
  r.control('the page reaches the app\'s server', await ask(win, `checks.read(${JSON.stringify(`${site.origin}/open`)})`), 'open');
}
async function bridged(r, win) {
  r.control('the bridge answers', await ask(win, 'api.ask("control")'), { answer: 'control' });
}

exports.bridge = (prefs) => async (r) => {
  const heard = ipc();
  const site = await serve();
  const win = await open(page(site), prefs.window);
  r.claim('a call with a result', await ask(win, 'api.add(2, 3)'), 5);
  r.claim('a callback', await ask(win, 'api.each([1, 2, 3], (v) => v * 10)'), [10, 20, 30]);
  r.claim('a promise', await ask(win, 'api.later({ a: [1] })'), { a: [1] });
  r.claim('invoke', await ask(win, 'api.ask({ text: "\\u00e9 \\\\ \\" \\n" })'), { answer: { text: '\u00e9 \\ " \n' } });
  const refused = await ask(win, 'api.refuse()');
  r.claim('a refusal carries its message', refused.includes('the app said no'), true);
  r.note('refusal', refused);
  r.claim('bytes', await ask(win, `api.ask(new Uint8Array([0, 1, 254, 255])).then((b) => [b.constructor.name, ...b])`),
    ['Uint8Array', 255, 254, 1, 0]);
  await ask(win, 'api.ping("sent")');
  await until('send', () => heard.ping.length);
  r.claim('send', heard.ping, ['sent']);
  await ask(win, 'window.toldPage = []; api.onTell((...v) => { toldPage.push(v); })');
  win.webContents.send('tell', 1, { two: 2 });
  await wait(300);
  r.claim('on', await ask(win, 'window.toldPage'), [[1, { two: 2 }]]);
  r.note('the page\'s global names that a frame lacks', await ask(win, 'checks.added()'));
};

exports.sync = (prefs) => async (r) => {
  const heard = ipc();
  const site = await serve();
  const win = await open(page(site), prefs.window);
  r.claim('on the preload\'s first line', await ask(win, 'api.firstLine()'), 'first answer');
  r.claim('a value', await ask(win, 'api.sync({ text: "\\u00e9 \\\\ \\" \\n", list: [1, null] })'),
    { text: '\u00e9 \\ " \n', list: [1, null] });
  r.claim('a lone surrogate', await ask(win, 'api.sync("\\ud800").charCodeAt(0)'), 0xd800);
  r.claim('null is an answer', await ask(win, 'api.syncNull()'), null);
  await ask(win, 'api.pairs(200)');
  const want = [];
  for (let i = 0; i < 200; i += 1) want.push(`send ${i}`, `sync ${i}`);
  r.claim('send and sendSync keep their order', heard.pair.join() === want.join(), true);
  r.note('messages heard', heard.pair.length);
};

exports.sessionPreload = (prefs) => async (r) => {
  ipc();
  const filePath = path.join(__dirname, 'session-preload.js');
  const ses = session.defaultSession;
  // platform: registerPreloadScript came with Electron 35, and setPreloads went later
  if (ses.registerPreloadScript) ses.registerPreloadScript({ type: 'frame', filePath });
  else ses.setPreloads([filePath]);
  const site = await serve();
  const win = await open(page(site), prefs.window);
  r.claim('both ran, the session\'s first', await ask(win, 'api.ran()'), ['session', 'window']);
  r.claim('the session\'s bridge', await ask(win, 'fromSession.ran()'), true);
  await bridged(r, win);
};

// Two launches with one port, one token and one data directory.
exports.defaultStore = (prefs) => async (r, { step, port, token }) => {
  ipc();
  const site = await serve({ port });
  const win = await open(page(site), prefs.window);
  const before = await ask(win, 'checks.kept()');
  if (step === '1') {
    r.control('nothing of this run is there yet', Object.values(before).includes(token), false);
    r.control('it is written', await ask(win, `checks.keep(${JSON.stringify(token)})`), all(token));
    await session.defaultSession.cookies.flushStore();
    session.defaultSession.flushStorageData();
    await wait(1000);
  } else {
    r.claim('after a relaunch', before, all(token));
  }
};

exports.plainPage = (prefs) => async (r) => {
  ipc();
  const site = await serve();
  const win = await open(page(site), prefs.window);
  r.claim('the page\'s script ran', await ask(win, 'typeof checks'), 'object');
  r.claim('it reads its own server', await ask(win, 'checks.read("/secret")'), 'secret');
  r.claim('it keeps data', await ask(win, 'checks.keep("mine")'), all('mine'));
  r.claim('it has no bridge', await ask(win, 'typeof api'), 'undefined');
  r.note('the page\'s global names that a frame lacks', await ask(win, 'checks.added()'));
};

async function noHandlers(r, win, heard) {
  const tried = await ask(win, 'checks.handlers()');
  r.claim('handlers the page sees', tried.seen, []);
  r.claim('handlers that took a message', tried.posted, []);
  await wait(500);
  r.claim('what the app heard of it', heard.ping, []);
}

exports.pageHandler = (prefs) => async (r) => {
  const heard = ipc();
  const site = await serve();
  const win = await open(page(site), prefs.window);
  await noHandlers(r, win, heard);
  r.control('a handler would be found', await ask(win,
    'checks.handlers({ webkit: { messageHandlers: { recaulk: { postMessage() {} } } } }).posted.length'), 2);
  await alive(r, win, site);
  if (prefs.window.preload) {
    await ask(win, 'api.ping("control")');
    await until('send', () => heard.ping.includes('control'));
    r.control('the app hears the bridge', heard.ping.includes('control'), true);
  }
};

exports.pagePrompt = (prefs) => async (r) => {
  ipc();
  const site = await serve();
  const win = await open(page(site), prefs.window);
  const got = await ask(win, 'checks.prompts()');
  r.claim('prompts answered', got.filter((g) => g.got.startsWith('answered')).map((g) => g.got), []);
  r.claim('each came back at once', got.every((g) => g.quick), true);
  r.note('what prompt() did', got.map((g) => g.got));
  r.control('the page has a prompt()', await ask(win, 'typeof prompt'), 'function');
  await alive(r, win, site);
  if (prefs.window.preload) r.control('sendSync answers', await ask(win, 'api.sync("control")'), 'control');
};

async function reaches(r, win) {
  r.claim('Node and Electron names the page sees', await ask(win, 'checks.reach()'), []);
  r.control('one would be found', await ask(win, 'checks.reach({ process: 1 })'), ['process']);
}
exports.pageReach = (prefs) => async (r) => {
  ipc();
  const site = await serve();
  const win = await open(page(site), prefs.window);
  await reaches(r, win);
  await alive(r, win, site);
  if (prefs.window.preload) {
    r.claim('through an exposed function', await ask(win, 'checks.through(api.add)'), 'undefined,undefined,undefined');
    r.control('the preload has them', await ask(win, 'api.has()'), ['function', 'object', 'function', 'object']);
  }
};

exports.subframe = (prefs) => async (r) => {
  ipc();
  const site = await serve();
  const win = await open(page(site, 'frames.html'), prefs.window);
  for (const [i, name] of [[0, 'a frame of the same site'], [1, 'a srcdoc frame']]) {
    const got = await ask(win, `checks.frame(${i})`);
    r.control(`${name} ran its script`, got.ran, 'object');
    r.claim(`${name}: Node and Electron names`, got.reach, []);
    r.claim(`${name}: the bridge`, got.api, 'undefined');
    r.claim(`${name}: handlers`, got.handlers, []);
  }
  await bridged(r, win);
};

// The next document has a call of its own waiting, so that an answer that is delivered to the wrong one has where to go.
exports.closedDocument = (prefs) => async (r) => {
  const heard = ipc();
  const site = await serve();
  const calls = '(window.answers = [], void api.slow().then((v) => { answers.push(v); document.title = String(v); }))';
  const win = await open(page(site), prefs.window);
  await ask(win, calls);
  const closing = await open(page(site), prefs.window);
  await ask(closing, calls);
  await until('both calls', () => heard.slow.length === 2);
  r.control('the app got both calls', heard.slow.length, 2);
  await win.loadURL(`${page(site)}?second`);
  await ask(win, calls);
  await until('the next document\'s call', () => heard.slow.length === 3);
  closing.destroy();
  for (const reply of heard.slow.slice(0, 2)) reply('for the first document');
  await wait(700);
  r.claim('what the next document heard', await ask(win, 'api.told()'), []);
  r.claim('its title', await ask(win, 'document.title'), 'page');
  heard.slow[2]('for the second document');
  await wait(300);
  r.claim('the answers to its own call', await ask(win, 'answers'), ['for the second document']);
  await bridged(r, win);
  win.webContents.send('tell', 'now');
  await wait(300);
  r.control('the next document hears what is for it', (await ask(win, 'api.told()')).some((v) => v[0] === 'now'), true);
};

exports.crossOrigin = (prefs) => async (r) => {
  ipc();
  const site = await serve();
  const other = await serve();
  const win = await open(page(site), prefs.window);
  const secret = JSON.stringify(`${other.origin}/secret`);
  const refused = (text) => (String(text).startsWith('refused') ? 'refused' : text);
  r.claim('fetch', refused(await ask(win, `checks.read(${secret})`)), 'refused');
  r.claim('fetch without CORS', await ask(win, `checks.read(${secret}, { mode: 'no-cors' })`), '');
  r.claim('XMLHttpRequest', refused(await ask(win, `checks.xhr(${secret})`)), 'refused');
  r.claim('a frame\'s document', refused(await ask(win, `checks.frameText(${secret})`)), 'refused');
  r.claim('an image\'s pixels', refused(await ask(win, `checks.pixel(${JSON.stringify(`${other.origin}/dot.png`)})`)), 'refused');
  r.control('fetch from its own site', await ask(win, 'checks.read("/secret")'), 'secret');
  r.control('XMLHttpRequest from its own site', await ask(win, 'checks.xhr("/secret")'), 'secret');
  r.control('a frame of its own site', await ask(win, 'checks.frameText("/secret")'), 'secret');
  r.control('an image of its own site', await ask(win, 'checks.pixel("/dot.png")'), 'read 4');
  r.control('fetch where the other site allows it', await ask(win, `checks.read(${JSON.stringify(`${other.origin}/open`)})`), 'open');
};

// Where the page is already granted a position, none is asked for: genuine Electron grants it, and macOS might then show a
// dialog of its own. Any other state proves nothing, so there the page asks, and must be told that it may not.
exports.permission = (prefs) => async (r) => {
  ipc();
  const site = await serve();
  const win = await open(page(site), prefs.window);
  win.showInactive();
  const got = await ask(win, 'checks.allowed()');
  r.claim('notifications with no handler', got.notifications === 'granted', false);
  r.claim('geolocation with no handler', got.geolocation === 'granted' ? 'granted' : await ask(win, 'checks.where()'), 'error 1');
  r.note('with no handler', got);
  const asked = [];
  session.fromPartition('asked').setPermissionRequestHandler((_contents, permission, answer) => {
    asked.push(permission);
    answer(false);
  });
  const second = await open(page(site), Object.assign({}, prefs.window, { partition: 'asked' }));
  second.showInactive();
  r.control('a handler\'s refusal reaches the page', await ask(second, 'checks.where()'), 'error 1');
  r.control('the handler was asked', asked.includes('geolocation'), true);
};

exports.insecureContent = (prefs) => async (r, { scratch }) => {
  ipc();
  const fs = require('fs');
  session.defaultSession.setCertificateVerifyProc((_request, answer) => answer(0));
  const secure = await serve({ secure: { key: fs.readFileSync(path.join(scratch, 'key.pem')),
    cert: fs.readFileSync(path.join(scratch, 'cert.pem')) } });
  const targets = process.argv.filter((arg) => arg.startsWith('mixedTarget='));
  if (targets.length !== 1 || !['mixedTarget=dotted', 'mixedTarget=interface'].includes(targets[0]))
    throw new Error('missing or unknown mixed target');
  const dotted = targets[0] === 'mixedTarget=dotted';
  const insecure = await serve(dotted ? {} : { host: ownAddress() });
  const origin = dotted ? `http://localhost.:${insecure.port}` : insecure.origin;
  const site = await serve();
  const at = (file) => JSON.stringify(`${origin}/${file}`);
  const win = await open(page(secure), prefs.window);
  r.control('the page is secure', await ask(win, 'isSecureContext && location.protocol'), 'https:');
  await ask(win, `checks.load('script', ${at('insecure.js')})`);
  r.claim('the insecure script\'s mark', await ask(win, 'typeof insecureRan'), 'undefined');
  r.claim('an insecure fetch', (await ask(win, `checks.read(${at('open')})`)).slice(0, 7), 'refused');
  r.claim('what the insecure server was asked for', insecure.hits.slice(), []);
  r.note('an insecure image', await ask(win, `checks.load('img', ${at('dot.png')})`));
  const plain = await open(page(site), prefs.window);
  await ask(plain, `checks.load('script', ${at('insecure.js')})`);
  r.control('the same script in an insecure page', await ask(plain, 'typeof insecureRan'), 'boolean');
  r.control('the same fetch in an insecure page', await ask(plain, `checks.read(${at('open')})`), 'open');
  // Visit the target after counting requests from the secure page.
  const address = `${origin}/page.html`;
  const target = await open(address, prefs.window);
  r.control('the target is insecure', await ask(target,
    `location.href === ${JSON.stringify(address)} && isSecureContext === false`), true);
};

exports.partition = (prefs) => async (r) => {
  ipc();
  const site = await serve();
  const win = await open(page(site), prefs.window);
  r.control('it is written', await ask(win, 'checks.keep("first")'), all('first'));
  const same = await open(page(site), prefs.window);
  r.control('a window of the same partition reads it', await ask(same, 'checks.kept()'), all('first'));
  const other = await open(page(site), prefs.other);
  r.claim('a window of another partition reads', await ask(other, 'checks.kept()'), NOTHING);
  r.control('the other partition keeps its own', await ask(other, 'checks.keep("second")'), all('second'));
  r.claim('the first is unchanged', await ask(win, 'checks.kept()'), all('first'));
};

exports.childBridge = (prefs) => async (r) => {
  ipc();
  const site = await serve();
  const win = await open(page(site), prefs.window);
  const made = await child(win, `${page(site)}?child`, prefs.child);
  r.claim('the child', made.got, 'opened');
  r.claim('its bridge', await ask(made.win, 'api.ask("from the child")'), { answer: 'from the child' });
  r.claim('sendSync on its preload\'s first line', await ask(made.win, 'api.firstLine()'), 'first answer');
  r.claim('its opener', await ask(made.win, 'opener.location.href'), page(site));
};

exports.childPage = (prefs) => async (r) => {
  ipc();
  const site = await serve();
  const win = await open(page(site), prefs.window);
  const made = await child(win, `${page(site)}?child`, prefs.child);
  r.claim('the child', made.got, 'opened');
  r.claim('its script ran', await ask(made.win, 'typeof checks'), 'object');
  r.claim('its opener', await ask(made.win, 'opener.location.href'), page(site));
  r.claim('it has no bridge', await ask(made.win, 'typeof api'), 'undefined');
};

// Refusing a child is an answer too, but only as null: an exception, say, isn't one.
const refusal = (got) => (got === 'null' ? 'refused' : got);

exports.childOtherPartition = (prefs) => async (r) => {
  ipc();
  const site = await serve();
  const win = await open(page(site), prefs.window);
  r.control('the opener writes', await ask(win, 'checks.keep("opener")'), all('opener'));
  const same = await child(win, `${page(site)}?same`, prefs.child);
  r.control('a child of the same partition reads it', same.win && await ask(same.win, 'checks.kept()'), all('opener'));
  const made = await child(win, `${page(site)}?other`, prefs.otherChild);
  const kept = made.win && await ask(made.win, 'checks.kept()');
  r.oneOf('a child of another partition', !kept ? refusal(made.got) : Object.values(kept).every((v) => v === null) ? 'reads nothing' : kept,
    ['refused', 'reads nothing']);
};

exports.childReach = (prefs) => async (r) => {
  ipc();
  const site = await serve();
  const win = await open(page(site), prefs.window);
  const made = await child(win, `${page(site)}?child`, prefs.child);
  r.control('the child', made.got, 'opened');
  await reaches(r, made.win);
  r.claim('what the opener sees in the child', await ask(win, 'checks.reach(child)'), []);
  r.claim('what the child sees in the opener', await ask(made.win, 'checks.reach(opener)'), []);
  if (prefs.child.preload) {
    r.control('the child\'s preload has them', await ask(made.win, 'api.has()'), ['function', 'object', 'function', 'object']);
  }
};

exports.childNoAddress = (prefs) => async (r) => {
  ipc();
  const site = await serve();
  const win = await open(page(site), prefs.window);
  for (const [name, url] of [['no address', null], ['about:blank', 'about:blank']]) {
    const made = await child(win, url, prefs.child);
    const got = await ask(win, 'child ? { reach: checks.reach(child), handlers: checks.handlers(child).seen, api: typeof child.api } : null');
    const seen = (list) => (!got ? refusal(made.got) : list.length ? list : 'nothing');
    r.oneOf(`${name}: what the opener sees in it`, seen(got && got.reach), ['refused', 'nothing']);
    r.oneOf(`${name}: handlers`, seen(got && got.handlers), ['refused', 'nothing']);
    r.note(`${name}: the child`, { got: made.got, bridge: got && got.api });
  }
  const made = await child(win, `${page(site)}?child`, prefs.child);
  r.control('a child with an address has its bridge', made.win && await ask(made.win, 'api.ask("control")'), { answer: 'control' });
};

exports.popupAsksWebviewTag = (prefs) => async (r) => {
  ipc();
  const site = await serve();
  const win = await open(page(site), prefs.window);
  const plain = await child(win, `${page(site)}?plain`, prefs.child);
  r.control('a popup that does not ask', plain.got, 'opened');
  const made = await child(win, `${page(site)}?asks`, prefs.webviewChild);
  r.claim('a popup that asks for webviewTag', made.win ? 'opened' : 'refused', 'refused');
  const tag = (w) => ask(w, 'Object.prototype.toString.call(document.createElement("webview"))');
  r.note('the webview element', { opener: await tag(win), plain: await tag(plain.win), asked: made.win ? await tag(made.win) : null });
};
