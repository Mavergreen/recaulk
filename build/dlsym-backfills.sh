#!/bin/sh
# platform: host-agnostic -- awk and sed only, from 10.9's BSD userland or ubuntu's
# spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md section 3 -- the names a dlsym override answers, by
#       framework group
#   usage: dlsym-backfills.sh DECLARATIONS IMAGE_LOCAL SYSTEM_OVERRIDES LINK_OPTIONS_DIR ARCHIVE [LINK_OPTIONS_MAP]
#          prints "<group> <name>" per line, sorted, to stdout; NAME is the C name, without Mach-O's leading "_".
#          The set is every build/declarations.txt "NAME HEADER" entry (no c++ qualifier, no "NAME - REASON"), less
#          every build/image-local-backfills.txt name and every name whose _NAME a system-overrides.txt line
#          ("<member> <symbol>") lists. A name ARCHIVE (librecaulk.a) does not define fails the run, naming it.
#          A name's group is by the frameworks of the member that defines it, by precedence Security,
#          CoreVideo, CoreServices, CoreGraphics, CoreFoundation; a member with none is "system". A back-fill's frameworks are
#          its LINK_OPTIONS_DIR/<member>.h; another member (MacPorts' mp-*) is measured from its object with
#          member-link-options.sh and LINK_OPTIONS_MAP (build-tree.sh's $W/link-options.map), "system" without one.
#          NM and AR default to nm and ar.
set -eu
[ $# -ge 5 ] || { echo "usage: dlsym-backfills.sh DECLARATIONS IMAGE_LOCAL SYSTEM_OVERRIDES LINK_OPTIONS_DIR ARCHIVE [LINK_OPTIONS_MAP]" >&2; exit 2; }
decl="$1"; imgl="$2"; sysov="$3"; lodir="$4"; archive="$5"; map="${6:-}"
NM="${NM:-nm}"; AR="${AR:-ar}"
SELF="$(cd "$(dirname "$0")" && pwd)"
D="$(mktemp -d "${TMPDIR:-/tmp}/dlsym-backfills.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT

# spec: build/dlsym-backfills.sh header -- the set: NAME HEADER entries, not C++, not image-local, not a name 10.9's system exports
awk '$0 !~ /^[ \t]*#/ && NF >= 2 && $2 != "-" && $3 != "c++" { print $1 }' "$decl" | LC_ALL=C sort -u > "$D/declared"
awk '$0 !~ /^[ \t]*#/ && NF { s = $1; sub(/^_/, "", s); print s }' "$imgl" > "$D/excluded"
awk '$0 !~ /^[ \t]*#/ && NF >= 2 { s = $2; sub(/^_/, "", s); print s }' "$sysov" >> "$D/excluded"
LC_ALL=C sort -u "$D/excluded" | LC_ALL=C comm -23 "$D/declared" - > "$D/set"

# platform: nm heads each line with the archive's path as given, which may hold a space; from its own directory that
#           prefix is the archive's bare name
# spec: README.md "How to use" -- a public back-fill may be defined by a forwarding member (fwd-N.o) that jumps to
#       ___recaulk_impl_NAME in the member holding the code; that member, whose frameworks the code needs, owns
#       the name. Rank 0: the member defining ___recaulk_impl_NAME; 1: a defining member other than fwd-*; 2: any.
(cd "$(dirname "$archive")" && "$NM" -gU -m -A "$(basename "$archive")") \
  | awk '$NF !~ /\.eh$/ && $NF ~ /^_/ { m = $1; sub(/^.*\.a:/, "", m); sub(/:$/, "", m); s = $NF; sub(/^_/, "", s)
           if (s ~ /^__recaulk_impl_/) { sub(/^__recaulk_impl_/, "", s); print s, 0, m, "impl"; next }
           if ($0 ~ /private external/) next
           print s, (m ~ /^fwd-/ ? 2 : 1), m, "pub" }' \
  | LC_ALL=C sort -k1,1 -k2,2n -k3,3 > "$D/defined"
# spec: build/dlsym-backfills.sh header -- a name is defined when its public (not private external) _NAME is; its owner is the best ranked member
awk '$4 == "pub" { print $1 }' "$D/defined" | LC_ALL=C sort -u > "$D/public"
awk 'FILENAME == ARGV[1] { p[$1] = 1; next } ($1 in p) && !seen[$1]++ { print $1, $3 }' "$D/public" "$D/defined" > "$D/defined1"

awk 'FILENAME == ARGV[1] { m[$1] = $2; next } { if ($1 in m) print $1, m[$1]; else print $1, "-" }' "$D/defined1" "$D/set" > "$D/owner"
missing="$(awk '$2 == "-" { print $1 }' "$D/owner" | tr '\n' ' ')"
if [ -n "$missing" ]; then
  echo "dlsym-backfills: in the opt-in set but not defined by $archive: $missing" >&2
  exit 1
fi

# spec: README.md "How to use" -- a trampoline holds no code: an fwd-* owner means the ___recaulk_impl_ lookup found nothing
fwdowned="$(awk '$2 ~ /^fwd-/ { print $1 " (" $2 ")" }' "$D/owner" | tr '\n' ' ')"
if [ -n "$fwdowned" ]; then
  echo "dlsym-backfills: owned only by a forwarding member, with no ___recaulk_impl_ definition: $fwdowned" >&2
  exit 1
fi

# spec: build/dlsym-backfills.sh header -- each owning member's group
awk '{ print $2 }' "$D/owner" | LC_ALL=C sort -u > "$D/members"
: > "$D/groups"
mkdir "$D/obj"
while read -r m; do
  base="${m%.o}"; base="${base#recaulk-}"
  if [ "${m#recaulk-}" != "$m" ] && [ -f "$lodir/$base.h" ]; then
    opts="$(sed -n 's/.*-framework[^,]*, [^A-Za-z]*\([A-Za-z]*\).*/-framework \1/p' "$lodir/$base.h")"
  elif [ -n "$map" ]; then
    (cd "$D/obj" && "$AR" -x "$(cd "$(dirname "$archive")" && pwd)/$(basename "$archive")" "$m") || exit 1
    opts="$(sh "$SELF/member-link-options.sh" options "$map" "$D/obj/$m")"
  else
    opts=
  fi
  g=system
  # spec: build/dlsym-backfills.sh header -- lowest precedence first, so the last match is the group
  for fw in CoreFoundation CoreGraphics CoreServices CoreVideo Security; do
    ! printf '%s\n' "$opts" | grep -qx -e "-framework $fw" || g="$fw"
  done
  echo "$m $g" >> "$D/groups"
done < "$D/members"

echo "# <group> <name>: a name librecaulk.a back-fills that dlsym answers once its group's member is linked; by build/dlsym-backfills.sh"
awk 'FILENAME == ARGV[1] { g[$1] = $2; next } { print tolower(g[$2]), $1 }' "$D/groups" "$D/owner" | LC_ALL=C sort
