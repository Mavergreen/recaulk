#!/bin/sh
# platform: host-agnostic -- python3 or, on native 10.9, /usr/bin/python 2.7; every one of the two that is here
# spec: electron/tests/trace/trace_compare.py -- a trace that recorded too little is INCOMPLETE, never PASS
set -eu
cd "$(dirname "$0")/../.."
ran=
for python in python3 /usr/bin/python; do
  command -v "$python" > /dev/null 2>&1 || continue
  echo "trace-compare: $("$python" -c 'import sys; print("%s %s" % (sys.executable, sys.version.split()[0]))')"
  "$python" -B electron/tests/trace/test_trace_compare.py || { echo "FAIL: test_trace_compare.py under $python"; exit 1; }
  ran=1
done
[ -n "$ran" ] || { echo "FAIL: neither python3 nor /usr/bin/python is here"; exit 1; }
echo 'trace-compare OK'
