#!/usr/bin/env python3
# platform: host-agnostic -- node, openssl
# spec: stand-in/electron.js -- every fixture's own flow runs to its end, and notices its protection taken out, on a
#       stand-in that is neither Electron nor WebKit. It finds slips in the fixtures. What Electron does stays unknown here
import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import run_fixtures as r  # noqa: E402
import table_answers  # noqa: E402

STAND_IN = os.path.join(HERE, 'stand-in/electron.sh')


class Flows(unittest.TestCase):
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
        self.assertEqual({v: found.count(v) for v in set(found)}, {'holds': 42, 'noticed': 30, 'recorded': 31},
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
