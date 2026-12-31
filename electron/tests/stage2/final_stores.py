# platform: Python 2.7 in the guest, Python 3 on the runner
# spec: engine_wk.m storagePhase -- each cell is what store.html read, including the negative controls.
KINDS = ('cookie', 'local_storage', 'indexed_db', 'caches', 'service_worker')
TAGS = ('absent', 'default', 'first', 'second', 'changed-one', 'changed-two')


def judge(report):
    rows = []

    def confirmed(row, tag):
        # A missing write cannot establish data loss on a later read.
        return {kind: tag for kind in KINDS if isinstance(row, dict) and row.get(kind) == tag}

    def add(row, wanted, control=False):
        if not isinstance(row, dict):
            rows.append('INCOMPLETE')
            return
        if set(row) != set(KINDS):
            rows.append('INCOMPLETE')
        for kind in KINDS:
            value = row.get(kind)
            target = wanted.get(kind) if isinstance(wanted, dict) else wanted
            if target is None or value not in TAGS or (control and value == 'absent'):
                rows.append('INCOMPLETE')
            elif value != target:
                rows.append('FAIL')

    def fields(row, keys):
        if not isinstance(row, dict):
            row = {}
        if set(row) != set(keys):
            rows.append('INCOMPLETE')
        return row

    def check_all(row, one, two, default='default', control=False):
        row = fields(row, ('one', 'ONE', 'two', 'default'))
        add(row.get('one'), one, control)
        add(row.get('ONE'), confirmed(row.get('one'), one) if control else one)
        add(row.get('two'), two, control)
        add(row.get('default'), default, control)

    report = fields(report, ('seed', 'hold', 'peer', 'clear', 'again', 'overlap'))
    overlap = fields(report.get('overlap'), ('holder', 'peer', 'ready', 'alive_after_peer'))
    pids = (overlap.get('holder'), overlap.get('peer'))
    if (any(type(pid) is not int or pid < 1 for pid in pids) or pids[0] == pids[1]
            or overlap.get('ready') is not True or overlap.get('alive_after_peer') is not True):
        rows.append('INCOMPLETE')
    seed = fields(report.get('seed'), ('before', 'written'))
    check_all(seed.get('before'), 'absent', 'absent', 'absent')
    check_all(seed.get('written'), 'first', 'second', control=True)
    written = seed.get('written')
    written = written if isinstance(written, dict) else {}
    default = confirmed(written.get('default'), 'default')
    first = confirmed(written.get('one'), 'first')
    second = confirmed(written.get('two'), 'second')
    hold = fields(report.get('hold'), ('before', 'written'))
    peer = fields(report.get('peer'), ('before', 'written', 'shared'))
    add(hold.get('before'), first)
    add(peer.get('shared'), first)
    add(peer.get('before'), second)
    add(hold.get('written'), 'changed-one', True)
    add(peer.get('written'), 'changed-two', True)
    one = confirmed(hold.get('written'), 'changed-one')
    two = confirmed(peer.get('written'), 'changed-two')
    clear = fields(report.get('clear'), ('before', 'cleared'))
    check_all(clear.get('before'), one, two, default)
    check_all(clear.get('cleared'), 'absent', two, default)
    cleared = clear.get('cleared')
    absent = confirmed(cleared.get('one') if isinstance(cleared, dict) else None, 'absent')
    check_all(report.get('again'), absent, two, default)
    return 'FAIL' if 'FAIL' in rows else 'INCOMPLETE' if rows else 'PASS'


def converted(report):
    """A separate result for the five launches through the converted app."""
    import final_loader
    import re
    if not isinstance(report, dict):
        return 'INCOMPLETE'
    outcome = judge(report.get('data'))
    if outcome != 'PASS':
        return outcome
    try:
        runs = report['launches']
        digest = runs[0]['receipt']
        # Four seed windows, one holder, two in the peer, then four each for clear and again.
        if (report['launcher'] not in final_loader.reviewed()
                or not isinstance(runs, list) or len(runs) != 5 or not re.match(r'^[0-9a-f]{64}\Z', digest)
                or any(row['receipt'] != digest or type(row['content']) is not int or row['content'] != 2
                       for row in runs)
                or type(report['identified']) is not int or report['identified'] != 5
                or type(report['windows']) is not int or report['windows'] != 15):
            return 'INCOMPLETE'
        pair = report['instances']
        ids = [pair[role][key] for role in ('hold', 'peer') for key in ('pid', 'other')]
        holder, saw_peer, peer, saw_holder = ids
        if (any(type(pid) is not int or pid <= 0 for pid in ids)
                or holder == peer or saw_peer != peer or saw_holder != holder):
            return 'INCOMPLETE'
    except (KeyError, IndexError, TypeError):
        return 'INCOMPLETE'
    return 'PASS'


def measure(port, storage_launches):
    import final_loader as loader
    import json
    import os
    import shutil
    import sys
    import tempfile
    loader.check_location()
    home = tempfile.mkdtemp(prefix='stage2-named.')
    complete = False
    try:
        bundle = os.path.join(home, 'named.app')
        shutil.copytree(os.path.join(loader.HERE, 'loader', 'named.app'), bundle)
        loader.install_runtime(home, 'named-stores')
        folder = os.path.join(home, 'phases')
        os.mkdir(folder)
        report = {}

        def start(phase):
            args = ['phase=' + phase, 'folder=' + folder, 'port=%d' % port]
            child, digest = loader.begin(bundle, stores=True, arguments=args)
            report['launcher'] = digest
            return child

        report['data'] = storage_launches(folder, start)
        report['instances'] = {}
        for role in ('hold', 'peer'):
            path = os.path.join(folder, role + '-done')
            if os.path.exists(path):
                with open(path) as source:
                    report['instances'][role] = json.load(source)
        report['identified'] = loader.lines(os.path.join(home, 'calls')).count('guest identified stores')
        log = os.path.join(home, 'Library', 'Logs', 'dev.mavergreen.test.store.named',
                           'drydock-electron', 'observations.jsonl')
        report['windows'] = 0
        report['launches'] = []
        for line in loader.lines(log):
            row = json.loads(line)
            event = row['event']
            if event['kind'] == 'launched':
                report['launches'].append(dict(receipt=row['receipt'], content=row['runtime']['content']))
            if event == {'kind': 'configuration-created', 'creation': 'browser-window', 'class': 'A1-sandboxed'}:
                report['windows'] += 1
        complete = True
        return report
    finally:
        try:
            loader.remove_home(home)
        except EnvironmentError as error:
            if complete:
                raise
            sys.stderr.write('converted store cleanup failed %s %s\n' % (home, error))
