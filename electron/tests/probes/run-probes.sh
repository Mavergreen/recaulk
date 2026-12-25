#!/bin/sh
# platform: host-agnostic -- runs in the 10.9 guest; wkprobe itself runs only on a Mac
#   usage: run-probes.sh MODE...
#          Starts server.py, runs each MODE in its own wkprobe process and prints one "ELECTRON-PROBE <json>"
#          line for it, then one with the server's hits and whether it was still alive. A probe that writes no report, or does not exit 0, is
#          reported incomplete. Mode storage is three processes of two bundles, in turn -- A writes, B reads, A
#          reads again -- over one state directory and one pair of origins; its line is the last one's report, or
#          says which of them did not finish. WKPROBE names the probe binary (default: wkprobe beside this
#          directory), WKPROBE_A and WKPROBE_B the two bundles' (default: in wkprobe-a.app and wkprobe-b.app
#          there). Whatever became of those three, a fourth, "clean", then removes from bundle A's default store
#          what was written to it, and both bundles' directories are removed: under ~/Library/WebKit,
#          ~/Library/Caches and ~/Library/Application Support, and ID, com.apple.WebKit.Networking+ID and
#          com.apple.WebKit.WebContent+ID in the user's temporary and cache directories (PROBE_USER_TEMP and
#          PROBE_USER_CACHE replace those two); the line's "cleaned" and "left" say whether any of that, or the
#          probe's cookie in a jar under ~/Library/Cookies, stayed. A leg that reports itself unfinished gives the
#          line its own reason and a "leg" naming it. Modes storage-named and storage-identified are run and
#          cleaned up after the same way,
#          PYTHON the interpreter for server.py (default: /usr/bin/python), PROBE_WATCHDOG the whole
#          seconds after which a probe is killed (default: 45; wkprobe bounds itself at 40).
set -eu
[ $# -gt 0 ] || { echo "usage: run-probes.sh MODE..." >&2; exit 2; }
HERE="$(cd "$(dirname "$0")" && pwd)"
WKPROBE="${WKPROBE:-$HERE/../wkprobe}"
WKPROBE_A="${WKPROBE_A:-$HERE/../wkprobe-a.app/Contents/MacOS/wkprobe}"
WKPROBE_B="${WKPROBE_B:-$HERE/../wkprobe-b.app/Contents/MacOS/wkprobe}"
PYTHON="${PYTHON:-/usr/bin/python}"
WATCHDOG="${PROBE_WATCHDOG:-45}"
[ -x "$WKPROBE" ] || { echo "run-probes: no probe binary at $WKPROBE" >&2; exit 1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/run-probes.XXXXXX")"
server=
probe=
watchdog=
unclean=
# spec: electron/tests/probes/test_run_probes.py -- an interrupted run still cleans up, while the server it needs is up
finish() {
  # spec: electron/tests/probes/test_run_probes.py -- an interrupted mode of any kind leaves no probe running
  [ -z "$watchdog" ] || kill "$watchdog" 2>/dev/null || :
  [ -z "$probe" ] || kill -9 "$probe" 2>/dev/null || :
  probe= watchdog=
  if [ -n "$unclean" ]; then
    clean_storage
    [ -z "$left" ] || echo "run-probes: storage left: $left" >&2
  fi
  [ -z "$server" ] || kill "$server" 2>/dev/null || :
  rm -rf "${D:?}"
}
trap finish EXIT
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
# spec: probe.m "main" -- one wkprobe process, BINARY with the arguments for MODE: its report is left in $D/report, or returns 1 with
#       $why saying why there is none
run_one() {
  binary=$1
  shift
  rm -f "$D/report" "$D/killed" "$D/reaped"
  "$binary" "$@" --origin-a "http://127.0.0.1:$a" --origin-b "http://127.0.0.1:$b" --out "$D/report" >&2 &
  probe=$!
  # platform: the watchdog takes its sleep with it, so none outlives the run holding the job's log open
  # platform: dash and bash 3.2 can lose a TERM sent to a subshell just forked, so the watchdog also looks each
  #           second whether the probe is still there
  # spec: electron/tests/probes/test_run_probes.py -- once the probe is reaped its PID may name another process,
  #       so the watchdog then stops on $D/reaped, or on $D gone, and never kills by that PID
  ( s=; trap '[ -z "$s" ] || kill "$s" 2>/dev/null; exit 0' TERM
    gone() { [ ! -d "$D" ] || [ -e "$D/reaped" ] || ! kill -0 "$probe"; }
    t=0
    while [ "$t" -lt "$WATCHDOG" ]; do
      sleep 1 & s=$!
      wait "$s"
      ! gone || exit 0
      t=$((t + 1))
    done
    ! gone || exit 0
    : > "$D/killed" || exit 0
    kill -9 "$probe" ) >/dev/null 2>&1 &
  watchdog=$!
  status=0
  wait "$probe" 2>/dev/null || status=$?
  : > "$D/reaped"
  probe=
  kill "$watchdog" 2>/dev/null || :
  wait "$watchdog" 2>/dev/null || :
  watchdog=
  if [ "$status" = 0 ] && [ -s "$D/report" ]; then
    return 0
  elif [ "$status" = 137 ] && [ -f "$D/killed" ]; then  # 128 + KILL: a probe that exited by itself has its own status
    why=timeout
  elif [ "$status" -gt 128 ]; then
    why="crashed: $(kill -l $((status - 128)))"
  else
    why="no report: exit $status"
  fi
  return 1
}
line() {
  printf 'ELECTRON-PROBE %s\n' "$(tr -d '\n' < "$D/report")"
}
# spec: electron/tests/probes/probe.m "storage" -- the two bundle ids, whose default stores are on this machine's disk
probe_ids="dev.mavergreen.recaulk.probe.a dev.mavergreen.recaulk.probe.b"
if [ -n "${PROBE_USER_TEMP+set}" ]; then
  user_temp=$PROBE_USER_TEMP
else
  user_temp="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)" || user_temp=
fi
if [ -n "${PROBE_USER_CACHE+set}" ]; then
  user_cache=$PROBE_USER_CACHE
else
  user_cache="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)" || user_cache=
fi
# spec: electron/tests/probes/test_run_probes.py -- adds PATH, the home directory written "~", to $left, a list of JSON strings
leave() {
  case $1 in "$HOME"/*) set -- "~${1#"$HOME"}" ;; esac
  left="$left${left:+, }\"$1\""
}
# platform: WebKit 9625.2.8.11.9.3 on this dev box made com.apple.WebKit.{Networking,WebContent}+ID under both the
#           user's temporary and cache directories for each bundle (ls of getconf's two directories, 2026-12-25)
probe_dirs() {
  for id in $probe_ids; do
    printf '%s\n' "$HOME/Library/WebKit/$id" "$HOME/Library/Caches/$id" "$HOME/Library/Application Support/$id"
    for dir in "$user_temp" "$user_cache"; do
      [ -z "$dir" ] || printf '%s\n' "${dir%/}/$id" "${dir%/}/com.apple.WebKit.Networking+$id" \
        "${dir%/}/com.apple.WebKit.WebContent+$id"
    done
  done
}
# spec: electron/tests/probes/test_run_probes.py -- removes what the legs wrote to this machine, and leaves in $left what stayed
clean_storage() {
  left=
  : "${HOME:?}"
  if [ -x "$WKPROBE_A" ]; then
    mkdir -p "$D/state"
    if ! run_one "$WKPROBE_A" --mode "$legged" --leg clean --state "$D/state"; then
      leave "the clean leg did not finish: $why"
    elif ! grep -q '"status" *: *"ok"' "$D/report"; then
      leave "the clean leg did not finish: $(sed -n 's/.*"reason" *: *"\([^"]*\)".*/\1/p' "$D/report")"
    fi
  fi
  # spec: electron/tests/probes/test_run_probes.py -- the jars under ~/Library/Cookies, one of them shared by every unsandboxed app, are read and never removed
  n=0
  while :; do
    probe_dirs | while read -r dir; do rm -rf "${dir:?}" || :; done
    stayed="$(probe_dirs | while read -r dir; do [ ! -e "$dir" ] || printf '%s\n' "$dir"; done)"
    held="$(for jar in "$HOME"/Library/Cookies/*.binarycookies; do
      ! grep -q recaulk_probe "$jar" 2>/dev/null || printf '%s\n' "$jar"
    done)"
    # platform: WebKit's processes outlive the probe's and write after it has gone, so look again a little later
    n=$((n + 1))
    [ -n "$stayed$held" ] && [ "$n" -lt 5 ] || break
    sleep 1
  done
  if [ -n "$stayed" ]; then
    while read -r dir; do leave "$dir"; done <<EOF
$stayed
EOF
  fi
  if [ -n "$held" ]; then
    while read -r jar; do leave "$jar"; done <<EOF
$held
EOF
  fi
  unclean=
}
# spec: electron/tests/probes/test_run_probes.py -- leaves in $D/line the report of the last leg that ran, or one naming the unfinished one
storage_legs() {
  unfinished() {
    printf '{"mode": "%s", "status": "incomplete", "reason": "%s"}' "$legged" "$1" > "$D/line"
  }
  for bundle in "$WKPROBE_A" "$WKPROBE_B"; do
    [ -x "$bundle" ] || { unfinished "no probe bundle at $bundle"; return; }
  done
  rm -rf "$D/state"
  mkdir "$D/state"
  for leg in write-a read-b reread-a; do
    case $leg in *-b) binary=$WKPROBE_B ;; *) binary=$WKPROBE_A ;; esac
    run_one "$binary" --mode "$legged" --leg "$leg" --state "$D/state" || { unfinished "$why (leg $leg)"; return; }
    # spec: electron/tests/probes/verify.py unfinished -- a leg that reports itself unfinished gives the mode its line, with its own reason
    if ! grep -q '"status" *: *"ok"' "$D/report"; then
      printf '{"leg": "%s", %s' "$leg" "$(tr -d '\n' < "$D/report" | sed 's/^{//')" > "$D/line"
      return
    fi
  done
  cp "$D/report" "$D/line"
}
storage() {
  legged=$1
  unclean=1
  storage_legs
  clean_storage
  cleaned=true
  [ -z "$left" ] || cleaned=false
  printf 'ELECTRON-PROBE {"cleaned": %s, "left": [%s], %s\n' "$cleaned" "$left" "$(tr -d '\n' < "$D/line" | sed 's/^{//')"
}
for mode in "$@"; do
  case $mode in
    storage|storage-named|storage-identified) storage "$mode" ;;
    *) if run_one "$WKPROBE" --mode "$mode"; then
         line
       else
         incomplete "$mode" "$why"
       fi ;;
  esac
done
# platform: kill -0 also succeeds on a child that exited and was not yet reaped, whose state is Z
alive=false
if kill -0 "$server" 2>/dev/null; then
  case "$(ps -o stat= -p "$server" 2>/dev/null)" in ''|*Z*) ;; *) alive=true ;; esac
fi
printf 'ELECTRON-PROBE {"mode": "server", "alive": %s, "hits": [%s]}\n' "$alive" "$(tr '\n' ',' < "$D/hits" | sed 's/,$//')"
