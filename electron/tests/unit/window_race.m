// platform: 10.9 x86_64 -- the host's own EHApp, EHWindow, engine and EHChildMainProcess; the page is a view in no window
// spec: electron/runtime/host/EHWindow.m -- in several delegate methods the host asks Node, and runs the commands
//       Node sends while it waits. None that closes the window or ends the load may crash the host.
//
//   usage: window_race PORT DIR
//     PORT  slow_server.py's; DIR  a scratch directory, which is also the child's home
//   Each case runs in a child process, loads one page, and sends one command while the host waits; see kCases.
//   Exit 0: in every case the host asked, ran the command before it had its answer, and lived for a second after; and unless
//   the window was closed, each load that the app asked for ended once, with its own number.
#import <objc/runtime.h>
#import <signal.h>
#import <spawn.h>
#import <sys/socket.h>
#import <sys/wait.h>
#import "EHApp.h"
#import "EHChildMainProcess.h"
#import "EHWebKit1Engine.h"
#import "EHTestAcceptor.h"
#import "EHWindow.h"
#import "WebKitLegacy.h"
#import "fake_node.h"
#import "faults.h"
#import "outside.h"

enum { kChildSeconds = 30, kWindow = 7, kNoWindow = 99 };
typedef enum { kDestroy, kLoad, kStop } Command;
static const struct {
    const char *name;
    NSString *question;   // a webRequest stage, or the method of another call
    int nth;              // which time it is asked: the second is for the redirect, or for the page's image
    Command meanwhile;
} kCases[] = {
    {"beforeRequest", @"beforeRequest", 1, kDestroy},
    {"beforeSendHeaders", @"beforeSendHeaders", 1, kDestroy},
    {"headersReceived", @"headersReceived", 1, kDestroy},
    {"rendererSync", @"ipc.rendererSync", 1, kDestroy},
    {"openRequest", @"window.openRequest", 1, kDestroy},
    {"openLink", @"window.openRequest", 1, kDestroy},
    {"redirect-destroy", @"beforeRequest", 2, kDestroy},
    {"load", @"beforeRequest", 1, kLoad},
    {"redirect-load", @"beforeRequest", 2, kLoad},
    {"stop", @"beforeRequest", 1, kStop},
    {"image-stop", @"beforeRequest", 2, kStop},
};
enum { kCaseCount = sizeof kCases / sizeof kCases[0] };

static volatile BOOL gRan, gAnswered, gLoaded;   // the command; the answer; the page that a kLoad asked for
static volatile int gStarted;                    // responseStarted, told to the app
static NSMutableString *gEnds;                   // what the app was told of its loads' ends; only the fake Node's thread adds to it

@interface WebPreferences (WindowRace)
+ (WebPreferences *)standardPreferences;
- (void)setAutosaves:(BOOL)autosaves;
- (void)setPrivateBrowsingEnabled:(BOOL)enabled;
@end
@interface NSObject (WindowRace)
- (WebView *)webView:(WebView *)sender createWebViewWithRequest:(NSURLRequest *)request;
@end

@interface RaceApp : EHApp
@end
@implementation RaceApp
- (void)mainProcess:(id<EHMainProcess>)process didExitWithStatus:(int)status {}
@end

// spec: this machine may be someone's desktop -- nothing opens in the user's browser
@interface NSWorkspace (WindowRace)
- (BOOL)race_openURL:(NSURL *)url;
@end
@implementation NSWorkspace (WindowRace)
- (BOOL)race_openURL:(NSURL *)url { return YES; }
@end

static void command(EHApp *app, NSString *method, NSDictionary *payload) {
    @autoreleasepool {
        [app mainProcess:[app mainProcess] didReceiveCommand:method payload:payload
                   reply:^(id result, NSString *error) {}];
    }
}

static void turn(NSTimeInterval seconds) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([end timeIntervalSinceNow] > 0) @autoreleasepool { CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false); }
}

static NSString *writePage(NSString *directory, NSString *name, NSString *script) {
    NSString *path = [directory stringByAppendingPathComponent:name];
    [[NSString stringWithFormat:@"<html><body><script>%@</script></body></html>", script]
        writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    return [[NSURL fileURLWithPath:path] absoluteString];
}

static int runCase(int number, const char *port, NSString *directory) {
    NSString *question = kCases[number].question;
    Command meanwhile = kCases[number].meanwhile;
    signal(SIGPIPE, SIG_IGN);
    alarm(kChildSeconds);
    [NSURLCache setSharedURLCache:[[[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:0
        diskPath:[directory stringByAppendingPathComponent:@"cache"]] autorelease]];
    [[NSApplication sharedApplication] setActivationPolicy:NSApplicationActivationPolicyProhibited];
    if (!standInForOutside(nil)) return 2;
    method_exchangeImplementations(class_getInstanceMethod([NSWorkspace class], @selector(openURL:)),
                                   class_getInstanceMethod([NSWorkspace class], @selector(race_openURL:)));
    // platform: WebKit's standard preferences save themselves to the user's defaults unless told not to
    [[WebPreferences standardPreferences] setAutosaves:NO];
    [[WebPreferences standardPreferences] setPrivateBrowsingEnabled:YES];

    int ends[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, ends) != 0) { perror("window_race: socketpair"); return 2; }
    RaceApp *app = [[RaceApp alloc] initWithEngine:[EHWebKit1Engine engine]];
    [NSApp setDelegate:app];
    EHChildMainProcess *process = [[EHChildMainProcess alloc] initWithFileDescriptor:ends[0]];
    [process setDelegate:app];
    [app setMainProcess:process];
    [app setAcceptor:[[[EHTestAcceptor alloc] init] autorelease]];
    [process startWithEntry:nil values:nil error:NULL];
    NSString *other = writePage(directory, @"other.html", @"");
    gEnds = [[NSMutableString alloc] init];
    __block id asked = nil;
    __block int times = 0;
    [FakeNode nodeWithFileDescriptor:ends[1] handler:^(FakeNode *node, NSDictionary *frame) {
        if ([frame[@"n"] isEqual:@"window.didFinishLoad"]) [gEnds appendFormat:@"%@ finished. ", frame[@"p"][@"loadId"]];
        if ([frame[@"n"] isEqual:@"window.didFailLoad"])
            [gEnds appendFormat:@"%@ failed %@. ", frame[@"p"][@"loadId"], frame[@"p"][@"errorCode"]];
        if ([frame[@"t"] isEqual:@"call"]) {
            NSString *stage = frame[@"p"][@"stage"];
            if (![stage ?: frame[@"m"] isEqual:question] || ++times != kCases[number].nth) {
                [node answer:frame[@"id"] with:@{}];
                return;
            }
            asked = [frame[@"id"] retain];
            if (meanwhile == kLoad)
                [node command:@"window.loadURL" payload:@{@"windowId": @(kWindow), @"url": other, @"loadId": @2}];
            else if (meanwhile == kStop)
                [node command:@"window.navigation" payload:@{@"windowId": @(kWindow), @"what": @"stop"}];
            else
                [node command:@"window.destroy" payload:@{@"windowId": @(kWindow)}];
        } else if ([frame[@"t"] isEqual:@"res"] && asked) {
            gRan = YES;   // and the host still waits
            [node answer:asked with:@{@"action": @"deny"}];
            [asked release];
            asked = nil;
            gAnswered = YES;
        } else if ([frame[@"n"] isEqual:@"window.didFinishLoad"] && [frame[@"p"][@"url"] isEqual:other]) {
            gLoaded = YES;
        } else if ([frame[@"p"][@"stage"] isEqual:@"responseStarted"]) {
            gStarted++;
        }
    }];

    if ([question rangeOfString:@"."].location == NSNotFound)
        command(app, @"webRequest.setFilters", @{@"stage": question, @"patterns": @[]});
    // spec: electron/upstream/runtime/host/EHWindow.m didReceiveResponse: -- told even so, once
    BOOL response = [question isEqual:@"headersReceived"];
    if (response) command(app, @"webRequest.setFilters", @{@"stage": @"responseStarted", @"patterns": @[]});
    BOOL redirect = strncmp(kCases[number].name, "redirect", 8) == 0;
    BOOL image = strncmp(kCases[number].name, "image", 5) == 0;
    NSString *page = redirect ? [NSString stringWithFormat:@"http://127.0.0.1:%s/redirect", port]
        : writePage(directory, @"page.html", [question isEqual:@"ipc.rendererSync"]
            ? @"window.__electronHostBridge.sendSync('{}')"
            : strcmp(kCases[number].name, "openLink") == 0 ? @"var a = document.createElement('a'); a.target = '_blank';"
                "a.href = 'http://127.0.0.1:9/'; document.body.appendChild(a); a.click()"
            : image ? [NSString stringWithFormat:@"new Image().src = 'http://127.0.0.1:%s/page'", port] : @"");
    // spec: EHWindow.m initWithId: -- a view hosted in another window makes no window of its own; here that other is absent
    command(app, @"window.create", @{@"windowId": @(kWindow),
        @"options": @{@"width": @300, @"height": @200, @"hostedInWindowId": @(kNoWindow)},
        @"creation": @{@"kind": @"browser-window", @"explicit": @{}}});
    command(app, @"window.loadURL", @{@"windowId": @(kWindow), @"url": page, @"loadId": @1});
    if (strcmp(kCases[number].name, "openRequest") == 0) {
        turn(1);
        // platform: Aqua WebKit 9625.2.8.11.9.3 passes a nil request for window.open, which the host returns from
        //           without asking; so the question is reached by a direct call
        @autoreleasepool {
            id<EHEngineView> page = [[app windowWithId:kWindow] page];
            [(id)page webView:(WebView *)[page view] createWebViewWithRequest:
                [NSURLRequest requestWithURL:[NSURL URLWithString:@"http://127.0.0.1:9/"]]];
        }
    }
    for (int i = 0; i < 100 && !gAnswered; i++) turn(0.1);
    turn(1);
    NSString *wanted = meanwhile == kLoad ? @"1 failed -999. 2 finished. " : meanwhile == kStop ? @"1 failed -999. " : nil;
    if (wanted && ![gEnds isEqual:wanted]) {
        printf("window_race %s: the app was told \"%s\", not \"%s\"\n", kCases[number].name, [gEnds UTF8String], [wanted UTF8String]);
        fflush(stdout);
        _exit(7);
    }
    BOOL right = gRan && gAnswered && [[NSApp windows] count] == 0
        && ([app windowWithId:kWindow] == nil) == (meanwhile == kDestroy) && (meanwhile != kLoad || gLoaded) && gStarted == response;
    printf("window_race %s: %s\n", kCases[number].name, right ? "ran the command while it waited"
           : !gAnswered ? "the case did not happen" : "ended in the wrong state");
    fflush(stdout);
    _exit(right ? 0 : 7);
}

int main(int argc, char **argv) {
    leaveNoCrashReport();
    @autoreleasepool {
        if (argc == 5 && strcmp(argv[1], "--case") == 0 && atoi(argv[2]) < kCaseCount)
            return runCase(atoi(argv[2]), argv[3], @(argv[4]));
        if (argc != 3) { fprintf(stderr, "usage: window_race PORT DIR\n"); return 2; }
        // platform: CFFIXED_USER_HOME moves NSHomeDirectory() on 10.9; MallocScribble overwrites freed memory
        setenv("CFFIXED_USER_HOME", argv[2], 1);
        setenv("MallocScribble", "1", 1);
        extern char **environ;
        int failed = 0;
        for (int i = 0; i < kCaseCount; i++) {
            char number[4];
            snprintf(number, sizeof number, "%d", i);
            char *child[] = {argv[0], "--case", number, argv[1], argv[2], NULL};
            pid_t pid;
            int status = 0;
            fflush(stdout);
            int error = posix_spawn(&pid, argv[0], NULL, NULL, child, environ);
            if (error) { printf("window_race: cannot start %s: %s\n", argv[0], strerror(error)); return 2; }
            waitpid(pid, &status, 0);
            if (WIFSIGNALED(status)) printf("window_race %s: signal %d\n", kCases[i].name, WTERMSIG(status));
            else if (WEXITSTATUS(status)) printf("window_race %s: exit %d\n", kCases[i].name, WEXITSTATUS(status));
            failed |= status;
        }
        return failed ? 1 : 0;
    }
}
