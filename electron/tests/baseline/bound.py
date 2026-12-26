#!/usr/bin/env python3
# platform: host-agnostic -- python 2.7, which is all the guest has, and python3
# spec: electron/tests/probes/test_guest_baseline.py -- runs COMMAND for at most SECONDS, in a process group of its own that
#       is killed when it overruns; exits 124 then
"""usage: bound.py SECONDS COMMAND..."""
import os
import signal
import subprocess
import sys
import time

limit, command = float(sys.argv[1]), sys.argv[2:]
began = time.time()
child = subprocess.Popen(command, preexec_fn=os.setpgrp)
while child.poll() is None and time.time() - began < limit:
    time.sleep(0.02)
if child.poll() is None:
    try:
        os.killpg(child.pid, signal.SIGKILL)
    except OSError:
        pass
    child.wait()
    sys.stderr.write("electron guest-baseline: stopped after %g s: %s\n" % (limit, " ".join(command)))
    sys.exit(124)
sys.exit(child.returncode if child.returncode >= 0 else 128 - child.returncode)
