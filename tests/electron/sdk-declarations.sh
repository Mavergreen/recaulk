#!/bin/sh
# platform: host-agnostic -- python3, clang22, the 10.9 SDK and the network; the installed headers only where Aqua WebKit is
# spec: electron/tests/sdk/declarations.py -- each of electron/sdk/include's declarations is WebKit's, at the line and
#       commit that electron/sdk/sources.json cites, and together they compile for 10.9
#   usage: sh tests/electron/sdk-declarations.sh
#          WEBKIT_SOURCE, when set, holds WebKit's files at that commit, by their paths, and nothing is fetched
#          AQUA_WEBKIT_HEADERS, when set, is where the installed headers are
set -eu
cd "$(dirname "$0")/../.."
. build/msc.sh
. "$SHIPYARD_SCRIPTS/mavericks_fetch.sh"
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/sdk-declarations.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to read the declarations"; exit 1; }
declarations() { python3 -B electron/tests/sdk/declarations.py "$@"; }

python3 -B -m unittest electron/tests/sdk/test_declarations.py || bad "the checker's own tests fail"

source="${WEBKIT_SOURCE:-}"
if [ -z "$source" ]; then
  source="$D/source"
  declarations headers electron/sdk > "$D/headers"
  while read -r commit header; do
    mkdir -p "$source/$(dirname "$header")"
    url="https://raw.githubusercontent.com/Wowfunhappy/WebKit/$commit/$header"
    shipyard_curl "$url" "$source/$header" || bad "could not fetch $url, so its lines were not checked"
  done < "$D/headers"
fi
declarations check electron/sdk --source "$source" || bad "a declaration is not what WebKit has at its commit"

installed="${AQUA_WEBKIT_HEADERS:-/System/Library/Frameworks/WebKit.framework/Versions/A/Headers}"
if [ -f "$installed/WKWebView.h" ]; then
  declarations check electron/sdk --installed "$installed" || bad "a declaration differs from the one in $installed"
else
  echo "NOTRUN: installed headers: no Aqua WebKit here, $installed has no WKWebView.h"
fi

# spec: electron/sdk/include -- -I, not the -isystem the runtime uses, which would hide a header's own warnings
env="$(sh "$SHIPYARD_SCRIPTS/cc-env.sh" --sh --arch x86_64 components/clang22)"
eval "$env"
compile() {   # compile FILE.m: with every warning an error, and no code made
  # shellcheck disable=SC2086
  "$CC" $CFLAGS -fsyntax-only -fblocks -fno-objc-arc -Wall -Wextra -Werror -I electron/sdk/include "$1"
}
for h in electron/sdk/include/WebKit/*.h; do
  echo "#import <WebKit/${h##*/}>" | tee -a "$D/all.m" > "$D/one.m"
  compile "$D/one.m" || bad "${h##*/} does not compile by itself for 10.9"
done
compile "$D/all.m" || bad "the headers do not compile together for 10.9"
# spec: electron/runtime/host/EHWebKit1Engine.m -- the test host holds both engines, so WebKit1's own header stays reachable
{ echo '#import <WebKit/WebKit.h>'; cat "$D/all.m"; echo 'WebView *view; WKWebView *newView;'; } > "$D/both.m"
compile "$D/both.m" || bad "the headers do not compile beside the 10.9 SDK's WebKit.h"

[ "$fail" = 0 ] && echo 'sdk-declarations OK'
exit "$fail"
