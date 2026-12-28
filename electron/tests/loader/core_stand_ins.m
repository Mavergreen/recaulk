// spec: build/electron-core.sh --test -- in the test's core.dylib alone. This machine may be someone's desktop: the core shows no
//       dialog, window or Dock icon, opens nothing, and keeps nothing of a page's. Each call goes to a file instead,
//       LOADER_TEST_CALLS. It is all in place before EHCoreMain, or the process ends; asking whether it is calls none of them
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#include <signal.h>
#include <pwd.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#import "../unit/outside.h"
#import "EHWKImports.h"

// spec: electron/content/schemas/requirements-schema.json, rule bound -- a name that the core takes from libnode, so that the test
//       can give it a libnode without one. The shipped core takes none until stage 4
unsigned uv_version(void);
__attribute__((used)) static unsigned (*const taken)(void) = uv_version;

static void note(NSString *what) {
    FILE *f = fopen(getenv("LOADER_TEST_CALLS"), "a");
    if (!f) _exit(74);
    fprintf(f, "%s\n", [[what stringByReplacingOccurrencesOfString:@"\n" withString:@" "] UTF8String]);
    fclose(f);
}

#import "guest_certificate.h"

@interface NSObject (CoreStandIns)
- (NSInteger)standIn_runModal;
- (BOOL)standIn_openURL:(NSURL *)url;
- (void)standIn_activateIgnoringOtherApps:(BOOL)flag;
- (BOOL)standIn_setActivationPolicy:(NSInteger)policy;
+ (id)standIn_dataStoreForIdentifier:(NSUUID *)identifier;
+ (id)standIn_defaultDataStore;
@end
@implementation NSObject (CoreStandIns)
- (NSInteger)standIn_runModal {
    note([NSString stringWithFormat:@"alert %@ %@", [(NSAlert *)self messageText], [(NSAlert *)self informativeText]]);
    return NSAlertFirstButtonReturn;
}
- (BOOL)standIn_openURL:(NSURL *)url { note([@"browser " stringByAppendingString:[url absoluteString] ?: @""]); return YES; }
- (void)standIn_activateIgnoringOtherApps:(BOOL)flag { note(@"activate"); }
- (BOOL)standIn_setActivationPolicy:(NSInteger)policy { note([NSString stringWithFormat:@"policy %ld", (long)policy]); return YES; }
+ (id)standIn_dataStoreForIdentifier:(NSUUID *)identifier { note(@"store of an app"); return [WKWebsiteDataStore nonPersistentDataStore]; }
+ (id)standIn_defaultDataStore { note(@"default store"); return [WKWebsiteDataStore nonPersistentDataStore]; }
@end

// OWNER's own method is this one's from here on, and no other class's
static BOOL standInHere(Class owner, SEL real, SEL fake, Class from) {
    Method mine = class_getInstanceMethod(from, fake), its = class_getInstanceMethod(owner, real);
    if (!mine || !its) return NO;
    IMP wanted = method_getImplementation(mine);
    class_replaceMethod(owner, real, wanted, method_getTypeEncoding(its));
    return class_getMethodImplementation(owner, real) == wanted;
}

// spec: the stage 2 plan's Global Constraints -- a fault here leaves no crash report
static void raised(NSException *e) { fprintf(stderr, "core: %s\n", [[e description] UTF8String]); _exit(70); }
static void fault(int number) { _exit(number == SIGALRM ? 72 : 71); }

__attribute__((constructor)) static void standIn(void) {
    static const int numbers[] = {SIGALRM, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE, SIGABRT};
    for (size_t i = 0; i < sizeof numbers / sizeof *numbers; i++) signal(numbers[i], fault);
    NSSetUncaughtExceptionHandler(raised);
    alarm(40);
    @autoreleasepool {
        Class object = [NSObject class], store = [WKWebsiteDataStore class];
        // The guest fixture alone needs the engine's identified stores. Ordinary core tests always use memory.
        BOOL keep = getenv("LOADER_TEST_GUEST_STORES") != NULL;
        const char *pin = getenv("LOADER_TEST_GUEST_CERT");
        if (keep || pin) {
            struct passwd *account = getpwuid(getuid());
            if (!getenv("LOADER_TEST_CALLS") || !account || strcmp(account->pw_name, "freshprobe")
                || !getenv("RECAULK_ELECTRON_PROBES") || strcmp(getenv("RECAULK_ELECTRON_PROBES"), "true")
                || !getenv("RECAULK_DISPOSABLE_GUEST") || strcmp(getenv("RECAULK_DISPOSABLE_GUEST"), "1")
                || access("/usr/local/sbin/guest-macosx-shutdown", X_OK)) _exit(73);
            if (pin) {
                NSArray *args = [[NSProcessInfo processInfo] arguments];
                if (keep || ![args containsObject:@"fixture=browser-window-insecure-content"] ||
                    !installGuestCertificate(NSClassFromString(@"EHWKLink"), @(pin))) _exit(73);
            } else note(@"guest identified stores");
        }
        BOOL all = getenv("LOADER_TEST_CALLS") && standInForOutside(nil)        // these come after it, and win
            && standInHere([NSAlert class], @selector(runModal), @selector(standIn_runModal), object)
            && standInHere([NSWorkspace class], @selector(openURL:), @selector(standIn_openURL:), object)
            && standInHere([NSApplication class], @selector(activateIgnoringOtherApps:), @selector(standIn_activateIgnoringOtherApps:), object)
            && standInHere([NSApplication class], @selector(setActivationPolicy:), @selector(standIn_setActivationPolicy:), object)
            && (!store || ((keep || standInHere(object_getClass(store), @selector(dataStoreForIdentifier:), @selector(standIn_dataStoreForIdentifier:), object_getClass(object)))
                && standInHere(object_getClass(store), @selector(defaultDataStore), @selector(standIn_defaultDataStore), object_getClass(object))));
        if (!all) {
            fprintf(stderr, "core: a stand-in is not in place\n");
            _exit(73);
        }
    }
}
