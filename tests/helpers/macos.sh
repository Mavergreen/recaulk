#!/bin/sh
# platform: macOS-only -- sw_vers reports the running macOS
macos_version() {
  sw_vers -productVersion
}

version_below() {
  _vb_a="${1%%.*}"
  _vb_b="$(printf '%s\n' "$1" | sed -n 's/^[0-9]*\.\([0-9]*\).*$/\1/p')"
  _vb_x="${2%%.*}"
  _vb_y="$(printf '%s\n' "$2" | sed -n 's/^[0-9]*\.\([0-9]*\).*$/\1/p')"
  [ "$_vb_a" -lt "$_vb_x" ] || { [ "$_vb_a" = "$_vb_x" ] && [ "${_vb_b:-0}" -lt "${_vb_y:-0}" ]; }
}

plist_buddy() { /usr/libexec/PlistBuddy "$@"; }
plist_util() { /usr/bin/plutil "$@"; }
# spec: tests/objc-workspace-backfill.sh -- plist_string KEYPATH PLIST prints a string value whole
# platform: 10.9's PlistBuddy prints a string longer than 4096 bytes as empty with Print, but whole with -x, as a
#           plist of that one string: the envelope's 3 lines and </plist> are dropped, then the tags and entities
plist_string() {
  /usr/libexec/PlistBuddy -x -c "Print $1" "$2" | sed -e '1,3d' -e '$d' -e 's|^<string>||' -e 's|</string>$||' \
    -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&quot;/"/g' -e "s/&apos;/'/g" -e 's/&amp;/\&/g'
}
# platform: 10.9 launches an unsigned app, and its codesign needs the Command Line Tools' codesign_allocate,
#           which stock 10.9 lacks, so a fixture's ad-hoc signature is made only on 10.10 and later
code_sign() {
  if version_below "$(macos_version)" 10.10; then return 0; fi
  /usr/bin/codesign "$@"
}
