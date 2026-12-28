# platform: host-agnostic -- synthetic run-unit.sh output, including both WebKit1 timings
# spec: electron/tests/unit/engine-cases.txt -- a summary cannot stand in for the cases
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import final_units


class FinalUnits(unittest.TestCase):
    table = ['# cases', 'common both', 'hosted host reason', 'old webkit1 reason', 'new wk reason',
             'notrun wk common not available here']

    def setUp(self):
        self.units = {name: ['UNIT %s PASS' % name] for name in
                      ('host', 'main_process', 'download_race', 'window_race', 'engine', 'engine-wk', 'wk_bridge')}
        for name in ('main_process', 'download_race', 'window_race'):
            self.units[name][:0] = ['  %s, answering at-once:' % name, '  %s, answering a-turn-late:' % name]
        self.units['wk_bridge'].insert(0, '  CASE wk claims PASS')
        old = ['  CASE webkit1 %s PASS' % case for case in ('common', 'hosted', 'old')] + ['  CASE webkit1 new SKIP reason']
        self.units['engine'] = (['  engine, answering at-once:'] + old +
                                ['  engine, answering a-turn-late:'] + old + self.units['engine'])
        self.units['engine-wk'] = ['  CASE wk common PASS', '  CASE wk hosted PASS', '  CASE wk old SKIP reason',
                                   '  CASE wk new PASS', 'UNIT engine-wk PASS']

    def test_whole(self):
        self.assertEqual(final_units.judge(self.units, self.table), 'PASS')

    def test_each_required_line(self):
        for name, lines in self.units.items():
            for i in range(len(lines)):
                for change in ([], [lines[i], lines[i]]):
                    bad = dict(self.units, **{name: lines[:i] + change + lines[i+1:]})
                    self.assertEqual(final_units.judge(bad, self.table).split()[0], 'INCOMPLETE', (name, i, change))

    def test_timing_evidence_survives_collection(self):
        import run_final
        collected = run_final.collect(lambda name: (0, ['unrelated'] + self.units[name]))
        for name, lines in self.units.items():
            self.assertEqual(collected[name], [line.strip() for line in lines])

    def test_timing_order_and_program(self):
        for name in ('main_process', 'download_race', 'window_race'):
            first, second, summary = self.units[name]
            for wrong in ([summary], [second, first, summary], [first, 'host, answering a-turn-late:', summary]):
                bad = dict(self.units, **{name: wrong})
                self.assertEqual(final_units.judge(bad, self.table), 'INCOMPLETE ' + name)

    def test_wrong_engine_skips_and_notrun(self):
        for line in ['CASE webkit1 common PASS', 'CASE wk common SKIP reason', 'CASE wk common NOTRUN not available here']:
            self.units['engine-wk'][0] = line
            self.assertTrue(final_units.judge(self.units, self.table).startswith('INCOMPLETE'))

    def test_summary_with_skips(self):
        self.units['wk_bridge'][-1] += ', 1 NOTRUN: page_process_dies'
        self.assertTrue(final_units.judge(self.units, self.table).startswith('INCOMPLETE'))

    def test_failure_wins_even_when_another_program_is_missing(self):
        del self.units['host']
        self.units['engine'][1] = 'CASE webkit1 common FAIL mismatch'
        self.assertTrue(final_units.judge(self.units, self.table).startswith('FAIL'))

    def test_empty_inventory(self):
        self.assertTrue(final_units.judge(self.units, []).startswith('INCOMPLETE'))


if __name__ == '__main__':
    unittest.main()
