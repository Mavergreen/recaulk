#!/usr/bin/env python3
# platform: Python 2.7 in the guest, Python 3 on the runner
# spec: allowed-blocks.json and required-slugs.json. Only observations travel in the log.
"""usage: verify_final.py LOG"""
from __future__ import print_function
import io
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import final_cells
import final_units
import final_verdict

MARK = 'STAGE2-FINAL '
CHECKS = ('loader', 'bad-receipts', 'cross-app-forward', 'cross-app-reverse', 'relaunch', 'compatibility-bump',
          'cap:node-keychain', 'page-process-dies', 'back-to-kept-page', 'closed-views')
try:
    STRING = basestring
except NameError:
    STRING = str


def report(name, value):
    raw = json.dumps(value, sort_keys=True, allow_nan=False)
    chunks = [raw[i:i+800] for i in range(0, len(raw), 800)]
    return ['%s%s %d/%d %s|' % (MARK, name, n + 1, len(chunks), chunk) for n, chunk in enumerate(chunks)]


def read(lines):
    pieces, counts, found = {}, {}, {}
    valid = True
    for line in lines:
        if MARK not in line:
            continue
        try:
            name, number, part = line.split(MARK, 1)[1].rstrip('\r\n').split(' ', 2)
            n, count = map(int, number.split('/'))
            group = pieces.setdefault(name, {})
            if (name not in CHECKS + ('units', 'fixtures', 'blocks') or not part.endswith('|')
                    or not 1 <= n <= count or n in group or count != counts.setdefault(name, count)):
                valid = False
                continue
            group[n] = part[:-1]
        except ValueError:
            valid = False
    for name, group in pieces.items():
        if not group or len(group) != counts[name]:
            valid = False
            continue
        try:
            found[name] = json.loads(''.join(group[n] for n in sorted(group)))
        except ValueError:
            valid = False
    return found, valid


def judge(lines, table, cells, references, known):
    data, valid = read(lines)
    rows = []
    units = data.get('units')
    complete = isinstance(units, dict) and all(isinstance(v, list) and all(isinstance(s, STRING) for s in v)
                                               for v in units.values())
    rows.append(('units', final_units.judge(units if complete else {}, table)))
    for name in CHECKS:
        status = data.get(name)
        rows.append((name, status if isinstance(status, STRING) and '\n' not in status and '\r' not in status else 'INCOMPLETE'))
    fixtures = data.get('fixtures')
    for version in sorted(references):
        genuine = references[version]
        if not isinstance(genuine, dict) or genuine.get('electron') != version:
            genuine = {}
        for cell in cells:
            answers = fixtures.get(cell['class']) if isinstance(fixtures, dict) else None
            name = '%s/%s/%s' % (version, cell['class'], cell['kind'])
            rows.append((name, final_cells.judge(cell, genuine, answers, known)))
    listed = data.get('blocks') if valid and cells and references else None
    verdict, unused = final_verdict.judge([name for name, _ in rows], rows, listed)
    return (['%s: %s' % row for row in rows] + ['unused block: ' + item for item in unused]
            + ['stage2-final: ' + verdict])


def load(name):
    with io.open(os.path.join(HERE, name), encoding='utf-8') as handle:
        return json.load(handle)


def main(path):
    with io.open(os.path.join(HERE, 'genuine.pins'), encoding='utf-8') as pins:
        versions = [line.split()[0] for line in pins if line.strip() and not line.startswith('#')]
    references = {}
    for version in versions:
        try:
            references[version] = load('expected/%s.json' % version)
        except (EnvironmentError, ValueError):
            references[version] = {}
    with io.open(os.path.join(HERE, '../unit/engine-cases.txt'), encoding='utf-8') as inventory:
        table = list(inventory)
    with io.open(path, encoding='utf-8', errors='replace') as log:
        results = judge(log, table, load('required-slugs.json')['cells'], references, load('expected-differences.json'))
    for line in results:
        print(line.encode('ascii', 'backslashreplace').decode('ascii'))
    return 0 if results[-1].startswith('stage2-final: PASS') else 1


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1]))
