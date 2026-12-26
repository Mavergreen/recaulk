// platform: macOS-only -- AppKit and Aqua WebKit on 10.9
// spec: probe.h, verify.py "THE LOG FORMAT" -- an app with Node on its main thread, started by loader.c for each case
//   usage: Node Probe.app/Contents/MacOS/PROGRAM --case NAME --zero MS --report FILE --notes FILE [--NAME VALUE...]
//          --planted 1       Node's pump runs in the default mode only
//          --windowless 1    Node and a run loop, without an NSApplication, a window or a view
//          --snapshot FILE   the startup snapshot, instead of node24's
//          --without-node 1
#include "probe.h"
#import <objc/runtime.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <pthread.h>

@interface NSObject (ProbeWebKit)
// WKWebViewConfiguration.h, WKWebsiteDataStore.h
- (void)setWebsiteDataStore:(id)store;
+ (id)nonPersistentDataStore;
// WKWebView.h
- (instancetype)initWithFrame:(NSRect)frame configuration:(id)configuration;
- (id)loadHTMLString:(NSString *)html baseURL:(NSURL *)base;
- (void)setUIDelegate:(id)delegate;
- (void)setNavigationDelegate:(id)delegate;
// WKWebViewPrivate.h
- (void)_close;
@end

NSString *caseName, *directory;
double zero;
BOOL windowless;
const ProbeHost *host = &probeCommon;
void *node;
NSMutableDictionary *given;
void (^onDone)(void);
NSWindow *window;
NSMutableArray *views;
BOOL promptWaiting, exitInDelegate;
NSInteger pagesLoaded;
void (^onKey)(NSEvent *);
static NSDictionary *options;
static int notes = -1;
static void (^promptAnswer)(NSString *);

NSString *option(NSString *name) { return [options objectForKey:name]; }

void after(double milliseconds, void (^work)(void)) {
    CFRunLoopTimerRef timer = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + milliseconds / 1000, 0, 0, 0,
                                                              ^(CFRunLoopTimerRef t) { @autoreleasepool { work(); } });
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
    CFRelease(timer);
}

void note(NSString *name, NSString *value) {        // one line, whatever VALUE holds
    value = [[value componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] componentsJoinedByString:@" "];
    const char *line = [[NSString stringWithFormat:@"%.3f %@ %@\n", probe_now(), name, value] UTF8String];
    if (write(notes, line, strlen(line)) < 0) fprintf(stderr, "node-probes: no note %s", line);
}

static void fail(NSString *why) {
    note(@"failed", why);
    fprintf(stderr, "node-probes: %s: %s\n", [caseName UTF8String], [why UTF8String]);
    _exit(71);
}

#pragma mark - Node

void tell(NSString *event, id payload) {
    if (!node) return;
    if (host->depth(node) == 0) host->event(node, [event UTF8String], (CFTypeRef)payload);
    else after(1, ^{ tell(event, payload); });
}

id ask(NSString *method, id payload) {
    CFTypeRef result = NULL;
    char *error = NULL;
    if (!node) return nil;
    if (host->request(node, [method UTF8String], (CFTypeRef)payload, &result, &error) != EHNodeDone) {
        note(@"threw", [NSString stringWithFormat:@"%@: %s", method, error]);
        free(error);
    }
    return [(id)result autorelease];
}

static void endNow(void) {
    int code = host->stop(node);
    note(@"stopped", [@(code) stringValue]);
    host->end(node, code);
}

static id command(NSString *method, id payload, int *status, NSString **error) {
    if ([method isEqual:@"now"]) return @(probe_now());
    if ([method isEqual:@"malloc"]) return @(mallocKB());
    if ([method isEqual:@"pagesOpen"]) return @(pagesOpen);
    if ([method isEqual:@"note"]) note([payload objectAtIndex:0], [payload objectAtIndex:1]);
    else if ([method isEqual:@"result"]) [given setObject:[payload objectAtIndex:1] forKey:[payload objectAtIndex:0]];
    else if ([method isEqual:@"done"]) after(1, ^{ if (onDone) onDone(); });
    else if ([method isEqual:@"quitDone"]) after(1, ^{ endNow(); });
    else if ([method isEqual:@"hold"]) holdQuit();
    else { *status = EHNodeFailed; *error = [@"no command " stringByAppendingString:method]; }
    return nil;
}

static int onCommand(void *context, int kind, int64_t identifier, const char *method, CFTypeRef payload, CFTypeRef *result,
                     char **error) {
    @autoreleasepool {
        int status = EHNodeDone;
        NSString *why = nil;
        id value = command(@(method), (id)payload, &status, &why);
        if (kind != EHNodeSyncCall) return EHNodeDone;      // probe.js makes no asynchronous call
        if (value) *result = CFRetain((CFTypeRef)value);
        if (why) *error = strdup([why UTF8String]);
        return status;
    }
}
static int onIdle(void *context) { return 0; }
static void onExiting(void *context, int code) {
    @autoreleasepool {
        note(@"exiting", [@(code) stringValue]);
        // plan § 2 "The ending": replies expired, then the views closed
        if (promptAnswer) { promptAnswer(nil); [promptAnswer release]; promptAnswer = nil; }
        while ([views count]) closeView([views lastObject]);
    }
}

static void startNode(int argc, char **argv, const EHNodeFacts *facts, const EHNodeKept *kept) {
    static EHNodeFacts mine;
    char *error = NULL;
    NSString *path = [directory stringByAppendingPathComponent:@"probe.js"];
    NSString *source = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!source) fail(@"no probe.js");
    mine = *facts;
    if (option(@"snapshot")) strlcpy(mine.snapshot, [option(@"snapshot") fileSystemRepresentation], sizeof mine.snapshot);
    if (option(@"planted")) host = &probePlanted;
    node = host->create(&mine, argc, argv, kept, (EHNodeCallbacks){NULL, onCommand, onIdle, onExiting}, &error);
    if (!node) fail([NSString stringWithFormat:@"Node did not start: %s", error]);
    int loaded = host->run(node, [source UTF8String], @{@"case": caseName, @"zero": @(zero), @"directory": directory,
                                                       @"options": options});
    if (loaded != 0) fail([NSString stringWithFormat:@"the bootstrap ended %d", loaded]);
}

#pragma mark - The report

void finish(NSArray *reports) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:reports options:0 error:NULL];
    if (![data writeToFile:option(@"report") atomically:YES]) fail(@"the report could not be written");
    note(@"reported", @"");
    if (node) after(1, ^{ endNow(); });
    else {
        while ([views count]) closeView([views lastObject]);
        exit(0);
    }
}

// Read from the header that dyld mapped, as electron/tests/probes/report.m does, not from the file at the image's path.
static id mappedVersion(const struct mach_header *header) {
    const struct load_command *each = (const void *)((const struct mach_header_64 *)header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++, each = (const void *)((const char *)each + each->cmdsize))
        if (each->cmd == LC_ID_DYLIB) {
            uint32_t v = ((const struct dylib_command *)each)->dylib.current_version;
            return [NSString stringWithFormat:@"%u.%u.%u", v >> 16, (v >> 8) & 0xff, v & 0xff];
        }
    return [NSNull null];
}

NSDictionary *mappedWebKit(void) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        NSString *image = @(_dyld_get_image_name(i));
        if (![image hasSuffix:@"/WebKit.framework/Versions/A/WebKit"]) continue;
        NSString *plist = [[image stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"Resources/Info.plist"];
        id version = [[NSDictionary dictionaryWithContentsOfFile:plist] objectForKey:@"CFBundleVersion"];
        return @{@"path": image, @"version": version ?: [NSNull null],
                 @"mapped_current_version": mappedVersion(_dyld_get_image_header(i))};
    }
    return @{};
}

#pragma mark - The window and its views

@implementation ProbeView
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty { [[NSColor whiteColor] set]; NSRectFill(dirty); }
- (void)keyDown:(NSEvent *)event { if (onKey) onKey(event); }
- (void)keyUp:(NSEvent *)event {}
@end

@interface ProbePages : NSObject
@end
@implementation ProbePages
// WKNavigationDelegate.h
- (void)webView:(id)view didFinishNavigation:(id)navigation { pagesLoaded++; }
- (void)webView:(id)view decidePolicyForNavigationAction:(id)action decisionHandler:(void (^)(NSInteger))decide {
    if (exitInDelegate) {
        note(@"requested", @"in decidePolicyForNavigationAction");
        ask(@"exit", nil);      // process.exit, with WebKit on the stack and its answer owed. It does not come back
        note(@"failed", @"process.exit came back");
    }
    decide(1);
}
// WKUIDelegate.h: the page waits in prompt() until the ending gives it an answer
- (void)webView:(id)view runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt defaultText:(NSString *)text
    initiatedByFrame:(id)frame completionHandler:(void (^)(NSString *))answer {
    if (promptAnswer) { answer(nil); return; }
    promptAnswer = [answer copy];
    promptWaiting = YES;
}
@end
static ProbePages *pages;

void openWindow(void) {
    NSRect screen = [[NSScreen mainScreen] visibleFrame];
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(NSMinX(screen) + 80, NSMinY(screen) + 80, 600, 420)
                                         styleMask:NSTitledWindowMask | NSResizableWindowMask | NSClosableWindowMask
                                           backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setTitle:@"Node Probe"];
    [window setContentView:[[[ProbeView alloc] initWithFrame:NSMakeRect(0, 0, 600, 420)] autorelease]];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:[window contentView]];
    [NSApp activateIgnoringOtherApps:YES];
}

id openView(NSRect frame, NSString *html) {
    Class class = NSClassFromString(@"WKWebView");
    if (!class) fail(@"there is no WKWebView: Aqua WebKit is not installed");
    if (!pages) pages = [ProbePages new];
    id configuration = [[NSClassFromString(@"WKWebViewConfiguration") new] autorelease];
    [configuration setWebsiteDataStore:[NSClassFromString(@"WKWebsiteDataStore") nonPersistentDataStore]];
    id view = [[[class alloc] initWithFrame:frame configuration:configuration] autorelease];
    [view setNavigationDelegate:pages];
    [view setUIDelegate:pages];
    [[window contentView] addSubview:view];
    [views addObject:view];
    [view loadHTMLString:html baseURL:nil];
    return view;
}

void closeView(id view) {
    [view retain];
    [views removeObjectIdenticalTo:view];
    [view setNavigationDelegate:nil];
    [view setUIDelegate:nil];
    [view _close];
    [view removeFromSuperview];
    [view release];
}

BOOL spinUntil(double milliseconds, BOOL (^done)(void)) {
    double end = probe_now() + milliseconds;
    while (!done() && probe_now() < end) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false);
    return done();
}

#pragma mark - The endings

// spec: plan § 2 "Endings" -- the sequence runs once, whoever asks; AppKit is told no, or later, and is never the one to end
void quit(void) {
    static BOOL asked;
    if (asked) return;
    asked = YES;
    after(1, ^{ tell(@"quit", nil); });
}

void holdQuit(void) {
    after(300, ^{ note(@"held", @""); });       // it comes only if the dialog's loop runs
    if (windowless) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 60, false);
    else {
        NSPanel *dialog = [[NSPanel alloc] initWithContentRect:NSMakeRect(300, 300, 240, 100) styleMask:NSTitledWindowMask
                                                       backing:NSBackingStoreBuffered defer:NO];
        [NSApp runModalForWindow:dialog];
    }
    note(@"released", @"");
}

static int wakeups[2];
static void onSignal(int signal) {      // the default action is back already, by SA_RESETHAND
    char which = (char)signal;
    (void)write(wakeups[1], &which, 1);
}
static void onWakeup(CFFileDescriptorRef file, CFOptionFlags types, void *info) {
    char which = 0;
    if (read(wakeups[0], &which, 1) == 1) note(@"signal", [@(which) stringValue]);
    quit();
}
static void catchSignals(void) {
    struct sigaction act;
    if (pipe(wakeups) != 0) fail(@"no pipe for the signals");
    for (int i = 0; i < 2; i++) fcntl(wakeups[i], F_SETFD, FD_CLOEXEC);
    CFFileDescriptorRef file = CFFileDescriptorCreate(NULL, wakeups[0], false, onWakeup, NULL);
    CFRunLoopSourceRef source = CFFileDescriptorCreateRunLoopSource(NULL, file, 0);
    CFFileDescriptorEnableCallBacks(file, kCFFileDescriptorReadCallBack);
    CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
    CFRelease(source);
    memset(&act, 0, sizeof act);
    act.sa_handler = onSignal;
    act.sa_flags = SA_RESETHAND | SA_RESTART;
    sigaction(SIGTERM, &act, NULL);
    sigaction(SIGINT, &act, NULL);
    sigaction(SIGHUP, &act, NULL);
    signal(SIGPIPE, SIG_IGN);
}

@interface ProbeDelegate : NSObject <NSApplicationDelegate>
@end
@implementation ProbeDelegate
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    NSAppleEventDescriptor *event = [[NSAppleEventManager sharedAppleEventManager] currentAppleEvent];
    NSAppleEventDescriptor *reason = [event attributeDescriptorForKeyword:kAEQuitReason];
    if (!reason) reason = [event paramDescriptorForKeyword:kAEQuitReason];
    BOOL logout = [reason typeCodeValue] == kAEReallyLogOut || [reason typeCodeValue] == kAELogOut;
    note(@"answer", logout ? @"NSTerminateLater" : @"NSTerminateCancel");
    quit();
    return logout ? NSTerminateLater : NSTerminateCancel;
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification { after(100, ^{ note(@"case", @""); caseNamed(caseName)(); }); }
@end

__attribute__((visibility("default"))) int probe_main(int argc, char **argv, const EHNodeFacts *facts, const EHNodeKept *kept,
                                                      const char *where);
int probe_main(int argc, char **argv, const EHNodeFacts *facts, const EHNodeKept *kept, const char *where) {
    @autoreleasepool {
        NSMutableDictionary *said = [NSMutableDictionary dictionary];
        for (int i = 1; i + 1 < argc; i++)
            if (strncmp(argv[i], "--", 2) == 0) { [said setObject:@(argv[i + 1]) forKey:@(argv[i] + 2)]; i++; }
        options = [said copy];
        directory = [@(where) copy];
        caseName = option(@"case");
        zero = [option(@"zero") doubleValue];
        windowless = option(@"windowless") != nil;
        given = [NSMutableDictionary new];
        views = [NSMutableArray new];
        notes = open([option(@"notes") fileSystemRepresentation] ?: "/dev/null", O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0600);
        if (!caseName || !caseNamed(caseName)) { fprintf(stderr, "node-probes: no such case\n"); return 2; }
        // What opens a window, may crash, or uses the Keychain runs in a disposable guest, whoever starts it
        BOOL harmless = windowless && [@[@"hello", @"n1", @"idle", @"n1b", @"n4", @"n6"] containsObject:caseName];
        if (!harmless && access("/usr/local/sbin/guest-macosx-shutdown", X_OK) != 0) {
            fprintf(stderr, "node-probes: %s runs in a disposable guest only\n", [caseName UTF8String]);
            return 2;
        }
        note(@"pid", [@(getpid()) stringValue]);
        if (!windowless) {
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
            [NSApp setDelegate:[ProbeDelegate new]];
        }
        catchSignals();
        if (!option(@"without-node")) startNode(argc, argv, facts, kept);
        note(@"started", @"");
        if (windowless) {
            after(1, ^{ note(@"case", @""); caseNamed(caseName)(); });
            for (;;) CFRunLoopRun();
        }
        [NSApp run];
        fail(@"NSApp run came back");
    }
    return 71;
}
