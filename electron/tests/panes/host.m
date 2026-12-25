// spec: host.h
#import "host.h"
#import <mach/mach_time.h>
#import <pthread.h>
#import <stdio.h>
#import <unistd.h>

NSURL *paneOrigin;
BOOL paneRealInput = YES;

// ---- time and the report

double paneNow(void) {
    static mach_timebase_info_data_t base;
    static uint64_t start;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mach_timebase_info(&base); start = mach_absolute_time(); });
    return (double)(mach_absolute_time() - start) * base.numer / base.denom / 1e6;
}

double paneWall(void) { return [[NSDate date] timeIntervalSince1970] * 1000; }

NSNumber *paneTenth(double value) { return @(round(value * 10) / 10); }

static FILE *report;
static NSObject *reportLock;

void paneReportOpen(NSString *path) {
    reportLock = [NSObject new];
    report = fopen([path fileSystemRepresentation], "w");
    if (!report) {
        fprintf(stderr, "panes: cannot write %s\n", [path fileSystemRepresentation]);
        _exit(3);
    }
}

static void line(NSDictionary *object) {
    NSData *data = [NSJSONSerialization isValidJSONObject:object]
        ? [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL] : nil;
    @synchronized (reportLock) {
        if (data) fwrite([data bytes], 1, [data length], report);
        else fprintf(report, "{\"unwritable\": \"%s\"}", [[[object allKeys] description] UTF8String]);
        fputc('\n', report);
        fflush(report);
    }
}

void paneCheck(NSString *name, id value) {
    line(@{@"check": name, @"value": value ? value : [NSNull null]});
}

void paneFinish(NSString *status, NSString *reason) {
    line(@{@"status": status, @"reason": reason ? reason : [NSNull null]});
    _exit(0);
}

void (*paneAtEnd)(void);

// The status goes out first, so the driver has it whatever follows; read_report keeps the first.
void paneTimeUp(void) {
    line(@{@"status": @"incomplete", @"reason": @"timeout"});
    if (paneAtEnd) {
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_main_queue(), ^{ paneAtEnd(); dispatch_semaphore_signal(done); });
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
    }
    _exit(0);
}

void paneSpin(double ms) { paneUntil(ms, nil); }

// platform: a mode runs in a call from the run loop, not in a block of the main queue, so the queue drains here too
BOOL paneUntil(double ms, BOOL (^done)(void)) {
    double end = paneNow() + ms;
    for (;;) {
        @autoreleasepool {
            if (done && done()) return YES;
            double left = end - paneNow();
            if (left <= 0) return NO;
            NSEvent *event = [NSApp nextEventMatchingMask:NSAnyEventMask
                                                untilDate:[NSDate dateWithTimeIntervalSinceNow:MIN(left, 4) / 1000]
                                                   inMode:NSDefaultRunLoopMode dequeue:YES];
            if (event) [NSApp sendEvent:event];
        }
    }
}

// ---- the window

@implementation PaneWindow

- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }

- (void)resignKeyWindow {
    keyLosses++;
    [super resignKeyWindow];
}
- (void)regainKey {
    if ([self isKeyWindow] && [NSApp isActive]) return;
    [NSApp activateIgnoringOtherApps:YES];
    [self makeKeyAndOrderFront:nil];
    paneUntil(1000, ^BOOL { return [self isKeyWindow]; });
}

- (BOOL)makeFirstResponder:(NSResponder *)responder {
    BOOL guests = guarded && [responder isKindOfClass:[NSView class]] && [(NSView *)responder isDescendantOf:guarded];
    if (guests && refuse && !allow) {
        refusals++;
        return NO;
    }
    return [super makeFirstResponder:responder];
}

- (BOOL)give:(NSView *)view {
    BOOL was = allow;
    allow = YES;
    BOOL took = [self firstResponder] == view || [self makeFirstResponder:view];
    allow = was;
    return took;
}

- (void)sendEvent:(NSEvent *)event {
    BOOL key = [event type] == NSKeyDown || [event type] == NSKeyUp;
    if (key && holding) {
        if (!queue) queue = [NSMutableArray new];
        [queue addObject:event];
        held++;
        return;
    }
    [super sendEvent:event];
    if (holdAfterTab && [event type] == NSKeyDown && [event keyCode] == 48) {
        holding = YES;
        NSInteger mine = ++holdNumber;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (holding && mine == holdNumber) {
                holdTimeouts++;
                [self releaseKeys];
            }
        });
    }
}

// The held keys go on in their order; a Tab among them starts the wait again, with the rest still held.
- (void)releaseKeys {
    holding = NO;
    while ([queue count] && !holding) {
        NSEvent *event = [[[queue objectAtIndex:0] retain] autorelease];
        [queue removeObjectAtIndex:0];
        held--;
        [self sendEvent:event];
    }
}

@end

// A view whose points are the page's: from the top left.
@interface PaneContent : NSView
@end
@implementation PaneContent
- (BOOL)isFlipped { return YES; }
@end

// ---- the clip view and its gate

@implementation PaneClip

- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        gated = YES;
        lastWheel = -1000;
        pressQueue = [NSMutableArray new];
        burstQueue = [NSMutableArray new];
        CALayer *layer = [CALayer layer];
        CGColorRef cyan = CGColorCreateGenericRGB(0, 0.9, 0.9, 1);
        [layer setBackgroundColor:cyan];
        CGColorRelease(cyan);
        [layer setMasksToBounds:YES];
        [self setLayer:layer];
        [self setWantsLayer:YES];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (NSView *)hitTest:(NSPoint)point {
    NSPoint here = [self convertPoint:point fromView:[self superview]];
    if ([self isHidden] || !NSPointInRect(here, [self bounds])) return nil;
    if (!NSIsEmptyRect(hole) && NSPointInRect(here, hole)) return nil;
    return gated ? self : [super hitTest:point];
}

- (void)pass:(NSEvent *)event {
    switch ([event type]) {
        case NSLeftMouseDown:
            [stage->window give:stage->guest];
            [stage->guest mouseDown:event];
            break;
        case NSLeftMouseDragged: [stage->guest mouseDragged:event]; break;
        case NSLeftMouseUp: [stage->guest mouseUp:event]; break;
        case NSScrollWheel: [stage->guest scrollWheel:event]; break;
        default: break;
    }
}

// Presses are settled one at a time and in order: what follows a press that is still being asked about waits behind it.
- (void)advance {
    while (!asking && [pressQueue count]) {
        NSEvent *event = [[[pressQueue objectAtIndex:0] retain] autorelease];
        [pressQueue removeObjectAtIndex:0];
        if ([event type] != NSLeftMouseDown) {
            if (pressIsGuests) [self pass:event];
            if ([event type] == NSLeftMouseUp) pressIsGuests = NO;
            continue;
        }
        asking = YES;
        [stage ask:[stage pageOf:event] kind:@"press" then:^(BOOL mine) {
            asking = NO;
            pressIsGuests = mine;
            if (mine) [self pass:event];
            [self advance];
        }];
    }
}
- (void)wait:(NSEvent *)event {
    [pressQueue addObject:event];
    [self advance];
}
- (void)mouseDown:(NSEvent *)event { [self wait:event]; }
- (void)mouseDragged:(NSEvent *)event { [self wait:event]; }
- (void)mouseUp:(NSEvent *)event { [self wait:event]; }

// A wheel burst ends after a quarter of a second without an event; the first event of each is asked about.
- (void)scrollWheel:(NSEvent *)event {
    double now = paneNow();
    BOOL fresh = now - lastWheel > 250;
    lastWheel = now;
    if (askingWheel) {
        [burstQueue addObject:event];
        return;
    }
    if (!fresh) {
        if (burstIsGuests) [self pass:event];
        return;
    }
    askingWheel = YES;
    [burstQueue addObject:event];
    [stage ask:[stage pageOf:event] kind:@"wheel" then:^(BOOL mine) {
        askingWheel = NO;
        burstIsGuests = mine;
        if (mine) for (NSEvent *waiting in burstQueue) [self pass:waiting];
        [burstQueue removeAllObjects];
    }];
}

@end

// ---- the stage

id paneConfiguration(void) {
    id configuration = [[NSClassFromString(@"WKWebViewConfiguration") new] autorelease];
    [configuration setWebsiteDataStore:[NSClassFromString(@"WKWebsiteDataStore") nonPersistentDataStore]];
    return configuration;
}

id paneEvaluate(id view, NSString *script, id world) {
    __block id answer = nil;
    __block BOOL answered = NO;
    [view evaluateJavaScript:script inFrame:nil inContentWorld:world completionHandler:^(id result, NSError *error) {
        if (error) fprintf(stderr, "panes: %.80s: %s\n", [script UTF8String], [[error description] UTF8String]);
        answer = [result retain];
        answered = YES;
    }];
    paneUntil(3000, ^BOOL { return answered; });
    return answered ? [answer autorelease] : nil;
}

@implementation PaneStage

- (id)initWithGuest:(BOOL)withGuest query:(NSString *)query {
    if (!(self = [super init])) return nil;
    hides = stalls = YES;
    guestAtAll = withGuest;
    asks = [NSMutableArray new];
    guestLog = [NSMutableArray new];
    swallowed = [NSMutableArray new];
    placements = [NSMutableArray new];
    for (NSString *name in @[@"WKWebView", @"WKWebViewConfiguration", @"WKContentWorld", @"WKUserScript", @"WKWebsiteDataStore"])
        if (!NSClassFromString(name)) paneFinish(@"incomplete", [name stringByAppendingString:@" is missing"]);
    for (NSString *name in @[@"evaluateJavaScript:inFrame:inContentWorld:completionHandler:", @"_close",
                             @"takeSnapshotWithConfiguration:completionHandler:"])
        if (![NSClassFromString(@"WKWebView") instancesRespondToSelector:NSSelectorFromString(name)])
            paneFinish(@"incomplete", [@"WKWebView does not take " stringByAppendingString:name]);

    NSRect screen = [[NSScreen mainScreen] frame];
    window = [[PaneWindow alloc] initWithContentRect:NSMakeRect(40, MAX(40, NSHeight(screen) - 680), 800, 600)
                                           styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    window->refuse = YES;
    content = [[PaneContent alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
    [content setWantsLayer:YES];
    [window setContentView:content];

    id configuration = paneConfiguration();
    embedderController = [[configuration userContentController] retain];
    world = [[NSClassFromString(@"WKContentWorld") worldWithName:@"preload"] retain];
    [embedderController addScriptMessageHandler:self contentWorld:world name:@"pane"];
    // spec: run_panes.py -- PANE_PAGES is the directory the server serves
    NSString *source = [NSString stringWithContentsOfFile:[NSString stringWithFormat:@"%s/pane-host.js",
        getenv("PANE_PAGES") ? getenv("PANE_PAGES") : "."] encoding:NSUTF8StringEncoding error:NULL];
    if (!source) paneFinish(@"incomplete", @"no pane-host.js");
    [embedderController addUserScript:[[[NSClassFromString(@"WKUserScript") alloc] initWithSource:source
        injectionTime:0 forMainFrameOnly:YES inContentWorld:world] autorelease]];
    embedder = [[NSClassFromString(@"WKWebView") alloc] initWithFrame:[content bounds] configuration:configuration];
    [content addSubview:embedder];
    NSString *address = [@"/embedder.html" stringByAppendingString:query ? query : @""];
    [embedder loadRequest:[NSURLRequest requestWithURL:[[NSURL URLWithString:address relativeToURL:paneOrigin] absoluteURL]]];
    if (withGuest) [self openGuest:@""];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeFirstResponder:embedder];

    // a page that stops reporting may have moved the element: the guest goes until the next report
    [NSTimer scheduledTimerWithTimeInterval:0.02 target:self selector:@selector(watch:) userInfo:nil repeats:YES];
    return self;
}

- (void)openGuest:(NSString *)query {
    id configuration = paneConfiguration();
    guestController = [[configuration userContentController] retain];
    [guestController addScriptMessageHandler:self contentWorld:[NSClassFromString(@"WKContentWorld") pageWorld] name:@"guest"];
    guest = [[NSClassFromString(@"WKWebView") alloc] initWithFrame:NSMakeRect(0, 0, 536, 260) configuration:configuration];
    [guest setUIDelegate:self];
    clip = [[PaneClip alloc] initWithFrame:NSMakeRect(0, 0, 536, 260)];
    clip->stage = self;
    [clip addSubview:guest];
    [clip setHidden:YES];
    window->guarded = guest;
    guestReady = NO;
    [content addSubview:clip positioned:NSWindowAbove relativeTo:embedder];
    NSString *address = [@"/guest.html" stringByAppendingString:query];
    [guest loadRequest:[NSURLRequest requestWithURL:[[NSURL URLWithString:address relativeToURL:paneOrigin] absoluteURL]]];
}

// The six rules' order: the handler, then _close, then release; a closed view is never used again.
- (void)closeGuest {
    if (!guest) return;
    if ([window firstResponder] == guest) [window give:embedder];
    [guestController removeScriptMessageHandlerForName:@"guest" contentWorld:[NSClassFromString(@"WKContentWorld") pageWorld]];
    [guest setUIDelegate:nil];
    [guest _close];
    window->guarded = nil;
    [clip removeFromSuperview];
    [guest removeFromSuperview];
    clip->stage = nil;
    [guest release];
    [clip release];
    [guestController release];
    guest = guestController = nil;
    clip = nil;
}

- (BOOL)load {
    // a guest is ready once it has drawn, and it draws only once the embedder's page has placed it
    if (!paneUntil(15000, ^BOOL { return everPlaced && (!guestAtAll || guestReady); }))
        paneFinish(@"incomplete", everPlaced ? @"the guest's page did not draw" : @"the embedder's page did not load");
    if (!paneUntil(5000, ^BOOL { return [window isKeyWindow] && [NSApp isActive]; })) {
        [NSApp activateIgnoringOtherApps:YES];
        [window makeKeyAndOrderFront:nil];
        if (!paneUntil(3000, ^BOOL { return [window isKeyWindow]; }))
            paneFinish(@"incomplete", @"the window never became key, so no input would be real");
    }
    paneSpin(300);
    return YES;
}

- (id)page:(NSString *)script {
    return paneEvaluate(embedder, script, [NSClassFromString(@"WKContentWorld") pageWorld]);
}
- (id)host:(NSString *)script { return paneEvaluate(embedder, script, world); }
- (id)inGuest:(NSString *)script {
    return paneEvaluate(guest, script, [NSClassFromString(@"WKContentWorld") pageWorld]);
}

- (NSPoint)pageOf:(NSEvent *)event { return [content convertPoint:[event locationInWindow] fromView:nil]; }

static double number(NSDictionary *from, NSString *key) {
    id value = [from objectForKey:key];
    return [value isKindOfClass:[NSNumber class]] ? [value doubleValue] : 0;
}

- (void)place:(NSDictionary *)where {
    if (!clip) return;
    // the host's own bound: never outside the embedder, whatever the page says
    NSRect shown = NSIntersectionRect(NSMakeRect(number(where, @"cx"), number(where, @"cy"), number(where, @"cw"),
                                                 number(where, @"ch")), [embedder frame]);
    guestRect = NSMakeRect(number(where, @"x"), number(where, @"y"), number(where, @"w"), number(where, @"h"));
    BOOL covered = [[where objectForKey:@"over"] length] || [[where objectForKey:@"moving"] boolValue];
    BOOL hidden = NSIsEmptyRect(shown) || (hides && covered);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!NSIsEmptyRect(shown)) {
        [clip setFrame:shown];
        NSRect inside = NSOffsetRect(guestRect, -NSMinX(shown), -NSMinY(shown));
        if (!NSEqualRects(inside, [guest frame])) [guest setFrame:inside];
    }
    if ([clip isHidden] != hidden) {
        [clip setHidden:hidden];
        if (!hidden) guestShownAt = paneNow();
    }
    [CATransaction commit];
    [CATransaction flush];
}

- (void)watch:(NSTimer *)timer {
    if (stalls && !paused && everPlaced && clip && ![clip isHidden] && paneNow() - lastPlacement > 100) {
        stallHides++;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        [clip setHidden:YES];
        [CATransaction commit];
        [CATransaction flush];
    }
}

// WKScriptMessageHandler.h
- (void)userContentController:(id)sender didReceiveScriptMessage:(id)message {
    NSDictionary *body = [message body];
    if (![body isKindOfClass:[NSDictionary class]]) return;
    NSString *kind = [body objectForKey:@"k"];
    if ([message webView] == guest && guest) {
        if ([kind isEqual:@"ready"]) guestReady = YES;
        else if ([kind isEqual:@"tabbed"]) [window releaseKeys];
        else if ([guestLog count] < 5000) [guestLog addObject:body];
        return;
    }
    if ([message webView] != embedder) return;
    if ([kind isEqual:@"place"]) {
        everPlaced = YES;
        lastPlacement = paneNow();
        placed++;
        if (paused) return;
        if (delay > 0)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_MSEC)), dispatch_get_main_queue(),
                           ^{ [self place:body]; });
        else [self place:body];
    } else if ([kind isEqual:@"swallowed"]) {
        [swallowed addObject:body];
    } else if ([kind isEqual:@"focus"] && guest) {
        // Tab, or the page calling the element's focus(): the host's own decision, so the window lets it through
        focusRequests++;
        [window give:guest];
        [guest evaluateJavaScript:[[body objectForKey:@"back"] boolValue] ? @"probe.enter(true)" : @"probe.enter(false)"
                          inFrame:nil inContentWorld:[NSClassFromString(@"WKContentWorld") pageWorld]
                completionHandler:^(id result, NSError *error) {}];
    } else if ([kind isEqual:@"tabbed"]) {
        [window releaseKeys];
    }
}

// WKUIDelegatePrivate.h: Tab went past the guest's last field, or Shift-Tab past its first
- (void)_webView:(id)webView takeFocus:(NSInteger)direction {
    takeFocusCalls++;
    if (webView != guest) return;
    [window give:embedder];
    [embedder evaluateJavaScript:direction == 0 ? @"paneLeave(true)" : @"paneLeave(false)" inFrame:nil inContentWorld:world
               completionHandler:^(id result, NSError *error) {}];
}

// WKUIDelegate.h: the guest's dialog, held open for 700 ms and shown to nobody, so only WebKit's own part is measured
- (void)webView:(id)webView runJavaScriptAlertPanelWithMessage:(NSString *)message initiatedByFrame:(id)frame
    completionHandler:(void (^)(void))done {
    alerts++;
    void (^answer)(void) = [[done copy] autorelease];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ answer(); });
}

- (void)ask:(NSPoint)point kind:(NSString *)kind then:(void (^)(BOOL mine))then {
    double began = paneNow(), wall = paneWall();
    NSString *script = [NSString stringWithFormat:@"paneAt(%.2f, %.2f)", point.x, point.y];
    void (^act)(BOOL) = [[then copy] autorelease];
    __block BOOL settled = NO;
    [embedder evaluateJavaScript:script inFrame:nil inContentWorld:world completionHandler:^(id seen, NSError *error) {
        BOOL late = settled;
        settled = YES;
        BOOL answer = [seen isKindOfClass:[NSDictionary class]], mine = answer && [[seen objectForKey:@"mine"] boolValue];
        [asks addObject:@{@"kind": kind, @"x": paneTenth(point.x), @"y": paneTenth(point.y), @"ms": paneTenth(paneNow() - began),
                          @"wall": paneTenth(wall), @"mine": @(mine), @"late": @(late),
                          @"t": answer ? [seen objectForKey:@"t"] : @(-1),
                          @"ex": paneTenth(point.x - number(answer ? seen : nil, @"x")),
                          @"ey": paneTenth(point.y - number(answer ? seen : nil, @"y"))}];
        if (late) return;
        // the guest goes where the page says it is now, so the event lands on what the page has at this point
        if (mine) [self place:seen];
        act(mine);
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (settled) return;
        settled = YES;
        act(NO);
    });
}

static id taken(NSMutableArray *log) {
    NSArray *copy = [[log copy] autorelease];
    [log removeAllObjects];
    return copy;
}
- (id)takeAsks { return taken(asks); }
- (id)takeGuestLog { return taken(guestLog); }
- (id)takeSwallowed { return taken(swallowed); }

@end

// ---- snapshots

NSImage *paneSnapshot(id view, double ms) {
    __block NSImage *picture = nil;
    __block BOOL answered = NO;
    [view takeSnapshotWithConfiguration:nil completionHandler:^(NSImage *image, NSError *error) {
        picture = [image retain];
        answered = YES;
    }];
    paneUntil(ms, ^BOOL { return answered; });
    return answered ? [picture autorelease] : nil;
}

NSDictionary *paneShares(NSImage *image) {
    CGImageRef picture = [image CGImageForProposedRect:NULL context:nil hints:nil];
    if (!picture) return @{};
    enum { SIDE = 40 };
    static uint8_t pixels[SIDE * SIDE * 4];
    memset(pixels, 0, sizeof pixels);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, SIDE, SIDE, 8, SIDE * 4, space,
                                                 (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextDrawImage(context, CGRectMake(0, 0, SIDE, SIDE), picture);
    CGContextRelease(context);
    CGColorSpaceRelease(space);
    NSMutableDictionary *shares = [NSMutableDictionary dictionary];
    for (int i = 0; i < SIDE * SIDE; i++) {
        const uint8_t *p = pixels + i * 4;
        // what was never painted is not black
        NSString *name = p[3] < 128 ? @"clear" : [NSString stringWithFormat:@"%c", pane_class(p[0], p[1], p[2])];
        [shares setObject:@([[shares objectForKey:name] doubleValue] + 1.0 / (SIDE * SIDE)) forKey:name];
    }
    for (NSString *name in [shares allKeys])
        [shares setObject:@(round([[shares objectForKey:name] doubleValue] * 1000) / 1000) forKey:name];
    return shares;
}

// ---- input

static CGPoint onDisplay(PaneStage *stage, double x, double y) {
    NSPoint inWindow = [stage->content convertPoint:NSMakePoint(x, y) toView:nil];
    NSRect there = [stage->window convertRectToScreen:NSMakeRect(inWindow.x, inWindow.y, 0, 0)];
    // the window server counts from the top left of the first screen
    return CGPointMake(there.origin.x, NSMaxY([[[NSScreen screens] objectAtIndex:0] frame]) - there.origin.y);
}

void paneMouse(PaneStage *stage, CGEventType type, double x, double y) {
    if (paneRealInput) {
        CGEventRef event = CGEventCreateMouseEvent(NULL, type, onDisplay(stage, x, y), kCGMouseButtonLeft);
        if (type != kCGEventMouseMoved) CGEventSetIntegerValueField(event, kCGMouseEventClickState, 1);
        CGEventSetFlags(event, (CGEventFlags)0);
        CGEventPost(kCGHIDEventTap, event);
        CFRelease(event);
        return;
    }
    static NSInteger count;
    NSEventType kind = type == kCGEventLeftMouseDown ? NSLeftMouseDown : type == kCGEventLeftMouseUp ? NSLeftMouseUp
        : type == kCGEventLeftMouseDragged ? NSLeftMouseDragged : NSMouseMoved;
    [NSApp postEvent:[NSEvent mouseEventWithType:kind location:[stage->content convertPoint:NSMakePoint(x, y) toView:nil]
        modifierFlags:0 timestamp:[[NSProcessInfo processInfo] systemUptime] windowNumber:[stage->window windowNumber]
        context:nil eventNumber:++count clickCount:1 pressure:1] atStart:NO];
}

void paneClick(PaneStage *stage, double x, double y) {
    paneMouse(stage, kCGEventMouseMoved, x, y);
    paneMouse(stage, kCGEventLeftMouseDown, x, y);
    paneMouse(stage, kCGEventLeftMouseUp, x, y);
}

// The window server sends a wheel event to what is under the pointer, so the pointer goes there first.
void paneWheel(PaneStage *stage, double x, double y, int pixels) {
    CGEventRef event = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, pixels);
    if (paneRealInput) {
        paneMouse(stage, kCGEventMouseMoved, x, y);
        CGEventPost(kCGHIDEventTap, event);
    } else {
        CGEventSetLocation(event, onDisplay(stage, x, y));
        [NSApp postEvent:[NSEvent eventWithCGEvent:event] atStart:NO];
    }
    CFRelease(event);
}

static int keyCode(unichar key) {
    static const unsigned char letters[26] = {0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9,
                                              13, 7, 16, 6};
    if (key >= 'a' && key <= 'z') return letters[key - 'a'];
    return key == '\t' ? 48 : key == '\r' ? 36 : key == 27 ? 53 : 49;
}

void paneKey(PaneStage *stage, unichar key, CGEventFlags flags) {
    for (int down = 1; down >= 0; down--) {
        if (paneRealInput) {
            CGEventRef event = CGEventCreateKeyboardEvent(NULL, (CGKeyCode)keyCode(key), down);
            CGEventSetFlags(event, flags);
            CGEventPost(kCGHIDEventTap, event);
            CFRelease(event);
        } else {
            NSString *text = [NSString stringWithCharacters:&key length:1];
            [NSApp postEvent:[NSEvent keyEventWithType:down ? NSKeyDown : NSKeyUp location:NSZeroPoint
                modifierFlags:(NSUInteger)flags timestamp:[[NSProcessInfo processInfo] systemUptime]
                windowNumber:[stage->window windowNumber] context:nil characters:text charactersIgnoringModifiers:text
                isARepeat:NO keyCode:(unsigned short)keyCode(key)] atStart:NO];
        }
    }
}

// ---- captures

static CGRect sampleRect;
static CGWindowID sampleWindow;
static volatile BOOL sampling;
static pthread_t sampler;
static NSMutableString *samples;
static double costTotal, costMost, sampleBegan, sampleEnded, sampleWall;
static NSInteger sampleCount, unreadable;

static BOOL capture(pane_sample *seen) {
    CGImageRef image = CGWindowListCreateImage(sampleRect, kCGWindowListOptionIncludingWindow, sampleWindow,
                                               kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution);
    if (!image) return NO;
    CGBitmapInfo info = CGImageGetBitmapInfo(image);
    CGImageAlphaInfo alpha = (CGImageAlphaInfo)(info & kCGBitmapAlphaInfoMask);
    BOOL first = alpha == kCGImageAlphaPremultipliedFirst || alpha == kCGImageAlphaFirst || alpha == kCGImageAlphaNoneSkipFirst;
    BOOL little = (info & kCGBitmapByteOrderMask) == kCGBitmapByteOrder32Little;
    pane_order order = first ? (little ? (pane_order){2, 1, 0} : (pane_order){1, 2, 3})
                             : (little ? (pane_order){3, 2, 1} : (pane_order){0, 1, 2});
    CFDataRef data = CGImageGetBitsPerPixel(image) == 32 ? CGDataProviderCopyData(CGImageGetDataProvider(image)) : NULL;
    size_t width = CGImageGetWidth(image);
    int scale = (int)(width / PANE_COLUMN_WIDTH);
    BOOL read = data && pane_decode(CFDataGetBytePtr(data), width, CGImageGetHeight(image), CGImageGetBytesPerRow(image),
                                    order, scale, seen);
    if (data) CFRelease(data);
    CGImageRelease(image);
    return read;
}

static void aim(PaneStage *stage) {
    CGPoint corner = onDisplay(stage, 100, 0);
    sampleRect = CGRectMake(corner.x, corner.y, PANE_COLUMN_WIDTH, 600);
    sampleWindow = (CGWindowID)[stage->window windowNumber];
}

pane_sample paneLook(PaneStage *stage, BOOL *read) {
    pane_sample seen = {-1, -1, -1, -1, -1, -1, '?'};
    aim(stage);
    BOOL done = capture(&seen);
    if (read) *read = done && seen.frame >= 0;
    return seen;
}

// At most 125 captures a second, each written "START,TOOK,FRAME,OPEN,MARKERTOP,MARKERBOTTOM,PANETOP,PANEBOTTOM,MIDDLE;",
// with the times in tenths of a millisecond, START counted from the first capture.
static void *sample(void *unused) {
    while (sampling) {
        @autoreleasepool {
            pane_sample seen;
            double began = paneNow();
            BOOL read = capture(&seen);
            double took = paneNow() - began;
            sampleCount++;
            costTotal += took;
            costMost = MAX(costMost, took);
            if (read)
                [samples appendFormat:@"%.0f,%.0f,%d,%d,%d,%d,%d,%d,%c;", (began - sampleBegan) * 10, took * 10, seen.frame,
                    seen.open, seen.marker_top, seen.marker_bottom, seen.pane_top, seen.pane_bottom, seen.middle];
            else unreadable++;
            double rest = 8 - (paneNow() - began);
            usleep(rest > 1 ? (useconds_t)(rest * 1000) : 1000);
        }
    }
    return NULL;
}

void paneSampleStart(PaneStage *stage) {
    aim(stage);
    samples = [NSMutableString new];
    costTotal = costMost = 0;
    sampleCount = unreadable = 0;
    sampleBegan = paneNow();
    sampleWall = paneWall();
    sampling = YES;
    if (pthread_create(&sampler, NULL, sample, NULL) != 0) paneFinish(@"incomplete", @"no thread for the captures");
}

NSString *paneSampleStop(void) {
    sampling = NO;
    pthread_join(sampler, NULL);
    sampleEnded = paneNow();
    return [samples autorelease];
}

double paneSampleWall(void) { return sampleWall; }

NSDictionary *paneSampleCost(void) {
    return @{@"captures": @(sampleCount), @"unreadable": @(unreadable), @"mean_ms": paneTenth(costTotal / MAX(1, sampleCount)),
             @"most_ms": paneTenth(costMost), @"per_second": paneTenth(sampleCount * 1000.0 / MAX(1, sampleEnded - sampleBegan))};
}
