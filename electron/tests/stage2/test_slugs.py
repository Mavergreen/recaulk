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
import table_answers  # noqa: E402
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

    def test_each_question_is_its_apps(self):
        questions = r.load('questions.json')
        for app in {q.get('app', questions['app']) for q in questions['questions']}:
            with open(os.path.join(r.FIXTURES, app, 'main.js'), encoding='utf-8') as f:
                has = re.findall(r"^  (?:async )?'?([a-z-]+)'?(?:\(r(?:, \{ scratch \})?\) \{|: simply)", f.read(), re.M)
            self.assertEqual(sorted(has), sorted(q['name'] for q in questions['questions']
                                                 if q.get('app', questions['app']) == app), app)


    def test_what_ends_apps_badly_is_asked_last(self):
        # spec: questions.json "about"
        names = [q['name'] for q in r.load('questions.json')['questions']]
        self.assertEqual(set(names[-3:]), {'signals', 'endings', 'boxes'})


def waiting(questions, record=None):
    """(the questions that await a run, the apps that have no others). "awaits_a_run" is true, or names the records whose answer to
    the question isn't believed. With such a name, the questions that await one for that record."""
    app = lambda q: q.get('app', questions['app'])  # noqa: E731
    names = {q['name'] for q in questions['questions'] for a in [q.get('awaits_a_run')] if a is True or a and record in (None, *a)}
    return names, {app(q) for q in questions['questions']} - {app(q) for q in questions['questions'] if q.get('awaits_a_run') is not True}


def open_text(name):
    with open(os.path.join(take_records.EXPECTED, name), encoding='utf-8') as f:
        return f.read()


def outdated(recorded, now, since, texts, code):
    """The fixtures that are not what was recorded, but for those of fixtures-since.json: changed exactly as it says, in code that
    would have left `never_said` in a record, which none has. `code` is each declared file's own text, which must have it."""
    fine = {path for path, one in since.items() if (recorded.get(path), now.get(path)) == (one['recorded'], one['now'])
            and one['recorded'] != one['now'] and one['never_said'] and one['never_said'] in code.get(path, '') and not any(one['never_said'] in text for text in texts)}
    return sorted(set(take_records.changed(recorded, now)) ^ fine | set(since) - fine)


def rejudged(verdict, judge):
    """Nothing if today's judge gives a record the verdict it has, else what to say."""
    try:
        now = judge()
    except (r.Incomplete, KeyError, TypeError) as e:
        now = 'INCOMPLETE: %r' % e
    return [] if now == verdict else ['recorded as %s, and today it is %s' % (verdict, now)]


def cut_short(question, record):
    """Nothing if the record of a question whose "cut_short" names this release is as it says: every answer, and no end."""
    one = record['questions'].get(question['name'], {})
    if one.get('verdict') != 'INCOMPLETE' or not one.get('why', '').startswith('still running after '):
        return ['it is said to be cut short, and is %s' % one.get('verdict')]
    return ['no answer for: ' + ', '.join(r.went_wrong(one))] if r.went_wrong(one) or not one.get('notes') else []


def unrecorded(required, questions, expected, record):
    """What a committed record of a genuine Electron lacks, by today's lists and today's judging."""
    off = record['fuse_off']
    found = ['it is a partial run'] if record['partial'] else []
    found += [] if record['whole'] else ['it was cut short']
    for cls, _app, slug, negative, about in [] if off else r.slugs(required):
        known = r.expectation(expected, record['electron'], about)
        one = record['fixtures'].get(cls, {}).get(slug, {})
        verdict = one.get('verdict')
        said = [] if verdict == ('differs, expected' if known else 'holds') else ['%s' % verdict]
        said += rejudged(verdict, lambda: r.settled(one, known, negative))
        if negative and not known and about not in required['never_unprotected']:
            twin, told = record['unprotected'].get(cls, {}).get(slug, {}), required['only_told'].get(about, {})
            said += [] if twin.get('verdict') == 'noticed' else ['unprotected: %s' % twin.get('verdict')]
            said += rejudged((twin.get('verdict'), twin.get('unnoticed')), lambda: r.twin_settled(one, twin, told))
        found += ['%s %s: %s' % (cls, slug, '; '.join(said))] if said else []
    awaited = waiting(questions, take_records.name_of(record)[:-5])[0]
    for q in questions['questions']:
        one = record['questions'].get(q['name'])
        if q['name'] in awaited:
            # One that was cut short stays as the run left it, and nothing believes it.
            found += ['question %s is recorded, and still awaits a run' % q['name']] if one and one['verdict'] != 'INCOMPLETE' else []
        elif not off and record['electron'] in q.get('cut_short', {}):
            found += ['question %s: %s' % (q['name'], x) for x in cut_short(q, record)]
        elif not off or record['electron'] in q.get('fuse_off', []):
            said = rejudged('recorded', lambda: one['verdict'] == 'recorded' and r.settled(one, None, question=True))
            if one and ('never_ended' in one) != (record['electron'] in q.get('never_ended', {})):
                said.append('it %s, and questions.json says otherwise' % ('never ended' if 'never_ended' in one else 'ended'))
            found += ['question %s: %s' % (q['name'], '; '.join(said))] if said else []
    return found


class Recorded(unittest.TestCase):
    """The committed records: expected/<version>.json, expected/<version>-fuse-off.json, and where they are from."""
    def setUp(self):
        self.required, self.questions = r.load('required-slugs.json'), r.load('questions.json')
        self.expected = r.load('expected-differences.json')

    def test_committed_records_are_whole(self):
        pins, off = take_records.pins(), [v for q in self.questions['questions'] for v in q.get('fuse_off', [])]
        wanted = {'%s.json' % v for v in pins} | {'%s-fuse-off.json' % v for v in off}
        self.assertEqual(set(os.listdir(take_records.EXPECTED)), wanted | {'source.json', 'README.md'})
        for name in sorted(wanted):
            with open(os.path.join(take_records.EXPECTED, name), encoding='utf-8') as f:
                record = json.load(f)
            self.assertEqual(name, take_records.name_of(record))
            self.assertEqual(unrecorded(self.required, self.questions, self.expected, record), [], name)

    def test_what_was_cut_short_has_every_answer(self):
        for q in self.questions['questions']:
            for version in q.get('cut_short', {}):
                others = [v for v in take_records.pins() if v not in q['cut_short']]
                self.assertTrue(others, 'no whole record says which answers %s has' % q['name'])
                for other in others:
                    # What it had to hold to be believed is in the last line, which a record that was cut short lacks.
                    self.assertFalse(self.record('%s.json' % other)['questions'][q['name']]['controls'], '%s has controls' % q['name'])
                    self.assertEqual(*[sorted(self.record('%s.json' % v)['questions'][q['name']]['notes']) for v in (version, other)])

    def test_only_a_declared_question_may_be_cut_short(self):
        record, declared = self.record(), copy.deepcopy(self.questions)
        one = record['questions']['loads']
        record['questions']['loads'] = short = {'verdict': 'INCOMPLETE', 'why': 'still running after 40 s', 'notes': one['notes']}
        found = lambda questions: len(unrecorded(self.required, questions, self.expected, record))  # noqa: E731
        self.assertEqual(found(declared), 1)
        next(q for q in declared['questions'] if q['name'] == 'loads')['cut_short'] = {'44.12.2': 'why'}
        self.assertEqual(found(declared), 0)
        for change in ({'verdict': 'recorded'}, {'why': 'exit status 1'}, {'notes': {}}, {'notes': {'a case': 'failed: nothing after 6000 ms'}}):
            record['questions']['loads'] = dict(short, **change)
            self.assertEqual(found(declared), 1, change)

    def test_a_question_that_never_ended_is_declared(self):
        record, declared = self.record(), copy.deepcopy(self.questions)
        one = next(q for q in declared['questions'] if q['name'] == 'loads')
        one.setdefault('never_ended', {})['44.12.2'] = 'why'
        self.assertEqual(len(unrecorded(self.required, declared, self.expected, record)), 1)
        record['questions']['loads']['never_ended'] = 'still running after 40 s'
        self.assertEqual(self.lacks(record), 1)
        self.assertEqual(unrecorded(self.required, declared, self.expected, record), [])

    def test_they_are_what_these_fixtures_answered(self):
        with open(os.path.join(take_records.EXPECTED, 'source.json'), encoding='utf-8') as f:
            source = json.load(f)
        # Files that only questions without an answer use are not what the records are the answers of.
        now = {path: one for path, one in take_records.digests(r.FIXTURES).items()
               if path.split(os.sep)[0] not in waiting(self.questions)[1]}
        # Dispatch branch only. Verify the previous record against the exact page
        # before adding the drop handler while the new page awaits measurement.
        if 'blank-popup' in waiting(self.questions)[0]:
            import hashlib
            page = 'common/pages/page.js'
            with open(os.path.join(r.FIXTURES, page), 'rb') as f:
                changed = f.read()
            addition = b"'recaulkDropped', "
            self.assertEqual(changed.count(addition), 1)
            self.assertEqual(hashlib.sha256(changed.replace(addition, b'')).hexdigest(), source['fixtures'][page])
            del source['fixtures'][page], now[page]
            # Dispatch branch only. Check the old record against its exact source
            # while measuring the two visible windows and dotted loopback origin.
            checks = 'common/checks.js'
            self.assertEqual(now[checks], '474f476e1bb8f861c8ddebb3bb97f0dd9207f9dd842a4c2f420a62e5faf691b7')
            with open(os.path.join(r.FIXTURES, checks), 'rb') as f:
                original = f.read()
            for current, previous in (
                    (b'const { serve }', b'const { serve, ownAddress }'),
                    (b'  win.showInactive();\n', b''),
                    (b'  second.showInactive();\n', b''),
                    (b'const insecure = await serve();', b'const insecure = await serve({ host: ownAddress() });'),
                    (b'http://localhost.:${insecure.port}', b'${insecure.origin}')):
                self.assertEqual(original.count(current), 1)
                original = original.replace(current, previous)
            self.assertEqual(hashlib.sha256(original).hexdigest(), source['fixtures'][checks])
            del source['fixtures'][checks], now[checks]
        since = r.load('fixtures-since.json')['files']
        code = {}
        for path in since:
            with open(os.path.join(r.FIXTURES, path), encoding='utf-8') as f:
                code[path] = f.read()
        self.assertEqual(outdated(source['fixtures'], now, since, self.texts(), code), [],
                         'these fixtures changed after they were recorded: electron-genuine.yml has to run again')
        records = take_records.digests(take_records.EXPECTED)
        del records['source.json'], records['README.md']
        self.assertEqual(records, source['records'])
        self.assertEqual(source['electron'], take_records.pins())
        self.assertRegex(source['commit'], r'^[0-9a-f]{40}$')
        self.assertGreater(source['run'], 0)

    def texts(self):
        return [open_text(name) for name in os.listdir(take_records.EXPECTED) if name[0].isdigit()]

    def test_only_a_declared_change_since_the_run_is_let_through(self):
        before, now = {'a': '1', 'b': '1'}, {'a': '2', 'b': '1'}
        fine = {'a': {'recorded': '1', 'now': '2', 'never_said': 'stray: ', 'why': 'x'}}
        code = {'a': "say('stray: ')"}
        self.assertEqual(outdated(before, now, fine, ['some text'], code), [])
        self.assertEqual(outdated(before, now, fine, ['some text'], {'a': 'zebra'}), ['a'])
        for changed, since, texts in ((now, {}, ['']), (now, fine, ['some stray: text']), (dict(now, a='3'), fine, ['']),
                                      (before, fine, ['']), (dict(now, b='2'), fine, ['']), ({'b': '1'}, fine, ['']),
                                      (now, {'a': dict(fine['a'], recorded='0')}, ['']), (now, {'a': dict(fine['a'], never_said='')}, [''])):
            self.assertEqual(len(outdated(before, changed, since, texts, code)), 1, (changed, since, texts))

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

    def test_a_path_of_the_runner_is_refused(self):
        with self.assertRaises(ValueError):
            take_records.without_place('["Error: no\\n    at f (/Users/runner/x/1.2.3/main.js:1:2)"]')

    def test_what_awaits_a_run(self):
        names = waiting(self.questions)[0]
        if names:
            self.skipTest('no answers yet, until electron-genuine.yml runs again: %s' % ', '.join(sorted(names)))

    def test_they_bear_out_the_defaults_table(self):
        table = contentlib.load('defaults-table.json')
        decided = {key[0] for version in take_records.pins() for key in table_answers.expected(table, version)}
        self.assertLessEqual(decided, {q['name'] for q in self.questions['questions']})
        for version in take_records.pins():
            record, awaited = self.record('%s.json' % version), waiting(self.questions, version)[0]
            self.assertEqual(table_answers.contradictions(table, record, decided - awaited), [], version)
            if 'defaults-seen' not in awaited:
                self.assertEqual(table_answers.seen(table, record)[0], [], version)

    def test_an_undefined_preference_is_not_a_missing_one(self):
        table, keys = contentlib.load('defaults-table.json'), [('defaults', name, 'foreign') for name in ('undefined ones', 'null ones')]
        for version in take_records.pins():
            answers = self.record('%s.json' % version)['questions']['defaults']['notes']
            row = {p['name']: p for p in table_answers.d.version_row(table, version)['preferences']}
            for null, want in (('unresolved', None), ('false', 'secret'), ('unset', 'refused: TypeError')):
                for name in ('contextIsolation', 'sandbox', 'webSecurity'):
                    row[name]['null'] = null
                self.assertEqual([table_answers.expected(table, version).get(k) for k in keys], [want] * 2)
                wrong = table_answers.contradictions(table, {'electron': version, 'questions': {'defaults': {'notes': answers}}}, ('defaults',))
                self.assertEqual(bool(wrong), null == 'unset', wrong)

    def test_the_expected_answers_depend_on(self):
        table = contentlib.load('defaults-table.json')
        for version in take_records.pins():
            before = table_answers.expected(table, version)
            for i, one in enumerate(table_answers.d.version_row(table, version)['preferences']):
                if type(one['default']) not in (bool, int):
                    continue
                other = copy.deepcopy(table)
                changed = table_answers.d.version_row(other, version)['preferences'][i]
                changed['default'] = not one['default'] if type(one['default']) is bool else one['default'] + 3
                self.assertEqual(table_answers.expected(other, version) != before, one['name'] in table_answers.DECIDES, one['name'])

    def test_what_a_green_record_says_nothing_of_is_written_down(self):
        with open(os.path.join(take_records.EXPECTED, 'README.md'), encoding='utf-8') as f:
            part = f.read().split('## What a green result says nothing of')[1].split('\n## ')[0]
        table = contentlib.load('defaults-table.json')
        self.assertEqual(set(re.findall(r'`(\w+)`', part.split('\n\n')[2])), table_answers.unasked(table))
        self.assertEqual(set(re.findall(r'`(\w+)`', part.split('\n\n')[4])), {one['name'] for one in table_answers.load_windows()['visible']})

    def record(self, name='44.12.2.json'):
        with open(os.path.join(take_records.EXPECTED, name), encoding='utf-8') as f:
            return json.load(f)

    def lacks(self, record, **other):
        lists = dict(required=self.required, questions=self.questions, expected=self.expected, **other)
        return len(unrecorded(record=record, **lists))

    def test_a_gap_is_noticed(self):
        good = self.record()
        self.assertEqual(self.lacks(good), 0)
        for group, key, verdict in (('fixtures', 'browser-window-sync', 'INCOMPLETE'),
                                    ('fixtures', 'browser-window-sync', 'differs'), ('fixtures', 'browser-window-permission', 'holds'),
                                    ('unprotected', 'browser-window-subframe', 'unnoticed')):
            bad = copy.deepcopy(good)
            bad[group]['A1-sandboxed'][key]['verdict'] = verdict
            self.assertEqual(self.lacks(bad), 1)
            del bad[group]['A1-sandboxed'][key]
            self.assertEqual(self.lacks(bad), 1)
        for change in (dict(partial=True), dict(whole=False)):
            self.assertEqual(self.lacks(dict(good, **change)), 1)
        self.assertGreater(self.lacks(dict(good, questions={})), 5)

    def test_an_answer_that_no_longer_fits_its_verdict_is_noticed(self):
        record, tried = self.record(), 0

        def noticed(one, answer, what):
            before, one['got'] = one['got'], answer
            self.assertEqual(self.lacks(record), 1, what)
            one['got'] = before
            return 1
        for cls, slugs in record['fixtures'].items():
            for slug, one in slugs.items():
                twin = record['unprotected'].get(cls, {}).get(slug)
                for part in ('claims', 'controls'):
                    for name in one[part]:
                        tried += noticed(one[part][name], 'another answer', (slug, name))
                for name in set(one['claims']) - set(twin['unnoticed']) if twin else ():
                    tried += noticed(twin['claims'][name], one['claims'][name]['got'], (slug, name, 'unprotected'))
        self.assertGreater(tried, 200)
        self.assertEqual(self.lacks(record), 0)

    def test_a_judge_that_changed_is_noticed(self):
        real = r.judge
        self.addCleanup(setattr, r, 'judge', real)
        r.judge = lambda said, negative=False, question=False: 'recorded' if question else 'differs'
        self.assertGreater(self.lacks(self.record()), 20)

    def test_a_cut_short_answer_is_kept_while_its_question_awaits_a_run(self):
        short, awaiting = self.record(), copy.deepcopy(self.questions)
        one = next(q for q in awaiting['questions'] if q['name'] == 'page-objects')
        record = short['questions']['page-objects']
        short['questions']['page-objects'] = {'verdict': 'INCOMPLETE', 'why': 'still running after 40 s', 'notes': record['notes']}
        found = lambda record: len(unrecorded(self.required, awaiting, self.expected, record))  # noqa: E731
        for awaits, wanted in ((None, [1, 0, 0]), (True, [0, 1, 1]), (['44.12.2'], [0, 1, 0]), (['28.3.3'], [1, 0, 1])):
            one['awaits_a_run'] = awaits
            self.assertEqual([found(x) for x in (short, self.record(), self.record('28.3.3.json'))], wanted, awaits)
            self.assertNotIn('more', waiting(awaiting)[1])
        self.assertEqual([('page-objects' in waiting(awaiting, x)[0]) for x in (None, '28.3.3', '44.12.2')], [True, True, False])

    def test_an_answer_to_an_awaiting_question_is_noticed(self):
        awaiting = copy.deepcopy(self.questions)
        awaiting['questions'][0]['awaits_a_run'] = True
        self.assertEqual(len(unrecorded(self.required, awaiting, self.expected, self.record())), 1)


if __name__ == '__main__':
    unittest.main()
