# platform: Python 2.7 and 3. Synthetic app output only.
# spec: final_fixtures.py -- bind every step to the requested app, version and configuration.
import errno
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import final_cells
import final_fixtures as driver
import verify_final as verify


class Fixtures(unittest.TestCase):
    def setUp(self):
        self.table = verify.load('required-slugs.json')
        self.cell = self.table['cells'][0]
        self.version = '44.12.2'
        self.slug = 'browser-window-default-store'
        self.calls = []
        self.events = []
        self.change = lambda row: None

    def start(self, home, version, cell, slug, step, inputs, limit):
        self.calls.append((home, version, cell['class'], slug, step, dict(inputs), limit))
        row = dict(fixture=slug, step=step, electron=version, claims={}, controls={}, notes={}, error=None)
        row['controls' if step == 1 else 'claims']['value'] = dict(got=step, want='ignore')
        self.change(row)
        return 0, ['noise', '{"fixture":' + json.dumps(row.pop('fixture')) + ',' + json.dumps(row)[1:]], self.events

    def run_one(self):
        return driver.one(self.start, self.version, self.cell, self.slug, 2, 100, lambda: 1)

    def test_permission_needs_two_visible_windows(self):
        slug = 'browser-window-permission'
        yes = 'permission window visible'
        driver.check_windows(slug, [yes, 'activate', yes])
        driver.check_windows('other', [])
        for calls in ([], [yes], [yes] * 3, [yes, 'permission window hidden', yes]):
            self.assertRaises(ValueError, driver.check_windows, slug, calls)

    def test_guest_mixed_target(self):
        words = driver.launch_words('browser-window-insecure-content', 1, dict(port=1, token='t'), 'data', 'scratch')
        self.assertEqual([w for w in words if w.startswith('mixedTarget=')], ['mixedTarget=dotted'])
        self.assertEqual(driver.launch_words(self.slug, 2, dict(port=2, token='u'), 'd', 's'),
                         ['fixture=' + self.slug, 'step=2', 'port=2', 'token=u', 'data=d', 'scratch=s'])

    def test_tls_control_requires_the_host_match(self):
        slug = 'browser-window-insecure-content'
        driver.check_pin(slug, ['guest certificate matched'])
        driver.check_pin('browser-window-permission', [])
        for calls in ([], ['guest certificate mismatch'], ['guest certificate matched', 'guest certificate mismatch']):
            self.assertRaises(ValueError, driver.check_pin, slug, calls)

    def simulate_cleanup(self, errors):
        remove = driver.loader.rmtree
        self.attempts = []
        def race(home):
            self.attempts.append(home)
            if errors:
                code, child = errors.pop(0)
                if code == errno.ENOENT and not child:
                    remove(home)
                raise OSError(code, os.strerror(code), os.path.join(home, child) if child else home)
            remove(home)
        driver.loader.rmtree = race
        try:
            return self.run_one()
        finally:
            driver.loader.rmtree = remove
            if self.calls and os.path.exists(self.calls[0][0]):
                self.addCleanup(remove, self.calls[0][0])

    def test_late_writers_retry_only_cleanup(self):
        data = self.simulate_cleanup([(errno.ENOTEMPTY, 'Library'), (errno.ENOTEMPTY, '')])
        self.assertEqual(data['claims'], {'value': {'got': 2}})
        self.assertEqual(data['controls'], {'value': {'got': 1}})
        self.assertEqual(len(self.calls), 2)
        self.assertEqual(self.attempts, [self.calls[0][0]] * 3)
        self.assertFalse(os.path.exists(self.calls[0][0]))

    def test_disappearing_child_and_home(self):
        self.simulate_cleanup([(errno.ENOENT, 'Library'), (errno.ENOENT, '')])
        self.assertEqual(self.attempts, [self.calls[0][0]] * 2)
        self.assertFalse(os.path.exists(self.calls[0][0]))

    def test_permanent_cleanup_errors_fail_closed(self):
        for code, count in ((errno.EACCES, 1), (errno.ENOTEMPTY, 4)):
            self.calls = []
            self.assertRaises(OSError, self.simulate_cleanup, [(code, '')] * 5)
            self.assertEqual(len(self.attempts), count)

    def test_cleanup_cannot_hide_invalid_answer(self):
        self.change = lambda row: row.update(step=0)
        self.assertRaises(ValueError, self.simulate_cleanup, [(errno.EACCES, '')])

    def test_relaunch(self):
        data = self.run_one()
        self.assertEqual(data['claims'], {'value': {'got': 2}})
        self.assertEqual(data['controls'], {'value': {'got': 1}})
        a, b = self.calls
        self.assertEqual(a[:4], b[:4])
        self.assertEqual(a[5], b[5])
        self.assertEqual(a[5], data['inputs'])
        self.assertFalse(os.path.exists(a[0]))

    def test_store_observations_belong_to_their_launch(self):
        # Keep the merged observations identical. Only their launch changes.
        for write, read in ((2, 1), (1, 1), (2, 2)):
            def relocate(row):
                row['controls'] = {'value': {'got': 1}} if row['step'] == write else {}
                row['claims'] = {'value': {'got': 2}} if row['step'] == read else {}
            self.change = relocate
            self.assertRaises(ValueError, self.run_one)

    def test_missing_claim_value_preserves_its_sibling(self):
        def omit_one(row):
            if row['step'] == 2:
                row['claims']['second'] = {'want': 'absent'}
        self.change = omit_one
        self.assertEqual(self.run_one()['claims'], {'value': {'got': 2}, 'second': {}})

    def test_empty_relaunch(self):
        def omit_read(row):
            if row['step'] == 2:
                row['claims'] = {}
        self.change = omit_read
        self.assertRaises(ValueError, self.run_one)
        self.assertEqual(len(self.calls), 2)

    def test_store_requires_two_launches(self):
        for count in (1, 3):
            self.assertRaises(ValueError, driver.one, self.start, self.version, self.cell, self.slug,
                              count, 100, lambda: 1)
            self.assertFalse(self.calls)

    def test_ambiguous_answers_are_incomplete(self):
        prefix = '{"fixture":"slug","step":1,"electron":"44.12.2","error":null,"notes":{},"controls":{},'
        for item in ('"got":false,"got":true', '"got":NaN', '"got":1e900'):
            row = prefix + '"claims":{"one":{' + item + '}}}'
            self.assertRaises(ValueError, driver.answer, 0, [row], self.version, 'slug', 1)

    def test_bad_answers(self):
        for field, value in [('step', True), ('fixture', 'other'), ('electron', '28.3.3'),
                             ('error', 'failed'), ('controls', {'value': {'got': 1}}), ('notes', None)]:
            self.change = lambda row: row.update({field: value})
            self.assertRaises(ValueError, self.run_one)
        for code, lines in [(0, []), (124, ['{}']), (0, ['{"fixture":1}'] * 2)]:
            self.assertRaises(ValueError, driver.answer, code, lines, self.version, self.slug, 1)

    def test_page_error_after_positive_popup_refusal_is_a_failure(self):
        for index, slug in ((1, 'window-open-bridge'), (3, 'window-open-page')):
            cell = self.table['cells'][index]
            events = [dict(kind='launched'), {'kind': 'configuration-created',
                      'creation': 'browser-window', 'class': cell['class']}]
            def refused(home, version, cell, slug, step, inputs, limit):
                def report(row):
                    row.update(controls={}, claims={'the child': dict(got='null', want='opened')},
                               error='TypeError: cannot read webContents')
                self.change = report
                _, lines, _ = self.start(home, version, cell, slug, step, inputs, limit)
                driver.check_launch(events, cell, code, lines, version, slug, step)
                return code, lines, events
            args = (refused, self.version, cell, slug, 1, 100, lambda: 1)
            genuine = verify.load('expected/' + self.version + '.json')
            for code in (0, 1):
                data = driver.one(*args)
                result = final_cells.judge(cell, genuine, {slug: data}, verify.load('expected-differences.json'))
                self.assertEqual(result, 'FAIL ' + slug)
            for code in (124, 71, -11):
                self.assertRaises(ValueError, driver.one, *args)
            code = 1
            events.pop()
            self.assertRaises(ValueError, driver.one, *args)

    def test_error_cannot_produce_a_positive_popup_result(self):
        slug = 'window-open-page'
        for got in ('opened', 'null extra', None, 1):
            def malformed(row):
                row.update(controls={}, claims={'the child': dict(got=got)}, error='failed')
            self.change = malformed
            _, lines, _ = self.start('', self.version, self.cell, slug, 1, {}, 1)
            for code in (0, 1):
                self.assertRaises(ValueError, driver.answer, code, lines, self.version, slug, 1)

    def test_missing_opener_leaves_the_child_observation(self):
        def missing(row):
            row['claims']['the child'] = dict(got='closed')
        self.change = missing
        data = driver.one(self.start, self.version, self.table['cells'][1], 'window-open-bridge', 1, 100, lambda: 1)
        self.assertNotIn('port', data['inputs'])
        self.assertEqual(data['claims']['the child'], {'got': 'closed'})

    def test_popup_origin_is_the_fixture_servers_port(self):
        def change(row):
            # site.port comes from server.address(), independent of the page's answer.
            row['claims']['its opener'] = dict(got='http://127.0.0.1:1/page.html', want=origin[0])
        self.change = change
        origin = ['http://127.0.0.1:7890/page.html']
        args = (self.start, self.version, self.table['cells'][1], 'window-open-bridge', 1, 100, lambda: 1)
        data = driver.one(*args)
        self.assertEqual(data['inputs']['port'], 7890)
        self.assertEqual(data['claims']['its opener'], {'got': 'http://127.0.0.1:1/page.html'})
        origin[0] = 'http://somewhere:7890/page.html'
        self.assertRaises(ValueError, driver.one, *args)

    def test_popup_observations_come_from_the_host(self):
        self.events = [dict(kind='launched'), dict(kind='configuration-created', creation='browser-window'),
                       dict(kind='configuration-created', creation='window-open'),
                       dict(kind='configuration-refused', creation='window-open')]
        self.change = lambda row: row.update(popup_events=['app report'])
        result = driver.one(self.start, self.version, self.table['cells'][-1],
                            'browser-window-popup-asks-webviewtag', 1, 100, lambda: 1)
        self.assertEqual(result['popup_events'], self.events[2:])

        result = driver.one(self.start, self.version, self.table['cells'][1],
                            'window-open-other-partition', 1, 100, lambda: 1)
        self.assertEqual(result['popup_events'], self.events[2:])

    def test_timeout(self):
        self.assertRaises(ValueError, driver.one, self.start, self.version, self.cell, self.slug, 2, 1, lambda: 1)
        self.assertFalse(self.calls)

    def test_all_launches(self):
        def change(row):
            if row['fixture'] in ('window-open-bridge', 'window-open-page'):
                row['claims']['its opener'] = dict(got=None, want='http://127.0.0.1:3456/page.html')
        self.change = change
        answers = driver.collect(self.table, verify.versions(), self.start)
        self.assertEqual(len(self.calls), 88)
        self.assertEqual(len(set(row[5]['token'] for row in self.calls)), 84)
        self.assertEqual(sorted(answers), ['28.3.3', '44.12.2'])
        self.assertEqual(len(answers[self.version][self.cell['class']]), 17)

    def test_root_and_child(self):
        cell = self.table['cells'][1]
        root = dict(kind='configuration-created', creation='browser-window', **{'class': cell['class']})
        child = dict(root, creation='window-open')
        self.assertTrue(driver.configured([root, child], cell))
        self.assertFalse(driver.configured([root], cell))
        self.assertFalse(driver.configured([child], cell))
        child['class'] = 'A2-no-preload'
        self.assertFalse(driver.configured([root, child], cell))
