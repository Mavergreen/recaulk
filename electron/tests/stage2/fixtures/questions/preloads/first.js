'use strict';
const { ipcRenderer } = require('electron');
ipcRenderer.send('order', 'the session\'s preload');
throw new Error('the first preload fails');
