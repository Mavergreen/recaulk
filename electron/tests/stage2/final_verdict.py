# platform: Python 2.7 in the guest, Python 3 on the runner
# spec: allowed-blocks.json -- a block is allowed only by both copies of the list.
import io
import json
import os

with io.open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'allowed-blocks.json'), encoding='utf-8') as source:
    ALLOWED = json.load(source)


def judge(required, rows, listed):
    """Combine verdicts without losing duplicate reports or a failure beside a gap."""
    expected = set(required)
    incomplete = not expected or len(expected) != len(required) or listed != ALLOWED
    seen, blocks, unused = set(), [], []
    for name, verdict in rows:
        if verdict == 'FAIL' or verdict.startswith('FAIL '):
            return 'FAIL', []
        if name not in expected or name in seen:
            incomplete = True
        seen.add(name)
        if verdict == 'PASS':
            if name in ALLOWED:
                unused.append('%s: %s' % (name, ALLOWED[name]))
        elif name in ALLOWED and verdict == 'BLOCKED ' + ALLOWED[name]:
            blocks.append('%s: %s' % (name, ALLOWED[name]))
        else:
            incomplete = True
    if incomplete or seen != expected:
        return 'INCOMPLETE', []
    if blocks:
        return 'PASS WITH BLOCKS (%s)' % ', '.join(sorted(blocks)), sorted(unused)
    return 'PASS', sorted(unused)
