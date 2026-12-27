'use strict';
// Starts ended/ under the same Electron, and tells how it went. What still runs after `ms` is killed: it is this program's own.
const { spawn } = require('child_process');
const fs = require('fs');
const path = require('path');

const OPTIONS = process.argv.slice(1).filter((a) => a.startsWith('--'));
// Chromium's own lines begin with a process id and a time, and macOS's with a date. They say nothing here.
const THEIRS = /^\[\d+[:/]|^\d{4}-\d\d-\d\d \d\d:/;

function program(command, { env = {}, ms = 4000, now = () => {} } = {}) {
  return new Promise((resolve) => {
    const child = spawn(process.execPath, command, { env: { ...process.env, ...env }, stdio: ['ignore', 'pipe', 'pipe'] });
    const said = [];
    const errors = [];
    let out = '';
    let err = '';
    let killed = false;
    let over = false;
    const lines = (text, each) => { const all = text.split('\n'); const rest = all.pop(); all.forEach(each); return rest; };
    child.stdout.on('data', (d) => {
      out = lines(out + d, (line) => {
        if (!line.startsWith('said ')) return;
        try { said.push(JSON.parse(line.slice(5))); } catch (e) { errors.push(`no JSON: ${line}`); }
        if (said[said.length - 1] === 'now') Promise.resolve().then(() => now(child)).catch((e) => errors.push(`no signal: ${e.message}`));
      });
    });
    child.stderr.on('data', (d) => { err = lines(err + d, (line) => { if (line.trim() && !THEIRS.test(line)) errors.push(line); }); });
    const timer = setTimeout(() => { killed = true; child.kill('SIGKILL'); }, ms);
    const done = (ended) => {
      if (over) return;
      over = true;
      clearTimeout(timer);
      resolve({ said, ended, errors: errors.slice(0, 12) });
    };
    child.on('error', (e) => done(`could not start: ${e.code}`));
    // A helper that outlives it may keep the pipes open.
    const how = (status, signal) => (killed ? `still running after ${ms} ms` : signal || status);
    child.on('exit', (status, signal) => setTimeout(() => done(how(status, signal)), 1000));
    child.on('close', (status, signal) => done(how(status, signal)));
  });
}

// `entry` is the app's directory below this one.
function ended(how, scratch, { words = [], entry = 'ended', ...options } = {}) {
  const data = fs.mkdtempSync(path.join(scratch, 'ended-'));
  return program([...OPTIONS, path.join(__dirname, entry), `how=${how}`, `data=${data}`, ...words], options);
}

module.exports = { ended, program };
