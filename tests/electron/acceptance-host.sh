#!/bin/sh
# platform: host-agnostic -- clang22 builds it for 10.9 on any host. It runs on 10.9 only, and elsewhere this says that it didn't
# spec: electron/tests/loader/acceptance_host.m -- the host with a real receipt, from the app's JavaScript to the line that is
#       written. The cases are in test_acceptance_host.py
#   usage: sh tests/electron/acceptance-host.sh
set -eu
cd "$(dirname "$0")/../.."
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the tests"; exit 1; }
R=electron/runtime
T=electron/tests/loader
X=electron/content/schemas
D="$(mktemp -d "${TMPDIR:-/tmp}/acceptance-host.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM

python3 -B "$T/make-content.py" "$D/content"
python3 -B "$R/content/embed-content.py" "$D/content" "$D/content.c"
python3 -B "$R/content/embed-names.py" "$X/hfs-names.json" "$R/content/nfc-names.json" "$D/names.c"
python3 -B "$R/content/embed-schema.py" "$D/schema.c" "receipt=$X/receipt-schema.json" "requirements=$X/requirements-schema.json" \
  "vocabulary=$X/vocabulary-schema.json" "observation=$X/observation-schema.json"
CL="$(sh build/fetch-clang22.sh)"
. build/msc.sh
SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
set --
# spec: electron/tests/unit/CMakeLists.txt wk_sources -- WKWebView's engine needs electron/sdk, and the engine here is a stand-in
for f in "$R"/host/*.m; do
  case "${f##*/}" in main.m|EHEngineChoice.m|EHWKBridge.m|EHWKEngine.m|EHWKSchemes.m|EHWKStore.m|EHWKView.m) ;; *) set -- "$@" "$f" ;; esac
done
for f in Cocoa WebKit Security IOKit Carbon QuartzCore ApplicationServices CoreServices; do set -- "$@" -framework "$f"; done
"$CL/bin/clang" --no-default-config --target=x86_64-apple-macos10.9 -isysroot "$SDK" -O1 -g -Wall -fblocks \
  "-I$R/content" "-I$R/loader" "-I$R/host" -fuse-ld=lld "--ld-path=$CL/bin/ld64.lld" \
  "$R"/content/*.c "$D/content.c" "$D/names.c" "$D/schema.c" "$R/loader/EHObserve.c" \
  electron/tests/unit/stand_in_engine.m electron/tests/unit/outside.m "$T/acceptance_host.m" "$@" -o "$D/acceptance_host"

if [ "$(uname -s)" != Darwin ] || [ "$(uname -r | cut -d. -f1)" != 13 ]; then
  echo 'acceptance-host: built, but NOTRUN on this host: it runs on 10.9 only'
  exit 0
fi
NODE="$(command -v node)" || { echo "FAIL: no node to run the app with"; exit 1; }
for name in $(env | sed -n 's/^\(EH_[A-Z_]*\)=.*/\1/p'); do unset "$name"; done
NODE="$NODE" PROGRAMS="$D" python3 -B "$T/test_acceptance_host.py"
echo 'acceptance-host OK'
