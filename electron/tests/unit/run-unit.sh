#!/bin/sh
# platform: 10.9 -- POSIX sh and /usr/bin/python only
# spec: CMakeLists.txt -- runs the unit programs, each with its own scratch directory and, if it needs one, server
#   usage: run-unit.sh BINDIR NAME...
#   Prints "UNIT <name> PASS", "UNIT <name> FAIL <why>" or "UNIT <name> NOTRUN <why>" for each; exits 0 only if all pass.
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

# start_server DIR: sets port, or leaves it empty
start_server() {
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
  d="$W/$name"
  mkdir "$d" "$d/scratch" || { notrun "$name" "no scratch directory"; continue; }
  case "$name" in
    download_race|window_race|engine)
      start_server "$d"
      [ -n "$port" ] || { stop_server; notrun "$name" "slow_server.py did not start"; continue; }
      set -- "$port" "$d/scratch" ;;
    *) set -- "$d/scratch" ;;
  esac
  "$bin/$name" "$@" > "$d/out" 2>&1; rc=$?
  stop_server
  sed 's/^/  /' "$d/out"
  if [ $rc = 0 ]; then echo "UNIT $name PASS"; else echo "UNIT $name FAIL exit $rc"; fail=1; fi
done
exit $fail
