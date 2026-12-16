#!/bin/sh
# platform: host-agnostic -- nm reads Mach-O archives and objects
# spec: build/state-inventory.txt -- every piece of state in librecaulk.a's and librecaulk-dlsym.a's members, read from the built objects (so
#       MacPorts' members too, and function-local statics), is classified shared, per-copy, image-local, other-means
#       or queued, by exactly one line, and every line classifies something a member defines; a member with an unlisted
#       static fails it.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
tmp="$(mktemp -d "${TMPDIR:-/tmp}/state-inventory.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
list=build/state-inventory.txt
fail=0

# spec: build/state-inventory.txt -- state ARCHIVE: "<member> <symbol>" for each symbol a member defines in a __DATA
#       section that can change, in every architecture the archive has
# platform: nm names the archive in what it prints, and a path holding a space would split its fields, so it reads
#           the archive from the archive's own directory
state() {
  (cd "$(dirname "$1")" && "$NM" -m -A -arch all "$(basename "$1")") > "$tmp/nm" \
    || { echo "FAIL: $NM could not read $1"; return 1; }
  [ -s "$tmp/nm" ] || { echo "FAIL: no symbols read from $1"; return 1; }
  awk '
    /\(undefined\)/ { next }
    /\(__DATA,__const\)/ || /\(__DATA,__cfstring\)/ { next }
    !/\(__DATA,[^)]*\)/ && !/\(common\)/ { next }
    {
      # platform: llvm-nm -A heads a member line "archive.a:member.o:", and in a universal archive
      #           "(for architecture A):archive.a:member.o:"
      m = $0; sub(/:[ \t].*$/, "", m); sub(/^.*\.a:/, "", m)
      # spec: src/backfills/cxxabi_typeinfo.c declares exactly these weak const
      #       type_info records. nm -m -A on the clang 6 archive shows them
      #       in __datacoal_nt. Keep other members, sections and names visible.
      if (m == "recaulk-cxxabi_typeinfo.o" && /\(__DATA,__datacoal_nt\) weak external / &&
          $NF ~ /^__ZTI(PK?)?(Dh|Du|g|n|o)$/) next
      print m, $NF
    }' "$tmp/nm" | LC_ALL=C sort -u
}

# spec: build/state-inventory.txt -- check STATE: FAIL lines for each symbol of STATE the list does not classify and
#       each line that matches nothing
check() {
  awk -v L="$list" '
    function rx(s) { gsub(/[.$^+?()[\]{}|\\]/, "\\\\&", s); gsub(/\*/, ".*", s); return "^" s "$" }
    BEGIN {
      ok["shared"] = ok["per-copy"] = ok["image-local"] = ok["other-means"] = ok["queued"] = 1
      while ((getline l < L) > 0) {
        if (l ~ /^#/ || l ~ /^[ \t]*$/) continue
        n++; split(l, f, " "); mem[n] = rx(f[1]); sym[n] = rx(f[2]); text[n] = f[1] " " f[2]
        if (!(f[3] in ok)) { print "FAIL: " L " gives " text[n] " the class \"" f[3] "\": want shared, per-copy, image-local, other-means or queued"; bad = 1 }
        if (f[4] == "") { print "FAIL: " L " gives " text[n] " no reason"; bad = 1 }
      }
    }
    {
      found = 0; which = ""
      for (i = 1; i <= n; i++) if ($1 ~ mem[i] && $2 ~ sym[i]) { found++; used[i] = 1; which = which (found > 1 ? "; " : "") text[i] }
      if (!found) { print "FAIL: " $1 " defines " $2 ", which " L " does not classify"; bad = 1 }
      else if (found > 1) { print "FAIL: " $1 " " $2 " is classified by " found " lines of " L ": " which; bad = 1 }
    }
    END {
      for (i = 1; i <= n; i++) if (!used[i]) { print "FAIL: " L " lists " text[i] ", which no member defines"; bad = 1 }
      exit bad
    }' "$1"
}

state "$T/lib/librecaulk.a" > "$tmp/state" || exit 1
state "$T/lib/librecaulk-dlsym.a" > "$tmp/state-dlsym" || exit 1
grep -q '^recaulk-dlsym\.o ' "$tmp/state-dlsym" \
  || { echo "FAIL: librecaulk-dlsym.a's state lacks recaulk-dlsym.o's cache, so this test reads it wrongly"; exit 1; }
cat "$tmp/state-dlsym" >> "$tmp/state"
[ -s "$tmp/state" ] || { echo "FAIL: no state read from librecaulk.a, so this test proves nothing"; exit 1; }
grep -q '^recaulk-ulock\.o ' "$tmp/state" && grep -q '^mp-' "$tmp/state" \
  || { echo "FAIL: librecaulk.a's state lacks ulock's or MacPorts' members, so this test reads it wrongly"; exit 1; }
check "$tmp/state" || fail=1

# spec: build/state-inventory.txt -- the control: a member whose two statics nothing lists fails the check, naming both
"$CC" $FLAGS -arch x86_64 -c tests/c/state_inventory_control.c -o "$tmp/state_inventory_control.o"
"$AR" rcs "$tmp/control.a" "$tmp/state_inventory_control.o"
state "$tmp/control.a" > "$tmp/control-state" || exit 1
cat "$tmp/state" "$tmp/control-state" > "$tmp/with-control"
if check "$tmp/with-control" > "$tmp/control-out"; then
  echo "FAIL: a member with unlisted statics passes the check"; fail=1
fi
for s in _state_inventory_control_file _state_inventory_control.calls; do
  grep -qxF "FAIL: state_inventory_control.o defines $s, which $list does not classify" "$tmp/control-out" \
    || { echo "FAIL: the check does not name the control's unlisted $s:"; cat "$tmp/control-out"; fail=1; }
done

[ "$fail" = 0 ] && echo "state inventory OK"
exit "$fail"
