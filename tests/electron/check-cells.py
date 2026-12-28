# platform: Python 3 on the build host
# spec: electron/tests/stage2/fixtures/{a1,a2,a3}/preferences.js and common/checks.js
import copy
import plistlib
import sys
from pathlib import Path

tests = Path(__file__).resolve().parents[2] / 'electron' / 'tests'
sys.path[:0] = [str(tests.parent / 'content'), str(tests / 'stage2'), str(tests / 'content')]
import receiptlib as p
import fixture_files
import variant

loader, launcher = map(Path, sys.argv[1:])
# The loader reads the real bundle, even for a link to its executable.
def check_setting(contents):
    info = plistlib.loads((contents / 'Info.plist').read_bytes())
    settings = info.get('AquaWebKitSDKAlignedBehaviors')
    assert isinstance(settings, dict) and settings.get('BlockOrUpgradeMixedContent') is True, contents
    return info


for app in ('Some', 'a', 'b', 'named'):
    check_setting(loader / (app + '.app') / 'Contents')

required = fixture_files.load('required-slugs.json')
files = variant.BASE.copy()
files['classes.json'] = fixture_files.filled(required, files['classes.json'])
content = p.Content(files)
for version in ('28.3.3', '44.12.2'):
    versions = fixture_files.load('expected/%s.json' % version)['questions']['process']['notes']['versions']
    for name, app in [('A1-sandboxed', 'a1'), ('A2-no-preload', 'a2'), ('A3-webview-embedder', 'a3')]:
        contents = loader / 'cells' / version / (name + '.app') / 'Contents'
        assert contents.is_dir(), contents
        assert (contents / 'MacOS/z').read_bytes() == launcher.read_bytes()
        identifier = 'dev.mavergreen.test.cells.' + app
        assert check_setting(contents)['CFBundleIdentifier'] == identifier
        payload = contents / 'Resources/app.asar'
        sources = {}
        for tree in ('common', app):
            folder = tests / 'stage2/fixtures' / tree
            for source in folder.rglob('*'):
                if source.is_file():
                    sources[source.relative_to(folder)] = source
        packaged = {path.relative_to(payload) for path in payload.rglob('*') if path.is_file()}
        assert packaged == set(sources), (payload, packaged ^ set(sources))
        for relative, source in sources.items():
            assert (payload / relative).read_bytes() == source.read_bytes(), source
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

# Only the named-store test runtime admits persistent partitions.
named = copy.deepcopy(files)
for cls in named['classes.json']['classes']:
    if cls['id'] == 'A1-sandboxed':
        cls['partition']['allowed'].append('persist')
named_content = p.Content(named)
where = loader / 'named.app/Contents/Resources/drydock-electron'
receipt = p.read_receipt((where / 'receipt.json').read_bytes(), (where / 'receipt.json.sha256').read_bytes(), named_content)
p.check_configurations(receipt, named_content)
assert receipt['input']['bundle']['identifier'] == 'dev.mavergreen.test.store.named'
assert receipt['input']['bundle']['executable'] == 'z'
creations = receipt['configurations']['creations']
assert len(creations) == 4 and all(x['class'] == 'A1-sandboxed' and x['kind'] == 'browser-window' for x in creations)
assert {x['values']['partition']['value'] for x in creations} == {'', 'persist:one', 'persist:ONE', 'persist:two'}
