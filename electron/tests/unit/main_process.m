// platform: 10.9 x86_64 -- Foundation only: no window, no page, no NSApplication
// spec: electron/runtime/host/EHMainProcess.h -- what the host may count on from a main process, and that
//       EHChildMainProcess puts on fd 3 the bytes the upstream host does
//
//   usage: main_process DIR
//     DIR  a scratch directory
//   This program is both the host and, on the other end of a socketpair, Node. Exit 0: every case passed.
#import <fcntl.h>
#import <objc/runtime.h>
#import <poll.h>
#import <signal.h>
#import <sys/resource.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import "EHEnvironment.h"
#import "EHChildMainProcess.h"
#import "EHEngine.h"
#import "EHIPCPayload+Wire.h"
#import "outside.h"

// spec: CMakeLists.txt -- electron/upstream's EHChannel, compiled under these names
#define EHChannel UpstreamChannel
#define EHChannelDelegate UpstreamChannelDelegate
#import "../../upstream/runtime/host/EHChannel.h"
#import "faults.h"
#undef EHChannel
#undef EHChannelDelegate

extern char **environ;

static const char *gCase;
static NSString *gDirectory;
static int gFailures;
#define CHECK(condition, ...) do { if (!(condition)) { \
    gFailures++; \
    printf("%s: line %d: %s: %s\n", gCase, __LINE__, #condition, [[NSString stringWithFormat:@"" __VA_ARGS__] UTF8String]); \
} } while (0)

#pragma mark - Node's end

// One line from Node's end, without its newline; nil at end of file, or when none comes in time.
static NSString *readLine(int fd, NSTimeInterval seconds) {
    NSMutableData *line = [NSMutableData data];
    for (;;) {
        struct pollfd ready = {fd, POLLIN, 0};
        char c;
        if (poll(&ready, 1, (int)(seconds * 1000)) != 1 || read(fd, &c, 1) != 1) return nil;
        if (c == '\n') return [[[NSString alloc] initWithData:line encoding:NSUTF8StringEncoding] autorelease];
        [line appendBytes:&c length:1];
    }
}
static BOOL atEndOfFile(int fd) {
    struct pollfd ready = {fd, POLLIN, 0};
    char c;
    return poll(&ready, 1, 5000) == 1 && read(fd, &c, 1) == 0;
}
static void sendLine(int fd, NSString *line) {
    NSData *data = [[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    if (write(fd, [data bytes], [data length]) != (ssize_t)[data length]) perror("main_process: write");
}
static id decode(NSString *json) {
    NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
}
static void onThread(dispatch_block_t work) {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{ @autoreleasepool { work(); } });
}
static void turn(NSTimeInterval seconds, BOOL (^done)(void)) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!(done && done()) && [end timeIntervalSinceNow] > 0)
        @autoreleasepool { CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false); }
}

// The next line the host writes, when it has to run the run loop to write it. How soon it does is up to the reader thread.
static NSString *answerLine(int fd) {
    turn(5, ^BOOL { struct pollfd ready = {fd, POLLIN, 0}; return poll(&ready, 1, 0) == 1; });
    return readLine(fd, 0);
}

#pragma mark - The host's end

@interface Host : NSObject <EHMainProcessDelegate, UpstreamChannelDelegate> {
@public
    id (^answer)(NSString *method, NSDictionary *payload, NSString **error);   // both kinds of host answer with it
    EHReply pending;          // instead, when there is no answer block
    int commands, exits, status;
    NSInteger view;
    EHIPCPayload *message;
    EHFrameRef *frame;
}
@end
@implementation Host
- (void)mainProcess:(id<EHMainProcess>)process didReceiveCommand:(NSString *)method payload:(NSDictionary *)payload
              reply:(EHReply)reply {
    commands++;
    if (!answer) { pending = [reply copy]; return; }
    NSString *error = nil;
    id result = answer(method, payload, &error);
    reply(result, error);
}
- (void)mainProcess:(id<EHMainProcess>)process deliverMessage:(EHIPCPayload *)m toView:(NSInteger)viewId
              frame:(EHFrameRef *)f {
    message = [m retain];
    view = viewId;
    frame = [f retain];
}
- (void)mainProcess:(id<EHMainProcess>)process didExitWithStatus:(int)s { exits++; status = s; }
- (id)channel:(UpstreamChannel *)channel didReceiveCommand:(NSString *)method payload:(NSDictionary *)payload
        error:(NSString **)error {
    return answer(method, payload, error);
}
- (void)channelDidDisconnect:(UpstreamChannel *)channel {}
@end

typedef struct { EHChildMainProcess *process; Host *host; int node; } Pair;
static int socketTo(int *node) {
    int ends[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, ends) != 0) { perror("main_process: socketpair"); exit(2); }
    *node = ends[1];
    return ends[0];
}
static Pair start(void) {
    Pair p;
    p.process = [[EHChildMainProcess alloc] initWithFileDescriptor:socketTo(&p.node)];
    p.host = [[Host alloc] init];
    [p.process setDelegate:p.host];
    NSError *error = nil;
    CHECK([p.process startWithEntry:nil values:nil error:&error], @"%@", error);
    return p;
}
static UpstreamChannel *startUpstream(int *node, Host *host) {
    UpstreamChannel *channel = [[UpstreamChannel alloc] initWithFileDescriptor:socketTo(node)];
    [channel setDelegate:host];
    [channel start];
    return channel;
}
static EHFrameRef *frameOfView(NSInteger viewId) {
    return [EHFrameRef frameWithViewId:viewId documentId:nil frameId:nil isMainFrame:NO url:nil origin:nil
                                 world:EHWorldPage attributed:NO];
}
static EHFrameRef *frameNamed(NSInteger viewId, NSString *documentId, NSString *frameId, EHWorld world, NSString *url) {
    return [EHFrameRef frameWithViewId:viewId documentId:documentId frameId:frameId isMainFrame:YES url:url origin:nil
                                 world:world attributed:YES];
}

// Messages as renderer.js writes them, with values an encoder could change
static NSArray *messages(void) {
    return @[
        @"{\"channel\":\"a\",\"args\":[]}",
        @"{\"channel\":\"b\",\"args\":[1,1.5,-0.1,1e21,12345678901234567890,true,null,\"\"],\"mode\":\"invoke\",\"requestId\":7}",
        @"{\"channel\":\"c/d\",\"args\":[{\"x\":{\"y\":[[],{}]}},\"\\u2028\\u0000\\ud83d\\ude00 \\u00e9 / \\\" \\\\\"]}",
        @"{\"windowId\":99,\"channel\":\"it names another window\"}",
        @"{}",
    ];
}
// What electron/upstream/runtime/host/EHWindow.m's bridge makes of a message
static NSDictionary *upstreamMessage(NSString *json, NSInteger windowId) {
    NSMutableDictionary *message = [NSMutableDictionary dictionaryWithDictionary:decode(json)];
    message[@"windowId"] = @(windowId);
    return message;
}

#pragma mark - Cases

static void emit_bytes(void) {
    Pair p = start();
    int upstreamNode;
    UpstreamChannel *upstream = startUpstream(&upstreamNode, nil);
    for (NSString *json in messages()) {
        [p.process emit:@"window.resize" payload:decode(json)];
        [upstream emit:@"window.resize" payload:decode(json)];
        NSString *line = readLine(p.node, 2), *want = readLine(upstreamNode, 2);
        CHECK(want && [line isEqual:want], @"%@ is not %@", line, want);
    }
    [p.process emit:@"app.ready" payload:nil];
    [upstream emit:@"app.ready" payload:nil];
    NSString *line = readLine(p.node, 2), *want = readLine(upstreamNode, 2);
    CHECK(want && [line isEqual:want], @"%@ is not %@", line, want);
}

static void message_bytes(void) {
    Pair p = start();
    int upstreamNode;
    UpstreamChannel *upstream = startUpstream(&upstreamNode, nil);
    for (NSString *json in messages()) {
        [p.process sendMessage:[EHIPCPayload payloadWithWire:json] from:frameOfView(3)];
        [upstream emit:@"ipc.rendererAsync" payload:upstreamMessage(json, 3)];
        NSString *line = readLine(p.node, 2), *want = readLine(upstreamNode, 2);
        CHECK(want && [line isEqual:want], @"%@ is not %@", line, want);

        [p.process sendSyncMessage:[EHIPCPayload payloadWithWire:json] from:frameOfView(3) timeout:0.01
                             reply:^(EHIPCPayload *reply) {}];
        [upstream callSync:@"ipc.rendererSync" payload:upstreamMessage(json, 3) timeout:0.01];
        line = readLine(p.node, 2); want = readLine(upstreamNode, 2);
        CHECK(want && [line isEqual:want], @"%@ is not %@", line, want);
    }
}

// Not only the frames the host starts: its answers to commands are the same bytes too.
static void answer_bytes(void) {
    Pair p = start();
    int upstreamNode;
    Host *upstreamHost = [[Host alloc] init];
    startUpstream(&upstreamNode, upstreamHost);
    p.host->answer = upstreamHost->answer = [^id(NSString *method, NSDictionary *payload, NSString **error) {
        if ([method isEqual:@"fail"]) { *error = @"no"; return nil; }
        if ([method isEqual:@"fail with a result"]) { *error = @"no"; return @1; }
        return [method isEqual:@"nothing"] ? nil : payload;
    } copy];
    for (NSString *command in @[
        @"{\"t\":\"cmd\",\"id\":1,\"m\":\"echo\",\"p\":{\"a\":[1,\"/\",null],\"b\":0.1}}",
        @"{\"t\":\"cmd\",\"id\":\"two\",\"m\":\"echo\",\"p\":5}",
        @"{\"t\":\"cmd\",\"id\":3,\"m\":\"nothing\"}",
        @"{\"t\":\"cmd\",\"id\":4,\"m\":\"fail\"}",
        @"{\"t\":\"cmd\",\"id\":5,\"m\":\"fail with a result\"}",
        @"{\"t\":\"cmd\",\"m\":\"echo\"}\n{\"t\":\"cmd\",\"m\":\"fail\"}\n{\"t\":\"cmd\",\"id\":6,\"m\":\"echo\"}"]) {
        sendLine(p.node, command);
        sendLine(upstreamNode, command);
        NSString *line = answerLine(p.node), *want = answerLine(upstreamNode);
        CHECK(want && [line isEqual:want], @"%@ is not %@", line, want);
        CHECK(!readLine(p.node, 0.02) && !readLine(upstreamNode, 0.02), @"more than one answer to %@", command);
    }
}

static void sync_message_reply(void) {
    Pair p = start();
    __block int calls = 0;
    __block NSString *wire = nil;
    void (^reply)(EHIPCPayload *) = ^(EHIPCPayload *payload) { calls++; wire = [[payload wire] retain]; };
    EHIPCPayload *message = [EHIPCPayload payloadWithWire:messages()[0]];
    onThread(^{
        id callId = decode(readLine(p.node, 5))[@"id"];
        sendLine(p.node, [NSString stringWithFormat:@"{\"t\":\"res\",\"id\":%@,\"ok\":true,\"r\":5}", callId]);
    });
    [p.process sendSyncMessage:message from:frameOfView(3) timeout:5 reply:reply];
    CHECK(calls == 1, @"%d", calls);
    CHECK([wire isEqual:@"{\"value\":5}"], @"%@", wire);

    [p.process sendSyncMessage:message from:frameOfView(3) timeout:0.05 reply:reply];
    CHECK(calls == 2, @"%d", calls);
    CHECK([wire isEqual:@"{\"value\":null}"], @"%@", wire);
    turn(0.1, nil);
    CHECK(calls == 2, @"%d", calls);
}

// spec: electron/runtime/host/EHChildMainProcess.h messageLimit, electron/runtime/js/channel.js limit
static void message_too_long(void) {
    Pair p = start();
    CHECK([p.process messageLimit] == 1 << 28);
    EHIPCPayload *message = [EHIPCPayload payloadWithWire:@"{\"channel\":\"c\"}"];
    __block NSString *wire = nil;
    void (^reply)(EHIPCPayload *) = ^(EHIPCPayload *payload) { wire = [[payload wire] retain]; };
    [p.process setMessageLimit:15];
    [p.process sendMessage:message from:frameOfView(3)];
    [p.process sendSyncMessage:message from:frameOfView(3) timeout:0.05 reply:reply];
    CHECK([wire isEqual:@"{\"error\":\"the message is too long\"}"], @"%@", wire);
    CHECK(!readLine(p.node, 0.1));
    [p.process setMessageLimit:16];
    [p.process sendMessage:message from:frameOfView(3)];
    CHECK(readLine(p.node, 2));

    // The app's answer: an error of its own is as it was, one that can't cross says so
    for (int refused = 0; refused < 2; refused++) {
        onThread(^{
            id callId = decode(readLine(p.node, 5))[@"id"];
            sendLine(p.node, [NSString stringWithFormat:@"{\"t\":\"res\",\"id\":%@,\"ok\":false,%@\"e\":\"why\"}", callId,
                              refused ? @"\"refused\":true," : @""]);
        });
        [p.process sendSyncMessage:message from:frameOfView(3) timeout:5 reply:reply];
        CHECK([wire isEqual:refused ? @"{\"error\":\"why\"}" : @"{\"value\":null}"], @"%@", wire);
    }
}

static void undecodable_message(void) {
    Pair p = start();
    __block int calls = 0;
    __block BOOL answered = NO;
    for (id wire in @[@"{", @"", @"5", @7, [[[NSObject alloc] init] autorelease]]) {
        calls = 0;
        [p.process sendMessage:[EHIPCPayload payloadWithWire:wire] from:frameOfView(3)];
        [p.process sendSyncMessage:[EHIPCPayload payloadWithWire:wire] from:frameOfView(3) timeout:0.05
                             reply:^(EHIPCPayload *reply) { calls++; answered = reply != nil; }];
        CHECK(calls == 1 && !answered, @"%@", wire);
    }
    NSString *line = readLine(p.node, 0.1);
    CHECK(!line, @"%@", line);
}

static void reentrant_command(void) {
    Pair p = start();
    p.host->answer = [^id(NSString *method, NSDictionary *payload, NSString **error) { return method; } copy];
    __block NSString *answer = nil;
    onThread(^{
        id callId = decode(readLine(p.node, 5))[@"id"];
        sendLine(p.node, @"{\"t\":\"cmd\",\"id\":41,\"m\":\"inside\"}");
        answer = [readLine(p.node, 5) retain];
        sendLine(p.node, [NSString stringWithFormat:@"{\"t\":\"res\",\"id\":%@,\"ok\":true,\"r\":{\"done\":true}}", callId]);
    });
    id result = [p.process callSync:@"ask" payload:@{} timeout:5];
    CHECK([result isEqual:@{@"done": @YES}], @"%@", result);
    CHECK([decode(answer) isEqual:(@{@"t": @"res", @"id": @41, @"ok": @YES, @"r": @"inside"})], @"%@", answer);
    CHECK(p.host->commands == 1, @"%d", p.host->commands);
}

// What Node writes while callSync: waits, all of it there before the wait looks again for the answer: "ANSWER" becomes one.
static NSMutableArray *callSyncWhileNodeWrites(Pair p, NSString *lines) {
    NSMutableArray *ran = [NSMutableArray array];
    p.host->answer = [^id(NSString *method, NSDictionary *payload, NSString **error) {
        [ran addObject:method];
        if ([method isEqual:@"modal"]) turn(0.05, nil);   // as a dialog's own loop, which services what waits for the main thread
        return method;
    } copy];
    CFRunLoopPerformBlock(CFRunLoopGetMain(), (CFStringRef)EHMainProcessWaitMode, ^{
        NSString *answer = [NSString stringWithFormat:@"{\"t\":\"res\",\"id\":%@,\"ok\":true,\"r\":5}", decode(readLine(p.node, 5))[@"id"]];
        sendLine(p.node, [lines stringByReplacingOccurrencesOfString:@"ANSWER" withString:answer]);
        usleep(100000);
    });
    id result = [p.process callSync:@"ask" payload:@{} timeout:5];
    CHECK([result isEqual:@5], @"%@", result);
    return ran;
}

// spec: electron/runtime/host/EHMainProcess.h callSync: -- what the app sent before its answer has been executed by then
static void earlier_commands_run_first(void) {
    Pair p = start();
    NSArray *ran = callSyncWhileNodeWrites(p, @"{\"t\":\"cmd\",\"m\":\"window.setTitle\"}\n{\"t\":\"cmd\",\"m\":\"window.show\"}\nANSWER");
    CHECK([ran isEqual:(@[@"window.setTitle", @"window.show"])], @"%@", ran);
}

// The same place: except one that waits for a person, which runs once nobody waits for the app. The app itself may wait for
// one, as in showMessageBoxSync, and that has to run at once.
static void command_for_a_person_waits(void) {
    Pair p = start();
    NSString *person = @"{\"t\":\"cmd\",\"id\":1,\"m\":\"person\",\"waits\":true}\n";
    NSMutableArray *ran = callSyncWhileNodeWrites(p, [person stringByAppendingString:
        @"{\"t\":\"cmd\",\"id\":2,\"m\":\"sync\"}\n{\"t\":\"cmd\",\"m\":\"window.setTitle\"}\nANSWER"]);
    CHECK([ran isEqual:(@[@"sync", @"window.setTitle"])], @"%@", ran);
    CHECK([decode(readLine(p.node, 1))[@"id"] isEqual:@2]);
    turn(1, ^BOOL { return [ran count] == 3; });
    CHECK([[ran lastObject] isEqual:@"person"] && [ran count] == 3, @"%@", ran);
    CHECK([decode(readLine(p.node, 1))[@"id"] isEqual:@1]);

    // A dialog's loop inside the wait has already used up the turn that would have run it
    ran = callSyncWhileNodeWrites(p, [person stringByAppendingString:@"{\"t\":\"cmd\",\"m\":\"modal\"}\nANSWER"]);
    CHECK([ran isEqual:@[@"modal"]], @"%@", ran);
    turn(1, ^BOOL { return [ran count] == 2; });
    CHECK([ran isEqual:(@[@"modal", @"person"])], @"it is still queued: %@", ran);
}

// What this process writes to standard error while the block runs
static NSString *errorsOf(dispatch_block_t work) {
    NSString *file = [gDirectory stringByAppendingPathComponent:@"errors"];
    int kept = dup(2), fd = open([file fileSystemRepresentation], O_RDWR | O_CREAT | O_TRUNC, 0600);
    dup2(fd, 2);
    @try { work(); } @finally { dup2(kept, 2); close(kept); close(fd); }
    return [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL] ?: @"";
}
// spec: electron/runtime/js/channel.js call -- "waits". A command that opens a dialog and doesn't say so is found by the log
static void dialog_during_a_wait(void) {
    for (NSString *mode in @[NSModalPanelRunLoopMode, NSEventTrackingRunLoopMode, NSDefaultRunLoopMode]) {
        Pair p = start();
        void (^dialog)(void) = ^{      // as AppKit runs a dialog's loop: once for each event
            NSTimer *timer = [NSTimer timerWithTimeInterval:60 target:p.host selector:@selector(description) userInfo:nil repeats:NO];
            [[NSRunLoop mainRunLoop] addTimer:timer forMode:mode];
            for (int i = 0; i < 3; i++) CFRunLoopRunInMode((CFStringRef)mode, 0.01, false);
            [timer invalidate];
        };
        p.host->answer = [^id(NSString *method, NSDictionary *payload, NSString **error) {
            if ([method isEqual:@"asks"]) [p.process callSync:@"inner" payload:@{} timeout:5];
            if ([method isEqual:@"share"] || [method isEqual:@"asks"]) dialog();
            return method;
        } copy];
        NSString *said = errorsOf(^{
            onThread(^{
                id callId = decode(readLine(p.node, 5))[@"id"];
                sendLine(p.node, @"{\"t\":\"cmd\",\"m\":\"window.setTitle\"}\n{\"t\":\"cmd\",\"m\":\"share\"}");
                sendLine(p.node, [NSString stringWithFormat:@"{\"t\":\"res\",\"id\":%@,\"ok\":true}", callId]);
            });
            [p.process callSync:@"ask" payload:@{} timeout:5];
        });
        NSUInteger times = [[said componentsSeparatedByString:@"share waits for a person"] count] - 1;
        CHECK(p.host->commands == 2 && times == ([mode isEqual:NSDefaultRunLoopMode] ? 0 : 1), @"%@: %@", mode, said);
        // Two dialogs in one wait, the second of a command that has run another one inside itself
        said = errorsOf(^{
            onThread(^{
                id callId = decode(readLine(p.node, 5))[@"id"];
                sendLine(p.node, @"{\"t\":\"cmd\",\"m\":\"share\"}\n{\"t\":\"cmd\",\"m\":\"asks\"}");
                id inner = decode(readLine(p.node, 5))[@"id"];
                sendLine(p.node, @"{\"t\":\"cmd\",\"m\":\"window.setTitle\"}");
                sendLine(p.node, [NSString stringWithFormat:@"{\"t\":\"res\",\"id\":%@,\"ok\":true}", inner]);
                sendLine(p.node, [NSString stringWithFormat:@"{\"t\":\"res\",\"id\":%@,\"ok\":true}", callId]);
            });
            [p.process callSync:@"ask" payload:@{} timeout:5];
        });
        NSMutableArray *named = [NSMutableArray array];
        for (NSString *line in [said componentsSeparatedByString:@"\n"])
            for (NSString *name in @[@"share", @"asks", @"window.setTitle", @"no command"])
                if ([line rangeOfString:[name stringByAppendingString:@" waits for a person"]].length) [named addObject:name];
        CHECK(p.host->commands == 5 && [named isEqual:([mode isEqual:NSDefaultRunLoopMode] ? @[] : @[@"share", @"asks"])], @"%@: %@", mode, said);
        said = errorsOf(^{
            sendLine(p.node, @"{\"t\":\"cmd\",\"m\":\"share\"}");
            turn(5, ^BOOL { return p.host->commands == 6; });
        });
        CHECK(p.host->commands == 6 && [said rangeOfString:@"waits for a person"].location == NSNotFound, @"nobody waits: %@", said);
    }
}

// spec: electron/runtime/host/EHMainProcess.h callSync: -- "Every command that the app sent before its answer has been executed by
//       the time this returns", also when a command is what asks; and those that come later run as ever, one at a time
static void command_that_asks(void) {
    Pair p = start();
    NSMutableArray *ran = [NSMutableArray array];
    __block id answer = nil;
    p.host->answer = [^id(NSString *method, NSDictionary *payload, NSString **error) {
        [ran addObject:method];
        if ([method isEqual:@"asks"]) {
            answer = [[p.process callSync:@"ask" payload:@{} timeout:2] retain];
            sendLine(p.node, @"{\"t\":\"cmd\",\"m\":\"after\"}");
            turn(0.1, nil);        // as a dialog's own loop
        }
        [ran addObject:[method stringByAppendingString:@" done"]];
        return method;
    } copy];
    onThread(^{
        sendLine(p.node, @"{\"t\":\"cmd\",\"m\":\"asks\"}");
        id callId = decode(readLine(p.node, 5))[@"id"];
        sendLine(p.node, @"{\"t\":\"cmd\",\"m\":\"inside\"}");
        sendLine(p.node, [NSString stringWithFormat:@"{\"t\":\"res\",\"id\":%@,\"ok\":true,\"r\":5}", callId]);
    });
    turn(5, ^BOOL { return [ran count] == 6; });
    CHECK([ran isEqual:(@[@"asks", @"inside", @"inside done", @"asks done", @"after", @"after done"])] && [answer isEqual:@5],
          @"%@, %@", ran, answer);
}

// A frame may have 2 ** 28 characters, and comes 65536 bytes at a time
static NSUInteger (*gLineEndIn)(id, SEL, NSRange);
static NSUInteger gLooked;
static NSUInteger countedLineEndIn(id self, SEL _cmd, NSRange range) {
    gLooked += range.length;
    return gLineEndIn(self, _cmd, range);
}
static void long_frame(void) {
    Method method = class_getInstanceMethod(NSClassFromString(@"EHChannel"), NSSelectorFromString(@"lineEndIn:"));
    CHECK(method, @"the channel doesn't look for a line's end there");
    if (!method) return;
    gLineEndIn = (NSUInteger (*)(id, SEL, NSRange))method_getImplementation(method);
    method_setImplementation(method, (IMP)countedLineEndIn);
    Pair p = start();
    __block NSUInteger got = 0;
    NSMutableArray *ran = [NSMutableArray array];
    p.host->answer = [^id(NSString *name, NSDictionary *payload, NSString **error) {
        [ran addObject:name];
        got += [payload[@"text"] length];
        return nil;
    } copy];
    NSUInteger size = 8000000;
    NSString *text = [@"" stringByPaddingToLength:size withString:@"x" startingAtIndex:0];
    onThread(^{
        sendLine(p.node, @"{\"t\":\"cmd\",\"m\":\"before\"}\n");
        sendLine(p.node, [NSString stringWithFormat:@"{\"t\":\"cmd\",\"m\":\"long\",\"p\":{\"text\":\"%@\"}}\n{\"t\":\"cmd\",\"m\":\"after\"}", text]);
    });
    turn(20, ^BOOL { return [ran count] == 3; });
    method_setImplementation(method, (IMP)gLineEndIn);
    CHECK([ran isEqual:(@[@"before", @"long", @"after"])] && got == size, @"%@, %lu", ran, (unsigned long)got);
    CHECK(gLooked >= size && gLooked < 2 * size, @"%lu bytes, of %lu", (unsigned long)gLooked, (unsigned long)size);
}

// EHMainProcessWaitMode is serviced by the wait, and by nothing else.
static void wait_mode(void) {
    Pair p = start();
    __block int ran = 0;
    CFRunLoopPerformBlock(CFRunLoopGetMain(), (CFStringRef)EHMainProcessWaitMode, ^{ ran++; });
    turn(0.05, nil);
    CHECK(ran == 0, @"%d", ran);
    [p.process callSync:@"ask" payload:@{} timeout:0.05];
    CHECK(ran == 1, @"%d", ran);
}

static void eval_result_is_a_string(void) {
    Pair p = start();
    p.host->answer = [^id(NSString *method, NSDictionary *payload, NSString **error) {
        return [EHIPCPayload payloadWithWire:payload[@"script"]];
    } copy];
    sendLine(p.node, @"{\"t\":\"cmd\",\"id\":1,\"m\":\"window.executeJavaScript\",\"p\":{\"script\":\"{\\\"v\\\":1}\"}}");
    NSString *line = answerLine(p.node);
    CHECK([line rangeOfString:@"\"r\":\"{\\\"v\\\":1}\""].location != NSNotFound, @"%@", line);
    // any string is a result, JSON or not
    sendLine(p.node, @"{\"t\":\"cmd\",\"id\":2,\"m\":\"window.executeJavaScript\",\"p\":{\"script\":\"\"}}");
    line = answerLine(p.node);
    CHECK([decode(line)[@"r"] isEqual:@""], @"%@", line);
}

static void message_names_no_document(void) {
    Pair p = start();
    sendLine(p.node, @"{\"t\":\"cmd\",\"m\":\"window.send\",\"p\":{\"windowId\":3,\"channel\":\"c\",\"args\":[\"\\u2028\"]}}");
    turn(5, ^BOOL { return p.host->message != nil; });
    CHECK(p.host->view == 3, @"%ld", (long)p.host->view);
    CHECK(p.host->frame == nil);
    CHECK([[p.host->message wire] isKindOfClass:[NSString class]]);
    CHECK([decode([p.host->message wire]) isEqual:(@{@"windowId": @3, @"channel": @"c", @"args": @[@"\u2028"]})],
          @"%@", [p.host->message wire]);
    NSString *line = readLine(p.node, 0.1);
    CHECK(!line, @"%@", line);
    // the app may ask for an answer, and gets null
    sendLine(p.node, @"{\"t\":\"cmd\",\"id\":9,\"m\":\"window.send\",\"p\":{\"windowId\":4}}");
    line = answerLine(p.node);
    CHECK([decode(line) isEqual:(@{@"t": @"res", @"id": @9, @"ok": @YES, @"r": [NSNull null]})], @"%@", line);
    CHECK(p.host->view == 4 && p.host->commands == 0, @"%ld, %d", (long)p.host->view, p.host->commands);
}

// spec: EHEngine.h EHFrameRef attributed -- with an engine that knows it, the app learns which document speaks, and answers that one
static void message_names_its_document(void) {
    Pair p = start();
    EHFrameRef *from = [EHFrameRef frameWithViewId:3 documentId:@"d1" frameId:@"f" isMainFrame:YES url:@"http://a.invalid/x"
                                            origin:@"http://a.invalid" world:EHWorldPreload attributed:YES];
    EHIPCPayload *message = [EHIPCPayload payloadWithWire:@"{\"channel\":\"c\",\"args\":\"TEXT\",\"frame\":{\"url\":\"a lie\"}}"];
    NSDictionary *frame = @{@"documentId": @"d1", @"frameId": @"f", @"isMainFrame": @YES, @"url": @"http://a.invalid/x",
                            @"origin": @"http://a.invalid", @"attributed": @YES};
    [p.process sendMessage:message from:from];
    NSDictionary *line = decode(readLine(p.node, 2));
    CHECK([line[@"p"] isEqual:(@{@"channel": @"c", @"args": @"TEXT", @"windowId": @3, @"frame": frame})], @"%@", line);
    [p.process sendSyncMessage:message from:from timeout:0.01 reply:^(EHIPCPayload *reply) {}];
    line = decode(readLine(p.node, 2));
    CHECK([line[@"p"][@"frame"] isEqual:frame], @"%@", line);
    // A page of an engine that doesn't know can't say it does
    [p.process sendMessage:message from:frameOfView(3)];
    line = decode(readLine(p.node, 2));
    CHECK(line && !line[@"p"][@"frame"], @"%@", line);

    sendLine(p.node, @"{\"t\":\"cmd\",\"m\":\"window.send\",\"p\":{\"windowId\":3,\"documentId\":\"d1\",\"requestId\":1,\"ok\":true}}");
    turn(5, ^BOOL { return p.host->message != nil; });
    CHECK(p.host->view == 3 && [[p.host->frame documentId] isEqual:@"d1"] && [p.host->frame attributed], @"%@", p.host->frame);
    CHECK([decode([p.host->message wire]) isEqual:(@{@"windowId": @3, @"requestId": @1, @"ok": @YES})], @"%@", [p.host->message wire]);
    for (NSString *none in @[@"\"\"", @"null", @"7"]) {
        p.host->message = nil;
        sendLine(p.node, [NSString stringWithFormat:@"{\"t\":\"cmd\",\"m\":\"window.send\",\"p\":{\"windowId\":3,\"documentId\":%@}}", none]);
        turn(5, ^BOOL { return p.host->message != nil; });
        CHECK(p.host->message && !p.host->frame, @"%@", none);
    }
}

static void frame_equality(void) {
    EHFrameRef *frame = frameNamed(1, @"d", @"f", EHWorldPage, @"http://a/");
    EHFrameRef *same = frameNamed(1, [NSMutableString stringWithString:@"d"], @"f", EHWorldPage, @"http://a/#moved");
    CHECK([frame isEqual:same] && [frame hash] == [same hash]);
    CHECK([[[frame copy] autorelease] isEqual:frame]);
    CHECK(![frame isEqual:frameNamed(2, @"d", @"f", EHWorldPage, @"http://a/")]);
    CHECK(![frame isEqual:frameNamed(1, @"e", @"f", EHWorldPage, @"http://a/")]);
    CHECK(![frame isEqual:frameNamed(1, nil, @"f", EHWorldPage, @"http://a/")]);
    CHECK(![frame isEqual:frameNamed(1, @"d", @"g", EHWorldPage, @"http://a/")]);
    CHECK(![frame isEqual:frameNamed(1, @"d", @"f", EHWorldPreload, @"http://a/")]);
    CHECK(![frame isEqual:@"d"]);
    CHECK([frameOfView(1) isEqual:frameOfView(1)] && [frameOfView(1) hash] == [frameOfView(1) hash]);
}

static void late_reply(void) {
    Pair p = start();
    sendLine(p.node, @"{\"t\":\"cmd\",\"id\":1,\"m\":\"slow\"}");
    turn(5, ^BOOL { return p.host->pending != nil; });
    NSString *line = readLine(p.node, 0.1);
    CHECK(p.host->pending != nil);
    CHECK(!line, @"%@", line);
    if (!p.host->pending) return;
    turn(0.05, nil);
    p.host->pending(@"done", nil);
    line = readLine(p.node, 1);
    CHECK([decode(line) isEqual:(@{@"t": @"res", @"id": @1, @"ok": @YES, @"r": @"done"})], @"%@", line);
    p.host->pending(@"again", nil);
    p.host->pending(nil, @"again");
    line = readLine(p.node, 0.1);
    CHECK(!line, @"%@", line);
}

static void exception_becomes_error(void) {
    Pair p = start();
    p.host->answer = [^id(NSString *method, NSDictionary *payload, NSString **error) {
        [NSException raise:@"SomeName" format:@"some reason"];
        return nil;
    } copy];
    sendLine(p.node, @"{\"t\":\"cmd\",\"id\":1,\"m\":\"raise\"}");
    NSString *line = answerLine(p.node);
    CHECK([decode(line) isEqual:(@{@"t": @"res", @"id": @1, @"ok": @NO, @"e": @"SomeName: some reason"})], @"%@", line);
}

// spec: electron/runtime/host/EHChannel.m answerCommand: -- the app's call fails, and the commands after it still run
static void result_that_json_cannot_hold(void) {
    Pair p = start();
    NSArray *results = @[[NSDate date], @{@1: @"a key that isn't text"}, @[@(NAN)]];
    p.host->answer = [^id(NSString *method, NSDictionary *payload, NSString **error) {
        return payload[@"which"] ? results[[payload[@"which"] unsignedIntegerValue]] : @"done";
    } copy];
    for (NSUInteger i = 0; i < [results count]; i++) {
        sendLine(p.node, [NSString stringWithFormat:@"{\"t\":\"cmd\",\"id\":%lu,\"m\":\"x\",\"p\":{\"which\":%lu}}",
                          (unsigned long)(10 + i), (unsigned long)i]);
        NSString *line = nil;
        @try { line = answerLine(p.node); }
        @catch (NSException *exception) { CHECK(NO, @"it left the channel: %@", exception); }
        NSDictionary *frame = line ? decode(line) : nil;
        CHECK([frame[@"id"] isEqual:@(10 + i)] && [frame[@"ok"] isEqual:@NO] && [frame[@"e"] length], @"%@", line);
        sendLine(p.node, [NSString stringWithFormat:@"{\"t\":\"cmd\",\"id\":%lu,\"m\":\"x\"}", (unsigned long)(20 + i)]);
        turn(1, ^BOOL { return p.host->commands == (int)(2 * i + 2); });
        CHECK(p.host->commands == (int)(2 * i + 2), @"the channel is stuck: %d commands", p.host->commands);
        if (p.host->commands != (int)(2 * i + 2)) return;
        line = readLine(p.node, 1);
        CHECK([decode(line) isEqual:(@{@"t": @"res", @"id": @(20 + i), @"ok": @YES, @"r": @"done"})], @"%@", line);
    }
}

// The same place: a question that JSON can't hold was never asked, so nobody will answer it
static void question_that_json_cannot_hold(void) {
    Pair p = start();
    NSDate *begun = [NSDate date];
    CHECK(![p.process callSync:@"ask" payload:@{@"when": begun} timeout:3]);
    CHECK(-[begun timeIntervalSinceNow] < 1, @"it waited");
}

static void peer_exit_ends_callsync(void) {
    Pair p = start();
    onThread(^{ readLine(p.node, 5); close(p.node); });
    NSDate *begun = [NSDate date];
    id result = [p.process callSync:@"ask" payload:@{} timeout:30];
    NSTimeInterval took = -[begun timeIntervalSinceNow];
    CHECK(result == nil, @"%@", result);
    CHECK(took < 1, @"%f s", took);
    turn(5, ^BOOL { return p.host->exits > 0; });
    turn(0.1, nil);
    CHECK(p.host->exits == 1 && p.host->status == EHExitStatusUnknown, @"%d, %d", p.host->exits, p.host->status);
}

static void stop_completes_once(void) {
    Pair p = start();
    __block int completions = 0, status = 0;
    __block BOOL sawEnd = NO;
    onThread(^{ sawEnd = atEndOfFile(p.node); close(p.node); });
    [p.process stopWithCompletion:^(int s) { completions++; status = s; }];
    CHECK(completions == 0, @"%d", completions);
    turn(5, ^BOOL { return completions > 0; });
    turn(0.1, nil);
    CHECK(sawEnd);
    CHECK(completions == 1 && status == EHExitStatusUnknown, @"%d, %d", completions, status);
    CHECK(p.host->exits == 0, @"%d", p.host->exits);
    // it has stopped already, and still answers
    [p.process stopWithCompletion:^(int s) { completions++; }];
    CHECK(completions == 2, @"%d", completions);
}

// The host may let go of the process as soon as it hears that it has stopped, whoever else is still to hear.
static void release_in_completion(void) {
    Pair p = start();
    __block int completions = 0;
    onThread(^{ atEndOfFile(p.node); close(p.node); });
    [p.process stopWithCompletion:^(int s) { completions++; [p.process release]; }];
    [p.process stopWithCompletion:^(int s) { completions++; }];
    turn(5, ^BOOL { return completions == 2; });
    CHECK(completions == 2, @"%d", completions);
}

// The child itself: a shell script in Node's place, which says on descriptor 3 what it was given.
static void spawned_child(void) {
    NSString *script = [gDirectory stringByAppendingPathComponent:@"node.sh"];
    [@"printf '{\"t\":\"cmd\",\"m\":\"hello\",\"p\":{\"told\":%s,\"inherited\":\"%s\",\"inserted\":\"%s\"}}\\n' "
      "\"$1\" \"$MAIN_PROCESS_TEST\" \"$DYLD_INSERT_LIBRARIES\" >&3\n"
        writeToFile:script atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    setenv("MAIN_PROCESS_TEST", "yes", 1);
    unsetenv("DYLD_INSERT_LIBRARIES");
    __block NSDictionary *given = nil;
    Host *host = [[Host alloc] init];
    host->answer = [^id(NSString *method, NSDictionary *payload, NSString **error) {
        given = [payload retain];
        return nil;
    } copy];
    NSArray *libraries = @[@"/usr/lib/libz.1.dylib", @"/usr/lib/libbz2.1.0.dylib"];
    EHChildMainProcess *process = [[EHChildMainProcess alloc] initWithNodePath:@"/bin/sh" insertLibraries:libraries];
    [process setDelegate:host];
    NSError *error = nil;
    CHECK([process startWithEntry:script values:(@{@"appPath": @"/a b", @"appName": @"\u00e9\"'", @"debug": @NO}) error:&error], @"%@", error);
    turn(5, ^BOOL { return host->exits > 0; });
    CHECK([given isEqual:(@{@"told": @{@"appPath": @"/a b", @"appName": @"\u00e9\"'", @"debug": @NO, @"ipcFd": @3}, @"inherited": @"yes",
                            @"inserted": [libraries componentsJoinedByString:@":"]})], @"%@", given);
    CHECK(host->exits == 1, @"%d", host->exits);

    process = [[EHChildMainProcess alloc] initWithNodePath:[gDirectory stringByAppendingPathComponent:@"none"]
                                           insertLibraries:nil];
    error = nil;
    CHECK(![process startWithEntry:script values:@{} error:&error]);
    CHECK([[error localizedDescription] isEqual:@"failed to spawn node: 2"], @"%@", error);
}

// spec: electron/runtime/host/EHEnvironment.h -- a program that a converted app starts may be another converted app. main.m calls
//       EHTakeEnvironment first (electron/tests/js/documents-test.js)
static void spawned_from_another_app(void) {
    NSString *script = [gDirectory stringByAppendingPathComponent:@"foreign.sh"], *seen = [gDirectory stringByAppendingPathComponent:@"seen"];
    [[NSString stringWithFormat:@"/usr/bin/env > '%@'\n", seen] writeToFile:script atomically:YES encoding:NSUTF8StringEncoding
                                                                      error:NULL];
    EHTakeEnvironment();                 // what this shell's app may have left
    char **was = environ;
    // Two entries have one name, one has none that is text, one no value and one no equals sign. The last four aren't a host's. This is
    // a test host (EH_TEST_HOST); the core takes neither RECAULK_ENGINE, and doesn't know the names (tests/electron/core-build.sh).
    char *planted[] = {"EH_APP_PATH=first", "EH_APP_PATH=second", "EH_\xff=1", "EH_EMPTY=", "EH_ODD", "RECAULK_ENGINE_DEFER=load",
                       "RECAULK_ENGINE_DEFER_NOT=kept", "RECAULK_ENGINE=wk", "RECAULK_ENGIN=kept", "NOT_EH_THIS=kept", "MAIN_PROCESS_TEST=\xff", NULL};
    Host *host = [[Host alloc] init];
    EHChildMainProcess *process = [[EHChildMainProcess alloc] initWithNodePath:@"/bin/sh" insertLibraries:nil];
    [process setDelegate:host];
    NSError *error = nil;
    NSDictionary *taken = nil;
    environ = planted;
    @try {
        taken = EHTakeEnvironment();
        CHECK([process startWithEntry:script values:@{@"appPath": @"/a b"} error:&error], @"%@", error);
    } @finally {
        environ = was;
    }
    turn(5, ^BOOL { return host->exits > 0; });
    CHECK([taken isEqual:(@{@"EH_APP_PATH": @"first", @"EH_EMPTY": @"", @"RECAULK_ENGINE_DEFER": @"load", @"RECAULK_ENGINE": @"wk"})], @"%@", taken);
    CHECK(host->exits == 1, @"%d", host->exits);
    NSData *data = [NSData dataWithContentsOfFile:seen];
    NSString *text = [[[NSString alloc] initWithData:data ?: [NSData data] encoding:NSISOLatin1StringEncoding] autorelease];
    NSArray *given = [[text componentsSeparatedByString:@"\n"] filteredArrayUsingPredicate:
        [NSPredicate predicateWithFormat:@"self MATCHES '.*(EH_|RECAULK_|MAIN_PROCESS).*'"]];
    given = [given sortedArrayUsingSelector:@selector(compare:)];
    CHECK([given isEqual:(@[@"MAIN_PROCESS_TEST=\u00ff", @"NOT_EH_THIS=kept", @"RECAULK_ENGIN=kept", @"RECAULK_ENGINE_DEFER_NOT=kept"])],
          @"%@", given);

    environ = planted;                    // but for what was taken, which left the start of it. The one that isn't text is left out
    NSDictionary *kept = EHKeptEnvironment();
    environ = was;
    CHECK([kept isEqual:(@{@"RECAULK_ENGINE_DEFER_NOT": @"kept", @"RECAULK_ENGIN": @"kept", @"NOT_EH_THIS": @"kept"})], @"%@", kept);
    CHECK(!EHSwitch("EH_EMPTY"));         // taken is not given
    EHSetSwitches(taken);
    CHECK(!strcmp(EHSwitch("EH_APP_PATH") ?: "", "first") && !strcmp(EHSwitch("EH_EMPTY") ?: "none", "") && !EHSwitch("EH_DEBUG"));
    EHSetSwitches(nil);
    CHECK(!EHSwitch("EH_APP_PATH"));
}

static NSArray *readChunkedLines(int fd, NSUInteger count, NSTimeInterval seconds) {
    NSMutableData *buf = [NSMutableData data];
    NSMutableArray *lines = [NSMutableArray array];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    char chunk[65536];
    while ([lines count] < count) {
        NSTimeInterval left = [deadline timeIntervalSinceNow];
        if (left <= 0) break;
        struct pollfd ready = {fd, POLLIN, 0};
        int pr = poll(&ready, 1, (int)(left * 1000) + 1);
        if (pr < 0 && errno == EINTR) continue;
        if (pr <= 0) break;
        ssize_t n = read(fd, chunk, sizeof(chunk));
        if (n == 0) break;
        if (n < 0) { if (errno == EINTR) continue; break; }
        [buf appendBytes:chunk length:(NSUInteger)n];
        for (;;) {
            const char *bytes = (const char *)[buf bytes];
            const char *nl = memchr(bytes, '\n', [buf length]);
            if (!nl) break;
            NSUInteger len = (NSUInteger)(nl - bytes);
            NSString *line = [[[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding] autorelease];
            if (line) [lines addObject:line];
            [buf replaceBytesInRange:NSMakeRange(0, len + 1) withBytes:NULL length:0];
            if ([lines count] == count) break;
        }
    }
    return lines;
}

// spec: Task 8B -- EHChannel handles EAGAIN on non-blocking sockets with poll() instead of busy-spinning
static void nonblocking_write_backpressure(void) {
    int ends[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, ends) != 0) { perror("main_process: socketpair"); exit(2); }
    int flags = fcntl(ends[0], F_GETFL, 0);
    CHECK(flags >= 0 && fcntl(ends[0], F_SETFL, flags | O_NONBLOCK) == 0, @"O_NONBLOCK");
    EHChildMainProcess *process = [[EHChildMainProcess alloc] initWithFileDescriptor:ends[0]];
    Host *host = [[Host alloc] init];
    [process setDelegate:host];
    NSError *error = nil;
    CHECK([process startWithEntry:nil values:nil error:&error], @"%@", error);

    NSString *big = [@"" stringByPaddingToLength:131072 withString:@"x" startingAtIndex:0];
    struct rusage ru0, ru1;
    getrusage(RUSAGE_SELF, &ru0);
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_retain(done);
    onThread(^{
        [process emit:@"window.send" payload:@{@"seq": @1, @"data": big}];
        [process emit:@"window.after" payload:@{@"seq": @2}];
        dispatch_semaphore_signal(done);
        dispatch_release(done);
    });

    // Pause reading long enough for repeated EAGAINs on the 8 KiB AF_UNIX socketpair.
    usleep(120000);
    CHECK(dispatch_semaphore_wait(done, DISPATCH_TIME_NOW) != 0, @"writer should wait for reader under backpressure");
    getrusage(RUSAGE_SELF, &ru1);
    double cpuMs = ((ru1.ru_utime.tv_sec - ru0.ru_utime.tv_sec) + (ru1.ru_stime.tv_sec - ru0.ru_stime.tv_sec)) * 1000.0
                 + ((ru1.ru_utime.tv_usec - ru0.ru_utime.tv_usec) + (ru1.ru_stime.tv_usec - ru0.ru_stime.tv_usec)) / 1000.0;
    CHECK(cpuMs < 60.0, @"busy-spun under EAGAIN: %.1f ms CPU during 120 ms pause", cpuMs);

    NSArray *lines = readChunkedLines(ends[1], 2, 5);
    long waited = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    CHECK(waited == 0, @"emit hung");
    dispatch_release(done);
    NSDictionary *d1 = [lines count] > 0 ? decode(lines[0]) : nil;
    NSDictionary *d2 = [lines count] > 1 ? decode(lines[1]) : nil;
    CHECK([d1[@"p"][@"seq"] isEqual:@1] && [d1[@"p"][@"data"] length] == 131072, @"first frame intact");
    CHECK([d2[@"p"][@"seq"] isEqual:@2], @"second frame ordered");
    close(ends[1]);
    [process release];
    close(ends[0]);
    [host release];
}

#define CASE(name) {#name, name}
static const struct { const char *name; void (*run)(void); } kCases[] = {
    CASE(emit_bytes), CASE(message_bytes), CASE(answer_bytes), CASE(sync_message_reply), CASE(undecodable_message), CASE(message_too_long),
    CASE(reentrant_command), CASE(earlier_commands_run_first),
    CASE(command_for_a_person_waits), CASE(dialog_during_a_wait), CASE(command_that_asks),
    CASE(long_frame), CASE(wait_mode), CASE(eval_result_is_a_string), CASE(message_names_no_document),
    CASE(message_names_its_document),
    CASE(frame_equality), CASE(late_reply), CASE(exception_becomes_error), CASE(result_that_json_cannot_hold),
    CASE(question_that_json_cannot_hold),
    CASE(peer_exit_ends_callsync),
    CASE(nonblocking_write_backpressure),
    CASE(stop_completes_once), CASE(release_in_completion),
    CASE(spawned_child), CASE(spawned_from_another_app),
};

int main(int argc, char **argv) {
    leaveNoCrashReport();
    if (argc != 2) { fprintf(stderr, "usage: main_process DIR\n"); return 2; }
    if (!getenv("MAIN_PROCESS_HOME_SET")) {      // spec: outside.h
        setenv("MAIN_PROCESS_HOME_SET", "1", 1);
        setenv("CFFIXED_USER_HOME", argv[1], 1);
        execv(argv[0], argv);
        perror("main_process: execv");
        return 2;
    }
    setvbuf(stdout, NULL, _IOLBF, 0);
    signal(SIGPIPE, SIG_IGN);   // spec: electron/runtime/host/main.m -- so does the host
    alarm(60);
    @autoreleasepool { if (!standInForOutside(nil)) return 2; }
    for (size_t i = 0; i < sizeof kCases / sizeof kCases[0]; i++) {
        @autoreleasepool {
            gDirectory = @(argv[1]);
            int before = gFailures;
            gCase = kCases[i].name;
            @try { kCases[i].run(); }
            @catch (NSException *exception) { CHECK(NO, @"%@", exception); }
            printf("main_process %s: %s\n", gCase, gFailures == before ? "ok" : "FAIL");
        }
    }
    return gFailures ? 1 : 0;
}
