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

# spec: tests/release-build-seed.sh "same-key-two-callers" -- recaulk_fixture_env: run before every fixture_path or
#       fixture_lookup, in the same subshell, as "$(recaulk_fixture_env && fixture_path NAME)": a subshell, because it
#       changes the directory and unsets variables its caller may still need. It leaves that
#       subshell where every caller computes one fixture's one key: at the checkout's root (input_key reads the
#       globs from the working directory, and build-lib.sh may be started anywhere); keying shipyard's
#       fetch_sdk.sh and the pin files it sources (sdk-pins.sh, mavericks_fetch.sh) through SHIPYARD_KEY_TOOLS; with
#       INPUT_KEY_LIB naming the library; and with no CC, CXX, AR, NM, LIPO, LD, OTOOL, SDKROOT, SDK, CL or NMEDIT
#       from the caller, since recaulk_tools sets them for a test but not before build-lib.sh's lookup, and a
#       fixture's build fetches its own pinned tools and SDK, which build/** and those pin files key. Returns 1
#       when the shipyard in use has no lib/input-key.sh.
recaulk_fixture_env() {
  _rfe_lib="${INPUT_KEY_LIB:-$SHIPYARD_SCRIPTS/lib/input-key.sh}"
  [ -r "$_rfe_lib" ] || return 1
  INPUT_KEY_LIB="$_rfe_lib"
  SHIPYARD_KEY_TOOLS="$SHIPYARD_SCRIPTS/fetch_sdk.sh $SHIPYARD_SCRIPTS/sdk-pins.sh $SHIPYARD_SCRIPTS/mavericks_fetch.sh"
  export INPUT_KEY_LIB SHIPYARD_KEY_TOOLS
  unset CC CXX AR NM LIPO LD OTOOL SDKROOT SDK CL NMEDIT
  cd "$MAVERICKS_ROOT" || return 1
  . "$INPUT_KEY_LIB"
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
