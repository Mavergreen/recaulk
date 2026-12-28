# platform: Python 3 on the build host. The guest uses the compiled loader and core.
# spec: test_core.py, test_an_app_starts. Use the same test receipt and the frozen launcher.
import json
import os
import shutil
import sys

import run
from test_acceptance import WINDOW

out, launcher = sys.argv[1:]
fixture = run.Loader()
fixture.app = os.path.join(out, 'Some.app')
fixture.resources = os.path.join(fixture.app, 'Contents', 'Resources')
mac = os.path.join(fixture.app, 'Contents', 'MacOS')
app = os.path.join(fixture.resources, 'app.asar')
os.makedirs(mac)
os.makedirs(app)
shutil.copy(launcher, os.path.join(mac, 'z'))
fixture.write_info(CFBundleIdentifier=run.ID, LSBackgroundOnly=True)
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
