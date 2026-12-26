#import "EHChildMainProcess.h"
#import "EHChannel.h"
#import "EHIPCPayload+Wire.h"
#import <spawn.h>
#import <sys/socket.h>

extern char **environ;

NSString *const EHMainProcessWaitMode = @"EHMainProcessWaitMode";

static NSString *JSONText(id object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
    if (!data) return @"null";
    return [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
}

// A page's message as the channel's payload: what the page wrote, the window it came from and, if the engine knows it, the
// document. "frame" is always the engine's, never the page's. nil if it can't be read.
static NSDictionary *channelPayload(EHIPCPayload *message, EHFrameRef *frame) {
    NSString *text = [message wire];
    if (![text isKindOfClass:[NSString class]]) return nil;
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    id value = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (!value) return nil;
    NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithDictionary:value];
    payload[@"windowId"] = @([frame viewId]);
    [payload removeObjectForKey:@"frame"];
    if ([frame attributed])
        payload[@"frame"] = @{@"documentId": [frame documentId] ?: @"", @"frameId": [frame frameId] ?: @"",
                              @"isMainFrame": [frame isMainFrame] ? @YES : @NO, @"url": [frame url] ?: @"",
                              @"origin": [frame origin] ?: @"", @"attributed": @YES};
    return payload;
}

static NSError *failure(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: description}];
}

// What only the host may tell its app. An app that another converted app started has that one's in its environment, and must
// see none of it.
static NSSet *hostsOwnNames(void) {
    return [NSSet setWithObjects:@"EH_IPC_FD", @"EH_APP_PATH", @"EH_RESOURCE_PATH", @"EH_BUNDLE_PATH", @"EH_DEFAULT_UA",
        @"EH_APP_NAME", @"EH_APP_VERSION", @"EH_ATTRIBUTED", nil];
}

@interface EHChildMainProcess () <EHChannelDelegate>
@end

@implementation EHChildMainProcess {
    NSString *_nodePath;
    NSArray *_insertLibraries;
    EHChannel *_channel;
    BOOL _exited;
    NSMutableArray *_stopCompletions;   // nil until the host asks for a stop
}
@synthesize delegate = _delegate, messageLimit = _messageLimit;

- (id)initWithNodePath:(NSString *)nodePath insertLibraries:(NSArray *)paths {
    if (!(self = [super init])) return nil;
    _nodePath = [nodePath copy];
    _insertLibraries = [paths copy];
    _messageLimit = 1 << 28;
    return self;
}

- (id)initWithFileDescriptor:(int)fd {
    if (!(self = [super init])) return nil;
    _channel = [[EHChannel alloc] initWithFileDescriptor:fd];
    [_channel setDelegate:self];
    _messageLimit = 1 << 28;
    return self;
}

- (void)dealloc {
    [_channel setDelegate:nil];
    [_nodePath release]; [_insertLibraries release]; [_channel release]; [_stopCompletions release];
    [super dealloc];
}

- (BOOL)startWithEntry:(NSString *)entry environment:(NSDictionary *)environment error:(NSError **)error {
    if (!_channel) {
        int fd = [self spawnWithEntry:entry environment:environment error:error];
        if (fd < 0) return NO;
        _channel = [[EHChannel alloc] initWithFileDescriptor:fd];
        [_channel setDelegate:self];
    }
    [_channel start];
    return YES;
}

// Spawns Node with one end of a socketpair on fd 3, and returns the other end; or -1, with *error set.
- (int)spawnWithEntry:(NSString *)entry environment:(NSDictionary *)added error:(NSError **)error {
    int sockets[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) != 0) {
        if (error) *error = failure(errno, @"socketpair failed");
        return -1;
    }

    posix_spawn_file_actions_t fileActions;
    posix_spawn_file_actions_init(&fileActions);
    posix_spawn_file_actions_addclose(&fileActions, sockets[0]);
    posix_spawn_file_actions_adddup2(&fileActions, sockets[1], 3);
    posix_spawn_file_actions_addclose(&fileActions, sockets[1]);

    // Of two entries with one name, getenv gives the first. An inherited one crosses as the bytes it is, text or not.
    NSMutableArray *environment = [NSMutableArray array], *inherited = [NSMutableArray array];
    NSSet *own = [hostsOwnNames() setByAddingObjectsFromArray:[added allKeys] ?: @[]];
    for (char **entry = environ; *entry; entry++) {
        const char *equals = strchr(*entry, '=');
        NSString *name = equals ? [[[NSString alloc] initWithBytes:*entry length:(NSUInteger)(equals - *entry)
                                                          encoding:NSUTF8StringEncoding] autorelease] : nil;
        if (!name || ![own containsObject:name]) [inherited addObject:[NSValue valueWithPointer:*entry]];
    }
    if ([_insertLibraries count]) {
        [environment addObject:[NSString stringWithFormat:@"DYLD_INSERT_LIBRARIES=%@",
                                [_insertLibraries componentsJoinedByString:@":"]]];
        if (getenv("EH_DEBUG"))
            NSLog(@"[host] preloading %@", [_insertLibraries componentsJoinedByString:@", "]);
    }
    [environment addObject:[NSString stringWithFormat:@"EH_IPC_FD=%d", 3]];
    for (NSString *name in [[added allKeys] sortedArrayUsingSelector:@selector(compare:)])
        [environment addObject:[NSString stringWithFormat:@"%@=%@", name, added[name]]];

    const char *spawnArgv[] = {[_nodePath UTF8String], [entry UTF8String], NULL};
    char **spawnEnvp = (char **)calloc([inherited count] + [environment count] + 1, sizeof(char *)), **next = spawnEnvp;
    for (NSValue *entry in inherited) *next++ = strdup([entry pointerValue]);
    for (NSString *entry in environment) *next++ = strdup([entry UTF8String]);

    pid_t nodePid = 0;
    int rc = posix_spawn(&nodePid, [_nodePath UTF8String], &fileActions, NULL,
                         (char *const *)spawnArgv, spawnEnvp);
    for (char **entry = spawnEnvp; *entry; entry++) free(*entry);
    free(spawnEnvp);
    posix_spawn_file_actions_destroy(&fileActions);
    close(sockets[1]);
    if (rc != 0) {
        close(sockets[0]);
        if (error) *error = failure(rc, [NSString stringWithFormat:@"failed to spawn node: %d", rc]);
        return -1;
    }
    NSLog(@"[host] node pid %d", nodePid);
    return sockets[0];
}

#pragma mark - To the app

- (void)emit:(NSString *)name payload:(NSDictionary *)payload {
    [_channel emit:name payload:payload];
}

- (id)callSync:(NSString *)method payload:(NSDictionary *)payload timeout:(NSTimeInterval)timeout {
    return [_channel callSync:method payload:payload timeout:timeout];
}

// Before it is parsed: that alone takes several times its size.
- (BOOL)isTooLong:(EHIPCPayload *)message from:(EHFrameRef *)frame {
    NSString *text = [message wire];
    if (![text isKindOfClass:[NSString class]] || [text length] < _messageLimit) return NO;
    NSLog(@"[host] window %ld: the page's message is too long, %lu characters", (long)[frame viewId], (unsigned long)[text length]);
    return YES;
}

- (void)sendMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame {
    if ([self isTooLong:message from:frame]) return;
    NSDictionary *payload = channelPayload(message, frame);
    if (payload) [_channel emit:@"ipc.rendererAsync" payload:payload];
}

- (void)sendSyncMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame timeout:(NSTimeInterval)timeout
                  reply:(void (^)(EHIPCPayload *reply))reply {
    NSString *refused = nil;
    if ([self isTooLong:message from:frame]) {
        reply([EHIPCPayload payloadWithWire:JSONText(@{@"error": @"the message is too long"})]);
        return;
    }
    NSDictionary *payload = channelPayload(message, frame);
    if (!payload) { reply(nil); return; }
    id result = [_channel callSync:@"ipc.rendererSync" payload:payload timeout:timeout refused:&refused];
    if (refused) { reply([EHIPCPayload payloadWithWire:JSONText(@{@"error": refused})]); return; }
    reply([EHIPCPayload payloadWithWire:JSONText(@{@"value": result ?: [NSNull null]})]);
}

// Node exits when its end of the socket reports end of file (bootstrap.js).
- (void)stopWithCompletion:(void (^)(int status))completion {
    if (_exited || !_channel) { completion(EHExitStatusUnknown); return; }
    if (!_stopCompletions) _stopCompletions = [[NSMutableArray alloc] init];
    [_stopCompletions addObject:[[completion copy] autorelease]];
    [_channel finishWriting];
}

#pragma mark - From the app

- (void)channel:(EHChannel *)channel didReceiveCommand:(NSString *)method payload:(NSDictionary *)payload
          reply:(EHReply)reply {
    if ([method isEqualToString:@"window.send"]) {
        // The page gets the window's id with the message, as it always has, but not the document's, which is for the engine.
        NSInteger viewId = [payload[@"windowId"] integerValue];
        NSString *document = payload[@"documentId"];
        NSMutableDictionary *message = [NSMutableDictionary dictionaryWithDictionary:payload];
        [message removeObjectForKey:@"documentId"];
        EHFrameRef *frame = ![document isKindOfClass:[NSString class]] || ![document length] ? nil
            : [EHFrameRef frameWithViewId:viewId documentId:document frameId:nil isMainFrame:YES url:nil origin:nil
                                    world:EHWorldPage attributed:YES];
        [_delegate mainProcess:self deliverMessage:[EHIPCPayload payloadWithWire:JSONText(message)] toView:viewId frame:frame];
        reply([NSNull null], nil);
        return;
    }
    [_delegate mainProcess:self didReceiveCommand:method payload:payload reply:^(id result, NSString *error) {
        reply([result isKindOfClass:[EHIPCPayload class]] ? [result wire] : result, error);
    }];
}

- (void)channelDidDisconnect:(EHChannel *)channel {
    [[self retain] autorelease];   // whoever is told may let go of this object
    _exited = YES;
    if (!_stopCompletions) {
        [_delegate mainProcess:self didExitWithStatus:EHExitStatusUnknown];
        return;
    }
    for (void (^completion)(int) in _stopCompletions) completion(EHExitStatusUnknown);
    [_stopCompletions removeAllObjects];
}

@end
