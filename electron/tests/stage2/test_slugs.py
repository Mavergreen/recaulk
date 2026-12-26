#!/usr/bin/env python3
# platform: host-agnostic
# spec: required-slugs.json -- the slugs that content's classes must name are the ones the fixture apps have, and the
#       committed records of genuine Electron have them all and are these fixtures' answers
import copy
import json
import os
import re
import shutil
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, '../../content'))
import contentlib  # noqa: E402
import run_fixtures as r  # noqa: E402
import take_records  # noqa: E402

SOURCE = 'recaulk:electron/tests/stage2/fixtures/%s/main.js#%s'
APPS = ('a1', 'a2', 'a3')


def references(required):
    """{class: {'negative': [...], 'positive': [...]}}, as classes.json has them."""
    found = {}
    for cls, app, slug, negative, _about in r.slugs(required):
        both = found.setdefault(cls, {'negative': [], 'positive': []})
        both['negative' if negative else 'positive'].append(SOURCE % (app, slug))
    return {cls: {side: sorted(refs) for side, refs in both.items()} for cls, both in found.items()}


def problems(required, classes):
    want = references(required) if required['in_content'] else {}
    found = []
    for x in classes['classes']:
        for side in ('negative', 'positive'):
            has, wanted = set(x['fixtures'][side]), set(want.get(x['id'], {}).get(side, []))
            found += ['%s lacks the %s %s' % (x['id'], side, t) for t in sorted(wanted - has)]
            found += ['%s has the %s %s, which is not required' % (x['id'], side, t) for t in sorted(has - wanted)]
    return found + ['no class %s' % cls for cls in sorted(set(want) - {x['id'] for x in classes['classes']})]


def filled(required, classes):
    classes = copy.deepcopy(classes)
    for x in classes['classes']:
        x['fixtures'] = references(required).get(x['id'], x['fixtures'])
    return classes


class Slugs(unittest.TestCase):
    def setUp(self):
        self.required, self.expected = r.load('required-slugs.json'), r.load('expected-differences.json')
        self.classes = contentlib.load('classes.json')
        self.on = dict(copy.deepcopy(self.required), in_content=True)

    def test_content_has_what_is_required(self):
        self.assertEqual(problems(self.required, self.classes), [])

    def test_a_filled_content_is_valid_and_enforces(self):
        full = filled(self.on, self.classes)
        self.assertEqual(problems(self.on, full), [])
        contentlib.validate_classes(full, contentlib.load('constraints.json'), contentlib.load('preferences.json'))
        kinds = {x['id']: [k for k in x['creations'] if contentlib.enforces(x, k)] for x in full['classes']}
        self.assertEqual(kinds, {'A1-sandboxed': ['browser-window', 'window-open'],
                                 'A2-no-preload': ['browser-window', 'window-open'], 'A3-webview-embedder': ['browser-window']})

    def test_one_missing_or_one_more_is_noticed(self):
        full = filled(self.on, self.classes)
        for n, x in enumerate(full['classes']):
            for side in ('negative', 'positive'):
                for i, slug in enumerate(x['fixtures'][side]):
                    less = copy.deepcopy(full)
                    del less['classes'][n]['fixtures'][side][i]
                    self.assertEqual(problems(self.on, less), ['%s lacks the %s %s' % (x['id'], side, slug)])
        more = copy.deepcopy(full)
        more['classes'][0]['fixtures']['positive'].append(SOURCE % ('a1', 'browser-window-new'))
        self.assertEqual(len(problems(self.on, more)), 1)
        early = copy.deepcopy(self.classes)
        for x in early['classes']:
            x['fixtures'] = {'negative': [], 'positive': []}
        early['classes'][0]['fixtures']['positive'].append(SOURCE % ('a1', 'browser-window-bridge'))
        self.assertEqual(len(problems(dict(self.on, in_content=False), early)), 1)
        self.assertTrue(problems(self.on, dict(full, classes=full['classes'][1:])))

    def test_each_app_has_its_slugs_and_no_more(self):
        for app in APPS:
            with open(os.path.join(r.FIXTURES, app, 'main.js'), encoding='utf-8') as f:
                has = re.findall(r"^  '([a-z-]+)': checks\.", f.read(), re.M)
            self.assertEqual(sorted(has), sorted(s for _c, a, s, _n, _t in r.slugs(self.required) if a == app), app)

    def test_names(self):
        whole = [(c, s) for c, _a, s, _n, _t in r.slugs(self.required)]
        self.assertEqual(len(whole), len(set(whole)))
        abouts = {t for _c, _a, _s, _n, t in r.slugs(self.required)}
        named = set(self.required['launches']) | set(self.required['never_unprotected']) | set(self.required['only_told'])
        self.assertLessEqual(named, abouts)

    def test_the_differences_are_the_slugs_and_the_pins(self):
        pins = set(take_records.pins())
        with open(os.path.join(r.FIXTURES, 'common/checks.js'), encoding='utf-8') as f:
            checks = f.read()
        negatives = {t for _c, _a, _s, n, t in r.slugs(self.required) if n}
        seen = set()
        for one in self.expected['differences']:
            self.assertIn(one['about'], negatives)
            self.assertLessEqual(set(one['versions']), pins)
            self.assertTrue(one['reason'] and one['claims'] and one['versions'])
            for claim, got in one['claims'].items():
                self.assertIsNotNone(got)
                self.assertIn("'%s'" % claim, checks)
            for v in one['versions']:
                self.assertNotIn((one['about'], v), seen)
                seen.add((one['about'], v))

    def test_the_pages_know_the_runtimes_handlers(self):
        # spec: fixtures/common/pages/page.js handlerNames -- WebKit doesn't list handlers, so a renamed one would be missed
        with open(os.path.join(r.FIXTURES, 'common/pages/page.js'), encoding='utf-8') as f:
            known = set(re.findall(r"'(\w+)'", re.search(r'handlerNames: \[(.*?)\]', f.read()).group(1)))
        name = re.compile(r'messageHandlers\.(\w+)|messageHandlers\[[\'"](\w+)[\'"]\]|addScriptMessageHandler\w*:[^;]*?name:@"(\w+)"')
        find = lambda text: {n for found in name.findall(text) for n in found if n}  # noqa: E731
        self.assertEqual(find('window.webkit.messageHandlers.a.postMessage(1); k.messageHandlers["b"];'
                              '[u addScriptMessageHandler:self contentWorld:w name:@"c"];'), {'a', 'b', 'c'})
        used = set()
        for top, _dirs, names in os.walk(os.path.join(HERE, '../../runtime')):
            for n in names:
                if n.endswith(('.js', '.m', '.h')):
                    with open(os.path.join(top, n), encoding='utf-8') as f:
                        used |= find(f.read())
        self.assertLessEqual(used, known)
        if not used:
            self.skipTest('no runtime here that has a handler')

    def test_each_question_is_the_apps(self):
        questions = r.load('questions.json')
        with open(os.path.join(r.FIXTURES, 'questions/main.js'), encoding='utf-8') as f:
            has = re.findall(r"^  (?:async )?'?([a-z-]+)'?(?:\(r(?:, \{ scratch \})?\) \{|: simply)", f.read(), re.M)
        self.assertEqual(sorted(has), sorted(q['name'] for q in questions['questions']))


def unrecorded(required, questions, expected, record):
    """What a committed record of a genuine Electron lacks, by today's lists."""
    off = record['fuse_off']
    found = ['it is a partial run'] if record['partial'] else []
    found += [] if record['whole'] else ['it was cut short']
    for cls, _app, slug, negative, about in [] if off else r.slugs(required):
        known = r.expectation(expected, record['electron'], about)
        one = record['fixtures'].get(cls, {}).get(slug, {})
        verdict = one.get('verdict')
        if verdict != ('differs, expected' if known else 'holds'):
            found.append('fixtures %s %s: %s' % (cls, slug, verdict))
        elif known and not r.same({n: one['claims'][n]['got'] for n in r.differing(one)}, known):
            found.append('fixtures %s %s: other answers than expected-differences.json has' % (cls, slug))
        if negative and not known and about not in required['never_unprotected']:
            twin = record['unprotected'].get(cls, {}).get(slug, {})
            blind = set(twin.get('unnoticed', [])) - set(required['only_told'].get(about, {}))
            if twin.get('verdict') != 'noticed' or blind:
                found.append('unprotected %s %s: %s %s' % (cls, slug, twin.get('verdict'), sorted(blind)))
    for q in questions['questions']:
        if (not off or record['electron'] in q.get('fuse_off', [])) and \
                record['questions'].get(q['name'], {}).get('verdict') != 'recorded':
            found.append('question %s' % q['name'])
    return found


class Recorded(unittest.TestCase):
    """The committed records: expected/<version>.json, expected/<version>-fuse-off.json, and where they are from."""
    def setUp(self):
        self.required, self.questions = r.load('required-slugs.json'), r.load('questions.json')
        self.expected = r.load('expected-differences.json')

    def test_committed_records_are_whole(self):
        pins, off = take_records.pins(), [v for q in self.questions['questions'] for v in q.get('fuse_off', [])]
        wanted = {'%s.json' % v for v in pins} | {'%s-fuse-off.json' % v for v in off}
        self.assertEqual(set(os.listdir(take_records.EXPECTED)), wanted | {'source.json'})
        for name in sorted(wanted):
            with open(os.path.join(take_records.EXPECTED, name), encoding='utf-8') as f:
                record = json.load(f)
            self.assertEqual(name, take_records.name_of(record))
            self.assertEqual(unrecorded(self.required, self.questions, self.expected, record), [], name)

    def test_they_are_what_these_fixtures_answered(self):
        with open(os.path.join(take_records.EXPECTED, 'source.json'), encoding='utf-8') as f:
            source = json.load(f)
        self.assertEqual(take_records.changed(source['fixtures'], take_records.digests(r.FIXTURES)), [],
                         'these fixtures changed after they were recorded: electron-genuine.yml has to run again')
        records = take_records.digests(take_records.EXPECTED)
        del records['source.json']
        self.assertEqual(records, source['records'])
        self.assertEqual(source['electron'], take_records.pins())
        self.assertRegex(source['commit'], r'^[0-9a-f]{40}$')
        self.assertGreater(source['run'], 0)

    def test_a_changed_fixture_is_noticed(self):
        with tempfile.TemporaryDirectory() as own:
            tree = os.path.join(own, 'fixtures')
            shutil.copytree(r.FIXTURES, tree)
            before = take_records.digests(tree)
            self.assertEqual(take_records.changed(before, take_records.digests(tree)), [])
            with open(os.path.join(tree, 'common/checks.js'), 'a', encoding='utf-8') as f:
                f.write('\n')
            with open(os.path.join(tree, 'common/new.js'), 'w', encoding='utf-8'):
                pass
            os.remove(os.path.join(tree, 'a1/preferences.js'))
            self.assertEqual(take_records.changed(before, take_records.digests(tree)),
                             ['a1/preferences.js', 'common/checks.js', 'common/new.js'])

    def test_the_runners_directory_is_left_out(self):
        self.assertEqual(take_records.without_place('["/Users/runner/x/1.2.3/Electron.app/Contents/a b", "/x", "OWN/app"]'),
                         '["ELECTRON/Electron.app/Contents/a b", "/x", "OWN/app"]')

    def test_a_gap_is_noticed(self):
        record = {'electron': '44.12.2', 'partial': False, 'whole': True, 'fuse_off': False, 'fixtures': {}, 'unprotected': {},
                  'questions': {q['name']: {'verdict': 'recorded'} for q in self.questions['questions']}}
        for cls, _app, slug, negative, about in r.slugs(self.required):
            record['fixtures'].setdefault(cls, {})[slug] = {'verdict': 'holds'}
            known = r.expectation(self.expected, '44.12.2', about)
            if known:
                record['fixtures'][cls][slug] = {'verdict': 'differs, expected',
                                                 'claims': {n: {'got': got, 'want': 'other'} for n, got in known.items()}}
            elif negative and about not in self.required['never_unprotected']:
                record['unprotected'].setdefault(cls, {})[slug] = {'verdict': 'noticed'}
        self.assertEqual(unrecorded(self.required, self.questions, self.expected, record), [])
        for group, key, verdict in (('fixtures', 'browser-window-sync', 'INCOMPLETE'),
                                    ('fixtures', 'browser-window-sync', 'differs'), ('fixtures', 'browser-window-permission', 'holds'),
                                    ('unprotected', 'browser-window-subframe', 'unnoticed')):
            bad = copy.deepcopy(record)
            bad[group]['A1-sandboxed'][key]['verdict'] = verdict
            self.assertEqual(len(unrecorded(self.required, self.questions, self.expected, bad)), 1)
            del bad[group]['A1-sandboxed'][key]
            self.assertEqual(len(unrecorded(self.required, self.questions, self.expected, bad)), 1)
        other = copy.deepcopy(record)
        other['fixtures']['A1-sandboxed']['browser-window-permission']['claims']['geolocation with no handler']['got'] = 'error 2'
        self.assertEqual(len(unrecorded(self.required, self.questions, self.expected, other)), 1)
        blind = copy.deepcopy(record)
        blind['unprotected']['A1-sandboxed']['browser-window-cross-origin']['unnoticed'] = ["a frame's document"]
        self.assertEqual(len(unrecorded(self.required, self.questions, self.expected, blind)), 1)
        self.assertTrue(unrecorded(self.required, self.questions, self.expected, dict(record, questions={})))
        self.assertTrue(unrecorded(self.required, self.questions, self.expected, dict(record, partial=True)))
        self.assertTrue(unrecorded(self.required, self.questions, self.expected, dict(record, whole=False)))


if __name__ == '__main__':
    unittest.main()
