#!/bin/sh
# platform: host-agnostic
# spec: INGREDIENTS.md "clang22" -- clang-22 repackages on every Recaulk release, so a clang22 pin that cut a Recaulk
#       release would make the two repos release each other forever; a clang22 bump reaches Recaulk's bytes at its
#       next release for another reason. cctools takes Recaulk through clang22, so its pin is held the same way.
# spec: INGREDIENTS.md "drydock" -- drydock only checks Recaulk in tests, so its pin is no release input either
set -eu
cd "$(dirname "$0")/.."
fail=0
bad() { echo "FAIL: $*"; fail=1; }

declared="$(awk '/^## / { on = ($0 == "## Declared state"); next } on && /^- [^:]+:/ { sub(/^- [^:]+: */, ""); print }' INGREDIENTS.md)"
[ -n "$declared" ] || bad "INGREDIENTS.md declares no state, so this test cannot tell what releases Recaulk"
printf '%s\n' "$declared" | grep -q '^UPSTREAM_VERSION$' || bad "the declared state lost its upstream entry, so this test is not reading it: $declared"
pins="components/clang22/version components/clang22/linux-sha256 components/cctools/version"
set -f
for d in $declared; do
  d="${d%%:*}"
  for pin in $pins; do
    case "$pin" in $d) bad "the declared state names $d, which holds $pin: a clang22 bump would cut a Recaulk release, which clang-22 repackages on, forever" ;; esac
  done
done
set +f

# spec: SKILL.md "A release is a declared state, not an event" (QUEUE 230) -- the push run is the one publisher, so the declared state above is the whole release trigger
[ ! -e .github/workflows/repackage-on-ingredient-bump.yml ] \
  || bad "repackage-on-ingredient-bump.yml is back: a second publisher, whose paths this test no longer reads"

# spec: INGREDIENTS.md "drydock" -- no Recaulk byte comes from drydock, so its bump cuts no release and repackages nothing
set -f
for d in $declared; do
  case components/drydock/version in ${d%%:*}) bad "the declared state names $d, which holds components/drydock/version: a drydock bump would cut a Recaulk release that changes no shipped byte" ;; esac
done
set +f
grep -q -- '^- release-input:components/drydock/\*: [^ ]' INGREDIENTS.md \
  || bad "INGREDIENTS.md does not declare components/drydock/* a release-input deviation"

# spec: INGREDIENTS.md "python315" -- python315 only runs tests on the 10.9 guest tier, so its pin is no release input either
set -f
for d in $declared; do
  case components/python315/version in ${d%%:*}) bad "the declared state names $d, which holds components/python315/version: a python315 bump would cut a Recaulk release that changes no shipped byte" ;; esac
done
set +f
grep -q -- '^- release-input:components/python315/\*: [^ ]' INGREDIENTS.md \
  || bad "INGREDIENTS.md does not declare components/python315/* a release-input deviation"

# spec: INGREDIENTS.md "Aqua WebKit" -- only the Electron runtime's stage-0 probes install it, so its pin is no release
#       input either
set -f
for d in $declared; do
  case components/aquawebkit/version in ${d%%:*}) bad "the declared state names $d, which holds components/aquawebkit/version: an Aqua WebKit bump would cut a Recaulk release that changes no shipped byte" ;; esac
done
set +f
grep -q -- '^- release-input:components/aquawebkit/\*: [^ ]' INGREDIENTS.md \
  || bad "INGREDIENTS.md does not declare components/aquawebkit/* a release-input deviation"

# spec: INGREDIENTS.md "node24" -- only the Electron runtime, which nothing ships yet, is built against it
set -f
for d in $declared; do
  case components/node24/version in ${d%%:*}) bad "the declared state names $d, which holds components/node24/version: a node24 bump would cut a Recaulk release that changes no shipped byte" ;; esac
done
set +f
grep -q -- '^- release-input:components/node24/\*: [^ ]' INGREDIENTS.md \
  || bad "INGREDIENTS.md does not declare components/node24/* a release-input deviation"

grep -qx -- '- self-upstream-exclude:components/clang22/linux-sha256: [^ ].*' INGREDIENTS.md \
  || bad "INGREDIENTS.md does not exclude components/clang22/linux-sha256 from own code, so the pins bot's digest commit would date a new Recaulk version"

[ "$fail" = 0 ] && echo "clang22-not-a-release-input OK"
exit $fail
