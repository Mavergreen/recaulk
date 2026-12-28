// main.js puts describe() before this.
const { contextBridge, ipcRenderer } = require('electron');
const made = (tag, inside = '') => { const e = document.createElement(tag); e.innerHTML = inside; return e; };
const FIELDS = '<input name="first" value="a"><input name="second" value="b">';
const OPTIONS = '<option value="a">a</option><option value="b">b</option>';
const styled = () => { const e = made('div'); e.style.color = 'red'; e.className = 'one two'; return e; };
const MAKE = {
  'an ordinary object': () => ({ a: 1 }),
  'a div': () => made('div'),
  'a form': () => made('form'),
  'a form with named fields': () => made('form', FIELDS),
  'a select': () => made('select'),
  'a select with options': () => made('select', OPTIONS),
  'the options of a select': () => made('select', OPTIONS).options,
  'an object element': () => made('object'),
  'an embed element': () => made('embed'),
  'an element\'s style': () => styled().style,
  'an element\'s classList': () => styled().classList,
};
const failed = (e) => `${e && e.name}: ${e && e.message}`;
contextBridge.exposeInMainWorld('elements', {
  names: () => Object.keys(MAKE),
  async send(name) {
    let value;
    try { value = MAKE[name](); } catch (e) { return JSON.stringify({ 'could not be made': failed(e) }); }
    const it = describe(value);
    try {
      return JSON.stringify({ it, 'comes back': describe(await ipcRenderer.invoke('object', value)) });
    } catch (e) {
      return JSON.stringify({ it, rejects: failed(e) });
    }
  },
});
