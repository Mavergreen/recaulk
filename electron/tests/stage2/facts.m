// spec: rows.py -- rows F1 to F16 and the leak: what each measures and must show. Each run's comment names its positive control, the
//       part that must see what the run looks for, or its row cannot pass.
#import "facts.h"
#import <mach/mach.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <sys/stat.h>
#import <sys/time.h>

static NSString *const PLAIN = @"/plain.html";
static id preloadWorld(void) { return factsWorld(@"recaulk-preload"); }
static id said(id value) { return value ? value : @""; }
static BOOL yes(id value) { return [value isKindOfClass:[NSNumber class]] && [value boolValue]; }
static double count(id value) { return [value isKindOfClass:[NSNumber class]] ? [value doubleValue] : 0; }
static void add(NSMutableDictionary *counts, NSString *name) { [counts setObject:@([[counts objectForKey:name] intValue] + 1) forKey:name]; }
static FactsHost *plainHost(NSString *path) {
    FactsHost *host = [[FactsHost alloc] initWithStore:nil];
    if (![host load:factsURL(factsA, path)]) factsFinish(@"incomplete", [path stringByAppendingString:@" did not load"]);
    return host;
}

// ---- F1: does a commit reach the host before any claim, and each claim before the page's own first script? Half of the loads inject
// the preload's world first and half the private one. Some go to the other site, for which WebKit has another web process. Then pages
// restored from the cache: 12 returns from the same site, which are enough by themselves, and 4 from the other, which WebKit may not keep.
// Controls: that a load did change the process, and a claim by the page itself, which must be refused.

static void f1(void) {
    NSMutableDictionary *loads = [NSMutableDictionary dictionary], *restored = [NSMutableDictionary dictionary];
    // of each world: whether its script started in the first page of both orders
    NSMutableDictionary *started = [NSMutableDictionary dictionaryWithObjects:@[@YES, @YES, @YES] forKeys:@[@"page", @"preload", @"private"]];
    int loadsCrossed = 0, restoredCrossed = 0;
    for (int first = 0; first < 2; first++) {
        FactsHost *host = [[FactsHost alloc] initWithStore:nil];
        FactsBridge *bridge = [[FactsBridge alloc] initWithHost:host preload:@"" privateFirst:first];
        bridge->asked = [^NSString *(NSString *text) {
            if ([text isEqual:@"stage2:first"]) [host->order appendString:@"g"];
            return nil;
        } copy];
        NSDictionary *marks = nil;
        for (int n = 0; n < 50; n++) {
            [host->order setString:@""];
            pid_t before = [host process];
            if (![host load:factsURL(n >= 40 && n % 2 == 0 ? factsB : factsA, [NSString stringWithFormat:@"/first.html?%d", n])]) continue;
            add(loads, [[host->order copy] autorelease]);
            if (n && before && [host process] != before) loadsCrossed++;
            if (!marks) marks = [bridge explain];
        }
        for (NSString *world in [started allKeys])
            if (![[marks objectForKey:world] isEqual:@YES]) [started setObject:marks ? [marks objectForKey:world] : @"no answer" forKey:world];
        if (!first) continue;
        factsCheck(@"started", started);
        factsCheck(@"loads", loads);

        int refused = bridge->refused;
        NSArray *answer = factsParsed([host in:factsWorld(nil) run:@"JSON.stringify([prompt('recaulk:' + encodeURIComponent('{\"k\":\"claim\",\"s\":\"a guess\"}'))])"]);
        factsCheck(@"page_refused", @{@"reached": factsBool(bridge->refused == refused + 1), @"answer": [answer count] ? [answer objectAtIndex:0] : @"no answer",
                                      @"preload_same_document": @([bridge->claimed containsObject:@"preload"])});

        int persisted[2] = {0, 0};
        for (int n = 0; n < 16; n++) {
            BOOL cross = n >= 12;
            if (![host load:factsURL(factsA, @"/kept.html")] || ![host load:factsURL(cross ? factsB : factsA, PLAIN)]) continue;
            [host->order setString:@""];
            pid_t before = [host process];
            int finishes = host->finishes;
            [host->view goBack];
            [host settled:finishes + 1];
            factsUntil(2, ^BOOL { return [bridge->claimed count] == 2; });
            if (!yes([host in:factsWorld(nil) run:@"window.kept"])) continue;
            persisted[cross]++;
            if (cross && before && [host process] != before) restoredCrossed++;
            add(restored, [[host->order copy] autorelease]);
        }
        factsCheck(@"restored", @{@"orders": restored, @"same_site": @(persisted[0]), @"cross_site": @(persisted[1])});
        factsCheck(@"crossed", @{@"loads": @(loadsCrossed), @"restored": @(restoredCrossed)});
    }
}

// ---- F2: while a page closes, is each event sent, what does sendSync's prompt() give, and does a send arrive, before or after the next
// commit? What the preload saw is kept in localStorage, which another view of the store reads afterwards; so an event with
// no sign of it was not sent, or its record was lost. Controls: the same calls from a loaded page; and that the other site's page had
// another web process, which is what lets a message come late.

static NSString *const CLOSING =
    @"const leg = new URLSearchParams(location.search).get('leg');\n"
    @"const tell = (name) => {\n"
    @"  localStorage.setItem(name, 'threw');\n"
    @"  let got = 'answered';\n"
    @"  try { ipcRenderer.sendSync('sync:' + name); } catch (e) { got = /no answer from the app/.test(e.message) ? 'null' : 'threw'; }\n"
    @"  localStorage.setItem(name, got);\n"
    @"  ipcRenderer.send('post:' + name);\n"
    @"};\n"
    @"const { ipcRenderer } = require('electron');\n"
    @"global.tell = tell;\n"
    // a reloaded page must not write over what the one before it kept
    @"if (leg && !localStorage.getItem('armed')) {\n"
    @"  localStorage.setItem('armed', 'yes');\n"
    @"  for (const name of ['beforeunload', 'pagehide', 'unload']) window.addEventListener(name, () => tell(name));\n"
    @"  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'hidden') tell('visibilitychange'); });\n"
    @"}\n";

static NSDictionary *cellOf(NSString *name, NSDictionary *kept, NSDictionary *answered, NSDictionary *posts) {
    NSString *how = [answered objectForKey:name] ? @"answered" : [kept objectForKey:name], *post = [posts objectForKey:name];
    if (!how && post) how = @"threw";
    return @{@"sent": factsBool(how != nil), @"prompt": how ? how : @"not called", @"post": post ? post : @"never"};
}
static void f2(void) {
    NSArray *events = @[@"beforeunload", @"visibilitychange", @"pagehide", @"unload"];
    NSMutableDictionary *closing = [NSMutableDictionary dictionary];
    for (NSString *leg in @[@"loaded", @"navigate-same", @"navigate-other", @"reload", @"close"]) {
        id store = [NSClassFromString(@"WKWebsiteDataStore") nonPersistentDataStore];
        FactsHost *host = [[FactsHost alloc] initWithStore:store];
        FactsBridge *bridge = [[FactsBridge alloc] initWithHost:host preload:CLOSING privateFirst:NO];
        NSMutableDictionary *answered = [NSMutableDictionary dictionary], *posts = [NSMutableDictionary dictionary];
        bridge->heard = [^(NSString *kind, NSString *channel, NSString *arguments, BOOL late) {
            if ([channel hasPrefix:@"sync:"] && [kind isEqual:@"sync"]) [answered setObject:@YES forKey:[channel substringFromIndex:5]];
            if ([channel hasPrefix:@"post:"]) [posts setObject:late ? @"after" : @"before" forKey:[channel substringFromIndex:5]];
        } copy];
        [host show];
        BOOL loaded = [leg isEqual:@"loaded"];
        if (![host load:factsURL(factsA, loaded ? PLAIN : [NSString stringWithFormat:@"%@?leg=%@", PLAIN, leg])])
            factsFinish(@"incomplete", [leg stringByAppendingString:@": its page did not load"]);
        factsSpin(0.5);
        if (loaded) [bridge explain];
        if (loaded) [host in:preloadWorld() run:@"tell('loaded')"];
        else if ([leg isEqual:@"navigate-same"]) [host load:factsURL(factsA, @"/plain.html?next")];
        else if ([leg isEqual:@"navigate-other"]) {
            pid_t before = [host process];
            [host load:factsURL(factsB, PLAIN)];
            factsCheck(@"crossed", factsBool(before && [host process] != before));
        }
        else if ([leg isEqual:@"reload"]) {
            int finishes = host->finishes;
            [host->view reload];
            [host settled:finishes + 1];
        } else [host close];
        factsSpin(1.5);
        FactsHost *reader = [[FactsHost alloc] initWithStore:store];
        if (![reader load:factsURL(factsA, PLAIN)]) factsFinish(@"incomplete", [leg stringByAppendingString:@": its records could not be read"]);
        NSDictionary *kept = factsParsed([reader in:factsWorld(nil) run:@"JSON.stringify(Object.assign({}, localStorage))"]);
        if (!loaded && ![kept objectForKey:@"armed"]) factsFinish(@"incomplete", [leg stringByAppendingString:@": the preload did not listen"]);
        if (loaded) {
            factsCheck(@"loaded", cellOf(@"loaded", kept, answered, posts));
        } else {
            NSMutableDictionary *cells = [NSMutableDictionary dictionary];
            for (NSString *event in events) [cells setObject:cellOf(event, kept, answered, posts) forKey:event];
            [closing setObject:cells forKey:leg];
        }
        [reader close];
        if (host->view) [host close];
    }
    factsCheck(@"closing", closing);
}

// ---- F3: do a send and the sendSync after it arrive in that order, though one is a message and the other a prompt? Control: a pair the
// page makes in the other order, which must be seen so.

static NSString *const PAIRS =
    @"const { ipcRenderer } = require('electron');\n"
    @"global.pairs = (from, to) => { for (let n = from; n < to; n++) { ipcRenderer.send('' + 2 * n); ipcRenderer.sendSync('' + (2 * n + 1)); } };\n"
    @"global.reversed = () => { ipcRenderer.sendSync('1'); ipcRenderer.send('0'); };\n";

static id firstWrong(NSArray *seen) {
    for (NSUInteger n = 0; n < [seen count]; n++)
        if ([[seen objectAtIndex:n] intValue] != (int)n) return @(n);
    return nil;
}
static void f3(void) {
    FactsHost *host = [[FactsHost alloc] initWithStore:nil];
    FactsBridge *bridge = [[FactsBridge alloc] initWithHost:host preload:PAIRS privateFirst:NO];
    NSMutableArray *seen = [NSMutableArray array];
    bridge->heard = [^(NSString *kind, NSString *channel, NSString *arguments, BOOL late) { if (channel) [seen addObject:channel]; } copy];
    if (![host load:factsURL(factsA, PLAIN)]) factsFinish(@"incomplete", @"the page did not load");
    [bridge explain];
    int pairs = 0;
    while (pairs < 1000) {
        if (![host in:preloadWorld() run:[NSString stringWithFormat:@"pairs(%d, %d), 1", pairs, pairs + 50]]) break;
        pairs += 50;
    }
    factsUntil(2, ^BOOL { return (int)[seen count] >= 2 * pairs; });
    factsCheck(@"pairs", @{@"pairs": @(pairs), @"seen": @([seen count]), @"first_wrong": factsOrNull(firstWrong(seen))});
    [seen removeAllObjects];
    [host in:preloadWorld() run:@"reversed(), 1"];
    factsUntil(2, ^BOOL { return [seen count] >= 2; });
    factsCheck(@"reversed", @{@"first_wrong": [seen count] == 2 ? factsOrNull(firstWrong(seen)) : (id)[NSNull null]});
}

// ---- F4: does a view in no window load, keep time and draw? Control: the same in a window.

static double greenShare(NSBitmapImageRep *picture) {
    int green = 0, all = 0;
    for (NSInteger x = 5; x < [picture pixelsWide]; x += 10)
        for (NSInteger y = 5; y < [picture pixelsHigh]; y += 10, all++) {
            NSColor *color = [[picture colorAtX:x y:y] colorUsingColorSpaceName:NSDeviceRGBColorSpace];
            if ([color greenComponent] > 0.35 && [color redComponent] < 0.3 && [color blueComponent] < 0.3) green++;
        }
    return all ? (double)green / all : 0;
}
static void f4(void) {
    for (NSString *how in @[@"windowless", @"windowed"]) {
        FactsHost *host = [[FactsHost alloc] initWithStore:nil];
        if ([how isEqual:@"windowed"]) [host show];
        BOOL loaded = [host load:factsURL(factsA, @"/drawn.html")];
        __block double ticks = 0;
        // a timer that WebKit slows for a hidden page fires each second
        factsUntil(7, ^BOOL { return (ticks = count([host in:factsWorld(nil) run:@"window.ticks"])) >= 5; });
        __block id snapshot = nil, pdf = nil;
        [host->view takeSnapshotWithConfiguration:nil completionHandler:^(NSImage *image, NSError *error) {
            NSBitmapImageRep *picture = image ? [NSBitmapImageRep imageRepWithData:[image TIFFRepresentation]] : nil;
            snapshot = picture ? [@{@"width": @([picture pixelsWide]), @"height": @([picture pixelsHigh]), @"share": @(greenShare(picture))} retain]
                               : [@NO retain];
        }];
        [host->view createPDFWithConfiguration:nil completionHandler:^(NSData *data, NSError *error) {
            NSString *header = [data length] < 8 ? @"" : [[[NSString alloc] initWithBytes:[data bytes] length:8 encoding:NSISOLatin1StringEncoding] autorelease];
            pdf = data ? [@{@"header": header, @"bytes": @([data length])} retain] : [@NO retain];
        }];
        factsUntil(6, ^BOOL { return snapshot && pdf; });
        factsCheck(how, @{@"loaded": @(loaded), @"ticks": @(ticks), @"snapshot": snapshot ? snapshot : @NO, @"pdf": pdf ? pdf : @NO});
        [host close];
    }
}

// ---- F5: does a child whose configuration gets scripts of its own have its own bridge, secret and opener? Does one with no address run
// any script? Controls: the opener's own bridge, and a child the host denies.

static NSString *whoIs(NSString *name) {
    return [NSString stringWithFormat:@"require('electron').contextBridge.exposeInMainWorld('who', '%@')", name];
}
// spec: electron/runtime/js/world-preload.js insertCSS, zoom -- what a preload may call before the page has begun. Only told
static NSString *const EARLY =
    @";\nconst { webFrame } = require('electron');\n"
    @"const early = global.early = { root: document.documentElement !== null };\n"
    @"try { const first = webFrame.getZoomFactor(); webFrame.setZoomFactor(1.5); early.zoom = [first, webFrame.getZoomFactor()]; } catch (e) { early.zoom = '' + e.message; }\n"
    @"try { webFrame.insertCSS('p { color: rgb(1, 2, 3); text-indent: 7px }'); early.css = 'ok'; } catch (e) { early.css = '' + e.message; }\n";
// the page's own rule comes after insertCSS's, and is equal to it but for the colour
static NSString *const STYLED =
    @"(() => { const style = document.createElement('style'); style.textContent = 'p { color: rgb(4, 5, 6) }'; document.head.append(style);\n"
    @"const seen = getComputedStyle(document.querySelector('p')); return JSON.stringify([seen.color, seen.textIndent]); })()";

static void f5(void) {
    FactsHost *host = [[FactsHost alloc] initWithStore:nil];
    FactsBridge *bridge = [[FactsBridge alloc] initWithHost:host preload:whoIs(@"parent") privateFirst:NO];
    if (![host load:factsURL(factsA, PLAIN)]) factsFinish(@"incomplete", @"the page did not load");
    BOOL bridged = [[host in:factsWorld(nil) run:@"window.who"] isEqual:@"parent"];
    factsCheck(@"started", [bridge explain]);
    __block FactsHost *child = nil;
    __block FactsBridge *childs = nil;
    __block BOOL allowed = YES, asked = NO;
    host->opened = [^id(id configuration) {
        asked = YES;
        if (!allowed) return nil;
        child = [[FactsHost alloc] initAsChild:configuration];
        childs = [[FactsBridge alloc] initWithHost:child preload:whoIs(@"child") privateFirst:NO];
        return [child make];
    } copy];
    NSUInteger claims = [bridge->tokens count];
    [host in:factsWorld(nil) run:@"window.marker = 'opener'; window.child = window.open('/plain.html?child'); 1"];
    if (!child) factsFinish(@"incomplete", @"window.open did not reach the host");
    [child settled:1];
    factsUntil(2, ^BOOL { return [childs->claimed count] == 2; });
    factsCheck(@"child", @{@"opener_bridge": @(bridged),
                           @"own_bridge": @([[child in:factsWorld(nil) run:@"window.who"] isEqual:@"child"]),
                           @"own_secret": factsBool([childs->claimed count] == 2 && !childs->refused && [bridge->tokens count] == claims),
                           @"opener": @([[child in:factsWorld(nil) run:@"window.opener && window.opener.marker"] isEqual:@"opener"])});
    [childs explain];

    child = nil;
    [host in:factsWorld(nil) run:@"window.blank = window.open(''); 1"];
    if (!child) factsFinish(@"incomplete", @"window.open('') did not reach the host");
    factsSpin(1);
    factsCheck(@"blank", @{@"scripts_ran": factsBool([childs->tokens count] > 0 || yes([child in:preloadWorld() run:@"'__recaulk' in window"]))});

    allowed = asked = NO;
    id isNull = [host in:factsWorld(nil) run:@"window.open('/plain.html?denied') === null"];
    factsCheck(@"denied", @{@"asked": @(asked), @"null": @(yes(isNull))});

    // in a view of its own, and last, since a call that breaks its page must not take the rest along
    FactsHost *asker = [[FactsHost alloc] initWithStore:nil];
    [[FactsBridge alloc] initWithHost:asker preload:[whoIs(@"asker") stringByAppendingString:EARLY] privateFirst:NO];
    BOOL there = [asker load:factsURL(factsA, PLAIN)];
    NSDictionary *early = !there ? nil : factsParsed([asker in:preloadWorld() run:@"JSON.stringify(window.early)"]);
    factsCheck(@"early", @{@"root": factsOrNull([early objectForKey:@"root"]), @"zoom": factsOrNull([early objectForKey:@"zoom"]),
                           @"css": factsOrNull([early objectForKey:@"css"]), @"style": factsOrNull(!early ? nil : factsParsed([asker in:factsWorld(nil) run:STYLED]))});
}

// ---- F6: does a path pushed in -performDragOperation:, before WebKit has the drop, reach the page before its drop event? A second
// program (poster.m) makes each drag, and lets go in the turn it enters; then drags are handed to the view, in case none of those arrives.
// Control of each: a path pushed 0.7 s late, which must be missed.

static NSMutableArray *enteredToDrop;
static double enteredAt;
static int entered;  // drags that came over the view: one let go too soon may be refused, and then it is not dropped
static BOOL late;
static FactsHost *dropHost;

static void pushPath(NSString *path) {
    [dropHost->view evaluateJavaScript:[NSString stringWithFormat:@"paths.add('%@'), 1", [path lastPathComponent]] inFrame:nil inContentWorld:preloadWorld()
                     completionHandler:^(id result, NSError *error) {}];
}
typedef NSDragOperation (*entered_call)(struct objc_super *, SEL, id);
typedef BOOL (*perform_call)(struct objc_super *, SEL, id);
static NSDragOperation dragEntered(id self, SEL _cmd, id<NSDraggingInfo> info) {
    enteredAt = factsNow();
    entered++;
    struct objc_super super = {self, class_getSuperclass(object_getClass(self))};
    return ((entered_call)(void (*)(void))objc_msgSendSuper)(&super, _cmd, info);
}
static BOOL performDrag(id self, SEL _cmd, id<NSDraggingInfo> info) {
    [enteredToDrop addObject:@(round(factsNow() - enteredAt))];
    NSString *path = [[NSURL URLFromPasteboard:[info draggingPasteboard]] path];
    if (!late) pushPath(path);
    else dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ pushPath(path); });
    struct objc_super super = {self, class_getSuperclass(object_getClass(self))};
    return ((perform_call)(void (*)(void))objc_msgSendSuper)(&super, _cmd, info);
}
static NSString *const DROPS =
    @"window.paths = new Set(); window.dropped = 0; window.found = 0; window.modified = null;\n"
    @"addEventListener('dragover', (e) => e.preventDefault(), true);\n"
    @"addEventListener('dragenter', (e) => e.preventDefault(), true);\n"
    @"addEventListener('drop', (e) => {\n"
    @"  e.preventDefault(); dropped++;\n"
    @"  const file = e.dataTransfer.files[0];\n"
    @"  if (file && paths.has(file.name)) found++;\n"
    @"  if (file) modified = file.lastModified;\n"
    @"}, true);\n";

// {dropped, found}, by the page's own count since it loaded.
static NSArray *dropped(void) {
    NSArray *found = factsParsed([dropHost in:preloadWorld() run:@"JSON.stringify([dropped, found])"]);
    if ([found count] != 2) factsFinish(@"incomplete", @"the page could not say what was dropped");
    return found;
}
static void afresh(void) {
    if (![dropHost load:factsURL(factsA, PLAIN)]) factsFinish(@"incomplete", @"the page did not load");
    [enteredToDrop removeAllObjects];
    entered = 0;
}
// How many of COUNT drags were posted, each let go REST ms after it was moved over the view.
static int postDrags(int count, NSString *prefix, int rest) {
    NSPoint to = factsOnScreen(dropHost, 200, 150);
    NSString *path = [factsState stringByAppendingPathComponent:prefix];
    factsPost(@[@"drag", @(to.x), @(to.y), @(count), path, @20, @(rest)], 22);
    factsSpin(1);
    return [[NSString stringWithContentsOfFile:[path stringByAppendingString:@".posted"] encoding:NSUTF8StringEncoding error:NULL] intValue];
}

// NSDragging.h -- a drag that no window server sent, handed to the view by its own methods. It shows the order of a path and a drop, and
// not that a drag arrives.
@interface FactsDrag : NSObject <NSDraggingInfo> {
@public
    NSInteger valid;
    NSDraggingFormation formation;
    BOOL animates;
}
@end
@implementation FactsDrag
- (NSWindow *)draggingDestinationWindow { return dropHost->window; }
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy; }
- (NSPoint)draggingLocation { return [dropHost->view convertPoint:NSMakePoint(200, 150) toView:nil]; }
- (NSPoint)draggedImageLocation { return [self draggingLocation]; }
- (NSImage *)draggedImage { return nil; }
- (NSPasteboard *)draggingPasteboard { return [NSPasteboard pasteboardWithName:NSDragPboard]; }
- (id)draggingSource { return nil; }
- (NSInteger)draggingSequenceNumber { return 1; }
- (void)slideDraggedImageTo:(NSPoint)point {}
- (NSArray *)namesOfPromisedFilesDroppedAtDestination:(NSURL *)destination { return nil; }
- (NSDraggingFormation)draggingFormation { return formation; }
- (void)setDraggingFormation:(NSDraggingFormation)one { formation = one; }
- (BOOL)animatesToDestination { return animates; }
- (void)setAnimatesToDestination:(BOOL)does { animates = does; }
- (NSInteger)numberOfValidItemsForDrop { return valid; }
- (void)setNumberOfValidItemsForDrop:(NSInteger)count { valid = count; }
- (void)enumerateDraggingItemsWithOptions:(NSEnumerationOptions)options forView:(NSView *)view classes:(NSArray *)classes
                            searchOptions:(NSDictionary *)search usingBlock:(void (^)(NSDraggingItem *item, NSInteger index, BOOL *stop))block {}
@end
// 2001, so that the present is no answer; with milliseconds, which HFS+ drops
static const struct timeval OLD[2] = {{1000000000, 789000}, {1000000000, 789000}};
static NSArray *handDrags(int count, NSString *prefix) {
    afresh();
    for (int n = 0; n < count; n++) {
        NSString *file = [factsState stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%d.txt", prefix, n]];
        [@"stage2 drop\n" writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:NULL];
        utimes([file fileSystemRepresentation], OLD);
        NSPasteboard *board = [NSPasteboard pasteboardWithName:NSDragPboard];
        [board clearContents];
        [board writeObjects:@[[NSURL fileURLWithPath:file]]];
        FactsDrag *drag = [[FactsDrag new] autorelease];
        drag->valid = 1;
        [dropHost->view draggingEntered:drag];
        if ([dropHost->view prepareForDragOperation:drag]) [dropHost->view performDragOperation:drag];
        [dropHost->view concludeDragOperation:drag];
        factsSpin(0.1);
    }
    factsSpin(1);
    return dropped();
}
static void f6(void) {
    enteredToDrop = [NSMutableArray new];
    Class made = objc_allocateClassPair(NSClassFromString(@"WKWebView"), "FactsDropView", 0);
    class_addMethod(made, @selector(draggingEntered:), (IMP)(void (*)(void))dragEntered, "Q@:@");
    class_addMethod(made, @selector(performDragOperation:), (IMP)(void (*)(void))performDrag, "c@:@");
    objc_registerClassPair(made);
    dropHost = [[FactsHost alloc] initWithStore:nil];
    dropHost->viewClass = made;
    [dropHost preload:DROPS world:preloadWorld() everyFrame:NO];
    [dropHost show];
    afresh();
    // WebViewImpl.mm draggingUpdated: -- a drag is taken only once the page has answered, so one let go sooner is refused and never dropped.
    // So each round waits longer, until 50 were dropped. Two rounds of which none so much as entered are enough
    static const int RESTS[] = {10, 30, 60, 100, 150, 200};
    int posted = 0, rest = 0;
    double began = factsNow();
    NSArray *real = nil;
    for (int round = 0; round < 10 && factsNow() - began < 65000; round++) {
        rest = RESTS[MIN(round, 5)];
        posted += postDrags(10, [NSString stringWithFormat:@"quick%d", round], rest);
        real = dropped();
        int arrived = [[real objectAtIndex:0] intValue];
        if (arrived >= 50 || (round == 1 && !arrived && !entered)) break;
    }
    factsCheck(@"drops", @{@"posted": @(posted), @"entered": @(entered), @"dropped": [real objectAtIndex:0], @"found": [real objectAtIndex:1],
                           @"entered_to_drop_ms": [[enteredToDrop copy] autorelease]});
    late = YES;
    afresh();
    if ([[real objectAtIndex:0] intValue]) postDrags(5, @"slow", rest);
    NSArray *slow = dropped();
    factsCheck(@"slow", @{@"dropped": [slow objectAtIndex:0], @"found": [slow objectAtIndex:1]});
    NSArray *lates = handDrags(3, @"handed-late");
    late = NO;
    NSArray *handed = handDrags(10, @"handed");
    factsCheck(@"simulated", @{@"dropped": [handed objectAtIndex:0], @"found": [handed objectAtIndex:1], @"slow_dropped": [lates objectAtIndex:0],
                               @"slow_found": [lates objectAtIndex:1]});
    // spec: electron/runtime/js/world-preload.js getPathForFile -- finds a File's path by the time that WebKit gives it
    struct stat old = {0};
    stat([[factsState stringByAppendingPathComponent:@"handed-0.txt"] fileSystemRepresentation], &old);
    factsCheck(@"file_time", @{@"stat": @(old.st_mtimespec.tv_sec * 1000LL + old.st_mtimespec.tv_nsec / 1000000),
                               @"file": factsOrNull([dropHost in:preloadWorld() run:@"window.modified"]),
                               @"now": @((long long)([[NSDate date] timeIntervalSince1970] * 1000))});
}

// ---- F7: does interactionState carry a history to another view? What does a state it cannot read do? Control: an ordinary reload, which
// keeps the history.

static NSArray *history(FactsHost *host, int *at) {
    id list = [host->view backForwardList];
    NSMutableArray *addresses = [NSMutableArray array];
    for (id one in [list backList]) [addresses addObject:said([[one valueForKey:@"URL"] absoluteString])];
    if (at) *at = [list currentItem] ? (int)[addresses count] : -1;
    if ([list currentItem]) [addresses addObject:said([[[list currentItem] valueForKey:@"URL"] absoluteString])];
    for (id one in [list forwardList]) [addresses addObject:said([[one valueForKey:@"URL"] absoluteString])];
    return addresses;
}
static void f7(void) {
    FactsHost *host = plainHost(@"/plain.html?1");
    if (![host load:factsURL(factsA, @"/plain.html?2")] || ![host load:factsURL(factsA, @"/plain.html?3")]) factsFinish(@"incomplete", @"a page did not load");
    int finishes = host->finishes, atBefore, atAfter;
    [host->view goBack];
    [host settled:finishes + 1];
    NSArray *before = history(host, &atBefore);

    finishes = host->finishes;
    [host->view reload];
    [host settled:finishes + 1];
    factsCheck(@"reload", @{@"before": before, @"after": history(host, NULL)});

    FactsHost *other = [[FactsHost alloc] initWithStore:nil];
    [[other make] setInteractionState:[host->view interactionState]];
    [other settled:1];
    NSArray *after = history(other, &atAfter);
    factsCheck(@"history", @{@"before": before, @"after": after, @"at_before": @(atBefore), @"at_after": @(atAfter)});

    FactsHost *bad = [[FactsHost alloc] initWithStore:nil];
    BOOL raised = NO;
    @try {
        [[bad make] setInteractionState:[@"no state of WebKit's" dataUsingEncoding:NSUTF8StringEncoding]];
        factsSpin(1);
    } @catch (NSException *exception) {
        raised = YES;
    }
    factsCheck(@"bad_state", @{@"raised": @(raised), @"entries": @([history(bad, NULL) count])});
}

// ---- F8: is a page left and gone back to the one that was left, with its script state? Control: a reload, which must be neither.

static NSDictionary *keptState(FactsHost *host) {
    return @{@"persisted": @(yes([host in:factsWorld(nil) run:@"window.kept"])), @"state_kept": @([[host in:factsWorld(nil) run:@"window.state"] isEqual:@"set"])};
}
static void f8(void) {
    FactsHost *host = plainHost(@"/kept.html");
    [host in:factsWorld(nil) run:@"window.state = 'set'"];
    if (![host load:factsURL(factsA, PLAIN)]) factsFinish(@"incomplete", @"the second page did not load");
    int finishes = host->finishes;
    [host->view goBack];
    [host settled:finishes + 1];
    factsSpin(0.5);
    factsCheck(@"back", keptState(host));
    [host in:factsWorld(nil) run:@"window.state = 'set'"];
    finishes = host->finishes;
    [host->view reload];
    [host settled:finishes + 1];
    factsSpin(0.5);
    factsCheck(@"reload", keptState(host));
}

// ---- F9: under a content policy, where does eval run, and does a preload that comes as a string? Control: a page with no policy.

static NSString *const EVAL = @"(() => { try { return (0, eval)(\"'ran'\"); } catch { return 'blocked'; } })()";
static NSString *evalIn(FactsHost *host, id world) {
    NSString *found = [host in:world run:EVAL];
    if (![found isKindOfClass:[NSString class]]) factsFinish(@"incomplete", @"a page could not say whether eval ran");
    return found;
}
static void f9(void) {
    FactsHost *host = plainHost(@"/plain.html?csp=script-src%20'self'");
    factsCheck(@"page", evalIn(host, factsWorld(nil)));
    factsCheck(@"worlds", @{@"preload": evalIn(host, preloadWorld()), @"private": evalIn(host, factsWorld(@"recaulk-private"))});
    FactsHost *none = [[FactsHost alloc] initWithStore:nil];
    [none preload:@"window.began = true; window.string = 'blocked'; new Function(\"window.string = 'ran'\")();" world:preloadWorld() everyFrame:NO];
    if (![none load:factsURL(factsA, @"/plain.html?csp=script-src%20'none'")]) factsFinish(@"incomplete", @"the page with script-src 'none' did not load");
    factsCheck(@"string_preload", yes([none in:preloadWorld() run:@"window.began"]) ? [none in:preloadWorld() run:@"window.string"] : @"blocked");
    factsCheck(@"without_policy", evalIn(plainHost(PLAIN), factsWorld(nil)));
}

// ---- F10: with read access to /, does a file: page show an image from another directory, and does its fetch read a file there? Control:
// a served page, with its own server's image and file.

static NSString *const REACH =
    @"const image = await new Promise((done) => { const i = new Image(); i.onload = () => done('shown'); i.onerror = () => done('failed'); i.src = IMAGE; });\n"
    @"let fetched = 'failed';\n"
    @"try { fetched = (await (await fetch(TEXT)).text()).startsWith('stage2 text') ? 'read' : 'failed'; } catch {}\n"
    @"return JSON.stringify({ image, fetch: fetched });";
static NSDictionary *reach(FactsHost *host, NSString *image, NSString *text) {
    NSString *body = [NSString stringWithFormat:@"const IMAGE = '%@', TEXT = '%@';\n%@", image, text, REACH];
    NSDictionary *found = factsParsed([host in:factsWorld(nil) wait:body]);
    if (![found isKindOfClass:[NSDictionary class]]) factsFinish(@"incomplete", @"a page could not say what it reached");
    return found;
}
static void f10(void) {
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *pages = [[factsHelper stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"pages"];
    NSString *own = [factsState stringByAppendingPathComponent:@"own"], *others = [factsState stringByAppendingPathComponent:@"others"];
    for (NSString *directory in @[own, others]) [files createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    for (NSArray *one in @[@[@"plain.html", own], @[@"dot.png", others], @[@"text.txt", others]])
        if (![files copyItemAtPath:[pages stringByAppendingPathComponent:[one objectAtIndex:0]]
                            toPath:[[one objectAtIndex:1] stringByAppendingPathComponent:[one objectAtIndex:0]] error:NULL])
            factsFinish(@"incomplete", @"the files could not be laid down");
    FactsHost *host = [[FactsHost alloc] initWithStore:nil];
    [[host make] loadFileURL:[NSURL fileURLWithPath:[own stringByAppendingPathComponent:@"plain.html"]] allowingReadAccessToURL:[NSURL fileURLWithPath:@"/"]];
    if (![host settled:1]) factsFinish(@"incomplete", @"the file: page did not load");
    NSDictionary *found = reach(host, [[NSURL fileURLWithPath:[others stringByAppendingPathComponent:@"dot.png"]] absoluteString],
                                [[NSURL fileURLWithPath:[others stringByAppendingPathComponent:@"text.txt"]] absoluteString]);
    factsCheck(@"image", [found objectForKey:@"image"]);
    factsCheck(@"fetch", [found objectForKey:@"fetch"]);
    factsCheck(@"allowed", reach(plainHost(PLAIN), @"/dot.png", @"/text.txt"));
}

// ---- F11: does a download's NSProgress tell the bytes, and on which thread? Control: the file, which must have all of them.

@interface FactsDownloader : FactsHost {
@public
    Stage2Download *download;
    NSString *path, *ended;
    int steps, offMain;
}
@end
@implementation FactsDownloader
// WKNavigationDelegate.h; 2 is WKNavigationResponsePolicyDownload
- (void)webView:(id)one decidePolicyForNavigationResponse:(id)response decisionHandler:(void (^)(NSInteger policy))decide { decide(2); }
- (void)webView:(id)one navigationResponse:(id)response didBecomeDownload:(id)became {
    download = [became retain];
    [download setDelegate:self];
    [[download progress] addObserver:self forKeyPath:@"completedUnitCount" options:0 context:NULL];
}
- (void)observeValueForKeyPath:(NSString *)key ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    __sync_add_and_fetch(&steps, 1);
    if (![NSThread isMainThread]) __sync_add_and_fetch(&offMain, 1);
}
// WKDownloadDelegate.h
- (void)download:(id)one decideDestinationUsingResponse:(id)response suggestedFilename:(NSString *)name completionHandler:(void (^)(NSURL *destination))done {
    done([NSURL fileURLWithPath:path]);
}
- (void)downloadDidFinish:(id)one { ended = @"finished"; }
- (void)download:(id)one didFailWithError:(NSError *)error resumeData:(NSData *)data { ended = [[error description] retain]; }
@end
static void f11(void) {
    const int served = 4000000;
    FactsDownloader *host = [[FactsDownloader alloc] initWithStore:nil];
    host->path = [[factsState stringByAppendingPathComponent:@"downloaded"] retain];
    [[host make] loadRequest:[NSURLRequest requestWithURL:factsURL(factsA, [NSString stringWithFormat:@"/download?bytes=%d", served])]];
    if (!factsUntil(15, ^BOOL { return host->ended != nil; }) || ![host->ended isEqual:@"finished"])
        factsFinish(@"incomplete", [@"the download did not finish: " stringByAppendingString:said(host->ended)]);
    factsSpin(0.5);
    NSProgress *progress = [host->download progress];
    [progress removeObserver:host forKeyPath:@"completedUnitCount"];
    factsCheck(@"progress", @{@"steps": @(host->steps), @"completed": @([progress completedUnitCount]), @"total": @([progress totalUnitCount]),
                              @"main_thread": factsBool(host->offMain == 0)});
    NSDictionary *file = [[NSFileManager defaultManager] attributesOfItemAtPath:host->path error:NULL];
    factsCheck(@"file", @{@"bytes": @([file fileSize]), @"served": @(served)});
}

// ---- F12: does geolocation ask the public delegate, and is it refused when there is none to ask? Are notifications, which have none,
// refused? Control: a delegate that grants.

@interface FactsPlaces : FactsHost {
@public
    NSInteger decision;
    BOOL asked;
}
@end
@implementation FactsPlaces
// WKUIDelegate.h; 1 is WKPermissionDecisionGrant and 2 WKPermissionDecisionDeny
- (void)webView:(id)one requestGeolocationPermissionForOrigin:(id)origin initiatedByFrame:(id)frame decisionHandler:(void (^)(NSInteger decision))decide {
    asked = YES;
    decide(decision);
}
@end
// "timed out" is the page's own clock, which starts once it may ask; "no answer" is ours
static NSString *const PLACE =
    @"window.place = navigator.geolocation ? '' : 'absent';\n"
    @"if (!place) navigator.geolocation.getCurrentPosition(() => { place = 'given'; },\n"
    @"  (e) => { place = { 1: 'denied', 2: 'unavailable' }[e.code] || 'timed out'; }, { timeout: 7000 });\n1";
static NSString *place(FactsHost *host) {
    [host show];
    if (![host load:factsURL(factsA, PLAIN)]) factsFinish(@"incomplete", @"the page did not load");
    __block BOOL prompted = NO;
    __block BOOL over = NO;
    // WebKit's own question may be a sheet or stop everything until it is answered, and this block runs in either
    dispatch_source_t look = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(look, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, 0);
    dispatch_source_set_event_handler(look, ^{
        NSWindow *sheet = [host->window attachedSheet];
        if (over || (!sheet && ![NSApp modalWindow])) return;
        prompted = YES;
        if (sheet) [NSApp endSheet:sheet returnCode:NSAlertSecondButtonReturn];
        else [NSApp stopModalWithCode:NSAlertSecondButtonReturn];
    });
    dispatch_resume(look);
    [host in:factsWorld(nil) run:PLACE];
    __block NSString *found = nil;
    factsUntil(9, ^BOOL {
        found = [[host in:factsWorld(nil) run:@"window.place"] retain];
        return prompted || [found length];
    });
    over = YES;
    dispatch_source_cancel(look);
    NSString *answer = prompted ? @"prompted" : [found length] ? found : @"no answer";
    [host close];
    return answer;
}
static void f12(void) {
    factsCheck(@"no_handler", place([[FactsHost alloc] initWithStore:nil]));
    FactsPlaces *denies = [[FactsPlaces alloc] initWithStore:nil], *grants = [[FactsPlaces alloc] initWithStore:nil];
    denies->decision = 2;
    NSString *denied = place(denies);
    factsCheck(@"handler_denies", @{@"asked": @(denies->asked), @"geolocation": denied});
    id notifications = [plainHost(PLAIN) in:factsWorld(nil) wait:@"return typeof Notification === 'undefined' ? 'absent' : await Notification.requestPermission();"];
    if (!notifications) factsFinish(@"incomplete", @"Notification.requestPermission() did not answer");
    factsCheck(@"notifications", notifications);
    // last, because the system may put a question of its own on the screen
    grants->decision = 1;
    NSString *granted = place(grants);
    factsCheck(@"handler_grants", @{@"asked": @(grants->asked), @"geolocation": granted});
}

// ---- F13: which of pushState, a fragment and document.open() send a commit or have the scripts injected again? Control: a navigation,
// which does both.

static void f13(void) {
    FactsHost *host = [[FactsHost alloc] initWithStore:nil];
    [host preload:@"window.injected = (window.injected || 0) + 1" world:preloadWorld() everyFrame:NO];
    if (![host load:factsURL(factsA, PLAIN)]) factsFinish(@"incomplete", @"the page did not load");
    NSMutableDictionary *same = [NSMutableDictionary dictionary];
    for (NSArray *one in @[@[@"pushState", @"history.pushState({}, '', '/plain.html?pushed'), 1"], @[@"fragment", @"location.hash = 'here', 1"]]) {
        int before = host->commits;
        [host in:factsWorld(nil) run:[one objectAtIndex:1]];
        factsSpin(0.7);
        [same setObject:@(host->commits - before) forKey:[one objectAtIndex:0]];
    }
    factsCheck(@"same_document", same);
    int before = host->commits;
    double injected = count([host in:preloadWorld() run:@"window.injected"]);
    [host in:preloadWorld() run:@"window.before = document.before = true"];
    [host in:factsWorld(nil) run:@"document.open(); document.write('<p>written</p>'); document.close(); 1"];
    factsSpin(0.7);
    BOOL sameWindow = yes([host in:preloadWorld() run:@"window.before === true"]);
    factsCheck(@"document_open", @{@"commits": @(host->commits - before), @"same_window": @(sameWindow),
                                   @"same_document": @(yes([host in:preloadWorld() run:@"document.before === true"])),
                                   @"injected_again": factsBool(count([host in:preloadWorld() run:@"window.injected"]) > (sameWindow ? injected : 0))});
    before = host->commits;
    [host in:preloadWorld() run:@"window.old = true"];
    [host load:factsURL(factsA, @"/plain.html?next")];
    factsCheck(@"navigation", @{@"commits": @(host->commits - before),
                                @"injected_again": @(yes([host in:preloadWorld() run:@"!window.old && window.injected === 1"]))});
}

// ---- F14: in a page of an old Japanese encoding, do a quote, a backslash and a newline survive the scripts' own encoding, to the host and
// back? Controls: plain text in a UTF-8 page, which must make the round trip, or the scripts don't work at all; and the same text without
// their encoding, which must arrive at the host changed. What it does on the way back is told.

static NSString *const HARD = @"'\"\\\n";
static NSString *const HARD_JS = @"'\\'\"\\\\\\n'";
static void f14(void) {
    NSMutableDictionary *raw = [NSMutableDictionary dictionary], *back = [NSMutableDictionary dictionary];
    for (NSArray *one in @[@[@"utf8", @"UTF-8"], @[@"shift_jis", @"Shift_JIS"], @[@"euc_jp", @"EUC-JP"]]) {
        NSString *name = [one objectAtIndex:0];
        BOOL control = [name isEqual:@"utf8"];
        NSString *text = control ? @"plain" : HARD, *textJS = control ? @"'plain'" : HARD_JS;
        FactsHost *host = [[FactsHost alloc] initWithStore:nil];
        NSString *source = [NSString stringWithFormat:@"const { ipcRenderer } = require('electron');\n"
                            @"global.both = () => { const back = ipcRenderer.sendSync('text', %@); return back[0] === %@; };", textJS, textJS];
        FactsBridge *bridge = [[FactsBridge alloc] initWithHost:host preload:source privateFirst:NO];
        __block BOOL toHost = NO;
        __block NSString *plain = nil;
        bridge->heard = [^(NSString *kind, NSString *channel, NSString *arguments, BOOL isLate) {
            if (![channel isEqual:@"text"]) return;
            // spec: electron/runtime/js/clone.js -- ["array", length, index, V]
            NSArray *nodes = [factsParsed(arguments) objectForKey:@"nodes"];
            toHost = [nodes count] && [[nodes objectAtIndex:0] count] == 4 && [[[nodes objectAtIndex:0] objectAtIndex:3] isEqual:text];
        } copy];
        bridge->asked = [^NSString *(NSString *text) {
            if ([text hasPrefix:@"stage2:raw"]) plain = [[text substringFromIndex:10] copy];
            return [text isEqual:@"stage2:back"] ? HARD : nil;
        } copy];
        if (![host load:factsURL(factsA, [NSString stringWithFormat:@"/plain.html?charset=%@", [one objectAtIndex:1]])])
            factsFinish(@"incomplete", [name stringByAppendingString:@": the page did not load"]);
        BOOL toPage = yes([host in:preloadWorld() run:@"both()"]);
        NSDictionary *marks = [bridge explain];
        if (control) {
            factsCheck(@"started", marks);
            factsCheck(name, @{@"to_host": @(toHost), @"to_page": @(toPage)});
            continue;
        }
        factsCheck(name, @{@"character_set": said([host in:factsWorld(nil) run:@"document.characterSet"]), @"to_host": @(toHost), @"to_page": @(toPage)});
        [host in:factsWorld(nil) run:[NSString stringWithFormat:@"prompt('stage2:raw' + %@), 1", HARD_JS]];
        [raw setObject:!plain ? @"not seen" : [plain isEqual:HARD] ? @"unchanged" : @"changed" forKey:name];
        NSString *came = [host in:factsWorld(nil) run:[NSString stringWithFormat:@"((text) => text === null ? 'null' : text === %@ ? 'unchanged' : 'changed')"
                                                                     @"(prompt('stage2:back'))", HARD_JS]];
        [back setObject:said(came) forKey:name];
    }
    factsCheck(@"raw", raw);
    factsCheck(@"raw_back", back);
}

// ---- F15: does one prompt() end full screen, a pointer lock or an open pop-up menu? Each is begun by a script, which WebKit runs as if a
// person had clicked (WKWebView.mm evaluateJavaScript:, by reading), or else by a click that poster.m posts. Control: a second without the
// call, after which it must still be there; and that a call is answered on such a page.

@interface FactsLocker : FactsHost
@end
@implementation FactsLocker
// WKUIDelegatePrivate.h, a method of the delegate, not a send: without it WebKit gives no lock (UIDelegate.mm requestPointerLock)
- (void)_webViewDidRequestPointerLock:(id)one completionHandler:(void (^)(BOOL allow))done { done(YES); }
@end
static NSString *const CALL = @"prompt('stage2:call'), 1";
static void click(FactsHost *host, double y) {
    NSPoint at = factsOnScreen(host, 100, y);
    factsPost(@[@"click", @(at.x), @(at.y)], 5);
}
// A menu that is open keeps the event loop to itself, inside a click that has not returned: all that follows comes from the main queue.
static NSDictionary *popup(FactsHost *host) {
    __block BOOL began = NO, open = NO, without = NO, after = NO, done = NO;
    __block NSMenu *menu = nil;
    NSMutableArray *tried = [NSMutableArray arrayWithObject:@"script"];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    void (^later)(double, void (^)(void)) = ^(double seconds, void (^what)(void)) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), what);
    };
    id begin = [center addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (began) return;
        began = open = YES;
        menu = [[note object] retain];
        later(1, ^{
            without = open;
            [host->view evaluateJavaScript:CALL inFrame:nil inContentWorld:factsWorld(nil) completionHandler:^(id result, NSError *error) {}];
            later(1, ^{
                after = open;
                [menu cancelTracking];
                done = YES;
            });
        });
    }];
    id end = [center addObserverForName:NSMenuDidEndTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        if ([note object] == menu) open = NO;
    }];
    // UnifiedWebPreferences.yaml -- a select's showPicker() is off by default there, so the click is what is likely to open it
    [host->view evaluateJavaScript:@"document.querySelector('select').showPicker(), 1" inFrame:nil inContentWorld:factsWorld(nil)
                 completionHandler:^(id result, NSError *error) {}];
    if (!factsUntil(3, ^BOOL { return began; })) {
        [tried addObject:@"click"];
        click(host, 220);
        factsUntil(4, ^BOOL { return began; });
    }
    if (began) factsUntil(4, ^BOOL { return done; });
    [center removeObserver:begin];
    [center removeObserver:end];
    return @{@"began": @(began), @"tried": tried, @"without_call": @(without), @"after_call": @(after)};
}
static void f15(void) {
    BOOL called = NO;
    for (NSArray *one in @[@[@"fullscreen", @20, @"!!document.fullscreenElement", @"document.exitFullscreen(), 1", @"full.requestFullscreen(), 1"],
                           @[@"pointer_lock", @120, @"!!document.pointerLockElement", @"document.exitPointerLock(), 1", @"lock.requestPointerLock(), 1"]]) {
        FactsHost *host = [[FactsLocker alloc] initWithStore:nil];
        host->prompted = [^NSString *(NSString *text, id frame) { return @"answered"; } copy];
        [host show];
        if (![host load:factsURL(factsA, @"/states.html")]) factsFinish(@"incomplete", @"the page did not load");
        factsSpin(0.5);
        if (!called) factsCheck(@"call", @(called = yes([host in:factsWorld(nil) run:@"prompt('stage2:call') === 'answered'"])));
        BOOL (^there)(void) = ^BOOL { return yes([host in:factsWorld(nil) run:[one objectAtIndex:2]]); };
        NSMutableArray *tried = [NSMutableArray arrayWithObject:@"script"];
        [host in:factsWorld(nil) run:[one objectAtIndex:4]];
        BOOL began = factsUntil(3, there), without = NO, after = NO;
        if (!began) {
            [tried addObject:@"click"];
            click(host, [[one objectAtIndex:1] doubleValue]);
            began = factsUntil(4, there);
        }
        if (began) {
            factsSpin(1);
            without = there();
            [host in:factsWorld(nil) run:CALL];
            factsSpin(1);
            after = there();
            [host in:factsWorld(nil) run:[one objectAtIndex:3]];
            factsSpin(1.5);
        }
        factsCheck([one objectAtIndex:0], @{@"began": @(began), @"tried": tried, @"without_call": @(without), @"after_call": @(after)});
        [host close];
    }
    FactsHost *host = [[FactsHost alloc] initWithStore:nil];
    host->prompted = [^NSString *(NSString *text, id frame) { return @"answered"; } copy];
    [host show];
    if (![host load:factsURL(factsA, @"/states.html")]) factsFinish(@"incomplete", @"the page did not load");
    factsSpin(0.5);
    factsCheck(@"popup", popup(host));
}

// ---- F16: is prompt(), and so a claim, null in a page whose header sandboxes it, and does its commit still end the document before?
// Control: the same page without the header.

static void f16(void) {
    FactsHost *host = [[FactsHost alloc] initWithStore:nil];
    [host preload:@"window.claim = prompt('stage2:claim')" world:preloadWorld() everyFrame:NO];
    host->prompted = [^NSString *(NSString *text, id frame) { return [text isEqual:@"stage2:claim"] ? @"a token" : nil; } copy];
    for (NSArray *one in @[@[@"plain", PLAIN], @[@"sandboxed", @"/plain.html?csp=sandbox%20allow-scripts"]]) {
        int before = host->commits;
        [host load:factsURL(factsA, [one objectAtIndex:1])];
        NSArray *seen = factsParsed([host in:preloadWorld() run:@"JSON.stringify([window.claim === undefined ? 'none' : window.claim, self.origin])"]);
        if ([seen count] != 2) factsFinish(@"incomplete", @"a page could not say what it claimed");
        id claim = [seen objectAtIndex:0];
        NSMutableDictionary *found = [NSMutableDictionary dictionaryWithDictionary:@{
            @"claim": claim == [NSNull null] ? @"null" : [claim isEqual:@"a token"] ? @"answered" : @"not made", @"commit": factsBool(host->commits == before + 1)}];
        if ([[one objectAtIndex:0] isEqual:@"sandboxed"]) [found setObject:@([[seen objectAtIndex:1] isEqual:@"null"]) forKey:@"header"];
        factsCheck([one objectAtIndex:0], found);
    }
}

// ---- leak: do 100 views, each made, loaded and closed, leave a web process behind? What does each cost this process? Control: 10 views
// left open, which must be counted. Every other view shares one store, as an app's windows do.

static double megabytes(void) {
    struct mach_task_basic_info info;
    mach_msg_type_number_t size = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &size) != KERN_SUCCESS) return 0;
    return info.resident_size / 1048576.0;
}
// How many web processes there are once that has stayed the same for 3 s, or after 20.
static int settledCount(void) {
    __block int seen = -1;
    __block double since = factsNow(), next = 0;
    factsUntil(20, ^BOOL {
        if (factsNow() < next) return NO;
        next = factsNow() + 250;
        int now = factsWebContents();
        if (now != seen) {
            seen = now;
            since = factsNow();
        }
        return factsNow() - since > 3000;
    });
    return seen;
}
static void leak(void) {
    int most = 0, made = 0;
    double before = 0, began = factsNow();
    int start = 0;
    id shared = [NSClassFromString(@"WKWebsiteDataStore") nonPersistentDataStore];
    // the first few load what stays loaded, in this process and in WebKit's others
    for (int n = -5; n < 100 && factsNow() - began < 140000; n++) {
        if (n == 0) {
            start = settledCount();
            before = megabytes();
        }
        @autoreleasepool {
            FactsHost *host = [[FactsHost alloc] initWithStore:n % 2 ? shared : nil];
            BOOL loaded = [host load:factsURL(factsA, PLAIN)];
            int now = factsWebContents();
            if (now > most) most = now;
            [host close];
            [host release];
            if (n >= 0 && loaded) made++;
        }
    }
    int end = settledCount();
    if (end > start) {
        // WebKit may keep one or two for a while, for the next page
        factsUntil(20, ^BOOL { return factsWebContents() <= start; });
        end = factsWebContents();
    }
    factsCheck(@"closed", @{@"start": @(start), @"most": @(most), @"end": @(end), @"made": @(made), @"grown_mb": @(round((megabytes() - before) * 10) / 10)});
    for (int n = 0; n < 10; n++) [[[FactsHost alloc] initWithStore:nil] load:factsURL(factsA, PLAIN)];
    factsCheck(@"left_open", @{@"before": @(end), @"during": @(settledCount())});
}

// runs begin
const struct facts_run factsRuns[] = {
    {"f1", f1}, {"f2", f2}, {"f3", f3}, {"f4", f4}, {"f5", f5}, {"f6", f6}, {"f7", f7}, {"f8", f8}, {"f9", f9}, {"f10", f10}, {"f11", f11},
    {"f12", f12}, {"f13", f13}, {"f14", f14}, {"f15", f15}, {"f16", f16}, {"leak", leak}, {NULL, NULL},
};
// runs end
