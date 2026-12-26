#!/bin/sh
# platform: host-agnostic
# spec: electron/runtime/node/EHNodeSnapshot.h -- writes BLOB.record, without which no app starts from the snapshot BLOB
#   usage: record-snapshot.sh BLOB RELEASE    RELEASE: "release" in the embedding.json of the node24 that made BLOB
#          Run it on a blob just made, that this node24 has started from, once it is in its final place. The record says
#          that the blob is still what it is now, not that it was ever good. Everyone may read it, whatever the umask.
set -eu
[ $# = 2 ] && [ -s "$1" ] && [ -n "$2" ] || { echo "usage: $0 BLOB RELEASE, where BLOB is not empty" >&2; exit 64; }
case "$2" in *"
"*) echo "$0: a release is one line" >&2; exit 64 ;; esac
new="$1.record.new.$$"
trap 'rm -f "$new"' EXIT
sum="$({ shasum -a 256 2>/dev/null || sha256sum; } < "$1")"
sum="${sum%% *}"
[ "${#sum}" = 64 ] || { echo "$0: no SHA-256 of $1" >&2; exit 1; }
printf 'mavergreen node snapshot 1\nrelease %s\nsize %d\nsha256 %s\n' "$2" "$(wc -c < "$1")" "$sum" > "$new"
chmod 0644 "$new"
mv -f "$new" "$1.record"
