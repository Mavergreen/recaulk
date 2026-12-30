#!/bin/sh
# platform: host-agnostic -- clang22 builds the host's files for 10.9 on any host, and 10.9 alone runs the cookie guard
# spec: electron/tests/unit/outside.py -- each call of the host's that shows, starts or changes something outside a test is stood in
#       for, or listed with a reason, and each test program that links the host takes the stand-ins. A planted one is found.
#   usage: sh tests/electron/outside.sh
set -eu
cd "$(dirname "$0")/../.."
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the test"; exit 1; }
H=electron/runtime/host
U=electron/tests/unit
D="$(mktemp -d "${TMPDIR:-/tmp}/outside.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
fail=0
bad() { echo "FAIL: $*"; fail=1; }
CL="$(sh build/fetch-clang22.sh)"
. build/msc.sh
SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"

compile() {   # compile SOURCE OBJECT
  "$CL/bin/clang" --no-default-config --target=x86_64-apple-macos10.9 -isysroot "$SDK" -O0 -w -fblocks "-I$H" -Ielectron/runtime/content \
    -Ielectron/runtime/loader -Ielectron/sdk/include -c "$1" -o "$2"
}
check() {     # check UNIT-DIR OBJECT...
  unit=$1; shift
  python3 -B "$U/outside.py" "$CL/bin/llvm-nm" "$SDK" "$unit/outside.txt" "$D/outside.o" "${sources:-$H}" "$@"
}

mkdir "$D/host" "$D/planted" "$D/unit"
compile "$U/outside.m" "$D/outside.o"
compile "$U/guards/cookie.m" "$D/cookie.o"
if [ "$(uname -s)" = Darwin ] && [ "$(uname -r | cut -d. -f1)" = 13 ]; then
  "$CL/bin/clang" --no-default-config --target=x86_64-apple-macos10.9 -isysroot "$SDK" -fuse-ld=lld --ld-path="$CL/bin/ld64.lld" \
    "$D/cookie.o" -o "$D/cookie" -framework Cocoa -framework Carbon -framework IOKit -framework Security
  HOME="$D" CFFIXED_USER_HOME="$D" "$D/cookie"
fi
n=0
for f in "$H"/*.m; do
  name="${f##*/}"
  [ "$name" != main.m ] || continue    # no test program links it
  compile "$f" "$D/host/${name%.m}.o" &
  n=$((n + 1))
  [ $((n % 4)) -ne 0 ] || wait
done
wait
set -- "$D"/host/*.o
[ $# -eq "$n" ] && [ "$n" -gt 15 ] || { echo "FAIL: $# of the host's $n files were built"; exit 1; }
# The trust panel is itself a window. Compile against its SDK declaration
# even if the host drops the import, and keep the framework lazy.
"$CL/bin/clang" --no-default-config --target=x86_64-apple-macos10.9 -isysroot "$SDK" -fblocks \
  "-I$H" -Ielectron/runtime/content -Ielectron/runtime/loader -Ielectron/sdk/include \
  -include SecurityInterface/SFCertificateTrustPanel.h -Werror -fsyntax-only "$H/EHApp.m" ||
  bad "the trust dialog disagrees with the SDK"
"$CL/bin/llvm-nm" -u "$D/host/EHApp.o" > "$D/imports"
if grep -Fq 'OBJC_CLASS_$_SFCertificateTrustPanel' "$D/imports"; then
  bad "the trust panel must be looked up at runtime"
fi
found="$(check "$U" "$@")" || bad "neither in outside.m nor in outside.txt:
$found"

cat > "$D/planted.m" <<'END'
#import <Cocoa/Cocoa.h>
#import <Security/Security.h>
#include <stdlib.h>
void planted(NSWindow *window, NSURL *url) {
    system("true");
    SecItemDelete(NULL);
    [[NSSound soundNamed:@"Ping"] play];
    [[NSWorkspace sharedWorkspace] setDesktopImageURL:url forScreen:nil options:nil error:NULL];
    [[[NSTask alloc] init] launch];
    [NSApp presentError:nil];
    [@"" writeToURL:url atomically:YES encoding:4 error:NULL];
    [[NSFileManager defaultManager] trashItemAtURL:url resultingItemURL:NULL error:NULL];
    [NSKeyedArchiver archiveRootObject:@"" toFile:@""];
    [url setResourceValue:@"" forKey:NSURLLabelNumberKey error:NULL];
    [[NSUserDefaults standardUserDefaults] setValue:@"" forKeyPath:@"a.b"];
    NSString *joined = @"b", *quote = '"' == 34 ? @"" : nil;   // NSSelectorFromString(comment)
    [NSApp performSelector:NSSelectorFromString([@"a" stringByAppendingString:joined])];
    [NSApp performSelector:NSSelectorFromString(@"orderFront" @"ColorPanel:") withObject:quote];
    [NSApp performSelector:NSSelectorFromString(@"orderFrontFontPanel:")];
    SEL (*finds)(NSString *) = NSSelectorFromString;
    [NSApp performSelector:finds(@"a")];
}
END
compile "$D/planted.m" "$D/planted/planted.o"
cp "$H"/*.m "$D/"
found="$(sources=$D; check "$U" "$@" "$D/planted/planted.o")" && bad "nothing planted was found"
for wanted in 'function system' 'function SecItemDelete' 'class NSSound' 'message play' \
  'message setDesktopImageURL:forScreen:options:error:' 'message launch' 'message presentError:' \
  'message writeToURL:atomically:encoding:error:' 'message trashItemAtURL:resultingItemURL:error:' \
  'message archiveRootObject:toFile:' 'message setResourceValue:forKey:error:' 'message setValue:forKeyPath:' \
  'message orderFrontFontPanel:' 'lookup planted([@"a"stringByAppendingString:joined])' \
  'lookup planted(@"orderFront"@"ColorPanel:")' 'lookup planted;'; do
  printf '%s\n' "$found" | grep -qxF "$wanted: planted" || bad "not found: $wanted"
done
[ "$(printf '%s\n' "$found" | grep -c '^lookup ')" = 3 ] || bad "a comment was taken for a lookup"

# A stand-in taken away, a program without them, and a name that is in both
planted() {   # planted WANTED FILE SED-SCRIPT
  cp "$U/outside.m" "$U/outside.txt" "$U/host.m" "$U/wk_scripts.m" "$U/wk_loads.m" "$D/unit/"
  sed "$3" "$U/$2" > "$D/unit/$2"
  ! cmp -s "$U/$2" "$D/unit/$2" || bad "this changes nothing in $2: $3"
  found="$(check "$D/unit" "$D"/host/*.o)" && bad "nothing was found in $2: $3"
  printf '%s\n' "$found" | grep -qF "$1" || bad "not found in $2: $3"
}
planted 'message showRelativeToRect:ofView:preferredEdge:: ' outside.m 's/"showRelativeToRect:ofView:preferredEdge:"//'
planted 'message runModal: ' outside.m 's/"runModal", *//'
planted 'program host: ' host.m 's/standInForOutside(gOutside)/YES/'
planted 'program host: ' host.m 's|standInForOutside(gOutside)|YES /* standInForOutside(gOutside) */|'
planted 'program host: ' host.m 's|if (!standInForOutside(gOutside) .*|if (0 // standInForOutside(gOutside)|'
planted 'program wk_loads: ' wk_scripts.m 's/standInForOutside(gOutside)/YES/'
planted 'lookup EHWebKit1View(action?:@""): ' outside.txt 's/^  EHWebKit1View(.*//'
planted 'message writeData:: ' outside.txt 's/ writeData:$//'
planted 'message startSpeaking:: ' outside.m 's/{"\*", {"startSpeaking:"}},//'
planted 'function NSLog: ' outside.txt 's/^  NSLog$//'
planted 'message openURL:: it is stood in for' outside.txt '$s/$/ openURL:/'

[ "$fail" = 0 ] && echo "outside OK"
exit $fail
