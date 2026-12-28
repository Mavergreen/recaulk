# platform: Python 2.7 in the fresh user's disposable guest session
# spec: verify_final.py -- write raw evidence, with the inventory the run used.
from __future__ import print_function
import json
import os
import pwd
import subprocess
import sys
import tempfile
import threading
import time
import shutil

import verify_final as verify
import final_fixtures
from guest_log import write_line

ROOT = os.path.dirname(verify.HERE)
LIMITS = {'download_race': 265, 'window_race': 685, 'main_process': 125,
          'engine': 265, 'engine-wk': 265, 'host': 65, 'wk_bridge': 600}


def collect(run):
    units = {}
    for name in verify.final_units.PROGRAMS:
        status, lines = run(name)
        lines = [line.strip() for line in lines if line.strip().startswith(('UNIT ', 'CASE ', 'engine, answering '))]
        # bound.py uses 124 for timeout and 128 + signal for interruption.
        # run-unit.sh can also report the inner program's signal in its summary.
        for i, line in enumerate(lines):
            parts = line.split(',', 1)[0].split()
            if parts[:4] != ['UNIT', name, 'FAIL', 'exit']:
                continue
            exits = [parts[j + 1] for j in range(3, len(parts) - 1) if parts[j] == 'exit']
            if exits and all(code.isdigit() and 129 <= int(code) <= 255 for code in exits):
                lines[i] = line.replace(' FAIL exit ', ' NOTRUN interrupted exit ', 1)
        if status < 0 or status == 124 or status >= 129:
            lines.append('UNIT %s NOTRUN interrupted exit %d' % (name, status))
        elif status and not any(line.startswith('UNIT %s NOTRUN' % name) for line in lines):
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
        write_line(line)
    if name == 'wk_bridge':
        for name, value in bridge_reports(lines):
            emit(name, value)
    return child.returncode, lines


def bridge_reports(lines):
    # Forward every marker separately. The verifier retains failures beside duplicates.
    markers = {'BRIDGE-WEBKIT': 'webkit', 'BRIDGE-CLOSED': 'closed-views'}
    for line in lines:
        parts = line.split(None, 1)
        if not parts or parts[0] not in markers:
            continue
        value = None
        if len(parts) == 2:
            try:
                value = verify.decode(parts[1])
            except (ValueError, RuntimeError, OverflowError):
                pass
        yield markers[parts[0]], value


def emit(name, value):
    for line in verify.report(name, value):
        write_line(line)


def storage_launches(folder, start):
    # Every engine has its own alarm. A failed launch must not lend a report to a later one.
    evidence = {}

    def collect_phase(phase, child):
        status = child.wait()
        try:
            if status:
                raise ValueError('exit %d' % status)
            with open(os.path.join(folder, phase)) as source:
                row = json.load(source)
            if not isinstance(row, dict):
                raise ValueError('missing observations')
            evidence[phase] = row
        except (IOError, ValueError) as error:
            print('named-stores', phase, error, file=sys.stderr)

    collect_phase('seed', start('seed'))
    if 'seed' not in evidence:
        return evidence
    holder = start('hold')
    try:
        ready = os.path.join(folder, 'ready')
        end = time.time() + 45
        while not os.path.exists(ready) and holder.poll() is None and time.time() < end:
            time.sleep(0.1)
        if os.path.exists(ready) and holder.poll() is None:
            peer = start('peer')
            collect_phase('peer', peer)
            evidence['overlap'] = dict(holder=holder.pid, peer=peer.pid, ready=True,
                                       alive_after_peer=holder.poll() is None)
    finally:
        with open(os.path.join(folder, 'resume'), 'w'):
            pass
        collect_phase('hold', holder)
    if 'hold' in evidence and 'peer' in evidence:
        collect_phase('clear', start('clear'))
        if 'clear' in evidence:
            collect_phase('again', start('again'))
    return evidence


def storage_checks():
    import fact_server
    server = fact_server.Server(('127.0.0.1', 0), fact_server.Handler)
    server.pages = os.path.join(verify.HERE, 'pages')
    worker = threading.Thread(target=server.serve_forever)
    worker.daemon = True
    worker.start()
    folder = tempfile.mkdtemp(prefix='stage2-stores.')
    try:
        def start(phase):
            env = dict(os.environ, RECAULK_DISPOSABLE_GUEST='1')
            env.pop('ENGINE_HOME_SET', None)
            return subprocess.Popen([os.path.join(ROOT, 'unit', 'engine'), 'wk',
                                     str(server.server_port), folder, phase], env=env)
        emit('named-stores', storage_launches(folder, start))
        try:
            emit('converted-named-stores', verify.final_stores.measure(server.server_port, storage_launches))
        except (IOError, OSError, ValueError, TypeError, KeyError) as error:
            print('converted store fixture unavailable', error, file=sys.stderr)
        try:
            emit('cross-app', verify.final_apps.measure(server.server_port))
        except (IOError, OSError, ValueError) as error:
            print('cross-app fixture unavailable', error, file=sys.stderr)
    finally:
        server.shutdown()
        server.server_close()
        shutil.rmtree(folder)


def main():
    marker = '/usr/local/sbin/guest-macosx-shutdown'
    if (os.environ.get('RECAULK_ELECTRON_PROBES') != 'true' or not os.access(marker, os.X_OK)
            or pwd.getpwuid(os.getuid()).pw_name != 'freshprobe'):
        sys.exit('stage2-final: INCOMPLETE requires the disposable guest and its fresh user')
    emit('blocks', verify.final_verdict.ALLOWED)
    emit('units', collect(unit))
    try:
        emit('loader', verify.final_loader.measure())
    except (IOError, OSError, ValueError) as error:
        print('launcher fixture unavailable', error, file=sys.stderr)
    storage_checks()
    try:
        emit('cap:node-keychain', verify.final_apps.signatures())
    except EnvironmentError as error:
        print('signature check unavailable', error, file=sys.stderr)
    emit('fixtures', final_fixtures.collect(verify.load('required-slugs.json'), verify.versions(), final_fixtures.start))


if __name__ == '__main__':
    main()
