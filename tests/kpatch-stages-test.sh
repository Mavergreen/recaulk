#!/bin/sh
# platform: host-agnostic -- a stand-in ssh plays the guest; nothing is contacted
# spec: tests/guest/kpatch-stages.sh -- the stages run in order with three restarts; a failed stage fails the run but not
#       the stages after it; a guest that restarts by itself, or never comes back, ends the run, named
set -eu
cd "$(dirname "$0")/.."
d="$(mktemp -d "${TMPDIR:-/tmp}/kpatch-stages.XXXXXX")"
trap 'rm -rf "$d"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }
mkdir "$d/bin"
# spec: docs/kernel-patch-library.md "Tests" -- the guest's state: $G/boot is its boot number; FAILS, PANICS and DEAD name the stage, or restart, that goes wrong
cat > "$d/bin/ssh" <<'EOF2'
#!/bin/sh
for c in "$@"; do :; done
b="$(cat "$G/boot")"
[ ! -f "$G/dead" ] || exit 255
case "$c" in
  *bootsessionuuid*) echo "BOOT-$b" ;;
  *shutdown*) echo restart >> "$G/did"; echo $((b + 1)) > "$G/boot"; [ "${DEAD:-}" != "$b" ] || : > "$G/dead"; exit 255 ;;
  *kpatch-boot.sh*) s="${c##* }"; echo "$s" >> "$G/did"; echo "output of $s"
    [ "${PANICS:-}" != "$s" ] || { echo $((b + 1)) > "$G/boot"; exit 255; }
    [ "${FAILS:-}" != "$s" ] || exit 1 ;;
  *) echo "the guest's logs" ;;
esac
EOF2
# platform: 10.9 has no timeout(1), and the runner's is not what this tests
printf '#!/bin/sh\nshift\nexec "$@"\n' > "$d/bin/timeout"
chmod +x "$d/bin/ssh" "$d/bin/timeout"
run() { # run NAME [VAR=VALUE]: out, rc and did
  G="$d/$1"; mkdir "$G"; echo 1 > "$G/boot"; : > "$G/did"; shift
  rc=0
  out="$(env PATH="$d/bin:$PATH" G="$G" KPATCH_RESTART_TRIES=2 KPATCH_RESTART_PAUSE=0 "$@" sh tests/guest/kpatch-stages.sh "$G/logs" 2>&1)" || rc=$?
  did="$(tr '\n' ' ' < "$G/did")"
}
all='arm restart boot newer cpus1-arm restart cpus1 missing-arm restart missing '
run good
[ "$rc" = 0 ] && [ "$did" = "$all" ] || bad "a good guest: exit $rc, did '$did': $out"
[ "$(cat "$G/logs/newer.log")" = "output of newer" ] && [ -s "$G/logs/guest.log" ] || bad "a stage's output, or the guest's logs, were not kept"
run failing FAILS=boot
[ "$rc" = 1 ] && [ "$did" = "$all" ] || bad "a failed stage: exit $rc, did '$did', want 1 and every stage"
case "$out" in *"::error::boot failed (exit 1)"*) ;; *) bad "the failed stage is not named: $out" ;; esac
run panic PANICS=newer
[ "$rc" = 1 ] && [ "$did" = 'arm restart boot newer ' ] || bad "a panic: exit $rc, did '$did', want 1 and nothing after newer"
case "$out" in *"restarted by itself during newer"*) ;; *) bad "the panic is not named: $out" ;; esac
[ -s "$G/logs/guest.log" ] || bad "a panic's report was not collected"
run dead DEAD=2
[ "$rc" = 1 ] || bad "a guest that never comes back: exit $rc"
case "$out" in *"did not come back from a restart"*) ;; *) bad "the lost guest is not named: $out" ;; esac
[ "$fail" = 0 ] && echo "kpatch-stages OK"
exit "$fail"
