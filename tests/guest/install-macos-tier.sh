#!/bin/sh
# platform: macOS-only -- runs in the 10.9 guest (release.yml's on-mavericks-macos-tier): installer, PlistBuddy, 10.9's bsdtar
#   usage: RECAULK_BUILD=DIR sh tests/guest/install-macos-tier.sh TOOLCHAIN
#          Installs TOOLCHAIN/plan (build/guest-toolchain.sh --fetch) in its order, each pkg with installer and the
#          sdk10-9 tree with tar, timing each, and checks each product's mavergreen.plist names the version the plan
#          does. Then unpacks TOOLCHAIN/sdk-cache.tgz where shipyard's fetch_sdk.sh looks, and TOOLCHAIN/cctools where
#          build/lib.sh recaulk_tools looks (RECAULK_BUILD/tools). Writes the seconds it took to
#          TOOLCHAIN/install-seconds.
#          RECAULK_BUILD=DIR sh tests/guest/install-macos-tier.sh --time-rule TOOLCHAIN
#          Prints the toolchain's time (FETCH_SECONDS, the runner's fetch, plus install-seconds) against the job's
#          (now less JOB_START), and a ::warning:: when it is more than 15 minutes or more than a quarter of the job.
# spec: release.yml on-mavericks-macos-tier -- the toolchain's time is the runner's fetch plus these installs; the transfer
#       of the workspace into the guest (mavericks-vm's rsync, about 1.1 GB of it the toolchain) is not counted, and
#       --time-rule runs after the tier's tests, so it reports only on a run whose tests passed
# spec: .superpowers/specs/2026-12-08-suite-speed-design.md "Where the release run is" -- the guest installs its
#       toolchain every run, which proves the packages install on 10.9; a cached toolchain layer comes only if that
#       takes more than 15 min or 25% of the job, which the warning names
set -eu
die() { echo "install-macos-tier: $*" >&2; exit 1; }
mode=install
if [ "${1:-}" = --time-rule ]; then mode=time; shift; fi
[ $# -eq 1 ] && [ -d "$1" ] || { echo "usage: sh tests/guest/install-macos-tier.sh [--time-rule] TOOLCHAIN" >&2; exit 2; }
D="$(cd "$1" && pwd)"

if [ "$mode" = time ]; then
  : "${JOB_START:?the job's start, in seconds since the epoch}" "${FETCH_SECONDS:?the runner's fetch, in seconds}"
  inst="$(cat "$D/install-seconds")"
  tool=$((FETCH_SECONDS + inst))
  job=$(( $(date +%s) - JOB_START ))
  [ "$job" -gt 0 ] || die "the job started at $JOB_START, after now: is the guest's clock the runner's?"
  echo "::notice title=macOS tier toolchain::${tool}s of a ${job}s job: ${FETCH_SECONDS}s fetching on the runner, ${inst}s installing in the guest"
  if [ "$tool" -gt 900 ] || [ $((tool * 4)) -gt "$job" ]; then
    echo "::warning title=macOS tier toolchain::the toolchain took ${tool}s of a ${job}s job, more than 15 min or 25%: revisit a cached toolchain layer (suite-speed design)"
  fi
  exit 0
fi

: "${RECAULK_BUILD:?the build tree the tests read}"
[ -f "$D/plan" ] || die "$D has no plan; build/guest-toolchain.sh --fetch writes it"
sudo -n true || die "the guest's user cannot sudo without a password, and installer needs root"
start=$(date +%s)
pv() { /usr/libexec/PlistBuddy -c 'Print :version' "$1" 2>/dev/null || :; }
# platform: every command in the loop reads /dev/null, never the plan the loop reads
while read -r kind short ver file; do
  P="/usr/local/mavergreen/$short"
  # spec: release.yml on-mavericks -- a Recaulk the image carried goes first, so the tests read this run's
  if [ "$short" = recaulk ]; then
    if [ -x /usr/local/bin/mavergreen ] && [ -f "$P/mavergreen.plist" ]; then sudo /usr/local/bin/mavergreen uninstall recaulk < /dev/null; fi
    if pkgutil --pkg-info dev.mavergreen.recaulk >/dev/null 2>&1; then sudo pkgutil --forget dev.mavergreen.recaulk < /dev/null >/dev/null; fi
  fi
  # platform: a product the image already carried would answer for the one in the plan, which then proved nothing
  [ ! -e "$P" ] || die "the guest image already has $P ($(pv "$P/mavergreen.plist")), so the tier could not prove $short $ver installs"
  t0=$(date +%s)
  case "$kind" in
    pkg) sudo installer -pkg "$D/$file" -target / < /dev/null > "$D/$short.install.log" 2>&1 \
           || { cat "$D/$short.install.log"; die "installer failed on $file"; } ;;
    tree) sudo mkdir -p /usr/local/mavergreen && sudo tar -xzpf "$D/$file" -C /usr/local/mavergreen < /dev/null ;;
    *) die "the plan's line '$kind $short $ver $file' is neither a pkg nor a tree" ;;
  esac
  got="$(pv "$P/mavergreen.plist")"
  [ "$got" = "$ver" ] || die "$file installed $short '$got', not the plan's $ver"
  echo "installed $short $ver in $(( $(date +%s) - t0 ))s"
done < "$D/plan"
t0=$(date +%s)
# spec: shipyard scripts/fetch_sdk.sh -- its cache, unless MAVERICKS_SDK_CACHE moves it
c="${MAVERICKS_SDK_CACHE:-$HOME/Library/Caches/mavericks-sdk}"
mkdir -p "$c" && tar -xzf "$D/sdk-cache.tgz" -C "$c"
# spec: shipyard scripts/fetch_cctools.sh -- a finished extraction of the pinned version, which it reuses
mkdir -p "$RECAULK_BUILD/tools" && cp -Rp "$D/cctools" "$RECAULK_BUILD/tools/"
echo "unpacked the SDK cache and cctools in $(( $(date +%s) - t0 ))s"
total=$(( $(date +%s) - start ))
printf '%s\n' "$total" > "$D/install-seconds"
echo "install-macos-tier: installed the toolchain in ${total}s"
