#!/bin/sh
# platform: host-agnostic -- reads symbols with nm (cctools on 10.9, llvm-nm in the release build), writes text
# spec: README.md "How to use" -- impl renames first, then private renames computed as if the impl renames
#       were already applied, as the drydock rewrites these maps replace did
set -eu
SELF="$(cd "$(dirname "$0")" && pwd)"
[ $# -ge 3 ] || { echo "usage: sh build/rename-maps.sh SYMLIST OUTDIR OBJ... -- writes OUTDIR/dylib/<stem>.map (each SYMLIST name OBJ defines as T becomes ___recaulk_impl_<name>, but a name build/macports-wrapped.txt lists for OBJ becomes ___recaulk_mp_<name>) and OUTDIR/static/<stem>.map (those, plus ___recaulk_<name> for every name build/forward-exclude.txt classes private and every private external any OBJ defines that build/image-local-shadows.txt does not list for its definer); an empty map is no file" >&2; exit 2; }
symlist="$1"; outdir="$2"; shift 2
[ -s "$symlist" ] || { echo "rename-maps: $symlist is empty or missing" >&2; exit 1; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/rename-maps.XXXXXX")"
trap 'rm -rf "${tmp:?}"' EXIT
LC_ALL=C sort -u "$symlist" > "$tmp/F"
awk '$3 == "private" { print $1, $2 }' "$SELF/forward-exclude.txt" > "$tmp/private"
awk '!/^#/ && NF >= 2 { print $1, $2 }' "$SELF/image-local-shadows.txt" > "$tmp/shadows"
awk '!/^#/ && NF >= 2 { print $1, $2 }' "$SELF/macports-wrapped.txt" > "$tmp/wrapped"
mkdir -p "$outdir/dylib" "$outdir/static"

# spec: tests/rename-maps.sh -- an object's map is looked up by its stem, so two objects may not share one
i=0
for obj in "$@"; do
  i=$((i + 1))
  stem="$(basename "$obj" .o)"
  [ ! -e "$tmp/stem.$stem" ] || { echo "rename-maps: $obj and $(cat "$tmp/stem.$stem") share the object name $stem.o, so would share a map" >&2; exit 1; }
  printf '%s\n' "$obj" > "$tmp/stem.$stem"
  rm -f "$outdir/dylib/$stem.map" "$outdir/static/$stem.map"
  "${NM:-nm}" -m "$obj" > "$tmp/nm.$i" || { echo "rename-maps: ${NM:-nm} -m failed on $obj" >&2; exit 1; }
  "${NM:-nm}" -gU "$obj" | awk 'NF == 3 && $2 == "T" { print $3 }' | LC_ALL=C sort -u > "$tmp/T"
  # spec: build/macports-wrapped.txt -- a wrapped name its member defines is renamed ___recaulk_mp_<name>, not impl;
  #       a line naming what its member does not define is stale
  awk -v M="$(basename "$obj")" '$1 == M { print $2 }' "$tmp/wrapped" | LC_ALL=C sort -u > "$tmp/wrap.$i"
  stale="$(LC_ALL=C comm -23 "$tmp/wrap.$i" "$tmp/T" | tr '\n' ' ')"
  [ -z "$stale" ] || { echo "rename-maps: build/macports-wrapped.txt names ${stale}for $(basename "$obj"), which does not define it" >&2; exit 1; }
  LC_ALL=C comm -12 "$tmp/T" "$tmp/F" | LC_ALL=C comm -23 - "$tmp/wrap.$i" > "$tmp/impl.$i"
done

# spec: tests/rename-maps.sh -- the hidden set, over every object as the impl renames leave it: a name an object impl-renames is gone from it
i=0
for obj in "$@"; do
  i=$((i + 1))
  awk -v M="$(basename "$obj")" -v S="$tmp/shadows" -v I="$tmp/impl.$i" '
    BEGIN {
      while ((getline l < S) > 0) { split(l, f, " "); if (f[1] == M) shadow[f[2]] = 1 }
      while ((getline l < I) > 0) impl[l] = 1
    }
    / non-external / || /\(undefined\)/ || !/private external/ { next }
    { n = $NF; if (n !~ /\.eh$/ && n !~ /^___recaulk_/ && !(n in shadow) && !(n in impl)) print n }' "$tmp/nm.$i"
done | LC_ALL=C sort -u > "$tmp/hidden"

i=0
for obj in "$@"; do
  i=$((i + 1))
  stem="$(basename "$obj" .o)"
  # spec: tests/rename-maps.sh -- impl lines, one OLD NEW pair per name and per name.eh
  while IFS= read -r sym; do
    n="${sym#_}"
    printf '_%s ___recaulk_impl_%s\n_%s.eh ___recaulk_impl_%s.eh\n' "$n" "$n" "$n" "$n"
  done < "$tmp/impl.$i" > "$tmp/impl.map"
  # spec: build/macports-wrapped.txt -- wrapped lines, in both maps, one OLD NEW pair per name and per name.eh
  while IFS= read -r sym; do
    n="${sym#_}"
    printf '_%s ___recaulk_mp_%s\n_%s.eh ___recaulk_mp_%s.eh\n' "$n" "$n" "$n" "$n"
  done < "$tmp/wrap.$i" >> "$tmp/impl.map"
  # spec: tests/rename-maps.sh -- every name nm lists for the object once the impl renames are applied: the old ones gone, the new present
  cat "$tmp/impl.$i" "$tmp/wrap.$i" > "$tmp/renamed.$i"
  awk -v I="$tmp/renamed.$i" '
    BEGIN { while ((getline l < I) > 0) { impl[l] = 1; impl[l ".eh"] = 1 } }
    { n = $NF; if (!(n in impl)) print n }' "$tmp/nm.$i" > "$tmp/after"
  sed 's/^_//; s/^/___recaulk_impl_/' "$tmp/impl.$i" | awk '{ print; print $0 ".eh" }' >> "$tmp/after"
  sed 's/^_//; s/^/___recaulk_mp_/' "$tmp/wrap.$i" | awk '{ print; print $0 ".eh" }' >> "$tmp/after"
  awk -v P="$tmp/private" -v H="$tmp/hidden" -v I="$tmp/renamed.$i" '
    BEGIN {
      while ((getline l < P) > 0) { split(l, f, " "); if (f[1] == "prefix") pre[++np] = f[2]; else ex[f[2]] = 1 }
      while ((getline l < H) > 0) hidden[l] = 1
      while ((getline l < I) > 0) impl[l] = 1
    }
    / non-external / { next }
    {
      n = $NF
      if (n ~ /\.eh$/ || n ~ /^___recaulk_/ || (n in impl)) next
      priv = (n in ex) || (n in hidden); for (j = 1; j <= np; j++) if (index(n, pre[j]) == 1) priv = 1
      if (priv) print n
    }' "$tmp/nm.$i" | LC_ALL=C sort -u > "$tmp/names"
  : > "$tmp/private.map"
  while IFS= read -r n; do
    new="___recaulk_$(printf '%s' "$n" | sed 's/^_*//')"
    if awk -v s="$new" '$0 == s { f = 1 } END { exit !f }' "$tmp/after"; then
      echo "rename-maps: $obj already names $new, the private name for $n" >&2; exit 1
    fi
    printf '%s %s\n%s.eh %s.eh\n' "$n" "$new" "$n" "$new" >> "$tmp/private.map"
  done < "$tmp/names"
  cat "$tmp/impl.map" "$tmp/private.map" > "$tmp/static.map"
  # spec: tests/rename-maps.sh -- an impl name is skipped above, so the two sets cannot meet; a name twice would mean they did
  dup="$(awk '{ print $1 }' "$tmp/static.map" | LC_ALL=C sort | uniq -d)"
  [ -z "$dup" ] || { echo "rename-maps: $obj would rename $dup twice" >&2; exit 1; }
  [ ! -s "$tmp/impl.map" ] || cp "$tmp/impl.map" "$outdir/dylib/$stem.map"
  [ ! -s "$tmp/static.map" ] || cp "$tmp/static.map" "$outdir/static/$stem.map"
done
