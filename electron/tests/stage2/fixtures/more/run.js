'use strict';
// spec: ../common/run.js, which this replaces here; run_fixtures.py "noted" -- each answer is printed as soon as it is there,
//       so that a question that is cut short keeps those it has, and a case that goes wrong costs only itself
const { app } = require('electron');
const fs = require('fs');

const args = {};
for (const a of process.argv) {
  const m = /^(fixture|step|port|token|data|scratch)=(.*)$/s.exec(a);
  if (m) args[m[1]] = m[2];
}

// spec: run_fixtures.py --seconds, 40 -- what isn't done by then is said to be missing, while there is time to say it
const UNTIL = Date.now() + 34000;

// JSON has no undefined, and an answer that is missing must not look like one that was left out.
function plain(value) {
  return value === undefined ? 'undefined' : JSON.parse(JSON.stringify(value, (_k, v) =>
    (v === undefined ? 'undefined' : typeof v === 'bigint' ? `${v}n` : v)));
}

function print(what) {
  // platform: a pipe takes a long line in pieces, and app.exit() would drop what console.log still holds
  const bytes = Buffer.from(`${JSON.stringify(what)}\n`);
  for (let at = 0; at < bytes.length;) {
    try {
      at += fs.writeSync(1, bytes, at);
    } catch (e) {
      if (e.code !== 'EAGAIN') throw e;
    }
  }
}

class Report {
  constructor() { this.claims = {}; this.controls = {}; this.notes = {}; }
  static add(to, name, value) {
    if (name in to) throw new Error(`${name} is reported twice`);
    to[name] = value;
  }
  // What must hold for the answers to mean anything.
  control(name, got, want) { Report.add(this.controls, name, { got: plain(got), want: plain(want) }); }
  note(name, got) {
    Report.add(this.notes, name, plain(got));
    print({ noted: [name, this.notes[name]] });
  }
  // The same of what `work` gives, or why it gave nothing within `ms`. Gives the answer, or null.
  async case(name, work, ms = 6000) {
    const left = Math.min(ms, UNTIL - Date.now());
    if (left < 500) {
      this.note(name, 'not asked: there was no time left');
      return null;
    }
    let timer;
    const late = new Promise((_resolve, reject) => { timer = setTimeout(() => reject(new Error(`nothing after ${left} ms`)), left); });
    try {
      const got = await Promise.race([Promise.resolve().then(work), late]);
      this.note(name, got);
      return got;
    } catch (e) {
      this.note(name, `failed: ${(e && e.message) || e}`);
      return null;
    } finally {
      clearTimeout(timer);
    }
  }
  // Several cases, `atOnce` at a time: {name: answer}.
  async cases(names, work, { atOnce = 1, ms = 6000 } = {}) {
    const got = {};
    const left = [...names];
    await Promise.all(Array.from({ length: atOnce }, async () => {
      while (left.length) { const name = left.shift(); got[name] = await this.case(name, () => work(name), ms); }
    }));
    return got;
  }
}

let told = false;
function tell(report, error) {
  if (told) return;
  told = true;
  print({ fixture: args.fixture || null, step: Number(args.step || 1), electron: process.versions.electron || null,
    claims: report.claims, controls: report.controls, notes: report.notes, error: error ? String((error && error.stack) || error) : null });
}

function run(fixtures) {
  const report = new Report();
  const fail = (error) => { tell(report, error || new Error('failed')); app.exit(1); };
  // platform: Electron shows a dialog for an exception that nothing catches
  process.on('uncaughtException', fail);
  process.on('unhandledRejection', fail);
  if (args.data) app.setPath('userData', args.data);
  app.on('window-all-closed', () => {});
  app.whenReady().then(async () => {
    const check = Object.prototype.hasOwnProperty.call(fixtures, args.fixture) && fixtures[args.fixture];
    if (!check) throw new Error(`no fixture ${args.fixture}`);
    await check(report, args);
    tell(report, null);
    app.quit();
  }).catch(fail);
}

module.exports = { run };
