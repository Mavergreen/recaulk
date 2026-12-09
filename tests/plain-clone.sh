#!/bin/sh
# platform: host-agnostic -- git and a POSIX shell
# spec: tests/helpers/plain-clone.sh -- plain_clone CLONE DIFF GLOB... in a checkout clones it as a commit would hold
#       it, its uncommitted changes to tracked files applied and an untracked file outside the GLOBs left out; an
#       untracked, unignored file under a GLOB fails it, naming the file; under SHIPYARD_FIXTURE_HONESTY,
#       in a copy of the tree with no .git (honesty mode stages a fixture's declared inputs that way), it copies the
#       tree whole and DIFF is empty; with no .git and no honesty mode it fails
# inputs: tests/plain-clone.sh tests/helpers/plain-clone.sh
# inputs: $RECAULK_PASS_CLEAN/test.sh
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/plain-clone.sh
git --version > /dev/null 2>&1 || { echo "SKIP: no git that runs"; exit 77; }
d="$(mktemp -d "${TMPDIR:-/tmp}/plain clone.XXXXXX")"
trap 'rm -rf "${d:?}"' EXIT
unset SHIPYARD_FIXTURE_HONESTY
fail=0
bad() { echo "FAIL: $*"; fail=1; }

# spec: tests/helpers/plain-clone.sh -- honesty mode, no .git: the whole tree, a file in a directory and one whose
#       name holds a space among it, and no diff
mkdir -p "$d/bare/sub" "$d/bare/with space"
echo one > "$d/bare/top.txt"
echo two > "$d/bare/sub/inner.txt"
echo three > "$d/bare/with space/f.txt"
(cd "$d/bare" && SHIPYARD_FIXTURE_HONESTY=1 plain_clone "$d/bare clone" "$d/bare.diff") \
  > "$d/bare.log" 2>&1 \
  || bad "plain_clone failed in honesty mode with no .git: $(cat "$d/bare.log")"
for f in top.txt sub/inner.txt "with space/f.txt"; do
  cmp -s "$d/bare/$f" "$d/bare clone/$f" || bad "plain_clone with no .git did not copy $f"
done
[ -f "$d/bare.diff" ] && [ ! -s "$d/bare.diff" ] || bad "plain_clone with no .git left DIFF missing or not empty"
[ ! -e "$d/bare clone/.git" ] || bad "plain_clone with no .git made a .git"

# spec: tests/helpers/plain-clone.sh -- no honesty mode and no .git: refused, nothing made
# platform: an assignment before a function call outlives the call in bash's POSIX mode (10.9's sh), so it is undone
unset SHIPYARD_FIXTURE_HONESTY
if (cd "$d/bare" && plain_clone "$d/refused clone" "$d/refused.diff") > "$d/refused.log" 2>&1; then
  bad "plain_clone copied a tree with no .git outside honesty mode"
fi
grep -q 'has no .git' "$d/refused.log" \
  || bad "plain_clone with no .git did not say why it failed: $(cat "$d/refused.log")"
[ ! -e "$d/refused clone" ] || bad "plain_clone with no .git outside honesty mode made CLONE"

# spec: tests/helpers/plain-clone.sh -- a checkout, outside honesty mode: the commit, plus the uncommitted change to a
#       tracked file, and not an untracked file
mkdir "$d/repo"
(
  cd "$d/repo"
  git init -q .
  echo committed > tracked.txt
  git add tracked.txt
  git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m init
  echo changed > tracked.txt
  echo stray > untracked.txt
  mkdir src
  echo ignored > src/ignored.o
  echo '*.o' > .gitignore
  git add .gitignore
  git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m ignore
) > "$d/repo.log" 2>&1 || bad "could not make the scratch checkout: $(cat "$d/repo.log")"
(cd "$d/repo" && plain_clone "$d/repo clone" "$d/repo.diff" 'src/**' tracked.txt) > "$d/clone.log" 2>&1 \
  || bad "plain_clone failed in a checkout: $(cat "$d/clone.log")"
[ "$(cat "$d/repo clone/tracked.txt" 2>/dev/null)" = changed ] \
  || bad "plain_clone in a checkout did not carry the uncommitted change"
[ ! -e "$d/repo clone/untracked.txt" ] || bad "plain_clone in a checkout copied an untracked file"
[ -d "$d/repo clone/.git" ] || bad "plain_clone in a checkout did not clone"
[ -s "$d/repo.diff" ] || bad "plain_clone in a checkout wrote no DIFF for its uncommitted change"

# spec: tests/helpers/plain-clone.sh -- an untracked, unignored file under a GLOB is keyed (the key hashes the globs
#       on disk) but a commit does not hold it, so the clone would not be what was keyed: refused, the file named,
#       and nothing made. Once it is added it is cloned
echo new > "$d/repo/src/new file.c"
if (cd "$d/repo" && plain_clone "$d/new clone" "$d/new.diff" 'src/**' tracked.txt) > "$d/new.log" 2>&1; then
  bad "plain_clone cloned a checkout holding an untracked file under its globs"
fi
grep -q 'src/new file.c' "$d/new.log" || bad "plain_clone did not name the untracked file it refused: $(cat "$d/new.log")"
[ ! -e "$d/new clone" ] || bad "plain_clone refused an untracked file but made CLONE"
(cd "$d/repo" && git add "src/new file.c") > "$d/add.log" 2>&1 || bad "git add failed: $(cat "$d/add.log")"
(cd "$d/repo" && plain_clone "$d/added clone" "$d/added.diff" 'src/**' tracked.txt) > "$d/added.log" 2>&1 \
  || bad "plain_clone failed once the new file was added: $(cat "$d/added.log")"
[ "$(cat "$d/added clone/src/new file.c" 2>/dev/null)" = new ] || bad "plain_clone did not carry an added new file"

# spec: tests/helpers/plain-clone.sh -- no GLOB outside honesty mode is a caller's error, not "nothing to check"
if (cd "$d/repo" && plain_clone "$d/noglob clone" "$d/noglob.diff") > "$d/noglob.log" 2>&1; then
  bad "plain_clone in a checkout ran with no GLOB to check for untracked files"
fi
[ ! -e "$d/noglob clone" ] || bad "plain_clone with no GLOB made CLONE"

# spec: tests/fixtures/plain-make-spaced.fixture.sh -- the fixture hands plain_clone its own "# inputs:" globs
f=tests/fixtures/plain-make-spaced.fixture.sh
grep -q '^inputs="$(awk ' "$f" && grep -q 'plain_clone "\$@"' "$f" \
  || bad "$f does not pass its own # inputs: globs to plain_clone"

[ "$fail" = 0 ] && echo "PASS: plain-clone"
exit "$fail"
