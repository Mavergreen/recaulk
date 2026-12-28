# platform: Python 3 on the build host. The guest uses the compiled loader and core.
# spec: test_core.py, test_an_app_starts. Use the same test receipt and the frozen launcher.
import hashlib
import json
from pathlib import Path
import os
import shutil
import sys

import run
from test_acceptance import A1, A2, A3, WINDOW, recorded

sys.path.insert(0, os.path.join(run.TESTS, 'stage2'))
import fixture_files


out, launcher = sys.argv[1:]
fixture = run.Loader()
fixture.app = os.path.join(out, 'Some.app')
fixture.resources = os.path.join(fixture.app, 'Contents', 'Resources')
mac = os.path.join(fixture.app, 'Contents', 'MacOS')
app = os.path.join(fixture.resources, 'app.asar')
os.makedirs(mac)
os.makedirs(app)
shutil.copy(launcher, os.path.join(mac, 'z'))
fixture.write_app_info(CFBundleIdentifier=run.ID, LSBackgroundOnly=True)
fixture.receipt = fixture.of(run.t.PASEO, WINDOW)
fixture.write_receipt()
with open(os.path.join(app, 'package.json'), 'w') as f:
    json.dump({'name': 'some-app', 'productName': 'Some App', 'version': '4.5.6', 'main': 'main.js'}, f)
with open(os.path.join(app, 'main.js'), 'w') as f:
    f.write("""require('fs').appendFileSync(__dirname + '/markers', 'began\\n');
const { app } = require('electron');
app.whenReady().then(() => {
  require('fs').appendFileSync(__dirname + '/markers', 'ready\\n');
  app.quit();
});
""")

for who in ('a', 'b', 'named'):
    fixture.app = os.path.join(out, who + '.app')
    shutil.copytree(os.path.join(out, 'Some.app'), fixture.app)
    fixture.resources = os.path.join(fixture.app, 'Contents', 'Resources')
    fixture.write_app_info(CFBundleIdentifier='dev.mavergreen.test.store.' + who, LSBackgroundOnly=True)
    creations = [recorded(preload='app.asar/preload.js')]
    if who == 'named':
        creations.extend(recorded(preload='app.asar/preload.js', partition='persist:' + name)
                         for name in ('one', 'ONE', 'two'))
    fixture.receipt = fixture.of(run.t.PASEO, *creations)
    if who == 'named':
        fixture.receipt['input']['bundle'].update(identifier='dev.mavergreen.test.store.named', executable='z')
        exe, = [row for row in fixture.receipt['files']['outputs'] if row['path'] == 'Contents/MacOS/Sample']
        exe.update(path='Contents/MacOS/z', sha256=hashlib.sha256(Path(launcher).read_bytes()).hexdigest())
    fixture.write_receipt()
    payload = os.path.join(fixture.resources, 'app.asar')
    script = 'named-stores.js' if who == 'named' else 'store-app.js'
    shutil.copy(os.path.join(os.path.dirname(__file__), script), os.path.join(payload, 'main.js'))
    with open(os.path.join(payload, 'preload.js'), 'w') as f:
        f.write("'use strict';\n")


def cell_receipt(version, cls, identifier):
    app = dict(run.t.no_app(version), session_preloads=cls != A2)
    record = run.receipts.record
    defaults = run.p.d.effective(run.p.CONTENT.table, version, {}, app=app)

    def creation(kind, partition):
        popup = kind == 'window-open'
        # A3's plain popup is A1. The request for webviewTag has no admissible popup record.
        name = A1 if popup and cls == A3 else cls
        explicit = dict(allowRunningInsecureContent=False, contextIsolation=True, nodeIntegration=False,
                        nodeIntegrationInSubFrames=False, nodeIntegrationInWorker=False, sandbox=True,
                        webSecurity=True, webviewTag=name == A3)
        if partition:
            explicit['partition'] = partition
        if name != A2:
            explicit['preload'] = 'app.asar/preload.js'
        values = {x['name']: dict(provenance='default(%s)' % version, value=defaults[x['name']])
                  for x in run.p.CONTENT.files['preferences.json']['preferences']
                  if x['class'] != 'inert' and x['name'] in defaults and x['name'] != 'session'}
        values['partition']['value'] = ''
        values.update({k: record(v) for k, v in explicit.items()})
        handlers = dict(permission=record(partition == 'asked'), navigation=record(False), window_open=record(popup))
        return {'class': name, 'kind': kind, 'handlers': handlers, 'values': values}

    creations = [creation('browser-window', part) for part in ('', 'asked', 'other')]
    creations.append(creation('window-open', ''))
    if cls != A3:
        creations.append(creation('window-open', 'other'))
    r = run.receipts.whole(version, {k: record(v) for k, v in app.items()}, creations)
    r['input']['bundle'].update(identifier=identifier, executable='z', version='1.0.0')
    # Synthetic inputs, with the original engine versions from the recorded process question.
    versions = fixture_files.load('expected/%s.json' % version)['questions']['process']['notes']['versions']
    r['input'].update(archives=[], slices=[])
    r['input']['electron']['evidence'][0]['text'] = 'CFBundleVersion ' + version
    r['input']['electron']['node'] = versions['node']
    r['environment']['process.versions.chrome'] = versions['chrome']
    launcher_output = next(x for x in r['files']['outputs'] if x['state'] == 'replaced')
    outputs = []
    for path in sorted(Path(fixture.app).rglob('*')):
        if path.is_file():
            name = str(path.relative_to(fixture.app))
            output = launcher_output if name == 'Contents/MacOS/z' else dict(state='copied', mode='0644')
            outputs.append(dict(output, path=name, sha256=hashlib.sha256(path.read_bytes()).hexdigest()))
    r['files']['outputs'] = outputs
    return r


apps = {cell['class']: cell['app'] for cell in fixture_files.load('required-slugs.json')['cells']}
for version in ('28.3.3', '44.12.2'):
    for cls, who in apps.items():
        fixture.app = os.path.join(out, 'cells', version, cls + '.app')
        fixture.resources = os.path.join(fixture.app, 'Contents', 'Resources')
        mac = os.path.join(fixture.app, 'Contents', 'MacOS')
        os.makedirs(mac)
        shutil.copy(launcher, os.path.join(mac, 'z'))
        identifier = 'dev.mavergreen.test.cells.' + who
        fixture.write_app_info(CFBundleIdentifier=identifier, LSBackgroundOnly=True)
        fixture_files.stage(who, os.path.join(fixture.resources, 'app.asar'))
        fixture.receipt = cell_receipt(version, cls, identifier)
        fixture.write_receipt()
