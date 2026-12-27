# platform: Python 2.7 in the guest, Python 3 on the runner
# spec: run_fixtures.py judge and expectation -- take expectations only from the
# recorded reference and the reviewed differences. A guest supplies observations.
import json


def same(left, right):
    return json.dumps(left, sort_keys=True, allow_nan=False) == json.dumps(right, sort_keys=True, allow_nan=False)


def matches(claim, value):
    if 'one_of' in claim:
        return any(same(value, option) for option in claim['one_of'])
    return same(value, claim['want'])


def fixture(reference, actual, difference, negative):
    controls = reference['controls']
    if negative and not controls:
        return 'INCOMPLETE'
    if set(controls) != set(actual['controls']):
        return 'INCOMPLETE'
    for key, control in controls.items():
        if not same(control['got'], control['want']) or not same(actual['controls'][key]['got'], control['want']):
            return 'INCOMPLETE'
    claims = reference['claims']
    if not claims or set(claims) != set(actual['claims']):
        return 'INCOMPLETE'
    differs = {k: c['got'] for k, c in claims.items() if not matches(c, c['got'])}
    if not same(differs, difference):
        return 'INCOMPLETE'
    for key, claim in claims.items():
        if not matches(claim, actual['claims'][key]['got']):
            return 'FAIL'
    return 'PASS'


def judge(cell, genuine, answers, known):
    """One class and creation kind for one Electron version. Missing evidence cannot outweigh a failure."""
    try:
        if genuine['whole'] is not True or genuine['partial'] is not False or genuine['fuse_off'] is not False:
            return 'INCOMPLETE reference'
        source = genuine['fixtures'][cell['class']]
        differences = {d['about']: d['claims'] for d in known['differences'] if genuine['electron'] in d['versions']}
        if not cell['positive'] or not cell['negative']:
            return 'INCOMPLETE no fixture'
    except (KeyError, TypeError):
        return 'INCOMPLETE reference'
    missing = []
    for sign in ('positive', 'negative'):
        for about in cell[sign]:
            slug = cell['kind'] + '-' + about
            try:
                result = fixture(source[slug], answers[slug], differences.get(about, {}), sign == 'negative')
            except (KeyError, TypeError, ValueError, AttributeError):
                result = 'INCOMPLETE'
            if result == 'FAIL':
                return 'FAIL ' + slug
            if result != 'PASS':
                missing.append(slug)
    return 'INCOMPLETE ' + ', '.join(missing) if missing else 'PASS'
