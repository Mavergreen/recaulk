// spec: facts.h
#import "facts.h"
#import <ApplicationServices/ApplicationServices.h>
#import <libproc.h>
#import <mach/mach_time.h>
#import <pwd.h>
#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>
#import "../probes/report.h"
#import "guest.h"

extern char **environ;
NSString *factsA, *factsB, *factsHTTPS, *factsState, *factsHelper;

// ---- the report

static FILE *report;
static NSObject *reportLock;

static void line(NSDictionary *object) {
    NSData *data = [NSJSONSerialization isValidJSONObject:object] ? [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL] : nil;
    @synchronized (reportLock) {
        if (data) fwrite([data bytes], 1, [data length], report);
        else fprintf(stderr, "stage2: no JSON: %s\n", [[object description] UTF8String]);
        fputc('\n', report);
        fflush(report);
    }
}

void factsCheck(NSString *name, id value) { line(@{@"check": name, @"value": factsOrNull(value)}); }

void factsFinish(NSString *status, NSString *reason) {
    line(@{@"status": status, @"reason": factsOrNull(reason)});
    _exit(0);
}

id factsOrNull(id value) { return value ? value : [NSNull null]; }

id factsParsed(NSString *json) {
    if (![json isKindOfClass:[NSString class]]) return nil;
    return [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingAllowFragments error:NULL];
}

double factsNow(void) {
    static mach_timebase_info_data_t base;
    if (!base.denom) mach_timebase_info(&base);
    return (double)mach_absolute_time() * base.numer / base.denom / 1e6;
}

BOOL factsUntil(double seconds, BOOL (^done)(void)) {
    double end = factsNow() + seconds * 1000;
    for (;;) {
        @autoreleasepool {
            if (done && done()) return YES;
            double left = end - factsNow();
            if (left <= 0) return NO;
            NSEvent *event = [NSApp nextEventMatchingMask:NSAnyEventMask untilDate:[NSDate dateWithTimeIntervalSinceNow:MIN(left, 5) / 1000]
                                                   inMode:NSDefaultRunLoopMode dequeue:YES];
            if (event) [NSApp sendEvent:event];
        }
    }
}
void factsSpin(double seconds) { factsUntil(seconds, nil); }

NSURL *factsURL(NSString *origin, NSString *path) { return [NSURL URLWithString:[origin stringByAppendingString:path]]; }

int factsWebContents(void) {
    static pid_t pids[8192];
    int count = proc_listpids(PROC_ALL_PIDS, 0, pids, sizeof pids) / (int)sizeof pids[0], found = 0;
    char path[PROC_PIDPATHINFO_MAXSIZE];
    for (int i = 0; i < count; i++)
        if (pids[i] && proc_pidpath(pids[i], path, sizeof path) > 0 && strstr(path, "/com.apple.WebKit.WebContent.xpc/")) found++;
    return found;
}

id factsWorld(NSString *name) {
    Class worlds = NSClassFromString(@"WKContentWorld");
    return name ? [worlds worldWithName:name] : [worlds pageWorld];
}

// ---- one view and its host

@implementation FactsWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

@implementation FactsHost

- (id)initWithStore:(id)store {
    if (!(self = [super init])) return nil;
    configuration = [NSClassFromString(@"WKWebViewConfiguration") new];
    [configuration setWebsiteDataStore:store ? store : [NSClassFromString(@"WKWebsiteDataStore") nonPersistentDataStore]];
    // a script of ours has no person's click behind it
    [[configuration preferences] setJavaScriptCanOpenWindowsAutomatically:YES];
    [[configuration preferences] setElementFullscreenEnabled:YES];
    controller = [[configuration userContentController] retain];
    order = [NSMutableString new];
    return self;
}
- (id)initAsChild:(id)childs {
    if (!(self = [super init])) return nil;
    configuration = [childs retain];
    controller = [NSClassFromString(@"WKUserContentController") new];
    [configuration setUserContentController:controller];
    order = [NSMutableString new];
    return self;
}
- (void)dealloc {
    if (view) [self close];
    [configuration release];
    [controller release];
    [failure release];
    [order release];
    [prompted release];
    [message release];
    [committed release];
    [opened release];
    [challenged release];
    [super dealloc];
}
- (void)preload:(NSString *)source world:(id)world everyFrame:(BOOL)every {
    [controller addUserScript:[[[NSClassFromString(@"WKUserScript") alloc] initWithSource:source injectionTime:0 forMainFrameOnly:!every
                                                                           inContentWorld:world] autorelease]];
}
- (void)listen:(NSString *)name world:(id)world { [controller addScriptMessageHandler:self contentWorld:world name:name]; }

- (id)make {
    if (view) return view;
    view = [[viewClass ? viewClass : NSClassFromString(@"WKWebView") alloc] initWithFrame:NSMakeRect(0, 0, 400, 300) configuration:configuration];
    if (!view) factsFinish(@"incomplete", @"no WKWebView");
    [view setNavigationDelegate:self];
    [view setUIDelegate:self];
    return view;
}
- (void)show {
    [self make];
    if (window) return;
    window = [[FactsWindow alloc] initWithContentRect:NSMakeRect(300, 300, 400, 300) styleMask:NSTitledWindowMask | NSClosableWindowMask
                                              backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setAcceptsMouseMovedEvents:YES];
    [[window contentView] addSubview:view];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:view];
    factsUntil(2, ^BOOL { return [window isKeyWindow]; });
}
- (BOOL)settled:(int)finished {
    return factsUntil(10, ^BOOL { return finishes >= finished || failure; }) && finishes >= finished;
}
- (BOOL)load:(NSURL *)url {
    [failure release];
    failure = nil;
    int before = finishes;
    [[self make] loadRequest:[NSURLRequest requestWithURL:url]];
    BOOL done = [self settled:before + 1];
    if (!done) fprintf(stderr, "stage2: %s did not load: %s\n", [[url absoluteString] UTF8String], failure ? [failure UTF8String] : "10 s passed");
    return done;
}

- (id)answerWithin:(double)seconds to:(void (^)(void (^done)(id result, NSError *error)))ask {
    __block id answer = nil;
    __block BOOL answered = NO, threw = NO;
    ask(^(id result, NSError *error) {
        threw = error != nil;
        // WKError.mm -- the message first: the driver keeps 300 characters of a line, and 10.9's -description may not get to it
        NSDictionary *thrown = [error userInfo];
        if (error) fprintf(stderr, "stage2: a script failed: %s, line %s: %s\n", [[[thrown objectForKey:@"WKJavaScriptExceptionMessage"] description] UTF8String],
                           [[[thrown objectForKey:@"WKJavaScriptExceptionLineNumber"] description] UTF8String], [[error description] UTF8String]);
        answer = [result retain];
        answered = YES;
    });
    if (!factsUntil(seconds, ^BOOL { return answered; })) fprintf(stderr, "stage2: a script did not answer\n");
    ranClean = answered && !threw;
    return answered ? [answer autorelease] : nil;
}
- (id)in:(id)world run:(NSString *)script {
    return [self answerWithin:5 to:^(void (^done)(id, NSError *)) {
        [view evaluateJavaScript:script inFrame:nil inContentWorld:world completionHandler:done];
    }];
}
- (id)in:(id)world wait:(NSString *)body {
    return [self answerWithin:10 to:^(void (^done)(id, NSError *)) {
        [view callAsyncJavaScript:body arguments:nil inFrame:nil inContentWorld:world completionHandler:done];
    }];
}
- (pid_t)process { return [view respondsToSelector:@selector(_webProcessIdentifier)] ? [view _webProcessIdentifier] : 0; }
// The delegates stay, for what a closing page still sends (F2). WebKit holds them weakly.
- (void)close {
    [view _close];
    [view removeFromSuperview];
    [window orderOut:nil];
    [window close];
    [window release];
    [view release];
    window = nil;
    view = nil;
}

// WKNavigationDelegate.h
// 1 is WKNavigationActionPolicyAllow. Without this method WebKit gives an address that it cannot load to NSWorkspace (NavigationState.mm)
- (void)webView:(id)one decidePolicyForNavigationAction:(id)action decisionHandler:(void (^)(NSInteger policy))decide { decide(1); }
- (void)webView:(id)one didCommitNavigation:(id)navigation {
    commits++;
    [order appendString:@"C"];
    if (committed) committed();
}
- (void)webView:(id)one didFinishNavigation:(id)navigation { finishes++; }
- (void)failed:(NSError *)error {
    [failure release];
    failure = [[NSString alloc] initWithFormat:@"%@ %ld %@", [error domain], (long)[error code], [error localizedDescription]];
}
- (void)webView:(id)one didFailProvisionalNavigation:(id)navigation withError:(NSError *)error { [self failed:error]; }
- (void)webView:(id)one didFailNavigation:(id)navigation withError:(NSError *)error { [self failed:error]; }
- (void)webView:(id)one didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
    completionHandler:(void (^)(NSInteger disposition, NSURLCredential *credential))done {
    SecTrustRef trust = [[challenge protectionSpace] serverTrust];
    // the probe's own certificate, made for this run
    NSURLCredential *credential = trust ? [NSURLCredential credentialForTrust:trust] : challenged ? challenged(challenge) : nil;
    done(credential ? 0 : 2, credential);  // NSURLSessionAuthChallengeUseCredential, or CancelAuthenticationChallenge
}
- (void)webViewWebContentProcessDidTerminate:(id)one { factsFinish(@"incomplete", @"crashed: its web process ended"); }

// WKUIDelegate.h
- (void)webView:(id)one runJavaScriptTextInputPanelWithPrompt:(NSString *)text defaultText:(NSString *)defaultText initiatedByFrame:(id)frame
    completionHandler:(void (^)(NSString *result))done {
    done(prompted ? prompted(text, frame) : nil);
}
- (id)webView:(id)one createWebViewWithConfiguration:(id)childs forNavigationAction:(id)action windowFeatures:(id)features {
    return opened ? opened(childs) : nil;
}

// WKScriptMessageHandler.h
- (void)userContentController:(id)one didReceiveScriptMessage:(id)received {
    if (message) message(received);
}

@end

// ---- the second program

BOOL factsPost(NSArray *arguments, double seconds) {
    char *argv[32] = {(char *)[factsHelper fileSystemRepresentation]};
    int count = 1;
    for (NSString *one in arguments)
        if (count < 31) argv[count++] = (char *)[[one description] UTF8String];
    __block pid_t pid = 0;
    // it stays in this process's group, which the driver ends as a whole
    if (posix_spawn(&pid, argv[0], NULL, NULL, argv, environ) != 0) return NO;
    __block int status = -1;
    BOOL ended = factsUntil(seconds, ^BOOL { return waitpid(pid, &status, WNOHANG) == pid; });
    if (!ended) {
        kill(pid, SIGKILL);
        waitpid(pid, &status, 0);
    }
    return ended && WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

NSPoint factsOnScreen(FactsHost *host, double x, double y) {
    NSView *view = host->view;
    NSPoint point = [view isFlipped] ? NSMakePoint(x, y) : NSMakePoint(x, NSHeight([view bounds]) - y);
    NSRect there = [host->window convertRectToScreen:(NSRect){[view convertPoint:point toView:nil], NSZeroSize}];
    // the window server counts from the top left of the first screen
    return NSMakePoint(there.origin.x, NSMaxY([[[NSScreen screens] objectAtIndex:0] frame]) - there.origin.y);
}

// ---- the program

static void (*chosen)(void);
@interface FactsRunner : NSObject
@end
@implementation FactsRunner
- (void)go {
    chosen();
    factsFinish(@"ok", nil);
}
@end

int facts_main(int argc, char **argv);
__attribute__((visibility("default"))) int facts_main(int argc, char **argv) {
    only_in_the_guest();
    @autoreleasepool {
        NSMutableDictionary *given = [NSMutableDictionary dictionary];
        for (int i = 1; i + 1 < argc; i += 2)
            [given setObject:[NSString stringWithUTF8String:argv[i + 1]] forKey:[NSString stringWithUTF8String:argv[i]]];
        NSString *run = [given objectForKey:@"--run"], *out = [given objectForKey:@"--out"];
        factsA = [[given objectForKey:@"--a"] retain];
        factsB = [[given objectForKey:@"--b"] retain];
        factsHTTPS = [[given objectForKey:@"--https"] retain];
        factsState = [[given objectForKey:@"--state"] retain];
        factsHelper = [[given objectForKey:@"--helper"] retain];
        double seconds = [[given objectForKey:@"--seconds"] doubleValue];
        const struct facts_run *tables[] = {factsRuns, p1Runs, p5Runs, p6Runs};
        for (size_t t = 0; t < sizeof tables / sizeof tables[0]; t++)
            for (const struct facts_run *one = tables[t]; run && one->name; one++)
                if (strcmp([run UTF8String], one->name) == 0) chosen = one->run;
        if (!chosen || !out || !factsA || !factsB || !factsState || !factsHelper || seconds < 5) {
            fprintf(stderr, "usage: facts --run RUN --a ORIGIN --b ORIGIN [--https ORIGIN] --state DIR --helper POSTER --seconds N --out FILE\n");
            return 2;
        }
        reportLock = [NSObject new];
        report = fopen([out fileSystemRepresentation], "w");
        if (!report) return 3;
        struct passwd *me = getpwuid(getuid());
        line(@{@"webkit": loadedWebKit(), @"user": me ? [NSString stringWithUTF8String:me->pw_name] : @"unknown"});
        // a timer off the main thread, so that a run that blocks is still reported, before the driver's own limit
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((seconds - 1) * NSEC_PER_SEC)),
                       dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{ factsFinish(@"incomplete", @"timeout"); });
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        // platform: a run is a call from the run loop, not a block of the main queue, so that the queue drains inside it too
        [[FactsRunner new] performSelector:@selector(go) withObject:nil afterDelay:0.1];
        [NSApp run];
    }
    return 1;
}
