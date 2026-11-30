#!/bin/sh
# platform: host-agnostic -- text in, text out; the awk is the 2007 one-true-awk 10.9 ships (no gensub, no
#           \< \>, no {n}, no length(array)) as well as gawk and mawk
set -eu
[ $# -eq 3 ] || { echo "usage: sh build/asm-rename.sh MAP IN.s OUT.s -- copies IN.s to OUT.s with every whole-token OLD of MAP's 'OLD NEW' lines renamed to NEW; a token is a run of [A-Za-z0-9_.\$], bare or inside double quotes; .asciz/.ascii/.string/.file/.ident lines and # comments are copied unchanged; exits 1 if IN.s already uses a NEW as any token" >&2; exit 2; }
map="$1"; in="$2"; out="$3"
[ -f "$map" ] || { echo "asm-rename: no map $map" >&2; exit 1; }
[ -f "$in" ] || { echo "asm-rename: no input $in" >&2; exit 1; }
tmp="$out.asm-rename.$$"
trap 'rm -f "$tmp"' EXIT
# platform: paths reach awk through ENVIRON, not -v, so a backslash or an '=' in one is not interpreted
AR_MAP="$map" awk '
BEGIN {
  map = ENVIRON["AR_MAP"]
  while ((getline l < map) > 0) {
    if (l ~ /^[ \t]*(#|$)/) continue
    n = split(l, f, /[ \t]+/)
    if (f[1] == "") { for (i = 1; i < n; i++) f[i] = f[i + 1]; n-- }
    if (n < 2) continue
    to[f[1]] = f[2]; order[++nm] = f[1]; whose[f[2]] = f[1]
  }
  close(map)
  strdir = "^([ \t]*(\"[^\"]*\"|[A-Za-z0-9_.$]+):)?[ \t]*\\.(asciz|ascii|string|file|ident)([ \t]|$)"
}
{ line[++nl] = $0 }
END {
  for (k = 1; k <= nl; k++) {
    s = line[k]
    if (s ~ strdir) { outl[k] = s; continue }
    # platform: clang writes ## comments after code, and a quoted symbol may precede one, so only a # outside double quotes starts a comment
    c = 0
    if (index(s, "#") > 0) {
      if (index(s, "\"") == 0) c = index(s, "#")
      else {
        q = 0; len = length(s)
        for (j = 1; j <= len; j++) {
          ch = substr(s, j, 1)
          if (q && ch == "\\") j++
          else if (ch == "\"") q = !q
          else if (!q && ch == "#") { c = j; break }
        }
      }
    }
    if (c > 0) { rest = substr(s, c); s = substr(s, 1, c - 1) } else rest = ""
    res = ""
    while (match(s, /[A-Za-z0-9_.$]+/)) {
      t = substr(s, RSTART, RLENGTH)
      pre = substr(s, 1, RSTART - 1)
      s = substr(s, RSTART + RLENGTH)
      u = t; if (substr(u, 1, 1) == "$") u = substr(u, 2)
      if ((u in whose) && !(u in seen)) { seen[u] = 1; printf "asm-rename: input already uses %s, the new name for %s\n", u, whose[u] > "/dev/stderr"; bad = 1 }
      if (t in to) t = to[t]
      else if (substr(t, 1, 1) == "$" && (substr(t, 2) in to)) t = "$" to[substr(t, 2)]
      res = res pre t
    }
    outl[k] = res s rest
  }
  if (bad) exit 1
  for (k = 1; k <= nl; k++) print outl[k]
}' < "$in" > "$tmp"
mv -f "$tmp" "$out"
