#!/bin/sh
# platform: host-agnostic -- node
# spec: ../test_flows.py -- takes Electron's place on the command line. It is not Electron and shows nothing about it
here=$(dirname "$0")
[ -z "${ELECTRON_RUN_AS_NODE:-}" ] || exec node --require "$here/no-tcp.js" "$@"
# The signals question sends SIGUSR1 to this child. Node's inspector
# listener is native and would bypass the JavaScript socket guard.
for word do
  if [ "$word" = how=waits ]; then
    exec node --disable-sigusr1 --require "$here/no-tcp.js" "$here/electron.js" "$@"
  fi
done
exec node --require "$here/no-tcp.js" "$here/electron.js" "$@"
