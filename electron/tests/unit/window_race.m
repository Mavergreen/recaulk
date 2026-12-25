// platform: 10.9 x86_64 -- the host's own EHApp, EHWindow and EHChannel; the page is a view in no window
// spec: electron/runtime/host/EHWindow.m -- inside these WebKit callbacks the host asks Node, and runs the commands
//       Node sends while it waits. A window.destroy among them must not crash the host.
//
//   usage: window_race DIR
//     DIR  a scratch directory, which is also the child's home
//   Each case runs in a child process that loads one local page and destroys its window while the host waits:
//     beforeRequest, beforeSendHeaders, headersReceived  webRequest listeners, about the page itself
//     rendererSync                                       the page's ipcRenderer.sendSync
//     openRequest                                        window.open
//   Exit 0: in every case the host asked, destroyed the window before it had its answer, and lived for a second after.
#import <objc/runtime.h>
#import <signal.h>
#import <spawn.h>
#import <sys/socket.h>
#import <sys/wait.h>
#import "EHApp.h"
#import "EHWindow.h"
#import "fake_node.h"

enum { kChildSeconds = 30, kWindow = 7, kNoWindow = 99 };
static NSString *const kCases[] = {@"beforeRequest", @"beforeSendHeaders", @"headersReceived", @"rendererSync", @"openRequest"};
enum { kCaseCount = sizeof kCases / sizeof kCases[0] };

static volatile BOOL gDestroyed, gAnswered;

@interface WebPreferences (WindowRace)
+ (WebPreferences *)standardPreferences;
- (void)setAutosaves:(BOOL)autosaves;
- (void)setPrivateBrowsingEnabled:(BOOL)enabled;
@end
@interface EHWindow (WindowRace)
- (WebView *)webView:(WebView *)sender createWebViewWithRequest:(NSURLRequest *)request;
@end

@interface RaceApp : EHApp
@end
@implementation RaceApp
- (void)channelDidDisconnect:(EHChannel *)channel {}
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
        NSString *error = nil;
        [app channel:[app channel] didReceiveCommand:method payload:payload error:&error];
    }
}

static void turn(NSTimeInterval seconds) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([end timeIntervalSinceNow] > 0) @autoreleasepool { CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false); }
}

static int runCase(NSString *name, NSString *directory) {
    signal(SIGPIPE, SIG_IGN);
    alarm(kChildSeconds);
    [NSURLCache setSharedURLCache:[[[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:0
        diskPath:[directory stringByAppendingPathComponent:@"cache"]] autorelease]];
    method_exchangeImplementations(class_getInstanceMethod([NSWorkspace class], @selector(openURL:)),
                                   class_getInstanceMethod([NSWorkspace class], @selector(race_openURL:)));
    [[NSApplication sharedApplication] setActivationPolicy:NSApplicationActivationPolicyProhibited];
    // platform: WebKit's standard preferences save themselves to the user's defaults unless told not to
    [[WebPreferences standardPreferences] setAutosaves:NO];
    [[WebPreferences standardPreferences] setPrivateBrowsingEnabled:YES];

    int ends[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, ends) != 0) { perror("window_race: socketpair"); return 2; }
    RaceApp *app = [[RaceApp alloc] init];
    [NSApp setDelegate:app];
    [app attachChannelWithFileDescriptor:ends[0]];
    __block id asked = nil;
    [FakeNode nodeWithFileDescriptor:ends[1] handler:^(FakeNode *node, NSDictionary *frame) {
        if ([frame[@"t"] isEqual:@"call"]) {
            asked = [frame[@"id"] retain];
            [node command:@"window.destroy" payload:@{@"windowId": @(kWindow)}];
        } else if ([frame[@"t"] isEqual:@"res"] && asked) {
            gDestroyed = YES;   // the host has run it, and still waits
            [node answer:asked with:@{@"action": @"deny"}];
            asked = nil;
            gAnswered = YES;
        }
    }];

    BOOL listens = ![name isEqual:@"rendererSync"] && ![name isEqual:@"openRequest"];
    if (listens) command(app, @"webRequest.setFilters", @{@"stage": name, @"patterns": @[]});
    NSString *page = [directory stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"html"]];
    [[NSString stringWithFormat:@"<html><body><script>%@</script></body></html>",
        [name isEqual:@"rendererSync"] ? @"window.__electronHostBridge.sendSync('{}')" : @""]
        writeToFile:page atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    // spec: EHWindow.m initWithId: -- a view hosted in another window makes no window of its own; here that other is absent
    command(app, @"window.create", @{@"windowId": @(kWindow),
        @"options": @{@"width": @300, @"height": @200, @"hostedInWindowId": @(kNoWindow)}});
    command(app, @"window.loadURL", @{@"windowId": @(kWindow), @"url": [[NSURL fileURLWithPath:page] absoluteString]});
    if ([name isEqual:@"openRequest"]) {
        turn(1);
        // platform: Aqua WebKit 9625.2.8.11.9.3 passes a nil request for window.open, which the host returns from
        //           without asking; so the question is reached by a direct call
        @autoreleasepool {
            EHWindow *window = [app windowWithId:kWindow];
            [window webView:[window webView] createWebViewWithRequest:
                [NSURLRequest requestWithURL:[NSURL URLWithString:@"http://127.0.0.1:9/"]]];
        }
    }
    for (int i = 0; i < 100 && !gAnswered; i++) turn(0.1);
    turn(1);
    BOOL right = gDestroyed && gAnswered && ![app windowWithId:kWindow] && [[NSApp windows] count] == 0;
    printf("window_race %s: %s\n", [name UTF8String], right ? "destroyed while the host waited" : "the case did not happen");
    fflush(stdout);
    _exit(right ? 0 : 7);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 4 && strcmp(argv[1], "--case") == 0) return runCase(kCases[atoi(argv[2])], @(argv[3]));
        if (argc != 2) { fprintf(stderr, "usage: window_race DIR\n"); return 2; }
        // platform: CFFIXED_USER_HOME moves NSHomeDirectory() on 10.9; MallocScribble overwrites freed memory
        setenv("CFFIXED_USER_HOME", argv[1], 1);
        setenv("MallocScribble", "1", 1);
        extern char **environ;
        int failed = 0;
        for (int i = 0; i < kCaseCount; i++) {
            char number[4];
            snprintf(number, sizeof number, "%d", i);
            char *child[] = {argv[0], "--case", number, argv[1], NULL};
            pid_t pid;
            int status = 0;
            fflush(stdout);
            int error = posix_spawn(&pid, argv[0], NULL, NULL, child, environ);
            if (error) { printf("window_race: cannot start %s: %s\n", argv[0], strerror(error)); return 2; }
            waitpid(pid, &status, 0);
            if (WIFSIGNALED(status)) printf("window_race %s: signal %d\n", [kCases[i] UTF8String], WTERMSIG(status));
            failed |= status;
        }
        return failed ? 1 : 0;
    }
}
