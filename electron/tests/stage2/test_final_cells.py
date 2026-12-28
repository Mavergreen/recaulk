# platform: host-agnostic -- synthetic fixture records
# spec: required-slugs.json and expected-differences.json
import copy
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import final_cells


class Cells(unittest.TestCase):
    def setUp(self):
        self.cell = {'class': 'A1', 'kind': 'browser-window', 'positive': ['bridge'], 'negative': ['permission']}
        self.known = {'differences': []}
        self.answers = {'browser-window-' + name: {'claims': {'answer': {'want': True, 'got': True}},
                                                  'controls': {'running': {'want': 1, 'got': 1}}}
                        for name in ('bridge', 'permission')}
        self.genuine = {'electron': '44.12.2', 'partial': False, 'whole': True, 'fuse_off': False,
                        'fixtures': {'A1': copy.deepcopy(self.answers)}}
        self.source = self.genuine['fixtures']['A1']
        self.permission = self.answers['browser-window-permission']

    def verdict(self):
        return final_cells.judge(self.cell, self.genuine, self.answers, self.known).split()[0]

    def test_complete(self):
        self.assertEqual(self.verdict(), 'PASS')
        self.answers['browser-window-bridge']['claims']['answer']['got'] = 1
        self.assertEqual(self.verdict(), 'FAIL')  # true is not 1

    def test_missing_fixture_or_reference(self):
        for group in (self.answers, self.source):
            for name in list(group):
                saved = group.pop(name)
                self.assertEqual(self.verdict(), 'INCOMPLETE')
                group[name] = saved

    def test_empty_or_incomplete_claim(self):
        self.cell['negative'] = []
        self.assertEqual(self.verdict(), 'INCOMPLETE')
        self.cell['positive'] = []
        self.assertEqual(self.verdict(), 'INCOMPLETE')

    def test_control_and_known_difference(self):
        self.source['browser-window-permission']['claims']['answer']['got'] = False
        self.assertEqual(self.verdict(), 'INCOMPLETE')
        self.known['differences'].append({'about': 'permission', 'versions': ['44.12.2'], 'claims': {'answer': False}})
        self.assertEqual(self.verdict(), 'PASS')
        self.permission['controls']['running']['got'] = 0
        self.assertEqual(self.verdict(), 'INCOMPLETE')
        self.permission['controls'] = {}
        self.assertEqual(self.verdict(), 'INCOMPLETE')

    def test_missing_sibling_cannot_hide_a_wrong_answer(self):
        reference = self.source['browser-window-permission']['claims']
        reference['second'] = dict(want=True, got=True)
        for key in ('answer', 'second'):
            self.permission['claims'] = {key: dict(got=True)}
            self.assertEqual(self.verdict(), 'INCOMPLETE')
            self.permission['claims'][key]['got'] = False
            self.assertEqual(self.verdict(), 'FAIL')
            other = 'answer' if key == 'second' else 'second'
            self.permission['claims'][other] = {}
            self.assertEqual(self.verdict(), 'FAIL')
        self.permission['controls']['running']['got'] = 0
        self.assertEqual(self.verdict(), 'INCOMPLETE')

    def test_unexpected_claim_cannot_make_a_pass(self):
        self.permission['claims']['other'] = dict(got=True)
        self.assertEqual(self.verdict(), 'INCOMPLETE')
        self.permission['claims']['answer']['got'] = False
        self.assertEqual(self.verdict(), 'FAIL')

    def test_cannot_change_the_expected_answer(self):
        self.permission['claims']['answer'] = {'got': False, 'want': False}
        self.assertEqual(self.verdict(), 'FAIL')

    def test_cut_short_and_malformed(self):
        self.genuine['whole'] = False
        self.assertEqual(self.verdict(), 'INCOMPLETE')
        self.genuine['whole'] = True
        self.permission['claims'] = None
        self.assertEqual(self.verdict(), 'INCOMPLETE')


class RecordedInputs(unittest.TestCase):
    def test_new_launch_values_across_both_versions(self):
        def read(name):
            with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), name)) as f:
                return json.load(f)

        known = read('expected-differences.json')
        a, b = (read('expected/%s.json' % version) for version in ('28.3.3', '44.12.2'))
        for cell in read('required-slugs.json')['cells']:
            answers = copy.deepcopy(a['fixtures'][cell['class']])
            for slug, answer in answers.items():
                for claim in answer['claims'].values():
                    claim['got'] = claim['want'] if 'want' in claim else claim['one_of'][0]
                if slug == 'browser-window-default-store':
                    answer['inputs'] = {'token': answer['controls']['it is written']['got']['cookie']}
                elif slug == 'browser-window-popup-asks-webviewtag':
                    answer['popup_events'] = [
                        {'kind': 'configuration-created', 'creation': 'window-open', 'class': 'A1-sandboxed'},
                        {'kind': 'configuration-refused', 'creation': 'window-open', 'reason': 'no-class',
                         'preferences': ['webviewTag'], 'attribute': None}]
                elif slug == 'window-open-other-partition':
                    answer['popup_events'] = [
                        {'kind': 'configuration-created', 'creation': 'window-open', 'class': cell['class']}]
                elif slug in ('window-open-bridge', 'window-open-page'):
                    answer['inputs'] = {'port': int(answer['claims']['its opener']['got'].split(':')[-1].split('/')[0])}
            for reference in (a, b):
                self.assertEqual(final_cells.judge(cell, reference, answers, known), 'PASS', cell)
            for slug, answer in answers.items():
                if slug == 'browser-window-popup-asks-webviewtag':
                    events = answer.pop('popup_events')
                    self.assertTrue(final_cells.judge(cell, a, answers, known).startswith('INCOMPLETE'))
                    for bad in ([], events[:1], events[1:], events[::-1], events * 2,
                                [events[0], dict(events[1], preferences=['partition'])]):
                        answer['popup_events'] = bad
                        self.assertTrue(final_cells.judge(cell, a, answers, known).startswith('INCOMPLETE'))
                    answer['popup_events'] = [events[0], events[0]]
                    self.assertEqual(final_cells.judge(cell, a, answers, known), 'FAIL ' + slug)
                    saved = answer.pop('claims')
                    answer['claims'] = {}
                    self.assertEqual(final_cells.judge(cell, a, answers, known), 'FAIL ' + slug)
                    answer['popup_events'] = events
                    self.assertTrue(final_cells.judge(cell, a, answers, known).startswith('INCOMPLETE'))
                    answer['claims'] = saved
                    del answer['popup_events']
                    answer['claims']['a popup that asks for webviewTag']['got'] = 'opened'
                    self.assertEqual(final_cells.judge(cell, a, answers, known), 'FAIL ' + slug)
                    answer['claims']['a popup that asks for webviewTag']['got'] = 'refused'
                    answer['popup_events'] = events
                if slug == 'window-open-other-partition' and cell['kind'] == 'window-open':
                    control = answer['popup_events'][0]
                    claim = answer['claims']['a child of another partition']
                    wrong = dict(control, **{'class': 'wrong'})
                    for events in ([], [wrong]):
                        answer['popup_events'] = events
                        self.assertTrue(final_cells.judge(cell, a, answers, known).startswith('INCOMPLETE'))
                    for extra in (control, wrong):
                        answer['popup_events'] = [control, extra]
                        self.assertEqual(final_cells.judge(cell, a, answers, known), 'FAIL ' + slug)
                    claim['got'] = 'reads nothing'
                    self.assertEqual(final_cells.judge(cell, a, answers, known), 'FAIL ' + slug)
                    answer['popup_events'] = [control, control]
                    self.assertEqual(final_cells.judge(cell, a, answers, known), 'PASS')
                    answer['popup_events'] = [control]
                    self.assertTrue(final_cells.judge(cell, a, answers, known).startswith('INCOMPLETE'))
                    claim['got'] = 'refused'
                if 'inputs' not in answer or not slug.startswith(cell['kind'] + '-'):
                    continue
                original = copy.deepcopy(answer)
                if slug in ('window-open-bridge', 'window-open-page'):
                    del answer['claims']['its opener']
                    del answer['inputs']['port']
                    self.assertTrue(final_cells.judge(cell, a, answers, known).startswith('INCOMPLETE'))
                    answer['claims']['the child']['got'] = 'closed'
                    self.assertEqual(final_cells.judge(cell, a, answers, known), 'FAIL ' + slug)
                    answer = answers[slug] = copy.deepcopy(original)
                claim = answer['claims']
                if 'token' in answer['inputs']:
                    claim['after a relaunch']['got']['cookie'] = 'another app'
                else:
                    claim['its opener']['got'] = 'http://127.0.0.1:1/page.html'
                self.assertEqual(final_cells.judge(cell, a, answers, known), 'FAIL ' + slug)
                answers[slug] = original
                inputs = original.pop('inputs')
                self.assertTrue(final_cells.judge(cell, a, answers, known).startswith('INCOMPLETE'))
                original['inputs'] = inputs


if __name__ == '__main__':
    unittest.main()
