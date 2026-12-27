# platform: host-agnostic -- synthetic fixture records
# spec: required-slugs.json and expected-differences.json
import copy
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

    def test_cannot_change_the_expected_answer(self):
        self.permission['claims']['answer'] = {'got': False, 'want': False}
        self.assertEqual(self.verdict(), 'FAIL')

    def test_cut_short_and_malformed(self):
        self.genuine['whole'] = False
        self.assertEqual(self.verdict(), 'INCOMPLETE')
        self.genuine['whole'] = True
        self.permission['claims'] = None
        self.assertEqual(self.verdict(), 'INCOMPLETE')


if __name__ == '__main__':
    unittest.main()
