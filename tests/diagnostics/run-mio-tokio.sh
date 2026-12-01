#!/bin/sh
# platform: macOS-only -- optional downstream probes; never loads a kext or changes the host
# usage: RUSTC=/path/to/rustc LINKER=/path/to/clang++ sh tests/diagnostics/run-mio-tokio.sh DEPS OUT
#        sh tests/diagnostics/run-mio-tokio.sh --run-only OUT (transferred binaries; no Rust in guest)
# spec: docs/EVFILT_USER.md -- DEPS must contain the exact Mio 1.2.4 and Tokio 1.52.3 rlibs produced by the held Codex sandbox build.
# platform: explicit rlib paths avoid selecting a different build by a wildcard. There is no Cargo resolution here.
set -eu
[ "$#" = 2 ] || { echo "usage: run-mio-tokio.sh DEPS OUT" >&2; exit 2; }
case "$2" in /*) out=$2 ;; *) out="$PWD/$2" ;; esac
mkdir -p "$out"
here="$(cd "$(dirname "$0")" && pwd)"
if [ "$1" != --run-only ]; then
  : "${RUSTC:?set the Rust compiler used to build the rlibs}" "${LINKER:?set its target linker}"
  "$RUSTC" --edition=2024 "$here/mio-wake-probe.rs" --extern "mio=$1/libmio-0cceb3b9e5abc6d7.rlib" \
    -L "dependency=$1" -C "linker=$LINKER" -o "$out/mio-wake-probe"
  "$RUSTC" --edition=2024 "$here/tokio-wait-probe.rs" --extern "tokio=$1/libtokio-934b5acf1d273eae.rlib" \
    -L "dependency=$1" -C "linker=$LINKER" -o "$out/tokio-wait-probe"
fi
for probe in mio-wake-probe tokio-wait-probe; do
  [ -x "$out/$probe" ] || { echo "missing executable $out/$probe" >&2; exit 1; }
done
bounded() {
  perl -e '
    my $pid = fork; die "fork: $!" unless defined $pid;
    if (!$pid) { setpgrp(0, 0); exec @ARGV or exit 127 }
    $SIG{ALRM} = sub { kill "KILL", -$pid; waitpid($pid, 0); print STDERR "probe outlived 10 seconds\n"; exit 124 };
    alarm 10; waitpid($pid, 0); exit($? & 127 ? 128 + ($? & 127) : $? >> 8);
  ' "$@"
}
failed=0
bounded "$out/mio-wake-probe" || failed=1
for mode in read timer read-timer; do bounded "$out/tokio-wait-probe" "$mode" || failed=1; done
exit "$failed"
