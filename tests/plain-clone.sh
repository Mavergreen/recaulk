#!/bin/sh
# platform: host-agnostic -- git and a POSIX shell
# spec: tests/helpers/plain-clone.sh -- plain_clone CLONE DIFF in a checkout clones it as a commit would hold it, its
#       uncommitted changes to tracked files applied and an untracked file left out; in a copy of the tree with no
#       .git (shipyard's honesty mode stages a fixture's declared inputs that way) it copies the tree whole, and DIFF
#       is empty
# inputs: tests/plain-clone.sh tests/helpers/plain-clone.sh
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/plain-clone.sh
git --version > /dev/null 2>&1 || { echo "SKIP: no git that runs"; exit 77; }
d="$(mktemp -d "${TMPDIR:-/tmp}/plain clone.XXXXXX")"
trap 'rm -rf "${d:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }

# spec: tests/helpers/plain-clone.sh -- no .git: the whole tree, a file in a directory and one whose name holds a
#       space among it, and no diff
mkdir -p "$d/bare/sub" "$d/bare/with space"
echo one > "$d/bare/top.txt"
echo two > "$d/bare/sub/inner.txt"
echo three > "$d/bare/with space/f.txt"
(cd "$d/bare" && plain_clone "$d/bare clone" "$d/bare.diff") > "$d/bare.log" 2>&1 \
  || bad "plain_clone failed with no .git: $(cat "$d/bare.log")"
for f in top.txt sub/inner.txt "with space/f.txt"; do
  cmp -s "$d/bare/$f" "$d/bare clone/$f" || bad "plain_clone with no .git did not copy $f"
done
[ -f "$d/bare.diff" ] && [ ! -s "$d/bare.diff" ] || bad "plain_clone with no .git left DIFF missing or not empty"
[ ! -e "$d/bare clone/.git" ] || bad "plain_clone with no .git made a .git"

# spec: tests/helpers/plain-clone.sh -- a checkout: the commit, plus the uncommitted change to a tracked file, and not
#       an untracked file
mkdir "$d/repo"
(
  cd "$d/repo"
  git init -q .
  echo committed > tracked.txt
  git add tracked.txt
  git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m init
  echo changed > tracked.txt
  echo stray > untracked.txt
) > "$d/repo.log" 2>&1 || bad "could not make the scratch checkout: $(cat "$d/repo.log")"
(cd "$d/repo" && plain_clone "$d/repo clone" "$d/repo.diff") > "$d/clone.log" 2>&1 \
  || bad "plain_clone failed in a checkout: $(cat "$d/clone.log")"
[ "$(cat "$d/repo clone/tracked.txt" 2>/dev/null)" = changed ] \
  || bad "plain_clone in a checkout did not carry the uncommitted change"
[ ! -e "$d/repo clone/untracked.txt" ] || bad "plain_clone in a checkout copied an untracked file"
[ -d "$d/repo clone/.git" ] || bad "plain_clone in a checkout did not clone"
[ -s "$d/repo.diff" ] || bad "plain_clone in a checkout wrote no DIFF for its uncommitted change"

[ "$fail" = 0 ] && echo "PASS: plain-clone"
exit "$fail"
