// spec: electron/runtime/host/EHAcceptance.h -- the host itself with a real receipt, for test_acceptance_host.py: Node runs
//       bootstrap.js and an app, EHApp serves it, and EHAcceptance writes the lines. Only the engine is a stand-in, and what
//       would show on the screen or leave this program
//   usage: acceptance_host NODE BOOTSTRAP RESOURCES APP BUNDLE-ID RECEIPT|none|test
//          none: no acceptor. test: EHTestAcceptor, by this choice, as main.m has it
//   A page that the app sends to test:open or test:link opens a window or a link, and at test:preloads it says what its preloads
//   are. At test:press a person closes its window, and at test:quit the app, by the menu. The page that it sends to test:ask asks it, by sendSync, before the host does anything more. Standard output has "CALL ..." for each call to a stand-in, and what the app prints.
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <signal.h>
#import "../unit/stand_in.h"
#import "../unit/stand_in_engine.h"
#import "EHAcceptance.h"
#import "EHApp.h"
#import "EHChildMainProcess.h"
#import "EHIPCPayload+Wire.h"
#import "EHEnvironment.h"
#import "EHTestAcceptor.h"
#import "EHWebKit1Engine.h"
#import "EHWindow.h"

static NSMutableArray *gCalls;
static NSUInteger gSaid;
static StandInEngine *gEngine;
static EHApp *gApp;

// spec: this machine may be someone's desktop -- no dialog, no window, no focus, and nothing opens in the user's browser
@interface NSObject (AcceptanceHost)
+ (id<EHEngine>)standIn_engine;
- (NSInteger)standIn_runModal;
- (BOOL)standIn_openURL:(NSURL *)url;
- (void)standIn_activateIgnoringOtherApps:(BOOL)flag;
- (void)standIn_makeKeyAndOrderFront:(id)sender;
- (void)standIn_orderFrontRegardless;
@end
@implementation NSObject (AcceptanceHost)
+ (id<EHEngine>)standIn_engine { return gEngine; }
- (NSInteger)standIn_runModal {
    [gCalls addObject:[NSString stringWithFormat:@"alert %@ %@", [(NSAlert *)self messageText], [(NSAlert *)self informativeText]]];
    return NSAlertSecondButtonReturn;
}
- (BOOL)standIn_openURL:(NSURL *)url { [gCalls addObject:[@"browser " stringByAppendingString:[url absoluteString]]]; return YES; }
- (void)standIn_activateIgnoringOtherApps:(BOOL)flag { [gCalls addObject:@"activate"]; }
- (void)standIn_makeKeyAndOrderFront:(id)sender { [gCalls addObject:@"front"]; }
- (void)standIn_orderFrontRegardless { [gCalls addObject:@"front"]; }
@end
// The stand-in is OWNER's own method first, so that no other class gets the real one by it. Asking calls neither.
static BOOL standInHere(Class owner, SEL real, SEL fake) {
    Method mine = class_getInstanceMethod([NSObject class], fake), its = class_getInstanceMethod(owner, real);
    IMP wanted = method_getImplementation(mine);
    if (!its || !class_addMethod(owner, fake, wanted, method_getTypeEncoding(mine))) return NO;
    method_exchangeImplementations(its, class_getInstanceMethod(owner, fake));
    return class_getMethodImplementation(owner, real) == wanted;
}

// All else of AppKit's that the host, or a mistake in a test, could show with. Each does nothing but say so, as "shown CLASS SELECTOR",
// and a completion or modal delegate never hears. A modal session ends at once, with the second button.
static NSInteger shows(id self, SEL command) {
    [gCalls addObject:[NSString stringWithFormat:@"shown %@ %@", NSStringFromClass([self class]), NSStringFromSelector(command)]];
    return command == @selector(runModalForWindow:) ? NSAlertSecondButtonReturn : 0;
}
static void (*gOrder)(id, SEL, NSWindowOrderingMode, NSInteger);
static void orders(id self, SEL command, NSWindowOrderingMode place, NSInteger other) {
    if (place == NSWindowOut) gOrder(self, command, place, other); else shows(self, command);
}
void NSBeep(void) { [gCalls addObject:@"beep"]; }
static BOOL showsNothing(void) {
    static const struct { const char *owner, *selectors[12]; } all[] = {
        {"NSAlert", {"beginSheetModalForWindow:modalDelegate:didEndSelector:contextInfo:", "beginSheetModalForWindow:completionHandler:"}},
        {"NSSavePanel", {"runModal", "beginSheetModalForWindow:completionHandler:", "beginWithCompletionHandler:"}},
        {"NSOpenPanel", {"runModal", "beginSheetModalForWindow:completionHandler:", "beginWithCompletionHandler:"}},
        {"SFCertificateTrustPanel", {"runModalForTrust:message:", "beginSheetForWindow:modalDelegate:didEndSelector:contextInfo:trust:message:"}},
        {"NSApplication", {"runModalForWindow:", "beginSheet:modalForWindow:modalDelegate:didEndSelector:contextInfo:", "requestUserAttention:",
            "orderFrontStandardAboutPanel:", "orderFrontStandardAboutPanelWithOptions:", "setActivationPolicy:", "unhide:", "unhideAllApplications:",
            "setApplicationIconImage:"}},
        {"NSWindow", {"orderFront:", "orderBack:", "beginSheet:completionHandler:", "beginCriticalSheet:completionHandler:", "toggleFullScreen:",
            "miniaturize:", "deminiaturize:"}},
        {"NSPrintOperation", {"runOperation", "runOperationModalForWindow:delegate:didRunSelector:contextInfo:"}},
        {"NSMenu", {"popUpMenuPositioningItem:atLocation:inView:"}},
        {"NSWorkspace", {"openFile:", "selectFile:inFileViewerRootedAtPath:", "activateFileViewerSelectingURLs:", "launchApplication:"}},
        {"NSDockTile", {"setBadgeLabel:"}},
        {"NSStatusBar", {"statusItemWithLength:"}},
        {"NSUserNotificationCenter", {"deliverNotification:", "scheduleNotification:"}},
    };
    [[NSBundle bundleWithPath:@"/System/Library/Frameworks/SecurityInterface.framework"] load];
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) for (const char *const *name = all[i].selectors; name < all[i].selectors + 12 && *name; name++) {
        Class owner = objc_getClass(all[i].owner);
        SEL selector = sel_registerName(*name);
        Method real = class_getInstanceMethod(owner, selector);
        if (real) class_replaceMethod(owner, selector, (IMP)shows, method_getTypeEncoding(real));
        if (!real || class_getMethodImplementation(owner, selector) != (IMP)shows) {
            fprintf(stderr, "acceptance_host: no stand-in for -[%s %s]\n", all[i].owner, *name);
            return NO;
        }
    }
    Method order = class_getInstanceMethod([NSWindow class], @selector(orderWindow:relativeTo:));
    gOrder = (void (*)(id, SEL, NSWindowOrderingMode, NSInteger))method_setImplementation(order, (IMP)orders);
    return class_getMethodImplementation([NSWindow class], @selector(orderWindow:relativeTo:)) == (IMP)orders;
}

static void sayCalls(void) {
    @autoreleasepool {
        for (; gSaid < [gCalls count]; gSaid++)
            printf("CALL %s\n", [[gCalls[gSaid] stringByReplacingOccurrencesOfString:@"\n" withString:@" "] UTF8String]);
        fflush(stdout);
    }
}

// What the page that the app sent there does
static void serve(NSString *call) {
    NSArray *words = [call componentsSeparatedByString:@" "];
    if ([words count] < 4 || ![words[2] isEqual:@"loadURL:"] || ![words[3] hasPrefix:@"test:"]) return;
    NSInteger viewId = [words[1] integerValue];
    StandInView *page = (StandInView *)[[gApp windowWithId:viewId] page];
    if ([words[3] isEqual:@"test:preloads"]) {
        NSRegularExpression *marks = [NSRegularExpression regularExpressionWithPattern:@"MARK-[a-z]+" options:0 error:NULL];
        for (EHPreloadScript *each in [page preloadScripts])
            for (NSTextCheckingResult *mark in [marks matchesInString:[each source] options:0 range:NSMakeRange(0, [[each source] length])])
                [gCalls addObject:[NSString stringWithFormat:@"preload %ld %@", (long)viewId, [[each source] substringWithRange:[mark range]]]];
        return;
    }
    if ([words[3] isEqual:@"test:press"]) { [[[gApp windowWithId:viewId] window] performClose:nil]; return; }
    if ([words[3] isEqual:@"test:quit"]) { [NSApp terminate:nil]; return; }
    if ([words[3] isEqual:@"test:ask"]) return;       // asking_loadURL:number:
    EHFrameRef *opener = [EHFrameRef frameWithViewId:viewId documentId:nil frameId:nil isMainFrame:NO url:@"" origin:@"" world:EHWorldPage attributed:NO];
    [[page delegate] view:page openRequested:[EHOpenRequest requestWithURL:@"http://unit.invalid/new" frameName:nil features:nil
                                                                   viaLink:[words[3] isEqual:@"test:link"] opener:opener]];
}
@interface StandInView (AcceptanceHost)
- (void)asking_loadURL:(NSString *)url number:(NSInteger)number;
@end
@implementation StandInView (AcceptanceHost)
- (void)asking_loadURL:(NSString *)url number:(NSInteger)number {
    [self asking_loadURL:url number:number];         // the stand-in's own, once exchanged
    if (![url isEqual:@"test:ask"]) return;
    EHFrameRef *page = [EHFrameRef frameWithViewId:[self viewId] documentId:nil frameId:nil isMainFrame:YES url:@"" origin:@"" world:EHWorldPage attributed:NO];
    [[self delegate] view:self answerSyncMessage:[EHIPCPayload payloadWithWire:@"{\"channel\":\"ask\",\"mode\":\"sendSync\",\"args\":[]}"] from:page
                    reply:^(EHIPCPayload *answer) { [gCalls addObject:[@"page got " stringByAppendingString:[answer wire] ?: @"nothing"]]; }];
}
@end
@interface Watch : NSObject
@end
@implementation Watch
- (void)look:(NSTimer *)timer {
    static NSUInteger seen;
    while (seen < [gCalls count]) serve([[gCalls[seen++] retain] autorelease]);
    sayCalls();
}
@end

// spec: electron/runtime/loader/loader.h launched -- the only place that the state comes from
static EHStart gStart;
static EHAppState *launched(int snapshot) {
    static EHAppState *state;
    if (!state) state = EHAppStateMake(EHContentBuiltIn(), gStart.receipt);
    return state;
}

// spec: tests/electron/acceptance.sh -- a fault here leaves no crash report
static void raised(NSException *e) { fprintf(stderr, "acceptance_host: %s\n", [[e description] UTF8String]); _exit(70); }
static void fault(int number) { (void)number; _exit(71); }

static id<EHAcceptor> acceptorFor(NSString *receipt, const char *resources, const char *bundleId) {
    static char why[1000];
    if ([receipt isEqual:@"none"]) return nil;
    if ([receipt isEqual:@"test"]) return [[[EHTestAcceptor alloc] init] autorelease];
    NSData *text = [NSData dataWithContentsOfFile:receipt];
    gStart.receipt = EHReceiptRead([text bytes], [text length], EHContentBuiltIn(), why, sizeof why);
    if (!gStart.receipt) { fprintf(stderr, "acceptance_host: %s\n", why); exit(3); }
    gStart.run = (EHRun){bundleId, EHReceiptDigest(gStart.receipt), "20261225.1", NULL, NULL, 0, -1};
    gStart.resources = resources;
    gStart.launched = launched;
    return [EHAcceptance acceptanceWithState:gStart.launched(0) start:&gStart];
}

int main(int argc, char **argv) {
    static const int numbers[] = {SIGALRM, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE, SIGABRT};
    if (argc != 7) { fprintf(stderr, "usage: acceptance_host NODE BOOTSTRAP RESOURCES APP BUNDLE-ID RECEIPT|none|test\n"); return 2; }
    for (size_t i = 0; i < sizeof numbers / sizeof *numbers; i++) signal(numbers[i], fault);
    signal(SIGPIPE, SIG_IGN);
    alarm(40);
    @autoreleasepool {
        EHTakeEnvironment();
        NSSetUncaughtExceptionHandler(raised);
        [[NSApplication sharedApplication] setActivationPolicy:NSApplicationActivationPolicyProhibited];
        if (!standInHere([NSAlert class], @selector(runModal), @selector(standIn_runModal))
            || !standInHere([NSWorkspace class], @selector(openURL:), @selector(standIn_openURL:))
            || !standInHere([NSApplication class], @selector(activateIgnoringOtherApps:), @selector(standIn_activateIgnoringOtherApps:))
            || !standInHere([NSWindow class], @selector(makeKeyAndOrderFront:), @selector(standIn_makeKeyAndOrderFront:))
            || !standInHere([NSWindow class], @selector(orderFrontRegardless), @selector(standIn_orderFrontRegardless))
            || !standIn([EHWebKit1Engine class], @selector(engine), @selector(standIn_engine)) || !showsNothing()) {
            fprintf(stderr, "acceptance_host: a stand-in is not in place\n");
            return 2;
        }
        method_exchangeImplementations(class_getInstanceMethod([StandInView class], @selector(loadURL:number:)),
                                       class_getInstanceMethod([StandInView class], @selector(asking_loadURL:number:)));
        gCalls = [[NSMutableArray alloc] init];
        gEngine = [[StandInEngine alloc] initWithCalls:gCalls];
        [gEngine setKeepsApart:YES];
        atexit(sayCalls);
        gApp = [[EHApp alloc] init];
        [gApp setResourcePath:@(argv[3])];
        [gApp setRendererRuntimeSource:@""];
        [gApp setAcceptor:acceptorFor(@(argv[6]), argv[3], argv[5])];
        EHChildMainProcess *node = [[EHChildMainProcess alloc] initWithNodePath:@(argv[1]) insertLibraries:nil];
        [node setDelegate:gApp];
        [gApp setMainProcess:node];
        NSError *error = nil;
        if (![node startWithEntry:@(argv[2]) values:@{@"appPath": @(argv[4]), @"resourcePath": @(argv[3]), @"bundlePath": @(argv[3]),
                                                      @"appName": @"AcceptanceTest"} error:&error]) {
            fprintf(stderr, "acceptance_host: %s\n", [[error description] UTF8String]);
            return 3;
        }
        [NSApp setDelegate:gApp];
        NSTimer *timer = [NSTimer timerWithTimeInterval:0.01 target:[[[Watch alloc] init] autorelease] selector:@selector(look:) userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSDefaultRunLoopMode];
        [NSApp run];
    }
    return 0;
}
