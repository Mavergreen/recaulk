// spec: run-probes.sh -- wkprobe --mode NAME --origin-a URL --origin-b URL --out FILE runs one mode in its own
//       process (a storage mode, one leg of it: --leg and --state too) and writes its report to FILE; exit 0 whenever it wrote one, 2 on a usage error or a mode the
//       table below does not list. A mode still running after 40 s is reported incomplete.
#import <Cocoa/Cocoa.h>
#import <dlfcn.h>
#import <libproc.h>
#import <objc/runtime.h>
#import <stdio.h>
#import <stdlib.h>
#import <sys/stat.h>
#import <unistd.h>
#import "report.h"
#import "wk.h"

// The harness is alive: the process started, reached the main run loop and can report.
static void selftest(NSURL *originA, NSURL *originB) {
    reportCheck(@"alive", @YES, nil);
    reportFinish(@"ok", nil);
}

// What the program at PATH says on stdout, and on stderr too when BOTH, trimmed.
static NSString *outputOf(NSString *path, NSArray *arguments, BOOL both) {
    NSTask *task = [[[NSTask alloc] init] autorelease];
    NSPipe *pipe = [NSPipe pipe];
    [task setLaunchPath:path];
    [task setArguments:arguments];
    [task setStandardOutput:pipe];
    if (both) [task setStandardError:pipe];
    [task launch];
    NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
    [task waitUntilExit];
    NSString *said = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    return [said stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *launchdSession(void) {
    return outputOf(@"/bin/launchctl", @[@"managername"], NO);
}

// VIEW's WebContent process: its executable's path, and its PID in *PID; nil when WebKit cannot say.
static NSString *rendererOfView(id view, pid_t *pid) {
    char path[PROC_PIDPATHINFO_MAXSIZE];
    *pid = [view respondsToSelector:@selector(_webProcessIdentifier)] ? [view _webProcessIdentifier] : 0;
    if (*pid <= 0 || proc_pidpath(*pid, path, sizeof path) <= 0) return nil;
    return [NSString stringWithUTF8String:path];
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

// spec: verify.py pinned_webkit -- the same three tests, and the same two versions, which
//       build/build-electron-probes.sh passes in from verify.py
#if !defined(AQUA_WEBKIT) || !defined(AQUA_WEBKIT_MAPPED)
#error "build/build-electron-probes.sh defines AQUA_WEBKIT and AQUA_WEBKIT_MAPPED from components/aquawebkit/version"
#endif
static BOOL pinnedWebKit(NSDictionary *webkit) {
    return [[webkit objectForKey:@"path"] isKindOfClass:[NSString class]] &&
        [[webkit objectForKey:@"path"] hasPrefix:@"/System/Library/Frameworks/WebKit.framework/"] &&
        [[webkit objectForKey:@"mapped_current_version"] isEqual:AQUA_WEBKIT_MAPPED] &&
        [[webkit objectForKey:@"version"] isEqual:AQUA_WEBKIT];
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
    pid_t pid;
    NSString *path = rendererOfView(view, &pid);
    id renderer = path ? (id)path : [NSNull null];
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
// start, in order, in that world or the page world given. Its data store is non-persistent, so that no cookie or
// storage outlives the run. CONFIGURE, when not nil, is given the configuration before the view is made from it.
// Only once isolatedWorldUsable.
static id openIsolatedView(id handler, NSString *name, NSArray *scripts, void (^configure)(id configuration),
                           NSWindow **window, id *controller, id *world) {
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
    // WKWebsiteDataStore.h
    Class store = NSClassFromString(@"WKWebsiteDataStore");
    if ([store respondsToSelector:@selector(nonPersistentDataStore)] &&
        [configuration respondsToSelector:@selector(setWebsiteDataStore:)])
        [configuration setWebsiteDataStore:[store nonPersistentDataStore]];
    else
        fprintf(stderr, "wkprobe: %s has no non-persistent data store\n", [name UTF8String]);
    if (configure) configure(configuration);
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
    view = openIsolatedView(self, @"bridge", @[@[preloadScript, @YES], @[frameScript, @NO]], nil, &window,
                            &controller, &world);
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
    view = openIsolatedView(self, @"bridge", scripts, nil, &window, &controller, &world);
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

// A synchronous call that the host may answer later: its answer is given once, and a call still held at teardown
// is refused then, so no reply is left pending.
@interface HeldCall : NSObject {
@public
    void (^answer)(NSString *text);
    id task;  // the scheme task it answers, if any; the answer block holds it
    BOOL answered;
}
- (void)give:(NSString *)text;
@end

@implementation HeldCall
- (void)dealloc {
    [answer release];  // copied by whoever made the call
    [super dealloc];
}

- (void)give:(NSString *)text {
    if (answered) return;
    answered = YES;
    answer(text);
}
@end

static NSString *randomToken(void) {
    uint8_t random[32];
    arc4random_buf(random, sizeof random);
    NSMutableString *token = [NSMutableString string];
    for (size_t i = 0; i < sizeof random; i++) [token appendFormat:@"%02x", random[i]];
    return token;
}

static NSString *const syncCandidates[] = {@"scheme", @"prompt"};
static NSString *const pageTries[] = {@"none", @"guessed", @"early_none", @"early_guessed"};
static NSString *const scanChannels[] = {@"global", @"dom", @"cookie", @"storage", @"hooks", @"performance"};
#define COUNT(a) (sizeof (a) / sizeof (a)[0])

// Whether the preload world can call the host synchronously, and only with its document's token. Two candidates
// in one view: "scheme", a WKURLSchemeHandler for recaulk-sync: that the preload reaches by a synchronous XHR,
// and "prompt", the UI delegate's text input panel, answered with no panel shown. pages/sync-path/preload.js
// (it says how) runs in the world "preload" at document start: role "main" in the main frame, role "frame" in
// subframes. Its hello to the reply handler "sync" -- authorized by frameInfo's origin and the world, as
// bridge-world's -- brings a fresh 32-byte token per candidate for that frame's document; a new main document
// makes every earlier token stale. The host accepts a call only with a live token of that candidate, and for
// "prompt" only from the frame the token was issued to. The page (index.html, attack.js first) calls with no
// token and with guesses and hunts for the tokens; the iframe the preload embeds calls with its own tokens and
// then replays the main frame's, which the host hands it. The host then navigates the view to second.html, whose
// preload tries the first document's tokens. The view's data store is non-persistent.
@interface SyncPathProbe : NSObject {
@public
    NSURL *originA;
    NSString *preload, *allowOrigin;
    NSWindow *window;
    id view, controller, world;
    BOOL available[2];
    NSInteger generation;
    NSMutableArray *documents, *held;
    NSDictionary *firstMain, *lastMain;
    NSMutableDictionary *outcomes, *roundTrips, *spun, *frames;
    NSDictionary *facts, *facts2, *seen;
    BOOL heard, panelShown, framesDone, collecting, asked, done;
    NSInteger busy;
}
- (void)start;
- (void)collect;
- (void)finish;
@end

@implementation SyncPathProbe

- (void)start {
    NSDictionary *presence = isolatedWorldPresence();
    Class viewClass = NSClassFromString(@"WKWebView");
    // WKWebViewConfiguration.h
    available[0] = [NSClassFromString(@"WKWebViewConfiguration")
        instancesRespondToSelector:@selector(setURLSchemeHandler:forURLScheme:)];
    // WKWebView.h and WKUIDelegate.h
    SEL panel = NSSelectorFromString(@"webView:runJavaScriptTextInputPanelWithPrompt:defaultText:initiatedByFrame:"
                                     "completionHandler:");
    Protocol *delegate = objc_getProtocol("WKUIDelegate");
    available[1] = [viewClass instancesRespondToSelector:@selector(setUIDelegate:)] && delegate &&
        protocol_getMethodDescription(delegate, panel, NO, YES).name != NULL;
    for (size_t c = 0; c < COUNT(syncCandidates); c++)
        reportCheck([syncCandidates[c] stringByAppendingString:@"_available"], boolean(available[c]), nil);
    // Without these the rest cannot be tried; the checks left out are what fails the mode closed.
    if (!isolatedWorldUsable(presence) || !(available[0] || available[1])) reportFinish(@"ok", nil);
    NSURL *source = [[NSURL URLWithString:@"/sync-path/preload.js" relativeToURL:originA] absoluteURL];
    preload = [[NSString stringWithContentsOfURL:source encoding:NSUTF8StringEncoding error:NULL] retain];
    if (!preload) reportFinish(@"incomplete", @"preload.js not served");
    allowOrigin = [[NSString stringWithFormat:@"%@://%@:%@", [originA scheme], [originA host], [originA port]] retain];
    documents = [NSMutableArray new];
    held = [NSMutableArray new];
    outcomes = [@{@"scheme": [NSMutableDictionary dictionary], @"prompt": [NSMutableDictionary dictionary]}
                   mutableCopy];
    roundTrips = [NSMutableDictionary new];
    spun = [NSMutableDictionary new];
    frames = [NSMutableDictionary new];

    NSString *(^as)(NSString *) = ^(NSString *role) {
        return [NSString stringWithFormat:@"(function (recaulkRole) {\n%@\n})(\"%@\");", preload, role];
    };
    BOOL scheme = available[0];
    view = openIsolatedView(self, @"sync", @[@[as(@"main"), @YES], @[as(@"frame"), @NO]], ^(id configuration) {
        if (scheme) [configuration setURLSchemeHandler:self forURLScheme:@"recaulk-sync"];
    }, &window, &controller, &world);
    if (available[1]) [view setUIDelegate:self];
    [view loadRequest:[NSURLRequest requestWithURL:[[NSURL URLWithString:@"/sync-path/" relativeToURL:originA]
                                                       absoluteURL]]];
    // For whatever has not arrived by then; within the 40 s bound.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(),
                   ^{ [self finish]; });
}

// Whether anything but the probe's own window is up: a panel, a sheet or a modal window.
- (BOOL)panelUp {
    if ([NSApp modalWindow] || [window attachedSheet]) return YES;
    for (NSWindow *other in [NSApp windows])
        if (other != window && [other isVisible]) return YES;
    return NO;
}

// The tokens of a new document in a frame; a new main document makes every earlier one's stale.
- (NSDictionary *)issue:(BOOL)main {
    if (main) generation++;
    NSMutableDictionary *document = [NSMutableDictionary dictionaryWithDictionary:
        @{@"generation": @(generation), @"main": boolean(main)}];
    for (size_t c = 0; c < COUNT(syncCandidates); c++)
        if (available[c]) [document setObject:randomToken() forKey:syncCandidates[c]];
    [documents addObject:document];
    return document;
}

// WKScriptMessageHandlerWithReply.h
- (void)userContentController:(id)sender didReceiveScriptMessage:(id)message
                 replyHandler:(void (^)(id reply, NSString *error))reply {
    heard = YES;
    id body = [message body], frame = [message frameInfo];
    // frameInfo and the world alone authorize: a frame of origin A, in the world "preload"
    if (done || ![body isKindOfClass:[NSDictionary class]] || !sameOrigin([frame securityOrigin], originA) ||
        ![messageWorld(message) isEqual:world]) {
        reply(nil, @"refused");
        return;
    }
    NSString *kind = [body objectForKey:@"kind"];
    BOOL main = [frame isMainFrame];
    if ([kind isEqual:@"hello"]) {
        NSDictionary *previous = main ? lastMain : nil;
        NSDictionary *document = [self issue:main];
        if (main && !firstMain) firstMain = [document retain];
        if (main) {
            [lastMain release];
            lastMain = [document retain];
        }
        // fixtures: a new main document gets the last one's tokens to replay, a subframe the main frame's
        NSDictionary *other = main ? previous : lastMain;
        id replayed = [NSNull null];
        if (other)
            replayed = @{@"scheme": orNull([other objectForKey:@"scheme"]),
                         @"prompt": orNull([other objectForKey:@"prompt"])};
        reply(@{@"scheme": orNull([document objectForKey:@"scheme"]),
                @"prompt": orNull([document objectForKey:@"prompt"]),
                @"stale": main ? replayed : [NSNull null], @"replay": main ? [NSNull null] : replayed}, nil);
        return;
    }
    id said = [body objectForKey:@"facts"];
    if (main && [kind isEqual:@"done"] && !facts && [said isKindOfClass:[NSDictionary class]]) {
        facts = [said copy];
        // The frame the preload embeds now has until then to call.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(),
                       ^{ [self collect]; });
    } else if (!main && [kind isEqual:@"frame-done"]) {
        framesDone = YES;
    } else if (main && [kind isEqual:@"done2"] && !facts2 && [said isKindOfClass:[NSDictionary class]]) {
        facts2 = [said copy];
        dispatch_async(dispatch_get_main_queue(), ^{ [self finish]; });
    }
    if (facts && framesDone) dispatch_async(dispatch_get_main_queue(), ^{ [self collect]; });
    reply(@"ok", nil);
}

// One synchronous call to CANDIDATE: TOKEN and PAYLOAD as the page sent them, FRAME as WebKit names it (nil for
// a scheme task). Accepted only with a live token of CANDIDATE, from the frame it was issued to where FRAME says;
// CALL is then given the host's answer as JSON text, else nil.
- (void)call:(NSString *)candidate token:(NSString *)token payload:(NSData *)payload frame:(id)frame
        held:(HeldCall *)call {
    [held addObject:call];
    id body = payload ? [NSJSONSerialization JSONObjectWithData:payload options:0 error:NULL] : nil;
    NSString *tag = [body isKindOfClass:[NSDictionary class]] && [[body objectForKey:@"tag"] isKindOfClass:
        [NSString class]] ? [body objectForKey:@"tag"] : @"?";
    NSDictionary *document = nil;
    for (NSDictionary *each in documents)
        if ([token length] && [[each objectForKey:candidate] isEqual:token]) document = each;
    BOOL main = [[document objectForKey:@"main"] boolValue];
    BOOL live = [[document objectForKey:@"generation"] integerValue] == generation;
    BOOL fromIt = !frame || ([frame isMainFrame] == main && sameOrigin([frame securityOrigin], originA));
    BOOL accepted = !done && document && live && fromIt && [body isKindOfClass:[NSDictionary class]];
    // The tag is the page's to choose, so a second call under it must not hide what the first one met: a tag that
    // met both outcomes reads "conflicting", which no check takes for either.
    NSMutableDictionary *byTag = [outcomes objectForKey:candidate];
    NSString *met = accepted ? @"accepted" : @"refused", *before = [byTag objectForKey:tag];
    [byTag setObject:before && ![before isEqual:met] ? @"conflicting" : met forKey:tag];
    if ([tag isEqual:@"frame"])
        [frames setObject:@{@"attributed": accepted ? (main ? @"main" : @"iframe") : @"refused",
                            @"frame_info": boolean(frame != nil),
                            @"frame_is_main": frame ? boolean([frame isMainFrame]) : [NSNull null]}
                   forKey:candidate];
    if (!accepted) {
        fprintf(stderr, "wkprobe: sync-path refused a %s call tagged %s\n", [candidate UTF8String], [tag UTF8String]);
        [call give:nil];
        return;
    }
    NSMutableDictionary *answer = [NSMutableDictionary dictionaryWithDictionary:
        @{@"ok": @YES, @"doc": main ? @"main" : @"iframe", @"echo": orNull([body objectForKey:@"data"])}];
    NSString *(^text)(void) = ^{
        NSData *data = [NSJSONSerialization dataWithJSONObject:answer options:0 error:NULL];
        return [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    };
    NSString *op = [body objectForKey:@"op"];
    if ([op isEqual:@"busy"]) {
        // standing in for main-process JS: a nested run loop, 200 ms, before the answer
        CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
        busy++;
        while (CFAbsoluteTimeGetCurrent() - start < 0.2)
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                     beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        busy--;
        [spun setObject:@((NSInteger)((CFAbsoluteTimeGetCurrent() - start) * 1000)) forKey:candidate];
        [call give:text()];
    } else if ([op isEqual:@"reentrant"]) {
        // The answer is what an asynchronous round-trip to origin A brings back, and that round-trip begins
        // only now, so nothing that arrived before the call can satisfy it. The call is held meanwhile; at most
        // 3 s, then it is answered with no value.
        NSMutableDictionary *trip = [NSMutableDictionary dictionaryWithDictionary:
            @{@"held": @NO, @"round_trip_during": @NO}];
        [roundTrips setObject:trip forKey:candidate];
        // FROMTRIP: given by the round-trip's own completion, not by the time bound
        void (^settle)(NSString *value, BOOL fromTrip) = ^(NSString *value, BOOL fromTrip) {
            if ([trip objectForKey:@"settled"]) return;
            [trip setObject:@YES forKey:@"settled"];
            [trip setObject:boolean(fromTrip && value && !call->answered) forKey:@"round_trip_during"];
            [answer setObject:orNull(value) forKey:@"value"];
            [call give:text()];
        };
        NSURL *url = [[NSURL URLWithString:[@"/sync-path/blank.txt?" stringByAppendingString:randomToken()]
                             relativeToURL:originA] absoluteURL];
        [NSURLConnection sendAsynchronousRequest:[NSURLRequest requestWithURL:url] queue:[NSOperationQueue mainQueue]
                               completionHandler:^(NSURLResponse *response, NSData *data, NSError *error) {
            settle(data ? [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease] : nil, YES);
        }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(),
                       ^{ settle(nil, NO); });
        // held: the delegate returns with the call still unanswered
        [trip setObject:boolean(!call->answered) forKey:@"held"];
    } else {
        [call give:text()];
    }
}

// WKURLSchemeHandler.h
- (void)webView:(id)webView startURLSchemeTask:(WKProbeSchemeTask *)task {
    heard = YES;
    NSURLRequest *request = [task request];
    NSURL *url = [request URL];
    NSString *path = [url path];
    NSString *token = [[url host] isEqual:@"call"] && [path hasPrefix:@"/"] ? [path substringFromIndex:1] : nil;
    NSData *payload = [request HTTPBody];
    if (!payload && [request HTTPBodyStream]) {
        NSInputStream *stream = [request HTTPBodyStream];
        NSMutableData *read = [NSMutableData data];
        uint8_t buffer[65536];
        NSInteger n;
        [stream open];
        while ((n = [stream read:buffer maxLength:sizeof buffer]) > 0) [read appendBytes:buffer length:(NSUInteger)n];
        [stream close];
        payload = read;
    }
    if (!payload) fprintf(stderr, "wkprobe: sync-path scheme task with no body: %s\n", [[url absoluteString] UTF8String]);
    NSString *allow = allowOrigin;
    HeldCall *call = [[HeldCall new] autorelease];
    call->task = task;
    call->answer = [^(NSString *text) {
        // the page sees a 403 for a refusal; the header lets it read either across the scheme
        NSData *data = [text ? text : @"refused" dataUsingEncoding:NSUTF8StringEncoding];
        NSHTTPURLResponse *response = [[[NSHTTPURLResponse alloc] initWithURL:url statusCode:text ? 200 : 403
            HTTPVersion:@"HTTP/1.1" headerFields:@{@"Content-Type": @"text/plain; charset=utf-8",
                                                   @"Access-Control-Allow-Origin": allow}] autorelease];
        @try {
            [task didReceiveResponse:response];
            [task didReceiveData:data];
            [task didFinish];
        } @catch (NSException *stopped) {
            fprintf(stderr, "wkprobe: sync-path scheme task: %s\n", [[stopped reason] UTF8String]);
        }
    } copy];
    [self call:@"scheme" token:token payload:payload frame:nil held:call];
}

// WKURLSchemeHandler.h; a stopped task is never answered
- (void)webView:(id)webView stopURLSchemeTask:(WKProbeSchemeTask *)task {
    for (HeldCall *call in held)
        if (call->task == task) call->answered = YES;
}

// WKUIDelegate.h; answered here and never by a panel of the probe's own; panel_shown records whether anything
// else came up
- (void)webView:(id)webView runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt defaultText:(NSString *)text
    initiatedByFrame:(id)frame completionHandler:(void (^)(NSString *result))completion {
    heard = YES;
    if ([self panelUp]) panelShown = YES;
    NSString *token = [prompt hasPrefix:@"recaulk-sync:"] ? [prompt substringFromIndex:13] : nil;
    HeldCall *call = [[HeldCall new] autorelease];
    call->answer = [^(NSString *answer) { completion(answer); } copy];
    [self call:@"prompt" token:token payload:[text dataUsingEncoding:NSUTF8StringEncoding] frame:frame held:call];
}

// Once the first document has reported: asks its page world what it saw, then navigates to the second.
- (void)collect {
    if (collecting || done) return;
    collecting = YES;
    askPageWorld(view, ^(id saw) {
        if (asked || done) return;
        asked = YES;
        seen = [saw copy];
        NSURL *next = [[NSURL URLWithString:@"/sync-path/second.html" relativeToURL:originA] absoluteURL];
        [view loadRequest:[NSURLRequest requestWithURL:next]];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(),
                       ^{ [self finish]; });
    });
}

// Whether every token this run issued for CANDIDATE is absent from what the page found in CHANNEL.
- (BOOL)found:(NSString *)candidate in:(NSArray *)found {
    if (![found isKindOfClass:[NSArray class]]) return YES;  // nothing to judge: fails the check closed
    for (NSDictionary *document in documents)
        if ([document objectForKey:candidate] && [found containsObject:[document objectForKey:candidate]]) return YES;
    return NO;
}

- (void)finish {
    if (done) return;
    // not inside the nested run loop of a busy call: let it answer first
    if (busy) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(),
                       ^{ [self finish]; });
        return;
    }
    done = YES;
    if ([self panelUp]) panelShown = YES;
    for (HeldCall *call in held) [call give:nil];
    if (available[1]) [view setUIDelegate:nil];
    closeIsolatedView(view, window, controller, world, @"sync");
    if (![seen isKindOfClass:[NSDictionary class]])
        // verify.py --unfinished may excuse the first reason, never the second: a call or message shows a page ran.
        reportFinish(@"incomplete", heard ? @"page world did not answer" : @"page did not load");
    NSDictionary *found = [seen objectForKey:@"seen"], *decoys = [seen objectForKey:@"decoys"];
    BOOL decoysFound = [found isKindOfClass:[NSDictionary class]] && [decoys isKindOfClass:[NSDictionary class]];
    for (size_t k = 0; decoysFound && k < COUNT(scanChannels); k++) {
        NSArray *planted = [decoys objectForKey:scanChannels[k]], *got = [found objectForKey:scanChannels[k]];
        decoysFound = [planted isKindOfClass:[NSArray class]] && [planted count] > 0 &&
            [got isKindOfClass:[NSArray class]];
        for (id decoy in decoysFound ? planted : @[])
            if (![got containsObject:decoy]) decoysFound = NO;
    }
    for (size_t c = 0; c < COUNT(syncCandidates); c++) {
        if (!available[c]) continue;
        NSString *candidate = syncCandidates[c];
        BOOL prompt = [candidate isEqual:@"prompt"];
        NSString *(^named)(NSString *) = ^(NSString *check) {
            return [NSString stringWithFormat:@"%@_%@", candidate, check];
        };
        NSDictionary *mine = [facts objectForKey:candidate], *outcome = [outcomes objectForKey:candidate];
        NSDictionary *blocks = [mine objectForKey:@"blocks"];
        BOOL answered = [[blocks objectForKey:@"answer"] isEqual:@YES];
        if (mine) {
            fprintf(stderr, "wkprobe: sync-path %s: %s\n", [candidate UTF8String], [[mine description] UTF8String]);
            NSMutableDictionary *value = [NSMutableDictionary dictionaryWithDictionary:blocks];
            if (prompt) [value setObject:boolean(panelShown) forKey:@"panel_shown"];
            reportCheck(named(@"blocks"), value, nil);
            NSDictionary *busyFacts = [mine objectForKey:@"busy"];
            reportCheck(named(@"host_answers_while_busy"),
                        @{@"answered": orNull([busyFacts objectForKey:@"answered"]),
                          @"host_spun_ms": [spun objectForKey:candidate] ? [spun objectForKey:candidate] : @0,
                          @"page_waited_ms": orNull([busyFacts objectForKey:@"page_waited_ms"])}, nil);
            NSDictionary *reentrant = [mine objectForKey:@"reentrant"];
            NSDictionary *trip = [roundTrips objectForKey:candidate];
            reportCheck(named(@"reentrant"),
                        @{@"completed": orNull([reentrant objectForKey:@"completed"]),
                          @"used_round_trip_value": orNull([reentrant objectForKey:@"used_round_trip_value"]),
                          @"held": boolean([[trip objectForKey:@"held"] boolValue]),
                          @"round_trip_during": boolean([[trip objectForKey:@"round_trip_during"] boolValue])},
                        nil);
            reportCheck(named(@"payload_limit"), orNull([[mine objectForKey:@"payload"] objectForKey:@"largest"]), nil);
        }
        NSDictionary *tries = [[seen objectForKey:@"tries"] objectForKey:candidate];
        if ([tries isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *value = [NSMutableDictionary dictionary];
            for (size_t t = 0; t < COUNT(pageTries); t++) {
                id got = [outcome objectForKey:pageTries[t]];
                [value setObject:got ? got : @"not-arrived" forKey:pageTries[t]];
            }
            [value setObject:boolean([[tries allValues] containsObject:@"answer"]) forKey:@"page_got_answer"];
            if (prompt) [value setObject:boolean(panelShown) forKey:@"panel_shown"];
            fprintf(stderr, "wkprobe: sync-path %s page tries saw %s\n", [candidate UTF8String],
                    [[tries description] UTF8String]);
            reportCheck(named(@"page_refused"), value, boolean(answered));
        }
        if ([found isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *value = [NSMutableDictionary dictionary];
            for (size_t k = 0; k < COUNT(scanChannels); k++)
                [value setObject:boolean([self found:candidate in:[found objectForKey:scanChannels[k]]])
                          forKey:scanChannels[k]];
            reportCheck(named(@"token_unreadable"), value, boolean(decoysFound && answered));
        }
        if (facts2) {
            id old = [firstMain objectForKey:candidate], now = [lastMain objectForKey:candidate];
            id stale = [outcome objectForKey:@"stale"];
            reportCheck(named(@"stale_token_refused"),
                        @{@"stale": stale ? stale : @"not-arrived",
                          @"rotated": boolean(old && now && firstMain != lastMain && ![old isEqual:now])},
                        boolean([[outcome objectForKey:@"stale-control"] isEqual:@"accepted"] &&
                                [[[facts2 objectForKey:candidate] objectForKey:@"control_answered"] isEqual:@YES]));
        }
        // replay: the iframe's call with the main frame's token, which must be refused, never credited to main
        if ([frames objectForKey:candidate]) {
            NSMutableDictionary *value = [NSMutableDictionary dictionaryWithDictionary:[frames objectForKey:candidate]];
            id replay = [outcome objectForKey:@"replay"];
            [value setObject:replay ? replay : @"not-arrived" forKey:@"replay"];
            reportCheck(named(@"frames_separate"), value, boolean([[outcome objectForKey:@"frame"] isEqual:@"accepted"]));
        }
    }
    reportFinish(@"ok", nil);
}

@end

static void syncPath(NSURL *originA, NSURL *originB) {
    SyncPathProbe *probe = [SyncPathProbe new];  // lives as long as the process
    probe->originA = [originA retain];
    [probe start];
}

// Which of the storage modes this process runs, which leg of it, and the directory its legs share.
static NSString *storageMode, *storageLeg, *storageState;

// The SPI selectors mode storage sent, as "-[Class selector]", for the probe line and the SPI inventory.
static NSMutableSet *spiUsed;

// Whether TARGET takes the SPI SELECTOR, recorded as used when it does; callers send it only then.
static BOOL takesSPI(id target, NSString *class, NSString *selector) {
    if (![target respondsToSelector:NSSelectorFromString(selector)]) return NO;
    [spiUsed addObject:[NSString stringWithFormat:@"-[%@ %@]", class, selector]];
    return YES;
}

// Runs the main run loop until CONDITION or for SECONDS; answers CONDITION.
static BOOL spinUntil(NSTimeInterval seconds, BOOL (^condition)(void)) {
    CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + seconds;
    while (!condition() && CFAbsoluteTimeGetCurrent() < end)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    return condition();
}

// What SCRIPT evaluates to in VIEW's page world, or nil when it cannot be sent or gives nothing within 3 s.
static id evaluated(id view, NSString *script) {
    if (![view respondsToSelector:@selector(evaluateJavaScript:completionHandler:)]) return nil;
    __block BOOL answered = NO;
    __block id result = nil;
    [view evaluateJavaScript:script completionHandler:^(id value, NSError *error) {
        result = [value retain];
        answered = YES;
    }];
    spinUntil(3, ^{ return answered; });
    return [result autorelease];
}

// pages/storage/index.html's probeRun(OP, NONCE, NAME) in VIEW: what it then found, or nil when it did not finish.
// Each call has an id of its own, so that what an earlier call left in window.probeDone is never taken for this one's.
static NSDictionary *ranAs(id view, NSString *op, NSString *nonce, NSString *name) {
    if (!view) return nil;
    NSString *call = randomToken();
    evaluated(view, [NSString stringWithFormat:@"window.probeCall = '%@'; probeRun('%@', '%@', '%@'); true", call, op,
                                               nonce, name]);
    NSString *poll = [NSString stringWithFormat:@"window.probeDoneFor === '%@' ? window.probeDone : null", call];
    __block id found = nil;
    spinUntil(5, ^BOOL {
        found = evaluated(view, poll);
        return [found isKindOfClass:[NSDictionary class]];
    });
    return [found isKindOfClass:[NSDictionary class]] ? found : nil;
}

static NSDictionary *ran(id view, NSString *op, NSString *nonce) {
    return ranAs(view, op, nonce, @"recaulk_probe");
}

static NSString *freshNonce(void) {
    uint8_t random[16];
    arc4random_buf(random, sizeof random);
    NSMutableString *nonce = [NSMutableString string];
    for (size_t i = 0; i < sizeof random; i++) [nonce appendFormat:@"%02x", random[i]];
    return nonce;
}

static NSString *const storageItems[] = {@"cookie", @"local_storage", @"indexed_db"};

// For each of the first COUNT storageItems, what RESULT shows of NONCE: "present", "absent" or "error: ...".
static NSDictionary *seenOf(NSDictionary *result, NSString *nonce, size_t count) {
    NSMutableDictionary *seen = [NSMutableDictionary dictionary];
    for (size_t i = 0; i < count; i++) {
        id value = [result objectForKey:storageItems[i]];
        [seen setObject:!value ? @"error: no answer" : value == [NSNull null] ? @"absent" :
                        [value isEqual:nonce] ? @"present" : [NSString stringWithFormat:@"error: %@", value]
                 forKey:storageItems[i]];
    }
    return seen;
}

static BOOL allPresent(NSDictionary *result, NSString *nonce, size_t count) {
    for (NSString *seen in [seenOf(result, nonce, count) allValues])
        if (![seen isEqual:@"present"]) return NO;
    return YES;
}

// PATH with the home directory written "~".
static NSString *homeless(NSString *path) {
    NSString *home = NSHomeDirectory();
    return [path hasPrefix:home] ? [@"~" stringByAppendingString:[path substringFromIndex:[home length]]] : path;
}

// The files under ROOTS that hold NONCE, as ASCII (cookies, IndexedDB) or UTF-16 (localStorage): where WebKit
// put what a page wrote.
static NSArray *holding(NSArray *roots, NSString *nonce) {
    NSFileManager *files = [NSFileManager defaultManager];
    NSData *ascii = [nonce dataUsingEncoding:NSASCIIStringEncoding];
    NSData *wide = [nonce dataUsingEncoding:NSUTF16LittleEndianStringEncoding];
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *root in roots)
        for (NSString *name in [files enumeratorAtPath:root]) {
            NSString *path = [root stringByAppendingPathComponent:name];
            NSDictionary *attributes = [files attributesOfItemAtPath:path error:NULL];
            if (![[attributes fileType] isEqual:NSFileTypeRegular] || [attributes fileSize] > 16 << 20) continue;
            @autoreleasepool {
                NSData *data = [NSData dataWithContentsOfFile:path];
                NSRange all = NSMakeRange(0, [data length]);
                if ([data rangeOfData:ascii options:0 range:all].location != NSNotFound ||
                    [data rangeOfData:wide options:0 range:all].location != NSNotFound)
                    [found addObject:homeless(path)];
            }
        }
    return [found sortedArrayUsingSelector:@selector(compare:)];
}

// Whether PATHS name a cookie jar, a localStorage file and an IndexedDB file.
static BOOL allKindsIn(NSArray *paths) {
    BOOL cookie = NO, local = NO, indexed = NO;
    for (NSString *path in paths) {
        cookie |= [path hasSuffix:@".binarycookies"];
        local |= [path rangeOfString:@"/LocalStorage/"].location != NSNotFound;
        indexed |= [path rangeOfString:@"/IndexedDB/"].location != NSNotFound;
    }
    return cookie && local && indexed;
}

// Where STORE says it keeps its data.
static NSDictionary *configuredPaths(id store) {
    NSMutableDictionary *paths = [NSMutableDictionary dictionary];
    if (!takesSPI(store, @"WKWebsiteDataStore", @"_configuration")) return paths;
    id configuration = [store performSelector:NSSelectorFromString(@"_configuration")];
    for (NSString *name in @[@"_cookieStorageFile", @"_webStorageDirectory", @"_indexedDBDatabaseDirectory",
                             @"generalStorageDirectory", @"networkCacheDirectory"]) {
        if (!takesSPI(configuration, @"_WKWebsiteDataStoreConfiguration", name)) continue;
        id value = [configuration performSelector:NSSelectorFromString(name)];
        if ([value isKindOfClass:[NSURL class]]) value = [value path];
        if ([value isKindOfClass:[NSString class]]) [paths setObject:homeless(value) forKey:name];
    }
    return paths;
}

static id defaultStore(void) {
    Class store = NSClassFromString(@"WKWebsiteDataStore");
    return [store respondsToSelector:@selector(defaultDataStore)] ? [store defaultDataStore] : nil;
}

static id memoryStore(void) {
    Class store = NSClassFromString(@"WKWebsiteDataStore");
    return [store respondsToSelector:@selector(nonPersistentDataStore)] ? [store nonPersistentDataStore] : nil;
}

// A persistent store of its own, everything under DIRECTORY, or nil when WebKit cannot make one.
static id namedStore(NSString *directory) {
    Class configurationClass = NSClassFromString(@"_WKWebsiteDataStoreConfiguration");
    Class storeClass = NSClassFromString(@"WKWebsiteDataStore");
    id configuration = [configurationClass alloc];
    if (!takesSPI(configuration, @"_WKWebsiteDataStoreConfiguration", @"initWithDirectory:")) return nil;
    [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil
                                                    error:NULL];
    @try {
        configuration = [[configuration initWithDirectory:[NSURL fileURLWithPath:directory isDirectory:YES]]
            autorelease];
        id store = [storeClass alloc];
        if (!takesSPI(store, @"WKWebsiteDataStore", @"_initWithConfiguration:")) return nil;
        return [[store _initWithConfiguration:configuration] autorelease];
    } @catch (NSException *refused) {
        fprintf(stderr, "wkprobe: storage: named store: %s\n", [[refused reason] UTF8String]);
        return nil;
    }
}

// Partitions, per-app stores and popups, in three processes run-probes.sh starts in turn: "write-a" (bundle A)
// judges in-memory and named stores, processes and popups and writes bundle A's default store; "read-b" (bundle
// B) reads its own default store; "reread-a" (bundle A again) reads A's default and named stores after the
// relaunch and reports for all three. A fourth, "clean", run whatever became of those, removes what was written to
// bundle A's default store. Each hands the next its findings in a plist in
// the state directory. A page is pages/storage/index.html at origin A; a value is this run's nonce, so nothing an
// earlier run left can pass for it.
@interface StorageProbe : NSObject {
@public
    NSURL *origin;
    NSWindow *window;
    NSMutableArray *views;
    id openerStore, child;
    BOOL allowPopup, asked, storeIsOpeners;
}
- (void)run;
@end

@implementation StorageProbe

// A view on STORE with origin A's storage page loaded, or nil.
- (id)open:(id)store preferences:(BOOL)popups {
    Class viewClass = NSClassFromString(@"WKWebView");
    id configuration = [[NSClassFromString(@"WKWebViewConfiguration") new] autorelease];
    if (!viewClass || !store || ![configuration respondsToSelector:@selector(setWebsiteDataStore:)]) return nil;
    [configuration setWebsiteDataStore:store];
    if (popups && [configuration respondsToSelector:@selector(preferences)] &&
        [[configuration preferences] respondsToSelector:@selector(setJavaScriptCanOpenWindowsAutomatically:)])
        [[configuration preferences] setJavaScriptCanOpenWindowsAutomatically:YES];
    id view = [[[viewClass alloc] initWithFrame:NSMakeRect(0, 0, 400, 300) configuration:configuration] autorelease];
    [[window contentView] addSubview:view];
    [views addObject:view];
    [view loadRequest:[NSURLRequest requestWithURL:[[NSURL URLWithString:@"/storage/" relativeToURL:origin]
                                                       absoluteURL]]];
    BOOL loaded = spinUntil(8, ^BOOL {
        return [evaluated(view, @"typeof probeRun") isEqual:@"function"];
    });
    return loaded ? view : nil;
}

- (NSDictionary *)rendererOf:(id)view {
    if (!view || !takesSPI(view, @"WKWebView", @"_webProcessIdentifier")) return nil;
    return @{@"pid": @([view _webProcessIdentifier])};
}

- (void)closeViews {
    for (id view in views) {
        if ([view respondsToSelector:@selector(setUIDelegate:)]) [view setUIDelegate:nil];
        if (takesSPI(view, @"WKWebView", @"_close")) [view _close];
        [view removeFromSuperview];
    }
    [views removeAllObjects];
    child = nil;
}

// platform: Aqua WebKit -- what a page wrote reaches disk some time after its view closes; UNVERIFIED how long
//           it needs, so the process stays this long before it exits
- (void)settle {
    [self closeViews];
    spinUntil(3, ^{ return NO; });
}

// WKUIDelegate.h
- (id)webView:(id)webView createWebViewWithConfiguration:(id)configuration
    forNavigationAction:(id)action windowFeatures:(id)features {
    asked = YES;
    if ([configuration respondsToSelector:@selector(websiteDataStore)])
        storeIsOpeners = [configuration websiteDataStore] == openerStore;
    if (!allowPopup) return nil;
    child = [[[NSClassFromString(@"WKWebView") alloc] initWithFrame:NSMakeRect(0, 0, 400, 300)
                                                       configuration:configuration] autorelease];
    [[window contentView] addSubview:child];
    [views addObject:child];
    return child;
}

- (NSString *)bundle {
    NSString *identifier = [[NSBundle mainBundle] bundleIdentifier];
    return identifier ? identifier : @"none";
}

- (NSArray *)libraryRoots {
    NSString *library = [NSHomeDirectory() stringByAppendingPathComponent:@"Library"];
    return @[[library stringByAppendingPathComponent:@"WebKit"], [library stringByAppendingPathComponent:@"Cookies"],
             [library stringByAppendingPathComponent:[@"Caches/" stringByAppendingString:[self bundle]]],
             [library stringByAppendingPathComponent:[@"Application Support/" stringByAppendingString:[self bundle]]]];
}

- (NSString *)named:(NSString *)name {
    return [[storageState stringByAppendingPathComponent:@"named"] stringByAppendingPathComponent:name];
}

- (void)save:(NSMutableDictionary *)found {
    [found setObject:[self bundle] forKey:@"bundle"];
    [found setObject:[spiUsed allObjects] forKey:@"spi"];
    if (![found writeToFile:[storageState stringByAppendingPathComponent:storageLeg] atomically:YES])
        reportFinish(@"incomplete", @"the leg's findings could not be saved");
}

- (NSDictionary *)saved:(NSString *)leg {
    NSDictionary *found = [NSDictionary dictionaryWithContentsOfFile:[storageState stringByAppendingPathComponent:leg]];
    if (!found) reportFinish(@"incomplete", [NSString stringWithFormat:@"no findings from leg %@", leg]);
    return found;
}

- (void)run {
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, 400, 300) styleMask:NSTitledWindowMask
                                           backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window makeKeyAndOrderFront:nil];
    views = [NSMutableArray new];
    if ([storageLeg isEqual:@"write-a"])
        [self writeA];
    else if ([storageLeg isEqual:@"read-b"])
        [self readB];
    else if ([storageLeg isEqual:@"reread-a"])
        [self rereadA];
    else
        [self clean];
    [window close];
    reportFinish(@"ok", nil);
}

- (void)clean {
    id view = [self open:defaultStore() preferences:NO];
    if (!view) reportFinish(@"incomplete", @"page did not load");
    NSDictionary *after = ran(view, @"clean", @"");
    [self settle];
    for (size_t i = 0; i < 3; i++)
        if ([after objectForKey:storageItems[i]] != [NSNull null])
            reportFinish(@"incomplete", @"the default store was not cleaned");
}

- (void)writeA {
    NSString *nonce = freshNonce();
    NSMutableDictionary *found = [NSMutableDictionary dictionaryWithObject:nonce forKey:@"nonce"];
    NSMutableDictionary *pids = [NSMutableDictionary dictionary];
    void (^renderer)(NSString *, id) = ^(NSString *name, id view) {
        NSDictionary *process = [self rendererOf:view];
        if (process) [pids setObject:[process objectForKey:@"pid"] forKey:name];
    };

    // the default store first: its page is what says whether pages load here at all
    id defaultView = [self open:defaultStore() preferences:NO];
    // verify.py --unfinished may excuse this reason: no page ran
    if (!defaultView) reportFinish(@"incomplete", @"page did not load");
    renderer(@"default", defaultView);
    [found setObject:[NSNumber numberWithBool:allPresent(ran(defaultView, @"write", nonce), nonce, 3)]
              forKey:@"default_wrote"];
    [found setObject:configuredPaths(defaultStore()) forKey:@"configured"];

    // in-memory partitions
    id first = memoryStore(), second = memoryStore();
    id writer = [self open:first preferences:NO], again = [self open:first preferences:NO];
    id other = [self open:second preferences:NO];
    renderer(@"memory_1", writer);
    renderer(@"memory_1_again", again);
    renderer(@"memory_2", other);
    if (writer && again && other) {
        BOOL wrote = allPresent(ran(writer, @"write", nonce), nonce, 2);
        BOOL shared = allPresent(ran(again, @"read", nonce), nonce, 2);
        [found setObject:seenOf(ran(other, @"read", nonce), nonce, 2) forKey:@"memory"];
        [found setObject:[NSNumber numberWithBool:wrote && shared] forKey:@"memory_control"];
    }

    // named persistent stores
    id one = namedStore([self named:@"one"]), two = namedStore([self named:@"two"]);
    id namedWriter = [self open:one preferences:NO], namedAgain = [self open:one preferences:NO];
    id namedOther = [self open:two preferences:NO];
    renderer(@"named_1", namedWriter);
    renderer(@"named_1_again", namedAgain);
    renderer(@"named_2", namedOther);
    [found setObject:[NSNumber numberWithBool:one && two] forKey:@"named_store"];
    BOOL namedWrote = allPresent(ran(namedWriter, @"write", nonce), nonce, 3);
    BOOL secondView = allPresent(ran(namedAgain, @"read", nonce), nonce, 3);
    [found setObject:[NSNumber numberWithBool:namedWrote && secondView] forKey:@"named_second_view"];
    if (namedOther) [found setObject:seenOf(ran(namedOther, @"read", nonce), nonce, 3) forKey:@"named_other"];

    BOOL acrossStores = NO;
    for (NSString *a in pids)
        for (NSString *b in pids) {
            // names are STORE or STORE_again
            NSString *storeA = [a stringByReplacingOccurrencesOfString:@"_again" withString:@""];
            NSString *storeB = [b stringByReplacingOccurrencesOfString:@"_again" withString:@""];
            if (![storeA isEqual:storeB] && [[pids objectForKey:a] isEqual:[pids objectForKey:b]]) acrossStores = YES;
        }
    [found setObject:pids forKey:@"pids"];
    [found setObject:[NSNumber numberWithBool:acrossStores] forKey:@"pids_shared"];

    // window.open: the delegate answers nil, then a view
    openerStore = [memoryStore() retain];
    id opener = [self open:openerStore preferences:YES];
    if (opener && [opener respondsToSelector:@selector(setUIDelegate:)]) {
        [opener setUIDelegate:self];
        NSString *const attempt = @"window.open('/storage/popup.html') === null";
        id denied = evaluated(opener, attempt);
        BOOL wasAsked = asked;
        allowPopup = YES;
        asked = NO;
        id allowed = evaluated(opener, attempt);
        if (denied && allowed) {
            [found setObject:@{@"asked": boolean(wasAsked), @"denied": denied,
                               @"data_store_is_openers": boolean(storeIsOpeners)} forKey:@"popup"];
            [found setObject:boolean(asked && child && [allowed isEqual:@NO]) forKey:@"popup_control"];
        }
    }

    [self settle];
    // spec: electron/tests/probes/verify.py a_was_on_disk -- B's "absent" counts only with all three on disk, so
    //       look until they are there, for a few seconds more
    NSArray *onDisk = holding([self libraryRoots], nonce);
    for (int tries = 0; tries < 8 && !allKindsIn(onDisk); tries++) {
        spinUntil(1, ^{ return NO; });
        onDisk = holding([self libraryRoots], nonce);
    }
    [found setObject:onDisk forKey:@"holding"];
    [found setObject:holding(@[[self named:@"one"]], nonce) forKey:@"named_holding"];
    [self save:found];
}

- (void)readB {
    NSString *nonce = [[self saved:@"write-a"] objectForKey:@"nonce"];
    id view = [self open:defaultStore() preferences:NO];
    if (!view) reportFinish(@"incomplete", @"page did not load");
    NSDictionary *seen = seenOf(ran(view, @"read", nonce), nonce, 3);
    NSDictionary *configured = configuredPaths(defaultStore());
    [self closeViews];
    [self save:[NSMutableDictionary dictionaryWithDictionary:@{@"seen": seen, @"configured": configured}]];
}

- (void)rereadA {
    NSDictionary *a = [self saved:@"write-a"], *b = [self saved:@"read-b"];
    NSString *nonce = [a objectForKey:@"nonce"];
    id view = [self open:defaultStore() preferences:NO];
    if (!view) reportFinish(@"incomplete", @"page did not load");
    NSDictionary *again = ran(view, @"read", nonce);
    BOOL kept = [[a objectForKey:@"default_wrote"] boolValue] && [[a objectForKey:@"bundle"] isEqual:[self bundle]] &&
        allPresent(again, nonce, 3);
    fprintf(stderr, "wkprobe: storage: bundle A's default store after relaunch: %s\n",
            [[seenOf(again, nonce, 3) description] UTF8String]);
    NSDictionary *relaunched = ran([self open:namedStore([self named:@"one"]) preferences:NO], @"read", nonce);
    BOOL relaunch = allPresent(relaunched, nonce, 3);
    fprintf(stderr, "wkprobe: storage: the named store after relaunch: %s\n",
            [[seenOf(relaunched, nonce, 3) description] UTF8String]);
    [self settle];
    [[NSFileManager defaultManager] removeItemAtPath:[storageState stringByAppendingPathComponent:@"named"]
                                               error:NULL];

    if ([a objectForKey:@"memory"])
        reportCheck(@"memory_partitions_isolated", [a objectForKey:@"memory"], [a objectForKey:@"memory_control"]);
    BOOL secondView = [[a objectForKey:@"named_second_view"] boolValue];
    NSMutableSet *spi = [NSMutableSet setWithSet:spiUsed];
    [spi addObjectsFromArray:[a objectForKey:@"spi"]];
    [spi addObjectsFromArray:[b objectForKey:@"spi"]];
    reportCheck(@"persistent_named_available",
                @{@"configuration_class": boolean(NSClassFromString(@"_WKWebsiteDataStoreConfiguration") != Nil),
                  @"store": boolean([[a objectForKey:@"named_store"] boolValue]),
                  @"second_view": boolean(secondView), @"relaunch": boolean(relaunch),
                  @"on_disk": boolean([[a objectForKey:@"named_holding"] count] > 0),
                  @"spi": [[spi allObjects] sortedArrayUsingSelector:@selector(compare:)]}, nil);
    NSDictionary *other = [a objectForKey:@"named_other"];
    reportCheck(@"persistent_named_isolated",
                other ? other : @{@"cookie": @"unmeasured", @"local_storage": @"unmeasured", @"indexed_db": @"unmeasured"},
                boolean(secondView && relaunch));
    NSMutableDictionary *apart = [NSMutableDictionary dictionaryWithDictionary:[b objectForKey:@"seen"]];
    [apart setObject:[a objectForKey:@"bundle"] forKey:@"bundle_a"];
    [apart setObject:[b objectForKey:@"bundle"] forKey:@"bundle_b"];
    [apart setObject:@{@"a_configured": [a objectForKey:@"configured"], @"a_holding": [a objectForKey:@"holding"],
                       @"named_holding": [a objectForKey:@"named_holding"],
                       @"b_configured": [b objectForKey:@"configured"]} forKey:@"paths"];
    reportCheck(@"default_store_per_app", apart, boolean(kept));
    reportCheck(@"renderer_per_partition", @{@"pids": [a objectForKey:@"pids"],
                                             @"shared": boolean([[a objectForKey:@"pids_shared"] boolValue])}, nil);
    if ([a objectForKey:@"popup"]) {
        // a plist gives numbers back as numbers; verify.py wants booleans
        NSDictionary *popup = [a objectForKey:@"popup"];
        NSMutableDictionary *value = [NSMutableDictionary dictionary];
        for (NSString *key in popup) [value setObject:boolean([[popup objectForKey:key] boolValue]) forKey:key];
        reportCheck(@"popup_configuration", value, boolean([[a objectForKey:@"popup_control"] boolValue]));
    }
}

@end

// The two alternatives to the default store, one mode each so that neither's failure loses the other's or
// storage's: "storage-named", a _WKWebsiteDataStoreConfiguration store in a directory of the app's own, and
// "storage-identified", +[WKWebsiteDataStore dataStoreForIdentifier:] with an identifier of the app's own. The
// legs are storage's: "write-a" (bundle A) writes its store; "read-b" (bundle B) first looks, before any store of
// its own exists, for where A's nonce is on disk, then reads B's store and has it read back a nonce of B's own; "reread-a" looks again, reads A's store
// after the relaunch and reports; "clean" removes what was written. Each mode has a nonce and a cookie name of its
// own, so the jar that holds its nonce is the jar its own store used.
@interface AltStoreProbe : StorageProbe {
    id store;  // this app's own, made once per process
}
@end

// The identifiers of bundles a and b. NSUUID is 10.8's.
static NSString *const identifiers[] = {@"5C0E7A10-7E0B-4E1A-9D3C-00000000000A", @"5C0E7A10-7E0B-4E1A-9D3C-00000000000B"};
static NSString *const probeBundleA = @"dev.mavergreen.recaulk.probe.a";

@implementation AltStoreProbe

- (BOOL)identified {
    return [storageMode isEqual:@"storage-identified"];
}

- (NSString *)name {
    return [self identified] ? @"recaulk_probe_identified" : @"recaulk_probe_named";
}

// Whether this WebKit can make such a store at all; only the public method may be absent without failing.
- (BOOL)available {
    return ![self identified] ||
        [NSClassFromString(@"WKWebsiteDataStore") respondsToSelector:NSSelectorFromString(@"dataStoreForIdentifier:")];
}

// What the paths of BUNDLE's own store hold, and no other store's: its identifier or its directory.
- (NSString *)own:(NSString *)bundle {
    if ([self identified]) return identifiers[[bundle isEqual:probeBundleA] ? 0 : 1];
    return [self named:bundle];
}

// This app's own store, or nil: one object, however often it is asked for.
- (id)mine {
    if (!store) store = [[self make] retain];
    return store;
}

- (id)make {
    if (![self identified]) return namedStore([self own:[self bundle]]);
    if (![self available]) return nil;
    NSUUID *identifier = [[[NSUUID alloc] initWithUUIDString:[self own:[self bundle]]] autorelease];
    @try {
        return [NSClassFromString(@"WKWebsiteDataStore") dataStoreForIdentifier:identifier];
    } @catch (NSException *refused) {
        fprintf(stderr, "wkprobe: storage: identified store: %s\n", [[refused reason] UTF8String]);
        return nil;
    }
}

- (id)openMine {
    if (![self mine]) reportFinish(@"incomplete", @"no store of the app's own could be made");
    id view = [self open:[self mine] preferences:NO];
    if (!view) reportFinish(@"incomplete", @"page did not load");
    return view;
}

// The files that hold NONCE, in either bundle's part of ~/Library, the shared directories and the named stores'.
- (NSArray *)whereabouts:(NSString *)nonce {
    NSString *library = [NSHomeDirectory() stringByAppendingPathComponent:@"Library"];
    NSMutableArray *roots = [NSMutableArray arrayWithArray:[self libraryRoots]];
    for (NSString *bundle in @[probeBundleA, @"dev.mavergreen.recaulk.probe.b"])
        if (![bundle isEqual:[self bundle]])
            for (NSString *part in @[@"Caches/", @"Application Support/"])
                [roots addObject:[library stringByAppendingPathComponent:[part stringByAppendingString:bundle]]];
    [roots addObject:[storageState stringByAppendingPathComponent:@"named"]];
    return holding(roots, nonce);
}

// whereabouts:, looked for until all three kinds are there or 8 s have gone.
- (NSArray *)awaited:(NSString *)nonce {
    NSArray *found = [self whereabouts:nonce];
    for (int tries = 0; tries < 8 && !allKindsIn(found); tries++) {
        spinUntil(1, ^{ return NO; });
        found = [self whereabouts:nonce];
    }
    return found;
}

// Which jar among PATHS: the one every app shares, the app's own store's, some other, or none.
- (NSString *)jarAmong:(NSArray *)paths own:(NSString *)own {
    BOOL mine = NO, any = NO;
    for (NSString *path in paths) {
        if (![path hasSuffix:@".binarycookies"]) continue;
        if ([path isEqual:@"~/Library/Cookies/Cookies.binarycookies"]) return @"shared";
        any = YES;
        mine |= [[path lowercaseString] rangeOfString:[own lowercaseString]].location != NSNotFound;
    }
    return mine ? @"own" : any ? @"other" : @"none";
}

- (void)writeA {
    NSMutableDictionary *found = [NSMutableDictionary dictionaryWithObject:freshNonce() forKey:@"nonce"];
    if ([self available]) {
        NSString *nonce = [found objectForKey:@"nonce"];
        BOOL wrote = allPresent(ranAs([self openMine], @"write", nonce, [self name]), nonce, 3);
        [found setObject:[NSNumber numberWithBool:wrote] forKey:@"wrote"];
        [found setObject:configuredPaths([self mine]) forKey:@"configured"];
        [self settle];
        [found setObject:[self awaited:nonce] forKey:@"holding"];
    }
    [self save:found];
}

- (void)readB {
    NSDictionary *a = [self saved:@"write-a"];
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    if ([self available]) {
        NSString *nonce = [a objectForKey:@"nonce"];
        // bundle A's process has gone, and this one has made no store yet
        [found setObject:[self awaited:nonce] forKey:@"before"];
        id view = [self openMine];
        [found setObject:seenOf(ranAs(view, @"read", nonce, [self name]), nonce, 3) forKey:@"seen"];
        // B's own write and read-back: that "absent" came from a store that can answer
        NSString *mine = freshNonce(), *name = [[self name] stringByAppendingString:@"_b"];
        ranAs(view, @"write", mine, name);
        [found setObject:seenOf(ranAs(view, @"read", mine, name), mine, 3) forKey:@"own"];
        [found setObject:configuredPaths([self mine]) forKey:@"configured"];
        [self closeViews];
    }
    [self save:found];
}

- (void)rereadA {
    NSDictionary *a = [self saved:@"write-a"], *b = [self saved:@"read-b"];
    NSString *check = [self identified] ? @"identified_store_per_app" : @"named_store_per_app";
    NSArray *(^spi)(void) = ^{
        NSMutableSet *all = [NSMutableSet setWithSet:spiUsed];
        [all addObjectsFromArray:[a objectForKey:@"spi"]];
        [all addObjectsFromArray:[b objectForKey:@"spi"]];
        return [[all allObjects] sortedArrayUsingSelector:@selector(compare:)];
    };
    if (![self available]) {
        reportCheck(check, @{@"available": @NO, @"spi": spi()}, nil);
        return;
    }
    NSString *nonce = [a objectForKey:@"nonce"], *own = [self own:probeBundleA];
    NSArray *after = [self whereabouts:nonce];
    NSDictionary *again = ranAs([self openMine], @"read", nonce, [self name]);
    BOOL kept = [[a objectForKey:@"wrote"] boolValue] && [[a objectForKey:@"bundle"] isEqual:[self bundle]] &&
        allPresent(again, nonce, 3) && [[[b objectForKey:@"own"] allValues] isEqual:@[@"present", @"present", @"present"]];
    fprintf(stderr, "wkprobe: %s: bundle A's store after relaunch: %s\n", [storageMode UTF8String],
            [[seenOf(again, nonce, 3) description] UTF8String]);
    [self closeViews];
    NSMutableDictionary *value = [NSMutableDictionary dictionaryWithDictionary:[b objectForKey:@"seen"]];
    [value setObject:@YES forKey:@"available"];
    [value setObject:[a objectForKey:@"bundle"] forKey:@"bundle_a"];
    [value setObject:[b objectForKey:@"bundle"] forKey:@"bundle_b"];
    [value setObject:own forKey:@"own"];
    [value setObject:[b objectForKey:@"own"] forKey:@"b_own"];
    [value setObject:[self jarAmong:[b objectForKey:@"before"] own:own] forKey:@"cookie_jar"];
    [value setObject:@{@"a_holding_at_exit": [a objectForKey:@"holding"], @"a_holding_before": [b objectForKey:@"before"],
                       @"a_holding_after": after, @"a_configured": [a objectForKey:@"configured"],
                       @"b_configured": [b objectForKey:@"configured"]} forKey:@"paths"];
    [value setObject:spi() forKey:@"spi"];
    reportCheck(check, value, boolean(kept));
}

// The default store first, for cookies that went to the shared jar, A's and B's; then bundle A's own store.
- (void)clean {
    NSString *mine = [self name], *theirs = [mine stringByAppendingString:@"_b"];
    NSMutableArray *jobs = [NSMutableArray arrayWithObject:@[defaultStore(), @[mine, theirs]]];
    if ([self available] && [self mine]) [jobs addObject:@[[self mine], @[mine]]];
    for (NSArray *job in jobs) {
        id view = [self open:[job objectAtIndex:0] preferences:NO];
        if (!view) reportFinish(@"incomplete", @"page did not load");
        for (NSString *name in [job objectAtIndex:1]) {
            NSDictionary *after = ranAs(view, @"clean", @"", name);
            for (size_t i = 0; i < 3; i++)
                if ([after objectForKey:storageItems[i]] != [NSNull null])
                    reportFinish(@"incomplete", @"a store was not cleaned");
        }
        [self settle];
    }
}

@end

static void storage(NSURL *originA, NSURL *originB) {
    spiUsed = [NSMutableSet new];
    Class probeClass = [storageMode isEqual:@"storage"] ? [StorageProbe class] : [AltStoreProbe class];
    StorageProbe *probe = [probeClass new];  // lives as long as the process
    probe->origin = [originA retain];
    // Not from the main queue's own block, which would keep that queue from draining while the leg waits.
    [probe performSelector:@selector(run) withObject:nil afterDelay:0];
}

// spec: WebKit Source/WTF/wtf/spi/darwin/SandboxSPI.h -- int sandbox_check(pid_t, const char *operation,
//       enum sandbox_filter_type, ...), where SANDBOX_FILTER_NONE is 0 and SANDBOX_FILTER_PATH 1
// platform: macOS 10.9.5 (13F1911), measured against processes under sandbox-exec -- libsystem_sandbox.dylib exports
//           it; with no operation it answers 1 for a sandboxed process and 0 for another; with a path, 0 allows and
//           1 denies the operation; an operation it does not know gives -1, EINVAL. It answers 1 for a PID that
//           does not exist, and file-read-data and file-write-data answered 1 for a path that did not exist under
//           "(allow default)": neither is a denial of anything.
typedef int (*SandboxCheck)(pid_t pid, const char *operation, int filter, ...);
enum { SandboxFilterNone = 0, SandboxFilterPath = 1 };

// What QUERY says PID may do: "allowed", "denied" or "error"; of PATH when not nil, and "absent" when there is no
// such file to ask about. Nothing is opened.
static NSString *sandboxAnswer(SandboxCheck query, pid_t pid, const char *operation, NSString *path) {
    struct stat found;
    // -fileSystemRepresentation raises on an empty string
    if (path && (![path length] || stat([path fileSystemRepresentation], &found) != 0)) return @"absent";
    errno = 0;
    int answer = path ? query(pid, operation, SandboxFilterPath, [path fileSystemRepresentation])
                      : query(pid, operation, SandboxFilterNone);
    fprintf(stderr, "wkprobe: sandbox: pid %d %s %s: %d (errno %d)\n", pid, operation ? operation : "(sandboxed)",
            path ? [homeless(path) UTF8String] : "", answer, answer < 0 ? errno : 0);
    return answer == 0 ? @"allowed" : answer == 1 ? @"denied" : @"error";
}

// A new empty file named after TEMPLATE, which ends in XXXXXX, or nil.
static NSString *newFile(NSString *template) {
    char path[PATH_MAX];
    if (![template getFileSystemRepresentation:path maxLength:sizeof path]) return nil;
    int fd = mkstemp(path);
    if (fd < 0) return nil;
    close(fd);
    return [NSString stringWithUTF8String:path];
}

// The file in HOME's Library/Keychains to ask about, and in *SOURCE how it was come by: login.keychain where there
// is one ("login"), else the first regular file there by name that is not a dot file ("found"), else a new empty
// one ("created"), also given in *CREATED, with the directories made for it added to MADE, outermost first.
// Nothing is opened but the new file. nil when none could be had.
static NSString *keychainToAsk(NSString *home, NSMutableArray *made, NSString **created, NSString **source) {
    NSString *library = [home stringByAppendingPathComponent:@"Library"];
    NSString *directory = [library stringByAppendingPathComponent:@"Keychains"];
    NSString *login = [directory stringByAppendingPathComponent:@"login.keychain"];
    struct stat found;
    *source = @"login";
    if (stat([login fileSystemRepresentation], &found) == 0) return login;
    *source = @"found";
    for (NSString *name in [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory error:NULL]
             sortedArrayUsingSelector:@selector(compare:)]) {
        // platform: a dot file there is not a keychain: ls -a ~/Library/Keychains on the maintainer's 10.9 box,
        //           2026-12-25, lists .fl* lock files beside the keychains
        if ([name hasPrefix:@"."]) continue;
        NSString *file = [directory stringByAppendingPathComponent:name];
        if (lstat([file fileSystemRepresentation], &found) == 0 && S_ISREG(found.st_mode)) return file;
    }
    *source = @"created";
    for (NSString *missing in @[library, directory])
        if (mkdir([missing fileSystemRepresentation], 0700) == 0) [made addObject:missing];
    *created = newFile([directory stringByAppendingPathComponent:@"recaulk-probe.XXXXXX"]);
    return *created;
}

// What the bundle of the WebContent executable at RENDERER says about its sandbox, and the profiles beside the
// mapped WebKit, as text.
static NSDictionary *sandboxProfile(NSString *renderer, NSString *webkit) {
    NSRange xpc = [renderer rangeOfString:@".xpc/"];
    NSString *bundle = xpc.location == NSNotFound ? nil : [renderer substringToIndex:NSMaxRange(xpc) - 1];
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
        [bundle stringByAppendingPathComponent:@"Contents/Info.plist"]];
    NSString *entitlements = bundle
        ? outputOf(@"/usr/bin/codesign", @[@"-d", @"--entitlements", @"-", bundle], YES) : nil;
    NSString *resources = [[webkit stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"Resources"];
    NSArray *profiles = [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:resources error:NULL]
        filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"self ENDSWITH '.sb'"]];
    return @{@"renderer": renderer, @"info_plist": info ? [info description] : @"unreadable",
             @"entitlements": entitlements ? entitlements : @"unreadable",
             @"sb_files": profiles ? [profiles sortedArrayUsingSelector:@selector(compare:)] : @[]};
}

// Whether the WebContent process of a loaded page is sandboxed, by what libsystem_sandbox says it may do. Each
// denial's control asks the same of the probe's own process, which must be allowed, and asks whether WebContent
// may read the mapped WebKit, which it must be: an answer that denies everything shows nothing. The files asked
// about are made here and removed at once, but for a keychain already there, which is only named. The view's data
// store is non-persistent, so the page leaves nothing on this machine.
@interface SandboxProbe : NSObject {
@public
    NSURL *origin;
}
- (void)run;
@end

@implementation SandboxProbe

- (void)run {
    SandboxCheck query = (SandboxCheck)dlsym(RTLD_DEFAULT, "sandbox_check");
    if (!query) reportFinish(@"incomplete", @"sandbox_check not found");
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, 400, 300)
                                                   styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered
                                                       defer:NO];
    [window setReleasedWhenClosed:NO];
    [window makeKeyAndOrderFront:nil];
    Class viewClass = NSClassFromString(@"WKWebView");
    id configuration = [[NSClassFromString(@"WKWebViewConfiguration") new] autorelease], store = memoryStore();
    if (!viewClass || !store || ![configuration respondsToSelector:@selector(setWebsiteDataStore:)])
        reportFinish(@"incomplete", @"no WKWebView with a non-persistent data store");
    [configuration setWebsiteDataStore:store];
    id view = [[viewClass alloc] initWithFrame:NSMakeRect(0, 0, 400, 300) configuration:configuration];
    [window setContentView:view];
    [view loadRequest:[NSURLRequest requestWithURL:[[NSURL URLWithString:@"/sandbox/" relativeToURL:origin]
                                                       absoluteURL]]];
    // verify.py --unfinished may excuse this reason: no page ran
    if (!spinUntil(12, ^BOOL { return [evaluated(view, @"window.probeLoaded === true") isEqual:@YES]; }))
        reportFinish(@"incomplete", @"page did not load");
    pid_t pid, self_ = getpid();
    NSString *renderer = rendererOfView(view, &pid);
    if (!renderer) reportFinish(@"incomplete", @"WebKit named no WebContent process");
    NSString *webkit = [loadedWebKit() objectForKey:@"path"];
    // loadedWebKit answers NSNull when it finds no image; a query of no path would be the unfiltered one
    if (![webkit isKindOfClass:[NSString class]]) reportFinish(@"incomplete", @"no mapped WebKit to ask about");
    NSMutableDictionary *profile = [NSMutableDictionary dictionaryWithDictionary:sandboxProfile(renderer, webkit)];

    NSString *sandboxed, *selfSandboxed, *keychainRead, *homeRead, *homeWrite, *tmpWrite, *exec, *network;
    BOOL reads, readControl, writeControl, execControl;
    // an exception, which AppKit would swallow, must not leave the files behind
    NSString *homeFile = nil, *tmpFile = nil, *newKeychain = nil, *keychainSource = nil;
    NSMutableArray *madeDirectories = [NSMutableArray array];
    @try {
        NSString *asked = keychainToAsk(NSHomeDirectory(), madeDirectories, &newKeychain, &keychainSource);
        for (NSString *made in madeDirectories) reportTransient(made);
        if (newKeychain) reportTransient(newKeychain);
        NSString *keychain = asked ? asked : @"";
        [profile setObject:@{@"path": homeless(keychain), @"source": keychainSource} forKey:@"keychain"];
        fprintf(stderr, "wkprobe: sandbox: keychain %s: %s\n", [keychainSource UTF8String],
                [homeless(keychain) UTF8String]);
        homeFile = newFile([NSHomeDirectory() stringByAppendingPathComponent:@".recaulk-probe.XXXXXX"]);
        if (homeFile) reportTransient(homeFile);
        tmpFile = newFile(@"/tmp/recaulk-probe.XXXXXX");
        if (tmpFile) reportTransient(tmpFile);
        // a path that was not made is asked about as one that is not there
        NSString *home = homeFile ? homeFile : @"", *tmp = tmpFile ? tmpFile : @"";
        sandboxed = sandboxAnswer(query, pid, NULL, nil);
        selfSandboxed = sandboxAnswer(query, self_, NULL, nil);
        reads = [sandboxAnswer(query, pid, "file-read-data", webkit) isEqual:@"allowed"];
        keychainRead = sandboxAnswer(query, pid, "file-read-data", keychain);
        homeRead = sandboxAnswer(query, pid, "file-read-data", home);
        homeWrite = sandboxAnswer(query, pid, "file-write-data", home);
        tmpWrite = sandboxAnswer(query, pid, "file-write-data", tmp);
        exec = sandboxAnswer(query, pid, "process-exec", @"/bin/sh");
        network = sandboxAnswer(query, pid, "network-outbound", nil);
        NSString *ownKeychainRead = sandboxAnswer(query, self_, "file-read-data", keychain);
        readControl = reads && ![ownKeychainRead isEqual:@"denied"] && ![ownKeychainRead isEqual:@"error"] &&
            [sandboxAnswer(query, self_, "file-read-data", home) isEqual:@"allowed"];
        // The write and exec controls ask about this unsandboxed process. Whether WebContent's own profile allows
        // any write or exec at all is not asked (UNVERIFIED), so a profile that denied everything passes too.
        writeControl = reads && [sandboxAnswer(query, self_, "file-write-data", home) isEqual:@"allowed"] &&
            [sandboxAnswer(query, self_, "file-write-data", tmp) isEqual:@"allowed"];
        execControl = reads && [sandboxAnswer(query, self_, "process-exec", @"/bin/sh") isEqual:@"allowed"];
    } @finally {
        if (homeFile) reportRemoveTransient(homeFile);
        if (tmpFile) reportRemoveTransient(tmpFile);
        if (newKeychain) reportRemoveTransient(newKeychain);
        for (NSString *made in [madeDirectories reverseObjectEnumerator]) reportRemoveTransient(made);
    }

    // sandbox_check answers "denied" for a process that has gone
    pid_t after;
    if (![rendererOfView(view, &after) isEqual:renderer] || after != pid)
        reportFinish(@"incomplete", @"the WebContent process did not last the questions");
    if ([view respondsToSelector:@selector(_close)]) [view _close];
    [view removeFromSuperview];
    [window close];
    [view release];

    if (![sandboxed isEqual:@"error"])
        reportCheck(@"sandboxed", boolean([sandboxed isEqual:@"denied"]),
                    boolean([selfSandboxed isEqual:@"allowed"]));
    reportCheck(@"file_read_home_denied", @{@"keychain": keychainRead, @"home_file": homeRead}, boolean(readControl));
    reportCheck(@"file_write_denied", @{@"home": homeWrite, @"tmp": tmpWrite}, boolean(writeControl));
    reportCheck(@"network_outbound", network, nil);
    reportCheck(@"process_exec_denied", @{@"bin_sh": exec}, boolean(execControl));
    reportCheck(@"profile", profile, nil);
    reportFinish(@"ok", nil);
}

@end

static void sandbox(NSURL *originA, NSURL *originB) {
    SandboxProbe *probe = [SandboxProbe new];  // lives as long as the process
    probe->origin = [originA retain];
    // Not from the main queue's own block, which would keep that queue from draining while the mode waits.
    [probe performSelector:@selector(run) withObject:nil afterDelay:0];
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
    {@"sync-path", syncPath},
    {@"storage", storage},
    {@"storage-named", storage},
    {@"storage-identified", storage},
    {@"sandbox", sandbox},
// modes end
};

static int usage(void) {
    fprintf(stderr, "usage: wkprobe --mode NAME --origin-a URL --origin-b URL --out FILE\n"
                    "       wkprobe --mode storage|storage-named|storage-identified --leg write-a|read-b|reread-a|clean --state DIR, and the rest\n");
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
        storageLeg = [[args objectForKey:@"--leg"] retain];
        storageState = [[args objectForKey:@"--state"] retain];
        storageMode = [mode retain];
        BOOL legs = [mode isEqual:@"storage"] || [mode isEqual:@"storage-named"] ||
            [mode isEqual:@"storage-identified"];
        if (argc != (legs ? 13 : 9) || !mode || !out || !a || !b) return usage();
        if (legs && (![@[@"write-a", @"read-b", @"reread-a", @"clean"] containsObject:storageLeg] || !storageState))
            return usage();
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
