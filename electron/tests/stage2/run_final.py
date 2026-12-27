# platform: Python 2.7 in the fresh user's disposable guest session
# spec: verify_final.py -- write raw evidence, with the inventory the run used.
from __future__ import print_function
import json
import os
import pwd
import subprocess
import sys

import verify_final as verify

ROOT = os.path.dirname(verify.HERE)
LIMITS = {'download_race': 265, 'window_race': 685, 'main_process': 125,
          'engine': 265, 'engine-wk': 265, 'host': 65, 'wk_bridge': 600}


def collect(run):
    units = {}
    for name in verify.final_units.PROGRAMS:
        status, lines = run(name)
        lines = [line.strip() for line in lines if line.strip().startswith(('UNIT ', 'CASE ', 'engine, answering '))]
        if status and not any(line.startswith('UNIT %s NOTRUN' % name) for line in lines):
            lines.append('UNIT %s FAIL exit %d' % (name, status))
        units[name] = lines
    return units


def unit(name):
    folder = os.path.join(ROOT, 'unit')
    cmd = [sys.executable, os.path.join(ROOT, 'baseline', 'bound.py'), str(LIMITS[name]),
           'sh', os.path.join(folder, 'run-unit.sh'), folder, name]
    child = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             env=dict(os.environ, RECAULK_DISPOSABLE_GUEST='1'))
    lines = child.communicate()[0].decode('utf-8', 'replace').splitlines()
    for line in lines:
        print(line.encode('ascii', 'backslashreplace').decode('ascii'))
    if name == 'wk_bridge':
        for line in lines:
            if line.strip().startswith('BRIDGE-WEBKIT '):
                emit('webkit', json.loads(line.strip().split(' ', 1)[1]))
            if line.strip().startswith('BRIDGE-CLOSED '):
                emit('closed-views', json.loads(line.strip().split(' ', 1)[1]))
    return child.returncode, lines


def emit(name, value):
    for line in verify.report(name, value):
        print(line)
    sys.stdout.flush()


def main():
    marker = '/usr/local/sbin/guest-macosx-shutdown'
    if (os.environ.get('RECAULK_ELECTRON_PROBES') != 'true' or not os.access(marker, os.X_OK)
            or pwd.getpwuid(os.getuid()).pw_name != 'freshprobe'):
        sys.exit('stage2-final: INCOMPLETE requires the disposable guest and its fresh user')
    emit('blocks', verify.final_verdict.ALLOWED)
    emit('units', collect(unit))


if __name__ == '__main__':
    main()
