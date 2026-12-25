#!/bin/sh
# platform: host-agnostic -- preprocesses against the 10.9 SDK with clang22
# spec: build/macports-headers-excluded.txt -- each MacPorts header Recaulk does not stage is one MacPorts installs and
#       include/recaulk lacks, carries a reason, and changes nothing: a unit that includes it and then its consumers
#       preprocesses to the same tokens (line markers aside) and the same macros, but MacPorts' private ones, as the
#       same unit does with the SDK header it wraps, in C and in Objective-C
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
fail=0
bad() { echo "FAIL: $*"; fail=1; }
inc="$T/include/recaulk"
mp="$W/mp-headers/include/LegacySupport"
[ -d "$mp" ] || { echo "FAIL: no MacPorts headers at $mp to compare with"; exit 1; }
d="$(mktemp -d "${TMPDIR:-/tmp}/macports-headers-excluded.XXXXXX")"
trap 'rm -rf "${d:?}"' EXIT
grep -v '^#' build/macports-headers-excluded.txt | awk 'NF' > "$d/list"
[ -s "$d/list" ] || { echo "macports-headers-excluded OK (none)"; exit 0; }
# platform: -dM prints macros whose bodies hold bytes grep takes for binary, so it reads them as text (-a)
# platform: MacPorts' private macros are its include guards (_MACPORTS_*) and its switches (__MPLS_*); a wrapper's
#           own guard and the switches it sets for CompilerProperties.h differ by construction, and matter only
#           through the public macros and tokens compared here
pp() { # pp DIR LANG OUT: preprocess $d/unit.c against DIR, as LANG, to OUT.i (tokens) and OUT.m (public macros)
  "$CC" $FLAGS -arch x86_64 -I"$1" -x "$2" -E -P "$d/unit.c" > "$3.i" 2> "$3.log" || return 1
  "$CC" $FLAGS -arch x86_64 -I"$1" -x "$2" -E -dM "$d/unit.c" 2>> "$3.log" | LC_ALL=C grep -a -Ev '^#define (_MACPORTS_|__MPLS_)' \
    | LC_ALL=C sort > "$3.m" || return 1
}
n=0
while read -r h reason; do
  n=$((n + 1))
  [ -n "$reason" ] || bad "build/macports-headers-excluded.txt gives $h no reason"
  [ -f "$mp/$h" ] || { bad "MacPorts installs no $h"; continue; }
  [ ! -e "$inc/$h" ] || bad "include/recaulk still carries MacPorts' $h"
  # platform: both trees are include/recaulk, one with MacPorts' wrapper and one without, so the comparison holds
  #           whether or not the build left it out
  rm -rf "$d/with" "$d/without"
  cp -R "$inc" "$d/with"
  cp -R "$inc" "$d/without"
  rm -f "$d/without/$h"
  mkdir -p "$d/with/$(dirname "$h")"
  cp "$mp/$h" "$d/with/$h"
  for lang in c objective-c; do
    {
      printf '#include <%s>\n' "$h"
      printf '#include <%s>\n' CoreFoundation/CoreFoundation.h sys/types.h signal.h
      [ "$lang" = c ] || printf '#include <Foundation/Foundation.h>\n'
    } > "$d/unit.c"
    pp "$d/with" "$lang" "$d/a" || { bad "$h ($lang): the unit does not preprocess with MacPorts' wrapper: $(grep -m1 error: "$d/a.log")"; continue; }
    pp "$d/without" "$lang" "$d/b" || { bad "$h ($lang): the unit does not preprocess with the SDK's header: $(grep -m1 error: "$d/b.log")"; continue; }
    cmp -s "$d/a.i" "$d/b.i" \
      || bad "$h ($lang): MacPorts' wrapper changes the preprocessed tokens, so it is no no-op: $(diff "$d/b.i" "$d/a.i" | grep '^[<>]' | head -3 | tr '\n' ' ')"
    cmp -s "$d/a.m" "$d/b.m" \
      || bad "$h ($lang): MacPorts' wrapper changes the macros, so it is no no-op: $(diff "$d/b.m" "$d/a.m" | grep '^[<>]' | head -3 | tr '\n' ' ')"
  done
done < "$d/list"
[ "$fail" = 0 ] && echo "macports-headers-excluded OK: $n wrappers, each a no-op in C and Objective-C"
exit $fail
