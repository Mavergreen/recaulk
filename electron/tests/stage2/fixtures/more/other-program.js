'use strict';
// Starts ended/ under the same Electron, and tells how it went. What still runs after `ms` is killed: it is this program's own.
const { spawn } = require('child_process');
const fs = require('fs');
const path = require('path');

const OPTIONS = process.argv.slice(1).filter((a) => a.startsWith('--'));

function program(command, { env = {}, ms = 4000, now = () => {} } = {}) {
  return new Promise((resolve) => {
    const child = spawn(process.execPath, command, { env: { ...process.env, ...env }, stdio: ['ignore', 'pipe', 'pipe'] });
    const said = [];
    const errors = [];
    let out = '';
    let err = '';
    let killed = false;
    const lines = (text, each) => { const all = text.split('\n'); const rest = all.pop(); all.forEach(each); return rest; };
    child.stdout.on('data', (d) => {
      out = lines(out + d, (line) => {
        if (!line.startsWith('said ')) return;
        said.push(JSON.parse(line.slice(5)));
        if (said[said.length - 1] === 'now') now(child);
      });
    });
    // Chromium's own lines begin with a process id and a time, which say nothing here.
    child.stderr.on('data', (d) => { err = lines(err + d, (line) => { if (line.trim() && !/^\[\d+[:/]/.test(line)) errors.push(line); }); });
    const timer = setTimeout(() => { killed = true; child.kill('SIGKILL'); }, ms);
    child.on('error', (e) => { clearTimeout(timer); resolve({ said, ended: `could not start: ${e.code}` }); });
    child.on('close', (status, signal) => {
      clearTimeout(timer);
      resolve({ said, ended: killed ? `still running after ${ms} ms` : signal || status, errors: errors.slice(0, 6) });
    });
  });
}

function ended(how, scratch, { words = [], ...options } = {}) {
  const data = fs.mkdtempSync(path.join(scratch, 'ended-'));
  return program([...OPTIONS, path.join(__dirname, 'ended'), `how=${how}`, `data=${data}`, ...words], options);
}

// {name: await work(name)} for each, a few at a time.
async function each(names, work, atOnce = 3) {
  const got = {};
  const left = [...names];
  await Promise.all(Array.from({ length: atOnce }, async () => {
    while (left.length) { const name = left.shift(); got[name] = await work(name); }
  }));
  return Object.fromEntries(names.map((name) => [name, got[name]]));
}

module.exports = { each, ended, program };
