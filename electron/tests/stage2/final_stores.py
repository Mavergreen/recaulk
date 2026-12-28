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
