// spec: build/electron-core.sh --test -- in the test's core.dylib alone. This machine may be someone's desktop: the core shows no
//       dialog, window or Dock icon, opens nothing, and keeps nothing of a page's. Each call goes to a file instead,
//       LOADER_TEST_CALLS. It is all in place before EHCoreMain, or the process ends; asking whether it is calls none of them
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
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

@interface NSObject (CoreStandIns)
- (NSInteger)standIn_runModal;
- (BOOL)standIn_openURL:(NSURL *)url;
- (void)standIn_activateIgnoringOtherApps:(BOOL)flag;
- (BOOL)standIn_setActivationPolicy:(NSInteger)policy;
- (void)standIn_makeKeyAndOrderFront:(id)sender;
- (void)standIn_orderFront:(id)sender;
- (void)standIn_orderFrontRegardless;
- (void)standIn_orderWindow:(NSInteger)place relativeTo:(NSInteger)other;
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
- (void)standIn_makeKeyAndOrderFront:(id)sender { note(@"front"); }
- (void)standIn_orderFront:(id)sender { note(@"front"); }
- (void)standIn_orderFrontRegardless { note(@"front"); }
- (void)standIn_orderWindow:(NSInteger)place relativeTo:(NSInteger)other { if (place != NSWindowOut) note(@"front"); }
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
        BOOL all = getenv("LOADER_TEST_CALLS")
            && standInHere([NSAlert class], @selector(runModal), @selector(standIn_runModal), object)
            && standInHere([NSWorkspace class], @selector(openURL:), @selector(standIn_openURL:), object)
            && standInHere([NSApplication class], @selector(activateIgnoringOtherApps:), @selector(standIn_activateIgnoringOtherApps:), object)
            && standInHere([NSApplication class], @selector(setActivationPolicy:), @selector(standIn_setActivationPolicy:), object)
            && standInHere([NSWindow class], @selector(makeKeyAndOrderFront:), @selector(standIn_makeKeyAndOrderFront:), object)
            && standInHere([NSWindow class], @selector(orderFront:), @selector(standIn_orderFront:), object)
            && standInHere([NSWindow class], @selector(orderFrontRegardless), @selector(standIn_orderFrontRegardless), object)
            && standInHere([NSWindow class], @selector(orderWindow:relativeTo:), @selector(standIn_orderWindow:relativeTo:), object)
            && (!store || (standInHere(object_getClass(store), @selector(dataStoreForIdentifier:), @selector(standIn_dataStoreForIdentifier:), object_getClass(object))
                && standInHere(object_getClass(store), @selector(defaultDataStore), @selector(standIn_defaultDataStore), object_getClass(object))));
        if (!all) {
            fprintf(stderr, "core: a stand-in is not in place\n");
            _exit(73);
        }
    }
}
