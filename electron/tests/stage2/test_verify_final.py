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
import test_final_stores
import test_final_loader
import test_final_apps


class Acceptance(unittest.TestCase):
    def setUp(self):
        units = test_final_units.FinalUnits('test_whole')
        units.setUp()
        fixture = test_final_cells.Cells('test_complete')
        fixture.setUp()
        self.data = (units.table, [fixture.cell], {'44.12.2': fixture.genuine}, fixture.known,
                     ['page_process_dies', 'back_to_a_kept_page', 'pasted_files_are_noted',
                      'menu_pasted_files_are_noted', 'claims'])
        self.reports = dict(verify.CHECKS)
        self.reports['loader'] = test_final_loader.sample()
        self.reports['cross-app'] = test_final_apps.sample()
        self.reports["named-stores"] = test_final_stores.sample()
        self.reports["converted-named-stores"] = test_final_stores.converted()
        self.reports['closed-views'] = dict(made=100, start=3, most=4, end=3, during=13, loaded=10)
        self.reports.update(completed=True, webkit={'version': verify.probes.AQUA_WEBKIT,
                            'mapped_current_version': verify.probes.AQUA_WEBKIT_MAPPED,
                            'path': verify.probes.WEBKIT_FRAMEWORK + 'Versions/A/WebKit'})
        units.units['wk_bridge'][0:0] = ['CASE wk %s PASS' % name for name in self.data[-1][:-1]]
        self.reports.update({'blocks': {'cap:node-keychain': 'signing'}, 'units': units.units,
                             'fixtures': {'44.12.2': {'A1': fixture.answers}}})

    def lines(self):
        return ['runner  ' + line + '\n' for name, value in self.reports.items()
                for line in verify.report(name, value)]

    def verdict(self, lines=None):
        return verify.judge(self.lines() if lines is None else lines, *self.data)[-1]

    def test_bad_marker_preserves_other_markers_and_unit_failures(self):
        import run_final
        for bad in ('BRIDGE-CLOSED {', 'BRIDGE-CLOSED', 'BRIDGE-CLOSED NaN'):
            markers = [bad, 'BRIDGE-WEBKIT ' + json.dumps(self.reports['webkit']),
                       'BRIDGE-CLOSED ' + json.dumps(self.reports['closed-views'])]
            for lines in (markers, markers[::-1]):
                signals = list(run_final.bridge_reports(lines))
                self.assertIn(('webkit', self.reports['webkit']), signals)
                self.assertIn(('closed-views', None), signals)
                extra = [line for name, value in signals for line in verify.report(name, value)]
                other = [line for line in self.lines() if 'FINAL webkit ' not in line and
                         'FINAL closed-views ' not in line]
                self.assertEqual(self.verdict(other + extra), 'stage2-final: INCOMPLETE')
                self.reports['units']['host'].append('UNIT host FAIL')
                self.assertEqual(self.verdict(self.lines() + extra), 'stage2-final: FAIL')
                self.reports['units']['host'].pop()

    def test_malformed_unit_does_not_erase_independent_verdicts(self):
        units = self.reports['units']
        units['host'] = None
        self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')
        units['wk_bridge'][0] = 'CASE wk page_process_dies FAIL'
        units['wk_bridge'][1] = 'CASE wk back_to_a_kept_page NOTRUN'
        for extra in ([], [None]):
            units['wk_bridge'].extend(extra)
            rows = verify.judge(self.lines(), *self.data)
            self.assertIn('page_process_dies: FAIL', rows)
            self.assertIn('back_to_a_kept_page: INCOMPLETE', rows)
            self.assertIn('pasted_files_are_noted: PASS', rows)
            self.assertEqual(rows[-1], 'stage2-final: FAIL')

    def test_report_under_backpressure(self):
        import subprocess
        import time
        code = """
import fcntl, os, run_final
flags = fcntl.fcntl(1, fcntl.F_GETFL)
fcntl.fcntl(1, fcntl.F_SETFL, flags | os.O_NONBLOCK)
run_final.emit('units', {'host': ['x' * 1000000]})
run_final.emit('completed', True)
"""
        child = subprocess.Popen([sys.executable, '-B', '-c', code], cwd=verify.HERE,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        time.sleep(0.2)
        out, err = child.communicate()
        self.assertEqual(child.returncode, 0, err)
        expected = verify.report('units', {'host': ['x' * 1000000]}) + verify.report('completed', True)
        self.assertEqual(out.decode('ascii').splitlines(), expected)

    def test_summary_cannot_hide_a_missing_page_case(self):
        del self.reports['units']['wk_bridge'][0]
        self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')

    def test_driver_records_failed_exits_without_stopping_other_units(self):
        import run_final
        calls = []

        def run(name):
            calls.append(name)
            return (7 if name == 'host' else 0), self.reports['units'][name]

        self.reports['units'] = run_final.collect(run)
        self.assertEqual(tuple(calls), verify.final_units.PROGRAMS)
        self.assertEqual(self.verdict(), 'stage2-final: FAIL')

    def test_interrupted_unit_is_not_a_wrong_answer(self):
        import run_final
        original = self.reports['units']
        for status, lines in [(124, ['UNIT host PASS']), (137, []), (-9, []), (1, ['UNIT host FAIL exit 139'])]:
            def run(name):
                return (status, lines) if name == 'host' else (0, original[name])
            self.reports['units'] = run_final.collect(run)
            self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')
        lines.append('CASE wk measured FAIL')
        self.reports['units'] = run_final.collect(run)
        self.assertEqual(self.verdict(), 'stage2-final: FAIL')

    def test_both_exit_statuses_matter(self):
        import run_final
        original = self.reports['units']
        for first, last, verdict in [(139, 1, 'FAIL'), (1, 139, 'FAIL'), (139, 142, 'INCOMPLETE')]:
            def run(name):
                if name == 'main_process':
                    return 1, ['UNIT main_process FAIL exit %d at-once exit %d a-turn-late' % (first, last)]
                return 0, original[name]
            self.reports['units'] = run_final.collect(run)
            self.assertEqual(self.verdict(), 'stage2-final: ' + verdict)

    def test_a_standalone_log_needs_filter_and_user(self):
        self.assertEqual(verify.conditions(os.devnull), [('fresh-user', 'INCOMPLETE'), ('network filter', 'INCOMPLETE')])

    def test_each_version_needs_its_own_answers(self):
        self.data[2]['28.3.3'] = dict(self.data[2]['44.12.2'], electron='28.3.3')
        self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')

    def test_store_inputs_cannot_be_reused(self):
        token = 'a' * 32
        stores = {name: {'browser-window-default-store': {'inputs': {'token': token}}} for name in ('A1', 'A3')}
        cells = [{'class': name, 'positive': ['default-store'], 'kind': 'browser-window'} for name in stores]
        self.assertFalse(verify.unique_stores(cells, {'44': stores}))
        stores['A3']['browser-window-default-store']['inputs']['token'] = 'b' * 32
        self.assertTrue(verify.unique_stores(cells, {'44': stores}))
        self.assertFalse(verify.unique_stores(cells, {'44': stores, '28': stores}))

    def test_wrong_and_missing_claim_in_one_report(self):
        slug = 'browser-window-permission'
        reference = self.data[2]['44.12.2']['fixtures']['A1'][slug]
        reference['claims']['second'] = dict(want=True, got=True)
        observed = self.reports['fixtures']['44.12.2']['A1'][slug]
        self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')
        observed['claims']['answer']['got'] = False
        self.assertEqual(self.verdict(), 'stage2-final: FAIL')

    def test_conflicting_fields_are_incomplete(self):
        import run_final
        conflict = '{"end":4,"end":3,"made":100,"start":3,"most":4,"during":13,"loaded":10}'
        self.assertEqual(list(run_final.bridge_reports(['BRIDGE-CLOSED ' + conflict])), [('closed-views', None)])
        lines = [line if 'FINAL closed-views ' not in line else
                 'STAGE2-FINAL closed-views 1/1 ' + conflict + '|' for line in self.lines()]
        self.assertEqual(self.verdict(lines), 'stage2-final: INCOMPLETE')

    def test_duplicate_cannot_hide_a_measured_failure(self):
        import run_final
        leak = dict(self.reports['closed-views'], end=4, during=14)
        markers = ['BRIDGE-CLOSED ' + json.dumps(leak), 'BRIDGE-CLOSED {']
        for lines in (markers, markers[::-1]):
            signals = list(run_final.bridge_reports(lines))
            self.assertIn(('closed-views', leak), signals)
        for name, value in (('closed-views', leak), ('units', {'host': ['UNIT host FAIL']})):
            extra = verify.report(name, value)
            self.assertEqual(self.verdict(self.lines() + extra), 'stage2-final: FAIL')
            self.assertEqual(self.verdict(extra + self.lines()), 'stage2-final: FAIL')
        self.reports['fixtures']['44.12.2']['A1']['browser-window-bridge']['claims']['answer']['got'] = False
        self.assertEqual(self.verdict(self.lines() * 2), 'stage2-final: FAIL')

    def test_leak_observations(self):
        for field, value, want in [('made', 99, 'INCOMPLETE'), ('most', 3, 'INCOMPLETE'), ('during', 12, 'INCOMPLETE'),
                                  ('loaded', 9, 'INCOMPLETE'), ('end', -1, 'INCOMPLETE'), ('most', True, 'INCOMPLETE')]:
            saved = self.reports['closed-views']
            self.reports['closed-views'] = dict(saved, **{field: value})
            self.assertEqual(self.verdict(), 'stage2-final: ' + want, field)
            self.reports['closed-views'] = saved
        self.reports['closed-views'].update(end=4, during=14)
        self.assertEqual(self.verdict(), 'stage2-final: FAIL')

    def test_summary_is_not_a_measurement(self):
        self.reports['closed-views'] = 'PASS'
        self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')

    def test_all_bridge_cases_required(self):
        self.reports['units']['wk_bridge'] = [line for line in self.reports['units']['wk_bridge']
                                              if 'claims' not in line]
        self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')

    def test_wrong_version_and_unfinished_run(self):
        self.reports['webkit'] = {'version': 'other'}
        self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')
        self.setUp()
        self.reports.pop('completed', None)
        self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')

    def test_both_paste_routes_are_required_even_with_an_old_inventory(self):
        for case in ('pasted_files_are_noted', 'menu_pasted_files_are_noted'):
            self.setUp()
            row = 'CASE wk %s PASS' % case
            self.reports['units']['wk_bridge'].remove(row)
            self.data[-1].remove(case)
            self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')
            self.setUp()
            results = verify.judge(self.lines(), *self.data)
            self.assertIn(case + ': PASS', results)
            lines = self.reports['units']['wk_bridge']
            lines[lines.index(row)] = 'CASE wk %s NOTRUN' % case
            self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')

    def test_inventory_tracks_every_case(self):
        import re
        with open(os.path.join(verify.HERE, '../unit/wk_bridge.m')) as source:
            cases = source.read().split('static const EHCase kCases[] = {')[1].split('};')[0]
        self.assertEqual(verify.load('bridge-cases.json'), re.findall(r'CASE\((\w+)\)', cases))

    def test_converted_named_stores_are_required(self):
        del self.reports['converted-named-stores']
        self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')

    def test_mixed_content_refusals_are_independent_of_receipts(self):
        loader = self.reports['loader']
        del loader['invalid']
        rows = verify.judge(self.lines(), *self.data)
        self.assertIn('mixed-content-setting: PASS', rows)
        self.assertIn('bad-receipts: INCOMPLETE', rows)
        for name in ('missing-behaviors', 'false-mixed-content'):
            loader = self.reports['loader'] = test_final_loader.sample()
            del loader[name]
            rows = verify.judge(self.lines(), *self.data)
            self.assertIn('mixed-content-setting: INCOMPLETE', rows)
            self.assertIn('bad-receipts: PASS', rows)
            self.assertEqual(rows[-1], 'stage2-final: INCOMPLETE')
            for key, value in [('dialogs', loader['missing']['dialogs']), ('dialogs', []),
                               ('exit', 0), ('markers', ['began']), ('events', ['launched'])]:
                loader[name] = dict(test_final_loader.sample()[name], **{key: value})
                rows = verify.judge(self.lines(), *self.data)
                self.assertIn('mixed-content-setting: FAIL', rows)
                self.assertIn('bad-receipts: PASS', rows)
                self.assertEqual(rows[-1], 'stage2-final: FAIL')
            del loader['valid']
            self.assertEqual(self.verdict(), 'stage2-final: FAIL')
            loader[name] = test_final_loader.sample()[name]
            self.assertIn('mixed-content-setting: INCOMPLETE', verify.judge(self.lines(), *self.data))

    def test_named_stores_are_required(self):
        self.reports['named-stores']['again']['two']['cookie'] = 'first'
        self.assertEqual(self.verdict(), 'stage2-final: FAIL')
        del self.reports['named-stores']
        self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')

    def test_complete(self):
        self.assertEqual(self.verdict(), 'stage2-final: PASS')
        self.reports['cap:node-keychain'] = 'BLOCKED signing'
        self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')
        rows = {who: dict(sha256=self.reports['cross-app'][who + '-write']['sha256'],
                          exit=1, diagnostic='code object is not signed at all') for who in ('a', 'b')}
        self.reports['cap:node-keychain'] = {'signatures': rows}
        self.assertEqual(self.verdict(), 'stage2-final: PASS WITH BLOCKS (cap:node-keychain: signing)')
        for field, wrong in [('exit', True), ('diagnostic', 'error'), ('sha256', 'a' * 64)]:
            saved = rows['a'][field]
            rows['a'][field] = wrong
            self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')
            rows['a'][field] = saved
        del rows['b']
        self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')

    def test_complete_failure_survives_fragment_order_and_identical_repeat(self):
        self.reports['units']['host'].extend(['x' * 5000, 'UNIT host FAIL'])
        units = [line for line in self.lines() if 'FINAL units ' in line]
        rest = [line for line in self.lines() if 'FINAL units ' not in line]
        for fragments in (units[::-1], units[:2] + units[1:], units + units):
            self.assertEqual(self.verdict(rest + fragments), 'stage2-final: FAIL')
        self.assertEqual(self.verdict(rest + units[1:]), 'stage2-final: INCOMPLETE')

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
        self.reports['fixtures']['44.12.2']['A1']['browser-window-bridge']['claims']['answer']['got'] = False
        self.assertEqual(self.verdict(), 'stage2-final: FAIL')

    def test_malformed(self):
        for value in (None, True, {}, ['PASS'], 42):
            self.reports['units'] = value
            self.assertEqual(self.verdict(), 'stage2-final: INCOMPLETE')
        self.assertEqual(self.verdict(['STAGE2-FINAL invalid']), 'stage2-final: INCOMPLETE')


if __name__ == '__main__':
    unittest.main()
