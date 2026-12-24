#!/bin/sh
# platform: host-agnostic -- clang22 and the pinned 10.9 SDK on any host
# spec: electron/tests/probes/run-probes.sh -- the Electron runtime's stage-0 probes, which nothing ships
#   usage: sh build/build-electron-probes.sh OUTDIR
#          OUTDIR/wkprobe          the probe binary, x86_64 for 10.9
#          OUTDIR/probes/          the driver, the server, its pages and the verifier
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -eq 1 ] || { echo "usage: sh build/build-electron-probes.sh OUTDIR" >&2; exit 2; }
. "$ROOT/build/msc.sh"
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
# spec: tests/electron/probes-build.sh -- clang22's default config stays, so wkprobe links Recaulk as any
#       family binary does
env="$(sh "$SHIPYARD_SCRIPTS/cc-env.sh" --sh --arch x86_64 "$ROOT/components/clang22")"
eval "$env"
S="$ROOT/electron/tests/probes"
rm -rf "$OUT/probes"
mkdir -p "$OUT/probes"
"$CC" $CFLAGS -fblocks -fno-objc-arc -O1 -Wall -Wextra -Werror -Wno-unused-parameter \
  "$S/probe.m" "$S/report.m" -framework Cocoa -framework WebKit -o "$OUT/wkprobe"
cp "$S/server.py" "$S/run-probes.sh" "$S/verify.py" "$S/guest-run.sh" "$S/guest.pf" "$OUT/probes/"
cp -R "$S/pages" "$OUT/probes/pages"
