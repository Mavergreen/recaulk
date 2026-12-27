// An entry that is an ES module, and waits at its top level: does "ready" wait for it?
import { writeSync } from 'node:fs';
import { createRequire } from 'node:module';

const { app } = createRequire(import.meta.url)('electron');
const [how, data] = ['how', 'data'].map((name) => process.argv.find((a) => a.startsWith(`${name}=`)).slice(name.length + 1));
const say = (what) => { writeSync(1, `said ${JSON.stringify(what)}\n`); };
const wait = (ms) => new Promise((resolve) => { setTimeout(resolve, ms); });

app.setPath('userData', data);
app.on('will-finish-launching', () => say('will-finish-launching'));
app.on('ready', () => say('ready'));
say('the entry starts');
if (how === 'an ES module that waits') await wait(800);
// An unsettled promise that nothing could settle: there is nothing left to wait for.
if (how === 'an ES module that waits for nothing') { setTimeout(() => { say('a timer ran'); app.exit(0); }, 1500).unref(); await new Promise(() => {}); }
say(`the entry ends, and it is ${app.isReady() ? 'ready' : 'not ready'}`);
app.on('ready', () => say('ready, for a listener added at the end'));
await app.whenReady();
await wait(200);
say('whenReady is over');
app.exit(0);
