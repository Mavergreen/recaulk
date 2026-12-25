#!/bin/sh
# platform: host-agnostic -- preprocesses against the 10.9 SDK with clang22
# spec: build/macports-headers-excluded.txt -- each MacPorts header Recaulk does not stage is one MacPorts installs and
#       include/recaulk lacks, carries a reason, and changes nothing: a unit that includes it and then its consumers
#       preprocesses to the same tokens (line markers aside) and the same macros, but MacPorts' private ones, as the
#       same unit does with the SDK header it wraps, in C and in Objective-C; each tree must reach its own copy
#       (the wrapper, or the SDK's header), so a unit that never reached either cannot pass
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
  # spec: MacPorts' include/CoreServices/.keepme -- a header at Frameworks/<F>.framework/Headers/<H> is a CoreServices
  #       subframework's, meant to be reached as <CoreServices/../Frameworks/...>; its consumers are the public <H>
  #       and <CoreServices/CoreServices.h>, which reach the SDK's <F>.framework/Headers/<H> and never the wrapper.
  #       Any other header is reached by its own name, and a framework header <F/H> is the SDK's F.framework/Headers/H
  case "$h" in
    Frameworks/*.framework/Headers/*)
      spell=; sdk_tail="${h#Frameworks/}"; extra="${h##*/} CoreServices/CoreServices.h"; reach=no
      # platform: the 10.9 SDK's CarbonCore.framework has no MacTypes.h; its CarbonCore.h includes <MacTypes.h>, which
      #           is usr/include/MacTypes.h, so the SDK's own copy of such a header is the public one
      [ -f "$SDK/System/Library/Frameworks/CoreServices.framework/Frameworks/$sdk_tail" ] || sdk_tail="usr/include/${h##*/}" ;;
    */*)
      spell="$h"; extra=; reach=yes
      if [ -d "$SDK/System/Library/Frameworks/${h%%/*}.framework" ]; then sdk_tail="${h%%/*}.framework/Headers/${h#*/}"
      else sdk_tail="usr/include/$h"; fi ;;
    *) spell="$h"; sdk_tail="usr/include/$h"; extra=; reach=yes ;;
  esac
  mkdir -p "$d/with/$(dirname "$h")"
  cp "$mp/$h" "$d/with/$h"
  for lang in c objective-c; do
    {
      [ -z "$spell" ] || printf '#include <%s>\n' "$spell"
      [ -z "$extra" ] || printf '#include <%s>\n' $extra
      printf '#include <%s>\n' CoreFoundation/CoreFoundation.h sys/types.h signal.h
      [ "$lang" = c ] || printf '#include <Foundation/Foundation.h>\n'
    } > "$d/unit.c"
    pp "$d/with" "$lang" "$d/a" || { bad "$h ($lang): the unit does not preprocess with MacPorts' wrapper: $(grep -m1 error: "$d/a.log")"; continue; }
    pp "$d/without" "$lang" "$d/b" || { bad "$h ($lang): the unit does not preprocess with the SDK's header: $(grep -m1 error: "$d/b.log")"; continue; }
    # platform: line markers name each file the preprocessor entered, so they show which copy each tree reached
    "$CC" $FLAGS -arch x86_64 -I"$d/with" -x "$lang" -E "$d/unit.c" 2>/dev/null | grep '^# [0-9]' > "$d/a.lm" || :
    "$CC" $FLAGS -arch x86_64 -I"$d/without" -x "$lang" -E "$d/unit.c" 2>/dev/null | grep '^# [0-9]' > "$d/b.lm" || :
    if grep -F "\"$d/with/" "$d/a.lm" | grep -qF "/$h\""; then
      [ "$reach" = yes ] || bad "$h ($lang): the unit reached MacPorts' wrapper through its consumers ($extra)"
    else
      [ "$reach" = no ] || bad "$h ($lang): the unit never reached MacPorts' wrapper as <$spell>"
    fi
    grep -F "/$sdk_tail\"" "$d/b.lm" | grep -qvF "$d/" \
      || bad "$h ($lang): without the wrapper, the unit never reached the SDK's $sdk_tail as <$spell>"
    cmp -s "$d/a.i" "$d/b.i" \
      || bad "$h ($lang): MacPorts' wrapper changes the preprocessed tokens, so it is no no-op: $(diff "$d/b.i" "$d/a.i" | grep '^[<>]' | head -3 | tr '\n' ' ')"
    cmp -s "$d/a.m" "$d/b.m" \
      || bad "$h ($lang): MacPorts' wrapper changes the macros, so it is no no-op: $(diff "$d/b.m" "$d/a.m" | grep '^[<>]' | head -3 | tr '\n' ' ')"
  done
  # spec: MacPorts' include/CoreServices/.keepme -- the spelling meant to reach the wrapper does not preprocess with
  #       clang22: without the wrapper it names no file, and in MacPorts' own layout (CoreServices/ beside
  #       Frameworks/; install-headers installs no .keepme) it reaches the wrapper, whose #include_next of the same
  #       name names none either. So leaving the wrapper out loses no unit that preprocessed; this goes if one does
  if [ "$reach" = no ]; then
    spell="CoreServices/../$h"
    printf '#include <%s>\n' "$spell" > "$d/unit.c"
    if "$CC" $FLAGS -arch x86_64 -I"$d/without" -x c -E -P "$d/unit.c" > /dev/null 2> "$d/src.log"; then
      bad "$h: <$spell> now preprocesses without the wrapper, so compare the wrapper through it"
    fi
    mkdir -p "$d/with/CoreServices"
    if "$CC" $FLAGS -arch x86_64 -I"$d/with" -x c -E -P "$d/unit.c" > /dev/null 2> "$d/src.log"; then
      bad "$h: in MacPorts' own layout <$spell> now preprocesses, so the wrapper may do work: compare it there"
    else
      grep -qF "with/CoreServices/../$h:" "$d/src.log" \
        || bad "$h: in MacPorts' own layout <$spell> fails before the wrapper: $(grep -m1 error: "$d/src.log")"
    fi
  fi
done < "$d/list"
[ "$fail" = 0 ] && echo "macports-headers-excluded OK: $n wrappers, each a no-op in C and Objective-C"
exit $fail
