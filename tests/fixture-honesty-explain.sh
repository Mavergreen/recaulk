#!/bin/sh
# platform: host-agnostic
# spec: build/fixture-honesty.sh same_inputs -- the build and fixture-honesty jobs' key lines for release-build agree
#       when only their host: lines differ (separate runners, perhaps on different kernels during an image rollout),
#       and disagree, naming the line, when anything else does: a shipyard script that moved between the jobs
set -eu
cd "$(dirname "$0")/.."
d="$(mktemp -d "${TMPDIR:-/tmp}/fixture-honesty-explain.XXXXXX")"   # template: 10.9 BSD mktemp requires one
trap 'rm -rf "${d:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }
h() { printf '%064d' "$1"; }

# spec: shipyard scripts/lib/input-key.sh input_key_explain -- "<sha256>  <name>" lines, sorted, the host last here
{ echo "$(h 1)  \$SHIPYARD_SCRIPTS/lib/input-key.sh"; echo "$(h 2)  decl:tests/fixtures/release-build.fixture.sh"
  echo "$(h 3)  src/objc/timer.m"; } > "$d/common"
{ cat "$d/common"; echo "$(h 4)  host:os-release"; echo "$(h 5)  host:uname"; } > "$d/build"
{ cat "$d/common"; echo "$(h 6)  host:os-release"; echo "$(h 7)  host:uname"; } > "$d/honest-host"
sed "s|^$(h 1)  |$(h 8)  |" "$d/honest-host" > "$d/honest-moved"
{ echo 'a line a sourced file printed'; cat "$d/build"; } > "$d/build-noisy"

rc=0; out="$(sh build/fixture-honesty.sh --compare-explain "$d/build" "$d/honest-host" 2>&1)" || rc=$?
[ "$rc" = 0 ] || bad "key lines that differ only in host: did not match (exit $rc): $out"

rc=0; out="$(sh build/fixture-honesty.sh --compare-explain "$d/build-noisy" "$d/build" 2>&1)" || rc=$?
[ "$rc" = 0 ] || bad "a line not of the key-line form was compared (exit $rc): $out"

rc=0; out="$(sh build/fixture-honesty.sh --compare-explain "$d/build" "$d/honest-moved" 2>&1)" || rc=$?
[ "$rc" = 1 ] || bad "a moved \$SHIPYARD_SCRIPTS/ file did not fail the comparison (exit $rc): $out"
case "$out" in *"> $(h 8)  \$SHIPYARD_SCRIPTS/lib/input-key.sh"*) ;; *) bad "the failure does not name the moved line: $out" ;; esac
case "$out" in *"FAIL: inputs differ between jobs (shipyard or an installed SDK moved?); rerun"*) ;; *) bad "the failure does not say to rerun: $out" ;; esac
case "$out" in *host:*) bad "the failure names a host: line: $out" ;; esac

# spec: build/fixture-honesty.sh same_inputs -- an installed SDK's sdk: line is an input like any other, compared, not
#       dropped: each job records its lines right after its build, so both see the SDK that build fetched
{ cat "$d/build"; echo "$(h 9)  sdk:/usr/local/mavergreen/sdk10-9/mavergreen.plist"; } > "$d/build-sdk"
rc=0; out="$(sh build/fixture-honesty.sh --compare-explain "$d/build-sdk" "$d/build" 2>&1)" || rc=$?
[ "$rc" = 1 ] || bad "an sdk: line on one side alone did not fail the comparison (exit $rc): $out"
case "$out" in *"< $(h 9)  sdk:/usr/local/mavergreen/sdk10-9/mavergreen.plist"*) ;; *) bad "the failure does not name the sdk: line: $out" ;; esac

: > "$d/empty"
rc=0; out="$(sh build/fixture-honesty.sh --compare-explain "$d/empty" "$d/build" 2>&1)" || rc=$?
[ "$rc" = 1 ] || bad "a shipped file with no key line matched (exit $rc): $out"

[ "$fail" = 0 ] && echo "PASS: fixture-honesty-explain"
exit "$fail"
