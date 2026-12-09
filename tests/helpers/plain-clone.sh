#!/bin/sh
# platform: host-agnostic -- git
# spec: build/build-tree.sh header -- plain_clone CLONE DIFF: clones this checkout into CLONE as a commit would hold
#       it: the checkout's uncommitted changes to tracked files go with it (written to DIFF on the way); an untracked
#       new file does not, so it is tested only once it is added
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
  # platform: --no-hardlinks, since TMPDIR may be on another volume than the checkout, where git's hard links fail
  git clone -q --local --no-hardlinks . "$1" || return 1
  # platform: a contributor's diff.noprefix, diff.external or color.diff=always would change what git diff prints, so
  #           the prefixes are named and colour is off
  git diff --binary --no-color --no-ext-diff --src-prefix=a/ --dst-prefix=b/ HEAD > "$2" || return 1
  if [ -s "$2" ]; then
    (cd "$1" && git apply "$2") || { echo "FAIL: the uncommitted changes do not apply to the clone"; return 1; }
  fi
}
