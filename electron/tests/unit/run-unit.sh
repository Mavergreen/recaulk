#!/bin/sh
# platform: macOS-only -- the programs are AppKit and WebKit1 ones; POSIX sh and 10.9's /usr/bin/python only
#   usage: run-unit.sh BINDIR NAME...
# spec: electron/tests/unit/CMakeLists.txt -- runs the unit programs built there, each with its own scratch directory
#       and, if it needs one, server. Each is run twice, without RECAULK_ENGINE_DEFER=1 and with it
#       (EHWebKit1Engine.h); both must pass. host is run once: it has no WebKit1 engine, and does both itself.
#       Prints "UNIT <name> PASS", "UNIT <name> FAIL <why>" or "UNIT <name> NOTRUN <why>" for each; exits 0 only if all
#       pass.
set -u
[ $# -ge 2 ] || { echo "usage: run-unit.sh BINDIR NAME..." >&2; exit 2; }
S="$(cd "$(dirname "$0")" && pwd)"
bin="$(cd "$1" && pwd)" || exit 2
shift
W="$(mktemp -d "${TMPDIR:-/tmp}/electron-unit.XXXXXX")" || exit 2
server=
stop_server() { [ -z "$server" ] || { kill "$server"; wait "$server"; } 2>/dev/null; server=; }
trap 'stop_server; rm -rf "${W:?}"' EXIT
trap 'exit 1' HUP INT TERM

start_server() {   # start_server DIR: sets port, or leaves it empty
  /usr/bin/python "$S/slow_server.py" "$1/port" 300 & server=$!
  port=; n=0
  while [ -z "$port" ] && [ $n -lt 50 ]; do
    [ ! -s "$1/port" ] || port="$(cat "$1/port")"
    [ -n "$port" ] || sleep 0.2
    n=$((n + 1))
  done
}

fail=0
notrun() { echo "UNIT $1 NOTRUN $2"; fail=1; }
for name in "$@"; do
  [ -x "$bin/$name" ] || { notrun "$name" "no program $bin/$name"; continue; }
  runs=asked
  [ "$name" = host ] || runs='at-once a-turn-late'
  verdict=PASS
  for run in $runs; do
    d="$W/$name.$run"
    mkdir "$d" "$d/scratch" || { verdict="NOTRUN no scratch directory"; break; }
    case "$name" in
      download_race|window_race|engine)
        start_server "$d"
        [ -n "$port" ] || { stop_server; verdict="NOTRUN slow_server.py did not start"; break; }
        set -- "$port" "$d/scratch" ;;
      *) set -- "$d/scratch" ;;
    esac
    [ "$run" = asked ] || echo "  $name, answering $run:"
    (
      case "$run" in at-once) unset RECAULK_ENGINE_DEFER ;; a-turn-late) export RECAULK_ENGINE_DEFER=1 ;; esac
      exec "$bin/$name" "$@"
    ) > "$d/out" 2>&1; rc=$?
    stop_server
    sed 's/^/  /' "$d/out"
    [ $rc = 0 ] && continue
    [ "$verdict" != PASS ] || verdict=FAIL
    verdict="$verdict exit $rc"
    [ "$run" = asked ] || verdict="$verdict $run"
  done
  echo "UNIT $name $verdict"
  [ "$verdict" = PASS ] || fail=1
done
exit $fail
