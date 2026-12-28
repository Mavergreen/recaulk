#!/bin/sh
# platform: host-agnostic
# spec: electron/runtime/host/EHMainProcess.h, EHEngine.h, EHIPCPayload.h -- only the files that implement a seam name
#       what is behind it. Each rule below lists every file that may name its things; any other use in the host fails.
#   usage: sh tests/electron/seams.sh
set -eu
cd "$(dirname "$0")/../.."
H=electron/runtime/host
C=electron/runtime/core
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/seams.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT

# spec: tests/electron/seams.sh -- code FILE: its text without comments. Strings stay: an import, or a class looked up by name, is a
#       use. A name whose argument starts on a later line is joined with it; empty lines after that keep the numbers of the rest.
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
    if (held != "") { out = held " " out; owed++ }
    if (out ~ /(NSSelectorFromString|sel_registerName)[ \t]*[(]?[ \t]*$/) { held = out; next }
    held = ""; print out
    for (; owed > 0; owed--) print ""
  }
  END { if (held != "") print held }' "$1"
}

# spec: electron/runtime/host/WebKitLegacy.h -- it declares every WebKit1 message the engine sends; the first word of each
messages="$(code "$H/WebKitLegacy.h" | sed -n 's/^[-+] *([^:;]*)\([A-Za-z_][A-Za-z_]*\).*/\1/p' | sort -u)"
# spec: electron/runtime/host/EHEngine.h -- those that AppKit, Foundation or an id<EHEngineView> answers too
shared='canGoBack canGoForward copy cut delete download frameView goBack goForward ignore initWithFrame name paste
  preferences reload request response selectAll setValue title use valueForKey'
alternatives() { tr -s ' \n' '||' | sed 's/^|//; s/|$//'; }
shared="$(echo "$shared" | alternatives)"
messages="$(echo "$messages" | grep -vxE "$shared" | alternatives)"

allow=''   # a sed script, for one rule: takes out of a line what its file may name after all
only='*'   # the one file that allow is for, if not all
also=''    # and another
rule() {   # rule WHAT REGEX FILE...: prints each line of code that names WHAT, outside the FILE patterns
  what="$1"; regex="$2"; shift 2
  for f in "$D"/code/*; do
    name="${f##*/}"; allowed=no
    for p in "$@"; do case "$name" in $p) allowed=yes ;; esac; done
    [ "$allowed" = no ] || continue
    case "$name" in $only|$also) script="$allow" ;; *) script= ;; esac
    sed "$script" "$f" | grep -nE "(^|[^A-Za-z0-9_])($regex)" | sed "s|^|$name may not name $what: |" || :
  done
}

scan() {   # scan DIR...: applies every rule to what is in them
  rm -rf "${D:?}/code"
  mkdir "$D/code"
  for f in $(for d in "$@"; do ls "$d"/*.[hm] "$d"/*.mm 2> /dev/null || :; done); do
    [ -f "$f" ] || continue   # there may be no .mm
    code "$f" > "$D/code/${f##*/}" || echo "${f##*/} was not read whole: awk failed, as on a full disk"
  done
  rule 'the fd 3 channel' 'EHChannel' 'EHChannel.*' 'EHChildMainProcess.*'
  # spec: electron/runtime/host/EHMainProcess.h -- the rest of the host knows its main process only as an
  #       id<EHMainProcess>; main.m and the core's entry make it.
  rule 'the child' 'EHChildMainProcess' 'EHChildMainProcess.*' 'main.m' 'EHCore.m'
  # spec: electron/runtime/host/EHTestAcceptor.h -- it lets an app do all; the core has neither of these files
  rule 'what accepts everything' 'EHTestAccept[a-z]*' 'EHTestAcceptor.*' 'main.m'
  # spec: electron/runtime/loader/loader.h launched -- it alone gives the app's state, and writes that the app was launched
  rule "the app's state" 'EHAppStateMake'
  # spec: electron/runtime/loader/loader.h launched -- so what accepts for the app has its state from there, and from nowhere else
  only='EHCore.m'
  allow='s/acceptanceWithState:start->launched(snapshot) start:start//'
  rule 'what accepts by a receipt' 'acceptanceWithState|launched([^A-Za-z0-9_]|$)' 'EHAcceptance.*'
  allow='' only='*'
  rule 'one that accepts' '@interface[^;]*EHAcceptor' 'EHAcceptance.h' 'EHTestAcceptor.h'
  # spec: electron/runtime/host/EHEnvironment.h -- nothing in the host asks the environment, which another app may have set, except
  #       for what a test program delays; and only the test host has switches
  # spec: electron/runtime/host/EHWKBridge.h EHWKSetup -- what a preload gets as process.env is given to it, in a property
  # spec: electron/content/schemas/receipt-schema.json environment -- and the core reads what the receipt has by that name
  only='EHWKBridge.*' also='EHCore.m'
  allow='s/NSDictionary [*]environment;//; s/environment = _environment,//; s/\[_setup environment\]//; s/(start->receipt), "environment")//'
  rule 'the environment' 'getenv|setenv|putenv|environ|_NSGetEnviron|NSProcessInfo[^;]* environment' 'EHEnvironment.*' 'EHWebKit1Engine.m' 'EHChildMainProcess.m'
  allow='' only='*' also=''
  rule 'the switches' 'EHSetSwitches' 'EHEnvironment.*' 'main.m'
  # spec: electron/runtime/host/EHAcceptor.h -- the one place where a window is made, after the acceptance
  rule 'the making of a window' 'EHWindow alloc|createViewWithConfiguration *:' 'EHWindow.m' 'EHWebKit1Engine.m' 'EHWK*' 'EHEngine.h' 'EHApp.m'
  # spec: electron/runtime/host/EHIPCPayload+Wire.h -- EHIPCPayload.m implements the wire form
  rule 'the wire form' 'EHIPCPayload[+]Wire[.]h' 'EHIPCPayload.m' 'EHChildMainProcess.m' 'EHWebKit1*' 'EHWK*'
  # spec: electron/runtime/host/EHEngine.h -- the rest of the host knows its engine only as an id<EHEngine>;
  #       EHEngineChoice.m makes it, and names no more of it than that. main.m has the form of its preloads.
  rule 'the WebKit1 engine' 'EHWebKit1|EHBridge' 'EHWebKit1*' 'EHEngineChoice.m' 'main.m'
  allow='s/EHWebKit1Engine\([^A-Za-z0-9_]\)/\1/g; s/EHWebKit1Preload\(Text\)*\([^A-Za-z0-9_]\)/\2/g'
  rule 'the inside of the engine' 'EHWebKit1|EHBridge' 'EHWebKit1*'
  allow=''
  # spec: electron/runtime/host/WebKitLegacy.h -- a class, protocol, header or module of WebKit's, also in a string
  #       electron/sdk/include/WebKit's headers, all named WK*, are the other engine's. The core says "WebKit" to a person, and
  #       WebContents is Electron's, in an id of inventory.json
  allow='s/<WebKit\/WK[A-Za-z]*[.]h>//; s/"WebKit", reasonOf//; s/@"api:WebContents#[A-Za-z]*"//'
  rule 'WebKit1' 'Web[A-Z]' 'WebKitLegacy.h' 'EHWebKit1*' 'EHWebKitVersion.*'
  allow=''
  # spec: electron/runtime/host/EHWKEngine.h on electron-s2-wk -- for the engine's own tests: with it a view needs no accepted preferences
  rule 'a run without a receipt' '[A-Za-z]*unsWithoutReceipt' 'EHWKEngine.*'
  # spec: electron/runtime/host/EHWKImports.h -- a header imported before it makes its classes and constants strong imports
  rule 'a WebKit header' 'WebKit/WK' 'EHWKImports.h'
  # spec: electron/runtime/host/EHEngine.h -- the same for the other engine, whose maker chooses it by looking WKWebView up
  rule 'WKWebView' 'WK[A-Z]' 'EHWK*' 'EHEngineChoice.m'
  rule 'the WKWebView engine' 'EHWK' 'EHWK*' 'EHEngineChoice.m'
  # spec: electron/runtime/host/WebKitLegacy.h -- a message to an object of any type, or its name in a string.
  #       This finds a shared one only where it is sent straight to a page's view. It can't see one sent to that view by way of a variable, a
  #       name put together at run time, or a message that WebKitLegacy.h lacks; the compiler warns of the last, if nothing
  #       else declares it.
  rule 'a WebKit1 message' "($messages)([^A-Za-z0-9_]|\$)|(view\]|([A-Za-z0-9_]*[.])+view)[ ).]*($shared)([^A-Za-z0-9_]|\$)" \
    'WebKitLegacy.h' 'EHWebKit1*' 'EHProtocol.m' 'EHWK*'   # WKWebView has many of the same names
  # spec: electron/runtime/host/EHEngine.h -- the rest of the host knows a download only as an
  #       id<EHEngineDownload>, and schemes, cookies, credentials and the cache only by a data store.
  rule 'a WebKit1 download' 'NSURLDownload' 'EHWebKit1Download.*'
  # spec: electron/runtime/host/EHWebKit1View.m EHLoadNumber -- it marks its own requests, which uses no handler
  allow='s/\[NSURLProtocol setProperty:\(.*\) forKey:EHLoadNumber /\1/; s/\[NSURLProtocol propertyForKey:EHLoadNumber //'
  only='EHWebKit1View.m'
  rule 'the scheme handler' 'EHProtocol|NSURLProtocol' 'EHProtocol.*' 'EHWebKit1DataStore.m' 'EHWebKit1Engine.m'
  allow='' only='*'
  # spec: SPI.md "In the core" -- drydock-objc can't read what these do, and refuses all of a core that has one; WebKit1's
  #       files never go into the core
  rule 'what drydock-objc refuses' "NSSelectorFromString *[(] *([^@ ]|@[^\"])|sel_registerName *[(] *[^\" ]|objc_allocateClassPair|class_addProtocol|class_addIvar|class_replaceMethod|method_setImplementation|method_exchangeImplementations|method_getImplementation" 'EHWebKit1*'
  # spec: electron/runtime/host/EHWKStore.m -- its own store's cookies are NSHTTPCookies; the shared storage stays shut to it
  allow='s/NSHTTPCookieSecure//g; s/NSHTTPCookie\([^SMA]\)/\1/g'
  only='EHWKStore.m'
  rule 'the session' 'NSHTTPCookie|NSURLCredentialStorage|NSURLCache([^A-Za-z0-9_]|$)' 'EHWebKit1DataStore.m'
  allow='' only='*'
}

found="$(scan "$H" "$C")"
[ -z "$found" ] || bad "$found"

# spec: tests/electron/seams.sh scan -- each rule sees a planted use, and none sees a comment
mkdir "$D/host"
planted() {   # planted FILE WHAT TEXT: TEXT, added to FILE (or alone in it, if the host has none), is found as WHAT
  for d in "$H" "$C"; do [ ! -f "$d/$1" ] || cp "$d/$1" "$D/host/$1"; done
  printf '%s\n' "$3" >> "$D/host/$1"
  scan "$D/host" | grep -qF "$1 may not name $2" || bad "a use planted in $1 is not found: $3"
  rm "$D/host/$1"
}
planted EHCore.m 'a run without a receipt' '[engine setRunsWithoutReceipt:YES];'
planted EHEngineChoice.m 'a run without a receipt' 'engine.runsWithoutReceipt = YES;'
planted main.m 'the fd 3 channel' 'static EHChannel *planted;'
planted EHWindow.m 'the fd 3 channel' '/* a comment */ @class EHChannel;'
planted Planted.mm 'the fd 3 channel' '@class EHChannel;'
planted EHApp.m 'the child' '#import "EHChildMainProcess.h"'
planted EHApp.m 'what accepts everything' '#import "EHTestAcceptor.h"'
planted EHApp.m 'what accepts everything' '_acceptor = [NSClassFromString(@"EHTestAcceptor") new];'
planted EHAcceptance.m "the app's state" 'EHAppState *state = EHAppStateMake(content, receipt);'
planted EHCore.m "the app's state" 'EHAppState *state = EHAppStateMake(content, start->receipt);'
planted EHCore.m 'what accepts by a receipt' '[app setAcceptor:[EHAcceptance acceptanceWithState:state start:start]];'
planted EHCore.m 'what accepts by a receipt' 'EHStart mine = *start; mine.launched = made;'
planted EHApp.m 'what accepts by a receipt' '_acceptor = [NSClassFromString(@"EHAcceptance") acceptanceWithState:NULL start:NULL];'
planted EHCore.m 'one that accepts' '@interface Mine : NSObject <EHAcceptor>'
planted EHCore.m 'what accepts everything' '#import "EHTestAcceptor.h"'
planted EHCore.m 'the environment' 'const char *url = getenv("RECAULK_ENGINE");'
planted EHCore.m 'the switches' 'EHSetSwitches(EHTakeEnvironment());'
planted EHCore.m 'the WebKit1 engine' '#import "EHWebKit1Engine.h"'
planted EHCore.m 'WebKit1' 'static WebView *planted;'
planted EHCore.m 'the WKWebView engine' '#import "EHWKEngine.h"'
planted EHWindow.m 'the environment' 'const char *url = getenv("EH_START_URL");'
planted main.m 'the environment' 'setenv("EH_DEFAULT_UA", "x", 1);'
planted EHApp.m 'the environment' 'id e = [[NSProcessInfo processInfo] environment];'
planted EHWKBridge.m 'the environment' 'id e = [[NSProcessInfo processInfo] environment];'
planted EHWKBridge.m 'the environment' 'const char *url = getenv("EH_START_URL");'
planted EHApp.m 'the switches' 'EHSetSwitches(nil);'
planted main.m 'the making of a window' '[[EHWindow alloc] init];'
planted EHApp.m 'the wire form' '#import "EHIPCPayload+Wire.h"'
planted EHWindow.m 'the wire form' '#import "EHIPCPayload+Wire.h"'
planted EHWindow.m 'the WebKit1 engine' '#import "EHWebKit1View.h"'
planted EHWindow.h 'the WebKit1 engine' '@class EHBridge;'
planted main.m 'WebKit1' '#import "WebKitLegacy.h"'
planted main.m 'WebKit1' '#import <WebKit/WebKit.h>'
planted main.m 'WebKit1' 'static NSString *const url = @"http://x"; static WebView *planted;'
planted EHWKImports.h 'WebKit1' '#import <WebKit/WebView.h>'
planted EHWKImports.h 'WebKit1' '#import <WebKit/WKWebView.h> static WebView *planted;'
planted EHWKPlanted.m 'a WebKit header' '#import <WebKit/WKWebView.h>'
planted main.m 'a WebKit header' '#import<WebKit/WKWebView.h>'
planted EHProtocol.h 'WebKit1' '@class WebFrame;'
planted EHApp.m 'WKWebView' 'static WKWebView *planted;'
planted EHWebKit1View.m 'WKWebView' 'Class c = NSClassFromString(@"WKWebView");'
planted EHWindow.h 'WKWebView' '@protocol Planted <WKUIDelegate>'
planted EHApp.m 'the WKWebView engine' '#import "EHWKEngine.h"'
planted EHWindow.m 'the WKWebView engine' '@class EHWKView;'
planted main.m 'the WKWebView engine' 'id e = [NSClassFromString(@"EHWKEngine") engineForTests];'
planted EHWKPlanted.m 'the WebKit1 engine' '#import "EHWebKit1View.h"'
planted EHApp.m 'WebKit1' 'static WebView *planted;'
planted EHWindow.h 'WebKit1' '#import "WebKitLegacy.h"'
planted EHApp.h 'a WebKit1 download' '@interface Planted : NSObject <NSURLDownloadDelegate>'
planted EHWebKit1DataStore.m 'a WebKit1 download' 'static NSURLDownload *planted;'
planted EHApp.m 'the scheme handler' '#import "EHProtocol.h"'
planted EHApp.m 'the session' '[NSHTTPCookieStorage sharedHTTPCookieStorage];'
planted EHWKStore.m 'the session' '[NSHTTPCookieStorage sharedHTTPCookieStorage];'
planted EHWKView.m 'the session' 'static NSHTTPCookie *planted;'
planted EHApp.m 'the WebKit1 engine' '_engine = [EHWebKit1Engine engine];'
planted main.m 'the inside of the engine' '#import "EHWebKit1View.h"'
planted EHEngineChoice.m 'the inside of the engine' 'id e = [EHWebKit1Engine engine]; [[EHWebKit1View alloc] init];'
planted EHWindow.m 'WebKit1' 'Class c = NSClassFromString(@"WebInspector");'
planted EHWindow.m 'WebKit1' '- (void)planted:(id<WebPolicyDecisionListener>)listener;'
planted EHApp.m 'WebKit1' '@import WebKit;'
planted EHApp.m 'the session' '[[NSURLCache sharedURLCache] removeAllCachedResponses];'
planted EHApp.m 'the scheme handler' '[NSURLProtocol registerClass:[NSObject class]];'
planted EHWebKit1View.m 'the scheme handler' '[NSURLProtocol registerClass:[NSObject class]];'
planted EHWebKit1View.m 'the scheme handler' '[NSURLProtocol setProperty:@YES forKey:@"EHProtocolHandled" inRequest:request];'
planted EHWindow.m 'the scheme handler' '[NSURLProtocol setProperty:@1 forKey:EHLoadNumber inRequest:request];'
planted EHApp.m 'the scheme handler' '[NSURLProtocol propertyForKey:EHLoadNumber inRequest:request];'
for use in 'item.action = NSSelectorFromString(name);' 'SEL s = NSSelectorFromString([@"x" stringByAppendingString:name]);' \
    'SEL s = NSSelectorFromString(@(name));' 'SEL s = sel_registerName(name);' 'Class c = objc_allocateClassPair(base, name, 0);' \
    'class_addProtocol(c, p);' 'class_addIvar(c, "x", 8, 3, "@");' 'class_replaceMethod(c, s, imp, "v@:");' \
    'method_setImplementation(m, imp);' 'method_exchangeImplementations(a, b);' 'IMP i = method_getImplementation(m);'; do
  planted EHWindow.m 'what drydock-objc refuses' "$use"
done
planted EHWindow.m 'what drydock-objc refuses' 'SEL s = NSSelectorFromString(
    name);'
planted EHWindow.m 'what drydock-objc refuses' 'SEL s = sel_registerName   // a comment

  (name);'
planted EHApp.m 'a WebKit1 message' 'id v = [page view]; [v stringByEvaluatingJavaScriptFromString:@"1"];'
planted EHWindow.m 'a WebKit1 message' '[[(id)[_page view] mainFrame] stopLoading];'
planted EHWindow.m 'a WebKit1 message' 'SEL s = NSSelectorFromString(@"setCustomUserAgent:");'
planted EHApp.m 'a WebKit1 message' '[(id)[page view] goBack];'
planted EHApp.m 'a WebKit1 message' '[page.view goBack];'
planted EHWindow.m 'a WebKit1 message' '[[self page].view reload];'
planted EHWindow.m 'a WebKit1 message' 'BOOL can = ((id)_page.view).canGoBack;'
cp "$H/main.m" "$D/host/main.m"
scan "$D/host" > "$D/before"
printf '%s\n' '// EHChannel, a WebView' '/* EHIPCPayload+Wire.h' '   WebFrame, a WKWebView, an EHWKView */' >> "$D/host/main.m"
printf '%s\n' 'SEL s = NSSelectorFromString(@"x:"); SEL t = sel_registerName("y:");' >> "$D/host/main.m"
printf '%s\n' 'SEL u = NSSelectorFromString(' '  @"z:");' >> "$D/host/main.m"
scan "$D/host" | cmp -s "$D/before" - || bad "a comment or a selector spelled out counts as a use"

[ "$fail" = 0 ] && echo "seams OK"
exit $fail
