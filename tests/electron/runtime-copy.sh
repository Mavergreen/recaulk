#!/bin/sh
# platform: host-agnostic
# spec: electron/runtime/PROVENANCE.md -- electron/runtime/host and js began as byte copies of the vendored tree's, and
#       the record of that agrees with the vendored tree, its pin, and (where history is at hand) the copy's commit
set -eu
cd "$(dirname "$0")/../.."
P=electron/runtime/PROVENANCE.md
fail=0
bad() { echo "FAIL: $*"; fail=1; }
[ -f "$P" ] || { echo "FAIL: $P does not exist"; exit 1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/runtime-copy.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT

val() { sed -n "s/^$1=//p" "$P"; }
hash() { sh build/vendored-tree-hash.sh "$1"; }
upstream="$(val UPSTREAM_COMMIT)"
copy="$(val COPY_COMMIT)"
host_want="$(val HOST_SHA256)"
js_want="$(val JS_SHA256)"

pin="$(sed -n 's/^DIGEST=//p' components/electron-converter/version)"
[ -n "$pin" ] || bad "components/electron-converter/version has no DIGEST"
[ "$upstream" = "$pin" ] || bad "UPSTREAM_COMMIT is '$upstream', components/electron-converter/version pins '$pin'"
got="$(hash electron/upstream/runtime/host)"
[ "$got" = "$host_want" ] || bad "electron/upstream/runtime/host hashes to $got, HOST_SHA256 is '$host_want'"
got="$(hash electron/upstream/runtime/js)"
[ "$got" = "$js_want" ] || bad "electron/upstream/runtime/js hashes to $got, JS_SHA256 is '$js_want'"

# spec: electron/runtime/PROVENANCE.md "COPY_COMMIT" -- the copy cannot name its own commit, so the line may be absent
#       only while the working copy is still the copy
if [ -z "$copy" ]; then
  for t in host js; do
    want="$host_want"; [ "$t" = host ] || want="$js_want"
    got="$(hash "electron/runtime/$t")"
    [ "$got" = "$want" ] || bad "no COPY_COMMIT, and electron/runtime/$t hashes to $got, not the copy's '$want'"
  done
# platform: .git is absent from a source archive, and native 10.9 has no git
elif [ ! -e .git ] || ! git rev-parse --git-dir > /dev/null 2>&1; then
  echo "runtime-copy: history not checked (no git or shallow clone)"
elif git cat-file -e "$copy^{commit}" 2> /dev/null; then
  if git archive "$copy" electron/runtime/host electron/runtime/js > "$D/copy.tar"; then
    tar -xf "$D/copy.tar" -C "$D"
    got="$(hash "$D/electron/runtime/host")"
    [ "$got" = "$host_want" ] || bad "electron/runtime/host at $copy hashes to $got, HOST_SHA256 is '$host_want'"
    got="$(hash "$D/electron/runtime/js")"
    [ "$got" = "$js_want" ] || bad "electron/runtime/js at $copy hashes to $got, JS_SHA256 is '$js_want'"
  else
    bad "COPY_COMMIT $copy has no electron/runtime/host and js"
  fi
elif [ "$(git rev-parse --is-shallow-repository)" = true ]; then
  echo "runtime-copy: history not checked (no git or shallow clone)"
else
  bad "COPY_COMMIT $copy is not a commit in this clone; after a rebase, name the rebased copy"
fi

[ "$fail" = 0 ] && echo "runtime-copy OK"
exit $fail
