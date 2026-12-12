#!/bin/sh
# platform: macOS-only, on Apple Silicon -- runs x86_64 test programs translated (INGREDIENTS.md, rosetta:build/modern-smoke-dlsym.sh)
#   usage: sh build/modern-smoke-dlsym.sh BUILD_TREE
#          the release's modern-smoke job: tests/dlsym-backfills-test.sh's run half, against BUILD_TREE (the build tree
#          the build job shipped in recaulk-tests, or a local one), under Rosetta; fails by name when Rosetta is missing
# spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md section 2 "Reaching the system's dlsym" -- the only
#       proof that librecaulk-dlsym.a finds the system's dlsym under a modern dyld; the same programs and assertions
#       the 10.9 guest runs, where every case must show the system's answer winning
set -eu
cd "$(dirname "$0")/.."
[ $# -eq 1 ] && [ -d "$1" ] || { echo "usage: sh build/modern-smoke-dlsym.sh BUILD_TREE" >&2; exit 2; }
arch -x86_64 /usr/bin/true 2>/dev/null \
  || { echo "::error::Rosetta is missing: arch -x86_64 cannot run the x86_64 dlsym test programs"; exit 1; }
RECAULK_TEST_PHASE=run RECAULK_BUILD="$1" exec arch -x86_64 /bin/sh tests/dlsym-backfills-test.sh
