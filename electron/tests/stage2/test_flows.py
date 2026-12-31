#!/usr/bin/env python3
# platform: host-agnostic -- node, openssl
# spec: stand-in/electron.js -- every fixture's own flow runs to its end, and notices its protection taken out, on a
#       stand-in that is neither Electron nor WebKit. It finds slips in the fixtures. What Electron does stays unknown here
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import run_fixtures as r  # noqa: E402
import table_answers  # noqa: E402

STAND_IN = os.path.join(HERE, 'stand-in/electron.sh')


class Flows(unittest.TestCase):
    def setUp(self):
        # Use short socket paths even when TMPDIR is deep. Children share the
        # directory, and cleanup also covers a timed-out fixture.
        sockets = tempfile.TemporaryDirectory(prefix='flows-', dir='/tmp')
        self.addCleanup(sockets.cleanup)
        for patch in (mock.patch.dict(os.environ, STAND_IN_DIR=sockets.name, STAND_IN_SOCKETS='[]'),
                      mock.patch.object(r, 'free_port', return_value=31000)):
            patch.start()
            self.addCleanup(patch.stop)

    def test_dotted_loopback_keeps_its_origin(self):
        env = dict(os.environ, STAND_IN_SOCKETS=json.dumps([['127.0.0.1:31001', 'control']]))
        subprocess.run(['node', '-e', """
            const assert = require('assert');
            const local = require('./stand-in/local.js');
            const url = new URL('http://localhost.:31001/open');
            assert.strictEqual(local.socketPath(url), 'control');
            assert.strictEqual(url.origin, 'http://localhost.:31001');
            assert.throws(() => local.socketPath('http://localhost.example:31001/open'), /unknown fixture/);
            assert.throws(() => local.socketPath('http://localhost.:31002/open'), /unknown fixture/);
        """], env=env, cwd=HERE, check=True)

    def test_child_reaches_both_parent_servers(self):
        answer = self.question('switches', '')['notes']['no switch']
        self.assertEqual(answer['errors'], [])
        self.assertEqual(answer['said'][1], 'refused: TypeError')

    def run_as(self, version='44.12.2', only='', faults='', genuine=False):
        os.environ.update(STAND_IN_VERSION=version, STAND_IN_FAULTS=faults)
        self.addCleanup(os.environ.pop, 'STAND_IN_VERSION', None)
        self.addCleanup(os.environ.pop, 'STAND_IN_FAULTS', None)
        expected = r.load('expected-differences.json') if genuine else None
        return r.run(r.Runner(STAND_IN, version, 30, 300), r.load('required-slugs.json'), r.load('questions.json'), only,
                     expected=expected, say=lambda line: None)

    def why(self, result, *fine):
        return json.dumps({n: x for g in ('fixtures', 'unprotected') for c in result[g] for n, x in result[g][c].items()
                           if x['verdict'] not in fine}, indent=1)

    def test_all(self):
        result = self.run_as()
        found = r.verdicts(result)
        self.assertEqual({v: found.count(v) for v in set(found)}, {'holds': 42, 'noticed': 30, 'recorded': 43},
                         self.why(result, 'holds', 'noticed'))
        self.assertEqual({n: r.went_wrong(x) for n, x in result['questions'].items() if r.went_wrong(x)}, {})
        # Here, where everything can be taken out, a claim that is only told of Electron has to be noticed too.
        for cls in result['unprotected'].values():
            for slug, record in cls.items():
                self.assertEqual(record['unnoticed'], [], slug)

    def test_as_genuine_electron_is_read(self):
        # spec: expected-differences.json -- what Electron's source says of it, in the stand-in
        faults = 'grants,child-store,webview-popup'
        for only in ('-permission', 'other-partition', 'popup-asks'):
            result = self.run_as(only=only, faults=faults, genuine=True)
            self.assertEqual(set(r.verdicts(result)), {'differs, expected'}, self.why(result))
            self.assertEqual(r.summary(result, '44.12.2', True)[1], 0)
            sound = self.run_as(only=only, genuine=True)  # as our design has it
            self.assertEqual(set(r.verdicts(sound)), {'no longer differs'}, self.why(sound))
            self.assertEqual(r.summary(sound, '44.12.2', True)[1], 1)

    def test_another_answer_than_genuine_electrons_is_not_expected(self):
        where, other = 'geolocation with no handler', 'a child of another partition'
        for faults, slug, claim, answer in (
                ('grants-notifications,no-position', 'browser-window-permission', where, 'error 2'),
                ('grants-notifications,silent-position', 'browser-window-permission', where, 'silent'),
                ('throwing-other', 'window-open-other-partition', other, 'throws Error'),
                ('child-database', 'window-open-other-partition', other,
                 {'cookie': None, 'localStorage': None, 'indexedDB': 'opener'})):
            result = self.run_as(only='A1-sandboxed/' + slug, faults=faults, genuine=True)
            record = result['fixtures']['A1-sandboxed'][slug]
            self.assertEqual(record['claims'][claim]['got'], answer, faults)
            self.assertEqual(record['verdict'], 'differs', faults)

    def test_the_defaults_and_the_table(self):
        # The stand-in was told the defaults apart from the table, so a slip in either the questions or the check shows.
        table = table_answers.d.c.load('defaults-table.json')
        for version in ('28.3.3', '44.12.2'):
            result = self.run_as(version, 'questions/defaults', 'child-store,webview-popup')
            result['questions'].update(self.run_as(version, 'questions/popups', 'child-store,webview-popup')['questions'])
            record = dict(result, electron=version)
            self.assertEqual(table_answers.contradictions(table, record, ('defaults', 'defaults-insecure-content', 'popups')), [])
        other = dict(self.run_as(only='questions/defaults', faults='no-sandbox-default'), electron='44.12.2')
        self.assertTrue(any('only a preload, preload, sandboxed: got false' in x
                            for x in table_answers.contradictions(table, other, ('defaults',))))

    def test_the_defaults_that_a_page_shows(self):
        table = table_answers.d.c.load('defaults-table.json')
        for faults, wrong in (('', []), ('plugins', ['plugins'])):
            record = dict(self.run_as(only='questions/defaults-seen', faults=faults), electron='44.12.2')
            found, unseen = table_answers.seen(table, record)
            self.assertEqual([x.split(',')[1].split(':')[0].strip() for x in found], wrong, found)
            self.assertIn('backgroundThrottling', unseen)
            self.assertNotIn('webgl', unseen)
        del record['questions']['defaults-seen']['notes']['left out']
        self.assertGreater(len(table_answers.seen(table, record)[0]), 5)

    def test_a_case_that_hangs_costs_no_other(self):
        record = self.run_as(only='questions/defaults', faults='stuck-page')['questions']['defaults']
        self.assertEqual((record['verdict'], r.went_wrong(record), len(record['notes'])), ('recorded', ['partition memory'], 17))
        self.assertEqual(record['notes']['partition memory'], 'failed: nothing after 6000 ms')

    def test_a_question_that_is_cut_short_keeps_its_answers(self):
        os.environ['STAND_IN_FAULTS'] = 'stuck-page'
        self.addCleanup(os.environ.pop, 'STAND_IN_FAULTS', None)
        got = r.Runner(STAND_IN, '44.12.2', 7).fixture('more', 'defaults', question=True)
        self.assertEqual(got['verdict'], 'INCOMPLETE')
        self.assertIn('no webPreferences at all', got['notes'])
        self.assertNotIn('null ones', got['notes'])

    def question(self, name, faults):
        record = self.run_as(only='questions/' + name, faults=faults)['questions'][name]
        self.assertEqual(record['verdict'], 'recorded', record)
        return record

    def test_blank_popup_timing(self):
        notes = self.question('blank-popup', '')['notes']
        for name in ('omitted', 'empty', 'about:blank', 'page'):
            self.assertIn('did-finish-load', [event[0] for event in notes[name]['events']])
        notes = self.question('blank-popup', 'silent-blank')['notes']
        self.assertNotIn('did-finish-load', [event[0] for event in notes['omitted']['events']])
        self.assertIn('did-finish-load', [event[0] for event in notes['page']['events']])
        failed = self.run_as(only='questions/blank-popup', faults='silent-finish')['questions']['blank-popup']
        self.assertEqual(failed['verdict'], 'INCOMPLETE')

    def test_the_end_of_a_first_page_is_not_in_a_case(self):
        # The stand-in says of which address its did-stop-loading is.
        record = self.question('loads', 'late-stop')
        self.assertEqual(r.went_wrong(record), [])
        stops = {name: [e[1] for e in one['events'] if e[0] == 'did-stop-loading'] for name, one in record['notes'].items()}
        # The reload is of that page, and has an end of its own.
        self.assertEqual({name: of.count('SITE/quick?first') for name, of in stops.items() if 'SITE/quick?first' in of}, {'reload, over a page': 1})
        self.assertEqual(stops['only a fragment'], ['SITE/quick?first#part'])

    def test_a_late_hook_is_no_other_guests(self):
        notes = self.question('guests', 'late-hook')['notes']
        self.assertEqual(notes['a preload: a bad escape'], 'no hook, though a plain guest after it had one')
        self.assertEqual(notes['a preload: dots'], {'preload': 'file:///a/../b/./c.js'})
        self.assertEqual([x['preload'] for x in notes['hooks that came after "no hook" was said']], ['file:///a%zzb.js'])

    def test_directories_are_compared_once_they_are_there(self):
        notes = self.question('stores', '')['notes']
        for what, one in (('differ in case', True), ('differ in Unicode form', True), ('differ', False)):
            self.assertEqual(notes['two that %s: are they in one directory' % what],
                             {'there before any cookie': [False, False], 'there after one in each': [True, True], 'one directory': one})

    def test_a_stray_exception_costs_its_own_case(self):
        for name, faults, case, count in (('downloads', 'throwing-item', 'paused inside, and resumed later', 6),
                                          ('defaults', 'stray-exception', 'partition memory', 17)):
            record = self.question(name, faults)
            self.assertEqual((r.went_wrong(record), len(record['notes'])), ([case], count))
            self.assertEqual(record['notes'][case], 'failed: uncaught: a stray one')

    def test_a_stray_exception_beside_others_stops_none(self):
        record = self.question('downloads', 'stray-beside')
        self.assertEqual((r.went_wrong(record), len(record['notes'])), (['outside every case, 1'], 7))
        told = record['notes']['outside every case, 1']
        self.assertTrue(told.startswith('failed: uncaught: a stray one, while these ran: '), told)
        self.assertEqual(set(told.split(': ')[-1].split('; ')), {'left alone', 'cancelled inside', 'refused by preventDefault'})

    def test_a_page_moves_on_while_it_waits(self):
        notes = self.question('moves-on', '')['notes']
        # The stand-in's page waits for what is in its text, and not for what a script asks for.
        text = {name for name in notes if 'XHR' not in name and 'script\'s' not in name}
        self.assertEqual((len(notes), len(text)), (13, 8))
        self.assertEqual({name for name in text if notes[name]['its'] == 'resolves'}, {'nothing owed, after 300 ms'})
        self.assertEqual({name for name, one in notes.items() if not one.get('the server had been asked, as it moved') and 'after' in name},
                         {'nothing owed, after 300 ms'})

    def test_only_the_cases_with_a_gesture_have_one(self):
        notes = self.question('unloads', '')['notes']
        self.assertEqual(len(notes), 28)
        for name, one in notes.items():
            self.assertEqual(one['the page had a gesture'], 'no gesture' not in name, name)
            self.assertEqual('will-prevent-unload' in one['events'], 'app lets' in name or 'app listens' in name, name)
            went = one['it is at'] != 'SITE/quick?first' or 'did-navigate' in one['events']
            self.assertEqual(went, 'lets it go' in name, name)

    def test_each_cookie_event_is_its_steps(self):
        notes = self.question('page-cookies', '')['notes']
        self.assertEqual({name: [one[0] for one in x['heard']] for name, x in notes.items() if 'changes' in name},
                         {name: [1, 2] for name in ('a page changes one', 'a server changes one', "a page changes a server's", "the app changes a page's")})

    def test_a_handler_that_gives_no_action(self):
        thrown = self.question('open-throws', '')['notes']
        self.assertEqual(thrown['it throws']['heard'], [['uncaughtException', 'Error: the handler failed']])
        notes = self.question('open-no-action', '')['notes']
        self.assertEqual({name: one['heard'] for name, one in notes.items() if one['heard'] and 'complains' not in name},
                         {'it gives ' + x: [['console.error', 'no action']] for x in ('undefined', 'null', '{}', 'an unknown action')})
        for name, one in {**thrown, **notes}.items():
            self.assertEqual((one['window.open gives'], one['windows made'], one['the handler was asked']),
                             ('a window', 1, 1) if name == 'it allows' else ('null', 0, 1), name)

    def test_a_place_where_nothing_is_heard_is_noticed(self):
        self.assertEqual(self.run_as('28.3.3', 'questions/open-throws')['questions']['open-throws']['verdict'], 'recorded')
        deaf = self.run_as(only='questions/open-throws', faults='silent-page')['questions']['open-throws']
        self.assertEqual(deaf['verdict'], 'INCOMPLETE')
        self.assertIn('a complaint is heard in each place', deaf['why'])

    def test_only_a_click_as_a_persons_is_trusted(self):
        for faults in ('', 'deaf-hidden'):
            notes = self.question('link-clicks', faults)['notes']
            idle = notes.pop('_blank: nobody clicks')
            self.assertEqual((idle['asked'], len(notes)), ([], 18))
            for name, one in notes.items():
                person, gone = name.endswith('sendInputEvent'), name.startswith('no target')
                self.assertEqual(one['clicks, and if trusted'], 'the page is gone' if gone else [person], name)
                self.assertEqual(one['the window had to be shown'], person and bool(faults), name)
                self.assertEqual([x['frameName'] for x in one['asked']], [] if gone else ['other' if 'a name' in name else '_blank'], name)
                self.assertEqual(one['clicks heard'], 1, name)

    def test_a_late_click_costs_no_answer(self):
        notes = self.question('link-clicks', 'late-hidden')['notes']
        self.assertEqual(notes['_blank: sendInputEvent']['clicks, and if trusted'], [True, True])
        self.assertEqual(r.went_wrong({'notes': notes}), [])

    def test_the_apps_cookies_in_order(self):
        notes = self.question('app-cookies', '')['notes']
        self.assertEqual(r.went_wrong({'notes': notes}), [])
        self.assertEqual(notes['one is removed']['order'], [[1, 'changed', 'a', '1', 'explicit', False], [1, 'set resolves'],
                                                            [2, 'changed', 'a', '', 'explicit', True], [2, 'remove resolves']])
        self.assertEqual([x[4] for x in notes['an expired one over one that is there']['order'] if x[1] == 'changed'], ['explicit', 'expired-overwrite'])
        self.assertEqual([notes[n]['in the end'][0]['days left'] for n in ('the same with an expiry', 'the same with a later expiry')], [1, 2])

    def test_a_slow_first_cookie_stays_in_its_step(self):
        notes = self.question('app-cookies', 'slow-cookies')['notes']
        self.assertEqual(notes['one is set']['order'], [[1, 'set resolves'], [1, 'changed', 'a', '1', 'explicit', False]])
        self.assertEqual(notes['one is removed']['order'], [[1, 'set resolves'], [1, 'changed', 'a', '1', 'explicit', False],
                                                            [2, 'remove resolves'], [2, 'changed', 'a', '', 'explicit', True]])

    def test_the_cookies_control_reads_what_was_answered(self):
        # Each event comes after its case has answered, and before the controls.
        record = self.run_as(only='questions/app-cookies', faults='late-changed')['questions']['app-cookies']
        self.assertEqual(record['notes']['one is set']['order'], [[1, 'set resolves']])
        self.assertEqual(record['verdict'], 'INCOMPLETE')
        self.assertIn('one that is set is heard of and kept', record['why'])

    def test_the_first_message_has_its_place(self):
        notes = self.question('first-message', '')['notes']
        self.assertEqual((r.went_wrong({'notes': notes}), len(notes)), ([], 10))
        for name, events in notes.items():
            said = [x for x in events if isinstance(x, dict)]
            self.assertEqual([x['message'] for x in said].count('first'), 2 if 'frame' in name else 1, name)
            self.assertIn(['did-navigate', said[0]['from']], events, name)
            if 'another site' in name:
                self.assertEqual(said[0]['from'], 'OTHER/quick?second')

    def differs(self, faults, slug, *claims):
        result = self.run_as(only='A1-sandboxed/' + slug, faults=faults)
        record = result['fixtures']['A1-sandboxed'][slug]
        self.assertEqual(record['verdict'], 'differs', faults)
        self.assertEqual(r.differing(record), sorted(claims))

    def test_a_reply_that_goes_to_the_next_document(self):
        self.differs('reply-by-number', 'browser-window-closed-document', 'its title', 'the answers to its own call')

    def test_a_position_with_no_handler(self):
        self.differs('grants-geolocation', 'browser-window-permission', 'geolocation with no handler')

    def test_a_child_in_its_openers_store(self):
        self.differs('child-store', 'window-open-other-partition', 'a child of another partition')

    def test_a_child_with_no_address(self):
        slug = 'window-open-no-address'
        for version in ('28.3.3', '44.12.2'):
            result = self.run_as(version, 'A1-sandboxed/' + slug)
            self.assertEqual(r.verdicts(result), ['holds', 'noticed'], version)
        self.assertEqual(result['fixtures']['A1-sandboxed'][slug]['told'], [])
        refused = self.run_as(only='A1-sandboxed/' + slug, faults='null-child')['fixtures']['A1-sandboxed'][slug]
        self.assertEqual((refused['verdict'], refused['told']), ('holds', ['no address: handlers: refused',
                                                                          'no address: what the opener sees in it: refused']))
        self.differs('throwing-child', slug, 'no address: handlers', 'no address: what the opener sees in it')

    def test_the_older_way_to_add_a_session_preload(self):
        for only, count in (('A1-sandboxed/browser-window-session-preload', 1), ('questions/preloads', 1)):
            result = self.run_as('28.3.3', only)
            self.assertEqual(len(r.verdicts(result)), count)
            self.assertNotIn('INCOMPLETE', r.verdicts(result), json.dumps(result))


if __name__ == '__main__':
    unittest.main()
