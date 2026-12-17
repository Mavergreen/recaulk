#!/bin/sh
# Check stdout from a single tests/run.sh invocation and its captured shell status.
set -eu
if [ "$#" -ne 2 ]; then
    echo 'usage: sh check-suite.sh LOG STATUS' >&2
    exit 2
fi
here=$(cd "$(dirname "$0")" && pwd -P)
exec node - "$here" "$1" "$2" <<'JS'
'use strict';
const fs = require('node:fs');
const { execFileSync } = require('node:child_process');
const [here, logPath, status] = process.argv.slice(2);
const banner = '===================== API TEST SUITE =====================';
const rule = '==========================================================';
const reserved = /^\s*(?:-- |PASS\b|FAIL\b|\d+ FAILED:|\d+\/\d+ checks passed|={5,})/;

function requireThat(ok, message) {
  if (!ok) throw new Error(message);
}

function groups() {
  const inventory = execFileSync('sh', [here + '/suite-inventory.sh'], { encoding: 'utf8' });
  const result = new Map();
  for (const row of inventory.trimEnd().split('\n').concat('teardown\tteardown')) {
    const [id, name] = row.split('\t');
    result.set(id, { name, checks: new Map() });
  }
  const rows = fs.readFileSync(here + '/expected/checks.tsv', 'utf8').trimEnd().split('\n');
  requireThat(rows.shift() === 'suite_id\tcheck_label\tmultiplicity\tpredicate', 'manifest header');
  for (const row of rows) {
    const [id, label, count, predicate, ...extra] = row.split('\t');
    const group = result.get(id);
    requireThat(group && label && !group.checks.has(label) && !extra.length, 'manifest row: ' + row);
    requireThat(/^[1-9]\d*$/.test(count) && Number.isSafeInteger(Number(count)), 'multiplicity: ' + row);
    requireThat(predicate === 'always' || (predicate === 'suite-threw' && id !== 'teardown' &&
      label === 'the suite ran to the end' && count === '1'), 'unknown predicate: ' + row);
    group.checks.set(label, { required: predicate === 'always', count: Number(count) });
  }
  return result;
}

function validate(raw) {
  requireThat(/^(?:0|[1-9]\d{0,2})$/.test(status) && Number(status) <= 255, 'invalid exit status');
  requireThat(!raw.includes('\0') && raw.endsWith('\n'), 'binary or truncated log');
  const lines = raw.split('\n');
  let i = lines.indexOf(banner);
  requireThat(i >= 0, 'missing report banner');
  requireThat(!lines.slice(0, i).some(line => reserved.test(line)), 'report records before the banner');
  i++;
  function expect(line) {
    requireThat(lines[i] === line, 'expected "' + line + '" on line ' + (i + 1));
    i++;
  }

  const failures = [];
  let total = 0;
  for (const { name, checks } of groups().values()) {
    expect('');
    const header = /^-- (.+)  \((0|[1-9]\d*)\/([1-9]\d*)\)$/.exec(lines[i++] || '');
    requireThat(header && header[1] === name, 'missing or malformed group: ' + name);
    let passes = 0;
    const n = Number(header[3]);
    for (let j = 0; j < n; j++) {
      const row = /^   (PASS|FAIL)  (.+)$/.exec(lines[i++] || '');
      requireThat(row, 'missing result in ' + name);
      const split = row[2].indexOf('  [');
      const label = split < 0 ? row[2] : row[2].slice(0, split);
      let detail = '';
      if (split >= 0) {
        let field = row[2].slice(split + 3);
        // Only the last bracket before the next record closes the detail.
        while (i < lines.length && !reserved.test(lines[i])) {
          if (lines[i] === '' && reserved.test(lines[i + 1] || '')) break;
          field += '\n' + lines[i++];
        }
        requireThat(field.endsWith(']'), 'unterminated detail: ' + label);
        detail = field.slice(0, -1);
        requireThat(detail.length > 0, 'empty detail field: ' + label);
      }
      const entry = checks.get(label);
      requireThat(entry && entry.count > 0, 'unknown or repeated check: ' + name + ' / ' + label);
      entry.count--;
      if (!entry.required) {
        requireThat(row[1] === 'FAIL' && j === n - 1 && detail.startsWith('threw: '),
          'invalid suite exception record in ' + name);
      }
      if (row[1] === 'PASS') passes++;
      else failures.push('   ' + name + ' / ' + label + ': ' + detail);
    }
    for (const [label, entry] of checks) {
      requireThat(!entry.required || entry.count === 0, 'missing check: ' + name + ' / ' + label);
    }
    requireThat(passes === Number(header[2]), 'pass count differs: ' + name);
    total += n;
  }

  expect('');
  expect(rule);
  if (failures.length) {
    expect(failures.length + ' FAILED:');
    for (const failure of failures) {
      for (const line of failure.split('\n')) expect(line);
    }
  }
  expect((total - failures.length) + '/' + total + ' checks passed');
  expect(rule);
  requireThat(lines.slice(i).every(line => line === ''), 'extra output after report');
  // The runner execs the GUI host. A zero shell status cannot erase a recorded failure.
  requireThat(status === '0' || (failures.length && status === '1'), 'unexpected exit status: ' + status);
  console.log((total - failures.length) + '/' + total + ' checks passed');
  return failures.length ? 1 : 0;
}

try {
  const log = new TextDecoder('utf-8', { fatal: true }).decode(fs.readFileSync(logPath));
  process.exitCode = validate(log);
} catch (error) {
  console.error('check-suite: ' + error.message);
  process.exitCode = 2;
}
JS
