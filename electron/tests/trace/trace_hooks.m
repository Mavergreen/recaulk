// platform: 10.9 x86_64; Foundation only, so it opens no window and needs no window server
// spec: electron/tests/trace/trace_hooks.py -- a stand-in for the Electron host, whose traffic is known, to run
//       libelectron-trace.dylib in
//   usage: trace-hooks talk|crash DIR
//          talk exchanges bytes with a forked peer over the first socketpair, as the host does with Node, and with
//          its stub page; DIR gets peer.read and peer.wrote, the bytes the peer itself saw. crash does the same and
//          then dies of a null pointer in crashHere. Built with -DBRIDGE=NoBridge it defines no class EHBridge.
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

#ifndef BRIDGE
#define BRIDGE EHBridge
#endif
enum { LARGE = 300000 };

static void need(BOOL held, const char *what) {
    if (held) return;
    fprintf(stderr, "trace-hooks: %s\n", what);
    exit(3);
}

@interface BRIDGE : NSObject
@end
@implementation BRIDGE
- (void)send:(NSString *)text { (void)text; }
- (void)log:(NSString *)text { (void)text; }
- (void)preloadFailed:(NSString *)text { (void)text; }
- (NSString *)sendSync:(NSString *)text {
    // spec: electron/runtime/host/EHWindow.m -- a page may close its window, and free its bridge, from inside a call
    if ([text isEqualToString:@"free me"]) [self release];
    return [text isEqualToString:@"nil"] ? nil : [@"re: " stringByAppendingString:text];
}
@end

@interface WebView : NSObject
@end
@implementation WebView
- (NSString *)stringByEvaluatingJavaScriptFromString:(NSString *)script { return script; }
@end

static void writeAll(int fd, const char *bytes, size_t length) {
    while (length > 0) {
        ssize_t n = write(fd, bytes, length);
        need(n > 0, "a write failed");
        bytes += n;
        length -= (size_t)n;
    }
}

// Reads all of FD into a new file NAME in the current directory, until its end or MOST bytes.
static void drain(int fd, const char *name, size_t most) {
    char bytes[4096];
    int file = open(name, O_WRONLY | O_CREAT | O_EXCL, 0644);
    need(file >= 0, name);
    while (most > 0) {
        ssize_t n = read(fd, bytes, most < sizeof bytes ? most : sizeof bytes);
        need(n >= 0, "a read failed");
        if (n == 0) break;
        writeAll(file, bytes, (size_t)n);
        most -= (size_t)n;
    }
    close(file);
}

static void peer(int fd) {
    static char bytes[LARGE];
    for (size_t i = 0; i < sizeof bytes; i++) bytes[i] = (char)(i * 7 % 251);
    int file = open("peer.wrote", O_WRONLY | O_CREAT | O_EXCL, 0644);
    need(file >= 0, "peer.wrote");
    writeAll(file, bytes, sizeof bytes);
    close(file);
    drain(fd, "peer.read", LARGE + 5);
    writeAll(fd, bytes, sizeof bytes);
    _exit(0);
}

static void talkToPeer(void) {
    int node[2], other[2], status;
    static char bytes[LARGE];
    for (size_t i = 0; i < sizeof bytes; i++) bytes[i] = (char)(i * 11 % 253);
    need(socketpair(AF_UNIX, SOCK_STREAM, 0, node) == 0, "no first socketpair");
    pid_t child = fork();
    need(child >= 0, "no fork");
    if (child == 0) {
        close(node[0]);
        peer(node[1]);
    }
    close(node[1]);
    // neither end of a later pair is Node's
    need(socketpair(AF_UNIX, SOCK_STREAM, 0, other) == 0, "no second socketpair");
    writeAll(other[0], "other", 5);
    need(read(other[1], bytes, 5) == 5, "the second socketpair lost bytes");
    bytes[0] = 'x';
    writeAll(node[0], bytes, sizeof bytes);
    // the host's code calls read and write itself; Foundation's calls are another image's
    NSFileHandle *handle = [[NSFileHandle alloc] initWithFileDescriptor:node[0] closeOnDealloc:NO];
    [handle writeData:[NSData dataWithBytes:"tail\n" length:5]];
    need([[handle readDataOfLength:1000] length] == 1000, "Foundation read too little");
    drain(node[0], "host.read", LARGE);
    [handle release];
    need(waitpid(child, &status, 0) == child && status == 0, "the peer failed");

    // the number the host's socket had is another file's once it is closed
    int reused = node[0];
    close(node[0]);
    need(dup2(other[0], reused) == reused, "the descriptor was not reused");
    writeAll(reused, "reused", 6);
    need(read(other[1], bytes, 6) == 6, "the reused descriptor lost bytes");
    writeAll(other[1], "answer", 6);
    need(read(reused, bytes, 6) == 6, "the reused descriptor lost bytes");
}

static void talkToPage(void) {
    [[NSNotificationCenter defaultCenter] postNotificationName:@"NSApplicationWillFinishLaunchingNotification" object:nil];
    BRIDGE *first = [BRIDGE new], *second = [BRIDGE new];
    WebView *view = [WebView new];
    [first send:@"a \"quoted\" \\ caf\u00e9\n"];
    [second log:@"logged"];
    [first preloadFailed:@"no preload"];
    need([[first sendSync:@"ask"] isEqualToString:@"re: ask"], "sendSync: lost its answer");
    need([first sendSync:@"nil"] == nil, "sendSync: answered nil with something");
    need([[view stringByEvaluatingJavaScriptFromString:@"1 + 1"] isEqualToString:@"1 + 1"], "the script lost its answer");
    need([[second sendSync:@"free me"] isEqualToString:@"re: free me"], "a freed bridge lost its answer");
    [first send:(NSString *)@7];
    [first send:nil];
}

__attribute__((noinline)) static void crashHere(volatile int *nowhere) {
    *nowhere = 1;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        need(argc == 3 && chdir(argv[2]) == 0, "usage: trace-hooks talk|crash DIR");
        alarm(60);
        talkToPeer();
        talkToPage();
        if (strcmp(argv[1], "crash") == 0) crashHere(NULL);
    }
    return 0;
}
