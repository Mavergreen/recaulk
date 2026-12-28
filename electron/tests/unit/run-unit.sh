#!/bin/sh
# platform: macOS-only -- the programs are AppKit and WebKit1 ones; POSIX sh and 10.9's /usr/bin/python only
#   usage: run-unit.sh BINDIR NAME...
# spec: electron/tests/unit/CMakeLists.txt -- runs the unit programs built there, each with its own scratch directory
#       and, if it needs one, server. Each is run twice, without RECAULK_ENGINE_DEFER=1 and with it
#       (EHWebKit1Engine.h); both must pass. host is run once: it has no WebKit1 engine, and does both itself.
#       engine-wk is the program engine for WKWebView's engine, run once, as the programs wk_* are: the switch is WebKit1's.
#       A PASS of engine or engine-wk names the cases that were NOTRUN, all of which engine-cases.txt lists; so it isn't "PASS"
#       alone, which is what the guest's lanes ask for: "UNIT <name> PASS, 2 NOTRUN: <case> <case>".
#       Prints "UNIT <name> PASS", "UNIT <name> FAIL <why>" or "UNIT <name> NOTRUN <why>" for each; exits 0 only if all
#       pass.
set -u
[ $# -ge 2 ] || { echo "usage: run-unit.sh BINDIR NAME..." >&2; exit 2; }
S="$(cd "$(dirname "$0")" && pwd)"
bin="$(cd "$1" && pwd)" || exit 2
shift
# spec: electron/runtime/host/main.m -- this shell may be a converted app's, whose EH_ variables say what the programs are
for name in $(env | sed -n 's/^\(EH_[A-Z_]*\)=.*/\1/p'); do unset "$name"; done
W="$(mktemp -d "${TMPDIR:-/tmp}/electron-unit.XXXXXX")" || exit 2
server=
stop_server() { [ -z "$server" ] || { kill "$server"; wait "$server"; } 2>/dev/null; server=; }
trap 'stop_server; rm -rf "${W:?}"' EXIT
trap 'exit 1' HUP INT TERM

start_server() {   # start_server DIR: sets port, or leaves it empty
  /usr/bin/python "$S/slow_server.py" "$1/port" 900 & server=$!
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
  program="${name%-wk}"
  [ -x "$bin/$program" ] || { notrun "$name" "no program $bin/$program"; continue; }
  case "$name" in host|engine-wk|wk_bridge|wk_loads|wk_panels) runs=asked ;; *) runs='at-once a-turn-late' ;; esac
  verdict=PASS
  for run in $runs; do
    d="$W/$name.$run"
    mkdir "$d" "$d/scratch" || { verdict="NOTRUN no scratch directory"; break; }
    case "$name" in
      download_race|window_race|engine|engine-wk|wk_bridge|wk_loads|wk_panels)
        start_server "$d"
        [ -n "$port" ] || { stop_server; verdict="NOTRUN slow_server.py did not start"; break; }
        set -- "$port" "$d/scratch" ;;
      *) set -- "$d/scratch" ;;
    esac
    case "$name" in engine) set -- webkit1 "$@" ;; engine-wk) set -- wk "$@" ;; esac
    [ "$run" = asked ] || echo "  $name, answering $run:"
    (
      case "$run" in at-once) unset RECAULK_ENGINE_DEFER ;; a-turn-late) export RECAULK_ENGINE_DEFER=1 ;; esac
      exec "$bin/$program" "$@"
    ) > "$d/out" 2>&1; rc=$?
    stop_server
    sed 's/^/  /' "$d/out"
    [ $rc = 0 ] && continue
    # spec: electron/tests/unit/engine.m -- exit 3: this engine cannot be tested here
    [ "$name:$rc" != engine-wk:3 ] || { verdict="NOTRUN $(sed -n 's/^NOTRUN //p' "$d/out")"; break; }
    [ "$verdict" != PASS ] || verdict=FAIL
    verdict="$verdict exit $rc"
    [ "$run" = asked ] || verdict="$verdict $run"
  done
  [ "$verdict" = PASS ] || fail=1
  cases="$(cat "$W/$name".*/out 2>/dev/null | sed -n 's/^CASE [a-z0-9]* \([a-z0-9_]*\) NOTRUN .*/\1/p' | sort -u)"
  case "$verdict:$cases" in
    NOTRUN*|*:) ;;
    *) verdict="$verdict, $(echo "$cases" | wc -l | tr -d ' ') NOTRUN: $(echo $cases)" ;;
  esac
  echo "UNIT $name $verdict"
done
exit $fail
