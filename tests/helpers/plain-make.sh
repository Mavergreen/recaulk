#!/bin/sh
# platform: macOS-only -- xcrun and 10.9's command-line tools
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
