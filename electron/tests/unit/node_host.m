// platform: 10.9 x86_64 -- Foundation only: no window
// spec: electron/runtime/node/EHNodeHost.h -- a host for one case of node_host/, standing where the app would
//
//   usage: EH_CASE=CASE.js node_host [ARGUMENT...]     the arguments are the app's own, and reach Node as an app's would
//   environment: EH_FUSES=options,inspect     the fuses that are on; none by default
//                EH_UNFILTERED=1              leaves out EHNodeFilterEnvironment, for a control; =known, and says so
//                EH_SNAPSHOT=PATH             the startup snapshot; EH_RELEASE=RELEASE, that of the node24 in use
//                EH_LIMIT=SECONDS             how long the case has to end after it loaded; 15 by default
//                EH_UNGUARDED=1               the host was built without its guard: uv_run entered twice is no failure
//   prelude.js, beside the case, goes in front of it. The case ends with end(). Exit: its status. The harness's own
//   ends are none that a case may have: 97 no such case, 98 the host refused to start, 99 a check failed, 124 no end().
#import <Foundation/Foundation.h>
#include <mach/mach.h>
#include <pthread.h>
#include "EHNodeHost.h"

static EHNodeHost *gHost;
static NSMutableArray *gInbox;        // blocks, each one EHNodeEvent or EHNodeReply
static int gOwed, gFailures;
static BOOL gDone, gExiting, gRaise;

static void say(NSString *line) { printf("%s\n", [line UTF8String]); fflush(stdout); }
static void later(void (^item)(void)) { [gInbox addObject:[[item copy] autorelease]]; EHNodeWake(gHost); }
static void after(double seconds, void (^work)(void)) {
    CFRunLoopTimerRef timer = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + seconds, 0, 0, 0,
                                                              ^(CFRunLoopTimerRef t) { work(); });
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
    CFRelease(timer);
}
static int panelMode(double seconds) {   // how often a timer of our own fired in it
    static CFStringRef mode = CFSTR("node_host panel");
    CFRunLoopAddCommonMode(CFRunLoopGetMain(), mode);
    __block int fired = 0;
    CFRunLoopTimerRef control = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent(), 0.02, 0, 0,
                                                                ^(CFRunLoopTimerRef t) { fired++; });
    CFRunLoopAddTimer(CFRunLoopGetMain(), control, kCFRunLoopCommonModes);
    CFRunLoopRunInMode(mode, seconds, false);
    CFRunLoopTimerInvalidate(control);
    CFRelease(control);
    return fired;
}
static id counts(void) {
    EHNodeCounts c = EHNodeHostCounts(gHost);
    return @{@"turns": @(c.turns), @"refused": @(c.refused), @"nested": @(c.nested),
             @"longest": @(c.longest), @"longestCPU": @(c.longestCPU), @"depth": @(EHNodeDepth(gHost))};
}
static NSString *typeOf(id value) {   // what the host was given, which JavaScript could not tell
    if (!value) return @"nothing";
    CFTypeRef v = (CFTypeRef)value;
    CFTypeID type = CFGetTypeID(v);
    if (type == CFNullGetTypeID()) return @"null";
    if (type == CFBooleanGetTypeID()) return value == (id)kCFBooleanTrue ? @"true" : @"false";
    if (type == CFNumberGetTypeID())
        return [NSString stringWithFormat:@"%s %@", CFNumberIsFloatType(v) ? "double" : "integer", value];
    if (type == CFStringGetTypeID()) {
        NSMutableString *units = [NSMutableString stringWithString:@"string"];
        for (NSUInteger i = 0; i < [value length] && i < 8; i++) [units appendFormat:@" %x", [value characterAtIndex:i]];
        return units;
    }
    if (type == CFArrayGetTypeID()) {
        NSMutableArray *items = [NSMutableArray array];
        for (id item in value) [items addObject:typeOf(item)];
        return [NSString stringWithFormat:@"[%@]", [items componentsJoinedByString:@", "]];
    }
    NSMutableArray *items = [NSMutableArray array];
    for (id key in [[value allKeys] sortedArrayUsingSelector:@selector(compare:)])
        [items addObject:[NSString stringWithFormat:@"%@: %@", key, typeOf(value[key])]];
    return [NSString stringWithFormat:@"{%@}", [items componentsJoinedByString:@", "]];
}
static id made(void) {   // what a host could hand over that JSON could not carry, and what it could
    unichar lone[] = {'a', 0xd800, 'b'};
    return @{@"nan": @(NAN), @"infinity": @(INFINITY), @"minusZero": @(-0.0), @"yes": @YES, @"no": @NO, @"null": [NSNull null],
             @"lone": [NSString stringWithCharacters:lone length:3], @"big": @(9007199254740992LL), @"half": @0.5,
             @"int": @((char)-7), @"unsigned": @(18446744073709551615ULL), @"date": [NSDate date], @"data": [NSData data],
             @"latin": @"caf\u00e9", @"nested": @[@[@1, @{}], @"", @{@"__proto__": @1}],
             @"astral": @"\U0001F600", @"zero": [NSString stringWithFormat:@"a%Cb", (unichar)0]};
}

static id threads(void) {
    NSMutableArray *names = [NSMutableArray array];
    thread_act_array_t list;
    mach_msg_type_number_t count;
    if (task_threads(mach_task_self(), &list, &count) != KERN_SUCCESS) return nil;
    for (mach_msg_type_number_t i = 0; i < count; i++) {
        char name[64] = "";
        pthread_t thread = pthread_from_mach_thread_np(list[i]);
        if (thread) pthread_getname_np(thread, name, sizeof name);
        [names addObject:@(name)];
        mach_port_deallocate(mach_task_self(), list[i]);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)list, count * sizeof *list);
    return names;
}

static id run(int kind, int64_t identifier, NSString *method, id payload, int *status, NSString **error) {
    if ([method isEqual:@"check"]) {
        if (![payload[@"ok"] boolValue]) { gFailures++; say([@"failed: " stringByAppendingString:payload[@"text"]]); }
    } else if ([method isEqual:@"say"]) say(payload);
    else if ([method isEqual:@"end"]) gDone = YES;
    else if ([method isEqual:@"echo"]) return payload;
    else if ([method isEqual:@"typeOf"]) return typeOf(payload);
    else if ([method isEqual:@"made"]) return made();
    else if ([method isEqual:@"counts"]) return counts();
    else if ([method isEqual:@"threads"]) return threads();
    else if ([method isEqual:@"what"]) return [NSString stringWithFormat:@"%d %lld", kind, identifier];
    else if ([method isEqual:@"fail"]) { *status = EHNodeFailed; *error = payload; }
    else if ([method isEqual:@"late"]) { *status = EHNodeLate; later(^{ EHNodeReply(gHost, 0, NULL, CFSTR("too late")); }); }
    else if ([method isEqual:@"request"]) {
        CFTypeRef result = NULL;
        char *text = NULL;
        int answer = EHNodeRequest(gHost, [payload[@"method"] UTF8String], (CFTypeRef)payload[@"payload"], &result, &text);
        id given = @{@"status": @(answer), @"type": typeOf((id)result), @"value": (id)result ?: [NSNull null],
                     @"error": text ? @(text) : [NSNull null], @"depth": @(EHNodeDepth(gHost))};
        if (result) CFRelease(result);
        free(text);
        return given;
    } else if ([method isEqual:@"emit"]) {   // [[name, payload], ...]: all in the inbox at once
        for (NSArray *event in payload)
            later(^{ EHNodeEvent(gHost, [event[0] UTF8String], [event count] > 1 ? (CFTypeRef)event[1] : NULL); });
    } else if ([method isEqual:@"emitNow"]) EHNodeEvent(gHost, "now", NULL);
    else if ([method isEqual:@"emitAfter"]) after([payload doubleValue], ^{
        // The run loop's own callback, not idle: what a notification from Cocoa does.
        double start = CFAbsoluteTimeGetCurrent();
        EHNodeEvent(gHost, "after", (CFTypeRef)@(start));
    });
    else if ([method isEqual:@"raiseInIdle"]) gRaise = YES;
    else if ([method isEqual:@"dialogSoon"]) after(0.02, ^{
        double start = CFAbsoluteTimeGetCurrent();
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.4, false);
        say(CFAbsoluteTimeGetCurrent() - start > 0.39 ? @"dialog whole" : @"dialog cut short");
    });
    else if ([method isEqual:@"nestAwake"]) {   // as nest, and libuv is woken in it
        id before = counts();
        after(0.02, ^{ EHNodeWake(gHost); });
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, [payload doubleValue], false);
        return @[before, counts()];
    } else if ([method isEqual:@"nest"]) {   // a modal run: this frame stays on the stack
        id before = counts();
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, [payload doubleValue], false);
        return @[before, counts()];
    } else { *status = EHNodeFailed; *error = [@"no command " stringByAppendingString:method]; }
    return nil;
}
static void runAsync(int64_t identifier, NSString *method, id payload) {
    void (^reply)(NSString *, id) = ^(NSString *error, id value) {
        later(^{ gOwed--; EHNodeReply(gHost, identifier, [error UTF8String], (CFTypeRef)value); });
    };
    gOwed++;
    if ([method isEqual:@"after"]) after([payload doubleValue], ^{ reply(nil, @"waited"); });
    else if ([method isEqual:@"thread"]) {   // nothing but EHNodeWake says that there is a reply
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)([payload doubleValue] * NSEC_PER_SEC)),
                       dispatch_get_global_queue(0, 0), ^{
            @autoreleasepool {
                // The harness's main thread is asleep in its run loop, so nothing else touches the inbox now.
                [gInbox addObject:[[^{ gOwed--; EHNodeReply(gHost, identifier, NULL, CFSTR("woken")); } copy] autorelease]];
                EHNodeWake(gHost);
            }
        });
    } else if ([method isEqual:@"idleTurns"]) {   // the turns Node takes in a second in which nothing happens
        after(0.3, ^{
            unsigned long start = EHNodeHostCounts(gHost).turns;
            after(1, ^{ reply(nil, @(EHNodeHostCounts(gHost).turns - start)); });
        });
    } else if ([method isEqual:@"panelMode"]) {
        // The inbox runs it, so no JavaScript is on the stack; its reply is there before anything of Node's can catch up.
        later(^{ int fired = panelMode([payload doubleValue]); gOwed--; EHNodeReply(gHost, identifier, NULL, (CFTypeRef)@(fired)); });
    } else if ([method isEqual:@"modalFromIdle"]) {   // a dialog run from the inbox: Node must go on under it
        [gInbox addObject:[[^{
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.3, false);
            say(@"modal over");
        } copy] autorelease]];
        reply(nil, nil);
    } else {
        int status = EHNodeDone;
        NSString *error = nil;
        id value = run(EHNodeAsyncCall, identifier, method, payload, &status, &error);
        reply(status == EHNodeDone ? nil : error, value);
    }
}

static int command(void *context, int kind, int64_t identifier, const char *name, CFTypeRef payload, CFTypeRef *result,
                   char **error) {
    @autoreleasepool {
        if (gExiting) { gFailures++; say([NSString stringWithFormat:@"failed: %s came after the exit began", name]); }
        if (kind == EHNodeAsyncCall) { runAsync(identifier, @(name), (id)payload); return EHNodeDone; }
        int status = EHNodeDone;
        NSString *text = nil;
        id value = run(kind, identifier, @(name), (id)payload, &status, &text);
        if (kind == EHNodePost) return EHNodeDone;
        if (value) *result = CFRetain((CFTypeRef)value);
        if (text) *error = strdup([text UTF8String]);
        return status;
    }
}
static BOOL gRaising;   // the main loop is there to catch it
static int idle(void *context) {
    @autoreleasepool {
        while ([gInbox count] && EHNodeDepth(gHost) == 0) {
            void (^item)(void) = [gInbox[0] retain];
            [gInbox removeObjectAtIndex:0];
            item();
            [item release];
        }
        if (gRaise && gRaising) [NSException raise:NSGenericException format:@"out of idle"];
        return gOwed + (int)[gInbox count];
    }
}
static void exiting(void *context, int code) {
    gExiting = YES;
    fprintf(stderr, "ending at %.3f\n", CFAbsoluteTimeGetCurrent() + kCFAbsoluteTimeIntervalSince1970);
    if (!getenv("EH_UNGUARDED") && EHNodeHostCounts(gHost).nested) { gFailures++; say(@"failed: uv_run was entered twice"); }
    say([NSString stringWithFormat:@"exiting %d", code]);
    EHNodeEvent(gHost, "never", NULL);   // does nothing now
}

int main(int argc, char **argv) {
    @autoreleasepool {
        gInbox = [NSMutableArray new];
        NSString *fuses = @(getenv("EH_FUSES") ?: ""), *path = @(getenv("EH_CASE") ?: "");
        unsigned flags = ([fuses rangeOfString:@"options"].length ? EHFuseNodeOptions : 0)
            | ([fuses rangeOfString:@"inspect"].length ? EHFuseInspect : 0);
        char *error = NULL;
        EHNodeKept kept;
        memset(&kept, 0, sizeof kept);
        if (!getenv("EH_UNFILTERED")) EHNodeFilterEnvironment(EHNodeFilterApp, flags, &kept, &error);
        else if (strcmp(getenv("EH_UNFILTERED"), "1") == 0) {   // it says it was, or Node would not start
            kept.mode = EHNodeFilterApp;
            kept.flags = flags;
            for (int i = 0; i < EHNodeKeptCount; i++) kept.variables[i].name = "";
        }

        EHNodeFacts facts;
        memset(&facts, 0, sizeof facts);
        strlcpy(facts.snapshot, getenv("EH_SNAPSHOT") ?: "", sizeof facts.snapshot);
        strlcpy(facts.release, getenv("EH_RELEASE") ?: "", sizeof facts.release);
        EHNodeCallbacks callbacks = {NULL, command, idle, exiting};
        double start = CFAbsoluteTimeGetCurrent();
        gHost = EHNodeHostCreate(&facts, argc, argv, &kept, callbacks, &error);
        if (!gHost) { say([NSString stringWithFormat:@"refused: %s", error]); return 98; }
        if (getenv("EH_TIMING")) fprintf(stderr, "started in %.0f ms\n", (CFAbsoluteTimeGetCurrent() - start) * 1000);

        NSString *prelude = [[path stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"prelude.js"];
        NSString *body = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
        if (!body) { say([@"no case " stringByAppendingString:path]); return 97; }
        // On one line, so that a line number in an error is the case's own
        prelude = [[NSString stringWithContentsOfFile:prelude encoding:NSUTF8StringEncoding error:NULL]
                   stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
        NSDictionary *settings = @{@"cases": [path stringByDeletingLastPathComponent], @"three": @3};
        int loaded = EHNodeHostRun(gHost, [[prelude stringByAppendingString:body] UTF8String], settings);
        say([NSString stringWithFormat:@"loaded %d", loaded]);
        if (loaded < 0) EHNodeHostEnd(gHost, gFailures ? 99 : 0);   // nothing of the case is there to go on
        later(^{ EHNodeEvent(gHost, "ready", (CFTypeRef)@(loaded)); });

        double ended = CFAbsoluteTimeGetCurrent() + (getenv("EH_LIMIT") ? atof(getenv("EH_LIMIT")) : 15);
        while (!gDone && CFAbsoluteTimeGetCurrent() < ended) {
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
            if (!gRaise) continue;
            // Not from a callout of the run loop's, which would leave this one in a state only AppKit repairs
            @try { gRaising = YES; EHNodeEvent(gHost, "nothing", NULL); }
            @catch (NSException *e) { say(@"raised and caught"); }
            gRaise = gRaising = NO;
            EHNodeEvent(gHost, "raised", NULL);
        }
        if (!gDone) { say(@"failed: the case never ended"); fflush(stdout); _exit(124); }
        int code = EHNodeHostStop(gHost);
        EHNodeHostEnd(gHost, gFailures ? 99 : code);
    }
}
