'use strict';
// spec: run_fixtures.py "judge" -- one launch checks one slug and prints one line of JSON for it. Arguments: fixture=SLUG,
//       and where given step=N, port=N, token=TEXT, data=DIR (the app's own data), scratch=DIR (its certificate and files)
const { app } = require('electron');
const fs = require('fs');

const args = {};
for (const a of process.argv) {
  const m = /^(fixture|step|port|token|data|scratch)=(.*)$/s.exec(a);
  if (m) args[m[1]] = m[2];
}

class Report {
  constructor() { this.claims = {}; this.controls = {}; this.notes = {}; }
  static add(to, name, value) {
    if (name in to) throw new Error(`${name} is reported twice`);
    to[name] = value;
  }
  // What the class promises.
  claim(name, got, want) { Report.add(this.claims, name, { got: plain(got), want: plain(want) }); }
  // The same, where the class allows more than one answer. The runner names the one that was given.
  oneOf(name, got, allowed) { Report.add(this.claims, name, { got: plain(got), one_of: plain(allowed) }); }
  // What must hold for the claims to mean anything.
  control(name, got, want) { Report.add(this.controls, name, { got: plain(got), want: plain(want) }); }
  // An answer that is only recorded.
  note(name, got) { Report.add(this.notes, name, plain(got)); }
}

// JSON has no undefined, and an answer that is missing must not look like one that was left out.
function plain(value) {
  return value === undefined ? 'undefined' : JSON.parse(JSON.stringify(value, (_k, v) =>
    (v === undefined ? 'undefined' : typeof v === 'bigint' ? `${v}n` : v)));
}

let told = false;
function tell(report, error) {
  if (told) return;
  told = true;
  const line = JSON.stringify({
    fixture: args.fixture || null, step: Number(args.step || 1), electron: process.versions.electron || null,
    claims: report.claims, controls: report.controls, notes: report.notes,
    error: error ? String((error && error.stack) || error) : null,
  });
  // platform: a pipe takes a long line in pieces, and app.exit() would drop what console.log still holds
  const bytes = Buffer.from(`${line}\n`);
  for (let at = 0; at < bytes.length;) {
    try {
      at += fs.writeSync(1, bytes, at);
    } catch (e) {
      if (e.code !== 'EAGAIN') throw e;
    }
  }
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
