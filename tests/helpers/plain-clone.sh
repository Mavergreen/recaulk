#!/bin/sh
# platform: host-agnostic -- git
# spec: build/build-tree.sh header -- plain_clone CLONE DIFF GLOB...: clones this checkout into CLONE as a commit
#       would hold it: the checkout's uncommitted changes to tracked files go with it (written to DIFF on the way); an
#       untracked new file does not, so it is tested only once it is added
# spec: tests/plain-clone.sh -- the GLOBs are the caller's fixture's "# inputs:" globs. Its key hashes them as they
#       are on disk, an untracked file included, and a clone leaves that file out: a fixture built from the clone
#       would be published under a key that already holds the file, and reused, stale, once it is added. So an
#       untracked file under a GLOB that .gitignore does not cover fails the clone, named; the contributor adds it
#       or removes it. Failing, not copying it in: the clone stays what a commit would hold, and naming a file in a
#       portable shell is simpler than copying a list of names that may hold any byte
# spec: tests/plain-clone.sh -- under SHIPYARD_FIXTURE_HONESTY (shipyard runs a fixture in a copy holding only its
#       declared inputs, with no .git) the tree is copied whole into CLONE and DIFF is left empty: it is already what
#       the build may read. Otherwise a tree with no .git is refused: what else it holds is not what a commit would,
#       and a fixture built from it would be published under a key that does not determine it
plain_clone() {
  if [ -n "${SHIPYARD_FIXTURE_HONESTY-}" ] && [ ! -e .git ]; then
    : > "$2" || return 1
    mkdir "$1" && cp -R ./. "$1/" || return 1
    return 0
  fi
  [ -e .git ] || { echo "FAIL: $(pwd) has no .git to clone (only SHIPYARD_FIXTURE_HONESTY copies a tree)"; return 1; }
  [ $# -gt 2 ] || { echo "FAIL: plain_clone needs the fixture's # inputs: globs to check for untracked files"; return 1; }
  # platform: :(glob) makes a pathspec's * stop at / and ** cross it, as shipyard reads an "# inputs:" glob
  _pc_c=$1 _pc_d=$2
  shift 2
  _pc_n=$#
  for _pc_g; do set -- "$@" ":(glob)$_pc_g"; done
  shift "$_pc_n"
  _pc_u="$(git ls-files --others --exclude-standard -- "$@")" \
    || { echo "FAIL: git ls-files could not list the untracked files under the fixture's inputs"; return 1; }
  if [ -n "$_pc_u" ]; then
    echo "FAIL: untracked files under the fixture's inputs, which its key holds and a clone would not; git add or remove them:"
    printf '%s\n' "$_pc_u"
    return 1
  fi
  # platform: --no-hardlinks, since TMPDIR may be on another volume than the checkout, where git's hard links fail
  git clone -q --local --no-hardlinks . "$_pc_c" || return 1
  # platform: a contributor's diff.noprefix, diff.external or color.diff=always would change what git diff prints, so
  #           the prefixes are named and colour is off
  git diff --binary --no-color --no-ext-diff --src-prefix=a/ --dst-prefix=b/ HEAD > "$_pc_d" || return 1
  if [ -s "$_pc_d" ]; then
    (cd "$_pc_c" && git apply "$_pc_d") || { echo "FAIL: the uncommitted changes do not apply to the clone"; return 1; }
  fi
}
