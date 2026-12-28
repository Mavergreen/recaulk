# platform: Python 2.7 and 3. Synthetic reports, no app process.
# spec: Run C cross-app, relaunch and content revision controls
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


def sample():
    import final_loader
    pin = sorted(final_loader.reviewed())[0]
    tokens = {'a': 'a' * 32, 'b': 'b' * 32}
    report = {'tokens': tokens}
    for who in ('a', 'b'):
        for phase, revision in [('write', 1), ('read', 1), ('upgrade', 2)]:
            values = {who: tokens[who], 'b' if who == 'a' else 'a': None}
            report[who + '-' + phase] = dict(bundle='dev.mavergreen.test.store.' + who, content=revision,
                receipt=who * 64, sha256=pin, port=8123, origin="http://127.0.0.1:8123", exit=0, cookie=values.copy(), storage=values.copy())
    return report


class Isolation(unittest.TestCase):
    def test_rows_need_raw_observations(self):
        import verify_final
        self.assertEqual(verify_final.measurement('cross-app-forward', {
            'own-cookie': True, 'own-storage': True, 'other-cookie': False, 'other-storage': False}), 'INCOMPLETE')

    def test_controls(self):
        import final_apps
        for name in ('cross-app-forward', 'cross-app-reverse', 'relaunch', 'compatibility-bump'):
            self.assertEqual(final_apps.judge(name, sample()), 'PASS')
            self.assertEqual(final_apps.judge(name, None), 'INCOMPLETE')
        for key, wrong in [('content', 1), ('receipt', 'f' * 64), ('exit', False), ('port', 8124),
                           ('origin', 'http://localhost:8123'),
                           ('bundle', 'dev.mavergreen.test.store.b'), ('sha256', 'xyz')]:
            x = sample()
            x['a-upgrade'][key] = wrong
            self.assertEqual(final_apps.judge('compatibility-bump', x), 'INCOMPLETE')
        x = sample()
        x['tokens']['b'] = x['tokens']['a']
        self.assertEqual(final_apps.judge('cross-app-forward', x), 'INCOMPLETE')
        for key in ('cookie', 'storage'):
            x = sample()
            x['a-write'][key]['a'] = None
            x['a-read'][key]['a'] = None
            self.assertEqual(final_apps.judge('relaunch', x), 'INCOMPLETE')

    def test_first_read_also_counts(self):
        import final_apps
        for key in ('cookie', 'storage'):
            x = sample()
            x['b-write'][key]['a'] = x['tokens']['a']
            self.assertEqual(final_apps.judge('cross-app-forward', x), 'FAIL')
            x = sample()
            del x['b-write'][key]['a']
            self.assertEqual(final_apps.judge('cross-app-forward', x), 'INCOMPLETE')
            x = sample()
            x['b-read'][key]['a'] = x['tokens']['a']
            del x['b-read'][key]['b']
            self.assertEqual(final_apps.judge('cross-app-forward', x), 'FAIL')

    def test_leaks_and_lost_writes(self):
        import final_apps
        for who, other, direction in [('a', 'b', 'reverse'), ('b', 'a', 'forward')]:
            for key in ('cookie', 'storage'):
                for phase in ('read', 'upgrade'):
                    x = sample()
                    x[who + '-' + phase][key][other] = x['tokens'][other]
                    self.assertEqual(final_apps.judge('cross-app-' + direction, x), 'FAIL')
                    x = sample()
                    x[who + '-' + phase][key][who] = None
                    self.assertEqual(final_apps.judge('relaunch' if phase == 'read' else 'compatibility-bump', x), 'FAIL')
        x = sample()
        x['b-read']['cookie']['a'] = x['tokens']['a']
        del x['a-upgrade']
        self.assertEqual(final_apps.judge('cross-app-forward', x), 'FAIL')

    def test_driver_keeps_bundles_and_origin_across_upgrades(self):
        import final_apps
        calls = []
        def measure(who, phase, token):
            calls.append((who, phase, token))
            if (who, phase) == ('a', 'upgrade'):
                raise IOError('no response')
            return sample()[who + '-' + phase]
        result = final_apps.launches(measure)
        self.assertNotIn('a-upgrade', result)
        self.assertIn('b-upgrade', result)
        self.assertEqual(calls[:2], [('a', 'write', result['tokens']['a']), ('b', 'write', result['tokens']['b'])])
        self.assertNotEqual(calls[0][2], calls[1][2])
        self.assertEqual(calls[2:], [(who, phase, None) for phase in ('read', 'upgrade') for who in ('a', 'b')])
