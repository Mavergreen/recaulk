#!/bin/sh
# platform: host-agnostic -- git; plain_make_fixture is macOS-only (xcrun)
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

# spec: tests/fixtures/plain-make-spaced.fixture.sh header -- plain_make_fixture: print the plain-make-spaced
#       fixture's directory, building it if no entry has this key, or return 1. Every caller gets the same key: it is
#       recaulk_fixture_env's (build/lib.sh, which the caller has sourced), plus 10.9's command-line tools, which the
#       plain build compiles with, keyed by content and package receipt through SHIPYARD_KEY_TOOLS: the clang make's
#       clang runs (xcrun's choice in the fixture's empty environment) and a header of the SDK in /usr/include
plain_make_fixture() {
  _pmf_cc="$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/xcrun -f clang)" \
    || { echo "plain_make_fixture: xcrun -f clang failed" >&2; return 1; }
  (recaulk_fixture_env && SHIPYARD_KEY_TOOLS="$_pmf_cc /usr/include/stdio.h" && export SHIPYARD_KEY_TOOLS \
    && fixture_path plain-make-spaced)
}
