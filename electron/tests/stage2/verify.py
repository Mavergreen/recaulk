#!/usr/bin/env python3
# platform: host-agnostic -- python3 off the guest; python 2.7 in it, where judge.py runs it
# spec: electron/tests/stage2/rows.py -- what each row must show, and what each verdict means
"""usage: verify.py LOG

LOG is a run's log: the guest's, or the job's, fetched. Prints a verdict for each row, for the fresh user and for the network
filter, then, last, "stage2-facts: PASS|PASS WITH GAPS (...)|FAIL ...|
INCOMPLETE ...". A gap is a reason on the committed list allowed-gaps.json,
as the log says it was when it ran. Exits 0 on the two passes only.
"""
import os
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rows  # noqa: E402

if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(rows.verdicts(sys.argv[1]))
