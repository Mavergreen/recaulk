# platform: Python 2.7 and 3, synthetic reports only
# spec: final_stores.py -- evidence of simultaneous access, relaunch, case aliases and selective clearing
import errno
import json
import shutil
import tempfile
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import final_stores as stores


def sample():
    def seen(tag):
        return dict.fromkeys(('cookie', 'local_storage', 'indexed_db', 'caches', 'service_worker'), tag)

    def all_three(one, two, default='default'):
        return {'one': seen(one), 'ONE': seen(one), 'two': seen(two), 'default': seen(default)}

    return {'seed': {'before': all_three('absent', 'absent', 'absent'), 'written': all_three('first', 'second')},
            'hold': {'before': seen('first'), 'written': seen('changed-one')},
            'peer': {'before': seen('second'), 'shared': seen('first'), 'written': seen('changed-two')},
            'clear': {'before': all_three('changed-one', 'changed-two'), 'cleared': all_three('absent', 'changed-two')},
            'again': all_three('absent', 'changed-two'),
            'overlap': {'holder': 42, 'peer': 43, 'ready': True, 'alive_after_peer': True}}


def converted():
    import final_loader
    return {'data': sample(), 'launcher': sorted(final_loader.reviewed())[0],
            'launches': [{'receipt': 'd' * 64, 'content': 2} for _ in range(5)],
            'identified': 5, 'windows': 15,
            'instances': {'hold': {'pid': 6, 'other': 7}, 'peer': {'pid': 7, 'other': 6}}}


class Converted(unittest.TestCase):
    def test_changing_library_retries_cleanup_without_relaunch(self):
        self.measure_cleanup(False)

    def test_cleanup_cannot_mask_a_launch_error(self):
        self.assertRaises(ValueError, self.measure_cleanup, True)

    def measure_cleanup(self, fail):
        import final_loader as loader
        root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, root)
        os.makedirs(os.path.join(root, 'loader', 'named.app'))
        removed, launches = [], []
        original = loader.rmtree

        def race(home):
            removed.append(home)
            if fail:
                raise OSError(errno.EACCES, 'cannot clean up', home)
            if len(removed) == 1:
                raise OSError(errno.ENOTEMPTY, 'late writer', os.path.join(home, 'Library'))
            original(home)

        def launch(folder, start):
            launches.append(folder)
            if fail:
                raise ValueError('bad launch')
            return sample()

        saved = loader.HERE, loader.check_location, loader.install_runtime, loader.lines
        try:
            loader.HERE = root
            loader.check_location = lambda: None
            loader.install_runtime = lambda home, name: None
            loader.lines = lambda path: []
            loader.rmtree = race
            report = stores.measure(1234, launch)
        finally:
            loader.rmtree = original
            loader.HERE, loader.check_location, loader.install_runtime, loader.lines = saved
            for home in set(removed):
                if os.path.isdir(home):
                    original(home)
        self.assertEqual(len(launches), 1)
        self.assertEqual(removed, [os.path.dirname(launches[0])] * 2)
        self.assertEqual(report['data'], sample())
        self.assertEqual(stores.converted(report), 'INCOMPLETE')

    def test_engine_alone_cannot_establish_converted_stores(self):
        self.assertEqual(stores.converted(sample()), 'INCOMPLETE')
        self.assertEqual(stores.converted(converted()), 'PASS')
        for key in converted():
            result = converted()
            del result[key]
            self.assertEqual(stores.converted(result), 'INCOMPLETE', key)

    def test_both_instances_and_the_same_receipt_are_required(self):
        for key, value in [('pid', True), ('pid', 6), ('other', 7), ('other', None)]:
            result = converted()
            result['instances']['peer'][key] = value
            self.assertEqual(stores.converted(result), 'INCOMPLETE')
        for key, value in [('receipt', 'e' * 64), ('content', 1)]:
            result = converted()
            result['launches'][2][key] = value
            self.assertEqual(stores.converted(result), 'INCOMPLETE')
        for key, value in [('launcher', 'a' * 64), ('identified', 4), ('windows', 14)]:
            result = converted()
            result[key] = value
            self.assertEqual(stores.converted(result), 'INCOMPLETE')

    def test_wrong_read_survives_an_incomplete_launch_record(self):
        result = converted()
        result['data']['again']['two']['cookie'] = 'first'
        result['launches'].pop()
        self.assertEqual(stores.converted(result), 'FAIL')


class Stores(unittest.TestCase):
    def test_driver_overlaps_and_reads_only_successful_launches(self):
        import run_final
        folder = tempfile.mkdtemp()
        phases = []
        expected = sample()

        class Child(object):
            def __init__(self, phase):
                self.phase = phase
                phases.append(phase)
                self.pid = 42 if phase == 'hold' else 43
                if phase == 'hold':
                    open(os.path.join(folder, 'ready'), 'w').close()
                with open(os.path.join(folder, phase), 'w') as f:
                    json.dump(expected[phase], f)

            def poll(self):
                return None

            def wait(self):
                if self.phase == 'hold' and not os.path.isfile(os.path.join(folder, 'resume')):
                    raise AssertionError('holder never released')
                return 2 if self.phase == 'clear' else 0

        try:
            got = run_final.storage_launches(folder, Child)
            self.assertEqual(phases, ['seed', 'hold', 'peer', 'clear'])
            del expected['clear'], expected['again']
            self.assertEqual(got, expected)
            self.assertEqual(stores.judge(got), 'INCOMPLETE')
        finally:
            shutil.rmtree(folder)

    def test_holder_never_ready(self):
        import run_final
        folder = tempfile.mkdtemp()
        phases = []

        class Child(object):
            def __init__(self, phase):
                phases.append(phase)
                self.phase = phase
                if phase == 'seed':
                    with open(os.path.join(folder, phase), 'w') as f:
                        json.dump(sample()['seed'], f)

            def poll(self):
                return None

            def wait(self):
                return 0 if self.phase == 'seed' else 2

        previous = run_final.time
        ticks = iter((0, 46))

        class Clock(object):
            @staticmethod
            def time():
                return next(ticks)

        try:
            run_final.time = Clock()
            got = run_final.storage_launches(folder, Child)
            self.assertEqual(phases, ['seed', 'hold'])
            self.assertTrue(os.path.exists(os.path.join(folder, 'resume')))
            self.assertEqual(got, {'seed': sample()['seed']})
            self.assertEqual(stores.judge(got), 'INCOMPLETE')
        finally:
            run_final.time = previous
            shutil.rmtree(folder)

    def test_observations(self):
        self.assertEqual(stores.judge(sample()), 'PASS')
        for phase in sample():
            x = sample()
            del x[phase]
            self.assertEqual(stores.judge(x), 'INCOMPLETE')
        for bad in (None, 'PASS', [], {}, False):
            self.assertEqual(stores.judge(bad), 'INCOMPLETE')

    def test_missing_controls(self):
        for field, value in [('holder', True), ('peer', 42), ('ready', 1), ('alive_after_peer', False)]:
            x = sample()
            x['overlap'][field] = value
            self.assertEqual(stores.judge(x), 'INCOMPLETE')
        for bad in (None, 'unavailable', 'error: Timeout', 1):
            x = sample()
            x['seed']['written']['one']['cookie'] = bad
            self.assertEqual(stores.judge(x), 'INCOMPLETE')
        x = sample()
        x['seed']['written']['one']['cookie'] = 'absent'
        self.assertEqual(stores.judge(x), 'INCOMPLETE')

    def test_unobserved_writes(self):
        x = sample()
        del x['peer']
        for row in [x['clear']['before'], x['clear']['cleared'], x['again']]:
            row['two']['cookie'] = 'second'
        self.assertEqual(stores.judge(x), 'INCOMPLETE')
        x['again']['default']['cookie'] = 'second'
        self.assertEqual(stores.judge(x), 'FAIL')
        x = sample()
        del x['clear']
        x['again']['one']['cookie'] = 'changed-one'
        self.assertEqual(stores.judge(x), 'INCOMPLETE')

    def test_damage_or_leakage(self):
        for kind in sample()['again']['one']:
            for phase, name, tag in [('again', 'two', 'absent'), ('again', 'ONE', 'changed-one'),
                                     ('again', 'default', 'changed-two'), ('again', 'one', 'changed-two')]:
                x = sample()
                x[phase][name][kind] = tag
                self.assertEqual(stores.judge(x), 'FAIL')
        x = sample()
        x['peer']['before']['local_storage'] = 'first'
        self.assertEqual(stores.judge(x), 'FAIL')
        del x['again']
        self.assertEqual(stores.judge(x), 'FAIL')


if __name__ == '__main__':
    unittest.main()
