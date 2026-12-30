#!/usr/bin/env python3
# platform: host-agnostic
# spec: required-slugs.json, questions.json -- runs the fixture apps under a given Electron and writes down what each said.
"""Run the conformance fixtures under one Electron.

  run_fixtures.py --electron EXECUTABLE --version 44.12.2 [--out FILE] [--record] [--only TEXT]

A fixture is complete when the app exits with 0 in time, having printed one line that has claims and no failed control.
So is one that leaves a program running. Anything else is INCOMPLETE. A complete one holds when every claim is as wanted,
else it differs.

Three sets run: the slugs of required-slugs.json; each negative again with its one protection taken out, "noticed" only if
each of its claims then fails and says something else than before; and the questions of questions.json, which are only
recorded. A claim that required-slugs.json calls only told need not be noticed. What an INCOMPLETE question had already
answered is kept with it, and an answer that begins with "failed: " or "not asked: " is of a case that went wrong alone.

--record is for a genuine Electron. Where expected-differences.json says that its version does otherwise than our design,
the slug must differ in just the claims listed, with just the answers listed, and has no protection to take out.

Exit: 0 all complete, all noticed, and nothing differs but as expected; 1 something differs, no longer differs, or is
unnoticed; 2 something is INCOMPLETE. --out is written after every fixture, whatever comes of it.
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
# build/fuses/fuses.json5 at 44.12.2: its place, and what a question calls it
FUSES = {'file': 7, 'node_options': 2, 'inspect': 3}  # grant_file_protocol_extra_privileges, node_options, node_cli_inspect
FRAMEWORK = 'Contents/Frameworks/Electron Framework.framework/Versions/A/Electron Framework'


class Incomplete(Exception):
    def __init__(self, why, out=''):
        super().__init__(why)
        self.out = out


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
    """One runnable app in the new directory `to`: the shared files, those of the app that its package.json says it is "over", and
    its own over them."""
    shutil.copytree(os.path.join(FIXTURES, 'common'), to)
    with open(os.path.join(FIXTURES, app, 'package.json'), encoding='utf-8') as f:
        over = json.load(f).get('over')
    if over:
        shutil.copytree(os.path.join(FIXTURES, over), to, dirs_exist_ok=True)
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

def alive(group):
    try:
        os.killpg(group, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        # platform: macOS says so of a group with nothing in it but processes that have ended
        return False
    return True


def stop(group, seconds):
    """Waits for a launch's process group to empty, and stops what is left. True if something was."""
    # The number stays this group's for as long as anything is in it, and it is never used again once it was empty.
    end = time.monotonic() + seconds
    while alive(group):
        if time.monotonic() > end:
            try:
                os.killpg(group, signal.SIGKILL)
            except ProcessLookupError:
                return False
            for _ in range(100):
                if not alive(group):
                    break
                time.sleep(0.05)
            return True
        time.sleep(0.05)
    return False


class StillRunning(Incomplete):
    """It didn't end by itself in the time it had."""


def launch(command, seconds, grace=5):
    """(exit status, stdout, stderr's end). Raises Incomplete if it is still running after `seconds`, or if anything that it
    started is still running `grace` seconds after it ended. However this ends, nothing in the launch's own process group is
    left running. A program that made a session or a group of its own is not seen: if it still writes, removing the launch's
    directory fails, and that is INCOMPLETE; if it is quiet, nothing tells."""
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        def text(f, last=None):
            f.seek(0)
            data = f.read()
            return (data[-last:] if last else data).decode('utf-8', 'replace')
        process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=out, stderr=err, start_new_session=True)
        try:
            status = process.wait(timeout=seconds)
        except BaseException as e:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()
            stop(process.pid, 0)
            if isinstance(e, subprocess.TimeoutExpired):
                raise StillRunning('still running after %g s; stderr ends: %s' % (seconds, text(err, 400).strip()), text(out))
            raise
        if stop(process.pid, grace):
            raise Incomplete('exit status %d, and it left a program running for %g s more; stderr ends: %s'
                             % (status, grace, text(err, 400).strip()), text(out))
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
            if not isinstance(one, dict) or not (set(one) == {'got', 'want'}
                                                 or key == 'claims' and set(one) == {'got', 'one_of'}):
                raise Incomplete('%s %r is not a got and a want' % (key, name))
    return said


def whole(out, slug, step, version):
    """Whether a question's launch had said all it had to say."""
    try:
        judge(answer(0, out, '', slug, step, version), question=True)
    except Incomplete:
        return False
    return True


def noted(out):
    """{name: answer} of a launch that was not complete: the notes that it printed one by one, and its last line's."""
    found = {}
    for line in out.splitlines():
        if line.startswith(('{"noted"', '{"fixture"')):
            try:
                said = json.loads(line)
                found.update([said['noted']] if 'noted' in said else said['notes'])
            except (ValueError, KeyError, TypeError):
                pass
    return found


def went_wrong(record):
    """The cases of a question that has other answers, but none for these."""
    return sorted(n for n, got in record.get('notes', {}).items() if isinstance(got, str) and got.startswith(('failed: ', 'not asked: ')))


# JSON's true equals Python's 1, and must not here.
def same(a, b):
    return json.dumps(a, sort_keys=True) == json.dumps(b, sort_keys=True)


def as_wanted(claim):
    return any(same(claim['got'], want) for want in (claim['one_of'] if 'one_of' in claim else [claim['want']]))


def differing(record):
    return sorted(name for name, claim in record['claims'].items() if not as_wanted(claim))


def unnoticed(protected, twin):
    """The claims that say nothing new in the twin, whose protection is out."""
    return sorted(name for name, claim in protected['claims'].items() if name not in twin['claims']
                  or as_wanted(twin['claims'][name]) or same(twin['claims'][name]['got'], claim['got']))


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
    return 'holds' if not differing(said) else 'differs'


def settled(record, known, negative=False, question=False):
    """The verdict of a complete record, where a version that is known to differ gives the answers `known`."""
    verdict = judge(record, negative, question)
    if known and same({n: record['claims'][n]['got'] for n in differing(record)}, known):
        return 'differs, expected'
    return 'no longer differs' if known and verdict == 'holds' else verdict


def twin_settled(record, twin, only_told):
    """(the verdict of a twin whose protection is out, the claims that did not notice)"""
    judge(twin, True)
    blind = unnoticed(record, twin)
    return 'unnoticed' if set(blind) - set(only_told) or len(blind) == len(record['claims']) else 'noticed', blind


class Runner:
    def __init__(self, electron, version, seconds=40, budget=900, extra=(), grace=5, clock=time.monotonic):
        self.electron, self.version, self.seconds, self.extra, self.clock = electron, version, seconds, list(extra), clock
        self.grace = grace
        self.end = clock() + budget

    def fixture(self, app, slug, launches=1, negative=False, question=False, unprotected=False):
        """{'verdict', 'claims', 'controls', 'notes'}, or {'verdict': 'INCOMPLETE', 'why'}."""
        own = tempfile.mkdtemp(prefix='fixture-')
        try:
            record = self.launches(own, app, slug, launches, negative, question, unprotected)
        except (Incomplete, OSError, subprocess.SubprocessError) as e:
            record = {'verdict': 'INCOMPLETE', 'why': str(e)}
            heard = noted(getattr(e, 'out', '')) if question else {}
            if heard:
                record['notes'] = heard
        try:
            shutil.rmtree(own)
        except OSError as e:
            why = '%s; ' % record['why'] if 'why' in record else ''
            record = dict({k: record[k] for k in ('notes',) if question and k in record}, verdict='INCOMPLETE',
                          why='%sits directory could not be removed: %s' % (why, e))
        # The directory differs from run to run, and a record is compared with the next one.
        text = json.dumps(record)
        for name in (os.path.realpath(own), own):
            text = text.replace(json.dumps(name)[1:-1], 'OWN')
        return json.loads(text)

    def launches(self, own, app, slug, launches, negative, question, unprotected):
        said = {'claims': {}, 'controls': {}, 'notes': {}}
        staged = stage(app, os.path.join(own, 'app'), unprotected)
        data, scratch = os.path.join(own, 'data'), os.path.join(own, 'scratch')
        os.mkdir(data)
        os.mkdir(scratch)
        if slug.endswith('-insecure-content'):
            certificate(scratch)
        words = ['port=%d' % free_port(), 'token=%s' % uuid.uuid4().hex, 'data=%s' % data, 'scratch=%s' % scratch]
        if slug == 'browser-window-insecure-content':
            words.append('mixedTarget=interface')
        for step in range(1, launches + 1):
            left = self.end - self.clock()
            if left <= 0:
                raise Incomplete('out of time before it could start')
            command = [self.electron] + self.extra + [staged, 'fixture=%s' % slug, 'step=%d' % step] + words
            try:
                status, out, err = launch(command, min(self.seconds, left), self.grace)
            except StillRunning as e:
                # Its last line comes after every answer, and only the quit after that. How an app ends is no part of the question
                # here: the questions that ask it do so of apps of their own.
                if not question or not whole(e.out, slug, step, self.version):
                    raise
                status, out, err = 0, e.out, ''
                said['never_ended'] = str(e).split(';')[0]
            try:
                one = answer(status, out, err, slug, step, self.version)
                if question:
                    judge(one, question=True)
            except Incomplete as e:
                e.out = out
                raise
            for key in ('claims', 'controls', 'notes'):
                for name in one[key]:
                    if name in said[key]:
                        raise Incomplete('two launches both report %r' % name)
                said[key].update(one[key])
        return dict(said, verdict=judge(said, negative, question))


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


def without_fuse(app, to, name, sign=codesign):
    """A copy of Electron.app at `to` that has one fuse off. The path of its executable."""
    fuse = FUSES[name]
    shutil.copytree(app, to, symlinks=True)
    framework = os.path.join(to, FRAMEWORK)
    with open(framework, 'r+b') as f:
        at, states = fuses(f.read())
        if len(states) <= fuse or states[fuse] != '1':
            raise Incomplete('fuse %d is not on in %r' % (fuse, states))
        f.seek(at + fuse)
        f.write(b'0')
    sign(to)
    return os.path.join(to, 'Contents/MacOS/Electron')


# ---- a run

def expectation(expected, version, about):
    """{claim: answer} where this version is known to differ, or None."""
    for one in expected['differences'] if expected else []:
        if one['about'] == about and version in one['versions']:
            return one['claims']
    return None


def run(runner, required, questions, only='', fuse=None, expected=None, say=print, keep=lambda result: None):
    """{'fixtures', 'unprotected', 'questions'}, each fixture's record. `keep` is given what there is after each one.
    With the name of a fuse, only the questions that are asked again without it."""
    result = {'fixtures': {}, 'unprotected': {}, 'questions': {}}

    def note(where, name, record):
        why = record.get('why', '')
        if 'claims' in record and record['verdict'] not in ('noticed', 'recorded'):
            why = '; '.join(['%s: got %s' % (n, json.dumps(record['claims'][n]['got'])) for n in differing(record)]
                            + record.get('told', []) + ['not noticed: ' + n for n in record.get('unnoticed', [])])
        if where == 'question' and record.get('notes'):
            wrong = went_wrong(record)
            why = '; '.join([why] * bool(why) + ['%d answers' % len(record['notes'])] * (record['verdict'] == 'INCOMPLETE')
                            + ['no answer for: ' + ', '.join(wrong)] * bool(wrong)
                            + ['every answer came, but it was %s' % record.get('never_ended')] * ('never_ended' in record))
        say('%-10s %s %s%s' % (record['verdict'], where, name, ': ' + why if why else ''))
        keep(result)

    if not fuse:
        for cls, app, slug, negative, about in slugs(required):
            if only not in '%s/%s' % (cls, slug):
                continue
            launches = required['launches'].get(about, 1)
            record = runner.fixture(app, slug, launches, negative)
            known = expectation(expected, runner.version, about)
            if 'claims' in record:
                record['told'] = sorted('%s: refused' % n for n, c in record['claims'].items()
                                        if 'one_of' in c and c['got'] == 'refused')
                record['verdict'] = settled(record, known, negative)
            result['fixtures'].setdefault(cls, {})[slug] = record
            note(cls, slug, record)
            if not negative or known or about in required['never_unprotected']:
                continue
            twin = runner.fixture(app, slug, launches, negative, unprotected=True)
            if twin['verdict'] != 'INCOMPLETE':
                if 'claims' not in record:
                    twin = {'verdict': 'INCOMPLETE', 'why': 'the protected one is INCOMPLETE, so there is nothing to compare'}
                else:
                    twin['verdict'], twin['unnoticed'] = twin_settled(record, twin, required['only_told'].get(about, {}))
            result['unprotected'].setdefault(cls, {})[slug] = twin
            note(cls, slug + ', unprotected', twin)
    apps = {q['name']: q.get('app', questions['app']) for q in questions['questions']}
    for name in asked(questions, runner.version, only, fuse):
        record = runner.fixture(apps[name], name, question=True)
        result['questions'][name] = record
        note('question', name, record)
    return result


def asked(questions, version, only, fuse=None):
    return [q['name'] for q in questions['questions'] if only in 'questions/%s' % q['name']
            and (not fuse or version in q.get('fuse_off', []) and q.get('fuse', 'file') == fuse)]


def without_each_fuse(electron, args, questions, end, own, say, keep):
    """The questions of each fuse, asked of a copy that has only that one off. One that can't be made costs no other."""
    result = {'fixtures': {}, 'unprotected': {}, 'questions': {}}
    for fuse in FUSES:
        names = asked(questions, args.version, args.only, fuse)
        if not names:
            continue
        copy = os.path.join(own, fuse, 'Electron.app')
        try:
            os.mkdir(os.path.dirname(copy))
            executable = without_fuse(electron.rpartition('/Contents/MacOS/')[0], copy, fuse)
            with open(os.path.join(copy, FRAMEWORK), 'rb') as f:
                states = fuses(f.read())[1]
            runner = Runner(executable, args.version, args.seconds, end - time.monotonic(), args.extra)
            part = run(runner, None, questions, args.only, fuse, None, say)['questions']
            result['questions'].update({name: dict(record, fuse_off=fuse, fuses=states) for name, record in part.items()})
        except (Incomplete, OSError, subprocess.SubprocessError) as e:
            result['questions'].update(nothing_ran(names, e, own, say))
        shutil.rmtree(os.path.dirname(copy), ignore_errors=True)
        keep(result)
    return result


def nothing_ran(names, error, own, say):
    why = 'nothing could run: %s' % str(error).replace(own, 'OWN')
    say('INCOMPLETE ' + why)
    return {name: {'verdict': 'INCOMPLETE', 'why': why} for name in names}


def verdicts(result):
    found = [r['verdict'] for group in ('fixtures', 'unprotected') for cls in result[group].values() for r in cls.values()]
    return found + [r['verdict'] for r in result['questions'].values()]


def summary(result, version, record):
    """(the last line, the exit status)"""
    all_of = verdicts(result)
    kinds = ('INCOMPLETE', 'differs', 'differs, expected', 'no longer differs', 'unnoticed')
    count = {v: all_of.count(v) for v in kinds}
    text = '%d run, %d INCOMPLETE, %d differ, %d differ as expected, %d no longer differ, %d unnoticed' % (
        (len(all_of),) + tuple(count[v] for v in kinds))
    if count['INCOMPLETE'] or not all_of:
        return 'fixtures %s: INCOMPLETE: %s' % (version, text), 2
    if count['differs'] or count['no longer differs'] or count['unnoticed']:
        return 'fixtures %s: FAIL: %s' % (version, text), 1
    return 'fixtures %s: %s: %s' % (version, 'RECORDED' if record else 'PASS', text), 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--electron', required=True, help='the executable; with --fuses-off, the one inside Electron.app')
    parser.add_argument('--version', required=True)
    parser.add_argument('--out')
    parser.add_argument('--record', action='store_true')
    parser.add_argument('--only', default='', help='only what has this in its name, as CLASS/SLUG or questions/NAME')
    parser.add_argument('--seconds', type=float, default=40, help='for each launch')
    parser.add_argument('--budget', type=float, default=900, help='for the whole run, in seconds')
    parser.add_argument('--extra', action='append', default=[], help='an argument for Electron itself, as --extra=--flag')
    parser.add_argument('--fuses-off', action='store_true',
                        help='ask only the questions that have a fuse_off, of copies of the app that have their fuse off')
    args = parser.parse_args(argv)
    if not re.fullmatch(r'\d+\.\d+\.\d+', args.version):
        parser.error('--version must be a whole version')

    required, questions = load('required-slugs.json'), load('questions.json')
    facts = dict(electron=args.version, macos=platform.mac_ver()[0], machine=platform.machine(), partial=bool(args.only),
                 fuse_off=args.fuses_off)
    result = {'fixtures': {}, 'unprotected': {}, 'questions': {}}

    def keep(result, whole=False):
        if not args.out:
            return
        with open(args.out + '.part', 'w', encoding='utf-8') as f:
            json.dump(dict(facts, whole=whole, **result), f, indent=1, sort_keys=True, ensure_ascii=True)
            f.write('\n')
        os.replace(args.out + '.part', args.out)

    def say(line):
        print(line, flush=True)

    keep(result)
    own = tempfile.mkdtemp(prefix='electron-')
    try:
        electron = os.path.abspath(args.electron)
        if args.fuses_off:
            result = without_each_fuse(electron, args, questions, time.monotonic() + args.budget, own, say, keep)
        else:
            app = electron.rpartition('/Contents/MacOS/')[0]
            framework = os.path.join(app, FRAMEWORK)
            if app and os.path.exists(framework):
                with open(framework, 'rb') as f:
                    facts['fuses'] = fuses(f.read())[1]
            runner = Runner(electron, args.version, args.seconds, args.budget, args.extra)
            result = run(runner, required, questions, args.only, None,
                         load('expected-differences.json') if args.record else None, say, keep)
    except (Incomplete, OSError, subprocess.SubprocessError) as e:
        # Only what comes before the first fixture ends here: a fixture's own failure is its record.
        result['questions'] = nothing_ran(asked(questions, args.version, args.only), e, own, say)
    finally:
        shutil.rmtree(own, ignore_errors=True)
    keep(result, whole=True)
    line, status = summary(result, args.version, args.record)
    print(line)
    return status


if __name__ == '__main__':
    sys.exit(main())
