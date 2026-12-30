#!/bin/sh
# platform: macOS-only -- a disposable 10.9.5 guest, which the job that runs this restarts between stages
#   usage: RECAULK_KEXT_LOAD=1 RECAULK_BUILD=DIR sh tests/guest/kpatch-boot.sh STAGE
#   Stages, in order; "=>" is a restart by the caller:
#     arm => boot, newer, cpus1-arm => cpus1, missing-arm => missing
#   It loads kexts, lists the probes in the guest's /System kext exception list, sets its boot arguments and installs a
#   LaunchDaemon, so it never runs on a Mac anybody uses.
# spec: docs/kernel-patch-library.md -- what only a restarted 10.9 can answer, before anything patches a kernel: a
#       LaunchDaemon's load of a kext pulls the unsigned library in at boot; every CPU is in a rendezvous by then; the
#       running kernel's header holds slid addresses; a kext loads against the older loaded library while a newer one is
#       on disk; and without the library the kext stays out and the Mac comes up. cpus1 only measures.
set -eu
cd "$(dirname "$0")/../.."
[ "${RECAULK_KEXT_LOAD:-}" = 1 ] || { echo "FAIL: loads kexts, so runs only where RECAULK_KEXT_LOAD=1 (a disposable guest)"; exit 1; }
: "${RECAULK_BUILD:?the build tree the build phase made}"
[ "$(sysctl -n kern.osversion)" = 13F1911 ] || { echo "FAIL: this is $(sysctl -n kern.osversion), and the addresses here are 13F1911's"; exit 1; }
sudo -n true || { echo "FAIL: loading kexts needs root, and sudo asks for a password"; exit 1; }
B="$RECAULK_BUILD/test-bin/kpatch-build-test"
E=/Library/Extensions
EXCEPTIONS=/System/Library/Extensions/AppleKextExcludeList.kext/Contents/Info.plist
LIB=dev.mavergreen.recaulk.patch
PROBE=dev.mavergreen.recaulk.test.kpatch-probe
D=/Library/LaunchDaemons/$PROBE.plist
LOG=/var/log/recaulk-kpatch-probe.log
BP=/Library/Preferences/SystemConfiguration/com.apple.Boot.plist
OLDBP=/var/root/kpatch-boot.Boot.plist
fail=0
bad() { echo "FAIL: $*"; fail=1; }
# spec: docs/kernel-patch-library.md "Tests" -- put DIR NAME: installs that build's kext as kextd demands, root:wheel
put() {
  sudo -n rm -rf "${E:?}/${2:?}.kext"
  sudo -n cp -R "$B/$1/$2.kext" "$E/"
  sudo -n chown -R root:wheel "$E/$2.kext"
  sudo -n chmod -R go-w "$E/$2.kext"
}
version_of() { kextstat -l | awk -v id="$1" '$6 == id { gsub(/[()]/, "", $7); print $7 }'; }
# spec: docs/kernel-patch-library.md "Tests" -- the probe's answers, once the LaunchDaemon has loaded it; and one answer by name
answers() {
  _i=0
  until sysctl -n debug.recaulk_kpatch_probe 2>/dev/null; do
    _i=$((_i + 1)); [ "$_i" -lt 24 ] || return 1
    sleep 5
  done
}
get() { printf '%s\n' "$A" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
# spec: docs/kernel-patch-library.md "Tests" -- refused_for_library TEXT: a refusal over the library or its version, not (say) the kext's own signature. kextload's
#       words for it are not known for certain, so the whole evidence is printed for a person to read, whatever this says
refused_for_library() { printf '%s\n' "$1" | grep -qiE 'dependenc|version|compatible'; }
finish() { [ "$fail" = 0 ] || exit 1; echo "kpatch-boot $1 OK"; exit 0; }

case "${1:-}" in
arm)
  # platform: 10.9 loads an unsigned kext from /Library/Extensions only when its id is listed. The library is left out:
  #           whether it loads unlisted, as another kext's dependency, is one of the questions
  [ -f "$RECAULK_BUILD/kext_sig_exception.sh" ] || { echo "FAIL: no $RECAULK_BUILD/kext_sig_exception.sh (shipyard's)"; exit 1; }
  for id in "$PROBE" "${PROBE}2" "${PROBE}3"; do
    sudo -n sh "$RECAULK_BUILD/kext_sig_exception.sh" add "$EXCEPTIONS" "$id" 9912.31.1 || bad "could not list $id"
  done
  ! grep -q "<key>$LIB</key>" "$EXCEPTIONS" || bad "the library is listed, so its loading would answer nothing"
  sudo -n launchctl stop com.apple.kextd || bad "could not restart kextd, which holds the old list"
  put n RecaulkPatch
  put probe RecaulkPatchProbe
  { echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    echo "<plist version=\"1.0\"><dict><key>Label</key><string>$PROBE</string>"
    echo "<key>ProgramArguments</key><array><string>/sbin/kextload</string><string>$E/RecaulkPatchProbe.kext</string></array>"
    echo "<key>RunAtLoad</key><true/><key>StandardOutPath</key><string>$LOG</string><key>StandardErrorPath</key><string>$LOG</string>"
    echo '</dict></plist>'; } | sudo -n tee "$D" > /dev/null
  sudo -n chown root:wheel "$D"; sudo -n chmod 644 "$D"
  plutil -lint "$D" > /dev/null || bad "the LaunchDaemon's plist is malformed"
  sudo -n kextcache -system-caches || bad "kextcache -system-caches failed"
  finish arm ;;
boot)
  A="$(answers)" || { echo "FAIL: the probe is not loaded after a restart; kextload said: $(sudo -n cat "$LOG" 2>&1)"; exit 1; }
  echo "the probe: $A"
  [ "$(version_of $LIB)" = 9912.31.1 ] || bad "the library loaded is '$(version_of $LIB)', not 9912.31.1"
  [ "$(get err)" = 0 ] && [ "$(get found)" = 3 ] || bad "the library did not resolve all three names"
  n="$(sysctl -n hw.ncpu)"
  [ "$n" -gt 1 ] || bad "this guest has one CPU, so it says nothing about the others arriving"
  [ "$(get arrived)" = "$n" ] || bad "$(get arrived) CPUs arrived in the rendezvous, of $n"
  [ "$(get real_ncpus)" = "$n" ] || bad "real_ncpus is $(get real_ncpus); hw.ncpu is $n"
  # platform: 13F1911's /mach_kernel has __DATA,__data at 0xffffff8000801000, size 0x59fe1, and _execsw at
  #           0xffffff8000848bf0 (otool -l, nm). perl does the 64-bit sums, which 10.9's sh does signed
  perl -e 'no warnings "portable"; my ($sl, $d, $z, $x) = map { hex } @ARGV;
    $sl != 0 or print "FAIL: the slide is 0, so this cannot tell slid addresses from unslid ones\n" and exit 1;
    $d - $sl == 0xffffff8000801000 && $z == 0x59fe1 or print "FAIL: the live header gives __DATA,__data another place\n" and exit 1;
    $x - $sl == 0xffffff8000848bf0 && $x >= $d && $x < $d + $z or print "FAIL: execsw is not where the file has it, inside __data\n" and exit 1;
    ' "$(get slide)" "$(get data)" "$(get data_size)" "$(get execsw)" || fail=1
  grep -i 'invalid signature' /var/log/system.log | grep -i kpatch-probe || :
  grep -i 'invalid signature' /var/log/system.log | grep -e "$LIB" -e RecaulkPatch.kext || echo "no signature complaint about the library"
  finish boot ;;
newer)
  [ "$(version_of $LIB)" = 9912.31.1 ] || { echo "FAIL: this stage needs 9912.31.1 loaded first"; exit 1; }
  put n1 RecaulkPatch
  put probe2 RecaulkPatchProbe2
  put probe3 RecaulkPatchProbe3
  sudo -n kextcache -system-caches || bad "kextcache -system-caches failed"
  if out="$(sudo -n kextload "$E/RecaulkPatchProbe2.kext" 2>&1)"; then
    A="$(sysctl -n debug.recaulk_kpatch_probe2)" || bad "the second probe loaded without its sysctl"
    echo "the second probe: ${A:-}"
    [ "$(get found)" = 3 ] || bad "the second probe could not use the loaded library"
  else
    bad "a kext that needs any version did not load while a newer library was on disk: $out"
  fi
  mark="$(sudo -n awk 'END { print NR }' /var/log/system.log)"
  if out="$(sudo -n kextload "$E/RecaulkPatchProbe3.kext" 2>&1)"; then
    bad "a kext that needs 9912.31.2 loaded against 9912.31.1"
  else
    echo "the third probe, which needs the newer library, was refused: $out"
    sleep 5	# syslogd writes behind the kernel
    logged="$(sudo -n awk -v m="$mark" 'NR > m' /var/log/system.log | grep -i -e kpatch-probe3 -e RecaulkPatchProbe3 || :)"
    echo "the log said: $logged"
    echo "kextutil says: $(sudo -n kextutil -n -t "$E/RecaulkPatchProbe3.kext" 2>&1 || :)"
    refused_for_library "$out
$logged" || bad "nothing says the third probe was refused for the library's version"
  fi
  [ "$(version_of $LIB)" = 9912.31.1 ] || bad "the loaded library changed to '$(version_of $LIB)'"
  finish newer ;;
cpus1-arm)
  flags="$(defaults read "${BP%.plist}" 'Kernel Flags' 2>/dev/null || :)"
  sudo -n cp -p "$BP" "$OLDBP"
  sudo -n defaults write "${BP%.plist}" 'Kernel Flags' "${flags:+$flags }cpus=1"
  sudo -n plutil -convert xml1 "$BP"; sudo -n chown root:wheel "$BP"; sudo -n chmod 644 "$BP"
  echo "kernel flags: $(defaults read "${BP%.plist}" 'Kernel Flags')"
  finish cpus1-arm ;;
cpus1)
  # spec: docs/kernel-patch-library.md "Tests" -- put back first, so that a failure here does not leave the later stages on one CPU
  sudo -n cp -p "$OLDBP" "$BP"
  case " $(sysctl -n kern.bootargs) " in *' cpus=1 '*) ;; *) bad "the kernel did not get cpus=1: '$(sysctl -n kern.bootargs)'" ;; esac
  A="$(answers)" || { echo "FAIL: the probe is not loaded with cpus=1: $(sudo -n cat "$LOG" 2>&1)"; exit 1; }
  echo "MEASURED with cpus=1: hw.ncpu=$(sysctl -n hw.ncpu); the probe: $A"
  finish cpus1 ;;
missing-arm)
  sudo -n rm -rf "$E/RecaulkPatch.kext" "$E/RecaulkPatchProbe2.kext" "$E/RecaulkPatchProbe3.kext"
  sudo -n rm -f "$LOG"
  sudo -n kextcache -system-caches || bad "kextcache -system-caches failed"
  finish missing-arm ;;
missing)
  i=0; while [ ! -s "$LOG" ] && [ "$i" -lt 24 ]; do i=$((i + 1)); sleep 5; done
  [ -s "$LOG" ] || bad "the LaunchDaemon's kextload said nothing in two minutes"
  echo "without the library, kextload said: $(sudo -n cat "$LOG" 2>&1)"
  echo "kextutil says: $(sudo -n kextutil -n -t "$E/RecaulkPatchProbe.kext" 2>&1 || :)"
  refused_for_library "$(sudo -n cat "$LOG" 2>&1)" || bad "nothing says the probe was refused for want of its library"
  [ -z "$(version_of $PROBE)" ] || bad "the probe loaded without its library"
  [ -z "$(version_of $LIB)" ] || bad "the library is loaded, though it was removed"
  finish missing ;;
*) echo "usage: kpatch-boot.sh arm|boot|newer|cpus1-arm|cpus1|missing-arm|missing"; exit 2 ;;
esac
