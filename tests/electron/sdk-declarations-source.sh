#!/bin/sh
# platform: host-agnostic -- python3, git and the network
# spec: electron/tests/sdk/declarations.py -- each of electron/sdk/include's declarations is WebKit's, at the line and
#       commit that electron/sdk/sources.json cites, and that commit is the release's. release.yml runs this on each run
#       that does not publish: WebKit's host being down must not stop a release, which ships none of it
#   usage: sh tests/electron/sdk-declarations-source.sh
set -eu
cd "$(dirname "$0")/../.."
. build/msc.sh
. "$SHIPYARD_SCRIPTS/mavericks_fetch.sh"
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/sdk-declarations-source.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to read the declarations"; exit 1; }
declarations() { python3 -B electron/tests/sdk/declarations.py "$@"; }

version="$(sed -n 's/^VERSION=//p' electron/sdk/webkit-source)"
commit="$(sed -n 's/^COMMIT=//p' electron/sdk/webkit-source)"
# platform: an annotated tag is listed twice, and the line with ^{} has its commit
git ls-remote https://github.com/Wowfunhappy/WebKit "refs/tags/$version" "refs/tags/$version^{}" > "$D/tag" \
  || bad "could not read WebKit's tags"
[ "$(tail -n 1 "$D/tag" | cut -f 1)" = "$commit" ] || bad "WebKit's tag $version is not $commit: $(cat "$D/tag")"

declarations headers electron/sdk > "$D/headers"
while read -r sha commit path; do
  url="https://raw.githubusercontent.com/Wowfunhappy/WebKit/$commit/$path"
  shipyard_fetch_verified "$url" "$sha" "$D/source/$(dirname "$path")" "$(basename "$path")" 2>"$D/err" \
    || { cat "$D/err" >&2; bad "could not fetch and verify $url"; }
done < "$D/headers"
declarations check electron/sdk --pin components/aquawebkit/version --source "$D/source" \
  || bad "a declaration is not what WebKit has at its commit"

[ "$fail" = 0 ] && echo 'sdk-declarations-source OK'
exit "$fail"
