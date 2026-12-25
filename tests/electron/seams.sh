#!/bin/sh
# platform: host-agnostic
# spec: electron/runtime/host/EHMainProcess.h, EHEngine.h, EHIPCPayload.h -- only the files that implement a seam name
#       what is behind it. Each rule below lists every file that may name its things; any other use in the host fails.
#   usage: sh tests/electron/seams.sh
set -eu
cd "$(dirname "$0")/../.."
H=electron/runtime/host
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/seams.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT

# code FILE: its text without comments. Strings stay: an import, or a class looked up by name, is a use.
code() {
  awk '{
    line = $0; out = ""; n = length(line); quote = ""
    for (i = 1; i <= n; i++) {
      c = substr(line, i, 1); two = substr(line, i, 2)
      if (comment) { if (two == "*/") { comment = 0; i++; out = out " " } }
      else if (quote != "") { out = out c; if (c == "\\") { i++; out = out substr(line, i, 1) } else if (c == quote) quote = "" }
      else if (two == "//") break
      else if (two == "/*") { comment = 1; i++ }
      else { out = out c; if (c == "\"" || c == "\047") quote = c }
    }
    print out
  }' "$1"
}

# rule DIR WHAT REGEX FILE...: prints each line of DIR that names WHAT, outside the FILE patterns
rule() {
  dir="$1"; what="$2"; regex="$3"; shift 3
  for f in "$dir"/*.[hm] "$dir"/*.mm; do
    [ -f "$f" ] || continue   # there may be no .mm
    name="${f##*/}"; allowed=no
    for p in "$@"; do case "$name" in $p) allowed=yes ;; esac; done
    [ "$allowed" = no ] || continue
    code "$f" | grep -nE "(^|[^A-Za-z0-9_])($regex)" | sed "s|^|$name may not name $what: |" || :
  done
}

scan() {
  rule "$1" 'the fd 3 channel' 'EHChannel' 'EHChannel.*' 'EHChildMainProcess.*'
  # The rest of the host knows its main process only as an id<EHMainProcess>; main.m makes it.
  rule "$1" 'the child' 'EHChildMainProcess' 'EHChildMainProcess.*' 'main.m'
  # EHIPCPayload.m implements the wire form.
  rule "$1" 'the wire form' 'EHIPCPayload[+]Wire[.]h' 'EHIPCPayload.m' 'EHChildMainProcess.m' 'EHWebKit1*'
  # The rest of the host knows its engine only as an id<EHEngine>; EHApp.m makes it.
  rule "$1" 'the WebKit1 engine' 'EHWebKit1|EHBridge' 'EHWebKit1*' 'EHApp.m'
  rule "$1" 'WebKit1' \
    'WebView|WebFrame|WebScriptObject|WebPreferences|WebDataSource|WebBackForwardList|WebHistoryItem|WebKitLegacy[.]h|WebKit/' \
    'WebKitLegacy.h' 'EHWebKit1*' 'EHProtocol.m' 'EHWebKitVersion.m'
  # The rest of the host knows a download only as an id<EHEngineDownload>, and schemes, cookies and credentials only by a
  # data store.
  rule "$1" 'a WebKit1 download' 'NSURLDownload' 'EHWebKit1Download.*'
  rule "$1" 'the scheme handler' 'EHProtocol' 'EHProtocol.*' 'EHWebKit1*'
  rule "$1" 'the session' 'NSHTTPCookie|NSURLCredentialStorage' 'EHWebKit1DataStore.m'
}

found="$(scan "$H")"
[ -z "$found" ] || bad "$found"

# spec: the rules above -- each sees a planted use, and none sees a comment
mkdir "$D/host"
planted() {   # planted FILE WHAT TEXT: TEXT, added to FILE (or alone in it, if the host has none), is found as WHAT
  [ ! -f "$H/$1" ] || cp "$H/$1" "$D/host/$1"
  printf '%s\n' "$3" >> "$D/host/$1"
  scan "$D/host" | grep -qF "$1 may not name $2" || bad "a use planted in $1 is not found: $3"
  rm "$D/host/$1"
}
planted main.m 'the fd 3 channel' 'static EHChannel *planted;'
planted EHWindow.m 'the fd 3 channel' '/* a comment */ @class EHChannel;'
planted Planted.mm 'the fd 3 channel' '@class EHChannel;'
planted EHApp.m 'the child' '#import "EHChildMainProcess.h"'
planted EHApp.m 'the wire form' '#import "EHIPCPayload+Wire.h"'
planted EHWindow.m 'the wire form' '#import "EHIPCPayload+Wire.h"'
planted EHWindow.m 'the WebKit1 engine' '#import "EHWebKit1View.h"'
planted EHWindow.h 'the WebKit1 engine' '@class EHBridge;'
planted main.m 'WebKit1' '#import "WebKitLegacy.h"'
planted main.m 'WebKit1' '#import <WebKit/WebKit.h>'
planted main.m 'WebKit1' 'static NSString *const url = @"http://x"; static WebView *planted;'
planted EHProtocol.h 'WebKit1' '@class WebFrame;'
planted EHApp.m 'WebKit1' 'static WebView *planted;'
planted EHWindow.h 'WebKit1' '#import "WebKitLegacy.h"'
planted EHApp.h 'a WebKit1 download' '@interface Planted : NSObject <NSURLDownloadDelegate>'
planted EHWebKit1DataStore.m 'a WebKit1 download' 'static NSURLDownload *planted;'
planted EHApp.m 'the scheme handler' '#import "EHProtocol.h"'
planted EHApp.m 'the session' '[NSHTTPCookieStorage sharedHTTPCookieStorage];'
cp "$H/main.m" "$D/host/main.m"
scan "$D/host" > "$D/before"
printf '%s\n' '// EHChannel, a WebView' '/* EHIPCPayload+Wire.h' '   WebFrame */' '@class WKWebView;' >> "$D/host/main.m"
scan "$D/host" | cmp -s "$D/before" - || bad "a comment, or WKWebView, counts as a use"

[ "$fail" = 0 ] && echo "seams OK"
exit $fail
