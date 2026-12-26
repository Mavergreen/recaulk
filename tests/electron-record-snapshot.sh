#!/bin/sh
# platform: host-agnostic -- no Node: any file will do for a blob
# spec: electron/runtime/node/EHNodeSnapshot.h -- the record that record-snapshot.sh writes. That the runtime takes it is
#       tests/electron/node-host.sh's to show
set -eu
cd "$(dirname "$0")/.."
script="$PWD/electron/runtime/node/record-snapshot.sh"
D="$(mktemp -d "${TMPDIR:-/tmp}/record-snapshot.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
bad() { echo "FAIL: $*"; exit 1; }
mode() { ls -l "$1" | cut -c1-10; }

printf hello > "$D/blob"
cat > "$D/want" <<'EOF'
mavergreen node snapshot 1
release 24.24.0-mavericks.15
size 5
sha256 2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824
EOF
for mask in 077 022 000; do
  rm -f "$D/blob.record"
  (umask "$mask"; sh "$script" "$D/blob" 24.24.0-mavericks.15) || bad "umask $mask: it failed"
  cmp "$D/want" "$D/blob.record" || bad "umask $mask: another record"
  [ "$(mode "$D/blob.record")" = -rw-r--r-- ] || bad "umask $mask: the record's mode is $(mode "$D/blob.record")"
done

refused() {   # refused WHAT ARGUMENT...: exit 64, and the record that was there stays
  what="$1"; shift
  rc=0
  sh "$script" "$@" 2> "$D/said" || rc=$?
  [ "$rc" = 64 ] && [ -s "$D/said" ] || bad "$what: exit $rc, not 64 with a reason"
  cmp "$D/want" "$D/blob.record" || bad "$what: the record changed"
}
refused "a release of two lines" "$D/blob" "24.24.0-mavericks.15
size 5"
refused "a release that ends its line" "$D/blob" "24.24.0-mavericks.15
"
refused "no release" "$D/blob" ""
: > "$D/empty"
refused "an empty blob" "$D/empty" 24.24.0-mavericks.15
[ "$(ls "$D" | tr '\n' ' ')" = "blob blob.record empty said want " ] || bad "it left something behind: $(ls "$D")"
echo 'electron-record-snapshot OK'
