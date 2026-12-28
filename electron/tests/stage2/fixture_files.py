# platform: Python 3 on the build host
# spec: required-slugs.json and fixtures/*/package.json. Prepare the same files for both runtimes.
import copy
import json
import os
import shutil

HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURES = os.path.join(HERE, 'fixtures')
SOURCE = 'recaulk:electron/tests/stage2/fixtures/%s/main.js#%s'


def load(name):
    with open(os.path.join(HERE, name), encoding='utf-8') as f:
        return json.load(f)


def stage(app, to):
    """One runnable app in the new directory `to`: the shared files, those of the app that its package.json says it is "over", and
    its own over them."""
    shutil.copytree(os.path.join(FIXTURES, 'common'), to)
    with open(os.path.join(FIXTURES, app, 'package.json'), encoding='utf-8') as f:
        over = json.load(f).get('over')
    if over:
        shutil.copytree(os.path.join(FIXTURES, over), to, dirs_exist_ok=True)
    shutil.copytree(os.path.join(FIXTURES, app), to, dirs_exist_ok=True)
    return to


def slugs(required):
    """[(class, app, slug, negative, about)], in the file's order."""
    found = []
    for cell in required['cells']:
        for sign in ('positive', 'negative'):
            for about in cell[sign]:
                found.append((cell['class'], cell['app'], '%s-%s' % (cell['kind'], about), sign == 'negative', about))
    return found


def references(required):
    """{class: {'negative': [...], 'positive': [...]}}, as classes.json has them."""
    found = {}
    for cls, app, slug, negative, _about in slugs(required):
        both = found.setdefault(cls, {'negative': [], 'positive': []})
        both['negative' if negative else 'positive'].append(SOURCE % (app, slug))
    return {cls: {side: sorted(refs) for side, refs in both.items()} for cls, both in found.items()}


def filled(required, classes):
    classes = copy.deepcopy(classes)
    for x in classes['classes']:
        x['fixtures'] = references(required).get(x['id'], x['fixtures'])
    return classes
