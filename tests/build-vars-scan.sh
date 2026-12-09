#!/bin/sh
# platform: host-agnostic -- the system's grep, and on 10.9 its grep 2.5.1, which reads the scan as the guest would
# spec: build/lib.sh recaulk_build_vars -- the scan finds every name on a line, whatever order its kinds come in: a
#       name it missed would never stop a seed. 10.9's grep 2.5.1, given -o and several -e patterns, drops a later
#       pattern's match that comes before an earlier pattern's on the same line, so one line here holds each kind
#       in each order, each name its own. A scan whose filter fails fails too, printing nothing.
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/.."
. build/lib.sh
fail=0
bad() { echo "FAIL: $*"; fail=1; }
d="$(mktemp -d "${TMPDIR:-/tmp}/build-vars-scan.XXXXXX")"
trap 'rm -rf "${d:?}"' EXIT

# spec: tests/build-vars-scan.sh header -- a tree of the scan's own shape: build/, a Makefile, vendor/, and a shipyard
#       scripts directory with components beside it; one line per order of the six kinds
mkdir -p "$d/root/build" "$d/root/vendor" "$d/sy/scripts" "$d/sy/components"
: > "$d/root/Makefile"
awk 'function perm(p, used, k,   i) {
       if (k > 6) { n++; line = ""
         for (i = 1; i <= 6; i++) line = line " " tok(substr(p, i, 1), n)
         print substr(line, 2); return }
       for (i = 1; i <= 6; i++) if (!(i in used)) { used[i] = 1; perm(p i, used, k + 1); delete used[i] }
     }
     function tok(c, n) {
       if (c == 1) return "$K1_" n
       if (c == 2) return "$(K2_" n ")"
       if (c == 3) return "$ENV{K3_" n "}"
       if (c == 4) return "os.environ[\"K4_" n "\"]"
       if (c == 5) return "getenv(\"K5_" n "\")"
       return "ifdef K6_" n
     }
     BEGIN { n = 0; perm("", u, 1) }' > "$d/root/build/orders.mk"
[ "$(wc -l < "$d/root/build/orders.mk")" -eq 720 ] || bad "the orders file has $(wc -l < "$d/root/build/orders.mk") lines, not 720"
awk '{ for (k = 1; k <= 6; k++) print "K" k "_" NR }' "$d/root/build/orders.mk" | sort > "$d/want"

seen=
for g in "$(command -v grep)" /usr/bin/grep; do
  [ -x "$g" ] && [ "$g" != "$seen" ] || continue
  seen=$g
  mkdir -p "$d/bin"
  ln -sf "$g" "$d/bin/grep"
  rc=0
  ( PATH="$d/bin:$PATH"; MAVERICKS_ROOT="$d/root"; SHIPYARD_SCRIPTS="$d/sy/scripts"
    recaulk_build_vars ) > "$d/got.raw" 2> "$d/err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    bad "recaulk_build_vars with $g exited $rc: $(cat "$d/err")"
    continue
  fi
  grep '^K[1-6]_' "$d/got.raw" | sort -u > "$d/got"
  missed="$(comm -23 "$d/want" "$d/got" | wc -l | tr -d ' ')"
  [ "$missed" -eq 0 ] \
    || bad "recaulk_build_vars with $g missed $missed of 4320 names, as $(comm -23 "$d/want" "$d/got" | head -3 | tr '\n' ' ')"
done

# spec: tests/build-vars-scan.sh header -- the filter after the scan failing (exit 2) fails the scan, printing nothing:
#       every sed and grep but the scan's own fails here
stub="$d/stub"
mkdir "$stub"
for t in sed grep; do
  printf '%s\n' '#!/bin/sh' "case \" \$* \" in *' -rhIoE '*) exec $(command -v "$t") \"\$@\" ;; esac" \
    "echo '$t: stub write error' >&2; exit 2" > "$stub/$t"
  chmod +x "$stub/$t"
done
rc=0
vars="$( PATH="$stub:$PATH"; MAVERICKS_ROOT="$d/root"; SHIPYARD_SCRIPTS="$d/sy/scripts"
  recaulk_build_vars 2> /dev/null )" || rc=$?
[ "$rc" -ne 0 ] || bad "recaulk_build_vars succeeded though the filter after its scan failed"
[ -z "$vars" ] || bad "with the filter after its scan failing, recaulk_build_vars still printed names"

[ "$fail" = 0 ] && echo "PASS: build-vars-scan"
exit "$fail"
