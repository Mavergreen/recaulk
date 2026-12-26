#!/bin/sh
# platform: host-agnostic -- node
# spec: ../test_flows.py -- takes Electron's place on the command line. It is not Electron and shows nothing about it
[ -z "${ELECTRON_RUN_AS_NODE:-}" ] || exec node "$@"
exec node "$(dirname "$0")/electron.js" "$@"
