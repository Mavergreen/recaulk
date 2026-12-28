// spec: electron/runtime/host/EHAcceptance.h -- the host itself with a real receipt, for test_acceptance_host.py: Node runs
//       bootstrap.js and an app, EHApp serves it, and EHAcceptance writes the lines. Only the engine is a stand-in, and what
//       would show on the screen or leave this program
//   usage: acceptance_host NODE BOOTSTRAP RESOURCES APP BUNDLE-ID RECEIPT|none|test
//          none: no acceptor. test: EHTestAcceptor, by this choice, as main.m has it
//   With ENGINE_MAKES_NONE in the environment the engine makes no view, as one does that can't apply what was accepted.
//   A page that the app sends to test:open or test:link opens a window or a link, and at test:preloads it says what its preloads
//   are. At test:press a person closes its window, and at test:quit the app, by the menu. The page that it sends to test:ask asks it, by
//   sendSync, before the host does anything more. Standard output has "CALL ..." for each call to a stand-in, and what the app prints.
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <signal.h>
#import "../unit/outside.h"
#import "../unit/stand_in_engine.h"
#import "EHAcceptance.h"
#import "EHApp.h"
#import "EHChildMainProcess.h"
#import "EHIPCPayload+Wire.h"
#import "EHEnvironment.h"
#import "EHTestAcceptor.h"
#import "EHWindow.h"

static NSMutableArray *gCalls;
static NSUInteger gSaid;
static StandInEngine *gEngine;
static EHApp *gApp;

// Beside those of outside.h: what a dialog says, and what would open in the browser. AppKit itself activates as the program starts.
@interface NSObject (AcceptanceHost)
- (NSInteger)standIn_runModal;
- (BOOL)standIn_openURL:(NSURL *)url;
- (void)standIn_activateIgnoringOtherApps:(BOOL)flag;
@end
@implementation NSObject (AcceptanceHost)
- (NSInteger)standIn_runModal {
    [gCalls addObject:[NSString stringWithFormat:@"alert %@ %@", [(NSAlert *)self messageText], [(NSAlert *)self informativeText]]];
    return NSAlertSecondButtonReturn;
}
- (BOOL)standIn_openURL:(NSURL *)url { [gCalls addObject:[@"browser " stringByAppendingString:[url absoluteString]]]; return YES; }
- (void)standIn_activateIgnoringOtherApps:(BOOL)flag { [gCalls addObject:@"activate"]; }
@end
// The stand-in is OWNER's own method first, so that no other class gets the real one by it. Asking calls neither.
static BOOL standInHere(Class owner, SEL real, SEL fake) {
    Method mine = class_getInstanceMethod([NSObject class], fake), its = class_getInstanceMethod(owner, real);
    IMP wanted = method_getImplementation(mine);
    if (!its || !class_addMethod(owner, fake, wanted, method_getTypeEncoding(mine))) return NO;
    method_exchangeImplementations(its, class_getInstanceMethod(owner, fake));
    return class_getMethodImplementation(owner, real) == wanted;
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
    if ([words[3] isEqual:@"test:preferences"]) {
        NSDictionary *accepted = [[[gApp windowWithId:viewId] accepted] preferences];
        NSData *data = [NSJSONSerialization dataWithJSONObject:@[accepted, [page webPreferences]] options:0 error:NULL];
        NSString *json = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
        [gCalls addObject:[@"preferences " stringByAppendingString:json]];
        return;
    }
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
        gCalls = [[NSMutableArray alloc] init];
        if (!standInForOutside(gCalls) || !standInHere([NSAlert class], @selector(runModal), @selector(standIn_runModal))
            || !standInHere([NSWorkspace class], @selector(openURL:), @selector(standIn_openURL:))
            || !standInHere([NSApplication class], @selector(activateIgnoringOtherApps:), @selector(standIn_activateIgnoringOtherApps:))) {
            fprintf(stderr, "acceptance_host: a stand-in is not in place\n");
            return 2;
        }
        method_exchangeImplementations(class_getInstanceMethod([StandInView class], @selector(loadURL:number:)),
                                       class_getInstanceMethod([StandInView class], @selector(asking_loadURL:number:)));
        gEngine = [[StandInEngine alloc] initWithCalls:gCalls];
        [gEngine setKeepsApart:YES];
        [gEngine setMakesNone:getenv("ENGINE_MAKES_NONE") != NULL];
        atexit(sayCalls);
        gApp = [[EHApp alloc] initWithEngine:gEngine];
        [gApp setCreatesChildren:getenv("ENGINE_CHILDREN") != NULL];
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
