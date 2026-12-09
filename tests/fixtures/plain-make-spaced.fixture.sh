#!/bin/sh
# platform: macOS-only -- Darwin 13, the system clang
#   usage: sh tests/fixtures/plain-make-spaced.fixture.sh SRC OUT -- run from SRC by shipyard's fixture_path
#          plain-make-spaced (through tests/helpers/plain-make.sh's plain_make_fixture); "OUT/plain build/re caulk" is
#          a plain clone of SRC after /usr/bin/make with no variables, its out/ and obj/ make's defaults, for
#          tests/plain-build.sh and tests/plain-build-parity.sh to read. Beside it: OUT/make.log, make's output;
#          OUT/tmpdir-listing.txt, what make left in the empty TMPDIR it was given; and OUT/outside-writes.txt, every
#          path make left outside the clone (that TMPDIR, the empty HOME it was given, the clone's parent and OUT).
#          They are recorded, not judged: the tests judge them. Exits 77 off Darwin 13 or with no /usr/bin/clang.
# inputs: src/** build/** sdk-metadata/** vendor/** components/** INGREDIENTS.md Makefile tests/helpers/**
# spec: build/build-tree.sh header -- the plain build needs no shipyard, so none is keyed; what it compiles with is
#       10.9's command-line tools, which plain_make_fixture keys through SHIPYARD_KEY_TOOLS, and the host, which
#       input_key always keys. Of those tools only xcrun's clang and /usr/include/stdio.h are keyed by content; ld,
#       libtool, ar, nm, nmedit and lipo are covered by the CLTools_Executables package receipt's version alone
set -eu
[ "$(uname -s)" = Darwin ] && [ "$(uname -r | cut -d. -f1)" = 13 ] || exit 77
[ -x /usr/bin/clang ] && /usr/bin/clang --version > /dev/null 2>&1 || exit 77
src="$(cd "$1" && pwd)"
out="$(cd "$2" && pwd)"
t="$(mktemp -d "${TMPDIR:-/tmp}/plain-make.XXXXXX")"
trap 'rm -rf "${t:?}"' EXIT
mkdir "$t/home"
# platform: two spaces in the clone's path, as tests/plain-build.sh had in its own: 10.9's nm heads each archive
#           member's symbols with the archive's path, and two spaces are enough for that head to pass for a symbol line
D="$out/plain build"
C="$D/re caulk"
mkdir "$D" "$D/tmp" "$D/home"
# spec: build/fixture-exec.sh header -- a fixture is published under the key of its inputs, so neither the clone nor
#       make sees a caller variable: git gets an empty HOME and GIT_CONFIG_NOSYSTEM (no contributor's or system
#       config changes what it checks out), the system's PATH after a directory holding the caller's git alone, and
#       SHIPYARD_FIXTURE_HONESTY, the one variable plain_clone reads; make gets the system's PATH alone with its own
#       empty TMPDIR and HOME
# platform: the caller's git, not 10.9's /usr/bin/git (1.9), which cannot read a linked worktree's .git file; what a
#           clone holds is the commit and the diff, whichever git writes it
# platform: a checkout on a shared volume may be another uid's, which git 2.35.2 and later refuse as "dubious
#           ownership" unless safe.directory allows it, so that HOME's one setting allows this clone's source
printf '[safe]\n\tdirectory = *\n' > "$t/home/.gitconfig"
# spec: tests/helpers/plain-clone.sh -- plain_clone refuses an untracked file under the globs this fixture is keyed on,
#       so it gets them from this script's own "# inputs:" header lines, unexpanded
inputs="$(awk '!/^#/ { exit } sub(/^# inputs: /, "")' "$0")"
[ -n "$inputs" ] || { echo "no # inputs: line in $0"; exit 1; }
set -f
# shellcheck disable=SC2086 # the globs are words, and set -f keeps them from expanding
set -- $inputs
set +f
mkdir "$t/bin"
g="$(command -v git 2> /dev/null)" || g=/usr/bin/git
ln -s "$g" "$t/bin/git"
(cd "$src" && env -i PATH="$t/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$t/home" GIT_CONFIG_NOSYSTEM=1 \
  ${SHIPYARD_FIXTURE_HONESTY+"SHIPYARD_FIXTURE_HONESTY=$SHIPYARD_FIXTURE_HONESTY"} \
  sh -c '. tests/helpers/plain-clone.sh && plain_clone "$@"' sh "$C" "$out/uncommitted.diff" "$@") \
  || { echo "plain_clone failed into $C"; exit 1; }
# spec: build/build-tree.sh header -- nothing but the system's tools: the environment is emptied, PATH is the
#       system's alone, and TMPDIR is an empty directory checked afterwards
(cd "$C" && env -i HOME="$D/home" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$D/tmp/" /usr/bin/make) \
  > "$out/make.log" 2>&1 || { tail -30 "$out/make.log"; echo "make failed in $C"; exit 1; }
# spec: build/build-tree.sh header -- make writes nothing outside the clone: everything under OUT but the clone and
#       what this script made is listed, so an empty list is that fact
# platform: awk, not grep -vx with several -e, which 10.9's grep 2.5.1 applies to the first pattern alone
(cd "$out" && find . -path './plain build/re caulk' -prune -o -print) | LC_ALL=C sort \
  | awk '$0 != "." && $0 != "./make.log" && $0 != "./uncommitted.diff" && $0 != "./plain build" \
    && $0 != "./plain build/tmp" && $0 != "./plain build/home"' > "$t/outside"
mv "$t/outside" "$out/outside-writes.txt"
(cd "$D/tmp" && ls -A) > "$out/tmpdir-listing.txt"
