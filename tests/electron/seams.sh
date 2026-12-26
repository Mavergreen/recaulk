#!/bin/sh
# platform: host-agnostic
# spec: electron/runtime/host/EHMainProcess.h, EHEngine.h, EHIPCPayload.h, electron/runtime/node/EHNodeHost.h -- only
#       the files that implement a seam name what is behind it. Each rule below lists every file that may name its things;
#       any other use in the native runtime (host/, node/, loader/) fails.
#   usage: sh tests/electron/seams.sh
set -eu
cd "$(dirname "$0")/../.."
R=electron/runtime
DIRS="host node loader"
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
  for f in "$dir"/*.[hmc] "$dir"/*.mm "$dir"/*.cc; do
    [ -f "$f" ] || continue   # a kind of file may be absent
    name="${f##*/}"; allowed=no
    for p in "$@"; do case "$name" in $p) allowed=yes ;; esac; done
    [ "$allowed" = no ] || continue
    code "$f" | grep -nE "(^|[^A-Za-z0-9_])($regex)" | sed "s|^|$name may not name $what: |" || :
  done
}

scan_dir() {
  rule "$1" 'the fd 3 channel' 'EHChannel' 'EHChannel.*' 'EHChildMainProcess.*'
  # The rest of the host knows its main process only as an id<EHMainProcess>; main.m makes it.
  rule "$1" 'the child' 'EHChildMainProcess' 'EHChildMainProcess.*' 'main.m'
  # EHIPCPayload.m implements the wire form.
  rule "$1" 'the wire form' 'EHIPCPayload[+]Wire[.]h' 'EHIPCPayload.m' 'EHChildMainProcess.m' 'EHWebKit1*'
  # The rest of the host knows its engine only as an id<EHEngine>; EHApp.m makes it.
  rule "$1" 'the WebKit1 engine' 'EHWebKit1|EHBridge' 'EHWebKit1*' 'EHApp.m'
  # Until Task 8 moves the engine out of them, EHApp.m and EHWindow.* name WebKit1 too.
  rule "$1" 'WebKit1' \
    'WebView|WebFrame|WebScriptObject|WebPreferences|WebDataSource|WebBackForwardList|WebHistoryItem|WebKitLegacy[.]h|WebKit/' \
    'WebKitLegacy.h' 'EHWebKit1*' 'EHProtocol.m' 'EHWebKitVersion.m' 'EHApp.m' 'EHWindow.*'
  # spec: electron/runtime/node/EHNodeHost.h -- the rest of the runtime knows Node only through EHNodeHost.h and recaulk_run_as_node.
  rule "$1" 'Node' '(node(_[a-z_]+)?|js_native_api(_types)?|uv|v8(-[a-z-]+)?|(uv|cppgc|libplatform)/[a-z-]+)[.]h[">]' \
    'EHNodeHost.cc' 'runasnode.cc'
}
scan() { for dir_name in $DIRS; do scan_dir "$1/$dir_name"; done; }   # scan RUNTIME

found="$(scan "$R")"
[ -z "$found" ] || bad "$found"

# spec: tests/electron/seams.sh -- each rule sees a planted use, and none sees a comment. The rules read one file at a
#       time, so a planted use is scanned alone.
planted_in() {   # planted_in DIR FILE WHAT TEXT: TEXT, added to DIR/FILE (or alone in it, if there is none), is found as WHAT
  mkdir "$D/$1"
  [ ! -f "$R/$1/$2" ] || cp "$R/$1/$2" "$D/$1/$2"
  printf '%s\n' "$4" >> "$D/$1/$2"
  scan "$D" | grep -qF "$2 may not name $3" || bad "a use planted in $1/$2 is not found: $4"
  rm -r "${D:?}/$1"
}
planted() { planted_in host "$@"; }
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
planted Planted.c 'the fd 3 channel' 'extern void *EHChannel;'
planted Planted.cc 'Node' '#include "node.h"'
planted main.m 'Node' '#import <uv.h>'
planted_in node EHNodeFilter.c 'Node' '#include "uv.h"'
planted_in node Planted.cc 'Node' '#include <v8-isolate.h>'
planted_in node Planted.h 'Node' '#include "../../include/node/node_api.h"'
planted_in node Planted.mm 'WebKit1' '#import <WebKit/WebKit.h>'
planted_in loader Planted.c 'Node' '#include "node.h"'
mkdir "$D/host" "$D/node"
printf '%s\n' '#include "node.h"' '#include "uv.h"' | tee "$D/node/EHNodeHost.cc" > "$D/node/runasnode.cc"
printf '%s\n' '// EHChannel, a WebView, #include "node.h"' '/* EHIPCPayload+Wire.h' '   WebFrame */' '@class WKWebView;' \
  '#include "EHNode.h"' > "$D/host/main.m"
wrong="$(scan "$D")"
[ -z "$wrong" ] || bad "a comment, WKWebView or an allowed include counts as a use: $wrong"

[ "$fail" = 0 ] && echo "seams OK"
exit $fail
