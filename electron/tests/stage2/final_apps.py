# platform: Python 2.7 in the disposable guest, Python 3 on the runner
# spec: tests/electron/stage2.md. Both bundles use the same origin and home.
from __future__ import print_function
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import uuid
import final_loader

ROWS = ('cross-app-forward', 'cross-app-reverse', 'relaunch', 'compatibility-bump')
IDS = {'a': 'dev.mavergreen.test.store.a', 'b': 'dev.mavergreen.test.store.b'}


def signatures():
    rows = {}
    for who in IDS:
        exe = os.path.join(final_loader.HERE, 'loader', who + '.app', 'Contents', 'MacOS', 'z')
        with open(exe, 'rb') as binary:
            digest = hashlib.sha256(binary.read()).hexdigest()
        child = subprocess.Popen(['/usr/bin/codesign', '-dv', exe], env=dict(os.environ, LC_ALL='C'),
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        text = child.communicate()[0].decode('utf-8', 'replace').strip()
        prefix = exe + ': '
        if text.startswith(prefix):
            rows[who] = dict(sha256=digest, exit=child.returncode, diagnostic=text[len(prefix):])
    return {'signatures': rows}


def unsigned(rows, apps):
    try:
        if not isinstance(rows, dict) or set(rows) != set(IDS):
            return False
        for who, row in rows.items():
            if (type(row['exit']) is not int or row['exit'] != 1
                    or row['diagnostic'] != 'code object is not signed at all'
                    or row['sha256'] not in final_loader.reviewed()
                    or row['sha256'] != apps[who + '-write']['sha256']):
                return False
        return True
    except (KeyError, TypeError):
        return False


def hex_value(text, size):
    return isinstance(text, final_loader.STRING) and len(text) == size and re.match(r'^[0-9a-f]+\Z', text)


def judge(name, report):
    if not isinstance(report, dict):
        return 'INCOMPLETE'
    tokens = report.get('tokens')
    if (not isinstance(tokens, dict) or set(tokens) != set(IDS)
            or not all(hex_value(token, 32) for token in tokens.values()) or tokens['a'] == tokens['b']):
        return 'INCOMPLETE'
    pins = final_loader.reviewed()
    base = report.get('a-write')
    if not isinstance(base, dict) or type(base.get('port')) is not int or not 0 < base['port'] <= 65535:
        return 'INCOMPLETE'

    def observation(who, phase):
        row = report.get(who + '-' + phase)
        first = report.get(who + '-write')
        if (not isinstance(row, dict) or not isinstance(first, dict)
                or type(row.get('exit')) is not int or row['exit'] != 0
                or row.get('bundle') != IDS[who] or type(row.get('port')) is not int or row['port'] != base['port']
                or row.get('origin') != 'http://127.0.0.1:%d' % base['port']
                or not hex_value(row.get('sha256'), 64) or row['sha256'] not in pins or row['sha256'] != base.get('sha256')
                or not hex_value(row.get('receipt'), 64) or row['receipt'] != first.get('receipt')
                or type(row.get('content')) is not int or row['content'] != (2 if phase == 'upgrade' else 1)):
            return {}
        return row

    missing = False
    phases = {'relaunch': ('read',), 'compatibility-bump': ('upgrade',)}.get(name, ('read', 'upgrade'))
    for who, other in [('a', 'b'), ('b', 'a')]:
        if (name == 'cross-app-forward' and who != 'b') or (name == 'cross-app-reverse' and who != 'a'):
            continue
        for key in ('cookie', 'storage'):
            written = {}
            for app in IDS:
                pair = observation(app, 'write').get(key)
                written[app] = isinstance(pair, dict) and pair.get(app) == tokens[app]
            if not all(written.values()):
                missing = True
            # The first launch of B is also a read of anything A left behind.
            for phase in ('write',) + phases:
                pair = observation(who, phase).get(key)
                if not isinstance(pair, dict):
                    missing = True
                    continue
                if set(pair) != set(IDS):
                    missing = True
                if written[other] and pair.get(other) is not None:
                    return 'FAIL'
                if written[who] and who in pair and pair[who] != tokens[who]:
                    return 'FAIL'
    return 'INCOMPLETE' if missing else 'PASS'


def launches(measure_one):
    tokens = {who: uuid.uuid4().hex for who in IDS}
    report = {'tokens': tokens}
    for phase in ('write', 'read', 'upgrade'):
        for who in ('a', 'b'):
            try:
                report[who + '-' + phase] = measure_one(who, phase, tokens[who] if phase == 'write' else None)
            except (IOError, OSError, ValueError, TypeError, KeyError) as error:
                print('cross-app', who, phase, error, file=sys.stderr)
    return report


def measure(port):
    final_loader.check_location()
    home = tempfile.mkdtemp(prefix='stage2-apps.')
    try:
        for who in IDS:
            shutil.copytree(os.path.join(final_loader.HERE, 'loader', who + '.app'), os.path.join(home, who + '.app'))
        final_loader.install_runtime(home, 'recaulk-electron')

        def measure_one(who, phase, token):
            if phase == 'upgrade' and who == 'a':
                os.rename(os.path.join(home, 'recaulk-electron'), os.path.join(home, 'previous'))
                final_loader.install_runtime(home, 'revision-2')
            bundle = os.path.join(home, who + '.app')
            payload = os.path.join(bundle, 'Contents', 'Resources', 'app.asar')
            with open(os.path.join(payload, 'input.json'), 'w') as f:
                json.dump(dict(who=who, port=port, token=token), f)
            log = os.path.join(home, 'Library', 'Logs', IDS[who], 'drydock-electron', 'observations.jsonl')
            answer = os.path.join(payload, 'answer.json')
            for path in (log, answer, os.path.join(home, 'calls')):
                if os.path.exists(path):
                    os.remove(path)
            code, digest = final_loader.invoke(bundle, stores=True)
            if 'guest identified stores' not in final_loader.lines(os.path.join(home, 'calls')):
                raise ValueError('missing guest store control')
            records = [json.loads(line) for line in final_loader.lines(log)]
            launched, = [record for record in records if record['event']['kind'] == 'launched']
            with open(answer) as source:
                data = json.load(source)
            if not isinstance(data, dict) or data.get('port') != port:
                raise ValueError('unexpected page origin')
            return dict(bundle=IDS[who], port=port, origin=data.get('origin'), content=launched['runtime']['content'],
                        receipt=launched['receipt'], sha256=digest, exit=code,
                        cookie=data.get('cookie'), storage=data.get('storage'))
        return launches(measure_one)
    finally:
        shutil.rmtree(home)
