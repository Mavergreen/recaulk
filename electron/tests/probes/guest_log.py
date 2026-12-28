# platform: Python 2.7 in the disposable guest and Python 3 in local tests
# spec: run_panes.py and run_final.py send complete ASCII lines to the guest log.
import errno
import os
import select
import sys
import time

import verify


def write_line(text, timeout=5):
    # Run 52322622488 lost part of P2b on EAGAIN. A buffered print can already
    # have sent a prefix when it raises, so account for each raw write here.
    data = (verify.ascii_only(text) + "\n").encode("ascii")
    fd = sys.stdout.fileno()
    clock = getattr(time, "monotonic", time.time)
    end = clock() + timeout
    offset = 0
    while offset < len(data):
        try:
            count = os.write(fd, data[offset:offset + 16384])
        except OSError as error:
            if error.errno not in (errno.EAGAIN, errno.EWOULDBLOCK, errno.EINTR):
                raise
            left = end - clock()
            if left <= 0:
                raise
            try:
                ready = select.select([], [fd], [], left)[1]
            except select.error as wait_error:
                if wait_error.args[0] != errno.EINTR:
                    raise
                continue
            if not ready:
                raise
            continue
        if not count:
            raise IOError("guest log stopped accepting output")
        offset += count
