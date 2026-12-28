# platform: Python 3 on the build host
# spec: electron/tests/stage2/fixtures/{a1,a2,a3}/preferences.js and common/checks.js
import plistlib
import sys
from pathlib import Path

tests = Path(__file__).resolve().parents[2] / 'electron' / 'tests'
sys.path[:0] = [str(tests.parent / 'content'), str(tests / 'stage2'), str(tests / 'content')]
import receiptlib as p
import run_fixtures
import test_slugs
import variant

loader, launcher = map(Path, sys.argv[1:])
required = run_fixtures.load('required-slugs.json')
files = variant.BASE.copy()
files['classes.json'] = test_slugs.filled(required, files['classes.json'])
content = p.Content(files)
for version in ('28.3.3', '44.12.2'):
    versions = run_fixtures.load('expected/%s.json' % version)['questions']['process']['notes']['versions']
    for name, app in [('A1-sandboxed', 'a1'), ('A2-no-preload', 'a2'), ('A3-webview-embedder', 'a3')]:
        contents = loader / 'cells' / version / (name + '.app') / 'Contents'
        assert contents.is_dir(), contents
        assert (contents / 'MacOS/z').read_bytes() == launcher.read_bytes()
        identifier = 'dev.mavergreen.test.cells.' + app
        assert plistlib.loads((contents / 'Info.plist').read_bytes())['CFBundleIdentifier'] == identifier
        payload = contents / 'Resources/app.asar'
        for tree in ('common', app):
            for source in (tests / 'stage2/fixtures' / tree).rglob('*'):
                if source.is_file():
                    assert (payload / source.relative_to(tests / 'stage2/fixtures' / tree)).read_bytes() == source.read_bytes(), source
        path = contents / 'Resources/drydock-electron'
        r = p.read_receipt((path / 'receipt.json').read_bytes(), (path / 'receipt.json.sha256').read_bytes(), content)
        p.check_configurations(r, content)
        assert r['input']['bundle']['identifier'] == identifier
        assert r['input']['electron']['version'] == version
        assert r['input']['electron']['node'] == versions['node']
        assert r['environment']['process.versions.chrome'] == versions['chrome']
        assert r['configurations']['app']['session_preloads']['value'] == (app != 'a2')
        expected = {('browser-window', name, partition, partition == 'asked', False) for partition in ('', 'asked', 'other')}
        expected.add(('window-open', 'A1-sandboxed' if app == 'a3' else name, '', False, True))
        if app != 'a3':
            expected.add(('window-open', name, 'other', False, True))
        got = set()
        for x in r['configurations']['creations']:
            values, handlers = x['values'], x['handlers']
            assert values['preload']['value'] == (None if app == 'a2' else 'app.asar/preload.js')
            assert values['webviewTag']['value'] == (x['class'] == 'A3-webview-embedder')
            got.add((x['kind'], x['class'], values['partition']['value'], handlers['permission']['value'], handlers['window_open']['value']))
        assert got == expected, (got, expected)
