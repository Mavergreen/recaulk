#!/usr/bin/env python3
# platform: host-agnostic
# spec: required-slugs.json, questions.json -- runs the fixture apps under a given Electron and writes down what each said.
"""Run the conformance fixtures under one Electron.

  run_fixtures.py --electron EXECUTABLE --version 44.12.2 [--out FILE] [--record] [--only TEXT]

A fixture is complete when the app exits with 0 in time, having printed one line that has claims and no failed control.
Anything else is INCOMPLETE. A complete one holds when every claim is as wanted, else it differs.

Three sets run: the slugs of required-slugs.json; each negative again with its one protection taken out, which must then
differ ("noticed"); and the questions of questions.json, which are only recorded.

Exit: 0 all complete, all noticed, and nothing differs; 1 something differs or is unnoticed; 2 something is INCOMPLETE.
With --record, a slug that differs is reported and does not count: it says what this Electron does.
"""
import argparse
import json
import os
import platform
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import uuid

HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURES = os.path.join(HERE, 'fixtures')

FUSE_SENTINEL = b'dL7pKGdnNz796PbbjQWNKmHXBZaB9tsX'
FILE_FUSE = 7  # build/fuses/fuses.json5 at 44.12.2: grant_file_protocol_extra_privileges
FRAMEWORK = 'Contents/Frameworks/Electron Framework.framework/Versions/A/Electron Framework'


class Incomplete(Exception):
    pass


def load(name):
    with open(os.path.join(HERE, name), encoding='utf-8') as f:
        return json.load(f)


# ---- what runs

def slugs(required):
    """[(class, app, slug, negative, about)], in the file's order."""
    found = []
    for cell in required['cells']:
        for sign in ('positive', 'negative'):
            for about in cell[sign]:
                found.append((cell['class'], cell['app'], '%s-%s' % (cell['kind'], about), sign == 'negative', about))
    return found


def stage(app, to, unprotected=False):
    """One runnable app in the new directory `to`: the shared files, then the app's own over them."""
    shutil.copytree(os.path.join(FIXTURES, 'common'), to)
    shutil.copytree(os.path.join(FIXTURES, app), to, dirs_exist_ok=True)
    if unprotected:
        own = os.path.join(FIXTURES, 'unprotected')
        os.rename(os.path.join(to, 'preferences.js'), os.path.join(to, 'class-preferences.js'))
        for name in ('preferences.js', 'unprotected.js'):
            shutil.copy(os.path.join(own, name), os.path.join(to, name))
        with open(os.path.join(own, 'leaky.js'), encoding='utf-8') as f:
            leaky = f.read()
        with open(os.path.join(to, 'preload.js'), encoding='utf-8') as f:
            leaky = leaky.replace('/* PRELOAD */', f.read())
        with open(os.path.join(to, 'leaky.js'), 'w', encoding='utf-8') as f:
            f.write(leaky)
        with open(os.path.join(to, 'package.json'), encoding='utf-8') as f:
            package = json.load(f)
        package['main'] = 'unprotected.js'
        with open(os.path.join(to, 'package.json'), 'w', encoding='utf-8') as f:
            json.dump(package, f)
    return to


def certificate(scratch):
    # platform: 10.9's openssl is 0.9.8, which has no -addext; the app accepts any certificate anyway
    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2', '-subj', '/CN=127.0.0.1',
                    '-keyout', os.path.join(scratch, 'key.pem'), '-out', os.path.join(scratch, 'cert.pem')],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)


def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


# ---- one launch

def launch(command, seconds):
    """(exit status, stdout, stderr's end). Raises Incomplete if it is still running after `seconds`."""
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        def text(f, last=None):
            f.seek(0)
            data = f.read()
            return (data[-last:] if last else data).decode('utf-8', 'replace')
        process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=out, stderr=err, start_new_session=True)
        try:
            status = process.wait(timeout=seconds)
        except subprocess.TimeoutExpired:
            # Its own session, and not yet waited for: the group can only be the one started here.
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()
            raise Incomplete('still running after %g s; stderr ends: %s' % (seconds, text(err, 400).strip()))
        return status, text(out), text(err, 400).strip()


def answer(status, out, err, slug, step, version):
    """The app's one line, checked for everything but what it claims."""
    lines = [line for line in out.splitlines() if line.startswith('{"fixture"')]
    said = None
    if len(lines) == 1:
        try:
            said = json.loads(lines[0])
        except ValueError:
            raise Incomplete('its line is not JSON: %s' % lines[0][:200])
        if said.get('error'):
            raise Incomplete('it failed: %s' % said['error'][:1000])
    if status != 0:
        raise Incomplete('exit status %d; stderr ends: %s' % (status, err))
    if len(lines) != 1:
        raise Incomplete('it printed %d answers; stderr ends: %s' % (len(lines), err))
    for key, want in (('fixture', slug), ('step', step), ('electron', version)):
        if said.get(key) != want:
            raise Incomplete('its line says %s %r, not %r' % (key, said.get(key), want))
    for key in ('claims', 'controls', 'notes'):
        if not isinstance(said.get(key), dict):
            raise Incomplete('its line has no %s' % key)
    for key in ('claims', 'controls'):
        for name, one in said[key].items():
            if not isinstance(one, dict) or set(one) != {'got', 'want'}:
                raise Incomplete('%s %r is not a got and a want' % (key, name))
    return said


# JSON's true equals Python's 1, and must not here.
def same(a, b):
    return json.dumps(a, sort_keys=True) == json.dumps(b, sort_keys=True)


def judge(said, negative=False, question=False):
    """'holds' or 'differs' (a question: 'recorded') for the merged answers of one fixture."""
    for name, one in said['controls'].items():
        if not same(one['got'], one['want']):
            raise Incomplete('its control failed: %s: got %s, want %s' % (name, json.dumps(one['got']), json.dumps(one['want'])))
    if question:
        if not said['notes']:
            raise Incomplete('it recorded nothing')
        return 'recorded'
    if not said['claims']:
        raise Incomplete('it claims nothing')
    if negative and not said['controls']:
        raise Incomplete('a negative without a control')
    return 'holds' if all(same(c['got'], c['want']) for c in said['claims'].values()) else 'differs'


class Runner:
    def __init__(self, electron, version, seconds=40, budget=900, extra=(), clock=time.monotonic):
        self.electron, self.version, self.seconds, self.extra, self.clock = electron, version, seconds, list(extra), clock
        self.end = clock() + budget

    def fixture(self, app, slug, launches=1, negative=False, question=False, unprotected=False):
        """{'verdict', 'claims', 'controls', 'notes'}, or {'verdict': 'INCOMPLETE', 'why'}."""
        said = {'claims': {}, 'controls': {}, 'notes': {}}
        with tempfile.TemporaryDirectory(prefix='fixture-') as own:
            try:
                staged = stage(app, os.path.join(own, 'app'), unprotected)
                data, scratch = os.path.join(own, 'data'), os.path.join(own, 'scratch')
                os.mkdir(data)
                os.mkdir(scratch)
                if slug.endswith('-insecure-content'):
                    certificate(scratch)
                words = ['port=%d' % free_port(), 'token=%s' % uuid.uuid4().hex, 'data=%s' % data, 'scratch=%s' % scratch]
                for step in range(1, launches + 1):
                    left = self.end - self.clock()
                    if left <= 0:
                        raise Incomplete('out of time before it could start')
                    command = [self.electron] + self.extra + [staged, 'fixture=%s' % slug, 'step=%d' % step] + words
                    one = answer(*launch(command, min(self.seconds, left)), slug, step, self.version)
                    for key in said:
                        for name in one[key]:
                            if name in said[key]:
                                raise Incomplete('two launches both report %r' % name)
                        said[key].update(one[key])
                record = dict(said, verdict=judge(said, negative, question))
            except (Incomplete, OSError, subprocess.SubprocessError) as e:
                record = {'verdict': 'INCOMPLETE', 'why': str(e)}
            # The directory differs from run to run, and a record is compared with the next one.
            text = json.dumps(record)
            for name in (os.path.realpath(own), own):
                text = text.replace(json.dumps(name)[1:-1], 'OWN')
            return json.loads(text)


# ---- the fuse

def fuses(data):
    """(offset of the first fuse, the fuses' states as text) in a framework's bytes."""
    at = data.find(FUSE_SENTINEL)
    if at < 0 or data.find(FUSE_SENTINEL, at + 1) >= 0:
        raise Incomplete('expected the fuse sentinel once in the framework')
    at += len(FUSE_SENTINEL)
    version, count = data[at], data[at + 1]
    if version != 1:
        raise Incomplete('fuse version %d, not 1' % version)
    return at + 2, data[at + 2:at + 2 + count].decode('ascii')


def codesign(app):
    subprocess.run(['codesign', '--sign', '-', '--force', '--deep',
                    '--preserve-metadata=entitlements,requirements,flags,runtime', app], check=True)


def without_file_fuse(app, to, sign=codesign):
    """A copy of Electron.app at `to` whose file: pages have no extra privileges. The path of its executable."""
    shutil.copytree(app, to, symlinks=True)
    framework = os.path.join(to, FRAMEWORK)
    with open(framework, 'r+b') as f:
        at, states = fuses(f.read())
        if len(states) <= FILE_FUSE or states[FILE_FUSE] != '1':
            raise Incomplete('fuse %d is not on in %r' % (FILE_FUSE, states))
        f.seek(at + FILE_FUSE)
        f.write(b'0')
    sign(to)
    return os.path.join(to, 'Contents/MacOS/Electron')


# ---- a run

def run(runner, required, questions, only='', fuse_off=False, say=print):
    """{'fixtures', 'unprotected', 'questions'}, each fixture's record."""
    result = {'fixtures': {}, 'unprotected': {}, 'questions': {}}

    def note(where, name, record):
        why = record.get('why')
        if record['verdict'] == 'differs':
            why = '; '.join('%s: got %s, want %s' % (n, json.dumps(c['got']), json.dumps(c['want']))
                            for n, c in record['claims'].items() if not same(c['got'], c['want']))
        say('%-10s %s %s%s' % (record['verdict'], where, name, ': ' + why if why and record['verdict'] != 'noticed' else ''))

    if not fuse_off:
        for cls, app, slug, negative, about in slugs(required):
            if only not in '%s/%s' % (cls, slug):
                continue
            launches = required['launches'].get(about, 1)
            record = runner.fixture(app, slug, launches, negative)
            result['fixtures'].setdefault(cls, {})[slug] = record
            note(cls, slug, record)
            if negative and about not in required['always_unprotected']:
                record = runner.fixture(app, slug, launches, negative, unprotected=True)
                record['verdict'] = {'holds': 'unnoticed', 'differs': 'noticed'}.get(record['verdict'], record['verdict'])
                result['unprotected'].setdefault(cls, {})[slug] = record
                note(cls, slug + ', unprotected', record)
    for question in questions['questions']:
        name = question['name']
        if only not in 'questions/%s' % name or (fuse_off and runner.version not in question.get('fuse_off', [])):
            continue
        record = runner.fixture(questions['app'], name, question=True)
        result['questions'][name] = record
        note('question', name, record)
    return result


def verdicts(result):
    found = [r['verdict'] for group in ('fixtures', 'unprotected') for cls in result[group].values() for r in cls.values()]
    return found + [r['verdict'] for r in result['questions'].values()]


def summary(result, version, record):
    """(the last line, the exit status)"""
    all_of = verdicts(result)
    count = {v: all_of.count(v) for v in ('INCOMPLETE', 'differs', 'unnoticed')}
    text = '%d run, %d INCOMPLETE, %d differ, %d unnoticed' % (len(all_of), count['INCOMPLETE'], count['differs'], count['unnoticed'])
    if count['INCOMPLETE'] or not all_of:
        return 'fixtures %s: INCOMPLETE: %s' % (version, text), 2
    if count['unnoticed'] or (count['differs'] and not record):
        return 'fixtures %s: FAIL: %s' % (version, text), 1
    return 'fixtures %s: %s: %s' % (version, 'RECORDED' if record else 'PASS', text), 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--electron', required=True, help='the executable; with --file-fuse-off, the one inside Electron.app')
    parser.add_argument('--version', required=True)
    parser.add_argument('--out')
    parser.add_argument('--record', action='store_true')
    parser.add_argument('--only', default='', help='only what has this in its name, as CLASS/SLUG or questions/NAME')
    parser.add_argument('--seconds', type=float, default=40, help='for each launch')
    parser.add_argument('--budget', type=float, default=900, help='for the whole run, in seconds')
    parser.add_argument('--extra', action='append', default=[], help='an argument for Electron itself, as --extra=--flag')
    parser.add_argument('--file-fuse-off', action='store_true',
                        help='ask only what the fuse for file: pages changes, of a copy of the app that has it off')
    args = parser.parse_args(argv)
    if not re.fullmatch(r'\d+\.\d+\.\d+', args.version):
        parser.error('--version must be a whole version')

    with tempfile.TemporaryDirectory(prefix='electron-') as own:
        electron, facts = os.path.abspath(args.electron), {}
        app = electron.rpartition('/Contents/MacOS/')[0]
        framework = os.path.join(app, FRAMEWORK)
        if args.file_fuse_off:
            electron = without_file_fuse(app, os.path.join(own, 'Electron.app'))
            framework = os.path.join(own, 'Electron.app', FRAMEWORK)
        if app and os.path.exists(framework):
            with open(framework, 'rb') as f:
                facts['fuses'] = fuses(f.read())[1]
        runner = Runner(electron, args.version, args.seconds, args.budget, args.extra)
        result = run(runner, load('required-slugs.json'), load('questions.json'), args.only, args.file_fuse_off,
                     say=lambda line: print(line, flush=True))
    line, status = summary(result, args.version, args.record)
    result = dict(electron=args.version, macos=platform.mac_ver()[0], machine=platform.machine(), partial=bool(args.only),
                  fuse_off=args.file_fuse_off,
                  **facts, **result)
    if args.out:
        with open(args.out, 'w', encoding='utf-8') as f:
            json.dump(result, f, indent=1, sort_keys=True, ensure_ascii=True)
            f.write('\n')
    print(line)
    return status


if __name__ == '__main__':
    sys.exit(main())
