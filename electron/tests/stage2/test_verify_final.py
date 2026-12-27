# platform: Python 2.7 and 3, synthetic guest reports
# spec: verify_final.py LOG -- raw program and fixture evidence is mandatory.
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import verify_final as verify
import test_final_cells
import test_final_units


class Acceptance(unittest.TestCase):
    def setUp(self):
        units = test_final_units.FinalUnits('test_whole')
        units.setUp()
        fixture = test_final_cells.Cells('test_complete')
        fixture.setUp()
        self.data = (units.table, [fixture.cell], {'44.12.2': fixture.genuine}, fixture.known)
        self.reports = dict((name, 'PASS') for name in verify.CHECKS)
        self.reports.update({'blocks': {'cap:node-keychain': 'signing'}, 'units': units.units,
                             'fixtures': {'A1': fixture.answers}})

    def lines(self):
        return ['runner  ' + line + '\n' for name, value in self.reports.items()
                for line in verify.report(name, value)]

    def verdict(self, lines=None):
        return verify.judge(self.lines() if lines is None else lines, *self.data)[-1]

    def test_complete(self):
        self.assertEqual(self.verdict(), 'stage2-final: PASS')
        self.reports['cap:node-keychain'] = 'BLOCKED signing'
        self.assertEqual(self.verdict(), 'stage2-final: PASS WITH BLOCKS (cap:node-keychain: signing)')

    def test_each_fragment_exactly_once(self):
        lines = self.lines()
        for n, line in enumerate(lines):
            for copies in ([], [line, line], [line.rstrip()[:-1]]):
                self.assertEqual(self.verdict(lines[:n] + copies + lines[n+1:]), 'stage2-final: INCOMPLETE')

    def test_missing_reference(self):
        self.data[2]['44.12.2'] = {}
        self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')

    def test_failure_beside_gap(self):
        del self.reports['blocks']
        self.reports['fixtures']['A1']['browser-window-bridge']['claims']['answer']['got'] = False
        self.assertEqual(self.verdict(), 'stage2-final: FAIL')

    def test_malformed(self):
        for value in (None, True, {}, ['PASS'], 42):
            self.reports['units'] = value
            self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')
        self.assertEqual(self.verdict(['STAGE2-FINAL invalid']), 'stage2-final: INCOMPLETE')


if __name__ == '__main__':
    unittest.main()
