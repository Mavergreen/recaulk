#!/bin/sh
# platform: host-agnostic -- python3, clang22 and the 10.9 SDK; the installed headers, and a run of the program that links
#           WebKit weakly, only where Aqua WebKit is
# spec: electron/tests/sdk/declarations.py -- each of electron/sdk/include's declarations is the one recorded in
#       electron/sdk, for the release that components/aquawebkit/version pins, and together they compile for 10.9. A
#       publishing run runs this, so it reads nothing of WebKit's from the network: sdk-declarations-source.sh does
#   usage: sh tests/electron/sdk-declarations.sh
#          AQUA_WEBKIT_HEADERS, when set, is where the installed headers are
set -eu
cd "$(dirname "$0")/../.."
. build/msc.sh
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/sdk-declarations.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to read the declarations"; exit 1; }
declarations() { python3 -B electron/tests/sdk/declarations.py "$@"; }

python3 -B -m unittest electron/tests/sdk/test_declarations.py || bad "the checker's own tests fail"

declarations check electron/sdk --pin components/aquawebkit/version || bad "a declaration is not the recorded one"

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

# spec: electron/runtime/host/EHWKImports.h -- every class and constant it declares is a weak import, and so a program
#       starts where WebKit has not got one, and finds nil or NULL there
weak=electron/runtime/host/EHWKImports.h
for h in electron/sdk/include/WebKit/*.h; do
  grep -qxF "#import <WebKit/${h##*/}>" "$weak" || bad "$weak does not import ${h##*/}"
done
object() {   # object HEADER_DIR OUT.o [FLAG...]
  headers="$1"; out="$2"; shift 2
  # shellcheck disable=SC2086
  "$CC" $CFLAGS -c -fblocks -fno-objc-arc -Wall -Wextra "$@" -I "$headers" -isystem electron/sdk/include \
    electron/tests/sdk/weak_import.m -o "$out"
}
strong() {   # strong FILE.o: its undefined WebKit symbols that are not weak imports
  "$NM" -m "$1" | grep -E ' (_OBJC_(META)?CLASS_\$_WK|_WK)' | grep '(undefined)' | grep -v ' weak external ' || true
}
NM="$(dirname "$CC")/llvm-nm"
if object electron/runtime/host "$D/weak.o" -Werror; then
  [ "$("$NM" -m "$D/weak.o" | grep -cE 'weak external (_OBJC_CLASS_\$_WKWebView|_OBJC_METACLASS_\$_WKWebView|_WKWebsiteDataTypeCookies)$')" = 3 ] \
    || bad "the class, its metaclass and the constant are not all weak imports"
  [ -z "$(strong "$D/weak.o")" ] || bad "not weak imports: $(strong "$D/weak.o")"
  # spec: electron/sdk/WebKit.tbd -- the program's WKInvented is a class no WebKit has; only this copy of the stub names it
  sed 's/^      \[ WKBackForwardList,/      [ WKInvented, WKBackForwardList,/' electron/sdk/WebKit.tbd > "$D/WebKit.tbd"
  # shellcheck disable=SC2086
  if "$CC" $CFLAGS $LDFLAGS "$D/weak.o" -framework AppKit -weak_library "$D/WebKit.tbd" -o "$D/weak"; then
    "${OTOOL:-$(dirname "$CC")/llvm-otool}" -l "$D/weak" | grep -A2 'cmd LC_LOAD_WEAK_DYLIB' | grep -q ' /System/Library/Frameworks/WebKit.framework/' \
      || bad "the program does not load WebKit weakly"
    if [ -f "$installed/WKWebView.h" ]; then
      got="$("$D/weak")" || bad "the weakly linked program failed"
      [ "$got" = 'WKWebView found, WKInvented nil, WKWebsiteDataTypeCookies found' ] || bad "the weakly linked program said: $got"
      # spec: electron/sdk/WebKit.tbd -- a name that WebKit lacks would link, and be nil only when someone looks
      sed -n 's/^  *\[* *\(_*WK[A-Za-z]*\)[, ]*\]*$/\1/p' electron/sdk/WebKit.tbd | sed 's/^WK/_OBJC_CLASS_$_&/' | sort > "$D/stub"
      "$NM" -gUj --arch=x86_64 "$installed/../WebKit" | sort > "$D/exports"
      [ "$(wc -l < "$D/stub")" -gt 30 ] || bad "read only $(wc -l < "$D/stub") names from WebKit.tbd"
      [ -z "$(comm -23 "$D/stub" "$D/exports")" ] || bad "the installed WebKit does not export: $(comm -23 "$D/stub" "$D/exports")"
    else
      echo "NOTRUN: weak link: no Aqua WebKit here to find WKWebView in"
    fi
  else
    bad "nothing links against electron/sdk/WebKit.tbd"
  fi
else
  bad "weak_import.m does not compile"
fi
# spec: electron/runtime/host/EHWKImports.h -- without its pragma nothing is a weak import, and the check above must see that
mkdir "$D/strong"
sed -e '/^#pragma clang attribute push/,/apply_to/d' -e '/^#pragma clang attribute pop/d' "$weak" > "$D/strong/EHWKImports.h"
# platform: without the pragma clang takes the constant's address test as true: it warns, so no -Werror here, and leaves the
#           constant out of the object, so only the class and its metaclass can be seen as strong
if object "$D/strong" "$D/strong.o" 2>"$D/strong.err"; then
  for name in '_OBJC_CLASS_$_WKWebView' '_OBJC_METACLASS_$_WKWebView'; do
    strong "$D/strong.o" | grep -qF " $name" || bad "without its pragma, EHWKImports.h still passes as weak for $name"
  done
else
  cat "$D/strong.err"
  bad "the control, EHWKImports.h without its pragma, does not compile, so nothing shows that the check sees a strong import"
fi

[ "$fail" = 0 ] && echo 'sdk-declarations OK'
exit "$fail"
