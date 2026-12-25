#!/bin/sh
# platform: host-agnostic -- compiles against the 10.9 SDK
# inputs: tests/headers.sh tests/helpers/built.sh tests/helpers/cxx.sh build/** components/** src/include/**
# inputs: src/backfills/aligned_alloc.c src/backfills/security.c src/backfills/security_signature.c
# inputs: $RECAULK_BUILD/stage/** $RECAULK_BUILD/build-tools.txt $RECAULK_BUILD/work/x86_64/mp-headers/**
# inputs: $SHIPYARD_SCRIPTS/** $SHIPYARD_COMPONENTS/**
# inputs: $RECAULK_PASS_CLEAN/test.sh
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
fail=0
bad() { echo "FAIL: $*"; fail=1; }

d="$(mktemp -d "${TMPDIR:-/tmp}/headers.XXXXXX")"
trap 'rm -rf "$d"' EXIT
inc="$T/include/recaulk"
layer=_recaulk_macports
cxx_only=cxxabi.h
objc_only='AVFoundation/AVFoundation.h AppKit/AppKit.h AppKit/NSAccessibility.h AppKit/NSAppearance.h AppKit/NSFontDescriptor.h AppKit/NSLayoutConstraint.h AppKit/NSPasteboard.h AppKit/NSSplitView.h recaulk/accessibility-element.h'
{
  echo '#include <MacportsLegacySupport.h>'
  echo '#include <os/lock.h>'
  echo '#include <time.h>'
  (cd src/include && find . -type f | sed 's|^\./||' | LC_ALL=C sort) | grep -vx -e "$cxx_only" $(printf -- '-e %s ' $objc_only) | sed 's|.*|#include <&>|'
  echo 'int main(void){return 0;}'
} > "$d/all.c"
[ -n "$(find src/include -type f 2>/dev/null)" ] || bad "src/include holds no headers"
"$CC" $FLAGS -arch x86_64 -Wall -Werror -I"$inc" -c "$d/all.c" -o "$d/all.o" || bad "the headers do not compile together"
# platform: a C90 unit has no inline keyword: libgit2's own build sets C_STANDARD 90 (rust, clang22 .22, 2026-11-21)
"$CC" $FLAGS -arch x86_64 -std=c90 -Wall -Werror -I"$inc" -c "$d/all.c" -o "$d/all90.o" > "$d/c90.log" 2>&1 \
  || bad "the headers do not compile as C90: $(grep -m1 'error:' "$d/c90.log" | sed 's|.*/include/recaulk/||')"
# spec: README.md "How to use" -- a wrapper names <sys/cdefs.h> itself: under -fmodules (swiftc's importer, an
#       Objective-C @import) a macro reaches a header only from a module it imports, never through another header
# platform: the 10.9 SDK names its module maps module.map, which clang22 calls deprecated
# platform: one header per file: together, MacPorts' dirent.h reaches a module and the file both, and its static
#           inline functions are then defined twice (an upstream MacPorts matter, not a wrapper's)
# platform: 10.9's clang 6 builds MacPorts' time.h into each module that reaches it (Darwin, CoreFoundation) and refuses
#           the second copy's enumerators, where clang22, like swiftc's importer, merges the identical definitions; so
#           against a plain build (make check) these cases are the release's, as the 11.3 SDK's are below
modules=1
if [ -n "${RECAULK_TREE:-}" ]; then
  modules=
  echo "headers: the -fmodules cases need clang22's merging of identical definitions, so the release runs them, not this plain build's check"
fi
for h in $( (cd src/include && find . -type f | sed 's|^\./||' | LC_ALL=C sort) | grep -vx "$cxx_only"); do
  [ -n "$modules" ] || break
  printf '#include <%s>\nint main(void) { return 0; }\n' "$h" > "$d/mod.m"
  "$CC" $FLAGS -arch x86_64 -Wall -Werror -Wno-deprecated-module-dot-map -fmodules -fmodules-cache-path="$d/mc" -I"$inc" \
    -fsyntax-only "$d/mod.m" > "$d/modules.log" 2>&1 \
    || bad "<$h> does not compile under -fmodules: $(grep -m1 'error:' "$d/modules.log" | sed 's|.*/include/recaulk/||')"
done
# platform: the 10.9 SDK's cxxabi.h, which Recaulk's wraps, is C++ only
printf '#include <%s>\nint main() { return 0; }\n' $cxx_only > "$d/cxx.cpp"
"$CXX" $FLAGS -arch x86_64 -Wall -Werror -I"$inc" -c "$d/cxx.cpp" -o "$d/cxx.o" || bad "the C++-only headers ($cxx_only) do not compile"
# platform: the 10.9 SDK's AppKit headers, which Recaulk's wrap, and the stand-in's class declaration are Objective-C only
{ printf '#include <%s>\n' $objc_only; echo 'int main(void) { return 0; }'; } > "$d/objc.m"
"$CC" $FLAGS -arch x86_64 -Wall -Werror -I"$inc" -c "$d/objc.m" -o "$d/objc.o" || bad "the Objective-C-only headers ($objc_only) do not compile"

mp="$W/mp-headers/include/LegacySupport"
[ -d "$mp" ] || bad "no installed MacPorts header tree at $mp to compare against"
beside() { _bs_d="$(dirname "$1")"; [ "$_bs_d" = . ] && _bs_d= || _bs_d="$_bs_d/"; printf '%s%s_%s\n' "$_bs_d" "$layer" "$(basename "$1")"; }
[ -z "$(cd src/include && find . -name "$layer*")" ] || bad "src/include holds a $layer name, the staged MacPorts layer's; Recaulk's own headers cannot use it"
# spec: README.md "How to use" -- a wrapped MacPorts header sits beside its wrapper, so its #include_next is in a
#       file directly in a search directory: zig translate-c's aro continues an #include_next only from there
# spec: shipyard's artifact-facts.sh -- a directory with a bundle's suffix is read as a bundle, and conformance's
#       bundle-id fails one outside dev.mavergreen.*; headers are no bundles (MacPorts 1.6.0's CarbonCore.framework)
bundles="$(find "$inc" -type d \( -name '*.app' -o -name '*.prefPane' -o -name '*.kext' -o -name '*.bundle' \
  -o -name '*.plugin' -o -name '*.framework' -o -name '*.appex' -o -name '*.xpc' -o -name '*.jdk' \) | tr '\n' ' ')"
[ -z "$bundles" ] || bad "include/recaulk holds bundle-shaped directories, which the pkg's conformance reads as bundles: $bundles"
[ ! -e "$inc/$layer" ] || bad "include/recaulk/$layer/ exists: a MacPorts header there does #include_next from a directory no search path names"
# spec: build/macports-headers-excluded.txt -- a header named there is not staged (tests/macports-headers-excluded.sh)
excluded="$(grep -v '^#' build/macports-headers-excluded.txt | awk 'NF { print $1 }')"
for h in $(cd "$mp" && find . -type f | sed 's|^\./||'); do
  if printf '%s\n' "$excluded" | grep -qxF "$h"; then
    [ ! -e "$inc/$h" ] || bad "include/recaulk stages $h, which build/macports-headers-excluded.txt leaves out"
  elif [ -f "src/include/$h" ]; then
    staged="$(beside "$h")"
    cmp -s "$mp/$h" "$inc/$staged" || bad "MacPorts' $h is not staged unmodified at include/recaulk/$staged"
    # platform: MacPorts' sys/clonefile.h, sys/fsgetpath.h and sys/random.h use what they never include, so the
    #           directives before it may only #include the headers MacPorts' copy needs.
    lead="$(grep '^[[:space:]]*#' "src/include/$h" | tr -s ' \t' ' ' | sed 's/^ //; s/# /#/' \
      | awk -v s="#include <$staged>" '$0 == s { found = 1; exit } { print } END { if (!found) print "(no " s ")" }')"
    other="$(printf '%s\n' "$lead" | grep -v '^#include <[^>]*>$' | head -n 1)"
    [ -z "$other" ] || bad "src/include/$h wraps MacPorts' header, so its first directive other than an #include of a header it needs must be #include <$staged>, not: $other"
  else
    cmp -s "$mp/$h" "$inc/$h" || bad "MacPorts' $h is not staged unmodified at include/recaulk/$h"
  fi
done
for f in $(cd "$inc" && find . -type f -name "$layer*" | sed 's|^\./||'); do
  fd="$(dirname "$f")"; [ "$fd" = . ] && h="${f#"$layer"_}" || h="$fd/$(basename "$f" | sed "s/^${layer}_//")"
  [ -f "src/include/$h" ] && [ -f "$mp/$h" ] || bad "include/recaulk/$f is staged, but it is not MacPorts' copy of a header Recaulk wraps"
done
for h in $(cd src/include && find . -type f | sed 's|^\./||'); do
  cmp -s "src/include/$h" "$inc/$h" || bad "src/include/$h is not staged at include/recaulk/$h"
done

decls() {
  _dc_src="$1"; shift
  "$CC" $FLAGS -arch x86_64 -isystem "$inc" -E "$@" "$_dc_src" 2>"$d/E.err" | grep -c '\baligned_alloc[[:space:]]*(' || true
}
probe() {
  _pr_name="$1"; _pr_lang="$2"; shift 2
  printf '%s\n' "$@" > "$d/$_pr_name.$_pr_lang"
}
# spec: README.md "Declarations" -- use the SDK prototype when MacPorts passes through os/lock.h.
probe lock c '#include <os/lock.h>' 'void check(os_unfair_lock_t lock) { os_unfair_lock_assert_owner(lock); }'
"$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$inc" -fsyntax-only "$d/lock.c" \
  || bad "missing owner assertion on the 10.9 SDK"
mkdir -p "$d/native/os"
cat > "$d/native/os/_recaulk_macports_lock.h" <<'EOF'
#define __MPLS_SDK_SUPPORT_OS_UNFAIR_LOCK__ 0
typedef struct lock *os_unfair_lock_t;
void os_unfair_lock_assert_owner(const struct lock *);
EOF
"$CC" $FLAGS -arch x86_64 -Wall -Werror -I"$d/native" -isystem "$inc" -fsyntax-only "$d/lock.c" \
  || bad "os/lock.h redeclares the SDK owner assertion with a different type"

use='void *(*recaulk_probe)(size_t, size_t) = aligned_alloc;'

probe std c '#include <stdlib.h>' "$use"
probe mpfirst c '#include <MacportsLegacySupport.h>' '#include <stdlib.h>' "$use"
probe malloc c '#include <malloc/malloc.h>' '#include <stdlib.h>' '#include <stdlib.h>' "$use"
probe wrappers c '#include <dirent.h>' '#include <netdb.h>' '#include <stdlib.h>' '#include <pthread/qos.h>' "$use"
probe cstd cpp '#include <cstdlib>' '#include <stdlib.h>' 'void *(*recaulk_probe)(std::size_t, std::size_t) = ::aligned_alloc;'
probe stdc cpp '#include <stdlib.h>' '#include <cstdlib>' 'void *(*recaulk_probe)(std::size_t, std::size_t) = ::aligned_alloc;'
for f in std mpfirst malloc wrappers; do
  for std in "" -std=c99 -std=c11 "-std=c11 -D_POSIX_C_SOURCE=200809L"; do
    "$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$inc" $std -c "$d/$f.c" -o "$d/$f.o" \
      || bad "<stdlib.h> through include/recaulk declares no usable aligned_alloc ($f.c ${std:-default})"
    n="$(decls "$d/$f.c" $std)"
    [ "$n" = 1 ] || bad "aligned_alloc is declared $n times, not once ($f.c ${std:-default})"
  done
done
. tests/helpers/cxx.sh
for f in cstd stdc; do
  "$CXX" $FLAGS -arch x86_64 -Wall -Werror $CXX_STD -isystem "$inc" -c "$d/$f.cpp" -o "$d/$f.o" \
    || bad "C++ through include/recaulk sees no ::aligned_alloc ($f.cpp)"
  n="$(decls "$d/$f.cpp" $CXX_STD)"
  [ "$n" = 1 ] || bad "aligned_alloc is declared $n times in C++, not once ($f.cpp)"
done

"$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$inc" -c src/backfills/aligned_alloc.c -o "$d/aligned_alloc.o" \
  || bad "src/backfills/aligned_alloc.c does not agree with the staged declaration"

probe strict c '#include <stdlib.h>'
n="$(decls "$d/strict.c" -std=c99 -D_POSIX_C_SOURCE=200809L)"
[ "$n" = 0 ] || bad "strict C99 POSIX sees $n aligned_alloc declarations; the SDK that declares it hides it there"

# spec: README.md "Building from a clone" -- the 11.3 SDK cases need shipyard's 11.3 SDK and clang22's --target; a plain
#       build has neither, so make check says it leaves them to the release, which runs them
if [ -n "${RECAULK_TREE:-}" ]; then
  run113=no SDK113=
  echo "headers: the 11.3 SDK cases need shipyard's SDK and clang22, so the release runs them, not this plain build's check"
else
  run113=yes
  SDK113="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh" --arch arm64)"
  if [ -z "$SDK113" ] || [ ! -d "$SDK113" ]; then echo "FAIL: shipyard's fetch_sdk.sh gave no 11.3 SDK ('$SDK113')"; exit 1; fi
fi
cc113() { "$CC" --no-default-config --target=x86_64-apple-macos10.15 -isysroot "$SDK113" -mmacosx-version-min=10.15 -arch x86_64 "$@"; }
if [ "$run113" = yes ]; then
  probe sdk113 c '#include <stdlib.h>'
  n="$(cc113 -isystem "$inc" -E "$d/sdk113.c" | grep -c '\baligned_alloc[[:space:]]*(' || true)"
  [ "$n" = 1 ] || bad "with the 11.3 SDK, which declares aligned_alloc itself, it is declared $n times, not once"
fi

sec_use='CFDataRef (*recaulk_sign)(SecKeyRef, SecKeyAlgorithm, CFDataRef, CFErrorRef *) = SecKeyCreateSignature;
bool (*recaulk_eval)(SecTrustRef, CFErrorRef *) = SecTrustEvaluateWithError;
CFArrayRef (*recaulk_chain)(SecTrustRef) = SecTrustCopyCertificateChain;
const SecKeyAlgorithm *recaulk_alg = &kSecKeyAlgorithmECDSASignatureDigestX962SHA256;'
probe sec c '#include <Security/Security.h>' '#include <Security/SecKey.h>' '#include <Security/SecTrust.h>' "$sec_use"
probe seccpp cpp '#include <Security/Security.h>' "$sec_use"
for std in "" -std=c99 -std=c11; do
  "$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$inc" $std -c "$d/sec.c" -o "$d/sec.o" \
    || bad "<Security/Security.h> through include/recaulk does not declare the signing and trust back-fills as Apple's SDK does (sec.c ${std:-default})"
done
"$CXX" $FLAGS -arch x86_64 -Wall -Werror $CXX_STD -isystem "$inc" -c "$d/seccpp.cpp" -o "$d/seccpp.o" \
  || bad "C++ through include/recaulk does not see the signing and trust back-fills"
for c in security.c security_signature.c; do
  "$CC" $FLAGS -arch x86_64 -Wall -Werror -Wno-deprecated-declarations -isystem "$inc" -c "src/backfills/$c" -o "$d/$c.o" \
    || bad "src/backfills/$c does not agree with the staged Security declarations"
done
if [ "$run113" = yes ]; then
  cc113 -isystem "$inc" -E "$d/sec.c" > "$d/sec113.i" 2>"$d/sec113.err" \
    || bad "with the 11.3 SDK, <Security/Security.h> through include/recaulk does not preprocess: $(head -3 "$d/sec113.err")"
  for decl in 'typedef CFStringRef SecKeyAlgorithm' 'SecKeyCreateSignature[[:space:]]*(' 'SecTrustEvaluateWithError[[:space:]]*(' 'SecTrustCopyCertificateChain[[:space:]]*('; do
    n="$(grep -c "$decl" "$d/sec113.i" || true)"
    [ "$n" = 1 ] || bad "with the 11.3 SDK, which declares the 10.12 and 10.14 Security API itself, '$decl' appears $n times, not once"
  done
fi

printf '#include <stdlib.h>\n.text\n' > "$d/asm.S"
"$CC" $FLAGS -arch x86_64 -isystem "$inc" -E -x assembler-with-cpp "$d/asm.S" > "$d/asm.i" \
  || bad "assembly cannot preprocess <stdlib.h> through include/recaulk"
# platform: MacPorts' own stdlib.h (1.6.0) declares aligned_alloc with no __ASSEMBLER__ guard, as the SDK's stdlib.h
#           declares the rest of its functions; Recaulk's wrapper adds nothing for assembly
"$CC" $FLAGS -arch x86_64 -isystem "$mp" -E -x assembler-with-cpp "$d/asm.S" > "$d/asm-mp.i" \
  || bad "assembly cannot preprocess <stdlib.h> through MacPorts' own headers"
n="$(grep -c aligned_alloc "$d/asm.i" || true)"
nmp="$(grep -c aligned_alloc "$d/asm-mp.i" || true)"
[ "$n" = "$nmp" ] || bad "assembly preprocessed through include/recaulk sees $n aligned_alloc declarations, through MacPorts' own headers $nmp: Recaulk's stdlib.h adds one"
printf '.text\n.globl _recaulk_probe\n_recaulk_probe:\n  ret\n' > "$d/plain.s"
"$CC" $FLAGS -arch x86_64 -isystem "$inc" -c "$d/plain.s" -o "$d/plain.o" \
  || bad "a plain .s does not assemble with include/recaulk on the path"

probe noownercopy c '#include <sys/clonefile.h>' '_Static_assert(CLONE_NOOWNERCOPY == 0x0002, "the 10.13 SDK value");'
"$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$inc" -c "$d/noownercopy.c" -o "$d/noownercopy.o" \
  || bad "<sys/clonefile.h> through include/recaulk does not define CLONE_NOOWNERCOPY as 0x0002"
[ "$run113" = no ] || cc113 \
  -Wall -Werror -isystem "$inc" -c "$d/noownercopy.c" -o "$d/noownercopy113.o" \
  || bad "with the 11.3 SDK, which defines CLONE_NOOWNERCOPY itself, <sys/clonefile.h> through include/recaulk does not compile"

# spec: README.md "Declarations" -- Recaulk's wrappers declare only what the SDK in use lacks, so a newer SDK compiles
#       through them; Foundation reaches <dispatch/dispatch.h>
probe dispatchsdk m '#import <Foundation/Foundation.h>' '#include <dispatch/dispatch.h>' \
  'void recaulk_probe(dispatch_queue_t q) { dispatch_activate(q); dispatch_async_and_wait(q, ^{}); (void)dispatch_block_create(DISPATCH_BLOCK_BARRIER, ^{});' \
  '  dispatch_queue_global_t g = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0); (void)g; dispatch_apply(2, DISPATCH_APPLY_AUTO, ^(size_t i) { (void)i; });' \
  '  dispatch_block_t b = dispatch_block_create(0, ^{}); dispatch_cancel(b); (void)dispatch_testcancel(b);' \
  '  dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD, 0, 0, q); dispatch_cancel(s); (void)dispatch_testcancel(s); }'
"$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$inc" -fsyntax-only "$d/dispatchsdk.m" \
  || bad "<dispatch/dispatch.h> through include/recaulk does not declare the dispatch back-fills"
[ "$run113" = no ] || cc113 \
  -Wall -Werror -isystem "$inc" -fsyntax-only "$d/dispatchsdk.m" \
  || bad "with the 11.3 SDK, which declares the dispatch back-fills itself, <dispatch/dispatch.h> through include/recaulk does not compile"

# spec: README.md "Declarations" -- every header Recaulk itself writes (src/include) compiles with the 11.3 SDK
for h in $(cd src/include && find . -name '*.h' | sed 's|^\./||' | LC_ALL=C sort); do
  [ "$run113" = yes ] || break
  printf '#import <Foundation/Foundation.h>\n#include <%s>\n' "$h" > "$d/newsdk.m"
  cc113 \
    -Wall -Werror -isystem "$inc" -fsyntax-only "$d/newsdk.m" > "$d/newsdk.out" 2>&1 \
    || { bad "with the 11.3 SDK, <$h> through include/recaulk does not compile:"; grep 'error:' "$d/newsdk.out" | head -3 | sed 's/^/    /'; }
done

# spec: README.md "Declarations" -- ntohll and htonll, which the 10.10 SDK's <sys/_endian.h> defines, through every
#       header that reaches it
for h in arpa/inet.h netinet/in.h machine/endian.h; do
  probe endian c "#include <$h>" '#include <stdint.h>' \
    'uint64_t recaulk_probe(uint64_t x) { uint64_t y = x; HTONLL(y); return ntohll(htonll(x)) + y; }'
  "$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$inc" -c "$d/endian.c" -o "$d/endian.o" \
    || bad "<$h> through include/recaulk does not define ntohll, htonll and HTONLL"
  [ "$run113" = no ] || cc113 \
    -Wall -Werror -isystem "$inc" -c "$d/endian.c" -o "$d/endian113.o" \
    || bad "with the 11.3 SDK, which defines ntohll itself, <$h> through include/recaulk does not compile"
done

probe appkitdata m '#import <AppKit/AppKit.h>' \
  'NSString *recaulk_names(void) { return NSAppearanceNameVibrantDark ?: NSAppearanceNameAccessibilityHighContrastVibrantDark; }' \
  'NSEdgeInsets recaulk_zero(void) { return NSEdgeInsetsZero; }'
"$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$inc" -fsyntax-only "$d/appkitdata.m" \
  || bad "<AppKit/AppKit.h> through include/recaulk does not declare the appearance names and NSEdgeInsetsZero"
[ "$run113" = no ] || cc113 \
  -Wall -Werror -isystem "$inc" -fsyntax-only "$d/appkitdata.m" \
  || bad "with the 11.3 SDK, which declares the appearance names and NSEdgeInsetsZero itself, <AppKit/AppKit.h> through include/recaulk does not compile"

probe pbfileurl m '#import <AppKit/AppKit.h>' 'NSString *recaulk_probe(void) { return NSPasteboardTypeFileURL ?: NSPasteboardTypeURL; }' \
  'NSString *recaulk_notice(void) { return NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification; }'
"$CC" $FLAGS -arch x86_64 -Wall -Werror -isystem "$inc" -fsyntax-only "$d/pbfileurl.m" \
  || bad "<AppKit/NSPasteboard.h> through include/recaulk does not declare NSPasteboardTypeFileURL"
[ "$run113" = no ] || cc113 \
  -Wall -Werror -isystem "$inc" -fsyntax-only "$d/pbfileurl.m" \
  || bad "with the 11.3 SDK, which declares NSPasteboardTypeFileURL itself, <AppKit/AppKit.h> through include/recaulk does not compile"

[ "$fail" = 0 ] && echo "headers OK"
exit $fail
