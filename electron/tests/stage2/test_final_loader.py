# platform: Python 2.7 and 3. Only the disposable guest runs the executable.
# spec: Run C, stage2-final. An app's first statement writes a marker even before app.ready.
import os
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


def sample():
    import final_loader
    digest = sorted(final_loader.reviewed())[0]
    return {'valid': {'sha256': digest, 'exit': 0, 'events': ['launched'], 'markers': ['began', 'ready'], 'dialogs': []},
            'missing': {'sha256': digest, 'exit': 78, 'events': [], 'markers': [], 'dialogs': ["the app's receipt: file: receipt.json: absent"]},
            'invalid': {'sha256': digest, 'exit': 78, 'events': [], 'markers': [], 'dialogs': ["the app's receipt: file: receipt.json.sha256 is not the hash of receipt.json"]}}


class Launcher(unittest.TestCase):
    def test_real_evidence_required(self):
        import verify_final
        def check(report):
            return verify_final.measurement('bad-receipts', report)
        self.assertEqual(check({'launcher': True, 'started': True}), 'INCOMPLETE')
        self.assertEqual(check(sample()), 'PASS')
        for name in sample():
            x = sample()
            del x[name]
            self.assertEqual(check(x), 'INCOMPLETE')
            for bad in (None, False, 70, 71, 72, 73, 124, 139):
                x = sample()
                x[name]['exit'] = bad
                self.assertEqual(check(x), 'INCOMPLETE')
        x = sample()
        x['valid']['markers'] = []
        self.assertEqual(check(x), 'INCOMPLETE')
        for name in ('missing', 'invalid'):
            x = sample()
            x[name]['dialogs'] = ['unrelated']
            self.assertEqual(check(x), 'FAIL')
            x = sample()
            x[name]['markers'] = ['began']
            del x['valid']
            self.assertEqual(check(x), 'FAIL')

    def test_control_and_receipt_refusal_are_observed(self):
        import final_loader
        for key, value in [('events', []), ('sha256', '0' * 64)]:
            x = sample()
            x['valid'][key] = value
            self.assertEqual(final_loader.judge(x), 'INCOMPLETE')
            self.assertEqual(final_loader.judge(x, negative=True), 'INCOMPLETE')
        x = sample()
        x['invalid']['events'] = ['launched']
        self.assertEqual(final_loader.judge(x, negative=True), 'FAIL')
        x = sample()
        x['missing']['dialogs'] = x['invalid']['dialogs']
        self.assertEqual(final_loader.judge(x, negative=True), 'FAIL')

    def test_an_interrupted_log_cannot_hide_execution(self):
        import final_loader
        x = sample()
        log = ['{"event":{"kind":"launched"}}', '{"event":']
        x['invalid']['events'] = final_loader.events(log)
        self.assertEqual(final_loader.judge(x, negative=True), 'FAIL')
        x['invalid']['events'] = final_loader.events(log[1:])
        self.assertEqual(final_loader.judge(x, negative=True), 'INCOMPLETE')
        x = sample()
        x['valid']['events'] = final_loader.events(log)
        self.assertEqual(final_loader.judge(x), 'INCOMPLETE')

    def test_each_launch_gets_a_fresh_copy(self):
        import final_loader
        folder = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, folder)
        app = os.path.join(folder, 'Some.app')
        data = os.path.join(app, 'Contents', 'Resources', 'drydock-electron')
        os.makedirs(data)
        for name, text in [('receipt.json', '{}'), ('receipt.json.sha256', '1' * 64)]:
            with open(os.path.join(data, name), 'w') as f:
                f.write(text)
        seen = []
        def start(bundle):
            path = os.path.join(bundle, 'Contents', 'Resources', 'drydock-electron')
            if not os.path.exists(path):
                name = 'missing'
            else:
                with open(os.path.join(path, 'receipt.json.sha256')) as source:
                    name = 'invalid' if source.read().strip() == '0' * 64 else 'valid'
            seen.append(name)
            return sample()[name]
        self.assertEqual(final_loader.launches(app, start), sample())
        self.assertEqual(sorted(seen), sorted(sample()))
        self.assertTrue(os.path.isfile(os.path.join(data, 'receipt.json')))

        def interrupted(bundle):
            row = start(bundle)
            if seen[-1] == 'invalid':
                raise IOError('setup failed')
            if seen[-1] == 'missing':
                row['markers'] = ['began']
            return row
        got = final_loader.launches(app, interrupted)
        self.assertEqual(final_loader.judge(got, negative=True), 'FAIL')
        self.assertNotIn('invalid', got)
