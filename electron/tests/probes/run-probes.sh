#!/bin/sh
# platform: host-agnostic -- runs in the 10.9 guest; wkprobe itself runs only on a Mac
#   usage: run-probes.sh MODE...
#          Starts server.py, runs each MODE in its own wkprobe process and prints one "ELECTRON-PROBE <json>"
#          line for it, then one with the server's hits and whether it was still alive. A probe that writes no report, or does not exit 0, is
#          reported incomplete. WKPROBE names the probe binary (default: wkprobe beside this directory),
#          PYTHON the interpreter for server.py (default: /usr/bin/python), PROBE_WATCHDOG the seconds after
#          which a probe is killed (default: 45; wkprobe bounds itself at 40).
set -eu
[ $# -gt 0 ] || { echo "usage: run-probes.sh MODE..." >&2; exit 2; }
HERE="$(cd "$(dirname "$0")" && pwd)"
WKPROBE="${WKPROBE:-$HERE/../wkprobe}"
PYTHON="${PYTHON:-/usr/bin/python}"
WATCHDOG="${PROBE_WATCHDOG:-45}"
[ -x "$WKPROBE" ] || { echo "run-probes: no probe binary at $WKPROBE" >&2; exit 1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/run-probes.XXXXXX")"
server=
trap '[ -z "$server" ] || kill "$server" 2>/dev/null || :; rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
: > "$D/hits"
"$PYTHON" "$HERE/server.py" "$HERE/pages" "$D/ports" "$D/hits" >&2 &
server=$!
n=0
while [ ! -f "$D/ports" ]; do
  n=$((n + 1))
  [ "$n" -le 30 ] && kill -0 "$server" 2>/dev/null || { echo "run-probes: server.py did not start" >&2; exit 1; }
  sleep 1
done
read -r a b < "$D/ports"

incomplete() {
  printf 'ELECTRON-PROBE {"mode": "%s", "status": "incomplete", "reason": "%s"}\n' "$1" "$2"
}
for mode in "$@"; do
  rm -f "$D/report" "$D/killed"
  "$WKPROBE" --mode "$mode" --origin-a "http://127.0.0.1:$a" --origin-b "http://127.0.0.1:$b" --out "$D/report" >&2 &
  probe=$!
  # platform: the watchdog takes its sleep with it, so none outlives the run holding the job's log open
  ( s=; trap '[ -z "$s" ] || kill "$s" 2>/dev/null; exit 0' TERM
    sleep "$WATCHDOG" & s=$!
    wait "$s"
    : > "$D/killed"
    kill -9 "$probe" ) >/dev/null 2>&1 &
  watchdog=$!
  status=0
  wait "$probe" 2>/dev/null || status=$?
  kill "$watchdog" 2>/dev/null || :
  wait "$watchdog" 2>/dev/null || :
  if [ "$status" = 0 ] && [ -s "$D/report" ]; then
    printf 'ELECTRON-PROBE %s\n' "$(tr -d '\n' < "$D/report")"
  elif [ -f "$D/killed" ]; then
    incomplete "$mode" timeout
  elif [ "$status" -gt 128 ]; then
    incomplete "$mode" "crashed: $(kill -l $((status - 128)))"
  else
    incomplete "$mode" "no report: exit $status"
  fi
done
# platform: kill -0 also succeeds on a child that exited and was not yet reaped, whose state is Z
alive=false
if kill -0 "$server" 2>/dev/null; then
  case "$(ps -o stat= -p "$server" 2>/dev/null)" in ''|*Z*) ;; *) alive=true ;; esac
fi
printf 'ELECTRON-PROBE {"mode": "server", "alive": %s, "hits": [%s]}\n' "$alive" "$(tr '\n' ',' < "$D/hits" | sed 's/,$//')"
