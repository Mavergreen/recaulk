#!/bin/sh
# platform: host-agnostic -- python3, and git where there is a repository; reads files as text, no network
# spec: .github/workflows/electron-genuine.yml -- the job that runs genuine Electron on a macOS runner starts only when a
#       person dispatches it, and nothing else in the repository starts it or runs its steps
set -eu
cd "$(dirname "$0")/.."
exec python3 -B - <<'PY'
import os, re, subprocess, sys

NAME = 'electron-genuine.yml'
GATE = "    if: github.event_name == 'workflow_dispatch' && github.event.sender.type == 'User'"
PINS = [l.split() for l in open('electron/tests/stage2/genuine.pins') if not l.startswith('#')]
NAMES = r'electron-genuine|run_fixtures|fetch-genuine'
# What may name them: the job, its test, what documents it, and the fixtures themselves.
MAY = re.compile(r'(\.github/workflows/electron-genuine\.yml|tests/electron-genuine-workflow\.sh|tests/electron-fixtures\.sh'
                 r'|tests/plain-tests\.txt|INGREDIENTS\.md|electron/tests/stage2/.*)')
JOB_KEYS = {'if', 'needs', 'runs-on', 'timeout-minutes', 'env', 'steps'}
STEP_KEYS = {'name', 'if', 'run', 'uses', 'with'}
USES = {'actions/checkout@v7', 'actions/upload-artifact@v7'}
ENV = ['      RUN: electron/tests/stage2/run_fixtures.py']
EXPRESSIONS = {'!cancelled()', 'runner.temp'}
# Whole commands: a list of programs would let any script of the repository through.
COMMANDS = [re.compile(c) for c in (
    r'set -eu', r'mkdir "\$RUNNER_TEMP/answers"', r'for v in [\d. ]+', r'done',
    r'sh tests/electron-(fixtures|fixture-flows)\.sh',
    r'do sh electron/tests/stage2/fetch-genuine\.sh "\$v" arm64 "\$RUNNER_TEMP/genuine"',
    r'python3 -B "\$RUN" --record --version [\d.]+ --extra=--use-mock-keychain( --budget \d+)?( --fuses-off)?'
    r' --electron "\$RUNNER_TEMP/genuine/[\d.]+/Electron\.app/Contents/MacOS/Electron" --out "\$RUNNER_TEMP/answers/[\w.-]+\.json"',
    r'test "\$GITHUB_ACTIONS" = true && defaults write com\.github\.Electron ApplePersistenceIgnoreState -bool YES')]
# It changes the settings of the user who runs it, so it stands in the job only, and every file that names it is seen here.
SETTING = r'ApplePersistenceIgnoreState|defaults +write +(-app +)?["\']?com\.github\.Electron'
# What macOS then says on Electron's stderr, which a record of a question that was cut short has. Nothing runs a record.
RECORD = re.compile(r'electron/tests/stage2/expected/[\d.]+(-fuse-off)?\.json')
TOLD = 'ApplePersistenceIgnoreState: Existing state will not be touched.'


def files():
    try:
        got = subprocess.run(['git', 'ls-files', '-co', '--exclude-standard'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if got.returncode == 0 and got.stdout:
            return got.stdout.decode('utf-8', 'replace').splitlines()
    except OSError:
        pass
    return [os.path.join(d, n)[2:] for d, _, names in os.walk('.') for n in names]


def text_of(f):
    try:
        with open(f, encoding='utf-8', errors='replace') as g:
            return g.read()
    except OSError:
        return ''


others = {f: t for f in files() for t in [text_of(f)] if re.search(NAMES + '|' + SETTING, t)}
mine = open('.github/workflows/' + NAME).read()


def problems(text, others):
    lines = [l.rstrip() for l in text.splitlines() if l.strip() and not l.lstrip().startswith('#')]
    top = [l for l in lines if not l.startswith(' ')]
    found = []
    if top != ['name: electron-genuine', 'on:', 'permissions:', 'concurrency:', 'jobs:']:
        found.append('its top level is %s' % top)
        return found
    on = lines[lines.index('on:') + 1:lines.index('permissions:')]
    if on != ['  workflow_dispatch:']:
        found.append('it starts on %s, not only on a dispatch' % on)
    if lines[lines.index('permissions:') + 1:lines.index('concurrency:')] != ['  contents: read']:
        found.append('it may do more than read the repository')
    jobs = {}
    for l in lines[lines.index('jobs:') + 1:]:
        if re.fullmatch(r'  [\w-]+:', l):
            job = jobs.setdefault(l.strip(' :'), [])
        else:
            job.append(l)
    if list(jobs) != ['flows', 'genuine']:
        found.append('its jobs are %s' % list(jobs))
        return found
    for name, job in jobs.items():
        if [l for l in job if l.startswith('    if:')] != [GATE]:
            found.append('%s runs for others than a person who dispatched it' % name)
        # A list of what is there, not of what is wrong: a matrix, a container or a secret needs no rule of its own.
        keys = {l.split(':')[0].strip() for l in job if re.match(r'    \S', l)}
        steps = {m.group(1) for l in job for m in [re.match(r'      (?:- |  )([\w-]+):', l)] if m}
        uses = {m.group(1) for l in job for m in [re.search(r'\buses: *(.*)', l)] if m}
        if not keys <= JOB_KEYS or not steps <= STEP_KEYS or not uses <= USES:
            found.append('%s has more than it needs: %s' % (name, sorted((keys - JOB_KEYS) | (steps - STEP_KEYS) | (uses - USES))))
        given = set(re.findall(r'\$\{\{ *(.*?) *\}\}', '\n'.join(job)))
        if not given <= EXPRESSIONS:
            found.append('%s asks for %s' % (name, sorted(given - EXPRESSIONS)))
        at = job.index('    env:') + 1 if '    env:' in job else None
        env = job[at:job.index('    steps:')] if at else []
        if env != (ENV if name == 'genuine' else []):
            found.append('%s has the environment %s' % (name, env))
        if re.search(r'secrets|github\.token|GITHUB_TOKEN', '\n'.join(job)):
            found.append('%s asks for a secret' % name)
        if job.count('          persist-credentials: false') != sum('uses: actions/checkout@' in l for l in job):
            found.append('%s leaves the token where a program finds it' % name)
        first = [l.split('run:', 1)[1].strip() for l in job if re.search(r'\brun: *[^|> ]', l)]
        blocks = re.split(r'\n(?= {0,9}\S)', '\n'.join(job))
        for b in blocks:
            head, _, body = b.partition('\n')
            if re.search(r'\brun: *\|', head):
                first += [l.strip() for l in body.split('\n')]
            elif re.search(r'\brun: *>-', head):
                first.append(body.strip())
        commands = [' '.join(c.split()) for line in first for c in line.split(';')]
        bad = [c for c in commands if not any(allowed.fullmatch(c) for allowed in COMMANDS)]
        if bad:
            found.append('%s runs what it has no need of: %s' % (name, bad))
    limits = {n: [int(l.split(':')[1]) for l in job if re.fullmatch(r'    timeout-minutes: \d+', l)] for n, job in jobs.items()}
    if limits != {'flows': [10], 'genuine': [35]}:
        found.append('its time limits are %s' % limits)
    if '    runs-on: ubuntu-latest' not in jobs['flows']:
        found.append('flows is not on Linux')
    if '    runs-on: macos-26' not in jobs['genuine'] or '    needs: [flows]' not in jobs['genuine']:
        found.append('genuine is not the one macOS job, after flows')
    body = '\n'.join(jobs['genuine'])
    for version, arch, _ in PINS:
        if '--version %s ' % version not in body or 'genuine/%s/Electron.app' % version not in body or arch != 'arm64':
            found.append('it does not run the pinned %s' % version)
    budgets = [int(n) for n in re.findall(r'--budget (\d+)', body)]
    if len(budgets) != body.count('python3 ') or sum(budgets) > 28 * 60:
        found.append('its runs may take %s s, more than leaves time to upload' % budgets)
    if '--fuses-off' not in body:
        found.append('it does not ask with the fuse off')
    if re.search(r'curl|wget|continue-on-error', body):
        found.append('it fetches without a pin, or hides a failure')
    if not re.search(r'upload-artifact@v\d+\n        if: always\(\)', body):
        found.append('an incomplete run would lose its answers')
    for f, t in others.items():
        if re.search(NAMES, t) and not MAY.fullmatch(f):
            found.append('%s mentions it' % f)
        if re.search(SETTING, t.replace(TOLD, '') if RECORD.fullmatch(f) else t) and f not in ('.github/workflows/' + NAME, 'tests/electron-genuine-workflow.sh'):
            found.append('%s has the setting for the runner' % f)
    first = body.find('defaults write')
    if not 0 <= first < body.find('python3 '):
        found.append('windows may be opened again')
    return found


bad = problems(mine, others)
if bad:
    sys.exit('FAIL: ' + '; '.join(bad))


def edit(old, new, count=1):
    assert old in mine, old
    return mine.replace(old, new, count)


D = 'on:\n  workflow_dispatch:\n'
later = mine.rindex(GATE)
mutants = {
    'a push': edit(D, D + '  push:\n    branches: [main]\n'),
    'a pull request': edit(D, D + '  pull_request:\n'),
    'a schedule': edit(D, D + "  schedule:\n    - cron: '0 0 * * *'\n"),
    'another workflow calls it': edit(D, D + '  workflow_call:\n'),
    'a release': edit(D, 'on:\n  release:\n'),
    'a list of events': edit(D, 'on: [workflow_dispatch, push]\n'),
    'no gate on flows': edit(GATE + '\n', ''),
    'no gate on genuine': mine[:later] + mine[later + len(GATE) + 1:],
    'a gate that a bot passes': edit(" && github.event.sender.type == 'User'", '', 2),
    'a gate with an or': edit("type == 'User'", "type == 'User' || true", 2),
    'macOS before Linux': edit('    needs: [flows]\n', ''),
    'a third job': mine + '  more:\n    runs-on: macos-26\n',
    'more permission': edit('  contents: read', '  contents: write'),
    'a job\'s own permission': edit('    timeout-minutes: 10\n', '    timeout-minutes: 10\n    permissions: write-all\n'),
    'a fetch with no pin': edit('          mkdir "$RUNNER_TEMP/answers"', '          curl -O https://example.org/x'),
    'a version left out': edit('--version 28.3.3 ', '--version 44.12.2 '),
    'no fuse off': edit(' --fuses-off', ''),
    'a hidden failure': edit('    timeout-minutes: 35\n', '    timeout-minutes: 35\n    continue-on-error: true\n'),
    'no time limit': edit('    timeout-minutes: 35\n', ''),
    'a longer time limit': edit('    timeout-minutes: 35\n', '    timeout-minutes: 360\n'),
    'a matrix': edit('    runs-on: macos-26\n', '    strategy:\n      matrix:\n        n: [1, 2, 3]\n    runs-on: macos-26\n'),
    'a secret': edit('      RUN: electron', '      KEY: ${{secrets.X}}\n      RUN: electron'),
    'a secret by its name': edit('      RUN: electron', "      KEY: ${{ secrets['X'] }}\n      RUN: electron"),
    'credentials kept': edit('persist-credentials: false', 'persist-credentials: true'),
    'credentials kept by default': edit('        with:\n          persist-credentials: false\n', ''),
    'another way to fetch': edit('          mkdir "$RUNNER_TEMP/answers"', '          npx electron@28'),
    'another way to fetch, later in a line': edit('mkdir "$RUNNER_TEMP/answers"', 'mkdir "$RUNNER_TEMP/answers" && npx electron@28'),
    'another action': edit('uses: actions/checkout@v7', 'uses: someone/setup-electron@v1'),
    'a program after a semicolon': edit('          set -eu\n', '          set -eu; npx electron@28\n'),
    'another script of the repository': edit('          set -eu\n', '          set -eu\n          sh build/cut.sh\n'),
    'another script in flows': edit('sh tests/electron-fixtures.sh', 'sh build/cut.sh'),
    'the token by its name': edit('persist-credentials: false\n', "persist-credentials: false\n          token: ${{ github['token'] }}\n"),
    'another place to fetch from': edit('      RUN: electron', '      ELECTRON_RELEASES: https://example.org\n      RUN: electron'),
    'another place, in the line': edit('do sh electron', 'do ELECTRON_RELEASES=https://example.org sh electron'),
    'another place, for every job': edit('\njobs:\n', '\nenv:\n  ELECTRON_RELEASES: https://example.org\njobs:\n'),
    'another runner': edit('RUN: electron/tests/stage2/run_fixtures.py', 'RUN: build/cut.py'),
    'a longer budget': edit('--budget 700', '--budget 7000'),
    'no budget': edit(' --budget 700', ''),
    'the setting on any Mac': edit('test "$GITHUB_ACTIONS" = true && ', ''),
    'another setting': edit('ApplePersistenceIgnoreState', 'Other'),
    'no setting': edit('        run: test "$GITHUB_ACTIONS" = true && defaults write com.github.Electron ApplePersistenceIgnoreState -bool YES\n', ''),
    'answers lost': edit('        if: always()\n', ''),
}
missed = [n for n, t in mutants.items() if not problems(t, others)]
elsewhere = {'.github/workflows/release.yml': 'gh workflow run electron-genuine.yml', 'Makefile': 'gh workflow run electron-genuine.yml',
             'build/x.sh': 'python3 electron/tests/stage2/run_fixtures.py', 'tests/x.sh': 'sh electron/tests/stage2/fetch-genuine.sh',
             'electron/tests/stage2/x.sh': 'defaults write com.github.Electron ApplePersistenceIgnoreState -bool YES',
             'electron/tests/stage2/y.py': "['defaults', 'write', d, 'ApplePersistenceIgnoreState']",
             'electron/tests/stage2/expected/1.2.3.json': TOLD + ' defaults write com.github.Electron ApplePersistenceIgnoreState -bool YES',
             'electron/tests/stage2/z.py': TOLD,
             '.github/actions/x/action.yml': 'gh api repos/x/actions/workflows/electron-genuine.yml/dispatches'}
missed += [f + ' starts it' for f, line in elsewhere.items() if not problems(mine, dict(others, **{f: line}))]
if missed:
    sys.exit('FAIL: not noticed: ' + '; '.join(missed))
print('electron-genuine-workflow OK: %d changes noticed' % (len(mutants) + len(elsewhere)))
PY
