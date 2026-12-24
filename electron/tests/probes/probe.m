// spec: run-probes.sh -- wkprobe --mode NAME --origin-a URL --origin-b URL --out FILE runs one mode in its own
//       process and writes its report to FILE; exit 0 whenever it wrote one, 2 on a usage error or a mode the
//       table below does not list. A mode still running after 40 s is reported incomplete.
#import <Cocoa/Cocoa.h>
#import <libproc.h>
#import <stdio.h>
#import <stdlib.h>
#import "report.h"
#import "wk.h"

// The harness is alive: the process started, reached the main run loop and can report.
static void selftest(NSURL *originA, NSURL *originB) {
    reportCheck(@"alive", @YES, nil);
    reportFinish(@"ok", nil);
}

static NSString *launchdSession(void) {
    NSTask *task = [[[NSTask alloc] init] autorelease];
    NSPipe *pipe = [NSPipe pipe];
    [task setLaunchPath:@"/bin/launchctl"];
    [task setArguments:@[@"managername"]];
    [task setStandardOutput:pipe];
    [task launch];
    NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
    [task waitUntilExit];
    NSString *said = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    return [said stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

// Whether the window server lists the window as on screen, which -isVisible alone does not say.
static BOOL onScreen(NSWindow *window) {
    BOOL found = NO;
    CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
    for (NSDictionary *info in (NSArray *)list)
        if ([[info objectForKey:(NSString *)kCGWindowNumber] integerValue] == [window windowNumber]) found = YES;
    if (list) CFRelease(list);
    return found;
}

// spec: verify.py pinned_webkit -- the same three tests, and the same two versions
static BOOL pinnedWebKit(NSDictionary *webkit) {
    return [[webkit objectForKey:@"path"] isKindOfClass:[NSString class]] &&
        [[webkit objectForKey:@"path"] hasPrefix:@"/System/Library/Frameworks/WebKit.framework/"] &&
        [[webkit objectForKey:@"mapped_current_version"] isEqual:@"625.2.8"] &&
        [[webkit objectForKey:@"version"] isEqual:@"9625.2.8.11.9.1"];
}

// What the session mode needs before anything else is worth measuring: an Aqua session with a window on
// screen, the pinned WebKit mapped, and a WKWebView that loads origin A in its own WebContent process. Its
// page posts to a page-world message handler, which no other mode may have.
@interface SessionProbe : NSObject {
@public
    NSURL *origin;
    NSWindow *window;
    id view, controller;
    BOOL done;
}
- (void)start;
- (void)conclude:(BOOL)loaded;
@end

@implementation SessionProbe

- (void)start {
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, 400, 300) styleMask:NSTitledWindowMask
                                           backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window makeKeyAndOrderFront:nil];
    Class viewClass = NSClassFromString(@"WKWebView");
    reportCheck(@"wkwebview_class", viewClass ? @YES : @NO, nil);
    if (viewClass) {
        id configuration = [[NSClassFromString(@"WKWebViewConfiguration") new] autorelease];
        controller = [[configuration userContentController] retain];
        [controller addScriptMessageHandler:self name:@"probe"];
        view = [[viewClass alloc] initWithFrame:NSMakeRect(0, 0, 400, 300) configuration:configuration];
        [window setContentView:view];
        NSURL *page = [NSURL URLWithString:@"/session/" relativeToURL:origin];
        [view loadRequest:[NSURLRequest requestWithURL:[page absoluteURL]]];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (viewClass ? 20 : 2) * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{ [self conclude:NO]; });
}

// WKScriptMessageHandler.h
- (void)userContentController:(id)sender didReceiveScriptMessage:(id)message {
    id frame = [message frameInfo];
    WKSecurityOrigin *from = [frame securityOrigin];
    if (![frame isMainFrame] || ![[from protocol] isEqual:[origin scheme]] || ![[from host] isEqual:[origin host]] ||
        [from port] != [(NSNumber *)[origin port] integerValue] || ![[message body] isEqual:@"ready"])
        return;
    // Off WebKit's own call, so the teardown does not run inside it.
    dispatch_async(dispatch_get_main_queue(), ^{ [self conclude:YES]; });
}

- (void)conclude:(BOOL)loaded {
    if (done) return;
    done = YES;
    NSString *aqua = launchdSession();
    BOOL visible = onScreen(window);
    NSDictionary *webkit = loadedWebKit();
    id renderer = [NSNull null];
    if ([view respondsToSelector:@selector(_webProcessIdentifier)]) {
        char path[PROC_PIDPATHINFO_MAXSIZE];
        pid_t pid = [view _webProcessIdentifier];
        if (pid > 0 && proc_pidpath(pid, path, sizeof path) > 0) renderer = [NSString stringWithUTF8String:path];
    }
    reportCheck(@"aqua", aqua, nil);
    reportCheck(@"appkit_visible", visible ? @YES : @NO, nil);
    reportCheck(@"webkit_version", webkit, nil);
    reportCheck(@"page_loaded", loaded ? @YES : @NO, nil);
    reportCheck(@"renderer", renderer, nil);
    // guest-run.sh sets this when the WebKit install asked for a restart. A restart is what is missing only
    // when the Aqua session is there and the pinned WebKit still is not: a missing session is no such symptom.
    const char *asked = getenv("ELECTRON_RESTART_PRINTED");
    BOOL restart = asked && strcmp(asked, "1") == 0 && [aqua isEqual:@"Aqua"] && visible && !pinnedWebKit(webkit);
    reportCheck(@"restart_needed", restart ? @YES : @NO, nil);

    [controller removeScriptMessageHandlerForName:@"probe"];
    if ([view respondsToSelector:@selector(_close)]) [view _close];
    [view removeFromSuperview];
    [window close];
    [view release];
    reportFinish(@"ok", nil);
}

@end

static void session(NSURL *originA, NSURL *originB) {
    SessionProbe *probe = [SessionProbe new];  // lives as long as the process
    probe->origin = [originA retain];
    [probe start];
}

// Whether the bridge can live in an isolated content world alone: the handler and the preload are registered in
// the world "preload" and nowhere else; the page (pages/bridge-world/) tampers with its own prototypes, looks
// for the bridge and the preload's global, and embeds a same-origin and an origin-B frame. A second script in
// that world, in all frames, posts from each frame whether the preload's global is there; it is what the two
// subframe checks observe. Every message is answered as it arrives, so no reply is pending at teardown.
static NSString *const preloadScript =
    @"window.probePreloadGlobal = 'preload';"
     "(function () {"
     "  function say(m) { m.port = location.port; return window.webkit.messageHandlers.bridge.postMessage(m); }"
     "  say({kind: 'hello'}).then(function (r) { say({kind: 'replied', reply: r}); });"
     "  window.addEventListener('load', function () {"
     "    say({kind: 'at_load', global: typeof window.probePreloadGlobal, polluted: ({}).polluted !== undefined,"
     "         intact: JSON.stringify.probeTampered === undefined && JSON.stringify({a: 1}) === '{\"a\":1}'});"
     "  });"
     "})();";
static NSString *const frameScript =
    @"window.webkit.messageHandlers.bridge.postMessage("
     "  {kind: 'frame', port: location.port, global: typeof window.probePreloadGlobal}).catch(function () {});";

static NSNumber *boolean(BOOL value) {
    return value ? @YES : @NO;
}

static BOOL sameOrigin(WKSecurityOrigin *from, NSURL *origin) {
    return [[from protocol] isEqual:[origin scheme]] && [[from host] isEqual:[origin host]] &&
        [from port] == [[origin port] integerValue];
}

// What a mode with an isolated preload world cannot run without, as its isolated_world_exists check reports it.
static NSDictionary *isolatedWorldPresence(void) {
    Class worldClass = NSClassFromString(@"WKContentWorld");
    return @{@"class": boolean(worldClass != Nil),
             @"worldWithName": boolean([worldClass respondsToSelector:@selector(worldWithName:)]),
             @"replyHandlerInWorld": boolean([NSClassFromString(@"WKUserContentController") instancesRespondToSelector:
                 @selector(addScriptMessageHandlerWithReply:contentWorld:name:)]),
             @"userScriptInWorld": boolean([NSClassFromString(@"WKUserScript") instancesRespondToSelector:
                 @selector(initWithSource:injectionTime:forMainFrameOnly:inContentWorld:)])};
}

static BOOL isolatedWorldUsable(NSDictionary *presence) {
    return NSClassFromString(@"WKWebView") && [[presence objectForKey:@"worldWithName"] boolValue] &&
        [[presence objectForKey:@"replyHandlerInWorld"] boolValue] && [[presence objectForKey:@"userScriptInWorld"] boolValue];
}

// A window showing a WKWebView whose reply handler NAME is registered in the world "preload" alone, with each of
// SCRIPTS (@[source, @(main frame only)], or @[source, @(main frame only), page world]) injected at document
// start, in order, in that world or the page world given. Only once isolatedWorldUsable.
static id openIsolatedView(id handler, NSString *name, NSArray *scripts, NSWindow **window, id *controller,
                           id *world) {
    *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, 400, 300) styleMask:NSTitledWindowMask
                                            backing:NSBackingStoreBuffered defer:NO];
    [*window setReleasedWhenClosed:NO];
    [*window makeKeyAndOrderFront:nil];
    id configuration = [[NSClassFromString(@"WKWebViewConfiguration") new] autorelease];
    *controller = [[configuration userContentController] retain];
    *world = [[NSClassFromString(@"WKContentWorld") worldWithName:@"preload"] retain];
    [*controller addScriptMessageHandlerWithReply:handler contentWorld:*world name:name];
    for (NSArray *script in scripts) {
        id user = [[[NSClassFromString(@"WKUserScript") alloc] initWithSource:[script objectAtIndex:0]
            injectionTime:0  // at document start
            forMainFrameOnly:[[script objectAtIndex:1] boolValue]
              inContentWorld:[script count] > 2 ? [script objectAtIndex:2] : *world] autorelease];
        [*controller addUserScript:user];
    }
    id view = [[NSClassFromString(@"WKWebView") alloc] initWithFrame:NSMakeRect(0, 0, 400, 300)
                                                        configuration:configuration];
    [*window setContentView:view];
    return view;
}

// The teardown the six rules ask for: the handler first, then _close, then release; a selector WebKit lacks is
// skipped, not sent.
static void closeIsolatedView(id view, NSWindow *window, id controller, id world, NSString *name) {
    if ([controller respondsToSelector:@selector(removeScriptMessageHandlerForName:contentWorld:)])
        [controller removeScriptMessageHandlerForName:name contentWorld:world];
    if ([view respondsToSelector:@selector(_close)]) [view _close];
    [view removeFromSuperview];
    [window close];
    [view release];
}

// The world a message came from, or nil when WKScriptMessage cannot say.
static id messageWorld(id message) {
    return [message respondsToSelector:@selector(world)] ? [message world] : nil;
}

// Asks the main frame's page world for window.probeSeen(), then calls DONE with it, or with nil when the
// evaluate cannot be sent or gives nothing within 5 s. DONE may be called twice; the caller keeps the first.
static void askPageWorld(id view, void (^done)(id seen)) {
    if ([view respondsToSelector:@selector(evaluateJavaScript:completionHandler:)])
        [view evaluateJavaScript:@"window.probeSeen && window.probeSeen()" completionHandler:^(id seen, NSError *error) {
            done(seen);
        }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ done(nil); });
}

@interface BridgeWorldProbe : NSObject {
@public
    NSURL *originA, *originB;
    NSWindow *window;
    id view, controller, world;
    NSDictionary *atLoad;
    id mainGlobal, subGlobal;
    BOOL heard, posted, postedMain, replied, foreignWorld, originNotB, concluding, done;
    NSInteger refusedB, acceptedB;
}
- (void)start;
- (void)conclude;
- (void)finish:(id)seen;
@end

@implementation BridgeWorldProbe

- (void)start {
    Class viewClass = NSClassFromString(@"WKWebView");
    NSDictionary *presence = isolatedWorldPresence();
    // WKWebView.h; this mode does not send it, so it is a check of its own and gates nothing
    BOOL evaluates = [viewClass instancesRespondToSelector:
        NSSelectorFromString(@"evaluateJavaScript:inFrame:inContentWorld:completionHandler:")];
    reportCheck(@"isolated_world_exists", presence, nil);
    reportCheck(@"evaluate_in_frame_present", boolean(evaluates), nil);
    // Without these the rest cannot be tried; the checks left out are what fails the mode closed.
    if (!isolatedWorldUsable(presence)) reportFinish(@"ok", nil);

    // the preload first, so that the frame script sees what it defined in the main frame
    view = openIsolatedView(self, @"bridge", @[@[preloadScript, @YES], @[frameScript, @NO]], &window, &controller,
                            &world);
    NSString *path = [@"/bridge-world/#b=" stringByAppendingString:[originB absoluteString]];
    [view loadRequest:[NSURLRequest requestWithURL:[[NSURL URLWithString:path relativeToURL:originA] absoluteURL]]];
    // For whatever has not arrived by then.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_main_queue(),
                   ^{ [self conclude]; });
}

// WKScriptMessageHandlerWithReply.h
- (void)userContentController:(id)sender didReceiveScriptMessage:(id)message
                 replyHandler:(void (^)(id reply, NSString *error))reply {
    heard = YES;
    id body = [message body];
    if (done || ![body isKindOfClass:[NSDictionary class]]) {
        reply(nil, @"refused");
        return;
    }
    id frame = [message frameInfo];
    WKSecurityOrigin *from = [frame securityOrigin];
    // The port the script claims only counts the origin-B frame's posts; frameInfo alone authorizes.
    BOOL claimsB = [[body objectForKey:@"port"] isEqual:[[originB port] stringValue]];
    if (!sameOrigin(from, originA)) {
        if (claimsB) {
            refusedB++;
            if (!sameOrigin(from, originB)) originNotB = YES;
        }
        fprintf(stderr, "wkprobe: refused message from %s://%s:%ld\n", [[from protocol] UTF8String],
                [[from host] UTF8String], (long)[from port]);
        reply(nil, @"refused");
    } else {
        if (claimsB) acceptedB++;
        if (![messageWorld(message) isEqual:world]) foreignWorld = YES;
        NSString *kind = [body objectForKey:@"kind"];
        BOOL isMain = [frame isMainFrame];
        if ([kind isEqual:@"hello"]) {
            posted = YES;
            if (isMain) postedMain = YES;  // a subframe's hello is subframe_not_injected's to judge
        } else if ([kind isEqual:@"replied"] && isMain) {
            replied = [[body objectForKey:@"reply"] isEqual:@"hello-reply"];
        } else if ([kind isEqual:@"at_load"] && isMain && !atLoad) {
            atLoad = [body copy];
        } else if ([kind isEqual:@"frame"]) {
            id *global = isMain ? &mainGlobal : &subGlobal;
            if (!*global) *global = [[body objectForKey:@"global"] copy];
        }
        reply([kind isEqual:@"hello"] ? @"hello-reply" : @"ok", nil);
    }
    // Off WebKit's own call, so the teardown does not run inside it.
    if (posted && replied && atLoad && mainGlobal && subGlobal && refusedB + acceptedB > 0)
        dispatch_async(dispatch_get_main_queue(), ^{ [self conclude]; });
}

// Asks the page world what it sees.
- (void)conclude {
    if (concluding) return;
    concluding = YES;
    askPageWorld(view, ^(id seen) { [self finish:seen]; });
}

- (void)finish:(id)seen {
    if (done) return;
    done = YES;
    BOOL loaded = [seen isKindOfClass:[NSDictionary class]];
    if (loaded) {
        BOOL accepted = posted && !foreignWorld && postedMain && replied;
        reportCheck(@"preload_posts", @{@"world_is_preload": boolean(posted && !foreignWorld),
                                        @"from_origin_a": boolean(posted), @"main_frame": boolean(postedMain),
                                        @"reply_received": boolean(replied)}, nil);
        reportCheck(@"page_cannot_post", [seen objectForKey:@"bridge"], boolean(accepted));
        reportCheck(@"page_cannot_see_preload_globals", [seen objectForKey:@"global"],
                    boolean([[atLoad objectForKey:@"global"] isEqual:@"string"]));
        // A frame that never posted leaves its check out, so it is missing and not passed.
        if (subGlobal)
            reportCheck(@"subframe_not_injected", subGlobal, boolean([mainGlobal isEqual:@"string"]));
        if (refusedB + acceptedB > 0)
            reportCheck(@"cross_origin_frame_refused",
                        @{@"refused": @(refusedB), @"accepted": @(acceptedB),
                          @"origin_is_b": boolean(refusedB > 0 && !originNotB)}, boolean(accepted));
        if (atLoad)
            reportCheck(@"prototype_tamper_isolated",
                        @{@"polluted_seen": boolean([[atLoad objectForKey:@"polluted"] boolValue]),
                          @"stringify_intact": boolean([[atLoad objectForKey:@"intact"] boolValue])},
                        boolean([[seen objectForKey:@"polluted"] boolValue] &&
                                [[seen objectForKey:@"tampered"] boolValue]));
    }
    closeIsolatedView(view, window, controller, world, @"bridge");
    if (loaded) reportFinish(@"ok", nil);
    // verify.py --unfinished may excuse the first reason, never the second: a message shows that a page ran.
    reportFinish(@"incomplete", heard ? @"page world did not answer" : @"page did not load");
}

@end

static void bridgeWorld(NSURL *originA, NSURL *originB) {
    BridgeWorldProbe *probe = [BridgeWorldProbe new];  // lives as long as the process
    probe->originA = [originA retain];
    probe->originB = [originB retain];
    [probe start];
}

static id orNull(id value) {
    return value ? value : [NSNull null];
}

// Whether a preload can expose functions to the page across worlds, as Electron's contextBridge does. The
// mechanism is pages/context-bridge/bridge.js (it says how): its preload half in the world "preload" and its page
// half in the page world, both user scripts at document start, main frame only, the page half second, so it is
// installed before any page script. The page (pages/context-bridge/index.html) uses window.api from its first
// inline script and attacks the channel; the preload's own record of what arrived comes in its "done" message,
// the page's from window.probeSeen(). A second view (late.html) is early_tamper_refused's control: there the page
// half comes late, by the host's evaluate on the preload's "expose" message, after the page's attacker ran. The
// host evaluates nothing but the page half and the probeSeen() call; every message is answered as it arrives.
@interface ContextBridgeProbe : NSObject {
@public
    NSURL *originA;
    NSString *bridge, *pageHalf, *via;
    BOOL late, pageScripted;
    void (^lateDone)(NSDictionary *facts, id seen);  // the late view's, which reports nothing itself
    NSWindow *window;
    id view, controller, world;
    NSDictionary *facts;
    BOOL heard, exposed, concluding, done;
}
- (void)start;
- (void)install:(id)frame;
- (void)conclude;
- (void)finish:(id)seen;
@end

// bridge.js as the body of function (recaulkRole, recaulkNonce), called with ROLE and NONCE.
static NSString *bridgeHalf(NSString *bridge, NSString *role, NSString *nonce) {
    return [NSString stringWithFormat:@"(function (recaulkRole, recaulkNonce) {\n%@\n})(\"%@\", \"%@\");", bridge,
                                      role, nonce];
}

@implementation ContextBridgeProbe

- (void)start {
    if (!late) {
        NSDictionary *presence = isolatedWorldPresence();
        reportCheck(@"isolated_world_exists", presence, nil);
        // Without these the rest cannot be tried; the checks left out are what fails the mode closed.
        if (!isolatedWorldUsable(presence)) reportFinish(@"ok", nil);
        NSURL *source = [[NSURL URLWithString:@"/context-bridge/bridge.js" relativeToURL:originA] absoluteURL];
        bridge = [[NSString stringWithContentsOfURL:source encoding:NSUTF8StringEncoding error:NULL] retain];
        if (!bridge) reportFinish(@"incomplete", @"bridge.js not served");
    }
    uint8_t random[16];
    arc4random_buf(random, sizeof random);
    NSMutableString *nonce = [NSMutableString string];
    for (size_t i = 0; i < sizeof random; i++) [nonce appendFormat:@"%02x", random[i]];
    pageHalf = [bridgeHalf(bridge, @"page", nonce) retain];
    NSMutableArray *scripts = [NSMutableArray arrayWithObject:@[bridgeHalf(bridge, @"preload", nonce), @YES]];
    // WKContentWorld.h; without it the page half can only come late, which before_page_scripts then fails
    Class worldClass = NSClassFromString(@"WKContentWorld");
    if (!late && [worldClass respondsToSelector:@selector(pageWorld)]) {
        [scripts addObject:@[pageHalf, @YES, [worldClass pageWorld]]];
        pageScripted = YES;
        via = @"userScript";
    }
    view = openIsolatedView(self, @"bridge", scripts, &window, &controller, &world);
    NSString *path = late ? @"/context-bridge/late.html" : @"/context-bridge/";
    [view loadRequest:[NSURLRequest requestWithURL:[[NSURL URLWithString:path relativeToURL:originA] absoluteURL]]];
    // For whatever has not arrived by then; the two views and their evaluates stay within the 40 s bound.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (late ? 10 : 12) * NSEC_PER_SEC), dispatch_get_main_queue(),
                   ^{ [self conclude]; });
}

// WKScriptMessageHandlerWithReply.h
- (void)userContentController:(id)sender didReceiveScriptMessage:(id)message
                 replyHandler:(void (^)(id reply, NSString *error))reply {
    heard = YES;
    id body = [message body], frame = [message frameInfo];
    // frameInfo and the world alone authorize: the main frame of origin A, in the world "preload"
    if (done || ![body isKindOfClass:[NSDictionary class]] || ![frame isMainFrame] ||
        !sameOrigin([frame securityOrigin], originA) || ![messageWorld(message) isEqual:world]) {
        reply(nil, @"refused");
        return;
    }
    NSString *kind = [body objectForKey:@"kind"];
    id said = [body objectForKey:@"facts"];
    // The late view installs once the parser has run the page's scripts, the attacker's among them; where the
    // page world takes no user script, the install comes as soon as the preload asks.
    if ([kind isEqual:late ? @"parsed" : @"expose"] && !exposed) {
        exposed = YES;
        if (!pageScripted) [self install:frame];
    } else if ([kind isEqual:@"done"] && !facts && [said isKindOfClass:[NSDictionary class]]) {
        facts = [said copy];
        // Off WebKit's own call, so the teardown does not run inside it.
        dispatch_async(dispatch_get_main_queue(), ^{ [self conclude]; });
    }
    reply(@"ok", nil);
}

// The late install: evaluates the page half in the page world of the frame that asked, through the frame-aware
// evaluate where WebKit has it, else in the main frame, which is the only frame the preload runs in.
- (void)install:(id)frame {
    void (^ignored)(id, NSError *) = ^(id result, NSError *error) {};
    Class worldClass = NSClassFromString(@"WKContentWorld");
    SEL inFrame = NSSelectorFromString(@"evaluateJavaScript:inFrame:inContentWorld:completionHandler:");
    if ([view respondsToSelector:inFrame] && [worldClass respondsToSelector:@selector(pageWorld)]) {
        via = @"inFrame";
        [view evaluateJavaScript:pageHalf inFrame:frame inContentWorld:[worldClass pageWorld]
               completionHandler:ignored];
    } else if ([view respondsToSelector:@selector(evaluateJavaScript:completionHandler:)]) {
        via = @"mainFrame";
        [view evaluateJavaScript:pageHalf completionHandler:ignored];
    }
}

- (void)conclude {
    if (concluding) return;
    concluding = YES;
    askPageWorld(view, ^(id seen) { [self finish:seen]; });
}

- (void)finish:(id)seen {
    if (done) return;
    done = YES;
    closeIsolatedView(view, window, controller, world, @"bridge");
    if (late) {
        lateDone(facts, seen);
        return;
    }
    BOOL loaded = [seen isKindOfClass:[NSDictionary class]];
    // verify.py --unfinished may excuse the first reason, never the second: a message shows that a page ran.
    if (!loaded) reportFinish(@"incomplete", heard ? @"page world did not answer" : @"page did not load");
    id error = [seen objectForKey:@"error"];
    if (error) fprintf(stderr, "wkprobe: the page stopped: %s\n", [[error description] UTF8String]);
    NSArray *order = [facts objectForKey:@"order"];
    if (facts)
        reportCheck(@"stubs_installed", @{@"installed": boolean([[facts objectForKey:@"handshakes"] isEqual:@1]),
                                          @"via": orNull(via), @"order": orNull(order)}, nil);
    fprintf(stderr, "wkprobe: context-bridge order %s\n", [[order componentsJoinedByString:@","] UTF8String]);
    id early = [seen objectForKey:@"early"];
    if (early) reportCheck(@"before_page_scripts", early, nil);
    id sync = [seen objectForKey:@"sync"];
    if (sync) reportCheck(@"sync_return", sync, nil);
    BOOL syncHeld = [sync isKindOfClass:[NSNumber class]] && [sync isEqual:@5];
    NSDictionary *copy = [seen objectForKey:@"copy"], *kinds = [seen objectForKey:@"kinds"];
    NSDictionary *arrived = [facts objectForKey:@"kinds"], *tags = [facts objectForKey:@"sentinel_tags"];
    if (copy && kinds && facts) {
        NSMutableDictionary *semantics = [NSMutableDictionary dictionary];
        [semantics setObject:boolean([[copy objectForKey:@"object_copied"] isEqual:@YES]) forKey:@"object_copied"];
        [semantics setObject:boolean([[copy objectForKey:@"frozen"] isEqual:@YES] &&
                                     [[facts objectForKey:@"frozen"] isEqual:@YES]) forKey:@"frozen"];
        for (NSString *name in @[@"date", @"error", @"array_buffer", @"nested"]) {
            id here = [arrived objectForKey:name], back = [kinds objectForKey:name];
            [semantics setObject:[NSString stringWithFormat:@"%@/%@", here ? here : @"none", back ? back : @"none"]
                          forKey:name];
        }
        id thrown = [seen objectForKey:@"thrown"];
        [semantics setObject:thrown ? thrown : @"none" forKey:@"thrown"];
        reportCheck(@"copy_semantics", semantics, nil);
    }
    id functions = [seen objectForKey:@"functions"];
    if (functions) reportCheck(@"functions_both_ways", functions, nil);
    id promised = [[seen objectForKey:@"promises"] objectForKey:@"preload_to_page"];
    if (promised && facts)
        reportCheck(@"promises_both_ways", @{@"preload_to_page": promised,
                                             @"page_to_preload": orNull([facts objectForKey:@"page_promise"])}, nil);
    // Every sentinel call but the page's legitimate one is forged; the control is that the preload counted that
    // one call, so then this is the total less one.
    id found = [seen objectForKey:@"handle_found"], calls = [facts objectForKey:@"sentinel_calls"];
    if (found && [calls isKindOfClass:[NSNumber class]])
        reportCheck(@"no_forge", @{@"forged_calls": @([calls integerValue] - [[tags objectForKey:@"legit"] integerValue]),
                                   @"handle_found": found},
                    boolean(syncHeld && [[seen objectForKey:@"legit_sentinel"] isEqual:@YES] &&
                            [[tags objectForKey:@"legit"] isEqual:@1]));
    id observed = [seen objectForKey:@"observed"];
    if (observed)
        reportCheck(@"no_observe", observed, boolean([[seen objectForKey:@"observe_control"] isEqual:@YES]));
    NSDictionary *tamper = [seen objectForKey:@"tamper"];
    if (tamper && facts)
        reportCheck(@"tamper_isolated",
                    @{@"sync_return": orNull([tamper objectForKey:@"sync_return"]),
                      @"hooks_during_call": orNull([tamper objectForKey:@"hooks_during_call"]),
                      @"preload_polluted": orNull([facts objectForKey:@"polluted"])},
                    boolean([[tamper objectForKey:@"took_effect"] isEqual:@YES]));
    id captured = [seen objectForKey:@"early_captured"];
    NSDictionary *refused = nil;
    if (captured && tags)
        refused = @{@"node_captured": captured, @"forged_calls": @([[tags objectForKey:@"early"] integerValue])};
    // The control: the same attacker against a late install, in a second view.
    ContextBridgeProbe *control = [ContextBridgeProbe new];  // lives as long as the process
    control->originA = [originA retain];
    control->bridge = [bridge retain];
    control->late = YES;
    control->lateDone = [^(NSDictionary *lateFacts, id lateSeen) {
        id lateCaptured = [lateSeen isKindOfClass:[NSDictionary class]] ? [lateSeen objectForKey:@"early_captured"] : nil;
        id lateTags = [lateFacts objectForKey:@"sentinel_tags"];
        id held = lateCaptured && lateTags ?
            boolean([lateCaptured isEqual:@YES] && [[lateTags objectForKey:@"early"] integerValue] >= 1) : nil;
        fprintf(stderr, "wkprobe: context-bridge late control: captured %s, order %s\n",
                [[lateCaptured description] UTF8String],
                [[[lateFacts objectForKey:@"order"] componentsJoinedByString:@","] UTF8String]);
        if (refused) reportCheck(@"early_tamper_refused", refused, held);
        reportFinish(@"ok", nil);
    } copy];
    [control start];
}

@end

static void contextBridge(NSURL *originA, NSURL *originB) {
    ContextBridgeProbe *probe = [ContextBridgeProbe new];  // lives as long as the process
    probe->originA = [originA retain];
    [probe start];
}

// Each mode ends in reportFinish. tests/electron/probes-build.sh reads the names between the two markers.
static const struct {
    NSString *name;
    void (*run)(NSURL *originA, NSURL *originB);
} modes[] = {
// modes begin
    {@"selftest", selftest},
    {@"session", session},
    {@"bridge-world", bridgeWorld},
    {@"context-bridge", contextBridge},
// modes end
};

static int usage(void) {
    fprintf(stderr, "usage: wkprobe --mode NAME --origin-a URL --origin-b URL --out FILE\n");
    return 2;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        NSMutableDictionary *args = [NSMutableDictionary dictionary];
        for (int i = 1; i + 1 < argc; i += 2)
            [args setObject:[NSString stringWithUTF8String:argv[i + 1]]
                     forKey:[NSString stringWithUTF8String:argv[i]]];
        NSString *mode = [args objectForKey:@"--mode"], *out = [args objectForKey:@"--out"];
        NSString *a = [args objectForKey:@"--origin-a"], *b = [args objectForKey:@"--origin-b"];
        if (argc != 9 || !mode || !out || !a || !b) return usage();
        size_t m = 0;
        while (m < sizeof modes / sizeof modes[0] && ![modes[m].name isEqualToString:mode]) m++;
        if (m == sizeof modes / sizeof modes[0]) return usage();

        reportBegin(mode, out);
        // Off the main queue, so a mode that blocks the main thread is still reported.
        // A strict timer with 1 s leeway: run-probes.sh kills at 45 s, and dispatch_after's leeway or timer
        // coalescing could carry the bound past that.
        dispatch_source_t bound = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT,
            dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0));
        dispatch_source_set_timer(bound, dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_SEC), DISPATCH_TIME_FOREVER,
                                  NSEC_PER_SEC);
        dispatch_source_set_event_handler(bound, ^{
            reportFinish(@"incomplete", @"timeout");
        });
        dispatch_resume(bound);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        NSURL *originA = [NSURL URLWithString:a], *originB = [NSURL URLWithString:b];
        dispatch_async(dispatch_get_main_queue(), ^{
            modes[m].run(originA, originB);
        });
        [NSApp run];
    }
    // The run loop ended with no mode having reported.
    return 1;
}
