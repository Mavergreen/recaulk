# platform: host-agnostic
# spec: ../../content/defaults-table.md, fixtures/more/windows.json -- what the content's defaults table says the questions
#       defaults, defaults-insecure-content, popups and guests answer, so that a record contradicts the table or bears it out
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '../../content'))
import defaultslib as d  # noqa: E402

# spec: test_slugs.py "test_the_expected_answers_depend_on" -- turning one of these round changes an expected answer
DECIDES = {'allowRunningInsecureContent', 'contextIsolation', 'defaultEncoding', 'defaultFontSize', 'defaultMonospaceFontSize',
           'nodeIntegration', 'nodeIntegrationInSubFrames', 'nodeIntegrationInWorker', 'partition', 'preload', 'sandbox',
           'session', 'webSecurity', 'webviewTag', 'zoomFactor'}
APP = {'enable_sandbox': False, 'session_preloads': False}
NODE = ['require', 'process', 'Buffer', 'module']
# spec: the Encoding Standard, "Names and labels" -- a document names its encoding, and this label is another one's
ENCODINGS = {'ISO-8859-1': 'windows-1252'}


def load_windows():
    with open(os.path.join(HERE, 'fixtures/more/windows.json'), encoding='utf-8') as f:
        return json.load(f)


def of(value, answers):
    return d.UNRESOLVED if value is d.UNRESOLVED else answers[value]


def page_facts(eff):
    """What an effective configuration shows in the page: {path: answer}."""
    alone = [eff[n] for n in ('contextIsolation', 'sandbox', 'nodeIntegration')]
    node = d.UNRESOLVED if d.UNRESOLVED in alone else NODE if alone == [False, False, True] else []
    return {('page', 'node'): node, ('page', 'WebView'): eff['webviewTag'],
            ('page', 'text'): '%dpx' % eff['defaultFontSize'], ('page', 'mono'): '%dpx' % eff['defaultMonospaceFontSize']}


def window_facts(eff):
    facts = page_facts(eff)
    facts['foreign',] = of(eff['webSecurity'], {True: 'refused: TypeError', False: 'secret'})
    facts['session',] = eff['partition']
    if eff['preload'] is None:
        facts['preload',], facts['the preload ran in',], facts['page', 'leaked'] = None, [], False
        return facts
    facts['page', 'leaked'] = of(eff['contextIsolation'], {True: False, False: True})
    facts['preload', 'isolated'], facts['preload', 'sandboxed'] = eff['contextIsolation'], eff['sandbox']
    facts['preload', 'fs'] = of(eff['sandbox'], {True: 'refused', False: 'required'})
    facts['preload', 'zoom'] = eff['zoomFactor']
    facts['the preload ran in',] = of(eff['nodeIntegrationInSubFrames'],
                                      {True: ['a frame', 'a srcdoc frame', 'the page'], False: ['the page']})
    return facts


def given(one):
    # spec: defaults-table.md "A version's row" -- `null` says what an undefined does, and it isn't always what a missing one does
    explicit = {n: '/OWN/report.js' if v == 'PRELOAD' else v for n, v in one.get('given', {}).items()}
    return {**explicit, **dict.fromkeys(one.get('unset', []))}


def expected(table, version):
    """{(question, note, path...): answer} of every answer that the table decides."""
    lists, out = load_windows(), {}

    def put(question, note, facts):
        out.update({(question, note) + path: got for path, got in facts.items() if got is not d.UNRESOLVED})
    for one in lists['windows']:
        put('defaults', one['name'], window_facts(d.effective(table, version, given(one), APP)))
    bare = d.effective(table, version, {}, APP)
    put('defaults', 'the encoding of a page that names none', {(): ENCODINGS[bare['defaultEncoding']]})
    for name, explicit in (('no webPreferences at all', {}), ('no webSecurity', {'webSecurity': False})):
        runs = d.effective(table, version, explicit, APP)['allowRunningInsecureContent']
        put('defaults-insecure-content', name, {(): of(runs, {True: ['loaded', 'boolean'], False: ['refused', 'undefined']})})
    for one in lists['popups']:
        how = one.get('how', 'window_open')
        prefs = d.child(table, version, one['opener'], one['features'], {'setWindowOpenHandler': one.get('handler', {})}, APP, how)
        # spec: windows.json -- the only partitions there are "memory" and "other", and each names its session
        facts = {('window',): True, ('session',): prefs.get('partition') or 'default'}
        put('popups', one['name'], {**facts, **page_facts(d.effective(table, version, prefs, APP))})
    for name, text in lists['preloads'].items():
        path = d.file_url(text, 'http://127.0.0.1:1/page.html')
        put('guests', 'a preload: ' + name, {('preload',): 'undefined' if path is None else path})
    return out


def seen(table, record):
    """(contradictions, names that no page can show) of the question defaults-seen. The table's default is not what a page
    shows, so each preference is held against two windows: one that writes the default out, and one that has another."""
    notes = record['questions'].get('defaults-seen', {}).get('notes', {})
    known = {p['name']: p['default'] for p in d.version_row(table, record['electron'])['preferences']}
    found, unseen = [], []
    for one in load_windows()['visible']:
        name = one['name']
        if name not in known:
            continue
        if not d.same(known[name], one['default']):
            found.append('defaults-seen, %s: asked as %r, the table has %r' % (name, one['default'], known[name]))
            continue
        left, usual, other = [json.dumps(n[name]) if isinstance(n, dict) and name in n else None for n in
                              (notes.get(x) for x in ('left out', name + ': usual', name + ': other'))]
        if left is None or usual is None:
            found.append('defaults-seen, %s: no answer' % name)
        elif left != usual:
            found.append('defaults-seen, %s: left out %s, but with the table\'s default %s' % (name, left, usual))
        elif usual == other:
            unseen.append(name)
    return found, unseen


def unasked(table):
    """The preferences that a record can bear nothing out of, however it answers."""
    lists, names = load_windows(), {p['name'] for row in table['versions'] for p in row['preferences']}
    return names - DECIDES - {one['name'] for one in lists['visible']}


def contradictions(table, record, questions=('defaults', 'defaults-insecure-content', 'popups', 'guests')):
    """[what a record of this version answers otherwise than the table says]"""
    found = []
    for (question, note, *path), want in expected(table, record['electron']).items():
        if question not in questions:
            continue
        got = record['questions'].get(question, {}).get('notes', {}).get(note, 'no answer')
        for name in path:
            got = got.get(name, 'no answer') if isinstance(got, dict) else 'no answer'
        if json.dumps(got) != json.dumps(want):
            found.append('%s, %s: got %s, the table says %s' % (question, ', '.join([note] + path), json.dumps(got), json.dumps(want)))
    return found


if __name__ == '__main__':
    # table_answers.py RECORD: what a record that a run left contradicts
    with open(sys.argv[1], encoding='utf-8') as f:
        record, table = json.load(f), d.c.load('defaults-table.json')
    more, unseen = seen(table, record)
    lines = contradictions(table, record) + more
    print('\n'.join(lines) or 'the record contradicts nothing in the table')
    print('it says nothing of: %s' % ', '.join(sorted(unasked(table) | set(unseen))))
    sys.exit(bool(lines))
