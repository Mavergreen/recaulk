#!/bin/sh
# platform: host-agnostic
: "${MAVERICKS_ROOT:=$(cd "$(dirname "${BASH_SOURCE:-$0}")/.." 2>/dev/null && pwd || pwd)}"
export MAVERICKS_ROOT
. "$MAVERICKS_ROOT/build/msc.sh"
. "$SHIPYARD/lib.sh"
. "$MAVERICKS_ROOT/build/tree-lib.sh"

recaulk_build_dir() {
  printf '%s\n' "${RECAULK_BUILD:-${MAVERICKS_BUILD_ROOT:-${TMPDIR:-/tmp}/mm-build}/$(basename "$MAVERICKS_ROOT")}"
}

recaulk_tools() {
  CL="${CL:-$(sh "$MAVERICKS_ROOT/build/fetch-clang22.sh")}" || return 1
  CC="$CL/bin/clang"; CXX="$CL/bin/clang++"; AR="$CL/bin/llvm-ar"
  NM="${NM:-$CL/bin/llvm-nm}"; OTOOL="${OTOOL:-$CL/bin/llvm-otool}"
  LIPO="${LIPO:-$CL/bin/llvm-lipo}"; STRINGS="${STRINGS:-$CL/bin/llvm-strings}"
  # spec: build/tree-lib.sh recaulk_hide_internal -- llvm has no nmedit, so the pinned cctools gives it on every host
  if [ -z "${NMEDIT:-}" ]; then
    _rt_cct="$(sh "$MAVERICKS_ROOT/build/fetch-cctools.sh" "$(recaulk_build_dir)/tools")" || return 1
    NMEDIT="$_rt_cct/bin/nmedit"
  fi
  TARGET_FLAGS="--no-default-config --target=x86_64-apple-macos10.9 -mmacosx-version-min=10.9"
  ARFLAGS="--format=darwin rcs"
  export CL NM NMEDIT OTOOL LIPO STRINGS
}

# spec: tests/objc-archive-reproducible.sh -- recaulk_repro_flags WORKDIR... prints, as sh words, the prefix maps that
#       make librecaulk-objc.a the same bytes from any checkout and work directory and name each source by the
#       relative label the source receipt records (the checkout, each WORKDIR, then SDK)
recaulk_repro_flags() {
  printf '%s' "-ffile-prefix-map=$(recaulk_shq "$MAVERICKS_ROOT/")="
  for _rf_d in "$@"; do printf ' %s' "-ffile-prefix-map=$(recaulk_shq "$_rf_d/")="; done
  printf ' %s\n' "-ffile-prefix-map=$(recaulk_shq "$SDK")=$(recaulk_shq "$(basename "$SDK")") -fdebug-compilation-dir=."
}
