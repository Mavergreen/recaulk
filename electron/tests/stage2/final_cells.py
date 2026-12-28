# platform: Python 2.7 in the guest, Python 3 on the runner
# spec: run_fixtures.py judge and expectation -- take expectations only from the
# recorded reference and the reviewed differences. A guest supplies observations.
import copy
import json
import re


def same(left, right):
    return json.dumps(left, sort_keys=True, allow_nan=False) == json.dumps(right, sort_keys=True, allow_nan=False)


def matches(claim, value):
    if 'one_of' in claim:
        return any(same(value, option) for option in claim['one_of'])
    return same(value, claim['want'])


def for_launch(slug, reference, actual):
    """Use only the driver's fresh inputs, never the app's suggested expectations."""
    if slug not in ('browser-window-default-store', 'window-open-bridge', 'window-open-page'):
        return reference
    adjusted = copy.deepcopy(reference)
    if slug == 'browser-window-default-store':
        token = actual['inputs']['token']
        control = adjusted['controls']['it is written']
        claim = adjusted['claims']['after a relaunch']
        old = control['want']['cookie']
        if not all(re.match(r'^[0-9a-f]{32}\Z', value) for value in (old, token)):
            raise ValueError('invalid store token')
        for item in (control, claim):
            for field in ('want', 'got'):
                if item[field] != dict.fromkeys(('cookie', 'localStorage', 'indexedDB'), old):
                    raise ValueError('inconsistent recorded storage')
                item[field] = dict.fromkeys(item[field], token)
    else:
        opener = adjusted['claims']['its opener']
        if (opener['got'] != opener['want']
                or not re.match(r'^http://127[.]0[.]0[.]1:[0-9]+/page[.]html\Z', opener['want'])):
            raise ValueError('invalid opener')
        if 'its opener' not in actual['claims']:
            return adjusted  # No port to substitute. Still check the independent claims.
        port = actual['inputs']['port']
        if type(port) is not int or port < 1 or port > 65535:
            raise ValueError('invalid opener port')
        opener['got'] = opener['want'] = 'http://127.0.0.1:%d/page.html' % port
    return adjusted


def popup(actual):
    # The app reports no child even when window.open throws. Require the host's
    # successful control and its explicit refusal of the second request, in order.
    expected = [{'kind': 'configuration-created', 'creation': 'window-open', 'class': 'A1-sandboxed'},
                {'kind': 'configuration-refused', 'creation': 'window-open', 'reason': 'no-class',
                 'preferences': ['webviewTag'], 'attribute': None}]
    events = actual.get('popup_events')
    if (isinstance(events, list) and len(events) == 2 and events[0] == expected[0]
            and isinstance(events[1], dict) and events[1].get('kind') == 'configuration-created'
            and events[1].get('creation') == 'window-open'):
        return 'FAIL'
    return 'PASS' if events == expected else 'INCOMPLETE'


def partition_popup(actual, expected_class):
    # The host records creation only after checking the requested partition.
    # A refused second child leaves only the same-partition control.
    control = {'kind': 'configuration-created', 'creation': 'window-open', 'class': expected_class}
    events = actual.get('popup_events')
    if not isinstance(events, list) or not events or events[0] != control:
        return 'INCOMPLETE'
    claim = actual['claims'].get('a child of another partition')
    if not isinstance(claim, dict):
        return 'INCOMPLETE'
    created = [e for e in events if isinstance(e, dict) and e.get('kind') == 'configuration-created'
               and e.get('creation') == 'window-open']
    if claim.get('got') == 'refused':
        if len(created) > 1:
            return 'FAIL'
        return 'PASS' if events == [control] else 'INCOMPLETE'
    if len(created) > 1 and created != [control, control]:
        return 'FAIL'
    return 'PASS' if events == [control, control] else 'INCOMPLETE'


def fixture(reference, actual, difference, negative, slug, expected_class):
    controls = reference['controls']
    if negative and not controls:
        return 'INCOMPLETE'
    if set(controls) != set(actual['controls']):
        return 'INCOMPLETE'
    for key, control in controls.items():
        if not same(control['got'], control['want']) or not same(actual['controls'][key]['got'], control['want']):
            return 'INCOMPLETE'
    claims = reference['claims']
    observed = actual.get('claims')
    if not claims:
        return 'INCOMPLETE'
    differs = {k: c['got'] for k, c in claims.items() if not matches(c, c['got'])}
    if not same(differs, difference):
        return 'INCOMPLETE'
    # Once the reference and controls are valid, a wrong observation
    # remains a failure even if a different answer is missing.
    host = popup(actual) if slug == 'browser-window-popup-asks-webviewtag' else 'PASS'
    if slug == 'window-open-other-partition' and isinstance(observed, dict):
        host = partition_popup(actual, expected_class)
    if host == 'FAIL':
        return 'FAIL'
    if not isinstance(observed, dict):
        return 'INCOMPLETE'
    complete = host == 'PASS' and set(claims) == set(observed)
    for key, claim in claims.items():
        item = observed.get(key)
        if not isinstance(item, dict) or 'got' not in item:
            complete = False
        elif not matches(claim, item['got']):
            return 'FAIL'
    return 'PASS' if complete else 'INCOMPLETE'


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
                reference = for_launch(slug, source[slug], answers[slug])
                result = fixture(reference, answers[slug], differences.get(about, {}), sign == 'negative', slug, cell['class'])
            except (KeyError, TypeError, ValueError, AttributeError):
                result = 'INCOMPLETE'
            if result == 'FAIL':
                return 'FAIL ' + slug
            if result != 'PASS':
                missing.append(slug)
    return 'INCOMPLETE ' + ', '.join(missing) if missing else 'PASS'
