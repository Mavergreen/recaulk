#!/usr/bin/env python3
# platform: host-agnostic -- stand-in programs take Electron's place; none is started
# spec: run_fixtures.py -- a fixture that hangs, fails, is silent or cannot be believed is INCOMPLETE and never passes
import hashlib
import json
import os
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_fixtures as r  # noqa: E402

REQUIRED = {'launches': {'twice': 2}, 'only_told': {}, 'never_unprotected': {'never': 'why'}, 'cells': [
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

    def fixture(self, body, slug='browser-window-x', seconds=10, budget=60, grace=5, **more):
        return r.Runner(self.program(body), '1.2.3', seconds, budget, grace=grace).fixture('a1', slug, **more)

    def incomplete(self, body, why, **more):
        got = self.fixture(body, **more)
        self.assertEqual(got['verdict'], 'INCOMPLETE', got)
        self.assertIn(why, got['why'])


class OneFixture(WithProgram):
    def test_genuine_mixed_target(self):
        body = "assert args['mixedTarget'] == 'interface'; say()"
        self.assertEqual(self.fixture(body, slug='browser-window-insecure-content')['verdict'], 'holds')
        self.assertEqual(self.fixture("assert 'mixedTarget' not in args; say()")['verdict'], 'holds')

    def test_complete(self):
        self.assertEqual(self.fixture('say()')['verdict'], 'holds')
        self.assertEqual(self.fixture("print('other output'); say()")['verdict'], 'holds')
        self.assertEqual(self.fixture("say(claims={'c': {'got': 2, 'one_of': [1, 2]}})")['verdict'], 'holds')
        self.assertEqual(self.fixture("say(claims={'c': {'got': 3, 'one_of': [1, 2]}})")['verdict'], 'differs')
        self.assertEqual(self.fixture("say(claims={'c': {'got': 1, 'want': 2}, 'd': {'got': 1, 'want': 1}})")['verdict'], 'differs')

    def test_hang(self):
        start = time.monotonic()
        self.incomplete('time.sleep(60)', 'still running after', seconds=1)
        self.incomplete('say(); time.sleep(60)', 'still running after', seconds=1)
        self.assertLess(time.monotonic() - start, 20)

    def test_a_question_that_never_ends_keeps_a_whole_answer(self):
        got = self.fixture("say(notes={'a': 1}); time.sleep(60)", question=True, seconds=1)
        self.assertEqual([got.get(k) for k in ('verdict', 'notes', 'never_ended', 'why')],
                         ['recorded', {'a': 1}, 'still running after 1 s', None])
        self.assertNotIn('never_ended', self.fixture("say(notes={'a': 1})", question=True))
        for body in ("print(json.dumps({'noted': ['a', 1]}), flush=True)", 'say(notes={})', "say(notes={'a': 1}, error='x')",
                     "say(notes={'a': 1}); say(notes={'a': 1})", "say(notes={'a': 1}, controls={'c': {'got': 1, 'want': 2}})"):
            self.incomplete(body + '; time.sleep(60)', 'still running after', question=True, seconds=1)

    def test_a_hang_takes_its_children_along(self):
        mark = os.path.join(self.own, 'child')
        self.incomplete('''
child = os.fork()
if child == 0:
    time.sleep(60)
open(%r, 'w').write(str(child))
time.sleep(60)''' % mark, 'still running', seconds=2)
        self.gone(mark)

    # `body` starts a child that outlives it, writing into the app's data as Electron's helpers do.
    LEAVES = '''
child = os.fork()
if child == 0:
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    end = time.monotonic() + %g
    while time.monotonic() < end:
        try:
            open(os.path.join(args['data'], str(time.monotonic())), 'w').close()
        except OSError:
            pass
    os._exit(0)
open(%r, 'w').write(str(child))
'''

    def test_what_a_launch_leaves_behind_is_stopped(self):
        mark = os.path.join(self.own, 'child')
        for end in ('say()', "say(error='Error: thrown'); sys.exit(1)", 'os.kill(os.getpid(), signal.SIGKILL)'):
            self.incomplete(self.LEAVES % (60, mark) + end, 'left a program running', grace=0.5)
            self.gone(mark)

    def test_a_helper_that_ends_soon_after_is_no_fault(self):
        self.assertEqual(self.fixture(self.LEAVES % (0.7, os.path.join(self.own, 'child')) + 'say()')['verdict'], 'holds')

    def test_a_directory_that_cannot_be_removed(self):
        real, r.shutil.rmtree = r.shutil.rmtree, lambda *a, **k: (_ for _ in ()).throw(OSError(66, 'Directory not empty'))
        self.addCleanup(setattr, r.shutil, 'rmtree', real)
        real_mkdtemp, r.tempfile.mkdtemp = r.tempfile.mkdtemp, lambda prefix: real_mkdtemp(prefix=prefix, dir=self.own)
        self.addCleanup(setattr, r.tempfile, 'mkdtemp', real_mkdtemp)
        self.incomplete('say()', 'could not be removed')
        self.incomplete('sys.exit(3)', 'exit status 3')

    def gone(self, mark):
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
        self.incomplete("say(controls={'k': {'got': 1, 'one_of': [1]}})", 'not a got and a want')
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


class Kept(WithProgram):
    # spec: fixtures/more/run.js -- it prints each answer as it has it, and the last line has them all again
    ONE = "print(json.dumps({'noted': ['one', 1]}), flush=True); "

    def test_an_incomplete_question_keeps_what_it_answered(self):
        for rest, notes in (('time.sleep(60)', {'one': 1}), ('sys.exit(3)', {'one': 1}),
                            ("say(notes={'one': 1, 'two': 2}, error='it broke')", {'one': 1, 'two': 2}),
                            ("say(claims={}, notes={'one': 1, 'two': 2}, controls={'k': {'got': 1, 'want': 2}})", {'one': 1, 'two': 2}),
                            ("print('{\"noted\": [')", {'one': 1})):
            got = self.fixture(self.ONE + rest, seconds=1, question=True)
            self.assertEqual((got['verdict'], got['notes']), ('INCOMPLETE', notes), rest)
        self.assertNotIn('notes', self.fixture('sys.exit(3)', question=True))
        self.assertNotIn('notes', self.fixture(self.ONE + 'sys.exit(3)'))

    def test_a_case_that_went_wrong_is_named(self):
        lines = []
        notes = {'a': 'failed: x', 'b': 'not asked: y', 'c': 'z', 'd': {'failed: ': 1}}
        self.assertEqual(r.went_wrong({'notes': notes}), ['a', 'b'])
        r.run(r.Runner(self.program('say(claims={}, notes=%r)' % notes), '1.2.3', 10), dict(REQUIRED, cells=[]), QUESTIONS, say=lines.append)
        self.assertEqual([x.split(': ', 1)[1] for x in lines], ['no answer for: a, b'] * 2)


class Stage(WithProgram):
    def read(self, *names):
        with open(os.path.join(self.own, *names), encoding='utf-8') as f:
            return f.read()

    def test_apps(self):
        for app in ('a1', 'a2', 'a3', 'questions', 'more', 'later'):
            r.stage(app, os.path.join(self.own, app))
            self.assertEqual(json.loads(self.read(app, 'package.json'))['main'], 'main.js')
            for name in ('main.js', 'run.js', 'pages/page.html'):
                self.assertTrue(os.path.exists(os.path.join(self.own, app, name)), name)
            self.assertFalse(os.path.exists(os.path.join(self.own, app, 'leaky.js')))
        self.assertEqual(self.read('later', 'run.js'), self.read('more', 'run.js'))
        self.assertNotEqual(self.read('later', 'main.js'), self.read('more', 'main.js'))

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
bad = {'c': {'got': 7, 'want': 1}}
%s'''

    def result(self, body, record=False, required=REQUIRED, **more):
        lines = []
        result = r.run(r.Runner(self.program(self.BODY % body), '1.2.3', 10), required, QUESTIONS, say=lines.append, **more)
        return result, r.summary(result, '1.2.3', record), lines

    def test_pass(self):
        result, (line, status), _ = self.result('say(claims=bad) if unprotected else say()')
        self.assertEqual((line, status), ('fixtures 1.2.3: PASS: 6 run, 0 INCOMPLETE, 0 differ, 0 differ as expected, 0 no longer differ, 0 unnoticed', 0))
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
        self.assertIn('differs    A browser-window-yes: c: got 7', lines)
        _, (line, status), _ = self.result(body, record=True)
        self.assertEqual((status, line.split(': ')[1]), (1, 'FAIL'))

    def known(self, versions=('1.2.3',), about='no', **claims):
        return {'differences': [{'about': about, 'versions': list(versions), 'claims': claims, 'reason': 'why'}]}

    def test_differs_as_expected(self):
        body = "say(claims=bad) if unprotected or name.endswith('no') else say()"
        result, (line, status), lines = self.result(body, record=True, expected=self.known(c=7))
        self.assertEqual((line, status), (
            'fixtures 1.2.3: RECORDED: 5 run, 0 INCOMPLETE, 0 differ, 1 differ as expected, 0 no longer differ, 0 unnoticed', 0))
        self.assertIn('differs, expected A browser-window-no: c: got 7', lines)
        self.assertEqual(result['unprotected'], {})
        for other in (self.known(c=7, d=7), self.known(d=7), self.known(c=8), self.known(c='7'), self.known(c=None),
                      self.known(c=7, versions=['1.2.4']), self.known(c=7, about='yes'), None):
            result, (_, status), _ = self.result(body, record=True, expected=other)
            self.assertEqual((result['fixtures']['A']['browser-window-no']['verdict'], status), ('differs', 1), other)

    def test_expected_and_no_longer_so(self):
        result, (_, status), _ = self.result('say(claims=bad) if unprotected else say()', record=True, expected=self.known(c=7))
        self.assertEqual((result['fixtures']['A']['browser-window-no']['verdict'], status), ('no longer differs', 1))

    def test_noticed_needs_another_answer(self):
        # The child-store case: both say the same wrong thing, so taking the protection out showed nothing.
        result, _, _ = self.result("say(claims=bad) if name.endswith('no') else say()")
        self.assertEqual(result['unprotected']['A']['browser-window-no']['verdict'], 'unnoticed')

    def test_every_claim_must_be_noticed_or_only_told(self):
        body = '''
two = {'c': {'got': 1, 'want': 1}, 'd': {'got': 1, 'want': 1}}
say(claims=dict(two, **bad)) if unprotected else say(claims=two)'''
        result, (_, status), lines = self.result(body)
        twin = result['unprotected']['A']['browser-window-no']
        self.assertEqual((twin['verdict'], twin['unnoticed'], status), ('unnoticed', ['d'], 1))
        self.assertTrue([l for l in lines if l.endswith('not noticed: d')], lines)
        for told, verdict in (({'d': 'why'}, 'noticed'), ({'c': 'why'}, 'unnoticed')):
            result, _, _ = self.result(body, required=dict(REQUIRED, only_told={'no': told}))
            self.assertEqual(result['unprotected']['A']['browser-window-no']['verdict'], verdict)
        gone = "say(claims={'e': {'got': 7, 'want': 1}}) if unprotected else say()"
        self.assertEqual(self.result(gone)[0]['unprotected']['A']['browser-window-no']['verdict'], 'unnoticed')
        none = "say(claims={'c': {'got': 1, 'want': 1}}) if unprotected else say()"
        result, _, _ = self.result(none, required=dict(REQUIRED, only_told={'no': {'c': 'why'}}))
        self.assertEqual(result['unprotected']['A']['browser-window-no']['verdict'], 'unnoticed')

    def test_a_refusal_is_told(self):
        said = "{'child': {'got': '%s', 'one_of': ['refused', 'nothing']}}"
        for got, told in (('refused', ['child: refused']), ('nothing', [])):
            result, _, lines = self.result('say(claims=%s)' % (said % got))
            self.assertEqual(result['fixtures']['A']['browser-window-yes']['told'], told)
            self.assertEqual('holds      A browser-window-yes: child: refused' in lines, bool(told))

    def test_another_answer_that_is_allowed_is_not_noticed(self):
        said = "{'c': {'got': 'nothing' if unprotected else 'refused', 'one_of': ['refused', 'nothing']}}"
        result, _, _ = self.result('say(claims=%s)' % said)
        self.assertEqual(result['unprotected']['A']['browser-window-no']['verdict'], 'unnoticed')

    def test_nothing_to_compare_with(self):
        result, _, _ = self.result("say(claims=bad) if unprotected else sys.exit(1)")
        self.assertEqual(result['unprotected']['A']['browser-window-no']['verdict'], 'INCOMPLETE')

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
        result, (_, status), _ = self.result('say()', fuse='file')
        self.assertEqual((list(result['questions']), result['fixtures'], status), (['asked'], {}, 0))

    def test_main_writes_the_record(self):
        out = os.path.join(self.own, 'out.json')
        program = self.program('assert "--flag" in sys.argv\nsay(claims={})')
        base = ['--electron', program, '--version', '1.2.3', '--extra=--flag', '--only', 'questions/st', '--out', out]
        status = self.main(base)
        with open(out) as f:
            got = json.load(f)
        self.assertEqual((status, got['electron'], got['partial'], got['whole'], got['questions']['style']['verdict']),
                         (0, '1.2.3', True, True, 'recorded'))

    def main(self, arguments):
        sys.stdout, real = open(os.devnull, 'w'), sys.stdout
        try:
            return r.main(arguments)
        finally:
            sys.stdout.close()
            sys.stdout = real

    def test_the_expected_differences_count_only_with_record(self):
        # spec: run_fixtures.py --record -- our own runtime must not pass for granting what genuine Electron grants
        out = os.path.join(self.own, 'out.json')
        one = next(d for d in r.load('expected-differences.json')['differences'] if d['about'] == 'permission')
        program = self.program('''
claims = %r
say(electron=%r, claims={n: {'got': got, 'want': 'denied'} for n, got in claims.items()})''' % (one['claims'], one['versions'][0]))
        for flag, want in (([], (1, 'differs')), (['--record'], (0, 'differs, expected'))):
            status = self.main(['--electron', program, '--version', one['versions'][0], '--out', out,
                                '--only', 'A1-sandboxed/browser-window-permission'] + flag)
            with open(out) as f:
                got = json.load(f)
            self.assertEqual((status, got['fixtures']['A1-sandboxed']['browser-window-permission']['verdict']), want, flag)

    def test_the_record_grows(self):
        out, seen = os.path.join(self.own, 'out.json'), os.path.join(self.own, 'seen')
        program = self.program('''
with open(%r) as f, open(%r, 'a') as seen:
    now = json.load(f)
    seen.write('%%d %%s\\n' %% (len(now['questions']), now['whole']))
say(claims={})''' % (out, seen))
        self.main(['--electron', program, '--version', '1.2.3', '--only', 'questions/c', '--out', out])
        with open(seen) as f:
            self.assertEqual(f.read(), '0 False\n1 False\n')

    def test_a_failed_fuse_leaves_a_record(self):
        out = os.path.join(self.own, 'out.json')
        for electron in ('nothing/Electron.app/Contents/MacOS/Electron', 'nothing'):
            status = self.main(['--electron', os.path.join(self.own, electron), '--version', '44.12.2', '--fuses-off', '--out', out])
            with open(out) as f:
                got = json.load(f)
            self.assertEqual((status, got['whole'], got['fuse_off'], list(got['questions'])), (2, True, True, sorted(['fetch-file', 'nodes', 'signals'])))
            for one in got['questions'].values():
                self.assertEqual(one['verdict'], 'INCOMPLETE')
                self.assertIn('nothing could run', one['why'])

    def test_each_fuse_has_its_own_copy(self):
        app, out = Fuse.app(self), os.path.join(self.own, 'out.json')
        os.rename(self.program("say(electron='44.12.2', claims={}, notes={'at': os.path.basename(os.path.dirname(__file__))})"),
                  os.path.join(app, 'Contents/MacOS/Electron'))
        r.without_fuse.__defaults__, kept = ((lambda to: None),), r.without_fuse.__defaults__
        self.addCleanup(setattr, r.without_fuse, '__defaults__', kept)
        status = self.main(['--electron', os.path.join(app, 'Contents/MacOS/Electron'), '--version', '44.12.2', '--fuses-off', '--out', out])
        with open(out) as f:
            got = json.load(f)['questions']
        self.assertEqual({n: (x['verdict'], x['fuse_off'], x['fuses']) for n, x in got.items()},
                         {'fetch-file': ('recorded', 'file', '101100001'), 'nodes': ('recorded', 'node_options', '100100011'),
                          'signals': ('recorded', 'inspect', '101000011')})
        self.assertEqual(status, 0)


class Fuse(WithProgram):
    def app(self, states=b'101100011', times=1, version=1):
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
        self.assertEqual(r.without_fuse(app, to, 'file', signed.append), os.path.join(to, 'Contents/MacOS/Electron'))
        with open(os.path.join(to, r.FRAMEWORK), 'rb') as f:
            after = f.read()
        self.assertEqual((r.fuses(before)[1], r.fuses(after)[1], signed), ('101100011', '101100001', [to]))
        self.assertEqual([i for i in range(len(before)) if before[i] != after[i]], [r.fuses(before)[0] + 7])
        self.assertEqual(len(before), len(after))
        with open(os.path.join(app, r.FRAMEWORK), 'rb') as f:
            self.assertEqual(f.read(), before)
        self.assertTrue(os.path.islink(os.path.join(to, 'Contents/Frameworks/Electron Framework.framework/Versions/Current')))

    def refuses(self, **more):
        signed = []
        with self.assertRaises(r.Incomplete):
            r.without_fuse(self.app(**more), os.path.join(self.own, 'copy.app'), 'file', signed.append)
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
