// platform: 10.9 x86_64 -- the host's own EHApp and EHChannel; no NSApplication, so no window
// spec: electron/runtime/host/EHApp.m download:decideDestinationWithSuggestedFilename: -- it asks Node where a download
//       goes, and runs the commands Node sends while it waits. A download.cancel among them must not crash the host.
//
//   usage: download_race PORT DIR
//     PORT  slow_server.py's; DIR  a scratch directory, which is also the child's home
//   Each case runs in a child process, with this program playing Node on the channel's other end:
//     decided  the app has its answer first, then cancels: the ordinary order
//     handler  the app cancels in its will-download handler; the cancel arrives, then the answer "cancelled"
//     late     the app cancels just after its handler returns, and the host reads the cancel before the answer
//   Exit 0: every round of every case ended cancelled, at the moment the case names.
#import <objc/runtime.h>
#import <signal.h>
#import <spawn.h>
#import <sys/socket.h>
#import <sys/wait.h>
#import "EHApp.h"

enum { kRounds = 25, kChildSeconds = 30 };

typedef enum { kDecided, kHandler, kLate } Case;
static const char *const kCases[] = {"decided", "handler", "late"};

static Case gCase;
static NSString *gDirectory;
static volatile int32_t gDone;               // download.done events Node has seen
static int gStarted, gInside, gOutside;      // cancels run while the host was deciding, and not
static BOOL gDeciding;

// spec: this machine may be someone's desktop -- the download neither reads nor writes cookies or a cache
@interface NSURLRequest (DownloadRace)
+ (id)race_requestWithURL:(NSURL *)url;
@end
@implementation NSURLRequest (DownloadRace)
+ (id)race_requestWithURL:(NSURL *)url {
    NSMutableURLRequest *request = [[[NSMutableURLRequest alloc] initWithURL:url
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:10] autorelease];
    [request setHTTPShouldHandleCookies:NO];
    return request;
}
@end

@interface RaceApp : EHApp
@end
@implementation RaceApp
- (id)channel:(EHChannel *)channel didReceiveCommand:(NSString *)method payload:(NSDictionary *)payload
        error:(NSString **)error {
    if ([method isEqualToString:@"download.cancel"]) { if (gDeciding) gInside++; else gOutside++; }
    return [super channel:channel didReceiveCommand:method payload:payload error:error];
}
- (void)download:(NSURLDownload *)download decideDestinationWithSuggestedFilename:(NSString *)filename {
    gDeciding = YES;
    [super download:download decideDestinationWithSuggestedFilename:filename];
    gDeciding = NO;
}
- (void)channelDidDisconnect:(EHChannel *)channel {}
@end

// Node: one thread that answers download.willDownload and cancels, in the order the case names.
@interface Node : NSObject {
    FILE *_in;
    int _fd;
    id _asked;   // the id of a download.willDownload not yet answered
}
- (id)initWithFileDescriptor:(int)fd;
- (void)run;
@end
@implementation Node
- (id)initWithFileDescriptor:(int)fd {
    if ((self = [super init])) { _fd = fd; _in = fdopen(dup(fd), "r"); }
    return self;
}
- (void)send:(NSDictionary *)frame {
    NSMutableData *line = [[[NSJSONSerialization dataWithJSONObject:frame options:0 error:NULL] mutableCopy] autorelease];
    [line appendBytes:"\n" length:1];
    if (write(_fd, [line bytes], [line length]) != (ssize_t)[line length]) _exit(5);
}
- (void)cancel:(id)downloadId {
    [self send:@{@"t": @"cmd", @"m": @"download.cancel", @"p": @{@"downloadId": downloadId}}];
}
- (void)answer:(NSDictionary *)decision {
    [self send:@{@"t": @"res", @"id": _asked, @"ok": @YES, @"r": decision}];
    [_asked release];
    _asked = nil;
}
- (void)frame:(NSDictionary *)frame {
    NSDictionary *payload = frame[@"p"];
    NSDictionary *place = @{@"savePath":
        [gDirectory stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.bin", payload[@"downloadId"]]]};
    if ([frame[@"m"] isEqual:@"download.willDownload"]) {
        _asked = [frame[@"id"] retain];
        if (gCase == kDecided) [self answer:place]; else [self cancel:payload[@"downloadId"]];
    } else if ([frame[@"n"] isEqual:@"download.updated"]) {
        // the host reports the path once it has the answer, before any bytes: so one cancel for each download
        if (gCase == kDecided && [payload[@"savePath"] length] && [payload[@"receivedBytes"] intValue] == 0
            && [payload[@"state"] isEqual:@"progressing"])
            [self cancel:payload[@"downloadId"]];
    } else if ([frame[@"n"] isEqual:@"download.done"]) {
        // the host has run the cancel and is still waiting for its answer
        if (_asked) [self answer:gCase == kLate ? place : @{@"cancelled": @YES}];
        if (![payload[@"state"] isEqual:@"cancelled"]) _exit(6);
        OSAtomicIncrement32Barrier(&gDone);
    }
}
- (void)run {
    char *line = NULL;
    size_t size = 0;
    ssize_t length;
    while ((length = getline(&line, &size, _in)) > 0) {
        @autoreleasepool {
            [self frame:[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:(NSUInteger)length]
                                                        options:0 error:NULL]];
        }
    }
}
@end

static int runCase(const char *port) {
    signal(SIGPIPE, SIG_IGN);
    alarm(kChildSeconds);
    method_exchangeImplementations(class_getClassMethod([NSURLRequest class], @selector(requestWithURL:)),
                                   class_getClassMethod([NSURLRequest class], @selector(race_requestWithURL:)));
    [NSURLCache setSharedURLCache:[[[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:0
        diskPath:[gDirectory stringByAppendingPathComponent:@"cache"]] autorelease]];
    int ends[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, ends) != 0) { perror("download_race: socketpair"); return 2; }
    RaceApp *app = [[RaceApp alloc] init];
    [app attachChannelWithFileDescriptor:ends[0]];
    Node *node = [[Node alloc] initWithFileDescriptor:ends[1]];
    [NSThread detachNewThreadSelector:@selector(run) toTarget:node withObject:nil];

    NSDictionary *start = @{@"url": [NSString stringWithFormat:@"http://127.0.0.1:%s/slow.bin", port]};
    while (gDone < kRounds) {
        @autoreleasepool {
            if (gStarted == gDone) {
                gStarted++;
                NSString *error = nil;
                [app channel:[app channel] didReceiveCommand:@"download.start" payload:start error:&error];
            }
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
        }
    }
    @autoreleasepool { CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.2, false); }   // whatever the last one left behind
    printf("download_race %s: %d rounds, %d cancelled while deciding, %d after\n", kCases[gCase], gDone, gInside, gOutside);
    fflush(stdout);
    // a case that cancelled at another moment than the one it names has tested nothing
    _exit((gCase == kDecided ? gOutside : gInside) == kRounds ? 0 : 7);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 5 && strcmp(argv[1], "--case") == 0) {
            gCase = (Case)atoi(argv[2]);
            gDirectory = [@(argv[4]) retain];
            return runCase(argv[3]);
        }
        if (argc != 3) { fprintf(stderr, "usage: download_race PORT DIR\n"); return 2; }
        // platform: CFFIXED_USER_HOME moves NSHomeDirectory() on 10.9, so nothing can land in the user's ~/Downloads;
        //       MallocScribble overwrites freed memory, so using a freed download crashes every time
        setenv("CFFIXED_USER_HOME", argv[2], 1);
        setenv("MallocScribble", "1", 1);
        extern char **environ;
        int failed = 0;
        for (int i = kDecided; i <= kLate; i++) {
            char number[4];
            snprintf(number, sizeof number, "%d", i);
            char *child[] = {argv[0], "--case", number, argv[1], argv[2], NULL};
            pid_t pid;
            int status = 0;
            fflush(stdout);
            int error = posix_spawn(&pid, argv[0], NULL, NULL, child, environ);
            if (error) { printf("download_race %s: cannot start %s: %s\n", kCases[i], argv[0], strerror(error)); return 2; }
            waitpid(pid, &status, 0);
            if (WIFSIGNALED(status)) printf("download_race %s: signal %d\n", kCases[i], WTERMSIG(status));
            else if (WEXITSTATUS(status)) printf("download_race %s: exit %d\n", kCases[i], WEXITSTATUS(status));
            failed |= status;
        }
        return failed ? 1 : 0;
    }
}
