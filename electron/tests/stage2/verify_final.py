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
import final_stores
import final_loader
import final_apps
import final_verdict
sys.path.insert(0, os.path.join(HERE, '..', 'probes'))
sys.path.insert(0, os.path.join(HERE, '..'))
import verify as probes
import judge as lanes

MARK = 'STAGE2-FINAL '
CHECKS = {
    'loader': None,
    'cross-app': None,
    'cap:node-keychain': {'own': True, 'other': False},
    'closed-views': None,
    'named-stores': None,
}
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
            if (name not in tuple(CHECKS) + ('units', 'fixtures', 'blocks', 'completed', 'webkit') or not part.endswith('|')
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


def measurement(name, result, apps=None):
    if name == 'cap:node-keychain' and isinstance(result, dict) and set(result) == {'signatures'}:
        return 'BLOCKED signing' if final_apps.unsigned(result['signatures'], apps) else 'INCOMPLETE'
    if result == 'FAIL':
        return 'FAIL'
    if name in final_apps.ROWS:
        return final_apps.judge(name, result)
    if name in ('loader', 'bad-receipts'):
        return final_loader.judge(result, name == 'bad-receipts')
    if name == 'named-stores':
        return final_stores.judge(result)
    if name == 'closed-views':
        fields = ('made', 'start', 'most', 'end', 'during', 'loaded')
        if not isinstance(result, dict) or any(type(result.get(k)) is not int or result[k] < 0 for k in fields):
            return 'INCOMPLETE'
        if result['made'] != 100 or result['most'] <= result['start']:
            return 'INCOMPLETE'
        if result['loaded'] != 10 or result['during'] - result['end'] != 10:
            return 'INCOMPLETE'
        return 'FAIL' if result['end'] > result['start'] else 'PASS'
    if not isinstance(result, dict) or set(result) != set(CHECKS[name]):
        return 'INCOMPLETE'
    try:
        return 'PASS' if final_cells.same(result, CHECKS[name]) else 'FAIL'
    except ValueError:
        return 'INCOMPLETE'


def unique_stores(cells, fixtures):
    try:
        tokens = [group[cell['class']]['browser-window-default-store']['inputs']['token']
                  for group in fixtures.values() for cell in cells
                  if cell['kind'] == 'browser-window' and 'default-store' in cell['positive']]
        return len(tokens) == len(set(tokens))
    except (KeyError, TypeError, AttributeError):
        return False


def conditions(path):
    return [('fresh-user', lanes.fresh_verdict(path).split()[0]),
            ('network filter', lanes.filter_verdict(path, ['stage2-final']).split()[0])]


def judge(lines, table, cells, references, known, bridge, environment=()):
    data, valid = read(lines)
    rows = list(environment)
    units = data.get('units')
    complete = isinstance(units, dict) and all(isinstance(v, list) and all(isinstance(s, STRING) for s in v)
                                               for v in units.values())
    rows.append(('units', final_units.judge(units if complete else {}, table)))
    for case in ('page_process_dies', 'back_to_a_kept_page', 'pasted_files_are_noted', 'menu_pasted_files_are_noted'):
        observed = [line.split()[3:4] for line in units.get('wk_bridge', [])
                    if line.split()[:3] == ['CASE', 'wk', case]] if complete else []
        rows.append((case, 'PASS' if observed == [['PASS']] else 'INCOMPLETE'))
    observed = [line.split()[2] for line in units.get('wk_bridge', [])
                if len(line.split()) >= 4 and line.split()[:2] == ['CASE', 'wk']] if complete else []
    rows.append(('bridge inventory', 'PASS' if bridge and observed == bridge else 'INCOMPLETE'))
    try:
        pinned = probes.pinned_webkit(data.get('webkit'))
    except (KeyError, TypeError, AttributeError):
        pinned = False
    rows.append(('WebKit', 'PASS' if pinned else 'INCOMPLETE'))
    rows.append(('completed', 'PASS' if data.get('completed') is True else 'INCOMPLETE'))
    for name in final_apps.ROWS:
        rows.append((name, measurement(name, data.get('cross-app'))))
    for name in sorted(set(CHECKS) - {'cross-app'}):
        rows.append((name, measurement(name, data.get(name), data.get('cross-app'))))
    rows.append(('bad-receipts', measurement('bad-receipts', data.get('loader'))))
    fixtures = data.get('fixtures')
    rows.append(('distinct storage tokens', 'PASS' if (isinstance(fixtures, dict) and set(fixtures) == set(references)
                                                       and unique_stores(cells, fixtures)) else 'INCOMPLETE'))
    for version in sorted(references):
        group = fixtures.get(version) if isinstance(fixtures, dict) else None
        genuine = references[version]
        if not isinstance(genuine, dict) or genuine.get('electron') != version:
            genuine = {}
        for cell in cells:
            answers = group.get(cell['class']) if isinstance(group, dict) else None
            name = '%s/%s/%s' % (version, cell['class'], cell['kind'])
            rows.append((name, final_cells.judge(cell, genuine, answers, known)))
    listed = data.get('blocks') if valid and cells and references else None
    verdict, unused = final_verdict.judge([name for name, _ in rows], rows, listed)
    return (['%s: %s' % row for row in rows] + ['unused block: ' + item for item in unused]
            + ['stage2-final: ' + verdict])


def load(name):
    with io.open(os.path.join(HERE, name), encoding='utf-8') as handle:
        return json.load(handle)


def versions():
    with io.open(os.path.join(HERE, 'genuine.pins'), encoding='utf-8') as pins:
        return [line.split()[0] for line in pins if line.strip() and not line.startswith('#')]


def main(path):
    references = {}
    for version in versions():
        try:
            references[version] = load('expected/%s.json' % version)
        except (EnvironmentError, ValueError):
            references[version] = {}
    with io.open(os.path.join(HERE, '../unit/engine-cases.txt'), encoding='utf-8') as inventory:
        table = list(inventory)
    with io.open(path, encoding='utf-8', errors='replace') as log:
        results = judge(log, table, load('required-slugs.json')['cells'], references, load('expected-differences.json'), load('bridge-cases.json'), conditions(path))
    for line in results:
        print(line.encode('ascii', 'backslashreplace').decode('ascii'))
    return 0 if results[-1].startswith('stage2-final: PASS') else 1


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1]))
