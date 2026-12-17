#!/bin/sh
# Print the pinned module IDs and display names without loading the application.
set -eu
cd "$(dirname "$0")/../.."
export GIT_NO_REPLACE_OBJECTS=1
exec node - <<'JS'
'use strict';
const fs = require('node:fs');
const { execFileSync } = require('node:child_process');
const assert = require('node:assert/strict');
const pin = '50646792971a554743669c2276d9c23ee8758b52';
const app = 'tests/app';
const imported = 'electron/upstream/';

function git(...args) {
  return execFileSync('git', args, { encoding: 'utf8' });
}

function source(path) {
  const pinned = git('show', pin + ':' + path);
  assert.equal(fs.readFileSync(imported + path, 'utf8'), pinned, 'import differs: ' + path);
  return pinned;
}

try {
  const main = source(app + '/main.js');
  const [, list] = main.match(/^const SUITES = \[\n([\s\S]*?)^\];$/m) || [];
  assert.ok(list && /^(?:\s*'\d\d-[a-z-]+',\s*)+$/.test(list), 'unknown registration syntax');
  const ids = Array.from(list.matchAll(/'([^']+)'/g), match => match[1]);
  const dir = app + '/suites';
  const files = ids.map(id => id + '.js').sort();
  const upstream = git('ls-tree', '--name-only', pin + ':' + dir).trimEnd().split('\n');
  assert.deepEqual(files, upstream, 'registrations differ from pinned files');
  assert.deepEqual(files, fs.readdirSync(imported + dir).sort(), 'imported files differ');

  const rows = ids.map(id => {
    const body = source(dir + '/' + id + '.js');
    const names = Array.from(body.matchAll(/^  name: '([^'\t\n]+)',$/gm), match => match[1]);
    assert.equal(names.length, 1, 'unknown display name in ' + id);
    return id + '\t' + names[0] + '\n';
  }).join('');
  assert.equal(rows, fs.readFileSync('tests/electron/expected/suites.txt', 'utf8'),
    'registrations or display names differ from the reviewed inventory');
  process.stdout.write(rows);
} catch (error) {
  console.error('suite-inventory: ' + error.message);
  process.exitCode = 2;
}
JS
