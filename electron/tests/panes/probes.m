// spec: launch.c, run_panes.py -- panes --mode NAME --variant NAME --origin URL [--http ORIGIN] [--https ORIGIN] --seconds N
//       --out FILE runs one mode and writes its report (host.h) to FILE. The probes say what they saw; verify_panes.py
//       says what it means, against the limits of the pane design. Each mode's comment names its positive control: the
//       part that must see the failure the mode looks for, or the mode cannot pass.
#import <Carbon/Carbon.h>
#import <CoreVideo/CoreVideo.h>
#import <QuartzCore/QuartzCore.h>
#import <libproc.h>
#import <mach/mach.h>
#import <sys/sysctl.h>
#import <unistd.h>
#import "../probes/report.h"
#import "host.h"

static NSString *httpOrigin, *httpsOrigin, *loopOrigin;
static double paneSeconds;
static BOOL plainVariant;

static id parsed(id text) {
    if (![text isKindOfClass:[NSString class]]) return [NSNull null];
    id value = [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding]
                                               options:NSJSONReadingAllowFragments error:NULL];
    return value ? value : [NSNull null];
}
static id orNull(id value) { return value ? value : [NSNull null]; }

// What one stretch of a mode saw, in the page's and the guest's own words.
static NSDictionary *seenBy(PaneStage *stage, NSArray *posted, NSString *captures) {
    return @{@"posted": posted, @"asks": [stage takeAsks], @"guest": [stage takeGuestLog],
             @"embedder": parsed([stage page:@"probe.take()"]), @"swallowed": [stage takeSwallowed],
             @"stall_hides": @(stage->stallHides), @"key_losses": @(stage->window->keyLosses), @"samples": captures ? captures : @"",
             @"samples_wall": paneTenth(paneSampleWall())};
}
static void forget(PaneStage *stage) {
    [stage->window regainKey];
    [stage page:@"probe.take()"];
    [stage takeAsks];
    [stage takeGuestLog];
    [stage takeSwallowed];
    stage->stallHides = stage->window->keyLosses = 0;
}
static NSDictionary *post(NSString *kind, double x, double y) {
    return @{@"kind": kind, @"x": @(x), @"y": @(y), @"wall": paneTenth(paneWall())};
}

// Whether input posted to the window server arrives; if it does not, the probes hand events to the application instead,
// and the report says so: that leaves out the window server's own routing.
static void chooseInput(PaneStage *stage) {
    BOOL (^arrives)(void) = ^BOOL {
        [stage page:@"probe.take()"];
        paneClick(stage, 60, 300);
        paneSpin(400);
        id log = parsed([stage page:@"probe.take()"]);
        if (![log isKindOfClass:[NSArray class]]) return NO;
        for (NSDictionary *entry in log)
            if ([[entry objectForKey:@"k"] isEqual:@"mousedown"] && [[entry objectForKey:@"x"] doubleValue] == 60) return YES;
        return NO;
    };
    BOOL real = arrives() || arrives();
    if (!real) paneRealInput = NO;
    BOOL any = real || arrives();
    [stage takeAsks];
    paneCheck(@"input", @{@"channel": real ? @"window server" : any ? @"application" : @"none"});
    if (!any) paneFinish(@"incomplete", @"no posted click reached the page");
}

static PaneStage *stageWith(BOOL guest) {
    PaneStage *stage = [[PaneStage alloc] initWithGuest:guest query:nil];
    [stage load];
    BOOL read = NO;
    pane_sample first = paneLook(stage, &read);
    paneCheck(@"capture", @{@"read": @(read), @"marker": @[@(first.marker_top), @(first.marker_bottom)],
                            @"pane": @[@(first.pane_top), @(first.pane_bottom)],
                            @"middle": [NSString stringWithFormat:@"%c", first.middle]});
    return stage;
}

// ---- rate: how fast this machine draws. The page counts its animation frames and paints the count; a capture that shows a
// new count is a frame that reached the window server.

static void rate(void) {
    CVDisplayLinkRef link = NULL;
    double nominal = 0;
    if (CVDisplayLinkCreateWithActiveCGDisplays(&link) == kCVReturnSuccess) {
        CVTime period = CVDisplayLinkGetNominalOutputVideoRefreshPeriod(link);
        if (period.timeValue) nominal = (double)period.timeScale / period.timeValue;
        CVDisplayLinkRelease(link);
    }
    PaneStage *stage = stageWith(YES);
    for (NSString *with in @[@"pane", @"pane_and_captures", @"pane_captures_and_motion"]) {
        BOOL captures = ![with isEqual:@"pane"];
        if ([with hasSuffix:@"motion"]) [stage page:@"probe.move('scroll')"];
        paneSpin(200);
        double before = [[stage page:@"probe.frames()"] doubleValue], began = paneNow();
        if (captures) paneSampleStart(stage);
        paneSpin(2500);
        NSString *samples = captures ? paneSampleStop() : @"";
        double after = [[stage page:@"probe.frames()"] doubleValue], ms = paneNow() - began;
        paneCheck(with, @{@"animation_frames_per_second": paneTenth((after - before) * 1000 / ms), @"samples": samples,
                          @"captures": captures ? (id)paneSampleCost() : (id)[NSNull null]});
    }
    [stage page:@"probe.move(null)"];
    // the overlap check on a page of a real app's size
    id elements = [stage page:@"probe.ballast(3000)"];
    id cost = [stage host:@"paneCost()"];
    [stage page:@"probe.ballast(0)"];
    paneCheck(@"overlap_check_cost", @{@"elements": orNull(elements), @"cost": orNull(cost)});
    paneCheck(@"display", @{@"nominal_hz": paneTenth(nominal), @"scale": @([[NSScreen mainScreen] backingScaleFactor]),
                            @"screen": NSStringFromRect([[NSScreen mainScreen] frame])});
    paneFinish(@"ok", nil);
}

// ---- P0: does a secure page load an http script, frame or fetch? The page comes over TLS (leg "served") and, in case this
// guest has no TLS server WebKit accepts, by loadSimulatedRequest with an https address (leg "simulated"): the check reads
// only the document's origin. Control: the same page over http loads them all.

@interface PlainLoader : NSObject {
@public
    BOOL challenged;    // WebKit asked about the certificate
    NSString *failure;  // what it said of a page it did not load
}
@end
@implementation PlainLoader
- (void)failed:(NSError *)error {
    [failure release];
    failure = [[NSString alloc] initWithFormat:@"%@ %ld: %@", [error domain], (long)[error code], [error localizedDescription]];
}
- (void)webView:(id)view didFailProvisionalNavigation:(id)navigation withError:(NSError *)error { [self failed:error]; }
- (void)webView:(id)view didFailNavigation:(id)navigation withError:(NSError *)error { [self failed:error]; }
// WKNavigationDelegate.h: the probe's own certificate, made for this run, is accepted
- (void)webView:(id)view didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
    completionHandler:(void (^)(NSInteger disposition, NSURLCredential *credential))done {
    challenged = YES;
    SecTrustRef trust = [[challenge protectionSpace] serverTrust];
    if (trust) done(0, [NSURLCredential credentialForTrust:trust]);  // NSURLSessionAuthChallengeUseCredential
    else done(1, nil);  // NSURLSessionAuthChallengePerformDefaultHandling
}
@end

static void p0(void) {
    if (![httpOrigin length]) paneFinish(@"incomplete", @"localhost. did not resolve to the IPv4 listener with only loopback addresses");
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(80, 80, 400, 300) styleMask:NSTitledWindowMask
                                                     backing:NSBackingStoreBuffered defer:NO];
    [window makeKeyAndOrderFront:nil];
    id world = [NSClassFromString(@"WKContentWorld") pageWorld];
    NSString *beside = [NSString stringWithUTF8String:getenv("PANE_PAGES") ? getenv("PANE_PAGES") : "."];
    NSString *html = [NSString stringWithContentsOfFile:[beside stringByAppendingPathComponent:@"p0/page.html"]
                                               encoding:NSUTF8StringEncoding error:NULL];
    // In 52339404059 only the first page (HTTP) had no callbacks. Exchange
    // the two served pages, keeping their URLs, stores and time budgets.
    BOOL stalled = NO;
    for (NSString *leg in @[@"served", @"control", @"simulated", @"httpReplay"]) {
        // Only after the real measurements. Supply the same HTML at the HTTP
        // origin without fetching the document. Leave 16 s before the watchdog
        // for the 3 s poll, its last evaluation, sampling and teardown.
        BOOL replay = [leg isEqual:@"httpReplay"];
        if (replay && (!plainVariant || !stalled || paneNow() >= (paneSeconds - 20) * 1000)) continue;
        PlainLoader *loader = [PlainLoader new];
        NSString *origin = (replay || [leg isEqual:@"control"]) ? httpOrigin : [leg isEqual:@"served"] ? httpsOrigin
                                                                                          : @"https://pane-probe.invalid";
        if (![origin length]) {
            paneCheck(leg, @{@"loaded": @NO, @"why": @"no TLS server"});
            continue;
        }
        id view = [[NSClassFromString(@"WKWebView") alloc] initWithFrame:NSMakeRect(0, 0, 400, 300)
                                                           configuration:paneConfiguration()];
        [view setNavigationDelegate:loader];
        [[window contentView] addSubview:view];
        NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:
            [NSString stringWithFormat:@"%@/p0/page.html?http=%@&loop=%@&leg=%@", origin, httpOrigin, loopOrigin, leg]]];
        double began = paneNow();
        if (![leg isEqual:@"simulated"] && !replay) [view loadRequest:request];
        else if (html && [view respondsToSelector:@selector(loadSimulatedRequest:responseHTMLString:)])
            [view loadSimulatedRequest:request responseHTMLString:html];
        // In run 52322622488 the control page was present at the sample with no callbacks yet.
        // Poll for 11 + 8 + 8 seconds. Individual evaluations can overrun the polls.
        // The independent 36-second watchdog still ends a stalled measurement as incomplete.
        __block double firstSeen = -1;
        paneUntil(replay ? 3000 : [leg isEqual:@"control"] ? 11000 : 8000, ^BOOL {
            id count = paneEvaluate(view, @"window.p0 ? window.p0.settled : -1", world);
            if (![count isKindOfClass:[NSNumber class]] || [count intValue] < 0) return NO;
            if (firstSeen < 0) firstSeen = paneNow() - began;
            return [count intValue] >= 6;
        });
        paneSpin(500);
        id sample = parsed(paneEvaluate(view, @"JSON.stringify(window.p0 || null)", world));
        if ([leg isEqual:@"control"] && [sample isKindOfClass:[NSDictionary class]])
            stalled = [[sample objectForKey:@"settled"] isEqual:@0];
        paneCheck(leg, @{@"loaded": @([sample isKindOfClass:[NSDictionary class]]),
                         @"firstSeenMs": firstSeen < 0 ? [NSNull null] : paneTenth(firstSeen),
                         @"sampleMs": paneTenth(paneNow() - began),
                         @"challenged": @(loader->challenged), @"error": orNull(loader->failure),
                         @"address": orNull(paneEvaluate(view, @"location.protocol + ' ' + isSecureContext", world)),
                         @"ran": sample});
        [view _close];
        [view removeFromSuperview];
        [view release];
    }
    paneFinish(@"ok", nil);
}

// ---- P7: a guest clipped to one point. Controls: a guest that is itself one point says 1, and a page that never loaded
// gives a snapshot without the guest's colour.

static NSDictionary *guestState(PaneStage *stage) {
    NSImage *picture = paneSnapshot(stage->guest, 4000);
    return @{@"size": orNull([stage inGuest:@"probe.size()"]), @"snapshot": picture ? (id)paneShares(picture) : (id)[NSNull null],
             @"snapshot_size": picture ? NSStringFromSize([picture size]) : @"",
             @"clip": NSStringFromRect([stage->clip frame]), @"frame": NSStringFromRect([stage->guest frame])};
}

static void p7(void) {
    PaneStage *stage = stageWith(YES);
    paneCheck(@"open", guestState(stage));
    // a guest opened while its element is already parked, as a background tab is
    [stage closeGuest];
    [stage page:@"probe.park(true)"];
    paneSpin(300);
    [stage openGuest:@"?parked"];
    BOOL ready = paneUntil(8000, ^BOOL { return stage->guestReady; });
    paneSpin(300);
    paneCheck(@"parked", guestState(stage));
    paneCheck(@"parked_animates", @{@"two_frames": @(ready)});
    [stage page:@"document.getElementById('pane').style.width = '436px'; document.getElementById('pane').style.height = '200px'"];
    paneSpin(700);
    paneCheck(@"parked_resized", guestState(stage));
    // back in view: when a capture shows it
    double began = paneNow();
    [stage page:@"probe.park(false)"];
    __block BOOL read = NO;
    BOOL shown = paneUntil(3000, ^BOOL { return paneLook(stage, &read).middle == 'G'; });
    paneCheck(@"unparked", @{@"shown": @(shown), @"ms": paneTenth(paneNow() - began), @"read": @(read)});
    // for the record: hidden, as an overlap hides it
    stage->paused = YES;
    [stage->clip setHidden:YES];
    paneSpin(300);
    paneCheck(@"hidden", guestState(stage));
    // controls
    [stage->clip setHidden:NO];
    [stage->guest setFrame:NSMakeRect(0, 0, 1, 1)];
    paneSpin(700);
    paneCheck(@"control_one_point", @{@"size": orNull([stage inGuest:@"probe.size()"])});
    id empty = [[NSClassFromString(@"WKWebView") alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)
                                                        configuration:paneConfiguration()];
    NSImage *nothing = paneSnapshot(empty, 4000);
    paneCheck(@"control_never_loaded", nothing ? (id)paneShares(nothing) : (id)[NSNull null]);
    paneFinish(@"ok", nil);
}

// ---- P2a: a hole in the guest. Control: without the hole, the same point shows the guest and gives it the click.

static void p2a(void) {
    PaneStage *stage = stageWith(YES);
    chooseInput(stage);
    double left = NSMinX([stage->clip frame]), top = NSMinY([stage->clip frame]);
    for (int holed = 0; holed < 2; holed++) {
        if (holed) {
            stage->clip->hole = NSMakeRect(0, 60, 120, 80);
            CAShapeLayer *mask = [CAShapeLayer layer];
            CGMutablePathRef path = CGPathCreateMutable();
            CGPathAddRect(path, NULL, NSRectToCGRect([stage->clip bounds]));
            CGPathAddRect(path, NULL, NSRectToCGRect(stage->clip->hole));
            [mask setFrame:NSRectToCGRect([stage->clip bounds])];
            [mask setPath:path];
            [mask setFillRule:kCAFillRuleEvenOdd];
            CGPathRelease(path);
            [[stage->clip layer] setMask:mask];
            [CATransaction flush];
        }
        paneSpin(500);
        forget(stage);
        BOOL read = NO;
        pane_sample seen = paneLook(stage, &read);  // the middle, y = 300, is inside the hole: 200 + 60 to 200 + 140
        NSArray *points = @[post(@"in", left + 30, top + 100), post(@"in", left + 110, top + 70), post(@"out", left + 200, top + 100),
                            post(@"out", left + 40, top + 180)];  // no two at one x: that is how a click is known
        for (NSDictionary *point in points) {
            paneClick(stage, [[point objectForKey:@"x"] doubleValue], [[point objectForKey:@"y"] doubleValue]);
            paneSpin(350);
        }
        paneCheck(holed ? @"hole" : @"control_no_hole",
                  @{@"read": @(read), @"middle": [NSString stringWithFormat:@"%c", seen.middle],
                    @"middle_in_hole": @(300 > top + 60 && 300 < top + 140), @"seen": seenBy(stage, points, nil)});
    }
    paneFinish(@"ok", nil);
}

// ---- P2b: finding overlaps. Every click carries its number in its x, so what each page got is matched to what was posted.
// Controls: "neither" (nothing hides, nothing asks) must put clicks on the guest under an overlay and keep its pixels there.

static NSArray *clicks(PaneStage *stage, double ms, double every, BOOL pointer, BOOL wheels) {
    NSMutableArray *posted = [NSMutableArray array];
    double end = paneNow() + ms, next = paneNow();
    for (int n = 0; paneNow() < end; n++) {
        double x = 140 + n % 90, y = 292 + n % 16;
        // the pointer is on its way there, a step a frame
        if (pointer) for (int step = 5; step > 0; step--) {
            paneMouse(stage, kCGEventMouseMoved, x + step * 14, y + step * 3);
            paneSpin(8);
        }
        BOOL wheel = wheels && n % 5 == 4;
        [posted addObject:post(wheel ? @"wheel" : @"click", x, y)];
        if (wheel) paneWheel(stage, x, y, -10); else paneClick(stage, x, y);
        next += every;
        paneSpin(MAX(1, next - paneNow()));
    }
    paneSpin(700);
    return posted;
}

static void p2b(void) {
    PaneStage *stage = stageWith(YES);
    chooseInput(stage);
    NSString *const kinds = @"['menu', 'modal', 'toast', 'tooltip', 'transparent']";

    // nothing over the pane but the permanent root, which takes no pointer events: it must be shown, and get its clicks
    forget(stage);
    paneSampleStart(stage);
    NSArray *posted = clicks(stage, 2000, 200, NO, YES);
    paneCheck(@"clear", seenBy(stage, posted, paneSampleStop()));

    // a press held while an overlay opens stays the guest's to its end: no button stuck down
    forget(stage);
    paneMouse(stage, kCGEventLeftMouseDown, 150, 300);
    paneSpin(300);
    [stage page:@"probe.open('modal')"];
    paneSpin(300);
    paneMouse(stage, kCGEventLeftMouseDragged, 160, 310);
    paneMouse(stage, kCGEventLeftMouseUp, 160, 310);
    paneSpin(400);
    [stage page:@"probe.settle()"];
    paneSpin(400);
    paneCheck(@"held_press", seenBy(stage, @[], nil));

    // each kind by itself, opened and closed at rest, with a click on it and one after it
    for (NSString *kind in @[@"menu", @"modal", @"toast", @"tooltip", @"transparent"]) {
        forget(stage);
        paneSampleStart(stage);
        NSMutableArray *all = [NSMutableArray array];
        for (int n = 0; n < 4; n++) {
            [stage page:[NSString stringWithFormat:@"probe.open('%@')", kind]];
            paneSpin(350);
            [all addObject:post(@"click", 140 + n * 2, 300)];
            paneClick(stage, 140 + n * 2, 300);
            paneSpin(250);
            [stage page:@"probe.settle()"];
            paneSpin(350);
            [all addObject:post(@"click", 141 + n * 2, 300)];
            paneClick(stage, 141 + n * 2, 300);
            paneSpin(250);
        }
        paneSpin(300);
        paneCheck(kind, seenBy(stage, all, paneSampleStop()));
    }

    // an overlay that opens in the middle of a scroll. Only a burst's first event is asked about, as the design has it, so
    // what the guest gets after the opening is counted, not judged
    forget(stage);
    NSMutableArray *scrolled = [NSMutableArray array];
    for (int n = 0; n < 4; n++) {
        for (int step = 0; step < 8; step++) {
            if (step == 3) [stage page:@"probe.open('menu')"];
            [scrolled addObject:post(@"wheel", 150, 300)];
            paneWheel(stage, 150, 300, -4);
            paneSpin(40);
        }
        paneSpin(300);
        [stage page:@"probe.settle()"];
        paneSpin(400);
    }
    paneCheck(@"scrolling", seenBy(stage, scrolled, nil));

    // an overlay that appears under a moving pointer: as the host would run; with only the question at each press; and with
    // neither, the control
    for (NSString *how in @[@"moving", @"asks_only", @"control_neither"]) {
        BOOL both = [how isEqual:@"moving"], neither = [how isEqual:@"control_neither"];
        stage->hides = both;
        // an ungated press goes to the guest at once, so its window must let the guest have the keyboard too
        stage->clip->gated = stage->window->refuse = !neither;
        paneSpin(300);
        forget(stage);
        double moves = [[stage inGuest:@"probe.moves()"] doubleValue];
        [stage page:[NSString stringWithFormat:@"probe.toggle(%@, 230, 260)", kinds]];
        paneSampleStart(stage);
        posted = clicks(stage, both ? 11000 : 5000, 90, YES, YES);
        NSString *samples = paneSampleStop();
        [stage page:@"probe.settle()"];
        paneSpin(300);
        NSMutableDictionary *seen = [NSMutableDictionary dictionaryWithDictionary:seenBy(stage, posted, samples)];
        [seen setObject:paneSampleCost() forKey:@"captures"];
        [seen setObject:@([[stage inGuest:@"probe.moves()"] doubleValue] - moves) forKey:@"guest_mouse_moves"];
        paneCheck(how, seen);
    }
    stage->hides = stage->clip->gated = stage->window->refuse = YES;
    paneFinish(@"ok", nil);
}

// ---- P3: how far the guest trails its element. The marker beside the element is drawn by the page, so one capture shows
// both. Controls: with every placement held back 200 ms the captures must show the trail, and with no question asked the
// presses must land at stale positions.

static void p3(void) {
    PaneStage *stage = stageWith(YES);
    chooseInput(stage);
    for (NSString *kind in @[@"scroll", @"slide", @"resize", @"transform", @"wheel", @"wheel-busy", @"control_late"]) {
        BOOL late = [kind isEqual:@"control_late"], wheel = [kind hasPrefix:@"wheel"];
        stage->delay = late ? 200 : 0;
        stage->hides = stage->stalls = !late;
        stage->clip->gated = stage->window->refuse = !late;
        [stage page:@"probe.move(null)"];
        paneSpin(300);
        forget(stage);
        [stage page:[NSString stringWithFormat:@"probe.move('%@')", late ? @"slide" : kind]];
        paneSampleStart(stage);
        NSMutableArray *posted = [NSMutableArray array];
        double end = paneNow() + 4000, press = paneNow();
        for (int n = 0, step = 0; paneNow() < end; step++) {
            // over the marker's column, which is the page's and scrolls it
            if (wheel) paneWheel(stage, 60, 300, step / 25 % 2 ? 4 : -4);
            if (paneNow() >= press) {
                // near the moving edge, so that some presses find the guest where the element no longer is
                double x = 140 + n % 90, y = ([kind isEqual:@"resize"] ? 380 : 420) + n % 40;
                [posted addObject:post(@"click", x, y)];
                paneClick(stage, x, y);
                n++;
                press += 130;
            }
            paneSpin(16);
        }
        NSString *samples = paneSampleStop();
        paneSpin(700);
        NSMutableDictionary *seen = [NSMutableDictionary dictionaryWithDictionary:seenBy(stage, posted, samples)];
        [seen setObject:paneSampleCost() forKey:@"captures"];
        paneCheck(kind, seen);
    }
    paneFinish(@"ok", nil);
}

// ---- P4: the keyboard. Controls: with the guest made first responder in mid-typing its page must see the keys, and with
// the window's refusal switched off the guest's own attempts are recorded.

static void type(PaneStage *stage, NSString *keys, double pace) {
    for (NSUInteger i = 0; i < [keys length]; i++) {
        unichar key = [keys characterAtIndex:i];
        // '<' is Shift-Tab
        paneKey(stage, key == '<' ? '\t' : key, key == '<' ? kCGEventFlagMaskShift : (CGEventFlags)0);
        if (pace > 0) paneSpin(pace);
    }
}

static NSDictionary *keysSeen(PaneStage *stage, NSString *sent) {
    paneSpin(600);
    return @{@"sent": sent, @"guest": [stage takeGuestLog], @"embedder": parsed([stage page:@"probe.take()"]),
             @"fields": parsed([stage page:@"probe.values()"]), @"guest_fields": parsed([stage inGuest:@"probe.values()"]),
             @"refusals": @(stage->window->refusals), @"alerts": @(stage->alerts), @"take_focus": @(stage->takeFocusCalls),
             @"focus_requests": @(stage->focusRequests), @"hold_timeouts": @(stage->window->holdTimeouts),
             @"key_losses": @(stage->window->keyLosses),
             @"first_responder": [stage->window firstResponder] == stage->guest ? @"guest"
                 : [stage->window firstResponder] == stage->embedder ? @"embedder" : @"other"};
}

static void startKeys(PaneStage *stage, BOOL inGuest) {
    [stage->window regainKey];
    [stage inGuest:@"probe.attack(false)"];
    [stage->window give:inGuest ? stage->guest : stage->embedder];
    paneSpin(150);
    if (inGuest) [stage inGuest:@"probe.enter(false)"]; else [stage page:@"probe.focus('before')"];
    [stage page:@"probe.clear()"];
    [stage inGuest:@"probe.clear()"];
    paneSpin(150);
    forget(stage);
    stage->window->refusals = stage->window->holdTimeouts = stage->window->keyLosses = 0;
    stage->alerts = stage->takeFocusCalls = stage->focusRequests = 0;
}

static NSString *inputSource(void) {
    TISInputSourceRef source = TISCopyCurrentKeyboardInputSource();
    if (!source) return @"";
    NSString *name = [[(NSString *)TISGetInputSourceProperty(source, kTISPropertyInputSourceID) copy] autorelease];
    CFRelease(source);
    return name ? name : @"";
}

// Enables NAME, and selects it when asked; the status of each, or why there was none.
static NSDictionary *useSource(NSString *name, BOOL select) {
    NSDictionary *wanted = @{(NSString *)kTISPropertyInputSourceID: name};
    CFArrayRef list = TISCreateInputSourceList((CFDictionaryRef)wanted, true);
    if (!list || CFArrayGetCount(list) == 0) {
        if (list) CFRelease(list);
        return @{@"name": name, @"missing": @YES};
    }
    TISInputSourceRef source = (TISInputSourceRef)CFArrayGetValueAtIndex(list, 0);
    NSMutableDictionary *did = [NSMutableDictionary dictionaryWithObject:name forKey:@"name"];
    [did setObject:@(TISEnableInputSource(source)) forKey:@"enable"];
    if (select) [did setObject:@(TISSelectInputSource(source)) forKey:@"select"];
    CFRelease(list);
    return did;
}
static NSString *sourceBefore;
static void restoreSource(void) {
    if ([sourceBefore length]) useSource(sourceBefore, YES);
}

static void editMenu(void) {
    NSMenu *bar = [[NSMenu new] autorelease], *edit = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    for (NSString *title in @[@"App", @"Edit"]) {
        NSMenuItem *item = [bar addItemWithTitle:title action:NULL keyEquivalent:@""];
        if ([title isEqual:@"Edit"]) [item setSubmenu:edit];
    }
    [NSApp setMainMenu:bar];
}

static void p4(void) {
    NSString *const letters = @"abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz";
    editMenu();
    PaneStage *stage = stageWith(YES);
    chooseInput(stage);
    sourceBefore = [inputSource() copy];
    paneAtEnd = restoreSource;
    NSDictionary *us = useSource(@"com.apple.keylayout.US", YES);
    paneCheck(@"input_source", @{@"was": sourceBefore, @"us": us, @"is": inputSource()});

    startKeys(stage, NO);
    type(stage, @"abcdef", 40);
    paneCheck(@"quiet", keysSeen(stage, @"abcdef"));

    // the guest takes every way it has while the user types in the app
    startKeys(stage, NO);
    [stage inGuest:@"probe.attack(true)"];
    type(stage, letters, 60);
    paneCheck(@"attacked", keysSeen(stage, letters));

    // a guest page that grabs the keyboard as it loads
    startKeys(stage, NO);
    stage->guestReady = NO;
    [stage->guest loadRequest:[NSURLRequest requestWithURL:
        [[NSURL URLWithString:@"/guest.html?grab" relativeToURL:paneOrigin] absoluteURL]]];
    type(stage, letters, 60);
    paneUntil(3000, ^BOOL { return stage->guestReady; });
    paneCheck(@"loaded_grabbing", keysSeen(stage, letters));

    // Tab in, through both of the guest's fields and out, and Shift-Tab back: at a person's pace, then with no pause
    for (NSString *name in @[@"tab", @"tab_fast"]) {
        startKeys(stage, NO);
        stage->window->holdAfterTab = YES;
        NSString *keys = @"a\tb\tc\td<e<f<g";
        type(stage, keys, [name isEqual:@"tab"] ? 250 : 0);
        paneSpin(1200);
        paneCheck(name, keysSeen(stage, keys));
        stage->window->holdAfterTab = NO;
        [stage->window releaseKeys];
    }

    // Command keys: one no menu has, then Select All and a letter, which replaces the text of one page only
    for (NSString *name in @[@"command_embedder", @"command_guest"]) {
        BOOL inGuest = [name hasSuffix:@"guest"];
        startKeys(stage, inGuest);
        type(stage, @"xy", 60);
        paneKey(stage, 'j', kCGEventFlagMaskCommand);
        paneSpin(200);
        paneKey(stage, 'a', kCGEventFlagMaskCommand);
        paneSpin(300);
        type(stage, @"z", 60);
        paneCheck(name, keysSeen(stage, @"xyjaz"));
    }

    // a composition: Option-E then E makes one letter of two keys, here with the guest grabbing in between
    for (NSString *name in @[@"compose_embedder", @"compose_guest"]) {
        BOOL inGuest = [name hasSuffix:@"guest"];
        startKeys(stage, inGuest);
        if (!inGuest) [stage inGuest:@"probe.attack(true)"];
        paneSpin(200);
        paneKey(stage, 'e', kCGEventFlagMaskAlternate);
        paneSpin(400);
        type(stage, @"eq", 200);
        paneCheck(name, keysSeen(stage, @"eeq"));
    }

    // an input method, if this machine will switch to one: alone, then with the guest grabbing, so that only the guest
    // differs. TextInputSources.h: a mode can be enabled and selected only once the method it belongs to is enabled
    startKeys(stage, NO);
    NSArray *tried = @[useSource(@"com.apple.inputmethod.Kotoeri", NO), useSource(@"com.apple.inputmethod.Kotoeri.Japanese", YES)];
    paneSpin(700);
    NSString *is = inputSource();
    for (NSString *name in @[@"input_method", @"input_method_attacked"]) {
        NSMutableDictionary *seen = [NSMutableDictionary dictionaryWithObjectsAndKeys:is, @"source", tried, @"tried", nil];
        if ([is rangeOfString:@"Kotoeri"].length) {
            startKeys(stage, NO);
            if ([name hasSuffix:@"attacked"]) [stage inGuest:@"probe.attack(true)"];
            type(stage, @"ka", 200);
            paneKey(stage, '\r', (CGEventFlags)0);
            [seen addEntriesFromDictionary:keysSeen(stage, @"ka\r")];
        } else [seen setObject:@YES forKey:@"unavailable"];
        paneCheck(name, seen);
    }
    useSource(@"com.apple.keylayout.US", YES);
    paneSpin(300);

    // the controls
    startKeys(stage, NO);
    type(stage, @"abc", 60);
    paneSpin(200);
    [stage->window give:stage->guest];
    [stage inGuest:@"probe.enter(false)"];
    type(stage, @"def", 60);
    paneCheck(@"control_moved", keysSeen(stage, @"abcdef"));
    startKeys(stage, NO);
    stage->window->refuse = NO;
    [stage inGuest:@"probe.attack(true)"];
    type(stage, letters, 60);
    paneCheck(@"without_refusal", keysSeen(stage, letters));
    stage->window->refuse = YES;
    [stage inGuest:@"probe.attack(false)"];
    restoreSource();
    paneFinish(@"ok", nil);
}

// ---- P8: opening and closing. Two panes stay open throughout. Controls: those two must be seen alive at the end, and 60 MB
// taken on purpose must show in the figure for memory.

static double residentMB(void) {
    struct mach_task_basic_info info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return -1;
    return info.resident_size / 1048576.0;
}

static NSSet *webContents(void) {
    static pid_t pids[4096];
    int bytes = proc_listpids(PROC_ALL_PIDS, 0, pids, sizeof pids);
    NSMutableSet *found = [NSMutableSet set];
    for (int i = 0; i < bytes / (int)sizeof(pid_t); i++) {
        char path[PROC_PIDPATHINFO_MAXSIZE];
        if (pids[i] > 0 && proc_pidpath(pids[i], path, sizeof path) > 0 && strstr(path, "com.apple.WebKit.WebContent"))
            [found addObject:@(pids[i])];
    }
    return found;
}

static NSArray *sorted(NSSet *set) { return [[set allObjects] sortedArrayUsingSelector:@selector(compare:)]; }

static void p8(void) {
    NSSet *others = webContents();
    PaneStage *stage = stageWith(YES);
    // a second pane that stays, outside the stage's care
    id second = [[NSClassFromString(@"WKWebView") alloc] initWithFrame:NSMakeRect(0, 0, 200, 100)
                                                         configuration:paneConfiguration()];
    [stage->content addSubview:second];
    [second loadRequest:[NSURLRequest requestWithURL:[[NSURL URLWithString:@"/p0/frame.html" relativeToURL:paneOrigin] absoluteURL]]];
    id first = stage->guest;
    paneUntil(8000, ^BOOL { return [second _webProcessIdentifier] > 0; });
    paneSpin(500);
    NSArray *kept = @[@([stage->embedder _webProcessIdentifier]), @([first _webProcessIdentifier]), @([second _webProcessIdentifier])];
    // the first pane is kept too: the cycles use the stage's own slot, so it is set aside
    PaneClip *aside = stage->clip;
    [stage->guestController retain];
    stage->guest = nil;
    stage->clip = nil;
    aside->stage = nil;
    [aside setHidden:NO];
    double before = residentMB(), began = paneNow(), warm = 0;
    NSMutableArray *closed = [NSMutableArray array], *memory = [NSMutableArray array];
    int cycles = 0, slow = 0;
    while (cycles < 50 && paneNow() - began < (paneSeconds - 50) * 1000) {
        @autoreleasepool {
            [stage openGuest:[NSString stringWithFormat:@"?n=%d", cycles]];
            if (!paneUntil(6000, ^BOOL { return stage->guestReady; })) slow++;
            [closed addObject:@([stage->guest _webProcessIdentifier])];
            [stage closeGuest];
        }
        paneSpin(30);
        cycles++;
        if (cycles == 5) warm = residentMB();
        if (cycles % 5 == 0) [memory addObject:paneTenth(residentMB())];
    }
    double ended = paneNow();
    NSMutableSet *(^left)(void) = ^NSMutableSet * {
        NSMutableSet *now = [NSMutableSet setWithSet:webContents()];
        [now minusSet:others];
        [now minusSet:[NSSet setWithArray:kept]];
        return now;
    };
    // the limit is 10 s; the watch goes on to 30 s, which tells a slow machine from a process that stays
    __block double gone = -1;
    __block NSSet *atTen = nil;
    paneUntil(30000, ^BOOL {
        NSSet *still = left();
        if (!atTen && paneNow() - ended >= 10000) atTen = [still retain];
        if ([still count]) return NO;
        gone = paneNow() - ended;
        return YES;
    });
    NSSet *stay = left();
    id pool = [[stage->embedder configuration] processPool];
    NSSet *warmed = [pool respondsToSelector:@selector(_prewarmedProcessIdentifiersForTesting)]
        ? [pool _prewarmedProcessIdentifiersForTesting] : nil;
    double after = residentMB();
    NSSet *now = webContents();
    NSMutableArray *alive = [NSMutableArray array];
    for (NSNumber *pid in kept) [alive addObject:@([now containsObject:pid])];
    paneCheck(@"cycles", @{@"cycles": @(cycles), @"slow": @(slow), @"seconds": paneTenth((ended - began) / 1000),
                           @"closed": closed, @"left_after_10s": sorted(atTen ? atTen : stay), @"left_after_30s": sorted(stay), @"all_gone_ms": paneTenth(gone),
                           @"prewarmed": warmed ? (id)sorted(warmed) : (id)[NSNull null],
                           @"cached": [pool respondsToSelector:@selector(_processCacheSize)] ? @([pool _processCacheSize]) : @(-1)});
    // the pages of a closed guest still counted in memory after 50 cycles: before the first guest, and after five
    paneCheck(@"memory", @{@"before_mb": paneTenth(before), @"after_five_mb": paneTenth(warm), @"after_mb": paneTenth(after),
                           @"every_five": memory});
    size_t size = 60 << 20;
    char *held = malloc(size);
    if (held) for (size_t i = 0; i < size; i += 1024) held[i] = (char)(i / 1024 + 1);
    paneCheck(@"control", @{@"kept_alive": alive, @"kept": kept, @"grew_mb": paneTenth(residentMB() - after),
                            @"held": @(held && held[1024] != 0)});
    free(held);
    paneFinish(@"ok", nil);
}

// ---- the modes

static const struct {
    const char *name;
    void (*run)(void);
} modes[] = {
// modes begin
    {"rate", rate},
    {"p0", p0},
    {"p2a", p2a},
    {"p2b", p2b},
    {"p3", p3},
    {"p4", p4},
    {"p7", p7},
    {"p8", p8},
// modes end
};

@interface PaneRunner : NSObject {
@public
    void (*run)(void);
}
- (void)go;
@end
@implementation PaneRunner
- (void)go { run(); }
@end

int pane_main(int argc, char **argv);
__attribute__((visibility("default"))) int pane_main(int argc, char **argv) {
    @autoreleasepool {
        NSMutableDictionary *given = [NSMutableDictionary dictionary];
        for (int i = 1; i + 1 < argc; i += 2)
            [given setObject:[NSString stringWithUTF8String:argv[i + 1]] forKey:[NSString stringWithUTF8String:argv[i]]];
        NSString *mode = [given objectForKey:@"--mode"], *variant = [given objectForKey:@"--variant"],
                 *out = [given objectForKey:@"--out"];
        paneOrigin = [[NSURL URLWithString:[given objectForKey:@"--origin"] ? [given objectForKey:@"--origin"] : @""] retain];
        httpOrigin = [[given objectForKey:@"--http"] retain];
        httpsOrigin = [[given objectForKey:@"--https"] retain];
        loopOrigin = [[given objectForKey:@"--origin"] retain];
        plainVariant = [variant isEqual:@"plain"];
        paneSeconds = [[given objectForKey:@"--seconds"] doubleValue];
        PaneRunner *runner = [PaneRunner new];
        for (size_t m = 0; m < sizeof modes / sizeof modes[0]; m++)
            if (mode && strcmp([mode UTF8String], modes[m].name) == 0) runner->run = modes[m].run;
        if (!runner->run || !out || ![@[@"plain", @"spi", @"plist", @"other-layers"] containsObject:orNull(variant)] ||
            !paneOrigin || paneSeconds < 10) {
            fprintf(stderr, "usage: panes --mode MODE --variant plain|spi|plist|other-layers --origin URL --seconds N --out FILE"
                            " [--http ORIGIN] [--https ORIGIN]\n");
            return 2;
        }
        paneReportOpen(out);
        paneNow();
        // a strict timer off the main thread, so that a mode that blocks is still reported, before the driver's own limit
        dispatch_source_t bound = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT,
            dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0));
        dispatch_source_set_timer(bound, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((paneSeconds - 4) * NSEC_PER_SEC)),
                                  DISPATCH_TIME_FOREVER, NSEC_PER_SEC / 2);
        dispatch_source_set_event_handler(bound, ^{ paneTimeUp(); });
        dispatch_resume(bound);

        // spec: WebKit WebViewImpl.mm "useRemoteLayerTree" -- WebKit draws through the remote layer tree on four physical
        //       cores or more, and otherwise not. A small guest would measure only what few real Macs do.
        int cores = 0;
        size_t size = sizeof cores;
        sysctlbyname("hw.physicalcpu", &cores, &size, NULL, 0);
        BOOL remote = cores >= 4;
        if ([variant isEqual:@"other-layers"]) {
            remote = !remote;
            NSMutableDictionary *arguments = [NSMutableDictionary dictionaryWithDictionary:
                [[NSUserDefaults standardUserDefaults] volatileDomainForName:NSArgumentDomain]];
            [arguments setObject:@(remote) forKey:@"WebKit2UseRemoteLayerTreeDrawingArea"];
            [[NSUserDefaults standardUserDefaults] removeVolatileDomainForName:NSArgumentDomain];
            [[NSUserDefaults standardUserDefaults] setVolatileDomain:arguments forName:NSArgumentDomain];
        }
        // before any view, as the header asks: "before any web content process is launched"
        Class pool = NSClassFromString(@"WKProcessPool");
        if ([variant isEqual:@"spi"]) {
            if (![pool respondsToSelector:@selector(_setLinkedOnOrAfterEverything)])
                paneFinish(@"incomplete", @"+[WKProcessPool _setLinkedOnOrAfterEverything] is missing");
            [pool _setLinkedOnOrAfterEverything];
        }
        id listed = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"AquaWebKitSDKAlignedBehaviors"];
        if ([variant isEqual:@"plist"] != (listed != nil))
            paneFinish(@"incomplete", @"the bundle's Info.plist is not this variant's");
        paneCheck(@"machine", @{@"webkit": loadedWebKit(), @"physical_cores": @(cores), @"remote_layer_tree": @(remote),
                                @"memory_mb": @([[NSProcessInfo processInfo] physicalMemory] >> 20)});
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [runner performSelector:@selector(go) withObject:nil afterDelay:0.1];
        [NSApp run];
    }
    return 1;
}
