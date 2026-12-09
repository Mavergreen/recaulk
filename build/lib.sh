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

# spec: tests/release-build-seed.sh "override-never-seeds" -- recaulk_build_overrides prints every caller environment
#       variable that changes what build-lib.sh builds away from the pins: the release-build fixture is the pinned
#       build, so build-lib.sh never seeds while one is set, and recaulk_fixture_env and the fixture clear them all.
#       SDK, CL, NM, NMEDIT, LIPO, OTOOL, STRINGS: recaulk_tools and build-lib.sh take the caller's.
#       MAVERICKS_SDK_URL, MAVERICKS_SDK_SHA256, MAVERICKS_SDK_SETTINGS_JSON: shipyard's fetch_sdk.sh replaces the
#       pinned SDK, or the directory it hands back. MAVERICKS_OBJC_CLANG_PREFIX: build/build-objc.sh's receipt clang.
#       MAVERGREEN_DRYDOCK_PREFIX: shipyard's fetch_drydock.sh hands back that prefix unchecked. CLANG22_HOST,
#       CCTOOLS_HOST, MAVERGREEN_DRYDOCK_HOST: another host's build of the pinned release.
#       Left out, as they change no byte built: MAVERGREEN_RELEASES, the *_CACHE variables and the fetch retry and
#       lock settings, which move where the same checksum-verified pinned release comes from or how long a fetch
#       waits; CLANG22_INSTALLED and MAVERGREEN_DRYDOCK_INSTALLED, a prefix used only at the pinned version;
#       MAVERICKS_ROOT, RECAULK_BUILD, MAVERICKS_BUILD_ROOT and TMPDIR, which say where, not what; CC, CXX, AR,
#       SDKROOT, MAKEFLAGS, CPATH and RECAULK_RENAME_MAPS, MP_ARCH, MP_ARCHIVE, RECAULK_TREE_BUILD, which
#       recaulk_tools or build/build-tree.sh set or clear themselves; HOST_CC, RECAULK_VERSION and the DRYDOCK_*
#       of build/fetch-drydock.sh, read only by scripts build-lib.sh does not run.
recaulk_build_overrides() {
  echo SDK CL NM NMEDIT LIPO OTOOL STRINGS MAVERICKS_SDK_URL MAVERICKS_SDK_SHA256 MAVERICKS_SDK_SETTINGS_JSON \
    MAVERICKS_OBJC_CLANG_PREFIX MAVERGREEN_DRYDOCK_PREFIX CLANG22_HOST CCTOOLS_HOST MAVERGREEN_DRYDOCK_HOST
}

# spec: tests/release-build-seed.sh "key-covers-shipyard-calls" -- recaulk_shipyard_key_files prints, relative to
#       SHIPYARD_SCRIPTS, every shipyard file the build reaches: those build/ and the Makefile name, and those they
#       name in turn (sibling scripts, pins, and the ../components pin directories objc-source-inventory.sh reads
#       the receipt clang and Drydock from). The fixture key covers each, so a shipyard release that changes one
#       rekeys it, and one that changes none does not. recaulk_shipyard_unkeyed prints those the key leaves out:
#       lib/input-key.sh, which the key already covers as its helper, and run-repo-tests.sh, which build/test.sh
#       runs the suite with, not the build.
recaulk_shipyard_key_files() {
  echo fetch_sdk.sh sdk-pins.sh mavericks_fetch.sh lib.sh lib/vercmp.sh lib/host-arch.sh lib/requires.sh \
    fetch_clang22.sh fetch_product_pkg.sh fetch_product_tar.sh product-tar.py product-name.sh pkg_read.sh \
    install-products.sh render-manifest.sh registry-lookup.sh fetch_stevedore.sh fetch-release-pkg.sh stevedore.pin \
    objc-source-inventory.sh fetch_drydock.sh ../components/drydock ../components/objc-receipt-clang \
    fetch_pinned_source.sh clone_pinned.sh source-date-epoch.sh
}
recaulk_shipyard_unkeyed() {
  echo lib/input-key.sh run-repo-tests.sh
}

# spec: tests/release-build-seed.sh "same-key-two-callers" -- recaulk_fixture_env: run before every fixture_path or
#       fixture_lookup, in the same subshell, as "$(recaulk_fixture_env && fixture_path NAME)": a subshell, because it
#       changes the directory and unsets variables its caller may still need. It leaves that
#       subshell where every caller computes one fixture's one key: at the checkout's root (input_key reads the
#       globs from the working directory, and build-lib.sh may be started anywhere); keying every
#       shipyard file the build reaches (recaulk_shipyard_key_files) through SHIPYARD_KEY_TOOLS; with
#       INPUT_KEY_LIB naming the library; and with no CC, CXX, AR, LD or SDKROOT from the caller, and none of
#       recaulk_build_overrides: recaulk_tools sets some for a test but not before build-lib.sh's lookup, and a
#       fixture's build fetches its own pinned tools and SDK, which build/** and those pin files key. Returns 1
#       when the shipyard in use has no lib/input-key.sh.
recaulk_fixture_env() {
  _rfe_lib="${INPUT_KEY_LIB:-$SHIPYARD_SCRIPTS/lib/input-key.sh}"
  [ -r "$_rfe_lib" ] || return 1
  INPUT_KEY_LIB="$_rfe_lib"
  SHIPYARD_KEY_TOOLS=
  for _rfe_f in $(recaulk_shipyard_key_files); do SHIPYARD_KEY_TOOLS="$SHIPYARD_KEY_TOOLS $SHIPYARD_SCRIPTS/$_rfe_f"; done
  export INPUT_KEY_LIB SHIPYARD_KEY_TOOLS
  unset CC CXX AR LD SDKROOT $(recaulk_build_overrides)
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
