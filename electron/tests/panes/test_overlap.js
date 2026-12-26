// platform: host-agnostic -- node
// spec: pages/pane-host.js "overlapping" -- it never misses what covers the pane or takes its clicks, and a page's permanent
//       empty overlay root is not one of those. Elements are stood in for by objects with the few members it reads
'use strict';
const assert = require('assert');
const path = require('path');
const {overlapping} = require(path.join(__dirname, 'pages', 'pane-host.js'));

const PLAIN = {display: 'block', visibility: 'visible', opacity: '1', position: 'static', zIndex: 'auto', pointerEvents: 'auto',
               backgroundColor: 'rgba(0, 0, 0, 0)', backgroundImage: 'none', boxShadow: 'none', outlineStyle: 'none', outlineWidth: '0px',
               ...Object.fromEntries(['Top', 'Right', 'Bottom', 'Left'].flatMap((s) => [[`border${s}Style`, 'none'], [`border${s}Width`, '0px']]))};
const OVER = [150, 250, 300, 350], BESIDE = [700, 0, 800, 50], ALL = [0, 0, 800, 600];
const RED = {backgroundColor: 'rgb(255, 0, 0)'}, FIXED = {position: 'fixed', zIndex: '10'}, THROUGH = {pointerEvents: 'none'};

function element(name, box, style, ...children) {
  const node = {nodeType: 1, nodeName: name, style: {...PLAIN, ...style}, children, ownerDocument: page,
    getBoundingClientRect: () => ({left: box[0], top: box[1], right: box[2], bottom: box[3], width: box[2] - box[0], height: box[3] - box[1]}),
    contains: (other) => node === other || children.some((c) => c.nodeType === 1 && c.contains(other)),
    compareDocumentPosition: (other) => (page.order.indexOf(node) < page.order.indexOf(other) ? 4 : 2)};
  children.forEach((child, n) => { child.nextSibling = children[n + 1] || null; });
  const elements = children.filter((c) => c.nodeType === 1);
  elements.forEach((child, n) => { child.nextElementSibling = elements[n + 1] || null; });
  node.firstChild = children[0] || null;
  node.firstElementChild = elements[0] || null;
  return node;
}
const text = (data) => ({nodeType: 3, data});
const page = {};
function covered(before, after, wrap = {}) {
  const pane = element('WEBVIEW', [100, 200, 636, 460], {});
  page.body = element('BODY', ALL, {}, ...before, element('DIV', ALL, wrap, pane), ...after);
  page.order = [];
  (function walk(node) { page.order.push(node); node.children.filter((c) => c.nodeType === 1).forEach(walk); })(page.body);
  const found = overlapping(pane, (node) => node.style);
  return !!found;
}
const div = (box, style, ...children) => element('DIV', box, style, ...children);

const cases = {
  'nothing else': [false, [], []],
  'the app\'s own empty root, which takes no clicks': [false, [], [div(ALL, {...FIXED, ...THROUGH})]],
  'a menu in that root': [true, [], [div(ALL, {...FIXED, ...THROUGH}, div(OVER, RED))]],
  'a menu beside the pane': [false, [], [div(ALL, {...FIXED, ...THROUGH}, div(BESIDE, RED))]],
  'a transparent full-window layer that takes clicks': [true, [], [div(ALL, FIXED)]],
  'a tooltip, which takes none and paints': [true, [], [div(OVER, {...FIXED, ...THROUGH, ...RED})]],
  'bare text that takes no clicks': [true, [], [div(OVER, {...FIXED, ...THROUGH}, text('hi'))]],
  'white space that takes no clicks': [false, [], [div(OVER, {...FIXED, ...THROUGH}, text('  \n'))]],
  'only a border': [true, [], [div(OVER, {...FIXED, ...THROUGH, borderTopStyle: 'solid', borderTopWidth: '1px'})]],
  'only a shadow': [true, [], [div(OVER, {...FIXED, ...THROUGH, boxShadow: '0 0 4px #000'})]],
  'a picture that takes no clicks': [true, [], [element('IMG', OVER, {...FIXED, ...THROUGH})]],
  'a canvas, whatever it holds': [true, [], [element('CANVAS', OVER, {...FIXED, ...THROUGH})]],
  'one with display: none': [false, [], [div(OVER, {...FIXED, ...RED, display: 'none'})]],
  'one with visibility: hidden': [false, [], [div(OVER, {...FIXED, ...RED, visibility: 'hidden'})]],
  'a visible child of a hidden one': [true, [], [div(OVER, {...FIXED, visibility: 'hidden'}, div(OVER, RED))]],
  'at opacity 0, but taking clicks': [true, [], [div(OVER, {...FIXED, ...RED, opacity: '0'})]],
  'at opacity 0, taking none': [false, [], [div(OVER, {...FIXED, ...RED, ...THROUGH, opacity: '0'})]],
  'a later sibling with no z-index': [true, [], [div(OVER, RED)]],
  'an earlier element in the flow, under the pane': [false, [div(OVER, RED)], []],
  'an earlier element raised above it': [true, [div(OVER, {...RED, position: 'absolute', zIndex: '5'})], []],
  'a child of an earlier raised one': [true, [div(BESIDE, FIXED, div(OVER, RED))], []],
  'the pane\'s own raised ancestor': [false, [], [], {...RED, position: 'relative', zIndex: '5'}],
  'an empty box': [false, [], [div([200, 300, 200, 300], {...FIXED, ...RED})]],
};
for (const [name, [want, ...page_]] of Object.entries(cases)) assert.strictEqual(covered(...page_), want, name);
console.log(`test_overlap: ${Object.keys(cases).length} cases OK`);
