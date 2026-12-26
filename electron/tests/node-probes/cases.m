// platform: macOS-only -- AppKit and Aqua WebKit on 10.9
// spec: verify.py "THE LOG FORMAT" -- what the app does for each probe, and the part of the report that only it knows.
//       run_node_probes.py starts it, adds the rest, and prints. In a case marked (windowless), --windowless runs Node and the
//       loops without the window server, for a test
#import "probe.h"
#include <fcntl.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <malloc/malloc.h>
#include <pthread.h>
#include <sys/resource.h>
#include "keychain.h"

static const double EDGE = 1000;    // how long lists go on before "from" and after "to"

static CFRunLoopTimerRef every(double period, CFStringRef mode, void (^work)(void)) {
    CFRunLoopTimerRef timer = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + period / 1000, period / 1000, 0, 0,
                                                              ^(CFRunLoopTimerRef t) { @autoreleasepool { work(); } });
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, mode);
    return timer;
}
static void stop(CFRunLoopTimerRef timer) { CFRunLoopTimerInvalidate(timer); CFRelease(timer); }

// The rows of LIST that begin between LOW and HIGH. A row is a time, or a list that begins with one.
static NSArray *between(NSArray *list, double low, double high) {
    NSMutableArray *kept = [NSMutableArray array];
    for (id row in list) {
        double at = [[row isKindOfClass:[NSArray class]] ? [row objectAtIndex:0] : row doubleValue];
        if (at >= low && at <= high) [kept addObject:row];
    }
    return kept;
}

static NSString *const PAGE = @"<!doctype html><title>page</title><body>a page beside Node<script>"
    "let all = []; for (let i = 0; i < 2000; i++) all.push({i, text: 'x'.repeat(100)});"
    "for (let i = 0; i < 200; i++) document.body.appendChild(document.createElement('p')).textContent = 'line ' + i;</script>";

#pragma mark - (windowless) hello, crash

static void hello(void) {
    note(@"webkit", [[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:mappedWebKit() options:0 error:NULL]
                                            encoding:NSUTF8StringEncoding] autorelease]);
    onDone = [^{ after(200, ^{ finish(@[@{@"snapshot_used": [given objectForKey:@"snapshot_used"] ?: @NO}]); }); } copy];
    tell(@"hello", nil);
}
static void crashSoon(void) {
    if (!windowless) { openWindow(); openView(NSMakeRect(0, 0, 300, 200), PAGE); }
    after(3000, ^{ note(@"requested", @"a crash in an addon"); tell(@"crash", nil); });
}

// node_host/exit_under_load.js and quit_with_live_worker.js, for the guest until they have passed there
static void exitUnderLoad(void) { tell(@"exitUnderLoad", nil); }
static void liveWorker(void) {
    onDone = [^{ finish(@[@{}]); } copy];       // Stop, then End
    tell(@"liveWorker", nil);
}

#pragma mark - N1 (windowless)

static NSMutableArray *marks, *defaults, *modes, *plainReads;
static BOOL plainReading, pretendSheet;
static pthread_t plainReader;

static NSUInteger currentMode(void) {
    CFStringRef mode = CFRunLoopCopyCurrentMode(CFRunLoopGetMain());
    NSString *name = mode ? [(NSString *)mode autorelease] : @"none";
    if (![modes containsObject:name]) [modes addObject:name];
    return [modes indexOfObject:name];
}

static void *readPlainly(void *unused) {    // the same file, every 50 ms, without Node
    static char bytes[1 << 20];
    double next = probe_now();
    while (plainReading) {
        @autoreleasepool {
            double began = probe_now();
            int file = open([option(@"file") fileSystemRepresentation], O_RDONLY | O_CLOEXEC);
            ssize_t got = 1;
            while (file >= 0 && got > 0) got = read(file, bytes, sizeof bytes);
            if (file >= 0) close(file);
            if (file >= 0 && got == 0)
                @synchronized (plainReads) { [plainReads addObject:@[ms(began), ms(probe_now())]]; }
        }
        next += 50;
        double rest = next - probe_now();
        if (rest > 0) usleep((useconds_t)(rest * 1000));
        else next = probe_now();
    }
    return NULL;
}

static CGPoint corner(void) {   // just inside the window's lower right, as the window server counts: from the top left
    NSRect frame = [window frame];
    return CGPointMake(NSMaxX(frame) - 2, NSMaxY([[[NSScreen screens] objectAtIndex:0] frame]) - NSMinY(frame) - 2);
}
static BOOL postInApp;          // the window server took no event of ours, so AppKit's own queue gets them
static void mouse(CGEventType type, CGPoint at) {
    if (postInApp) {
        NSPoint inWindow = [window convertRectFromScreen:NSMakeRect(at.x,
            NSMaxY([[[NSScreen screens] objectAtIndex:0] frame]) - at.y, 0, 0)].origin;
        [NSApp postEvent:[NSEvent mouseEventWithType:type == kCGEventLeftMouseDown ? NSLeftMouseDown
                : type == kCGEventLeftMouseUp ? NSLeftMouseUp : NSLeftMouseDragged
            location:inWindow modifierFlags:0 timestamp:[[NSProcessInfo processInfo] systemUptime]
            windowNumber:[window windowNumber] context:nil eventNumber:0 clickCount:1 pressure:1] atStart:NO];
        return;
    }
    CGEventRef event = CGEventCreateMouseEvent(NULL, type, at, kCGMouseButtonLeft);
    CGEventPost(kCGHIDEventTap, event);
    CFRelease(event);
}

static void wakeAppKit(void) {  // stopModal counts only once an event has been handled
    [NSApp postEvent:[NSEvent otherEventWithType:NSApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0
                                    windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:YES];
}

static NSPanel *smallPanel(NSUInteger style) {
    return [[NSPanel alloc] initWithContentRect:NSMakeRect(300, 300, 240, 100) styleMask:style
                                        backing:NSBackingStoreBuffered defer:NO];
}

static NSString *modeOf(NSString *kind) {
    return [kind isEqual:@"sheet"] ? nil : [kind isEqual:@"panel"] ? NSModalPanelRunLoopMode : NSEventTrackingRunLoopMode;
}

// Puts the app in the state for HOLD ms, then calls LEFT.
static void enter(NSString *kind, double hold, void (^left)(void)) {
    left = [[left copy] autorelease];
    if (windowless) {       // the same loops' modes, with nothing of AppKit's in them
        if (!modeOf(kind)) {
            pretendSheet = YES;
            after(hold, ^{ pretendSheet = NO; left(); });
            return;
        }
        CFRunLoopAddCommonMode(CFRunLoopGetMain(), (CFStringRef)modeOf(kind));
        CFRunLoopRunInMode((CFStringRef)modeOf(kind), hold / 1000, false);
        left();
    } else if ([kind isEqual:@"panel"]) {
        NSPanel *panel = smallPanel(NSTitledWindowMask);
        after(hold, ^{ [NSApp stopModal]; wakeAppKit(); });
        [NSApp runModalForWindow:panel];
        [panel orderOut:nil];
        left();
    } else if ([kind isEqual:@"sheet"]) {
        NSPanel *sheet = smallPanel(NSTitledWindowMask);
        [NSApp beginSheet:sheet modalForWindow:window modalDelegate:nil didEndSelector:NULL contextInfo:NULL];
        after(hold, ^{ [NSApp endSheet:sheet]; [sheet orderOut:nil]; left(); });
    } else if ([kind isEqual:@"menu"]) {
        NSMenu *menu = [[NSMenu alloc] initWithTitle:@"menu"];
        for (NSString *title in @[@"One", @"Two", @"Three"]) [menu addItemWithTitle:title action:NULL keyEquivalent:@""];
        after(hold, ^{ [menu cancelTracking]; });
        [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(100, 300) inView:[window contentView]];
        left();
    } else {                // a live resize: the corner is pressed, and dragged a little until the time is over
        __block double ends = probe_now() + hold;
        __block int moves = 0;
        __block BOOL seen = NO;
        CGPoint start = corner();
        mouse(kCGEventMouseMoved, start);
        mouse(kCGEventLeftMouseDown, start);
        __block CFRunLoopTimerRef drag = every(100, kCFRunLoopCommonModes, ^{
            seen = seen || [window inLiveResize];
            if (!seen && !postInApp && moves == 25) {
                mouse(kCGEventLeftMouseUp, start);
                postInApp = YES;
                mouse(kCGEventLeftMouseDown, start);
                ends = probe_now() + hold;
            }
            double by = ++moves % 2 ? 6 : 2;
            CGPoint at = CGPointMake(start.x + by, start.y + by);
            if (probe_now() < ends) { mouse(kCGEventLeftMouseDragged, at); return; }
            mouse(kCGEventLeftMouseUp, at);
            stop(drag);
            after(200, left);
        });
    }
}

static void n1(void) {
    NSString *kind = option(@"kind");
    marks = [NSMutableArray new]; defaults = [NSMutableArray new]; modes = [NSMutableArray new]; plainReads = [NSMutableArray new];
    if (!windowless) { openWindow(); openView(NSMakeRect(0, 0, 300, 200), PAGE); }
    after(windowless ? 1 : 2000, ^{
        every(50, kCFRunLoopCommonModes, ^{
            double now = probe_now();
            BOOL sheet = windowless ? pretendSheet : [window attachedSheet] != nil;
            [marks addObject:@[ms(now), @(currentMode()), @(sheet)]];
        });
        every(50, kCFRunLoopDefaultMode, ^{ [defaults addObject:ms(probe_now())]; });
        plainReading = YES;
        if (pthread_create(&plainReader, NULL, readPlainly, NULL) != 0) note(@"failed", @"no thread for the plain reads");
        tell(@"n1", nil);
    });
    after(windowless ? 1500 : 3500, ^{ enter(kind, 11300, ^{ after(1500, ^{
        plainReading = NO;
        pthread_join(plainReader, NULL);
        NSUInteger mode = modeOf(kind) ? [modes indexOfObject:modeOf(kind)] : NSNotFound;
        double from = -1, to = -1;
        for (NSArray *mark in marks)
            if (modeOf(kind) ? [[mark objectAtIndex:1] unsignedIntegerValue] == mode : [[mark objectAtIndex:2] boolValue]) {
                to = [[mark objectAtIndex:0] doubleValue];
                if (from < 0) from = to;
            }
        if (from < 0) from = to = [[[marks lastObject] objectAtIndex:0] doubleValue];   // never there: it lasted no time
        NSDictionary *mine = ask(@"collect", nil);
        double low = from - EDGE - 50, high = to + EDGE + 50;
        finish(@[@{@"pump": @(host->pump), @"uv_run_nested": @(host->counts(node).nested), @"from": @(from), @"to": @(to),
                   @"modes": modes, @"control": between(marks, low, high), @"default": between(defaults, low, high),
                   @"node": between([mine objectForKey:@"node"], low, high), @"reads": between([mine objectForKey:@"reads"], low, high),
                   @"control_reads": between(plainReads, low, high), @"input": postInApp ? @"the app's queue" : @"the window server"}]);
    }); }); });
}

static double cpu(void) {
    struct rusage used;
    getrusage(RUSAGE_SELF, &used);
    return (used.ru_utime.tv_sec + used.ru_stime.tv_sec) * 1e3 + (used.ru_utime.tv_usec + used.ru_stime.tv_usec) / 1e3;
}

static void idle(void) {
    if (!windowless) { openWindow(); openView(NSMakeRect(0, 0, 300, 200), PAGE); }
    after(windowless ? 500 : 8000, ^{
        double from = probe_now(), before = cpu();
        after(31000, ^{
            double to = probe_now(), used = cpu() - before;
            __block BOOL answered = NO;
            onDone = [^{ answered = YES; } copy];
            tell(@"answer", nil);
            after(2000, ^{
                double start = probe_now(), had = cpu();
                while (probe_now() - start < 1000) {}
                finish(@[@{@"from": ms(from), @"to": ms(to), @"cpu_ms": @(llround(used)), @"node_after": @(answered),
                           @"control_ms": @(llround(probe_now() - start)), @"control_cpu_ms": @(llround(cpu() - had))}]);
            });
        });
    });
}

#pragma mark - N1b (windowless)

enum { KEYS = 4096 };
static double posted[KEYS], handled[KEYS];
static volatile int lastKey;
static volatile BOOL posting;

static void *postKeys(void *unused) {
    double next = probe_now();
    while (posting && lastKey + 1 < KEYS) {
        @autoreleasepool {
            int key = lastKey + 1;
            posted[key] = probe_now();
            if (windowless) {
                CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{ handled[key] = probe_now(); });
                CFRunLoopWakeUp(CFRunLoopGetMain());
            } else for (int down = 1; down >= 0; down--) {
                if (postInApp) {
                    [NSApp postEvent:[NSEvent keyEventWithType:down ? NSKeyDown : NSKeyUp location:NSZeroPoint modifierFlags:0
                        timestamp:key windowNumber:[window windowNumber] context:nil characters:@"a"
                        charactersIgnoringModifiers:@"a" isARepeat:NO keyCode:0] atStart:NO];
                    continue;
                }
                CGEventRef event = CGEventCreateKeyboardEvent(NULL, 0, down);
                CGEventSetIntegerValueField(event, kCGEventSourceUserData, key);
                CGEventPost(kCGHIDEventTap, event);
                CFRelease(event);
            }
            lastKey = key;
        }
        next += 50;
        double rest = next - probe_now();
        if (rest > 0) usleep((useconds_t)(rest * 1000));
    }
    return NULL;
}

static NSArray *keysBetween(double from, double to) {
    NSMutableArray *rows = [NSMutableArray array];
    for (int key = 1; key <= lastKey; key++)
        if (posted[key] >= from && posted[key] <= to)
            [rows addObject:@[ms(posted[key]), handled[key] ? ms(handled[key]) : [NSNull null]]];
    return rows;
}

static void n1b(void) {
    static int next = 1;
    __block BOOL numbered = NO;     // whether an event brings the number that it was posted with
    if (!windowless) { openWindow(); openView(NSMakeRect(0, 0, 300, 200), PAGE); [window makeFirstResponder:[window contentView]]; }
    onKey = [^(NSEvent *event) {
        long long key = postInApp ? (long long)[event timestamp]
            : CGEventGetIntegerValueField([event CGEvent], kCGEventSourceUserData);
        if (key > 0) numbered = YES;
        if (!numbered) key = next++;    // keys come in the order they were posted, unless one is lost
        if (key > 0 && key < KEYS && !handled[key]) handled[key] = probe_now();
    } copy];
    posting = YES;
    void (^begin)(void) = ^{
        pthread_t thread;
        if (pthread_create(&thread, NULL, postKeys, NULL) != 0) note(@"failed", @"no thread to post from");
    };
    after(windowless ? 100 : 3000, begin);
    after(windowless ? 200 : 5000, ^{
        if (windowless || handled[lastKey > 5 ? lastKey - 5 : 1]) return;
        postInApp = YES;            // the keys did not arrive: from here on through the app's own queue
    });
    after(windowless ? 1500 : 7500, ^{
        double from = probe_now();
        NSDictionary *before = ask(@"counts", nil);
        after(31000, ^{
            double to = probe_now();
            NSDictionary *then = ask(@"counts", nil);
            after(EDGE + 100, ^{
                tell(@"storm", nil);
                after(EDGE + 100, ^{
                    double busyFrom = probe_now();
                    NSDictionary *busyBefore = ask(@"counts", nil);
                    after(31000, ^{
                        double busyTo = probe_now();
                        NSDictionary *busyThen = ask(@"counts", nil);
                        after(EDGE + 100, ^{
                            posting = NO;
                            tell(@"calm", nil);
                            after(2000, ^{
                                id (^part)(double, double, NSDictionary *, NSDictionary *) = ^id(double a, double b, NSDictionary *c, NSDictionary *d) {
                                    NSMutableDictionary *one = [NSMutableDictionary dictionaryWithDictionary:
                                        @{@"pid": @(getpid()), @"from": ms(a), @"to": ms(b), @"events": keysBetween(a - EDGE, b + EDGE),
                                          @"input": postInApp ? @"the app's queue" : @"the window server"}];
                                    for (NSString *name in @[@"immediates", @"reads"])
                                        [one setObject:@([[d objectForKey:name] longLongValue] - [[c objectForKey:name] longLongValue]) forKey:name];
                                    return one;
                                };
                                finish(@[part(from, to, before, then), part(busyFrom, busyTo, busyBefore, busyThen)]);
                            });
                        });
                    });
                });
            });
        });
    });
}

#pragma mark - N2, and the window that covers

static NSArray *numbers(CGRect r) { return @[@(r.origin.x), @(r.origin.y), @(r.size.width), @(r.size.height)]; }

// spec: run_node_probes.py seen_of -- what AppKit says of WHICH, and what the window server lists, from the front, down to it
static NSDictionary *look(NSWindow *which) {
    NSMutableArray *windows = [NSMutableArray array], *screens = [NSMutableArray array];
    NSArray *list = [(NSArray *)CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenAboveWindow | kCGWindowListOptionIncludingWindow,
                                                           (CGWindowID)[which windowNumber]) autorelease];
    for (NSDictionary *one in list) {
        CGRect bounds = CGRectZero;
        NSDictionary *where = [one objectForKey:(id)kCGWindowBounds];
        if (where) CGRectMakeWithDictionaryRepresentation((CFDictionaryRef)where, &bounds);
        [windows addObject:@{@"number": [one objectForKey:(id)kCGWindowNumber] ?: @0, @"pid": [one objectForKey:(id)kCGWindowOwnerPID] ?: @0,
                             @"owner": [one objectForKey:(id)kCGWindowOwnerName] ?: @"", @"layer": [one objectForKey:(id)kCGWindowLayer] ?: @0,
                             @"alpha": [one objectForKey:(id)kCGWindowAlpha] ?: @0, @"bounds": numbers(bounds)}];
    }
    for (NSScreen *screen in [NSScreen screens]) [screens addObject:numbers(NSRectToCGRect([screen frame]))];
    // the main display even if it is not among those online
    CGDirectDisplayID online[8], first = CGMainDisplayID();
    uint32_t count = 0;
    NSMutableArray *ids = [NSMutableArray arrayWithObject:@(first)], *displays = [NSMutableArray array];
    if (CGGetOnlineDisplayList(8, online, &count) != kCGErrorSuccess) count = 0;
    for (uint32_t n = 0; n < count; n++) if (online[n] != first) [ids addObject:@(online[n])];
    for (NSNumber *one in ids) {
        CGDirectDisplayID display = [one unsignedIntValue];
        [displays addObject:@{@"id": one, @"main": @(display == first), @"active": @(!!CGDisplayIsActive(display)),
                              @"online": @(!!CGDisplayIsOnline(display)), @"asleep": @(!!CGDisplayIsAsleep(display)),
                              @"bounds": numbers(CGDisplayBounds(display))}];
    }
    return @{@"ms": ms(probe_now()), @"occlusion": @([which occlusionState]), @"active": @([NSApp isActive]),
             @"number": @([which windowNumber]), @"screens": screens, @"displays": displays, @"windows": windows};
}

// another app's, above every normal window, until it is killed. With --beside, a small one that hides nothing of n2's, whose app
// takes n2's place in front
static void cover(void) {
    BOOL beside = option(@"beside") != nil;
    NSRect everywhere = NSZeroRect;
    for (NSScreen *screen in [NSScreen screens]) everywhere = NSUnionRect(everywhere, [screen frame]);
    if (beside) {               // the far corner from openWindow's
        NSRect screen = [[NSScreen mainScreen] visibleFrame];
        everywhere = NSMakeRect(NSMaxX(screen) - 220, NSMaxY(screen) - 120, 200, 100);
    }
    NSWindow *all = [[NSWindow alloc] initWithContentRect:everywhere styleMask:NSBorderlessWindowMask
                                                  backing:NSBackingStoreBuffered defer:NO];
    [all setLevel:beside ? NSNormalWindowLevel : NSFloatingWindowLevel];
    [all setAnimationBehavior:NSWindowAnimationBehaviorNone];   // 10.9's window server lets no window that is scaled or faded hide one
    [all setOpaque:YES];
    [all setBackgroundColor:[NSColor grayColor]];
    [all orderFrontRegardless];
    [NSApp activateIgnoringOtherApps:YES];
    // once more when it is drawn and the app is in front: the window server looks for hidden windows when the order changes
    after(500, ^{
        [all display];
        [all orderOut:nil];
        [all orderFrontRegardless];
        after(500, ^{
            NSData *said = [NSJSONSerialization dataWithJSONObject:look(all) options:0 error:NULL];
            note(@"covering", [[[NSString alloc] initWithData:said ?: [NSData data] encoding:NSUTF8StringEncoding] autorelease]);
        });
    });
}

static void n2(void) {
    NSMutableArray *state = [NSMutableArray new], *looks = [NSMutableArray new];
    BOOL hiding = [option(@"state") isEqual:@"hidden"], background = [option(@"state") isEqual:@"background"];
    openWindow();
    openView(NSMakeRect(0, 0, 300, 200), PAGE);
    BOOL (^now)(void) = [^BOOL {
        BOOL visible = ([window occlusionState] & NSWindowOcclusionStateVisible) != 0;
        return hiding ? [NSApp isHidden] : background ? visible && ![NSApp isActive] : !visible;
    } copy];
    void (^mark)(NSNotification *) = ^(NSNotification *n) { [state addObject:@[ms(probe_now()), @(now())]]; };
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    if (hiding)
        for (NSString *name in @[NSApplicationDidHideNotification, NSApplicationDidUnhideNotification])
            [center addObserverForName:name object:nil queue:nil usingBlock:mark];
    else [center addObserverForName:NSWindowDidChangeOcclusionStateNotification object:window queue:nil usingBlock:mark];
    if (background)
        for (NSString *name in @[NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification])
            [center addObserverForName:name object:nil queue:nil usingBlock:mark];
    if (option(@"held"))
        [[[NSProcessInfo processInfo] beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
                                                        reason:@"Node's timers"] retain];
    tell(@"n2", nil);
    after(1000, ^{              // when the window server has the window in its list
        [looks addObject:look(window)];
        note(@"ready", @"");    // run_node_probes.py starts the window that covers this one
    });
    after(3000, ^{
        if (hiding) [NSApp hide:nil];
        __block int tries = 0;
        __block CFRunLoopTimerRef poll = every(500, kCFRunLoopCommonModes, ^{
            if (!now() && ++tries < 40) return;     // after 20 s the case goes on, and its report says how the window was
            stop(poll);
            after(2000, ^{
                mark(nil);
                [looks addObject:look(window)];
                double from = probe_now() + 1;
                after(121500, ^{
                    double to = probe_now();
                    [looks addObject:look(window)];
                    after(1500, ^{
                        finish(@[@{@"from": ms(from), @"to": ms(to), @"state": state, @"looks": looks, @"node": [ask(@"collect", nil) objectForKey:@"node"] ?: @[]}]);
                    });
                });
            });
        });
    });
}

#pragma mark - N3 (windowless, but for the endings that AppKit or WebKit starts)

@interface ProbeEnder : NSObject
@end
@implementation ProbeEnder
- (void)endFromMenu:(id)sender {
    note(@"requested", @"in a menu item's action");
    tell(@"exit", nil);
    note(@"failed", @"process.exit came back");
}
@end

static void key(CGKeyCode code) {
    for (int down = 1; down >= 0; down--) {
        CGEventRef event = CGEventCreateKeyboardEvent(NULL, code, down);
        CGEventPost(kCGHIDEventTap, event);
        CFRelease(event);
    }
}

static void end(NSString *how) {
    if ([how isEqual:@"quit"] || [how isEqual:@"exit_will_quit"]) {
        note(@"requested", @"");
        if (windowless) quit();
        else [NSApp terminate:nil];
    } else if ([how isEqual:@"exit_menu"]) {
        NSMenu *menu = [[NSMenu alloc] initWithTitle:@"menu"];
        ProbeEnder *ender = [ProbeEnder new];
        [[menu addItemWithTitle:@"End" action:@selector(endFromMenu:) keyEquivalent:@""] setTarget:ender];
        after(800, ^{ key(125); });         // down, then return: as a person would
        after(1200, ^{ key(36); });
        after(5000, ^{ [menu cancelTracking]; });
        [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(100, 300) inView:[window contentView]];
        note(@"menu", @"the keys chose nothing, so the action is sent by performActionForItemAtIndex:");
        [menu performActionForItemAtIndex:0];
    } else if ([how isEqual:@"exit_modal"]) {
        after(500, ^{ note(@"requested", (NSString *)[NSApp modalWindow] ? @"in a modal session" : @"with no modal window"); tell(@"exit", nil); });
        if (windowless) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 30, false);
        else [NSApp runModalForWindow:smallPanel(NSTitledWindowMask)];
    } else if ([how isEqual:@"exit_webkit_delegate"]) {
        exitInDelegate = YES;
        openView(NSMakeRect(300, 200, 100, 100), PAGE);
    } else if ([how isEqual:@"fatal"]) {
        note(@"requested", @"");
        tell(@"fatal", nil);
    } else note(@"ready", @"");             // logout and the signals: run_node_probes.py asks
}

static void n3(void) {
    NSString *how = option(@"ending");
    if (!windowless) {
        openWindow();
        openView(NSMakeRect(0, 0, 200, 150), PAGE);
        openView(NSMakeRect(200, 0, 200, 150), [PAGE stringByAppendingString:@"<script>setTimeout(() => prompt('waiting'), 200)</script>"]);
    }
    tell(@"load", how);
    __block int tries = 0;
    __block CFRunLoopTimerRef poll = every(250, kCFRunLoopCommonModes, ^{
        NSMutableDictionary *load = [[ask(@"load", nil) mutableCopy] autorelease];
        BOOL ready = [[load objectForKey:@"file"] intValue] >= 150 && [[load objectForKey:@"crypto"] intValue] >= 30
            && [[load objectForKey:@"gc"] intValue] >= 4 && [[load objectForKey:@"worker_busy"] boolValue]
            && (windowless || (pagesLoaded >= 1 && promptWaiting));
        if (++tries < 80 && (!ready || tries < 10)) return;     // at least 2.5 s of it, and after 20 s as it is
        stop(poll);
        [load setObject:@([views count]) forKey:@"views"];
        [load setObject:@(promptWaiting) forKey:@"prompt_waiting"];
        note(@"load", [[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:load options:0 error:NULL]
                                              encoding:NSUTF8StringEncoding] autorelease]);
        after(1, ^{ end(how); });
    });
}

#pragma mark - N4 (windowless)

static NSString *json(id value) {
    NSData *said = [NSJSONSerialization dataWithJSONObject:value options:0 error:NULL];
    return [[[NSString alloc] initWithData:said ?: [NSData data] encoding:NSUTF8StringEncoding] autorelease];
}

long long mallocKB(void) {
    malloc_statistics_t all;
    malloc_zone_statistics(NULL, &all);
    return (long long)(all.size_in_use / 1024);
}

static long long residentKB(void) {
    struct mach_task_basic_info info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return -1;
    return (long long)(info.resident_size / 1024);
}

// Resident KB by who mapped it, mach/vm_statistics.h's tags: 1 to 11 are malloc's, 30 stacks, 255 V8's, 0 nobody's. Without the
// region that all processes share, which is no part of the resident size either
static NSDictionary *regions(void) {
    uint64_t kb[256] = {0};
    mach_vm_address_t at = 0;
    mach_vm_size_t size = 0;
    natural_t depth = 0;
    for (;; at += size) {
        struct vm_region_submap_info_64 info;
        mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
        depth = 0;                      // a submap is one step, whatever is in it
        if (mach_vm_region_recurse(mach_task_self(), &at, &size, &depth, (vm_region_recurse_info_t)&info, &count) != KERN_SUCCESS) break;
        if (!info.is_submap) kb[info.user_tag & 255] += (uint64_t)info.pages_resident * 4;
    }
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (int tag = 0; tag < 256; tag++) if (kb[tag]) [all setObject:@(kb[tag]) forKey:[@(tag) stringValue]];
    return all;
}

int pagesOpen;

// THEN once no page is open, or after 5 s, with whether that is so
static void whenNoPageIsOpen(double until, void (^then)(BOOL)) {
    if (!pagesOpen || probe_now() > until) then(!pagesOpen);
    else after(20, ^{ whenNoPageIsOpen(until, then); });
}

// --without-node: only the pages. --work-only: only Node's work, without a window, as it runs beside the other
static void n4(void) {
    NSMutableArray *rss = [NSMutableArray new];
    double half = option(@"minutes") ? [option(@"minutes") doubleValue] : 30, length = half * 60000 + 5000;     // shorter for a test only
    BOOL paging = !option(@"work-only"), showing = paging && !windowless;
    __block int opened = 0, closed = 0, seconds = 0;
    __block long long last = 0;
    __block NSMutableArray *minutes = [NSMutableArray new];
    // two of these run at once, and only one is in front
    [[[NSProcessInfo processInfo] beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep reason:@"N4"] retain];
    if (showing) { openWindow(); openView(NSMakeRect(0, 0, 200, 150), PAGE); openView(NSMakeRect(200, 0, 200, 150), PAGE); }
    after(windowless ? 300 : 5000, ^{
        double from = probe_now();
        __block BOOL closing = NO;
        CFRunLoopTimerRef sampler = every(1000, kCFRunLoopCommonModes, ^{
            long long kb = residentKB();
            if (kb < 0) return;
            [rss addObject:@[ms(probe_now()), @(kb)]];
            BOOL jumped = last && llabs(kb - last) > 5 * 1024;
            if (jumped) note(@"jump", [NSString stringWithFormat:@"%+lld KB in a second, to %lld", kb - last, kb]);
            if (jumped || seconds % 60 == 0) note(@"regions", json(regions()));
            if (jumped || seconds % 10 == 0) {
                malloc_statistics_t all;
                malloc_zone_statistics(NULL, &all);
                note(@"malloc", json(@{@"in_use": @(all.size_in_use / 1024), @"allocated": @(all.size_allocated / 1024),
                                       @"blocks": @(all.blocks_in_use)}));
            }
            last = kb;
            seconds++;
        });
        // A page every 5 s, open for 4: the same cycle with Node and without it, however fast either is
        void (^page)(void) = [^{
            if (closing) return;
            id view = showing ? openView(NSMakeRect(0, 200, 400, 200), PAGE) : [NSNull null];
            opened++;
            pagesOpen++;
            after(4000, ^{
                NSUInteger minute = (NSUInteger)((probe_now() - from) / 60000);
                if (showing) closeView(view);
                closed++;
                pagesOpen--;
                while ([minutes count] <= minute) [minutes addObject:@0];
                [minutes replaceObjectAtIndex:minute withObject:@([[minutes objectAtIndex:minute] intValue] + 1)];
            });
        } copy];
        CFRunLoopTimerRef cycle = NULL;
        if (paging) { page(); cycle = every(5000, kCFRunLoopCommonModes, page); }
        tell(@"work", @(from));
        // spec: probe.js mark -- where there is no Node, malloc's use at the same moments: what the pages alone add to it
        NSMutableArray *marks = [NSMutableArray new];
        void (^mark)(double, BOOL) = [^(double minute, BOOL none) {
            NSDictionary *one = @{@"minute": @(llround(minute)), @"malloc": @(mallocKB()), @"closed": @(none)};
            [marks addObject:one];
            note(@"mark", json(one));
        } copy];
        if (!node)
            for (int third = 1; third < 3; third++)
                after(half * third * 20000 + 4500, ^{
                    whenNoPageIsOpen(probe_now() + 5000, ^(BOOL none) { mark(half * third / 3, none); });
                });
        void (^report)(void) = [^{
            double to = probe_now();
            stop(sampler);
            note(@"regions", json(regions()));
            NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:@{@"from": ms(from), @"to": ms(to), @"rss": rss}];
            if (!node) [all setObject:marks forKey:@"marks"];
            if (paging) [all addEntriesFromDictionary:@{@"pages_opened": @(opened), @"pages_closed": @(closed),
                                                        @"pages_per_minute": minutes, @"pages_loaded": @(pagesLoaded)}];
            for (NSString *name in @[@"work", @"live"])
                if ([given objectForKey:name]) [all setObject:[given objectForKey:name] forKey:name];
            finish(@[all]);
        } copy];
        after(length, ^{
            closing = YES;
            if (cycle) stop(cycle);
            after(4500, ^{      // the last page has closed. With Node, once its last operation is over and it has rested for a minute
                if (!node) { whenNoPageIsOpen(probe_now() + 5000, ^(BOOL none) { mark(half, none); report(); }); return; }
                onDone = [report copy];
                tell(@"rest", nil);
            });
        });
    });
}

#pragma mark - N6 (windowless)

static void closeInTheChild(void) {     // plan § 2, `uv_spawn`: after the fork, in a process with one thread
    int most = getdtablesize();
    for (int fd = 3; fd < most; fd++) {
        int flags = fcntl(fd, F_GETFD);
        if (flags != -1) fcntl(fd, F_SETFD, flags | FD_CLOEXEC);
    }
}

static void n6(void) {
    if (!windowless) { openWindow(); openView(NSMakeRect(0, 0, 200, 150), PAGE); openView(NSMakeRect(200, 0, 200, 150), PAGE); }
    if (option(@"atfork") && pthread_atfork(NULL, NULL, closeInTheChild) != 0) note(@"failed", @"pthread_atfork");
    int planted = open("/dev/null", O_RDONLY);  // as a library that knows nothing of close-on-exec leaves one
    note(@"planted", [@(planted) stringValue]);
    onDone = [^{ finish(@[@{@"views": @([views count]), @"children": [given objectForKey:@"children"] ?: @{}}]); } copy];
    after(windowless ? 1 : 4000, ^{ tell(@"children", option(@"who")); });
}

#pragma mark - N8 (windowless; it touches the Keychain, so in the guest only)

static void keys(void) {
    if ([option(@"by") isEqual:@"addon"]) {
        onDone = [^{ finish(@[@{@"quiet": [given objectForKey:@"quiet"] ?: @NO, @"answer": [given objectForKey:@"answer"] ?: @"no answer"}]); } copy];
        tell(@"keychain", @{@"act": option(@"act"), @"service": option(@"service")});
        return;
    }
    char answer[32] = "interaction is on";
    BOOL quiet = keychain_quiet();
    if (quiet) ([option(@"act") isEqual:@"make"] ? keychain_make : keychain_read)([option(@"service") UTF8String], answer);
    finish(@[@{@"quiet": @(quiet), @"answer": @(answer)}]);
}

void (^caseNamed(NSString *name))(void) {
    static const struct { const char *name; void (*run)(void); } all[] = {
        // cases begin
        {"hello", hello},
        {"crash", crashSoon},
        {"exit_under_load", exitUnderLoad},
        {"live_worker", liveWorker},
        {"n1", n1},
        {"idle", idle},
        {"n1b", n1b},
        {"cover", cover},
        {"n2", n2},
        {"n3", n3},
        {"n4", n4},
        {"n6", n6},
        {"keys", keys},
        // cases end
    };
    for (size_t i = 0; i < sizeof all / sizeof *all; i++)
        if (name && strcmp([name UTF8String], all[i].name) == 0) {
            void (*run)(void) = all[i].run;
            return [[^{ run(); } copy] autorelease];
        }
    return nil;
}
