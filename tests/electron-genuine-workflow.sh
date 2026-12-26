#!/bin/sh
# platform: host-agnostic -- python3; reads the workflows as text, no network
# spec: .github/workflows/electron-genuine.yml -- the job that runs genuine Electron on a macOS runner starts only when a
#       person dispatches it, and nothing else in the repository starts it or runs its steps
set -eu
cd "$(dirname "$0")/.."
exec python3 -B - <<'PY'
import glob, os, re, sys

NAME = 'electron-genuine.yml'
GATE = "    if: github.event_name == 'workflow_dispatch' && github.event.sender.type == 'User'"
PINS = [l.split() for l in open('electron/tests/stage2/genuine.pins') if not l.startswith('#')]
others = {f: open(f).read() for f in sorted(glob.glob('.github/workflows/*') + glob.glob('build/*.sh')) if not f.endswith(NAME)}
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
        if any(re.match(r'    (uses|permissions|secrets):', l) for l in job) or '${{ secrets.' in '\n'.join(job):
            found.append('%s has more than it needs' % name)
    if '    runs-on: ubuntu-latest' not in jobs['flows']:
        found.append('flows is not on Linux')
    if '    runs-on: macos-26' not in jobs['genuine'] or '    needs: [flows]' not in jobs['genuine']:
        found.append('genuine is not the one macOS job, after flows')
    body = '\n'.join(jobs['genuine'])
    for version, arch, _ in PINS:
        if '--version %s ' % version not in body or 'genuine/%s/Electron.app' % version not in body or arch != 'arm64':
            found.append('it does not run the pinned %s' % version)
    if '--file-fuse-off' not in body:
        found.append('it does not ask with the fuse off')
    if re.search(r'curl|wget|continue-on-error', body):
        found.append('it fetches without a pin, or hides a failure')
    if not re.search(r'upload-artifact@v\d+\n        if: always\(\)', body):
        found.append('an incomplete run would lose its answers')
    for f, t in others.items():
        if re.search(r'electron-genuine|run_fixtures|fetch-genuine', t):
            found.append('%s mentions it' % f)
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
    'no fuse off': edit(' --file-fuse-off', ''),
    'a hidden failure': edit('    timeout-minutes: 35\n', '    timeout-minutes: 35\n    continue-on-error: true\n'),
    'answers lost': edit('        if: always()\n', ''),
}
missed = [n for n, t in mutants.items() if not problems(t, others)]
release = '.github/workflows/release.yml'
for name, line in {'a workflow dispatches it': 'gh workflow run electron-genuine.yml', 'a workflow runs its steps':
                   'python3 electron/tests/stage2/run_fixtures.py'}.items():
    if not problems(mine, dict(others, **{release: others[release] + '\n# ' + line + '\n'})):
        missed.append(name)
if missed:
    sys.exit('FAIL: not noticed: ' + '; '.join(missed))
print('electron-genuine-workflow OK: %d changes noticed' % (len(mutants) + 2))
PY
