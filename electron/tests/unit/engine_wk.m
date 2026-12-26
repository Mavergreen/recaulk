// The cases for WKWebView only. Those at the top need no engine of ours: they measure what the engine is built on.
#import "engine_host.h"
#import "wk_scripts.h"

// spec: engine_host.m FakePrint -- it also replaces what a WKWebView gives to print with, before any case could ask for it
static id fakePrint(id self, SEL command, NSPrintInfo *info) { return [NSPrintOperation printOperationWithView:self]; }

id<EHEngine> makeWKEngine(void) {
    Method print = class_getInstanceMethod([WKWebView class], @selector(printOperationWithPrintInfo:));
    if (!print) return nil;   // this WebKit has no WKWebView
    method_setImplementation(print, (IMP)fakePrint);
    return wkTestEngine();
}

static NSString *textOf(EHIPCPayload *message) { return [firstArgument(message, @"unit") description]; }
static NSString *resultOf(EHIPCPayload *result) { return [EHWKCloneValue([result wire]) description]; }
static EHIPCPayload *pushed(NSString *text) { return wkEvent(@"unit", @[text]); }
static EHIPCPayload *replied(NSString *text) { return wkAnswer(text); }
const EHForms kWKForms = {.textOf = textOf, .resultOf = resultOf, .push = pushed, .reply = replied, .attributed = YES};

// Notes what a view tells of, in order: "commit", "finish", "fail" and the text of each prompt()
@interface Watcher : NSObject <WKNavigationDelegate, WKUIDelegate> { @public NSMutableArray *told; }
@end
@implementation Watcher
- (id)init { if ((self = [super init])) told = [[NSMutableArray alloc] init]; return self; }
- (void)dealloc { [told release]; [super dealloc]; }
- (NSUInteger)count:(NSString *)what { return [[told indexesOfObjectsPassingTest:^BOOL(id each, NSUInteger i, BOOL *stop) {
    return [each isEqual:what]; }] count]; }
- (void)webView:(WKWebView *)webView didCommitNavigation:(WKNavigation *)navigation { [told addObject:@"commit"]; }
- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation { [told addObject:@"finish"]; }
- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [told addObject:[NSString stringWithFormat:@"fail %@", error]];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView { [told addObject:@"gone"]; }
- (void)webView:(WKWebView *)webView runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt defaultText:(NSString *)text
    initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSString *result))handler {
    [told addObject:prompt];
    handler(@"yes");
}
@end

// In no window, with a store that keeps nothing. scripts: WKUserScripts
static WKWebView *plainView(Watcher *watcher, NSArray *scripts) {
    WKWebViewConfiguration *configuration = [[WKWebViewConfiguration new] autorelease];
    [configuration setWebsiteDataStore:[WKWebsiteDataStore nonPersistentDataStore]];
    for (WKUserScript *script in scripts) [[configuration userContentController] addUserScript:script];
    WKWebView *view = [[[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 300, 200) configuration:configuration] autorelease];
    [view setNavigationDelegate:watcher];
    [view setUIDelegate:watcher];
    return view;
}
static void closePlain(WKWebView *view) {
    [view setNavigationDelegate:nil];
    [view setUIDelegate:nil];
    [view _close];
}

// The plan's F4. If this can't be, no other case can run here: it would need a window.
void windowless_page(void) {
    if (![WKWebView class]) { gNotRun = gNoPass = "this WebKit has no WKWebView"; return; }
    Watcher *watcher = [[Watcher new] autorelease];
    WKWebView *view = plainView(watcher, nil);
    [view loadHTMLString:@"<body style='background:#ff0000'><script>setTimeout(function () { prompt('timer ' + document.visibilityState); }, 50);"
        "requestAnimationFrame(function () { prompt('frame'); })</script></body>" baseURL:[NSURL URLWithString:kBase]];
    BOOL (^timer)(void) = ^BOOL { return [watcher count:@"timer hidden"] || [watcher count:@"timer visible"]; };
    BOOL ran = turn(10, ^BOOL { return timer() && [watcher count:@"finish"]; });
    __block NSImage *image = nil;
    __block int times = 0;
    [view takeSnapshotWithConfiguration:nil completionHandler:^(NSImage *given, NSError *error) {
        times++;
        image = [given retain];
        if (error) printf("  snapshot: %s\n", [[error description] UTF8String]);
    }];
    turn(10, ^BOOL { return times > 0; });
    NSBitmapImageRep *pixels = image ? [NSBitmapImageRep imageRepWithData:[image TIFFRepresentation]] : nil;
    NSColor *color = [[pixels colorAtX:[pixels pixelsWide] / 2 y:[pixels pixelsHigh] / 2] colorUsingColorSpaceName:NSDeviceRGBColorSpace];
    BOOL drawn = color && [color redComponent] > 0.9 && [color blueComponent] < 0.2;
    printf("  told: %s; snapshot %ld x %ld of %s\n", [[watcher->told componentsJoinedByString:@", "] UTF8String], (long)[pixels pixelsWide],
           (long)[pixels pixelsHigh], [[color description] UTF8String]);
    if (!ran || !drawn) gNotRun = gNoPass = "a WKWebView in no window doesn't run or draw a page here";
    else CHECK(times == 1, @"%d snapshots", times);
    [image release];
    closePlain(view);
}

void windowless_pdf(void) {
    Watcher *watcher = [[Watcher new] autorelease];
    WKWebView *view = plainView(watcher, nil);
    [view loadHTMLString:@"<body>word</body>" baseURL:nil];
    CHECK(waitFor(^BOOL { return [watcher count:@"finish"] > 0; }), @"%@", watcher->told);
    __block int times = 0;
    __block NSData *pdf = nil;
    [view createPDFWithConfiguration:nil completionHandler:^(NSData *given, NSError *error) { times++; pdf = [given retain]; }];
    CHECK(waitFor(^BOOL { return times > 0; }));
    CHECK([pdf length] > 4 && memcmp([pdf bytes], "%PDF", 4) == 0, @"%lu bytes", (unsigned long)[pdf length]);
    [pdf release];
    closePlain(view);
}

// The plan's F1: a script in a world of its own calls prompt() at document start. The host has been told of the commit by
// then, and no script of the page has run.
void commit_before_claim(void) {
    Watcher *watcher = [[Watcher new] autorelease];
    WKUserScript *script = [[[WKUserScript alloc] initWithSource:
        @"prompt('claim'); addEventListener('pageshow', function (e) { if (e.persisted) prompt('claim again'); });"
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES
        inContentWorld:[WKContentWorld worldWithName:@"recaulk-preload"]] autorelease];
    WKWebView *view = plainView(watcher, @[script]);
    NSArray *(^loaded)(void) = ^NSArray * {   // what it told of one load
        CHECK(waitFor(^BOOL { return [watcher count:@"finish"] > 0; }), @"%@", watcher->told);
        NSArray *told = [[watcher->told copy] autorelease];
        [watcher->told removeAllObjects];
        return told;
    };
    for (int i = 0; i < 10; i++) {   // two sites in turn, so that the page's process changes too
        [view loadHTMLString:@"<script>prompt('page')</script>" baseURL:[NSURL URLWithString:kBase]];
        NSArray *told = loaded();
        CHECK([told isEqual:(@[@"commit", @"claim", @"page", @"finish"])], @"%@", told);
        [view loadRequest:requestFor(served([NSString stringWithFormat:@"page?%d", i]))];
        told = loaded();
        CHECK([told isEqual:(@[@"commit", @"claim", @"finish"])], @"%@", told);
    }
    [view loadRequest:requestFor(served(@"page?next"))];
    loaded();
    [view goBack];
    NSArray *told = loaded();
    BOOL kept = [told containsObject:@"claim again"];
    printf("  the page gone back to was %s\n", kept ? "kept" : "loaded again");
    CHECK([told isEqual:(@[@"commit", kept ? @"claim again" : @"claim", @"finish"])], @"%@", told);
    closePlain(view);
}

// spec: this machine may be someone's desktop -- print_operation would else print, or show a panel
void printing_is_stood_in(void) {
    Watcher *watcher = [[Watcher new] autorelease];
    WKWebView *view = plainView(watcher, nil);
    id operation = [view printOperationWithPrintInfo:[NSPrintInfo sharedPrintInfo]];
    CHECK([operation isKindOfClass:[FakePrint class]], @"%@", operation);
    closePlain(view);
}

#pragma mark - What a case for WebKit1 only stands for there, on the engine

// The view that WebKit makes a dragging destination, at or under this one
static NSView *destination(NSView *view) {
    if ([[view registeredDraggedTypes] count]) return view;
    for (NSView *each in [view subviews]) {
        NSView *found = destination(each);
        if (found) return found;
    }
    return nil;
}
// What WKWebView also asks of a drag
@interface FullDrag : Drag
@end
@implementation FullDrag
- (NSWindow *)draggingDestinationWindow { return nil; }
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy; }
- (NSPoint)draggingLocation { return NSMakePoint(10, 10); }
- (id)draggingSource { return nil; }
- (NSInteger)draggingSequenceNumber { return 1; }
- (NSInteger)numberOfValidItemsForDrop { return 1; }
- (void)setNumberOfValidItemsForDrop:(NSInteger)number {}
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)options forView:(NSView *)view classes:(NSArray *)classes
    searchOptions:(NSDictionary *)search usingBlock:(void (^)(NSDraggingItem *item, NSInteger index, BOOL *stop))block {}
@end

void wk_files_entering(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>word</body>");
    NSView *page = destination([view view]);
    CHECK(page != nil);
    FullDrag *drag = [[FullDrag new] autorelease];
    drag->pasteboard = [NSPasteboard pasteboardWithUniqueName];
    [drag->pasteboard declareTypes:@[NSStringPboardType] owner:nil];
    [drag->pasteboard setString:@"text" forType:NSStringPboardType];
    [page draggingEntered:(id)drag];
    [page draggingExited:(id)drag];
    letPass(0.3);
    CHECK([host count:@"files"] == 0, @"%@", host->events);
    NSArray *paths = @[@"/etc/hosts", @"/etc/services"];
    [drag->pasteboard declareTypes:@[NSFilenamesPboardType] owner:nil];
    [drag->pasteboard setPropertyList:paths forType:NSFilenamesPboardType];
    [page draggingEntered:(id)drag];
    CHECK(waitFor(^BOOL { return [host count:@"files"] > 0; }) && [host->files isEqual:paths], @"%@", host->files);
    [page draggingExited:(id)drag];
    [view close];
    [drag->pasteboard releaseGlobally];
}

void wk_open_by_script(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>word</body>");
    CHECK([value(view, @"String(window.open('http://unit.invalid/new', 'name'))") isEqual:@"null"]);   // the host makes no child
    CHECK([host->openURL isEqual:@"http://unit.invalid/new"] && !host->openViaLink, @"%@", host->openURL);
    host->onOpen = [^(id<EHEngineView> from) { [from close]; } copy];
    [view evaluate:@"window.open('http://unit.invalid/again'); ''" inFrame:nil world:EHWorldPage
        completion:^(EHIPCPayload *result, NSError *error) {}];
    CHECK(waitFor(^BOOL { return [view closed]; }) && [host->openURL isEqual:@"http://unit.invalid/again"], @"%@", host->openURL);
    quiet(host, view);
}

void wk_page_asks_to_close(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>word</body>");
    value(view, @"window.close(); ''");
    CHECK(waitFor(^BOOL { return [host count:@"wantsToClose"] > 0; }), @"%@", host->events);
    letPass(0.2);
    CHECK([host count:@"wantsToClose"] == 1 && ![view closed], @"%@", host->events);   // the host decides
    [view close];
}

// A delegate may leave out what is @optional, and an engine that can't ask about the menu never does
void wk_optional_left_out(void) {
    for (Class kind in @[[Host class], [PlainHost class]]) {
        Host *host = [[kind new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        load(host, view, @"a", @"<body>word</body>");
        value(view, @"document.body.dispatchEvent(new MouseEvent('contextmenu', {bubbles: true})); window.close(); ''");
        letPass(0.3);
        CHECK([host count:@"menu"] == 0 && [value(view, @"document.body.innerText") isEqual:@"word"], @"%@", host->events);
        [view close];
    }
}

#pragma mark - Loads and places

static NSArray *endsOf(NSInteger number, NSArray *loads) {
    return [loads filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *event, NSDictionary *bindings) {
        return ([event hasPrefix:@"finish "] || [event hasPrefix:@"fail "] || [event hasPrefix:@"inPage "])
            && [event hasSuffix:[NSString stringWithFormat:@" %ld", (long)number]];
    }]];
}

// spec: electron/runtime/host/EHEngine.h -- each load with a number ends with one event of that number, on a later turn, unless
//       the view closes first
void wk_every_load_ends(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    int listening;
    NSString *silent = silentURL(&listening), *page = served(@"page");
    __block NSInteger number = 100;
    void (^ends)(NSString *, NSString *, void (^)(void)) = ^(NSString *how, NSString *url, void (^then)(void)) {
        NSInteger mine = ++number;
        [host->loads removeAllObjects];
        [view loadURL:url number:mine];
        CHECK([endsOf(mine, host->loads) count] == 0, @"%@ ended inside the call", url);
        if (then) then();
        CHECK([endsOf(mine, host->loads) count] == 0, @"%@ ended inside a call: %@", url, host->events);
        CHECK(waitFor(^BOOL { return [endsOf(mine, host->loads) count] > 0; }), @"%@: %@", url, host->loads);
        letPass(0.2);
        CHECK([endsOf(mine, host->loads) isEqual:(@[[NSString stringWithFormat:@"%@ %ld", how, (long)mine]])], @"%@: %@", url, host->loads);
        CHECK([view eventLoadNumber] == 0);
    };
    void (^start)(void) = ^{ CHECK(waitFor(^BOOL { return [host->loads count] > 0; })); };
    ends(@"finish", page, nil);
    ends(@"inPage", [page stringByAppendingString:@"#a"], nil);
    ends(@"finish", [page stringByAppendingString:@"#a"], nil);   // the same place once more loads the page again
    ends(@"inPage", [page stringByAppendingString:@"#b"], nil);
    for (NSString *bad in @[@"", @"not an address", @"javascript:document.title='ran'", @"JavaScript:1", @"noscheme"]) {
        ends(@"fail", bad, nil);
        CHECK([host->failedURL isEqual:bad] && [host->failure code] == ([[bad lowercaseString] hasPrefix:@"javascript:"] ? NSURLErrorCancelled : NSURLErrorBadURL), @"%@ %@", host->failedURL, host->failure);
    }
    ends(@"fail", nil, nil);
    CHECK([value(view, @"document.title") isEqual:@""]);
    ends(@"fail", nobodysURL(), nil);
    ends(@"fail", @"unknown-scheme://x/", nil);
    ends(@"fail", @"file:///no/such/file", nil);
    ends(@"fail", silent, ^{ [view stop]; });
    ends(@"fail", silent, ^{ start(); [view stop]; });
    ends(@"fail", silent, ^{ [view loadURL:page]; });
    ends(@"fail", silent, ^{ start(); [view loadURL:page]; });
    ends(@"fail", silent, ^{ [view reloadIgnoringCache:NO]; });
    ends(@"fail", silent, ^{ [view reloadInFreshPage]; });
    ends(@"fail", silent, ^{ begin(view, @"html", @"<body>html</body>"); });
    ends(@"fail", silent, ^{ CHECK([view goBack]); });
    host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) { decision(EHPolicyCancel); } copy];
    ends(@"fail", page, nil);
    __block void (^held)(EHPolicy) = nil;
    host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) { held = [decision copy]; } copy];
    ends(@"fail", page, ^{ CHECK(waitFor(^BOOL { return held != nil; })); [view stop]; });
    held(EHPolicyAllow);
    letPass(0.2);
    CHECK([endsOf(number, host->loads) count] == 1, @"%@", host->loads);
    // The view closes first: then there is no end
    host->onNavigate = nil;
    [host->loads removeAllObjects];
    [view loadURL:@"" number:900];
    [view loadURL:silent number:901];
    [view close];
    letPass(0.3);
    CHECK([host->loads count] == 0, @"%@", host->loads);
    close(listening);
}

// spec: EHEngine.h -- pageProcessGone: comes after the end of every load that had none yet, of one replaced just before too.
//       The process stays: WebKit's own call is made for it.
void wk_loads_end_before_gone(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    WKWebView *page = [[[view view] subviews] lastObject];
    int listening;
    NSString *silent = silentURL(&listening);
    show(host, view, served(@"page"));
    [view loadURL:silent number:1];
    CHECK(waitFor(^BOOL { return [host->loads containsObject:@"start 1"]; }), @"%@", host->loads);
    [view loadURL:@"not an address" number:2];
    [view loadURL:silent number:3];
    [host->loads removeAllObjects];
    [host->events removeAllObjects];
    [[page navigationDelegate] webViewWebContentProcessDidTerminate:page];
    CHECK([[host->events lastObject] isEqual:@"gone"] && [host count:@"gone"] == 1, @"%@", host->events);
    for (NSInteger number = 1; number <= 3; number++) CHECK([endsOf(number, host->loads) count] == 1, @"%ld: %@", (long)number, host->loads);
    CHECK([host->failure code] != NSURLErrorCancelled, @"%@", host->failure);   // number 3's
    NSArray *told = [[host->loads copy] autorelease];
    letPass(0.3);
    CHECK([host->loads isEqual:told] && [host count:@"gone"] == 1, @"%@ then %@", told, host->loads);
    [view close];
    close(listening);
}

// The WKNavigation of each request that the engine gives WebKit
static NSMutableArray *gNavigations;
static WKNavigation *(*gLoadRequest)(id, SEL, NSURLRequest *);
static WKNavigation *noteRequest(id self, SEL _cmd, NSURLRequest *request) {
    WKNavigation *navigation = gLoadRequest(self, _cmd, request);
    if (navigation) [gNavigations addObject:navigation];
    return navigation;
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- seen now and then on a busy machine, page only just shown: of two loads, the first to another
//           site, both allowed, WebKit started the first and dropped the second without a word. So the first must not be allowed
//           once it is replaced (or stopped), and if it had been and starts, the second is asked for again.
void wk_last_load_wins(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    WKWebView *page = [[[view view] subviews] lastObject];
    NSString *other = [gServer stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"localhost"];
    gNavigations = [NSMutableArray array];
    Method method = class_getInstanceMethod([WKWebView class], @selector(loadRequest:));
    gLoadRequest = (void *)method_setImplementation(method, (IMP)noteRequest);
    enum { AT_ONCE, SAME_ADDRESS, ONCE_ALLOWED, STARTS_ANYWAY, KINDS };
    for (int i = 0; i < 10 * KINDS; i++) {
        int kind = i % KINDS;
        NSString *shown = served([NSString stringWithFormat:@"page?%d", i]), *last = served([NSString stringWithFormat:@"page?last%d", i]);
        NSString *first = kind == SAME_ADDRESS ? last : [other stringByAppendingFormat:@"page?first%d", i];
        NSUInteger commits = [host count:@"commit"];
        [view loadURL:shown];
        CHECK(waitFor(^BOOL { return [host count:@"commit"] > commits; }), @"%d", i);   // no more: it is still finishing
        [host->loads removeAllObjects];
        [gNavigations removeAllObjects];
        __block int asked = 0;
        [host->onNavigate release];
        host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {
            decision(EHPolicyAllow);
            asked++;
            if (kind == ONCE_ALLOWED || kind == STARTS_ANYWAY) if (asked == 1) [from loadURL:last number:2 * i + 2];
            if (kind == STARTS_ANYWAY && asked == 2) [[page navigationDelegate] webView:page didStartProvisionalNavigation:gNavigations[0]];
        } copy];
        [view loadURL:first number:2 * i + 1];
        if (kind == AT_ONCE) [view loadURL:[other stringByAppendingFormat:@"page?between%d", i]];
        if (kind == AT_ONCE || kind == SAME_ADDRESS) [view loadURL:last number:2 * i + 2];
        CHECK(waitFor(^BOOL { return [endsOf(2 * i + 1, host->loads) count] && [endsOf(2 * i + 2, host->loads) count]; }), @"%d: %@", i, host->loads);
        NSArray *failed = @[[NSString stringWithFormat:@"fail %d", 2 * i + 1]], *finished = @[[NSString stringWithFormat:@"finish %d", 2 * i + 2]];
        CHECK([endsOf(2 * i + 1, host->loads) isEqual:failed] && [endsOf(2 * i + 2, host->loads) isEqual:finished], @"%d: %@", i, host->loads);
        NSString *start = [NSString stringWithFormat:@"start %d", 2 * i + 1];
        CHECK(![host->loads containsObject:start], @"%d: %@", i, host->loads);
        CHECK([[view currentURL] isEqual:last], @"%d: %@", i, [view currentURL]);
        CHECK(asked == (kind == AT_ONCE || kind == SAME_ADDRESS ? 1 : 2), @"%d: asked %d times", i, asked);
        CHECK([gNavigations count] == (kind == STARTS_ANYWAY || kind == AT_ONCE ? 3 : 2), @"%d: %lu requests", i, (unsigned long)[gNavigations count]);
        [host->onNavigate release]; host->onNavigate = nil;
        if (![[view currentURL] isEqual:last]) break;
    }
    // If the first is shown all the same, the second still has its end, and only one
    [host->loads removeAllObjects];
    [gNavigations removeAllObjects];
    __block int asked = 0;
    host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {
        decision(EHPolicyAllow);
        if (++asked == 1) [from loadURL:served(@"page?second") number:81];
        else if (asked == 2) [[page navigationDelegate] webView:page didCommitNavigation:gNavigations[0]];
    } copy];
    [view loadURL:[other stringByAppendingString:@"page?first"] number:80];
    CHECK(waitFor(^BOOL { return [endsOf(80, host->loads) count] && [endsOf(81, host->loads) count]; }), @"%@", host->loads);
    letPass(0.3);
    CHECK([endsOf(80, host->loads) isEqual:(@[@"fail 80"])] && [endsOf(81, host->loads) isEqual:@[@"fail 81"]], @"%@", host->loads);
    [host->onNavigate release];
    // One that was allowed, and that an address which can't be loaded replaced, isn't shown
    NSString *replaced = served(@"page?replaced");
    host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {
        decision(EHPolicyAllow);
        [from loadURL:@"javascript:1" number:86];
    } copy];
    NSUInteger commits = [host count:@"commit"];
    [view loadURL:replaced number:85];
    CHECK(waitFor(^BOOL { return [endsOf(85, host->loads) count] && [endsOf(86, host->loads) count]; }), @"%@", host->loads);
    letPass(0.3);
    CHECK([host count:@"commit"] == commits && ![[view currentURL] isEqual:replaced], @"%@ %@", [view currentURL], host->loads);
    [host->onNavigate release]; host->onNavigate = nil;
    // Nor does the refusal outlive the load: the page may go there itself
    NSString *stopped = served(@"page?stopped");
    [view loadURL:stopped number:90];
    [view stop];
    CHECK(waitFor(^BOOL { return [endsOf(90, host->loads) count] == 1; }), @"%@", host->loads);
    letPass(0.3);
    CHECK(![[view currentURL] isEqual:stopped]);
    [page evaluateJavaScript:[NSString stringWithFormat:@"location.href = '%@'", stopped] inFrame:nil
        inContentWorld:[WKContentWorld pageWorld] completionHandler:nil];
    CHECK(waitFor(^BOOL { return [host->finishedURL isEqual:stopped]; }), @"%@", host->events);
    method_setImplementation(method, (IMP)gLoadRequest);
    gNavigations = nil;
    [view close];
}

// What a load of an address tells beyond its number, and what of the view a page can see
void wk_redirect_title_agent(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    NSMutableArray *told = host->events;
    NSUInteger (^titles)(NSString *) = ^NSUInteger(NSString *title) { return [host count:[@"title " stringByAppendingString:title]]; };
    [view loadURL:served(@"redirect") number:1];
    CHECK([[view currentURL] isEqual:served(@"redirect")], @"%@", [view currentURL]);
    CHECK(waitFor(^BOOL { return [host count:@"finish"] > 0; }), @"%@", told);
    CHECK([told indexOfObject:@"redirect"] != NSNotFound && [told indexOfObject:@"redirect"] < [told indexOfObject:@"commit"], @"%@", told);
    CHECK([host->finishedURL isEqual:served(@"page")] && [[view currentURL] isEqual:served(@"page")], @"%@", host->finishedURL);
    load(host, view, @"titled", @"<title>one</title><body>x</body>");
    CHECK(waitFor(^BOOL { return titles(@"one") == 1; }), @"%@", told);
    value(view, @"document.title = 'two'");
    CHECK(waitFor(^BOOL { return titles(@"two") == 1; }), @"%@", told);
    load(host, view, @"untitled", @"<body>x</body>");
    letPass(0.1);
    CHECK([[told lastObject] isEqual:@"finish"] && titles(@"") == 0, @"a page without a title was told of: %@", told);
    [view setUserAgent:@"Unit/1.0"];
    CHECK([value(view, @"navigator.userAgent") isEqual:@"Unit/1.0"], @"%@", value(view, @"navigator.userAgent"));
    [view reloadInFreshPage];
    CHECK(waitFor(^BOOL { return [[view currentURL] hasSuffix:@"untitled"] && [value(view, @"document.body ? document.body.innerText : ''") isEqual:@"x"]; }));
    CHECK([value(view, @"navigator.userAgent") isEqual:@"Unit/1.0"], @"in a fresh page: %@", value(view, @"navigator.userAgent"));
    [view setUserAgent:nil];
    CHECK([value(view, @"navigator.userAgent") hasPrefix:@"Mozilla/"], @"%@", value(view, @"navigator.userAgent"));
    [view close];
}

// What WebKit tells no public delegate of
void wk_steps_in_the_page(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    __block NSUInteger steps = [host count:@"inPage"];
    NSUInteger commits = [host count:@"commit"];
    void (^step)(NSString *, NSString *) = ^(NSString *script, NSString *where) {
        value(view, script);
        CHECK(waitFor(^BOOL { return [host count:@"inPage"] == steps + 1; }), @"%@: %@", script, host->events);
        letPass(0.05);
        steps++;
        CHECK([host count:@"inPage"] == steps && [[view currentURL] isEqual:served(where)], @"%@: %@", script, [view currentURL]);
    };
    step(@"history.pushState(1, '', '/page?a'); ''", @"page?a");
    step(@"location.hash = 'b'; ''", @"page?a#b");
    step(@"history.replaceState(1, '', '/page?c'); ''", @"page?c");
    step(@"history.back(); ''", @"page?a");
    CHECK([view canGoForward] && [view goForward]);
    CHECK(waitFor(^BOOL { return [host count:@"inPage"] == steps + 1; }) && [[view historyURL] isEqual:served(@"page?c")], @"%@", [view historyURL]);
    CHECK([host count:@"commit"] == commits && [host count:@"start"] == 1, @"%@", host->events);
    [view close];
}

// The page's process, secrets and history list go; the view, its zoom and what it shows stay
void wk_fresh_page(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    NSView *itself = [view view];
    show(host, view, served(@"page?1"));
    show(host, view, served(@"page?2"));
    [view setZoomFactor:1.5];
    __block NSUInteger finished = [host count:@"finish"];
    [view reloadInFreshPage];
    CHECK([[view currentURL] isEqual:served(@"page?2")], @"%@", [view currentURL]);
    CHECK(waitFor(^BOOL { return [host count:@"finish"] > finished; }), @"%@", host->events);
    CHECK([view view] == itself && [[itself subviews] count] == 1 && [view zoomFactor] == 1.5);
    CHECK([value(view, @"innerWidth") isEqual:@"200"], @"%@", value(view, @"innerWidth"));
    CHECK([view canGoBack] && ![view canGoForward] && [view goBack]);
    CHECK(waitFor(^BOOL { return [[view currentURL] isEqual:served(@"page?1")]; }), @"%@", [view currentURL]);
    // Content that no address gives
    load(host, view, @"made", @"<body>made</body>");
    finished = [host count:@"finish"];
    [view reloadInFreshPage];
    CHECK(waitFor(^BOOL { return [host count:@"finish"] > finished; }), @"%@", host->events);
    CHECK([value(view, @"location.href + document.body.innerText") isEqual:[kBase stringByAppendingString:@"mademade"]], @"%@",
          value(view, @"location.href + document.body.innerText"));
    [view close];
}

void wk_download_decided_late(void) {
    Fetcher *fetcher = fetcherTo(@"late.bin");
    fetcher->holds = YES;
    fetch(@"whole.bin", fetcher);
    CHECK(waitFor(^BOOL { return fetcher->later != nil; }), @"%@", fetcher->events);
    letPass(0.3);
    CHECK(![fetcher ended] && !fileAt(fetcher->path), @"%@", fetcher->events);
    if (!fetcher->later) return;
    fetcher->later(fetcher->path, NO);
    fetcher->later(nil, NO);
    CHECK(waitFor(^BOOL { return [fetcher ended]; }) && [fileAt(fetcher->path) isEqual:wholeFile()], @"%@ %@", fetcher->events,
          fetcher->failure);
}

void wk_download_resumed(void) {
    Fetcher *fetcher = fetcherTo(@"dated.bin");
    id<EHEngineDownload> download = fetch(@"dated.bin", fetcher);
    CHECK(waitFor(^BOOL { return [fileAt(fetcher->path) length] > 0; }), @"%@", fetcher->events);
    __block NSData *offered = nil;
    __block int times = 0;
    [download cancelWithResumeData:^(NSData *data) { times++; offered = [data retain]; }];
    CHECK(waitFor(^BOOL { return times > 0; }) && offered, @"nothing to resume from");
    if (!offered) return;
    NSUInteger had = [fileAt(fetcher->path) length];
    Fetcher *rest = fetcherTo(@"elsewhere.bin");   // where it would go if it were asked
    [[[gEngine dataStoreForPartition:nil] resumeDownload:offered path:fetcher->path] setDelegate:rest];
    CHECK(waitFor(^BOOL { return [rest ended]; }), @"%@", rest->events);
    CHECK([fileAt(fetcher->path) isEqual:wholeFile()] && !fileAt(rest->path) && ![rest->events containsObject:@"decide"], @"%@ %@",
          rest->events, rest->failure);
    CHECK(rest->bytes <= [wholeFile() length] - had, @"%llu, had %lu", rest->bytes, (unsigned long)had);   // not all of it again
    [offered release];
}
