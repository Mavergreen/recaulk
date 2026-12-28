# platform: Python 2.7 in the guest, Python 3 on the runner
# spec: electron/tests/unit/run-unit.sh -- one log per program. The engine prints every
# case in table order, including SKIP for the other engine, twice for WebKit1.
from __future__ import print_function

PROGRAMS = ('host', 'main_process', 'download_race', 'window_race', 'engine', 'engine-wk', 'wk_bridge')


TIMED = ('main_process', 'download_race', 'window_race', 'engine')
PREFIXES = ('UNIT ', 'CASE ') + tuple(name + ', answering ' for name in TIMED)


def report_lines(lines):
    return [line.strip() for line in lines if line.strip().startswith(PREFIXES)]


def expected(table, engine):
    cases = []
    for line in table:
        fields = line.split()
        if not fields or fields[0].startswith('#') or fields[0] == 'notrun':
            continue
        if len(fields) < 2 or fields[1] not in ('host', 'both', 'webkit1', 'wk'):
            return []
        result = 'PASS' if fields[1] in ('host', 'both', engine) else 'SKIP'
        cases.append(['CASE', engine, fields[0], result])
    return cases


def judge(units, table):
    """UNITS maps program names to run-unit.sh lines. Never infer a pass from exit status alone."""
    missing = []
    for name in PROGRAMS:
        reports = report_lines(units.get(name, []))
        if any(line.startswith('UNIT ') and ' FAIL' in line or
               line.startswith('CASE ') and line.split()[3:4] == ['FAIL'] for line in reports):
            return 'FAIL ' + name
        if not reports or reports.pop() != 'UNIT %s PASS' % name:
            missing.append(name)
            continue
        cases = [line.split()[:4] for line in reports]
        if name == 'wk_bridge':
            seen = set()
            for case in cases:
                if len(case) != 4 or case[1] != 'wk' or case[3] != 'PASS' or case[2] in seen:
                    missing.append(name)
                    break
                seen.add(case[2])
            if not seen:
                missing.append(name)
        elif name in ('engine', 'engine-wk'):
            wanted = expected(table, 'wk' if name == 'engine-wk' else 'webkit1')
            if name == 'engine' and wanted:
                wanted = (['engine, answering at-once:'.split()] + wanted +
                          ['engine, answering a-turn-late:'.split()] + wanted)
            if not wanted or cases != wanted:
                missing.append(name)
        elif name in TIMED:
            if reports != [name + ', answering at-once:', name + ', answering a-turn-late:']:
                missing.append(name)
        elif reports:
            missing.append(name)
    return 'INCOMPLETE ' + ', '.join(missing) if missing else 'PASS'
