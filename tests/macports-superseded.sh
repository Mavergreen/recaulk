#!/bin/sh
# platform: host-agnostic -- reads MacPorts' archive and librecaulk.a with llvm-nm
# spec: build/macports-superseded.txt -- each MacPorts member Recaulk leaves out is one MacPorts' archive has, each
#       carries a reason, and librecaulk.a still defines, in a member of Recaulk's own, every global it defined
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
. build/lib.sh
fail=0
bad() { echo "FAIL: $*"; fail=1; }
# spec: build/build-lib.sh -- pass 1's archive holds MacPorts' members unrenamed; pass 2's rename them
mp="$W/mp/pass1/lib/libMacportsLegacySupport.a"
[ -f "$mp" ] || { echo "FAIL: no built libMacportsLegacySupport.a at $mp to compare with"; exit 1; }
grep -v '^#' build/macports-superseded.txt | awk 'NF' > "$B/superseded.list"
[ -s "$B/superseded.list" ] || { echo "macports-superseded OK (none)"; exit 0; }
while read -r m reason; do
  [ -n "$reason" ] || bad "build/macports-superseded.txt gives $m no reason"
  # platform: a common symbol (MacPorts 1.6.0's __mpls_abortmsg, one in each member that uses MPLS_ABORT) is a tentative
  #           definition every such member carries and the link merges, so leaving one member out drops no global
  syms="$("$NM" -gU -m "$mp" 2>/dev/null | awk -v m="$m" '/^$/ { next } /:$/ { cur = $0; sub(/:$/, "", cur); sub(/^.*\(/, "", cur); sub(/\)$/, "", cur); next } cur == m && / external / && !/private external/ && !/\(common\)/ { print $NF }')"
  [ -n "$syms" ] || { bad "MacPorts' archive has no member $m with globals"; continue; }
  # spec: README.md "How to use" -- a back-fill's public name is its forwarding trampoline's
  #       (fwd-*.o), and the member of Recaulk's own defines ___recaulk_impl_ and the name without its underscore
  "$NM" -gU -m -A "$T/lib/librecaulk.a" > "$B/superseded.nm"
  for s in $syms; do
    grep -q "recaulk-[^:]*: .* external $s\$" "$B/superseded.nm" && continue
    { grep -q "fwd-[^:]*: .* external $s\$" "$B/superseded.nm" \
        && grep -q "recaulk-[^:]*: .* external ___recaulk_impl_${s#_}\$" "$B/superseded.nm"; } \
      || bad "librecaulk.a no longer defines $s, which MacPorts' $m did"
  done
  "$NM" -A "$T/lib/librecaulk.a" | grep -q "mp-$m:" && bad "librecaulk.a still carries MacPorts' mp-$m"
done < "$B/superseded.list"
[ "$fail" = 0 ] && echo "macports-superseded OK"
exit $fail
