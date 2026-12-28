'use strict';
// spec: stage2/final_apps.py. Both apps use this script, the same server and separate keys.
const { app, BrowserWindow } = require('electron');
const fs = require('fs');
const path = require('path');
const input = JSON.parse(fs.readFileSync(path.join(__dirname, 'input.json'), 'utf8'));

function measure(who, token) {
  if (token) {
    document.cookie = who + '=' + token + '; max-age=86400; path=/';
    localStorage.setItem(who, token);
  }
  const result = { cookie: {}, storage: {}, port: Number(location.port), origin: location.origin };
  for (const key of ['a', 'b']) {
    const found = document.cookie.split(/; */).find(part => part.startsWith(key + '='));
    result.cookie[key] = found ? found.slice(2) : null;
    result.storage[key] = localStorage.getItem(key);
  }
  return result;
}

app.whenReady().then(async () => {
  const window = new BrowserWindow({ show: false, webPreferences: { preload: path.join(__dirname, 'preload.js') } });
  await window.loadURL('http://127.0.0.1:' + input.port + '/plain.html');
  const expression = '(' + measure.toString() + ')(' + JSON.stringify(input.who) + ',' + JSON.stringify(input.token) + ')';
  const answer = await window.webContents.executeJavaScript(expression, true);
  fs.writeFileSync(path.join(__dirname, 'answer.json'), JSON.stringify(answer));
  if (input.token) await new Promise(resolve => setTimeout(resolve, 7000));
  app.quit();
}).catch(error => { console.error(error); app.exit(1); });
