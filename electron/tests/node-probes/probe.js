// spec: cases.m, verify.py "THE LOG FORMAT" -- the app's own JavaScript: the body of EHNodeHost.h's bootstrap,
//       function (host, settings, require). What a probe needs of Node, and the endings' events.
'use strict';
const fs = require('fs'), path = require('path'), net = require('net'), crypto = require('crypto');
const {Worker} = require('worker_threads'), {PerformanceObserver} = require('perf_hooks');
const load = require('module').createRequire(settings.directory + '/');
const {options} = settings;
const note = (name, value = '') => host.post('note', [name, String(value)]);
const result = (name, value) => host.post('result', [name, value]);
const done = () => host.post('done');
const hr = () => Number(process.hrtime.bigint()) / 1e6;
let offset = 0;     // Node's clock against the one every process shares: measured, not assumed to be the same
const now = () => Math.floor(hr() + offset - settings.zero);

process.exitCode = settings.case === 'n3' ? 23 : 0;
const on = {}, answers = {};

on.hello = () => {
  // Work that a wrong descriptor or a bad snapshot would break: the thread pool, a worker, and what is written to stdout
  result('snapshot_used', globalThis.snapshotMarker !== undefined);
  fs.readFile(process.execPath, (error) => {
    if (error) throw error;
    console.log('hello');
    new Worker('', {eval: true}).on('exit', done);
  });
};
on.liveWorker = () => new Worker("require('worker_threads').parentPort.postMessage('up'); for (;;);", {eval: true}).once('message', done);
on.exitUnderLoad = () => {
  for (let i = 0; i < 2; i++) new Worker('let a = []; for (;;) { a.push(new Array(100)); if (a.length > 1e4) a = []; }', {eval: true});
  const read = () => fs.readFile(process.execPath, read);
  const hash = () => crypto.pbkdf2('a', 'b', 20000, 64, 'sha512', hash);
  for (let i = 0; i < 4; i++) { read(); hash(); }
  let junk = [];
  setInterval(() => { for (let i = 0; i < 1e4; i++) junk.push({i}); if (junk.length > 1e5) junk = []; }, 1);
  setTimeout(() => process.exit(24), 300);
};
on.crash = () => load('./addon.node').crash();

// N1: each fire of the interval begins a read. N2 has its own interval and no reads.
const fires = [], reads = [];
on.n1 = () => setInterval(() => {
  const at = now(), read = [at, null];
  fires.push(at);
  reads.push(read);
  fs.readFile(options.file, (error) => { if (!error) read[1] = now(); });
}, 50);
on.n2 = () => setInterval(() => fires.push(now()), 1000);
answers.collect = () => ({node: fires, reads});
on.answer = () => setTimeout(() => fs.readFile(process.execPath, done), 10);

// N1b
const counts = {immediates: 0, reads: 0};
let storming = false;
on.storm = () => {
  storming = true;
  const spin = () => { counts.immediates++; if (storming) setImmediate(spin); };
  const read = () => { if (storming) fs.readFile(options.file, (error) => { if (error) throw error; counts.reads++; read(); }); };
  for (let i = 0; i < 10; i++) spin();
  for (let i = 0; i < 8; i++) read();
};
on.calm = () => { storming = false; };
answers.counts = () => ({...counts});

// N3's load, and what each ending does. A busy worker, file and crypto work on the thread pool, and garbage
const finished = {file: [], crypto: [], gc: []};
let beats, lastBeats = 0, ending;
on.load = (how) => {
  ending = how;
  beats = new Int32Array(new SharedArrayBuffer(4));
  new Worker(`const beats = require('worker_threads').workerData; let a = [];
    for (;;) { a.push(new Array(100)); if (a.length > 1e4) a = []; Atomics.add(beats, 0, 1); }`, {eval: true, workerData: beats});
  const did = (kind) => { finished[kind].push(hr()); if (finished[kind].length > 20000) finished[kind].splice(0, 10000); };
  const read = () => fs.readFile(options.file, (error) => { if (error) throw error; did('file'); read(); });
  const hash = () => crypto.pbkdf2('a', 'b', 4000, 64, 'sha512', (error) => { if (error) throw error; did('crypto'); hash(); });
  for (let i = 0; i < 4; i++) { read(); hash(); }
  new PerformanceObserver((list) => { for (const _ of list.getEntries()) did('gc'); }).observe({entryTypes: ['gc']});
  let junk = [];
  setInterval(() => { for (let i = 0; i < 1e4; i++) junk.push({i}); if (junk.length > 1e5) junk = []; }, 5);
};
answers.load = () => {
  const since = hr() - 2000, beat = Atomics.load(beats, 0), busy = beat !== lastBeats;
  lastBeats = beat;
  const recent = (kind) => finished[kind].filter((at) => at > since).length;
  return {worker_busy: busy, file: recent('file'), crypto: recent('crypto'), gc: recent('gc')};
};
on.quit = () => {
  note('before_quit');
  if (ending === 'term_twice') host.callSync('hold', null);   // an app that asks something first, and waits for the answer
  note('will_quit');
  if (ending === 'exit_will_quit') process.exit(24);
  note('quit');
  host.post('quitDone');
};
on.exit = answers.exit = () => process.exit(24);
on.fatal = () => setTimeout(() => { throw new Error('nothing catches this'); }, 1);

// N4: four kinds of work, each begun a few ms after the last of its lane ended, until "rest"
let resting = false;
const work = {};
on.work = (from) => {
  const kind = (name, lanes, begin) => {
    const mine = work[name] = {begun: 0, done: 0, bad: 0, per_minute: []};
    const next = (lane) => {
      if (resting) return;
      mine.begun++;
      begin(lane, (right) => {
        const minute = Math.floor((hr() + offset - from) / 60000);
        while (mine.per_minute.length <= minute) mine.per_minute.push(0);
        mine.done++;
        mine.per_minute[minute]++;
        if (!right) mine.bad++;
        setTimeout(next, 10, lane);
      });
    };
    for (let lane = 0; lane < lanes; lane++) next(lane);
  };
  const sum = (bytes) => crypto.createHash('sha256').update(bytes).digest('hex');
  const directory = fs.mkdtempSync(path.join(options.scratch, 'work.'));

  kind('file', 2, (lane, over) => {
    const file = path.join(directory, `file${lane}`), bytes = crypto.randomBytes(32768);
    fs.writeFile(file, bytes, (error) => {
      if (error) throw error;
      fs.readFile(file, (failed, back) => { if (failed) throw failed; over(sum(back) === sum(bytes)); });
    });
  });

  const socket = path.join(directory, 's'), waiting = [];
  net.createServer((end) => end.pipe(end)).listen(socket, () => kind('socket', 2, (lane, over) => {
    const start = () => {
      const bytes = crypto.randomBytes(16384);
      waiting[lane].want = bytes; waiting[lane].got = []; waiting[lane].length = 0; waiting[lane].over = over;
      waiting[lane].end.write(bytes);
    };
    if (waiting[lane]) { start(); return; }
    const mine = waiting[lane] = {end: net.connect(socket, start)};
    mine.end.on('data', (part) => {
      mine.got.push(part);
      mine.length += part.length;
      if (mine.length >= mine.want.length) mine.over(Buffer.concat(mine.got).equals(mine.want));
    });
  }));

  const worker = new Worker(`const {parentPort} = require('worker_threads'), crypto = require('crypto');
    parentPort.on('message', ({lane, bytes}) => parentPort.postMessage({lane,
      sum: crypto.createHash('sha256').update(bytes).digest('hex')}));`, {eval: true});
  const asked = [];
  worker.on('message', ({lane, sum: got}) => { const {want, over} = asked[lane]; asked[lane] = null; over(got === want); });
  kind('worker', 2, (lane, over) => {
    const bytes = crypto.randomBytes(8192);
    asked[lane] = {want: sum(bytes), over};
    worker.postMessage({lane, bytes});
  });

  const addon = load('./addon.node'), sent = [];
  let number = 0;
  const lanes = addon.events((lane, got, right) => {
    // An event without its lane belongs to nobody: the one that waits for it is never done, and that is the finding
    if (lane < 0 || !sent[lane]) { note('failed', `an event for lane ${lane}`); work.kevent64.bad++; return; }
    const {want, over} = sent[lane];
    sent[lane] = null;
    over(right && got === want);
  });
  kind('kevent64', lanes, (lane, over) => {
    sent[lane] = {want: ++number, over};
    if (!addon.send(lane, number, 4 + number % 4000)) throw new Error('the pipe took nothing');
  });
};
on.rest = () => {
  resting = true;
  const until = hr() + 30000;
  const wait = () => {
    if (Object.values(work).some((one) => one.begun !== one.done) && hr() < until) setTimeout(wait, 20);
    else { result('work', work); done(); }
  };
  wait();
};

// N6: the same code on the main thread and in a worker
const family = `(require, options, over) => {
  const {spawn, spawnSync} = require('child_process'), fs = require('fs'), path = require('path');
  const kinds = {ordinary: {}, cwd: {cwd: '/'}, detached: {detached: true}, both: {cwd: '/', detached: true}};
  const children = {}, names = Object.keys(kinds);
  const next = () => {
    const name = names.shift();
    if (!name) { over(children); return; }
    const file = path.join(options.scratch, 'fds.' + process.pid + '.' + name);
    // the pipe at 3 is passed on purpose, so that a list that lacks it is known to be no list
    const how = {...kinds[name], stdio: ['ignore', 'pipe', 'pipe', 'pipe']};
    const ended = () => {
      children[name] = {open: JSON.parse(fs.readFileSync(file, 'utf8')), asked: [3]};
      next();
    };
    if (options.who === 'spawnSync') { spawnSync(options.fds, [file], how); ended(); }
    else spawn(options.fds, [file], how).on('exit', ended);
  };
  next();
}`;
on.children = (who) => {
  const over = (children) => { result('children', children); done(); };
  if (who !== 'worker') { eval(family)(require, options, over); return; }
  new Worker(`const {parentPort, workerData} = require('worker_threads');
    (${family})(require, workerData, (children) => parentPort.postMessage(children));`, {eval: true, workerData: {...options}})
    .on('message', over);
};

// N8
on.keychain = ({act, service}) => {
  const addon = load('./keychain-addon.node');
  result('quiet', addon.quiet());
  result('answer', addon[act](service));
  done();
};

host.receive({
  event(name, payload) { on[name](payload); },
  reply() {},
  request(method, payload) { return answers[method](payload); },
});
offset = host.callSync('now', null) - hr();
host.loaded();
