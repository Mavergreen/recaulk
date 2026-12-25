#!/bin/sh
# platform: host-agnostic -- a compiler wrapper for make's CC and recaulk_cc: every argument stays one word
#   usage: cc-rename.sh REALCC ARGS...   With RECAULK_RENAME_MAPS set and $RECAULK_RENAME_MAPS/<object>.map
#          non-empty, compiles ARGS to assembly (-c becomes -S), renames its symbols with asm-rename.sh and
#          assembles that; otherwise runs REALCC ARGS untouched
set -eu
SELF="$(cd "$(dirname "$0")" && pwd)"
[ $# -ge 1 ] || { echo "usage: sh build/cc-rename.sh REALCC ARGS..." >&2; exit 2; }
real="$1"; shift

# platform: quoting a word for eval, so the assembling half's argument list survives as separate words
shq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

# platform: make and recaulk_cc give arbitrary flags, so find -c, the object and the source among arbitrary flags, skipping the words flags take as values
out=""; src=""; havec=""; p2=""; depout=""; havemt=""; havemf=""; skip=""
for a in "$@"; do
  if [ -n "$skip" ]; then
    case "$skip" in
      o) out="$a" ;;
      drop) ;;
      keep) p2="$p2 $(shq "$a")" ;;
    esac
    skip=""
    continue
  fi
  case "$a" in
    -o) skip=o ;;
    -o?*) out="${a#-o}" ;;
    -c) havec=1; p2="$p2 $(shq "$a")" ;;
    -x) skip=drop ;;
    -x?*) ;;
    -g|-g?*) ;;
    -MT|-MQ) havemt=1; skip=drop ;;
    -MF) havemf=1; skip=drop ;;
    -MD|-MMD|-MP|-MG) depout=1 ;;
    -include|-imacros|-isysroot|-arch|-I|-D|-U|-isystem|-iquote|-idirafter|-target|-F|-framework|-Xclang|-mllvm|-MJ|-iframework|-include-pch|--sysroot|-L|-l|-Xlinker|-Xpreprocessor|-Xassembler|-z|-u|-working-directory)
      p2="$p2 $(shq "$a")"; skip=keep ;;
    -*) p2="$p2 $(shq "$a")" ;;
    *.c|*.m|*.mm|*.cc|*.cpp|*.cxx|*.C|*.i|*.ii) src="$a" ;;
    *) p2="$p2 $(shq "$a")" ;;
  esac
done

# platform: a map for this object means its symbols must be renamed, so a call that cannot be (no -c, or a
#           source that is not C-family text, such as .s or .S) fails rather than build an unrenamed object
map=""
if [ -n "${RECAULK_RENAME_MAPS:-}" ] && [ -n "$out" ]; then
  base="$(basename "$out" .o)"
  map="$RECAULK_RENAME_MAPS/$base.map"
  [ -s "$map" ] || map=""
  if [ -n "$map" ] && { [ -z "$havec" ] || [ -z "$src" ]; }; then
    echo "cc-rename: $map exists, but this call has no -c or no C-family source file (a .s or .S source is refused), so $out cannot be renamed" >&2
    exit 1
  fi
fi
[ -n "$map" ] || exec "$real" "$@"

tmp="$out.rename.$$"
trap 'rm -f "$tmp.s" "$tmp.s.renamed" "$tmp.direct.o" "$tmp.direct.nm" "$tmp.cold"' EXIT

# platform: clang22 writes no directive for a function's cold flag (n_desc N_COLD_FUNC, 0x400, which ld64 uses to
#           place it last), so assembly loses it; a direct compile of the same arguments, less the dependency
#           options, says which defined symbols carry it. nm -x prints n_desc as its fourth field in cctools' nm
#           and llvm-nm alike (10.9's nm -m shows no cold flag); Apple clang 6 sets none
direct=""; skip=""
for a in "$@"; do
  if [ -n "$skip" ]; then
    [ "$skip" != o ] || direct="$direct -o $(shq "$tmp.direct.o")"
    skip=""
    continue
  fi
  case "$a" in
    -o) skip=o ;;
    -o?*) direct="$direct -o $(shq "$tmp.direct.o")" ;;
    -MT|-MQ|-MF) skip=drop ;;
    -MD|-MMD|-MP|-MG) ;;
    *) direct="$direct $(shq "$a")" ;;
  esac
done
eval "\"\$real\" $direct"
nm="${NM:-}"
if [ -z "$nm" ]; then nm=nm; [ -x "$(dirname "$real")/llvm-nm" ] && nm="$(dirname "$real")/llvm-nm"; fi
"$nm" -x "$tmp.direct.o" > "$tmp.direct.nm" || { rm -f "$tmp.direct.nm"; echo "cc-rename: $nm -x could not read $tmp.direct.o, so its cold flags are unknown" >&2; exit 1; }
CR_MAP="$map" awk '
  BEGIN {
    m = ENVIRON["CR_MAP"]
    while ((getline l < m) > 0) { n = split(l, f, /[ \t]+/); if (f[1] == "") { f[1] = f[2]; f[2] = f[3]; n-- } if (n >= 2 && f[1] !~ /^#/) to[f[1]] = f[2] }
  }
  NF >= 6 && $3 != "00" && substr($4, 2, 1) ~ /[4567cdefCDEF]/ { s = $NF; if (s in to) s = to[s]; print s }' "$tmp.direct.nm" > "$tmp.cold"
rm -f "$tmp.direct.nm" "$tmp.direct.o"

# platform: the source half: -c becomes -S and the output is the temporary assembly; a dependency file, which the
#           temporary would otherwise name, keeps the object's own name and target
n=$#
i=0; skip=""
while [ "$i" -lt "$n" ]; do
  a="$1"; shift; i=$((i + 1))
  if [ -n "$skip" ]; then skip=""; continue; fi
  case "$a" in
    -c) set -- "$@" -S ;;
    -o) skip=1; set -- "$@" -o "$tmp.s" ;;
    -o?*) set -- "$@" -o "$tmp.s" ;;
    *) set -- "$@" "$a" ;;
  esac
done
if [ -n "$depout" ]; then
  [ -n "$havemt" ] || set -- "$@" -MQ "$out"
  [ -n "$havemf" ] || set -- "$@" -MF "${out%.o}.d"
fi
"$real" "$@"
sh "$SELF/asm-rename.sh" "$map" "$tmp.s" "$tmp.s.renamed"
while IFS= read -r c; do printf '\t.desc\t"%s", 0x400\n' "$c"; done < "$tmp.cold" >> "$tmp.s.renamed"
rm -f "$tmp.cold"
# platform: nmedit -R cannot make a common symbol private ("not defined in"), and MacPorts legacy-support 1.6.0's
#           MPLS_ABORT declares one, __mpls_abortmsg, in every module that uses it; a private external common still
#           merges across the members one link loads, and leaves no consumer an export
awk '$1 == ".comm" { split($2, f, ","); if (f[1] ~ /^"?___recaulk_/) printf "\t.private_extern\t%s\n", f[1] }' \
  "$tmp.s.renamed" > "$tmp.cold"
cat "$tmp.cold" >> "$tmp.s.renamed"
rm -f "$tmp.cold"

# platform: the assembling half: the same flags less the source, the object, -x, -g and the dependency options (the assembly carries the .file and .loc a -g needs, and Apple clang 6 refuses -g on it)
eval "set -- $p2"
"$real" "$@" -Wno-unused-command-line-argument -x assembler -c "$tmp.s.renamed" -o "$out"
