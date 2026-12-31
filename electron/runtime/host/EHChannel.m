#import "EHEnvironment.h"
#import "EHChannel.h"
#import <unistd.h>
#import <poll.h>
#import <sys/socket.h>
#import <errno.h>

@implementation EHChannel {
    int _fd;
    NSMutableData *_readBuffer;
    NSMutableArray *_pendingCommands;   // queued inbound commands awaiting the main thread
    NSMutableDictionary *_replies;      // id -> reply dictionary
    NSCondition *_condition;
    NSLock *_writeLock;
    NSInteger _nextCallId;
    BOOL _running;                      // accessed via __atomic_load_n / __atomic_store_n
    BOOL _draining;
    NSInteger _waiting;                 // how many callSync:s the main thread is in
    NSString *_command;                 // the command that it runs, or nil
    NSUInteger _commands;               // how many it has begun
}

- (id)initWithFileDescriptor:(int)fd {
    if (!(self = [super init])) return nil;
    _fd = fd;
    _readBuffer = [[NSMutableData alloc] init];
    _pendingCommands = [[NSMutableArray alloc] init];
    _replies = [[NSMutableDictionary alloc] init];
    _condition = [[NSCondition alloc] init];
    _writeLock = [[NSLock alloc] init];
    _nextCallId = 1;
    __atomic_store_n(&_running, YES, __ATOMIC_RELEASE);
    return self;
}

- (void)dealloc {
    [_readBuffer release]; [_pendingCommands release]; [_replies release];
    [_condition release]; [_writeLock release];
    [super dealloc];
}

- (void)start {
    [NSThread detachNewThreadSelector:@selector(readLoop) toTarget:self withObject:nil];
}

#pragma mark - Writing

// NO: JSON can't hold the object, and nothing was written. dataWithJSONObject: raises for such an object, and an exception
// from here would leave whoever is draining the commands marked as doing so, which stops the channel.
- (BOOL)writeObject:(NSDictionary *)object {
    NSError *err = nil;
    NSData *json = [NSJSONSerialization isValidJSONObject:object]
        ? [NSJSONSerialization dataWithJSONObject:object options:0 error:&err] : nil;
    if (!json) {
        NSLog(@"[host] cannot encode frame: %@ (%@)", err, object);
        return NO;
    }
    NSMutableData *frame = [NSMutableData dataWithData:json];
    [frame appendBytes:"\n" length:1];
    [_writeLock lock];
    const char *bytes = (const char *)[frame bytes];
    size_t remaining = [frame length], offset = 0;
    while (remaining > 0) {
        ssize_t n = write(_fd, bytes + offset, remaining);
        if (n > 0) { offset += (size_t)n; remaining -= (size_t)n; continue; }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            if (offset == 0 && !__atomic_load_n(&_running, __ATOMIC_ACQUIRE)) break;
            struct pollfd pfd = { _fd, POLLOUT, 0 };
            int pr = poll(&pfd, 1, 50);
            if (pr < 0 && errno == EINTR) continue;
            if (pr < 0 || (pr > 0 && (pfd.revents & (POLLERR | POLLNVAL)))) break;
            if (offset == 0 && pr > 0 && (pfd.revents & POLLHUP)) break;
            continue;
        }
        break;
    }
    [_writeLock unlock];
    return remaining == 0;
}

- (void)emit:(NSString *)name payload:(NSDictionary *)payload {
    [self writeObject:@{@"t": @"evt", @"n": name, @"p": (payload ?: @{})}];
}

- (void)finishWriting { shutdown(_fd, SHUT_WR); }

#pragma mark - Reading

- (void)readLoop {
    NSAutoreleasePool *outerPool = [[NSAutoreleasePool alloc] init];
    char chunk[65536];
    while (__atomic_load_n(&_running, __ATOMIC_ACQUIRE)) {
        ssize_t n = read(_fd, chunk, sizeof(chunk));
        if (n == 0) break;
        if (n < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                struct pollfd pfd = { _fd, POLLIN, 0 };
                int pr = poll(&pfd, 1, 50);
                if (pr < 0 && errno == EINTR) continue;
                if (pr < 0 || (pr > 0 && (pfd.revents & (POLLERR | POLLNVAL)))) break;
                continue;
            }
            break;
        }
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        NSUInteger known = [_readBuffer length];
        [_readBuffer appendBytes:chunk length:(NSUInteger)n];
        [self consumeFramesFrom:known];
        [pool release];
    }
    __atomic_store_n(&_running, NO, __ATOMIC_RELEASE);
    [self performSelectorOnMainThread:@selector(notifyDisconnect) withObject:nil waitUntilDone:NO];
    [outerPool release];
}

- (NSUInteger)lineEndIn:(NSRange)range {
    const char *bytes = (const char *)[_readBuffer bytes];
    const char *end = range.length ? memchr(bytes + range.location, '\n', range.length) : NULL;
    return end ? (NSUInteger)(end - bytes) : NSNotFound;
}

// Looks at what is new only: a long frame comes in thousands of parts.
- (void)consumeFramesFrom:(NSUInteger)known {
    NSUInteger start = 0;
    for (;;) {
        NSUInteger lineEnd = [self lineEndIn:NSMakeRange(known, [_readBuffer length] - known)];
        if (lineEnd == NSNotFound) break;
        NSData *line = [_readBuffer subdataWithRange:NSMakeRange(start, lineEnd - start)];
        start = known = lineEnd + 1;
        if ([line length] == 0) continue;
        NSError *err = nil;
        id frame = [NSJSONSerialization JSONObjectWithData:line options:0 error:&err];
        if (![frame isKindOfClass:[NSDictionary class]]) {
            NSLog(@"[host] bad frame: %@", err);
            continue;
        }
        [self routeFrame:frame];
    }
    if (start) [_readBuffer replaceBytesInRange:NSMakeRange(0, start) withBytes:NULL length:0];
}

- (void)routeFrame:(NSDictionary *)frame {
    NSString *type = frame[@"t"];
    if ([type isEqualToString:@"res"]) {
        [_condition lock];
        id key = frame[@"id"];
        if (key) _replies[key] = frame;
        [_condition broadcast];
        [_condition unlock];
        return;
    }
    if ([type isEqualToString:@"cmd"]) {
        // Every command is answered on the main thread, which is the thread the
        // engine and AppKit run on and the one Electron answers its own
        // main-process calls on. Reading system state from the reader thread
        // instead would answer a query while a heavy page lays out, but the
        // queries worth answering that way are few and most of them are not
        // safe to make from a second thread: user defaults, bundle loading and
        // AppKit all end up being touched. The cost is that a command waits
        // behind layout.
        [_condition lock];
        [_pendingCommands addObject:frame];
        [_condition broadcast];
        [_condition unlock];
        [self performSelectorOnMainThread:@selector(drainCommands) withObject:nil waitUntilDone:NO];
        return;
    }
    NSLog(@"[host] unknown frame type: %@", type);
}

- (void)notifyDisconnect {
    if ([_delegate respondsToSelector:@selector(channelDidDisconnect:)])
        [_delegate channelDidDisconnect:self];
}

#pragma mark - Command execution

// With the lock held. A command that waits for a person stays queued while the host waits for the app: a dialog must not hold
// up an answer that may be here already. The app marks it (channel.js), but not one that it waits for itself.
- (NSUInteger)nextCommand {
    return [_pendingCommands indexOfObjectPassingTest:^BOOL(NSDictionary *command, NSUInteger at, BOOL *stop) {
        return !_waiting || ![command[@"waits"] boolValue];
    }];
}

- (void)drainCommands {
    NSAssert([NSThread isMainThread], @"drainCommands must run on the main thread");
    if (_draining) return;   // guard against re-entry from a nested pump
    _draining = YES;
    for (;;) {
        [_condition lock];
        NSUInteger next = [self nextCommand];
        NSDictionary *command = next == NSNotFound ? nil : [_pendingCommands[next] retain];
        if (command) [_pendingCommands removeObjectAtIndex:next];
        [_condition unlock];
        if (!command) break;
        [self executeCommand:command];
        [command release];
    }
    _draining = NO;
}

- (void)executeCommand:(NSDictionary *)command {
    NSString *method = command[@"m"], *outer = _command;
    _command = method;
    _commands++;
    if (EHSwitch("EH_DEBUG")) NSLog(@"[host] <- cmd %@", method);
    NSDictionary *payload = command[@"p"];
    if (![payload isKindOfClass:[NSDictionary class]]) payload = @{};
    id callId = command[@"id"];
    // A reply made before the delegate returns is written only once it has: an exception the delegate raises is still the
    // command's error.
    __block BOOL executing = YES, replied = NO;
    __block NSString *error = nil;
    __block id result = nil;
    EHReply reply = ^(id replyResult, NSString *replyError) {
        if (replied) return;
        replied = YES;
        if (executing) { result = [replyResult retain]; error = [replyError retain]; }
        else [self answerCommand:method id:callId with:replyResult error:replyError];
    };
    @try {
        [_delegate channel:self didReceiveCommand:method payload:payload reply:reply];
    } @catch (NSException *exception) {
        replied = YES;
        [error release];
        error = [[NSString alloc] initWithFormat:@"%@: %@", [exception name], [exception reason]];
    }
    executing = NO;
    _command = outer;
    [result autorelease];
    [error autorelease];
    if (replied) [self answerCommand:method id:callId with:result error:error];
}

- (void)answerCommand:(NSString *)method id:(id)callId with:(id)result error:(NSString *)error {
    if (!callId) {
        // Fire-and-forget commands have nowhere to return an error, so a failure
        // here would otherwise vanish.
        if (error) NSLog(@"[host] command %@ failed: %@", method, error);
        return;
    }
    if (!error && [self writeObject:@{@"t": @"res", @"id": callId, @"ok": @YES, @"r": (result ?: [NSNull null])}]) return;
    [self writeObject:@{@"t": @"res", @"id": callId, @"ok": @NO, @"e": error ?: @"the result is not one that JSON can hold"}];
}

#pragma mark - Synchronous calls into Node

- (id)callSync:(NSString *)method payload:(NSDictionary *)payload timeout:(NSTimeInterval)timeout {
    return [self callSync:method payload:payload timeout:timeout refused:NULL];
}

- (id)callSync:(NSString *)method payload:(NSDictionary *)payload timeout:(NSTimeInterval)timeout refused:(NSString **)refused {
    if (refused) *refused = nil;
    NSNumber *callId = @(_nextCallId++);
    if (![self writeObject:@{@"t": @"call", @"id": callId, @"m": method, @"p": (payload ?: @{})}]) return nil;
    if (![NSThread isMainThread]) return [self replyTo:callId method:method timeout:timeout refused:refused];
    CFRunLoopObserverRef watch = _waiting++ ? NULL : [self watchForModalLoopsIn:method];
    @try { return [self replyTo:callId method:method timeout:timeout refused:refused]; }
    @finally {
        if (watch) { CFRunLoopObserverInvalidate(watch); CFRelease(watch); }
        // What stayed queued has no turn of its own left if a dialog's loop ran in here
        if (--_waiting == 0) [self performSelectorOnMainThread:@selector(drainCommands) withObject:nil waitUntilDone:NO];
    }
}

// Says so if a dialog or a menu opens while the host waits for the app's answer to this method: the app then waits for a person,
// and the command that opened it should be one that "waits" (nextCommand). Such a loop runs in one of these two modes, and enters
// it anew for each event.
- (CFRunLoopObserverRef)watchForModalLoopsIn:(NSString *)method {
    __block NSUInteger told = NSNotFound;
    CFRunLoopObserverRef watch = CFRunLoopObserverCreateWithHandler(NULL, kCFRunLoopEntry, true, 0,
        ^(CFRunLoopObserverRef observer, CFRunLoopActivity activity) {
            if (told == _commands) return;
            told = _commands;
            NSLog(@"[host] %@ waits for a person, while the host waits for the app's answer to %@", _command ?: @"no command", method);
        });
    for (NSString *mode in @[NSModalPanelRunLoopMode, NSEventTrackingRunLoopMode])
        CFRunLoopAddObserver(CFRunLoopGetMain(), watch, (CFStringRef)mode);
    return watch;
}

// Inside callSync:, the commands so far, in place of whoever is running one now.
- (void)drainInside {
    BOOL wasDraining = _draining;
    _draining = NO;
    [self drainCommands];
    _draining = wasDraining;
}

- (id)replyTo:(NSNumber *)callId method:(NSString *)method timeout:(NSTimeInterval)timeout refused:(NSString **)refused {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    for (;;) {
        // Keep servicing Node's own commands so a handler that calls back in can complete.
        if ([NSThread isMainThread]) {
            [self drainInside];
            CFRunLoopRunInMode((CFStringRef)EHMainProcessWaitMode, 0, false);
        }
        [_condition lock];
        NSDictionary *reply = [[_replies objectForKey:callId] retain];
        if (reply) [_replies removeObjectForKey:callId];
        if (!reply && __atomic_load_n(&_running, __ATOMIC_ACQUIRE)) [_condition waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
        [_condition unlock];
        if (reply) {
            // The commands that Node sent before it are queued by now, if they came since the last look
            if ([NSThread isMainThread]) [self drainInside];
            id value = [[reply[@"ok"] boolValue] ? reply[@"r"] : nil retain];
            if (![reply[@"ok"] boolValue])
                NSLog(@"[host] sync call %@ failed: %@", method, reply[@"e"]);
            if (refused && [reply[@"refused"] boolValue]) *refused = [[reply[@"e"] retain] autorelease];
            [reply release];
            return [value autorelease];
        }
        if (!__atomic_load_n(&_running, __ATOMIC_ACQUIRE)) return nil;
        if ([[NSDate date] compare:deadline] == NSOrderedDescending) {
            NSLog(@"[host] sync call %@ timed out", method);
            return nil;
        }
    }
}

@end
