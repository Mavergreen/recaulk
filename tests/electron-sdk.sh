#!/bin/sh
# platform: host-agnostic -- clang22 and the network, for tests/electron/sdk-declarations.sh
# spec: tests/electron-runtime.sh -- at the top of tests/ because run-repo-tests.sh runs only that level, and apart from
#       that file because make check runs it, and a plain build has neither clang22 nor shipyard
set -eu
cd "$(dirname "$0")/.."
exec sh tests/electron/sdk-declarations.sh
