#!/usr/bin/env python3
# platform: host-agnostic
# spec: required-slugs.json -- the slugs that content's classes must name are the ones the fixture apps have, and a genuine
#       Electron's record, once there is one, has them all
import copy
import json
import os
import re
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, '../../content'))
import contentlib  # noqa: E402
import run_fixtures as r  # noqa: E402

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
        self.required = r.load('required-slugs.json')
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
        self.assertLessEqual(set(self.required['launches']) | set(self.required['always_unprotected']), abouts)

    def test_each_question_is_the_apps(self):
        questions = r.load('questions.json')
        with open(os.path.join(r.FIXTURES, 'questions/main.js'), encoding='utf-8') as f:
            has = re.findall(r"^  (?:async )?'?([a-z-]+)'?(?:\(r(?:, \{ scratch \})?\) \{|: simply)", f.read(), re.M)
        self.assertEqual(sorted(has), sorted(q['name'] for q in questions['questions']))


def unrecorded(required, questions, record):
    """What a committed record of a genuine Electron lacks."""
    off = record['fuse_off']
    found = [] if not record['partial'] else ['it is a partial run']
    want = [] if off else [('fixtures', c, s) for c, _a, s, _n, _t in r.slugs(required)]
    if not off:
        want += [('unprotected', c, s) for c, _a, s, n, t in r.slugs(required) if n and t not in required['always_unprotected']]
    for group, cls, slug in want:
        verdict = record[group].get(cls, {}).get(slug, {}).get('verdict')
        if verdict not in (('holds', 'differs') if group == 'fixtures' else ('noticed',)):
            found.append('%s %s %s: %s' % (group, cls, slug, verdict))
    for q in questions['questions']:
        if (not off or record['electron'] in q.get('fuse_off', [])) and \
                record['questions'].get(q['name'], {}).get('verdict') != 'recorded':
            found.append('question %s' % q['name'])
    return found


class Recorded(unittest.TestCase):
    """The committed records, if any: expected/<version>.json and expected/<version>-fuse-off.json."""
    def setUp(self):
        self.required, self.questions = r.load('required-slugs.json'), r.load('questions.json')

    def test_committed_records_are_whole(self):
        where = os.path.join(HERE, 'expected')
        names = sorted(os.listdir(where)) if os.path.isdir(where) else []
        if not names:
            self.skipTest('no genuine Electron has been recorded yet')
        for name in names:
            with open(os.path.join(where, name), encoding='utf-8') as f:
                record = json.load(f)
            self.assertEqual(name, '%s%s.json' % (record['electron'], '-fuse-off' if record['fuse_off'] else ''))
            self.assertEqual(unrecorded(self.required, self.questions, record), [], name)

    def test_a_gap_is_noticed(self):
        record = {'electron': '44.12.2', 'partial': False, 'fuse_off': False, 'fixtures': {}, 'unprotected': {},
                  'questions': {q['name']: {'verdict': 'recorded'} for q in self.questions['questions']}}
        for cls, _app, slug, negative, about in r.slugs(self.required):
            record['fixtures'].setdefault(cls, {})[slug] = {'verdict': 'differs'}
            if negative and about not in self.required['always_unprotected']:
                record['unprotected'].setdefault(cls, {})[slug] = {'verdict': 'noticed'}
        self.assertEqual(unrecorded(self.required, self.questions, record), [])
        for group, key, verdict in (('fixtures', 'browser-window-sync', 'INCOMPLETE'),
                                    ('unprotected', 'browser-window-subframe', 'unnoticed')):
            bad = copy.deepcopy(record)
            bad[group]['A1-sandboxed'][key]['verdict'] = verdict
            self.assertEqual(len(unrecorded(self.required, self.questions, bad)), 1)
            del bad[group]['A1-sandboxed'][key]
            self.assertEqual(len(unrecorded(self.required, self.questions, bad)), 1)
        self.assertTrue(unrecorded(self.required, self.questions, dict(record, questions={})))
        self.assertTrue(unrecorded(self.required, self.questions, dict(record, partial=True)))


if __name__ == '__main__':
    unittest.main()
