'use strict';
// spec: electron/runtime/host/EHMainProcess.h, electron/runtime/js/channel.js -- what our JavaScript puts on fd 3 and makes of
//       what comes: which commands wait for a person, which the host may answer late, whose session a command is about,
//       and which document a message came from and goes to. The host is a stand-in. What Electron does is by reading where a case
//       says so, and UNVERIFIED: no genuine run has been asked.
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');

const ROOT = path.resolve(__dirname, '../../runtime');
for (const name of ['EH_DEBUG', 'EH_TRACE', 'EH_DEFAULT_UA']) delete process.env[name];
const home = fs.mkdtempSync(path.join(os.tmpdir(), 'documents-test.'));
process.env.HOME = home;
process.on('exit', () => fs.rmSync(home, { recursive: true, force: true }));

const { Channel } = require(path.join(ROOT, 'js/channel.js'));
const { build } = require(path.join(ROOT, 'js/electron/index.js'));
const settle = async () => { for (let i = 0; i < 4; i++) await new Promise((resolve) => setImmediate(resolve)); };

// The whole of our electron module on a channel whose other end is this test. sent: every frame but callSync's; asked: callSync's
// methods and payloads, which answers[method] answers.
function start() {
  const channel = Object.create(Channel.prototype);
  Object.assign(channel, { buffer: '', nextId: 1, pending: new Map(), handlers: new Map(), deferred: [] });
  const host = { sent: [], asked: [], answers: {} };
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

const cases = {
  // spec: electron/runtime/host/EHChannel.m drainCommands -- it leaves these queued while the host waits for the app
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
