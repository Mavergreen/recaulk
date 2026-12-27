#!/usr/bin/env python3
# platform: host-agnostic -- git
# spec: test_slugs.py, Recorded -- expected/source.json has the digest of each fixture file, so that a fixture that changed
#       since its answers were recorded is noticed
"""Take the records of an electron-genuine run into expected/, with what they are the answers to.

  take_records.py RUN COMMIT DIRECTORY

RUN is the run's id, COMMIT the whole commit it ran on, DIRECTORY its unpacked artifact. The fixtures here must be that
commit's, and every record that genuine.pins and questions.json ask for must be there and complete, with no path of the
runner's home in it. Afterwards take each "awaits_a_run", "cut_short" and "never_ended" out of
questions.json and each file out of fixtures-since.json, and read expected/README.md again. A question that is INCOMPLETE and
can't be "cut_short" goes on awaiting a run in the records that it is so in, as "awaits_a_run": ["44.12.2"].
"""
import hashlib
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import run_fixtures as r  # noqa: E402

EXPECTED = os.path.join(HERE, 'expected')


def pins():
    """{version: SHA-256 of the release's zip}"""
    with open(os.path.join(HERE, 'genuine.pins'), encoding='utf-8') as f:
        return {line.split()[0]: line.split()[2] for line in f if line.strip() and not line.startswith('#')}


def digests(top):
    """{path below top: SHA-256} of every file, but for what Python and the Finder leave."""
    found = {}
    for where, dirs, names in os.walk(top):
        dirs[:] = [d for d in dirs if d != '__pycache__']
        for name in names:
            if name != '.DS_Store':
                with open(os.path.join(where, name), 'rb') as f:
                    found[os.path.relpath(os.path.join(where, name), top)] = hashlib.sha256(f.read()).hexdigest()
    return found


def changed(before, now):
    return sorted(path for path in set(before) | set(now) if before.get(path) != now.get(path))


def name_of(record):
    return '%s%s.json' % (record['electron'], '-fuse-off' if record['fuse_off'] else '')


def without_place(text):
    """A record's text without the directory that the runner had unpacked Electron in."""
    text = re.sub(r'"/[^"]*/Electron\.app/', '"ELECTRON/Electron.app/', text)
    if '/Users/' in text:
        raise ValueError('it has a path of the runner: %s' % text[max(0, text.index('/Users/') - 60):][:160])
    return text


def main(run, commit, directory):
    if not re.fullmatch(r'[0-9a-f]{40}', commit):
        sys.exit('take_records: COMMIT must be a whole commit id')
    if subprocess.run(['git', '-C', HERE, 'diff', '--quiet', commit, '--', 'fixtures', 'genuine.pins']).returncode:
        sys.exit('take_records: the fixtures or the pins here are not those of %s' % commit)
    names = ['%s.json' % v for v in pins()]
    names += ['%s-fuse-off.json' % v for q in r.load('questions.json')['questions'] for v in q.get('fuse_off', [])]
    texts, uploaded = {}, {}
    for name in sorted(names):
        with open(os.path.join(directory, name), 'rb') as f:
            data = f.read()
        try:
            uploaded[name], texts[name] = hashlib.sha256(data).hexdigest(), without_place(data.decode('utf-8'))
        except ValueError as e:
            sys.exit('take_records: %s: %s' % (name, e))
        record = json.loads(texts[name])
        if name_of(record) != name or record['partial'] or not record['whole']:
            sys.exit('take_records: %s is not a complete record of its name' % name)
        for question, one in record['questions'].items():
            if 'never_ended' in one:
                print('%s: question %s never ended by itself: declare it in questions.json, as never_ended' % (name, question))
            if r.went_wrong(one):
                print('%s: question %s has no answer for: %s' % (name, question, ', '.join(r.went_wrong(one))))
    os.makedirs(EXPECTED, exist_ok=True)
    for name, text in texts.items():
        with open(os.path.join(EXPECTED, name), 'w', encoding='utf-8') as f:
            f.write(text)
    records = {name: one for name, one in digests(EXPECTED).items() if name in texts}
    with open(os.path.join(EXPECTED, 'source.json'), 'w', encoding='utf-8') as f:
        json.dump({'run': int(run), 'commit': commit, 'electron': pins(), 'uploaded': uploaded, 'records': records,
                   'fixtures': digests(r.FIXTURES)}, f, indent=1, sort_keys=True)
        f.write('\n')


if __name__ == '__main__':
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
