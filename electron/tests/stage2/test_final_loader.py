# platform: Python 2.7 and 3. Only the disposable guest runs the executable.
# spec: Run C, stage2-final. An app's first statement writes a marker even before app.ready.
import os
import plistlib
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


def sample():
    import final_loader
    digest = sorted(final_loader.reviewed())[0]
    refusal = ('AquaWebKitSDKAlignedBehaviors.BlockOrUpgradeMixedContent: '
               'expected Boolean true in Info.plist')
    return {'missing-behaviors': dict(sha256=digest, exit=78, events=[], markers=[], dialogs=[refusal]),
            'false-mixed-content': dict(sha256=digest, exit=78, events=[], markers=[], dialogs=[refusal]),
            'valid': {'sha256': digest, 'exit': 0, 'events': ['launched'], 'markers': ['began', 'ready'], 'dialogs': []},
            'missing': {'sha256': digest, 'exit': 78, 'events': [], 'markers': [], 'dialogs': ["the app's receipt: file: receipt.json: absent"]},
            'invalid': {'sha256': digest, 'exit': 78, 'events': [], 'markers': [], 'dialogs': ["the app's receipt: file: receipt.json.sha256 is not the hash of receipt.json"]}}


class Launcher(unittest.TestCase):
    def test_permission_windows_only_for_the_named_fixture(self):
        import final_loader as loader
        arg = 'fixture=browser-window-permission'
        self.assertEqual(loader.guest_options('', False, [arg])['LOADER_TEST_GUEST_WINDOWS'], '1')
        self.assertEqual(loader.guest_options('', False, [arg + '-other']), {})
        for args in ([arg, arg], [arg, 'fixture=other'], [arg, 'fixture=browser-window-insecure-content']):
            self.assertRaises(ValueError, loader.guest_options, '', False, args)
        self.assertRaises(ValueError, loader.guest_options, '', True, [arg])

    def test_pin_is_only_for_the_insecure_content_launch(self):
        import final_loader as loader
        home = tempfile.mkdtemp()
        try:
            args = ['fixture=browser-window-insecure-content']
            self.assertEqual(loader.guest_options(home, False, []), {})
            self.assertEqual(loader.guest_options(home, False, ['fixture=window-open-page']), {})
            self.assertNotIn('LOADER_TEST_GUEST_CERT', loader.guest_options(home, True, []))
            self.assertRaises(IOError, loader.guest_options, home, False, args)
            os.mkdir(os.path.join(home, 'scratch'))
            with open(os.path.join(home, 'scratch', 'cert.pem'), 'w') as f:
                f.write('-----BEGIN CERTIFICATE-----\nAQID\n-----END CERTIFICATE-----\n')
            env = loader.guest_options(home, False, args)
            self.assertEqual(env['LOADER_TEST_GUEST_CERT'], 'AQID')
            self.assertEqual(env['RECAULK_DISPOSABLE_GUEST'], '1')
            self.assertNotIn('LOADER_TEST_GUEST_STORES', env)
            self.assertRaises(ValueError, loader.guest_options, home, True, args)
        finally:
            shutil.rmtree(home)

    def test_real_evidence_required(self):
        import verify_final
        def check(report):
            return verify_final.measurement('bad-receipts', report)
        self.assertEqual(check({'launcher': True, 'started': True}), 'INCOMPLETE')
        self.assertEqual(check(sample()), 'PASS')
        for name in ('valid', 'missing', 'invalid'):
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
            self.assertEqual(final_loader.judge(x, 'bad-receipts'), 'INCOMPLETE')
        x = sample()
        x['invalid']['events'] = ['launched']
        self.assertEqual(final_loader.judge(x, 'bad-receipts'), 'FAIL')
        x = sample()
        x['missing']['dialogs'] = x['invalid']['dialogs']
        self.assertEqual(final_loader.judge(x, 'bad-receipts'), 'FAIL')

    def test_an_interrupted_log_cannot_hide_execution(self):
        import final_loader
        x = sample()
        log = ['{"event":{"kind":"launched"}}', '{"event":']
        x['invalid']['events'] = final_loader.events(log)
        self.assertEqual(final_loader.judge(x, 'bad-receipts'), 'FAIL')
        x['invalid']['events'] = final_loader.events(log[1:])
        self.assertEqual(final_loader.judge(x, 'bad-receipts'), 'INCOMPLETE')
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
        with open(os.path.join(app, 'Contents', 'Info.plist'), 'wb') as target:
            target.write(b'<plist version="1.0"><dict><key>CFBundleExecutable</key><string>z</string>'
                         b'<key>AquaWebKitSDKAlignedBehaviors</key><dict>'
                         b'<key>BlockOrUpgradeMixedContent</key><true/></dict></dict></plist>')
        seen = []
        copies = set()
        def start(bundle, limit=60):
            copies.add(bundle)
            with open(os.path.join(bundle, 'Contents', 'Info.plist'), 'rb') as source:
                info = plistlib.load(source) if hasattr(plistlib, 'load') else plistlib.readPlist(source)
            self.assertEqual(info['CFBundleExecutable'], 'z')
            path = os.path.join(bundle, 'Contents', 'Resources', 'drydock-electron')
            if not os.path.exists(path):
                name = 'missing'
            else:
                with open(os.path.join(path, 'receipt.json.sha256')) as source:
                    digest = source.read().strip()
                if digest == '0' * 64:
                    name = 'invalid'
                else:
                    self.assertEqual(digest, '1' * 64)
                    with open(os.path.join(path, 'receipt.json')) as source:
                        self.assertEqual(source.read(), '{}')
                    if 'AquaWebKitSDKAlignedBehaviors' not in info:
                        name = 'missing-behaviors'
                    else:
                        flag = info['AquaWebKitSDKAlignedBehaviors']['BlockOrUpgradeMixedContent']
                        self.assertIs(type(flag), bool)
                        name = 'valid' if flag else 'false-mixed-content'
            self.assertEqual(limit, 60 if name == 'valid' else 15)
            seen.append(name)
            return sample()[name]
        self.assertEqual(final_loader.launches(app, start), sample())
        self.assertEqual(len(copies), 5)
        self.assertEqual(sorted(seen), sorted(sample()))
        self.assertTrue(os.path.isfile(os.path.join(data, 'receipt.json')))

        def interrupted(bundle, limit):
            row = start(bundle, limit)
            if seen[-1] == 'invalid':
                raise IOError('setup failed')
            if seen[-1] == 'missing':
                row['markers'] = ['began']
            return row
        got = final_loader.launches(app, interrupted)
        self.assertEqual(final_loader.judge(got, 'bad-receipts'), 'FAIL')
        self.assertNotIn('invalid', got)

        with open(os.path.join(app, 'Contents', 'Info.plist'), 'wb') as target:
            target.write(b'<plist>')
        got = final_loader.launches(app, lambda bundle, limit: {'markers': ['began']})
        self.assertEqual(final_loader.judge(got, 'bad-receipts'), 'FAIL')
        self.assertEqual(final_loader.judge(got, 'mixed-content-setting'), 'INCOMPLETE')
