'use strict';
// spec: stage2/final_stores.py. This test app runs only in the fresh guest account.
const { app, BrowserWindow, session } = require('electron');
const fs = require('fs');
const path = require('path');
const args = Object.fromEntries(process.argv.filter(a => /^(phase|folder|port)=/.test(a)).map(a => {
  const i = a.indexOf('=');
  return [a.slice(0, i), a.slice(i + 1)];
}));
const { phase, folder, port } = args;
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
const windows = new Map();
const file = name => path.join(folder, name);
function publish(name, value) {
  fs.writeFileSync(file(name + '.tmp'), JSON.stringify(value));
  fs.renameSync(file(name + '.tmp'), file(name));
}
async function awaitFile(name) {
  const end = Date.now() + 15000;
  while (!fs.existsSync(file(name))) {
    if (Date.now() > end) throw new Error('missing ' + name);
    await wait(50);
  }
}
async function observe(name, tag) {
  if (!windows.has(name)) {
    const webPreferences = { preload: path.join(__dirname, 'preload.js') };
    if (name !== 'default') webPreferences.partition = 'persist:' + name;
    const win = new BrowserWindow({ show: false, webPreferences });
    windows.set(name, win);
    await win.loadURL('http://127.0.0.1:' + port + '/store.html');
  }
  const wc = windows.get(name).webContents;
  if (tag) await wc.executeJavaScript('write(' + JSON.stringify(tag) + ')', true);
  return wc.executeJavaScript('read()', true);
}
async function all() {
  const result = {};
  for (const name of ['one', 'ONE', 'two', 'default']) result[name] = await observe(name);
  return result;
}
async function run() {
  if (phase === 'seed') {
    const before = await all();
    await observe('default', 'default');
    await observe('one', 'first');
    await observe('two', 'second');
    return { before, written: await all() };
  }
  if (phase === 'again') return all();
  if (phase === 'clear') {
    const before = await all();
    await session.fromPartition('persist:ONE').clearStorageData();
    return { before, cleared: await all() };
  }
  if (phase !== 'hold' && phase !== 'peer') throw new Error('unknown phase');
  const holder = phase === 'hold';
  const other = holder ? 'peer' : 'hold';
  const name = holder ? 'one' : 'two';
  const result = { before: await observe(name) };
  if (!holder) result.shared = await observe('one');
  // Both initial reads precede either write. Both processes stay up through both writes.
  publish(phase + '-pid', process.pid);
  if (holder) publish('ready', true);
  await awaitFile(other + '-pid');
  result.written = await observe(name, holder ? 'changed-one' : 'changed-two');
  publish(phase + '-done', { pid: process.pid, other: JSON.parse(fs.readFileSync(file(other + '-pid'), 'utf8')) });
  await awaitFile(other + '-done');
  if (holder) await awaitFile('resume');
  return result;
}
app.whenReady().then(async () => {
  const result = await run();
  if (phase !== 'again') await wait(7000);
  publish(phase, result);
  app.quit();
}).catch(error => { console.error(error); app.exit(1); });
