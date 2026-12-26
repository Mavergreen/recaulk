// platform: 10.9 x86_64 -- the host's own EHApp and EHChildMainProcess; no NSApplication, so no window
// spec: electron/runtime/host/EHApp.m download:decideDestinationWithSuggestedFilename: -- it asks Node where a download
//       goes, and runs the commands Node sends while it waits. A download.cancel or download.pause among them must
//       not crash the host.
//
//   usage: download_race PORT DIR
//     PORT  slow_server.py's; DIR  a scratch directory, which is also the child's home
//   Each case runs in a child process, with this program playing Node on the channel's other end:
//     decided  the app has its answer first, then cancels: the ordinary order
//     handler  the app cancels in its will-download handler; the cancel arrives, then the answer "cancelled"
//     late     the app cancels just after its handler returns, and the host reads the cancel before the answer
//     paused   the app pauses in its will-download handler, then chooses a path
//   Exit 0: every round of every case ended cancelled or paused, at the moment the case names.
#import <fcntl.h>
#import <limits.h>
#import <objc/runtime.h>
#import <signal.h>
#import <spawn.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/wait.h>
#import "EHApp.h"
#import "EHChildMainProcess.h"
#import "fake_node.h"

enum { kRounds = 25, kChildSeconds = 30 };

typedef enum { kDecided, kHandler, kLate, kPaused } Case;
static const char *const kCases[] = {"decided", "handler", "late", "paused"};

static Case gCase;
static NSString *gDirectory;
static volatile int32_t gDone;               // downloads Node has seen cancelled or paused
static int gStarted, gInside, gOutside;      // cancels and pauses run while the host was deciding, and not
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
- (void)mainProcess:(id<EHMainProcess>)process didReceiveCommand:(NSString *)method payload:(NSDictionary *)payload
              reply:(EHReply)reply {
    if ([method isEqualToString:@"download.cancel"] || [method isEqualToString:@"download.pause"]) {
        if (gDeciding) gInside++; else gOutside++;
    }
    [super mainProcess:process didReceiveCommand:method payload:payload reply:reply];
}
- (void)download:(NSURLDownload *)download decideDestinationWithSuggestedFilename:(NSString *)filename {
    gDeciding = YES;
    [super download:download decideDestinationWithSuggestedFilename:filename];
    gDeciding = NO;
}
- (void)mainProcess:(id<EHMainProcess>)process didExitWithStatus:(int)status {}
@end

// platform: CFNetwork on 10.9 opens a temporary file for a download cancelled before it had a destination, and neither
//       closes nor removes it. So those are what this process still has open, directly in the user's temporary directory,
//       that did not exist when it started. A child killed by the alarm or by a crash never gets here, and
//       leaves its temporary files behind.
static time_t gBegun;
static _Noreturn void leave(int status) {
    char directory[PATH_MAX], real[PATH_MAX], path[PATH_MAX];
    if (confstr(_CS_DARWIN_USER_TEMP_DIR, directory, sizeof directory) && realpath(directory, real)) {
        size_t length = strlen(real);
        for (int fd = 3; fd < getdtablesize(); fd++) {
            struct stat file;
            if (fstat(fd, &file) == 0 && S_ISREG(file.st_mode) && file.st_birthtimespec.tv_sec >= gBegun
                && fcntl(fd, F_GETPATH, path) == 0 && strncmp(path, real, length) == 0 && path[length] == '/'
                && !strchr(path + length + 1, '/'))
                unlink(path);
        }
    }
    _exit(status);
}

// Node's side: answers download.willDownload and cancels or pauses, in the order the case names.
static void nodeReceived(FakeNode *node, NSDictionary *frame) {
    static id asked, path;   // a download.willDownload not yet answered, and the path the app chose for it
    NSDictionary *payload = frame[@"p"];
    NSDictionary *which = @{@"downloadId": payload[@"downloadId"] ?: @0};
    BOOL stopped = NO;       // the host has run the command, and is still waiting for its answer unless kDecided
    if ([frame[@"m"] isEqual:@"download.willDownload"]) {
        [path release];
        path = [[gDirectory stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@.bin", payload[@"downloadId"]]] retain];
        if (gCase == kDecided) { [node answer:frame[@"id"] with:@{@"savePath": path}]; return; }
        asked = [frame[@"id"] retain];
        [node command:gCase == kPaused ? @"download.pause" : @"download.cancel" payload:which];
    } else if ([frame[@"n"] isEqual:@"download.updated"]) {
        // the host reports the path once it has the answer, before any bytes: so one cancel for each download
        if (gCase == kDecided && [payload[@"savePath"] length] && [payload[@"receivedBytes"] intValue] == 0
            && [payload[@"state"] isEqual:@"progressing"])
            [node command:@"download.cancel" payload:which];
    } else if ([frame[@"n"] isEqual:@"download.done"]) {
        if (gCase == kPaused || ![payload[@"state"] isEqual:@"cancelled"]) {
            printf("download_race %s: a download ended %s: %s\n", kCases[gCase], [payload[@"state"] UTF8String],
                   [payload[@"error"] UTF8String] ?: "");
            fflush(stdout);
            leave(6);
        }
        stopped = YES;
    } else if (gCase == kPaused && [frame[@"t"] isEqual:@"res"]) {
        if (![frame[@"r"][@"paused"] boolValue]) {
            printf("download_race paused: the host did not pause\n");
            fflush(stdout);
            leave(6);
        }
        stopped = YES;
    }
    if (!stopped) return;
    if (asked) {
        [node answer:asked with:gCase == kHandler ? @{@"cancelled": @YES} : @{@"savePath": path}];
        [asked release];
        asked = nil;
    }
    OSAtomicIncrement32Barrier(&gDone);
}

static int runCase(const char *port) {
    signal(SIGPIPE, SIG_IGN);
    alarm(kChildSeconds);
    gBegun = time(NULL);
    method_exchangeImplementations(class_getClassMethod([NSURLRequest class], @selector(requestWithURL:)),
                                   class_getClassMethod([NSURLRequest class], @selector(race_requestWithURL:)));
    [NSURLCache setSharedURLCache:[[[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:0
        diskPath:[gDirectory stringByAppendingPathComponent:@"cache"]] autorelease]];
    int ends[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, ends) != 0) { perror("download_race: socketpair"); return 2; }
    RaceApp *app = [[RaceApp alloc] init];
    EHChildMainProcess *process = [[EHChildMainProcess alloc] initWithFileDescriptor:ends[0]];
    [process setDelegate:app];
    [app setMainProcess:process];
    [process startWithEntry:nil environment:nil error:NULL];
    [FakeNode nodeWithFileDescriptor:ends[1] handler:^(FakeNode *node, NSDictionary *frame) { nodeReceived(node, frame); }];

    NSDictionary *start = @{@"url": [NSString stringWithFormat:@"http://127.0.0.1:%s/slow.bin", port]};
    while (gDone < kRounds) {
        @autoreleasepool {
            if (gStarted == gDone) {
                gStarted++;
                [app mainProcess:process didReceiveCommand:@"download.start" payload:start
                           reply:^(id result, NSString *error) {}];
            }
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
        }
    }
    @autoreleasepool { CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.2, false); }   // whatever the last one left behind
    printf("download_race %s: %d rounds, %d stopped while deciding, %d after\n", kCases[gCase], gDone, gInside, gOutside);
    fflush(stdout);
    // a case that cancelled at another moment than the one it names has tested nothing
    leave((gCase == kDecided ? gOutside : gInside) == kRounds ? 0 : 7);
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
        //       MallocScribble overwrites freed memory, so using a freed download is likely to crash: it did in every
        //       run made without the fix
        setenv("CFFIXED_USER_HOME", argv[2], 1);
        setenv("MallocScribble", "1", 1);
        extern char **environ;
        int failed = 0;
        for (int i = kDecided; i <= kPaused; i++) {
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
