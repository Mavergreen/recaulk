#!/bin/sh
# platform: host-agnostic
#   usage: sh build/fixture-exec.sh SRC [NAME=VALUE...] COMMAND [ARG...]
#          Becomes COMMAND, as env(1) runs it, in an environment holding only SRC as MAVERICKS_ROOT, the
#          caller's variables listed below, and the NAME=VALUEs. Every fixture under tests/fixtures/ that builds
#          runs its build, and whatever it asks before the build, through this.
# spec: tests/release-build-seed.sh "fixture-ignores-overrides" -- a fixture is published under the key of its inputs,
#       so it is the build of those inputs alone: SRC is MAVERICKS_ROOT (an inherited one would build the caller's
#       checkout), and of the caller's variables only these reach COMMAND, each for its reason:
#         PATH: finds sh, make, tar, curl and python3; the compilers, cctools and the SDK are fetched pins
#         HOME: where shipyard's fetch caches of those pins live unless XDG_CACHE_HOME says
#         XDG_CACHE_HOME: where the rest of those caches live, so the fixture does not fetch them all again
#         TMPDIR: fixture_path's scratch directory for this build
#         USER, LOGNAME: who runs it, for a tool that asks; no built byte holds either
#         SHIPYARD_SCRIPTS: the shipyard the key covered; without it msc.sh would ask shipyard-cmake, which may
#           find another
#         SHIPYARD_CACHE_ROOT: the fixture cache this build was asked for from
#       Any other, whatever its name and whatever reads it, never reaches COMMAND.
set -eu
# spec: build/lib.sh MAVERICKS_ROOT -- the checkout's physical path, as lib.sh makes it, so both name one root
src="$(cd "$1" && pwd -P)"
shift
exec env -i MAVERICKS_ROOT="$src" ${PATH+"PATH=$PATH"} ${HOME+"HOME=$HOME"} ${XDG_CACHE_HOME+"XDG_CACHE_HOME=$XDG_CACHE_HOME"} \
  ${TMPDIR+"TMPDIR=$TMPDIR"} ${USER+"USER=$USER"} ${LOGNAME+"LOGNAME=$LOGNAME"} \
  ${SHIPYARD_SCRIPTS+"SHIPYARD_SCRIPTS=$SHIPYARD_SCRIPTS"} ${SHIPYARD_CACHE_ROOT+"SHIPYARD_CACHE_ROOT=$SHIPYARD_CACHE_ROOT"} \
  "$@"
