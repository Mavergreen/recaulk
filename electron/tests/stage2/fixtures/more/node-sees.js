'use strict';
// What a process or a thread that has Node, and is not the app, sees of Electron.
const { parentPort } = require('worker_threads');
let electron;
try {
  const got = require('electron');
  electron = typeof got === 'object' ? Object.getOwnPropertyNames(got).sort() : typeof got;
} catch (e) {
  electron = `throws ${e.code || e.name}`;
}
const got = { electron, versions: { electron: String(process.versions.electron), chrome: typeof process.versions.chrome }, type: String(process.type),
  members: ['crash', 'noAsar', 'resourcesPath', 'hang', 'getSystemVersion', 'getCreationTime', 'getHeapStatistics', 'getProcessMemoryInfo',
    'getSystemMemoryInfo', 'helperExecPath', 'defaultApp', 'mas', 'sandboxed', 'contextIsolated', 'parentPort'].filter((n) => n in process) };
if (parentPort) parentPort.postMessage(got);
else require('fs').writeSync(1, `said ${JSON.stringify(got)}\n`);
