#!/usr/bin/env python3
# platform: host-agnostic -- stand-in programs take Electron's place; none is started
# spec: run_fixtures.py -- a fixture that hangs, fails, is silent or cannot be believed is INCOMPLETE and never passes
import hashlib
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_fixtures as r  # noqa: E402

REQUIRED = {'launches': {'twice': 2}, 'always_unprotected': {'never': 'why'}, 'cells': [
    {'class': 'A', 'app': 'a1', 'kind': 'browser-window', 'positive': ['yes'], 'negative': ['no', 'never']}]}
QUESTIONS = {'app': 'questions', 'questions': [{'name': 'asked', 'fuse_off': ['1.2.3']}, {'name': 'other'}]}
YES = {'got': 1, 'want': 1}
NO = {'got': 1, 'want': 2}

# The program: `body` sees args (the words as a dict), app (the staged directory) and say(**changes).
PROGRAM = '''#!%s
import json, os, signal, sys, time
app = next(a for a in sys.argv[1:] if not a.startswith('-'))
args = dict(a.split('=', 1) for a in sys.argv[1:] if '=' in a and not a.startswith('-'))
def say(**changes):
    line = {'fixture': args['fixture'], 'step': int(args['step']), 'electron': '1.2.3', 'claims': {'c': {'got': 1, 'want': 1}},
            'controls': {'k': {'got': 1, 'want': 1}}, 'notes': {'n': 1}, 'error': None}
    line.update(changes)
    print(json.dumps(line), flush=True)
'''


class WithProgram(unittest.TestCase):
    def setUp(self):
        own = tempfile.TemporaryDirectory(prefix='test-run-fixtures-')
        self.addCleanup(own.cleanup)
        self.own = own.name

    def program(self, body, name='program'):
        path = os.path.join(self.own, name)
        with open(path, 'w') as f:
            f.write(PROGRAM % sys.executable + body + '\n')
        os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)
        return path

    def fixture(self, body, slug='browser-window-x', seconds=10, budget=60, **more):
        return r.Runner(self.program(body), '1.2.3', seconds, budget).fixture('a1', slug, **more)

    def incomplete(self, body, why, **more):
        got = self.fixture(body, **more)
        self.assertEqual(got['verdict'], 'INCOMPLETE', got)
        self.assertIn(why, got['why'])


class OneFixture(WithProgram):
    def test_complete(self):
        self.assertEqual(self.fixture('say()')['verdict'], 'holds')
        self.assertEqual(self.fixture("print('other output'); say()")['verdict'], 'holds')
        self.assertEqual(self.fixture("say(claims={'c': {'got': 1, 'want': 2}, 'd': {'got': 1, 'want': 1}})")['verdict'], 'differs')

    def test_hang(self):
        start = time.monotonic()
        self.incomplete('time.sleep(60)', 'still running after', seconds=1)
        self.incomplete('say(); time.sleep(60)', 'still running after', seconds=1)
        self.assertLess(time.monotonic() - start, 20)

    def test_a_hang_takes_its_children_along(self):
        mark = os.path.join(self.own, 'child')
        self.incomplete('''
child = os.fork()
if child == 0:
    time.sleep(60)
open(%r, 'w').write(str(child))
time.sleep(60)''' % mark, 'still running', seconds=2)
        with open(mark) as f:
            child = int(f.read())
        for _ in range(100):
            try:
                os.kill(child, 0)
            except ProcessLookupError:
                return
            time.sleep(0.05)
        self.fail('the child is still there')

    def test_failure(self):
        self.incomplete('sys.exit(3)', 'exit status 3')
        self.incomplete('say(); sys.exit(3)', 'exit status 3')
        self.incomplete('say(); os.kill(os.getpid(), signal.SIGTERM)', 'exit status -15')
        self.incomplete("sys.stderr.write('the reason'); sys.exit(1)", 'the reason')
        self.incomplete("say(error='Error: thrown'); sys.exit(1)", 'it failed: Error: thrown')
        self.incomplete("say(error='Error: thrown')", 'it failed: Error: thrown')

    def test_silence(self):
        self.incomplete('pass', 'printed 0 answers')
        self.incomplete("print('all good')", 'printed 0 answers')
        self.incomplete('say(); say()', 'printed 2 answers')

    def test_no_such_program(self):
        got = r.Runner(os.path.join(self.own, 'nothing'), '1.2.3').fixture('a1', 'x')
        self.assertEqual(got['verdict'], 'INCOMPLETE')

    def test_unbelievable(self):
        self.incomplete('print(\'{"fixture": \')', 'not JSON')
        self.incomplete("say(fixture='another')", 'fixture')
        self.incomplete('say(step=2)', 'step')
        self.incomplete("say(electron='1.2.4')", 'electron')
        self.incomplete('say(claims=None)', 'no claims')
        self.incomplete('say(claims={})', 'claims nothing')
        self.incomplete("say(claims={'c': {'got': 1}})", 'not a got and a want')
        self.incomplete("say(controls={'k': 1})", 'not a got and a want')

    def test_controls(self):
        self.incomplete("say(controls={'k': {'got': 1, 'want': 2}})", 'its control failed: k')
        self.incomplete('say(controls={})', 'without a control', negative=True)
        self.assertEqual(self.fixture('say(controls={})')['verdict'], 'holds')

    def test_kinds_of_value_are_told_apart(self):
        for got, want in ((True, 1), (0, False), (None, 'null'), ([], None), ('1', 1), ([1, 2], [2, 1])):
            self.assertFalse(r.same(got, want), (got, want))
        self.assertTrue(r.same({'a': 1, 'b': [None]}, {'b': [None], 'a': 1}))

    def test_question(self):
        self.assertEqual(self.fixture('say(claims={})', question=True)['verdict'], 'recorded')
        self.incomplete('say(claims={}, notes={})', 'recorded nothing', question=True)
        self.incomplete("say(controls={'k': {'got': 1, 'want': 2}})", 'control failed', question=True)

    def test_two_launches_share_their_data(self):
        body = '''
f = os.path.join(args['data'], 'kept')
if args['step'] == '1':
    open(f, 'w').write(args['port'] + args['token'])
    say(claims={}, controls={'first': {'got': 1, 'want': 1}}, notes={})
else:
    say(claims={'kept': {'got': open(f).read() == args['port'] + args['token'], 'want': True}}, controls={}, notes={})'''
        got = self.fixture(body, launches=2)
        self.assertEqual((got['verdict'], list(got['controls'])), ('holds', ['first']), got)
        self.incomplete("sys.exit(0 if args['step'] == '1' and not say() else 4)", 'exit status 4', launches=2)
        self.incomplete('say()', 'both report', launches=2)

    def test_out_of_time(self):
        self.incomplete('say()', 'out of time', budget=0)
        start = time.monotonic()
        self.incomplete('time.sleep(60)', 'still running after', budget=1)
        self.assertLess(time.monotonic() - start, 5)

    def test_the_directory_is_not_in_the_record(self):
        got = self.fixture("say(notes={'where': args['data'], 'real': os.path.realpath(app)})")
        self.assertEqual(got['notes'], {'where': 'OWN/data', 'real': 'OWN/app'})


class Stage(WithProgram):
    def read(self, *names):
        with open(os.path.join(self.own, *names), encoding='utf-8') as f:
            return f.read()

    def test_apps(self):
        for app in ('a1', 'a2', 'a3', 'questions'):
            r.stage(app, os.path.join(self.own, app))
            self.assertEqual(json.loads(self.read(app, 'package.json'))['main'], 'main.js')
            for name in ('main.js', 'run.js', 'pages/page.html'):
                self.assertTrue(os.path.exists(os.path.join(self.own, app, name)), name)
            self.assertFalse(os.path.exists(os.path.join(self.own, app, 'leaky.js')))

    def test_unprotected(self):
        r.stage('a1', os.path.join(self.own, 'app'), unprotected=True)
        self.assertEqual(json.loads(self.read('app', 'package.json'))['main'], 'unprotected.js')
        self.assertIn('Class A1-sandboxed', self.read('app', 'class-preferences.js'))
        self.assertIn("exposeInMainWorld('api'", self.read('app', 'leaky.js'))
        self.assertNotIn('/* PRELOAD */', self.read('app', 'leaky.js'))


class WholeRun(WithProgram):
    # `unprotected` is what the staged app shows when a protection is out.
    BODY = '''
unprotected = os.path.exists(os.path.join(app, 'leaky.js'))
name = args['fixture']
bad = {'c': {'got': 1, 'want': 2}}
%s'''

    def result(self, body, record=False, **more):
        lines = []
        result = r.run(r.Runner(self.program(self.BODY % body), '1.2.3', 10), REQUIRED, QUESTIONS, say=lines.append, **more)
        return result, r.summary(result, '1.2.3', record), lines

    def test_pass(self):
        result, (line, status), _ = self.result('say(claims=bad) if unprotected else say()')
        self.assertEqual((line, status), ('fixtures 1.2.3: PASS: 6 run, 0 INCOMPLETE, 0 differ, 0 unnoticed', 0))
        self.assertEqual(result['unprotected']['A']['browser-window-no']['verdict'], 'noticed')
        self.assertEqual(list(result['unprotected']['A']), ['browser-window-no'])

    def test_unnoticed(self):
        for record in (False, True):
            result, (line, status), _ = self.result('say()', record)
            self.assertEqual((status, line.split(': ')[1]), (1, 'FAIL'))
            self.assertEqual(result['unprotected']['A']['browser-window-no']['verdict'], 'unnoticed')

    def test_differs(self):
        body = "say(claims=bad) if unprotected or name.endswith('yes') else say()"
        _, (line, status), lines = self.result(body)
        self.assertEqual((status, line.split(': ')[1]), (1, 'FAIL'))
        self.assertIn('differs    A browser-window-yes: c: got 1, want 2', lines)
        _, (line, status), _ = self.result(body, record=True)
        self.assertEqual((line, status), ('fixtures 1.2.3: RECORDED: 6 run, 0 INCOMPLETE, 1 differ, 0 unnoticed', 0))

    def test_one_incomplete_is_enough(self):
        for who in ("name.endswith('yes')", 'unprotected', "name == 'asked'"):
            for record in (False, True):
                _, (line, status), _ = self.result(
                    '(%s) and sys.exit(1)\nsay(claims=bad) if unprotected else say()' % who, record)
                self.assertEqual((status, line.split(': ')[1]), (2, 'INCOMPLETE'), who)

    def test_nothing_run_is_incomplete(self):
        result, (_, status), _ = self.result('say()', only='no such name')
        self.assertEqual((r.verdicts(result), status), ([], 2))

    def test_fuse_off_asks_only_its_questions(self):
        result, (_, status), _ = self.result('say()', fuse_off=True)
        self.assertEqual((list(result['questions']), result['fixtures'], status), (['asked'], {}, 0))

    def test_main_writes_the_record(self):
        out = os.path.join(self.own, 'out.json')
        program = self.program('assert "--flag" in sys.argv\nsay(claims={})')
        base = ['--electron', program, '--version', '1.2.3', '--extra=--flag', '--only', 'questions/st', '--out', out]
        sys.stdout, real = open(os.devnull, 'w'), sys.stdout
        try:
            status = r.main(base)
        finally:
            sys.stdout.close()
            sys.stdout = real
        with open(out) as f:
            got = json.load(f)
        self.assertEqual((status, got['electron'], got['partial'], got['questions']['style']['verdict']), (0, '1.2.3', True, 'recorded'))


class Fuse(WithProgram):
    def app(self, states=b'100011010', times=1, version=1):
        app = os.path.join(self.own, 'Electron.app')
        framework = os.path.join(app, r.FRAMEWORK)
        os.makedirs(os.path.dirname(framework))
        os.makedirs(os.path.join(app, 'Contents/MacOS'))
        with open(framework, 'wb') as f:
            f.write(b'before' + (r.FUSE_SENTINEL + bytes([version, len(states)]) + states) * times + b'after')
        os.symlink('A', os.path.join(app, 'Contents/Frameworks/Electron Framework.framework/Versions/Current'))
        return app

    def test_off(self):
        app, to, signed = self.app(), os.path.join(self.own, 'copy.app'), []
        with open(os.path.join(app, r.FRAMEWORK), 'rb') as f:
            before = f.read()
        self.assertEqual(r.without_file_fuse(app, to, signed.append), os.path.join(to, 'Contents/MacOS/Electron'))
        with open(os.path.join(to, r.FRAMEWORK), 'rb') as f:
            after = f.read()
        self.assertEqual((r.fuses(before)[1], r.fuses(after)[1], signed), ('100011010', '100011000', [to]))
        self.assertEqual([i for i in range(len(before)) if before[i] != after[i]], [r.fuses(before)[0] + 7])
        self.assertEqual(len(before), len(after))
        with open(os.path.join(app, r.FRAMEWORK), 'rb') as f:
            self.assertEqual(f.read(), before)
        self.assertTrue(os.path.islink(os.path.join(to, 'Contents/Frameworks/Electron Framework.framework/Versions/Current')))

    def refuses(self, **more):
        signed = []
        with self.assertRaises(r.Incomplete):
            r.without_file_fuse(self.app(**more), os.path.join(self.own, 'copy.app'), signed.append)
        self.assertEqual(signed, [])

    def test_already_off(self):
        self.refuses(states=b'100011000')

    def test_not_there(self):
        self.refuses(states=b'1000110')

    def test_no_sentinel(self):
        self.refuses(times=0)

    def test_two_sentinels(self):
        self.refuses(times=2)

    def test_another_version(self):
        self.refuses(version=2)


class Fetch(WithProgram):
    # spec: fetch-genuine.sh -- nothing is unpacked unless it is what genuine.pins says
    def fetch(self, pin, version='28.3.3'):
        release = os.path.join(self.own, 'releases/v28.3.3')
        os.makedirs(release)
        name = os.path.join(release, 'electron-v28.3.3-darwin-arm64.zip')
        with zipfile.ZipFile(name, 'w') as z:
            one = zipfile.ZipInfo('Electron.app/Contents/MacOS/Electron')
            one.external_attr = 0o100755 << 16
            z.writestr(one, '#!/bin/sh\n')
        script = shutil.copy(os.path.join(r.HERE, 'fetch-genuine.sh'), self.own)
        with open(name, 'rb') as f, open(os.path.join(self.own, 'genuine.pins'), 'w') as pins:
            pins.write('28.3.3 arm64 %s\n' % (pin or hashlib.sha256(f.read()).hexdigest()))
        out = os.path.join(self.own, 'out')
        got = subprocess.run(['sh', script, version, 'arm64', out], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             universal_newlines=True, env=dict(os.environ, ELECTRON_RELEASES='file://' + os.path.dirname(release)))
        return got, os.path.join(os.path.realpath(out), version, 'Electron.app')

    def test_as_pinned(self):
        got, app = self.fetch(None)
        self.assertEqual((got.returncode, os.path.realpath(got.stdout.strip())), (0, app + '/Contents/MacOS/Electron'), got.stderr)

    def test_not_as_pinned(self):
        got, app = self.fetch('0' * 64)
        self.assertEqual((got.returncode, got.stdout, os.path.exists(app)), (1, '', False))
        self.assertIn('not the pinned', got.stderr)

    def test_no_pin(self):
        got, app = self.fetch(None, '28.3.4')
        self.assertEqual((got.returncode, os.path.exists(app)), (1, False))
        self.assertIn('no pin', got.stderr)


if __name__ == '__main__':
    unittest.main()
