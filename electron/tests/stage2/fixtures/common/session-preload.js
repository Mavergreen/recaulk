'use strict';
const { contextBridge } = require('electron');
globalThis.preloadsRan = (globalThis.preloadsRan || []).concat('session');
contextBridge.exposeInMainWorld('fromSession', { ran: () => true });
