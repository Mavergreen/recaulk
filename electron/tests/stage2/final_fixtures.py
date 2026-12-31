# platform: Python 2.7 in the disposable guest, Python 3 on the runner
# spec: run_fixtures.py launches. Only the verifier reads the genuine answers.
from __future__ import print_function
import errno
import os
import re
from shutil import copytree, rmtree
import socket
import subprocess
import sys
import tempfile
import time
import uuid

import final_loader as loader
from verify_final import decode


def refused_child(row):
    # checks.js records 'the child' before trying to read its page. If
    # opening failed the latter throws. Preserve only this negative answer.
    if row['fixture'] not in ('window-open-page', 'window-open-bridge'):
        return False
    got = row['claims'].get('the child')
    return (not row['controls'] and len(row['claims']) == 1 and isinstance(got, dict)
            and isinstance(got.get('got'), type(u''))
            and re.match(r'^(null|throws [A-Za-z]+)\Z', got['got']) is not None)


def answer(code, lines, version, slug, step):
    found = [line for line in lines if line.startswith('{"fixture"')]
    if code not in (0, 1) or len(found) != 1:
        raise ValueError('exit %d, %d answers' % (code, len(found)))
    row = decode(found[0])
    if (row.get('fixture') != slug or type(row.get('step')) is not int or row['step'] != step
            or row.get('electron') != version or 'error' not in row
            or not all(isinstance(row.get(key), dict) for key in ('claims', 'controls', 'notes'))):
        raise ValueError('invalid answer for step %d: %s' % (step, str(row.get('error'))[:240]))
    if code or row['error'] is not None:
        if not (isinstance(row['error'], type(u'')) and row['error'] and refused_child(row)):
            raise ValueError('fixture failed with exit %d: %s' % (code, str(row['error'])[:240]))
    return row


def free_port():
    sock = socket.socket()
    try:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]
    finally:
        sock.close()


def remove_home(home):
    # Retry a changing tree without repeating the launch. See tests/electron/stage2.md.
    delays = (.05, .1, .2)
    for attempt in range(len(delays) + 1):
        try:
            rmtree(home)
            return
        except OSError as error:
            if error.errno == errno.ENOENT and error.filename == home:
                return
            if error.errno not in (errno.ENOTEMPTY, errno.ENOENT) or attempt == len(delays):
                raise
            time.sleep(delays[attempt])


def one(start, version, cell, slug, launches, end, clock):
    store = slug == 'browser-window-default-store'
    if store and launches != 2:
        raise ValueError('default store needs a write and a relaunch')
    home = tempfile.mkdtemp(prefix='stage2-cell.')
    complete = False
    try:
        inputs = dict(token=uuid.uuid4().hex, port=free_port())
        result = dict(inputs=inputs, claims={}, controls={})
        for step in range(1, launches + 1):
            limit = min(40, int(end - clock()))
            if limit <= 0:
                raise ValueError('fixture deadline reached')
            code, lines, events = start(home, version, cell, slug, step, inputs, limit)
            row = answer(code, lines, version, slug, step)
            # checks.js defaultStore writes on the first launch and reads on the second.
            # Validate the phase before merging observations across the two processes.
            if store:
                if step == 1 and (not row['controls'] or row['claims']):
                    raise ValueError('expected only storage controls before relaunch')
                if step == 2 and (not row['claims'] or row['controls']):
                    raise ValueError('expected only storage claims after relaunch')
            if slug in ('browser-window-popup-asks-webviewtag', 'window-open-other-partition'):
                result['popup_events'] = [event for event in events
                                          if event.get('creation') == 'window-open'
                                          and event['kind'] in ('configuration-created', 'configuration-refused')]
            if slug in ('window-open-bridge', 'window-open-page'):
                # checks.js uses serve() here, ignoring the requested port. Take only
                # the server's bound port from page(site), never from the page's reply.
                if 'its opener' not in row['claims']:
                    del inputs['port']
                else:
                    site = row['claims']['its opener']['want']
                    match = re.match(r'^http://127[.]0[.]0[.]1:([1-9][0-9]{0,4})/page[.]html\Z', site)
                    if not match or int(match.group(1)) > 65535:
                        raise ValueError('invalid fixture server origin')
                    inputs['port'] = int(match.group(1))
            for group in ('claims', 'controls'):
                for name, item in row[group].items():
                    if name in result[group]:
                        raise ValueError('duplicate observation: ' + name)
                    if isinstance(item, dict) and 'got' in item:
                        result[group][name] = {'got': item['got']}
                    elif group == 'claims':
                        # Missing differs from JSON null. Keep the other observations.
                        result[group][name] = {}
                    else:
                        raise ValueError('missing control: ' + name)
        complete = True
        return result
    finally:
        try:
            remove_home(home)
        except EnvironmentError as error:
            if complete:
                raise
            # Preserve the original launch or answer failure too.
            print('fixture cleanup failed', slug, home, error, file=sys.stderr)


def collect(table, versions, start):
    end = time.time() + 900
    answers = {}
    for version in versions:
        groups = answers.setdefault(version, {})
        for cell in table['cells']:
            group = groups.setdefault(cell['class'], {})
            for name in cell['positive'] + cell['negative']:
                slug = cell['kind'] + '-' + name
                try:
                    group[slug] = one(start, version, cell, slug, table['launches'].get(name, 1), end, time.time)
                except (EnvironmentError, ValueError, TypeError, KeyError, subprocess.CalledProcessError) as error:
                    print('fixture unavailable', version, cell['class'], slug, error, file=sys.stderr)
                if time.time() >= end:
                    return answers
    return answers


def configured(events, cell):
    made = [(event['creation'], event['class']) for event in events if event['kind'] == 'configuration-created']
    return (('browser-window', cell['class']) in made and (cell['kind'], cell['class']) in made)


def check_pin(slug, calls):
    if slug == 'browser-window-insecure-content':
        if 'guest certificate matched' not in calls or 'guest certificate mismatch' in calls:
            raise ValueError('missing or mismatched guest HTTPS certificate')


def launch_words(slug, step, inputs, data, scratch):
    words = ['fixture=' + slug, 'step=%d' % step, 'port=%d' % inputs['port'], 'token=' + inputs['token'],
             'data=' + data, 'scratch=' + scratch]
    if slug == 'browser-window-insecure-content':
        words.append('mixedTarget=dotted')
    return words


def start(home, version, cell, slug, step, inputs, limit):
    loader.check_location()
    name = cell['class'] + '.app'
    bundle = os.path.join(home, name)
    data, scratch = [os.path.join(home, key) for key in ('data', 'scratch')]
    if step == 1:
        copytree(os.path.join(loader.HERE, 'loader', 'cells', version, name), bundle)
        loader.install_runtime(home, 'recaulk-electron')
        os.mkdir(data)
        os.mkdir(scratch)
        if slug == 'browser-window-insecure-content':
            with open(os.devnull, 'w') as null:
                subprocess.check_call(['/usr/bin/openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
                                       '-days', '2', '-subj', '/CN=127.0.0.1', '-keyout', 'key.pem',
                                       '-out', 'cert.pem'], cwd=scratch, stdout=null, stderr=null)
    log = os.path.join(home, 'Library', 'Logs', 'dev.mavergreen.test.cells.' + cell['app'],
                       'drydock-electron', 'observations.jsonl')
    calls = os.path.join(home, 'calls')
    for path in (log, calls):
        if os.path.exists(path):
            os.remove(path)
    words = launch_words(slug, step, inputs, data, scratch)
    stores = slug == 'browser-window-default-store'
    with tempfile.TemporaryFile() as output:
        code, _ = loader.invoke(bundle, stores=stores, arguments=words, stdout=output, limit=limit)
        output.seek(0)
        lines = output.read().decode('utf-8').splitlines()
    recorded = loader.lines(calls)
    check_pin(slug, recorded)
    if stores and 'guest identified stores' not in recorded:
        raise ValueError('missing guest store control')
    events = [decode(line)['event'] for line in loader.lines(log)]
    check_launch(events, cell, code, lines, version, slug, step)
    return code, lines, events


def check_launch(events, cell, code, lines, version, slug, step):
    if [event['kind'] for event in events].count('launched') != 1:
        raise ValueError('missing or duplicate launch')
    if configured(events, cell):
        return
    if (cell['kind'] == 'window-open' and configured(events, dict(cell, kind='browser-window'))
            and refused_child(answer(code, lines, version, slug, step))):
        return
    raise ValueError('missing configuration for ' + cell['class'])
