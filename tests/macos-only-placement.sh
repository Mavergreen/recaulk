#!/bin/sh
# platform: host-agnostic -- reads the tests' headers and the two lists as text; runs nothing
# spec: README.md "Tests" -- a macOS-only test runs in no Linux job, so each is in exactly one place that runs it: the
#       10.9 guest tier (tests/guest/run-macos-tier.sh, which needs only family packages), the pre-release check on
#       the 10.9 box (build/pre-release-check.sh, which needs Apple's command-line tools), or, named below with its
#       reason, only on a modern Mac. A new macOS-only test that is in none would run nowhere before a release.
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/.."
fail=0
bad() { echo "FAIL: $*"; fail=1; }
# spec: README.md "Tests" -- modern-Mac oracles of the native launch method 10.9 lacks, or a 10.14+ step, which skip (77)
#       on 10.9, an opt-in experiment, and the arm64 back-fill's checks, which run arm64 programs on Apple Silicon; the
#       10.9 guest and the 10.9 box both fail a skip, so neither can run them
modern="arm64-cxxabi objc-workspace-context-prepare objc-workspace-harness-errors objc-workspace-interruption objc-workspace-options
objc-workspace-recent-controls objc-workspace-reference"
listed() {  # FILE: the words of its names="..." assignment, which may span lines
  awk '/^names="/ { on = 1; sub(/^names="/, "") } on { e = sub(/".*$/, ""); print; if (e) exit }' "$1" | tr ' ' '\n' | grep . || :
}
guest="$(listed tests/guest/run-macos-tier.sh)"
pre="$(listed build/pre-release-check.sh)"
[ -n "$guest" ] || bad "tests/guest/run-macos-tier.sh lists no tests, so this test is not reading it"
[ -n "$pre" ] || bad "build/pre-release-check.sh lists no tests, so this test is not reading it"
macos="$(for f in tests/*.sh; do
  [ "$(sed -n '/^# platform:/{p;q;}' "$f" | sed -n 's/^# platform: \(macOS-only\).*/\1/p')" = macOS-only ] && basename "$f" .sh
done | sort)" || :
[ -n "$macos" ] || bad "no test says '# platform: macOS-only', so this test is not reading their headers"
all="$(printf '%s\n%s\n%s\n' "$guest" "$pre" "$modern" | tr ' ' '\n' | grep . | sort)"
dup="$(printf '%s\n' "$all" | uniq -d)"
[ -z "$dup" ] || bad "in more than one place: $(printf '%s ' $dup)"
for t in $macos; do
  printf '%s\n' "$all" | grep -qx "$t" || bad "tests/$t.sh is macOS-only and runs nowhere: list it in tests/guest/run-macos-tier.sh, build/pre-release-check.sh or this test's modern list"
done
for t in $all; do
  printf '%s\n' "$macos" | grep -qx "$t" || bad "$t is placed, but tests/$t.sh is not a macOS-only test"
done
[ "$fail" = 0 ] && echo "macos-only-placement: $(printf '%s\n' "$macos" | wc -l | tr -d ' ') macOS-only tests, each in one place"
exit "$fail"
