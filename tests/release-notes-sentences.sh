#!/bin/sh
# platform: host-agnostic -- reads the release notes as text
# spec: the mavergreen-conventions skill, "Release notes" -- each file in release-notes/next/changes is one sentence that shipyard's
#       check-release-sentence.sh takes. CI asks only in its build job, after a landing, and a sentence it refuses stops the run
#       before anything reaches 10.9; so `make test` asks here, wherever shipyard is installed.
set -eu
cd "$(dirname "$0")/.."
. build/msc.sh 2>/dev/null || { echo "SKIP: no shipyard here to check the sentences with"; exit 77; }
D="$(mktemp -d "${TMPDIR:-/tmp}/release-notes-sentences.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
fail=0
check() { sh "$SHIPYARD/check-release-sentence.sh" "$1"; }
words() { awk -v n="$1" 'BEGIN { for (i = 1; i < n; i++) printf "word "; print "word." }'; }
words 30 > "$D/thirty"; words 31 > "$D/more"
check "$D/thirty" || { echo "FAIL: a sentence of 30 words is refused"; fail=1; }
! check "$D/more" 2>/dev/null || { echo "FAIL: a sentence of 31 words is taken"; fail=1; }
for note in release-notes/next/changes/*; do
  [ -f "$note" ] || continue
  check "$note" || { echo "FAIL: $note"; fail=1; }
done
[ "$fail" = 0 ] || exit 1
echo 'release-notes-sentences OK'
