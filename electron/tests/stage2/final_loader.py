# platform: Python 2.7 in the guest, Python 3 on the runner.
# spec: electron/launcher/README.md and loader/test_core.py. Only run_final starts the app.
from __future__ import print_function
import errno
import hashlib
import io
import json
import os
import plistlib
import shutil
from shutil import rmtree
import subprocess
import sys
import tempfile
import time
from xml.parsers.expat import ExpatError

HERE = os.path.dirname(os.path.abspath(__file__))
INSTALLED = '/usr/local/mavergreen/recaulk/libexec/electron/runtime.dylib'
PREFIX = os.path.join(HERE, 'loader', 'prefixes')
try:
    STRING = basestring
except NameError:
    STRING = str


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


def reviewed():
    path = os.path.join(HERE, 'launcher.sha256')
    if not os.path.isfile(path):
        path = os.path.join(HERE, '../../launcher/launcher.sha256')
    with open(path) as pins:
        return set(line.split()[0] for line in pins if line.strip())


LAUNCH_SECONDS = 60
# The four refusals exit in the loader, before starting Node. Their test
# dialog writes to a file. A timeout is incomplete, never a refusal.
REFUSAL_SECONDS = 15
REFUSALS = {'bad-receipts': ('missing', 'invalid'),
            'mixed-content-setting': ('missing-behaviors', 'false-mixed-content')}
BEHAVIORS = 'AquaWebKitSDKAlignedBehaviors'
SETTING = 'BlockOrUpgradeMixedContent'
REFUSAL = BEHAVIORS + '.' + SETTING + ': expected Boolean true in Info.plist'


def judge(report, check='loader'):
    negative = check != 'loader'
    if not isinstance(report, dict):
        return 'INCOMPLETE'
    incomplete = False
    for name in (REFUSALS[check] if negative else ('valid',)):
        row = report.get(name)
        if not isinstance(row, dict):
            incomplete = True
            continue
        code, markers, dialogs = (row.get(key) for key in ('exit', 'markers', 'dialogs'))
        events = row.get('events')
        if negative and ((isinstance(markers, list) and markers)
                         or (isinstance(events, list) and 'launched' in events)):
            return 'FAIL'
        if (not isinstance(row.get('sha256'), STRING) or row['sha256'] not in reviewed()
                or type(code) is not int or not 0 <= code < 124
                or code in (70, 71, 72, 73, 74)  # core_stand_ins.m exceptions, signals and setup
                or not all(isinstance(values, list) and all(isinstance(x, STRING) for x in values)
                           for values in (markers, dialogs, events))):
            incomplete = True
            continue
        if negative:
            if events or code != 78 or len(dialogs) != 1:
                return 'FAIL'
            if check == 'mixed-content-setting':
                if REFUSAL not in dialogs[0]:
                    return 'FAIL'
            elif ("the app's receipt: file:" not in dialogs[0] or 'receipt.json' not in dialogs[0]
                  or ('is not the hash of' in dialogs[0]) != (name == 'invalid')):
                return 'FAIL'
        elif code or dialogs or events[:1] != ['launched'] or markers != ['began', 'ready']:
            incomplete = True
    if incomplete or (negative and judge(report) != 'PASS'):
        return 'INCOMPLETE'
    return 'PASS'


def change_setting(path, name):
    try:
        with open(path, 'rb') as source:
            info = plistlib.load(source) if hasattr(plistlib, 'load') else plistlib.readPlist(source)
        setting = info[BEHAVIORS][SETTING]
    except (ExpatError, KeyError, TypeError) as error:
        raise ValueError('invalid template Info.plist: %s' % error)
    if setting is not True:
        raise ValueError('expected Boolean true in template')
    if name == 'missing-behaviors':
        del info[BEHAVIORS]
    else:
        info[BEHAVIORS][SETTING] = False
    with open(path, 'wb') as target:
        if hasattr(plistlib, 'dump'):
            plistlib.dump(info, target)
        else:
            plistlib.writePlist(info, target)


def launches(template, start):
    evidence = {}
    for name in ('valid',) + REFUSALS['bad-receipts'] + REFUSALS['mixed-content-setting']:
        home = None
        try:
            home = tempfile.mkdtemp(prefix='stage2-launch.')
            bundle = os.path.join(home, 'Some.app')
            shutil.copytree(template, bundle)
            receipt = os.path.join(bundle, 'Contents', 'Resources', 'drydock-electron')
            if name == 'missing':
                shutil.rmtree(receipt)
            elif name == 'invalid':
                with open(os.path.join(receipt, 'receipt.json.sha256'), 'w') as f:
                    f.write('0' * 64 + '\n')
            elif name in REFUSALS['mixed-content-setting']:
                change_setting(os.path.join(bundle, 'Contents', 'Info.plist'), name)
            evidence[name] = start(bundle, LAUNCH_SECONDS if name == 'valid' else REFUSAL_SECONDS)
        except (IOError, OSError, ValueError) as error:
            print('launcher', name, error, file=sys.stderr)
        finally:
            if home:
                shutil.rmtree(home, ignore_errors=True)
    return evidence


def lines(path):
    try:
        with io.open(path, encoding='utf-8', errors='replace') as f:
            return f.read().splitlines()
    except IOError as error:
        if error.errno != errno.ENOENT:
            raise
        return []


def events(records):
    # A malformed record makes the evidence incomplete. Keep the other records.
    result = []
    for line in records:
        try:
            result.append(json.loads(line)['event']['kind'])
        except (ValueError, KeyError, TypeError):
            result.append(None)
    return result


def install_runtime(home, source):
    runtime = os.path.join(home, 'recaulk-electron')
    shutil.copytree(os.path.join(HERE, 'loader', source), runtime)
    os.symlink(PREFIX, os.path.join(runtime, 'prefixes'))


def guest_options(home, stores, arguments):
    pin = 'fixture=browser-window-insecure-content' in arguments
    windows = 'fixture=browser-window-permission' in arguments
    if windows and (stores or sum(arg.startswith('fixture=') for arg in arguments) != 1):
        raise ValueError('permission windows require only the permission fixture')
    if not stores and not pin and not windows:
        return {}
    env = dict(RECAULK_DISPOSABLE_GUEST='1',
               RECAULK_ELECTRON_PROBES=os.environ.get('RECAULK_ELECTRON_PROBES', ''))
    if windows:
        env['LOADER_TEST_GUEST_WINDOWS'] = '1'
    elif pin:
        if stores:
            raise ValueError('the HTTPS fixture needs an in-memory store')
        # Snapshot the leaf before the app runs. Never pass the private key.
        import base64
        import ssl
        with open(os.path.join(home, 'scratch', 'cert.pem')) as cert:
            der = ssl.PEM_cert_to_DER_cert(cert.read())
        env['LOADER_TEST_GUEST_CERT'] = base64.b64encode(der).decode('ascii')
    else:
        env['LOADER_TEST_GUEST_STORES'] = '1'
    return env


def begin(bundle, stores=False, arguments=(), stdout=None, limit=LAUNCH_SECONDS):
    check_location()
    home = os.path.dirname(bundle)
    exe = os.path.join(bundle, 'Contents', 'MacOS', 'z')
    with open(exe, 'rb') as binary:
        digest = hashlib.sha256(binary.read()).hexdigest()
    if digest not in reviewed():
        raise ValueError('unreviewed launcher')
    dialog = os.path.join(home, 'dialog')
    env = dict(HOME=home, CFFIXED_USER_HOME=home, TMPDIR=home, PATH='/usr/bin:/bin',
               LOADER_TEST_PREFIXES=PREFIX, LOADER_TEST_DIALOG=dialog,
               LOADER_TEST_CALLS=os.path.join(home, 'calls'),
               LOADER_TEST_WEBKIT='/System/Library/Frameworks/WebKit.framework/Versions/A/Resources/Info.plist')
    env.update(guest_options(home, stores, arguments))
    bound = os.path.join(HERE, '../baseline/bound.py')
    child = subprocess.Popen([sys.executable, bound, str(limit), exe] + list(arguments), cwd='/', env=env, stdout=stdout)
    return child, digest


def invoke(bundle, stores=False, arguments=(), stdout=None, limit=LAUNCH_SECONDS):
    child, digest = begin(bundle, stores, arguments, stdout, limit)
    return child.wait(), digest


def start(bundle, limit):
    home = os.path.dirname(bundle)
    install_runtime(home, 'recaulk-electron')
    status, digest = invoke(bundle, limit=limit)
    dialog = os.path.join(home, 'dialog')
    markers = os.path.join(bundle, 'Contents', 'Resources', 'app.asar', 'markers')
    log = os.path.join(home, 'Library', 'Logs', 'dev.mavergreen.test.loader',
                       'drydock-electron', 'observations.jsonl')
    row = dict(sha256=digest, exit=status)
    for key, path in [('markers', markers), ('dialogs', dialog), ('events', log)]:
        try:
            data = lines(path)
            row[key] = events(data) if key == 'events' else data
        except IOError as error:
            print('launcher evidence', error, file=sys.stderr)
    return row


def check_location():
    # The installed runtime always wins. Never launch an unrelated copy.
    try:
        os.lstat(INSTALLED)
    except OSError as error:
        if error.errno != errno.ENOENT:
            raise
    else:
        raise ValueError('installed runtime would shadow the fixture')


def measure():
    check_location()
    return launches(os.path.join(HERE, 'loader', 'Some.app'), start)
