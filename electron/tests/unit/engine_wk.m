// The cases for WKWebView only. Those at the top need no engine of ours: they measure what the engine is built on.
#import "engine_host.h"
#import "wk_scripts.h"
#include <arpa/inet.h>
#include <libproc.h>
#include <unistd.h>
#include <pwd.h>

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
// Only the disposable run C guest may open an identified store.
static BOOL disposableGuest(void) {
    const char *guest = getenv("RECAULK_DISPOSABLE_GUEST");
    const char *asked = getenv("RECAULK_ELECTRON_PROBES");
    return guest && !strcmp(guest, "1") && asked && !strcmp(asked, "true") &&
        access("/usr/local/sbin/guest-macosx-shutdown", X_OK) == 0;
}
static void needsKeptStore(void (*use)(void)) {
    if (!disposableGuest()) {
        gNotRun = "a store in memory keeps no cache";
        return;
    }
    NSError *error = nil;
    EHWKEngine *kept = [EHWKEngine engineWithBundleIdentifier:@"dev.mavergreen.recaulk.probe.cache"
                                                    scripts:wkScripts() error:&error];
    CHECK(kept != nil, @"%@", error);
    if (!kept) return;
    [kept setRunsWithoutReceipt:YES];
    [[kept setup] setVersions:[[(EHWKEngine *)gEngine setup] versions]];
    [[kept setup] setSystemVersion:[[(EHWKEngine *)gEngine setup] systemVersion]];
    id<EHEngine> previous = gEngine;
    @try { gEngine = kept; use(); }
    @finally { gEngine = previous; }
}
static void useAsItIs(void (*use)(void)) { use(); }   // its store is in memory, and no one else's
const EHForms kWKForms = {.withCookies = useAsItIs, .withCache = needsKeptStore, .textOf = textOf, .resultOf = resultOf, .push = pushed, .reply = replied, .attributed = YES};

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
    BOOL ran = turn(60, ^BOOL { return timer() && [watcher count:@"finish"]; });
    __block NSImage *image = nil;
    __block int times = 0;
    [view takeSnapshotWithConfiguration:nil completionHandler:^(NSImage *given, NSError *error) {
        times++;
        image = [given retain];
        if (error) printf("  snapshot: %s\n", [[error description] UTF8String]);
    }];
    turn(60, ^BOOL { return times > 0; });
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
//           once it is replaced (or stopped), and the second waits until WebKit is done with it.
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
        // The one between is never asked for. A start of the first may have the second asked for once more
        CHECK([gNavigations count] == 2 || (kind == STARTS_ANYWAY && [gNavigations count] == 3), @"%d: %lu requests", i, (unsigned long)[gNavigations count]);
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
    CHECK([endsOf(80, host->loads) isEqual:(@[@"fail 80"])] && [endsOf(81, host->loads) isEqual:@[@"finish 81"]], @"%@", host->loads);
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
    CHECK([[view currentURL] isEqual:served(@"page?2")] && [[view historyURL] isEqual:served(@"page?1")], @"before it is shown: %@", [view currentURL]);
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

#pragma mark - Stores, cookies and schemes

static void checkPartitions(void) {
    id<EHEngineDataStore> usual = [gEngine dataStoreForPartition:nil];
    for (NSString *name in @[@"", @"persist:"]) CHECK([gEngine dataStoreForPartition:name] == usual, @"%@", name);
    // The genuine stores fixture found separate sessions backed by the same cookie store for case variants.
    EHWKStore *lower = (EHWKStore *)[gEngine dataStoreForPartition:@"persist:main"];
    EHWKStore *upper = (EHWKStore *)[gEngine dataStoreForPartition:@"persist:Main"];
    CHECK(lower && upper && lower != upper && [lower native] && [lower native] == [upper native]);
    CHECK([upper registerScheme:@"mine" privileges:nil] && ![lower handlesScheme:@"mine"]);
    [upper unregisterScheme:@"mine"];
    CHECK([lower native] != [(EHWKStore *)usual native]);
    CHECK(![gEngine dataStoreForPartition:@"persist:bad\0name"]);
    NSMutableArray *stores = [NSMutableArray arrayWithObject:usual];
    for (NSString *name in @[@"persist:main", @"persist:Main", @"persist: ", @"main", @"Main", @"Persist:main", @"\u00e9", @"e\u0301"]) {
        id<EHEngineDataStore> store = [gEngine dataStoreForPartition:name];
        CHECK(store && [gEngine dataStoreForPartition:[NSMutableString stringWithString:name]] == store, @"%@", name);
        CHECK(store && [stores indexOfObjectIdenticalTo:store] == NSNotFound, @"%@ shares a store", name);
        if (store) [stores addObject:store];
    }
    for (NSArray *names in @[@[@"main", @"Main"], @[@"persist:main", @"persist:other"]]) {
        // What one keeps, and the schemes that it takes, no other has
        id<EHEngineDataStore> one = [gEngine dataStoreForPartition:names[0]], other = [gEngine dataStoreForPartition:names[1]];
        CHECK(one && other && one != other);
        if (!one || !other || one == other) continue;
        CHECK([one registerScheme:@"apart" privileges:nil] && ![other handlesScheme:@"apart"] && ![usual handlesScheme:@"apart"]);
        [one unregisterScheme:@"apart"];
        for (int first = 1; first >= 0; first--) {
            Host *host = [[Host new] autorelease];
            EHViewConfiguration *configuration = [[[EHViewConfiguration alloc] init] autorelease];
            [configuration setViewId:first + 1];
            [configuration setDelegate:host];
            [configuration setDataStore:first ? one : other];
            [configuration setWebPreferences:@{@"partition": names[first ? 0 : 1]}];
            id<EHEngineView> view = [gEngine createViewWithConfiguration:configuration];
            show(host, view, served(@"page"));
            if (first) value(view, @"localStorage.setItem('kept', 'yes'); document.cookie = 'kept=yes'; ''");
            CHECK([value(view, @"localStorage.getItem('kept') + ' ' + document.cookie") isEqual:first ? @"yes kept=yes" : @"null "], @"%d: %@", first,
                  value(view, @"localStorage.getItem('kept') + ' ' + document.cookie"));
            [view close];
        }
    }
}

void wk_partitions(void) {
    checkPartitions();
    if (disposableGuest()) needsKeptStore(checkPartitions);
}

// Run C, separate launches under one guest account and one bundle identifier. The server and the scratch
// directory outlive all the launches. The caller keeps a second process alive while the peer opens both stores.
static NSDictionary *partitionReading(EHWKEngine *engine, NSString *name, NSString *tag) {
    NSString *partition = [name isEqual:@"default"] ? @"" : [@"persist:" stringByAppendingString:name];
    id<EHEngineDataStore> store = [engine dataStoreForPartition:partition];
    if (!store) return @{};
    Host *host = [[Host new] autorelease];
    EHViewConfiguration *configuration = [[[EHViewConfiguration alloc] init] autorelease];
    [configuration setDelegate:host];
    [configuration setViewId:1];
    [configuration setWebPreferences:@{@"partition": partition}];
    [configuration setDataStore:store];
    id<EHEngineView> view = [engine createViewWithConfiguration:configuration];
    if (!view) return @{};
    show(host, view, served(@"store.html"));
    // All tags are literals below. Judge the subsequent read, even when the write itself reported success.
    if (tag) value(view, [NSString stringWithFormat:@"write('%@').then(() => 'done')", tag]);
    NSString *text = value(view, @"read().then(x => JSON.stringify(x))");
    [view close];
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    id record = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    return [record isKindOfClass:[NSDictionary class]] ? record : @{};
}

static NSDictionary *readPartitions(EHWKEngine *engine) {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (NSString *name in @[@"default", @"one", @"ONE", @"two"])
        all[name] = partitionReading(engine, name, nil);
    return all;
}

int storagePhase(NSString *phase);
int storagePhase(NSString *phase) {
    struct passwd *account = getpwuid(getuid());
    if (!disposableGuest() || !account || strcmp(account->pw_name, "freshprobe")) return 71;
    NSError *error = nil;
    EHWKEngine *engine = [EHWKEngine engineWithBundleIdentifier:@"dev.mavergreen.recaulk.probe.partitions"
                                                       scripts:wkScripts() error:&error];
    if (!engine) { NSLog(@"named stores: %@", error); return 2; }
    [engine setRunsWithoutReceipt:YES];
    [[engine setup] setVersions:[[(EHWKEngine *)gEngine setup] versions]];
    [[engine setup] setSystemVersion:[[(EHWKEngine *)gEngine setup] systemVersion]];
    NSDictionary *result;
    if ([phase isEqual:@"seed"]) {
        NSDictionary *before = readPartitions(engine);
        partitionReading(engine, @"default", @"default");
        partitionReading(engine, @"one", @"first");
        partitionReading(engine, @"two", @"second");
        result = @{@"before": before, @"written": readPartitions(engine)};
    } else if ([phase isEqual:@"hold"] || [phase isEqual:@"peer"]) {
        BOOL hold = [phase isEqual:@"hold"];
        NSString *name = hold ? @"one" : @"two";
        NSDictionary *before = partitionReading(engine, name, nil);
        if (hold) {
            if (![@"ready" writeToFile:[gDirectory stringByAppendingPathComponent:@"ready"] atomically:YES
                               encoding:NSUTF8StringEncoding error:NULL]) return 2;
            NSString *resume = [gDirectory stringByAppendingPathComponent:@"resume"];
            for (int n = 0; ![[NSFileManager defaultManager] fileExistsAtPath:resume]; n++) {
                if (n == 350) return 2;
                letPass(0.2);
            }
        }
        NSMutableDictionary *both = [NSMutableDictionary dictionaryWithObject:before forKey:@"before"];
        if (!hold) both[@"shared"] = partitionReading(engine, @"one", nil);
        both[@"written"] = partitionReading(engine, name, hold ? @"changed-one" : @"changed-two");
        result = both;
    } else if ([phase isEqual:@"clear"]) {
        NSDictionary *before = readPartitions(engine);
        __block BOOL cleared = NO;
        [[engine dataStoreForPartition:@"persist:ONE"] clearData:nil origin:nil completion:^{ cleared = YES; }];
        if (!waitFor(^BOOL { return cleared; })) return 2;
        result = @{@"before": before, @"cleared": readPartitions(engine)};
    } else if ([phase isEqual:@"again"]) result = readPartitions(engine);
    else return 2;
    if (![phase isEqual:@"again"]) letPass(7);  // same allowance as P1
    if (gFailures || gNotRun || [[NSApp windows] count]) return 2;
    NSData *data = [NSJSONSerialization dataWithJSONObject:result options:0 error:NULL];
    return [data writeToFile:[gDirectory stringByAppendingPathComponent:phase] atomically:YES] ? 0 : 2;
}

static NSArray *cookiesOf(id<EHEngineDataStore> store, NSDictionary *filter) {   // "name=value", in order
    __block NSArray *found = nil;
    [store cookiesMatching:filter completion:^(NSArray *cookies) { found = [cookies retain]; }];
    CHECK(waitFor(^BOOL { return found != nil; }));
    NSMutableArray *said = [NSMutableArray array];
    for (NSDictionary *cookie in [found autorelease]) [said addObject:[NSString stringWithFormat:@"%@=%@", cookie[@"name"], cookie[@"value"]]];
    return [said sortedArrayUsingSelector:@selector(compare:)];
}
static void putCookies(id<EHEngineDataStore> store, NSArray *all) {   // asked for in one turn
    __block NSUInteger done = 0;
    for (NSDictionary *each in all) [store setCookie:each completion:^(NSString *error) { done++; CHECK(!error, @"%@", error); }];
    CHECK(waitFor(^BOOL { return done == [all count]; }));
}

// What cookies tell the app, in memory sessions: genuine Electron 28.3.3 and 44.12.2 (run 51949593053, stores; 52016099374, app-cookies and
// page-cookies); EHEngine.h setCookieObserver: has the causes. One that expires by itself wasn't asked: "expired" is by reading.
void wk_cookies(void) {
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:@"cookies"];
    NSMutableArray *told = [NSMutableArray array];
    void (^hear)(NSDictionary *) = ^(NSDictionary *change) {
        [told addObject:[NSString stringWithFormat:@"%@%@=%@ %@", [change[@"removed"] boolValue] ? @"-" : @"+", change[@"cookie"][@"name"], change[@"cookie"][@"value"], change[@"cause"]]];
    };
    void (^expect)(NSString *, NSArray *) = ^(NSString *what, NSArray *wanted) {   // in this order, and no more
        CHECK(waitFor(^BOOL { return [told count] >= [wanted count]; }), @"%@: %@", what, told);
        letPass(0.3);
        CHECK([told isEqual:wanted], @"%@: %@", what, told);
        [told removeAllObjects];
    };
    NSString *site = @"http://a.unit.invalid/";
    NSDictionary *(^of)(NSString *, NSString *) = ^NSDictionary *(NSString *name, NSString *text) { return @{@"url": site, @"name": name, @"value": text}; };
    __block int removed = 0;
    void (^removeIt)(NSString *) = ^(NSString *name) { [store removeCookieNamed:name url:site completion:^{ removed++; }]; };
    putCookies(store, @[of(@"before", @"0")]);
    [store setCookieObserver:hear];
    expect(@"what was there already", @[]);
    // Both spellings see the same changes, in order, even when a removal races the next set.
    id<EHEngineDataStore> first = [gEngine dataStoreForPartition:@"persist:Jar"];
    id<EHEngineDataStore> second = [gEngine dataStoreForPartition:@"persist:jar"];
    NSMutableArray *copy = [NSMutableArray array];
    [first setCookieObserver:^(NSDictionary *change) { [copy addObject:change]; }];
    [second setCookieObserver:hear];
    putCookies(first, @[of(@"shared", @"1")]);
    [second removeCookieNamed:@"shared" url:site completion:^{}];
    [first setCookie:of(@"shared", @"2") completion:^(NSString *error) { CHECK(!error); }];
    CHECK([cookiesOf(second, @{}) isEqual:@[@"shared=2"]]);
    expect(@"case aliases", @[@"+shared=1 explicit", @"-shared=1 explicit", @"+shared=2 explicit"]);
    CHECK([copy count] == 3);
    [first setCookieObserver:nil];
    __block BOOL aliasCleared = NO;
    [second clearData:@[@"cookies"] origin:nil completion:^{ aliasCleared = YES; }];
    CHECK(waitFor(^BOOL { return aliasCleared; }) && ![cookiesOf(first, @{}) count]);
    expect(@"clear an alias", @[@"-shared=2 explicit"]);
    CHECK([copy count] == 3);
    [second setCookieObserver:nil];
    // Changes in one turn: WebKit says once that something has changed
    putCookies(store, @[of(@"one", @"1"), of(@"before", @"2")]);
    expect(@"two", @[@"+one=1 explicit", @"-before=0 overwrite", @"+before=2 explicit"]);
    putCookies(store, @[of(@"twice", @"1"), of(@"twice", @"2")]);
    expect(@"one twice", @[@"+twice=1 explicit", @"-twice=1 overwrite", @"+twice=2 explicit"]);
    putCookies(store, @[of(@"twice", @"2")]);
    expect(@"as it was", @[@"-twice=2 overwrite", @"+twice=2 unchanged"]);
    putCookies(store, @[@{@"url": site, @"name": @"twice", @"value": @"2", @"expirationDate": @([[NSDate date] timeIntervalSince1970] + 9999)}]);
    expect(@"another end", @[@"-twice=2 overwrite", @"+twice=2 unchanged-value"]);
    [store setCookie:of(@"short", @"1") completion:^(NSString *error) {}];
    removeIt(@"short");
    expect(@"set and removed", @[@"+short=1 explicit", @"-short=1 explicit"]);
    removeIt(@"twice");
    [store setCookie:of(@"twice", @"3") completion:^(NSString *error) {}];
    CHECK([cookiesOf(store, @{@"name": @"twice"}) isEqual:@[@"twice=3"]], @"the set came after the removal");
    expect(@"removed and set", @[@"-twice=2 explicit", @"+twice=3 explicit"]);
    removeIt(@"twice");
    removeIt(@"nobody");
    expect(@"removed", @[@"-twice=3 explicit"]);
    CHECK(removed == 4, @"%d", removed);
    putCookies(store, @[@{@"url": site, @"name": @"over", @"value": @"1", @"expirationDate": @1}]);
    expect(@"one that has ended", @[]);
    NSDictionary *(^ended)(NSString *, NSString *) = ^(NSString *name, NSString *text) { return @{@"url": site, @"name": name, @"value": text, @"expirationDate": @1}; };
    putCookies(store, @[of(@"over", @"1"), ended(@"over", @"2")]);
    expect(@"ended by the app", @[@"+over=1 explicit", @"-over=1 expired-overwrite"]);
    // One whose time comes by itself. WebKit doesn't say so: it is found at the next change
    putCookies(store, @[@{@"url": site, @"name": @"brief", @"value": @"1", @"expirationDate": @([[NSDate date] timeIntervalSince1970] + 1.5)}]);
    expect(@"brief", @[@"+brief=1 explicit"]);
    CHECK(waitFor(^BOOL { return ![cookiesOf(store, @{@"name": @"brief"}) count]; }));   // its time may be kept in whole seconds
    putCookies(store, @[of(@"over", @"1")]);
    expect(@"ended by itself", @[@"-brief=1 expired", @"+over=1 explicit"]);
    // The app's set can't replace what a page can't see, unless it says so itself; nor can one that has ended
    __block int refused = 0;
    NSDictionary *hidden = @{@"url": site, @"name": @"secret", @"value": @"1", @"httpOnly": @YES};
    putCookies(store, @[hidden]);
    for (NSDictionary *each in @[of(@"secret", @"2"), ended(@"secret", @"2"), @{@"url": site, @"name": @"secret", @"value": @"1", @"httpOnly": @NO}])
        [store setCookie:each completion:^(NSString *error) { if ([error isEqual:@"The cookie would have overwritten an HttpOnly cookie, and was not allowed to do so"]) refused++; }];
    [store setCookie:@{@"url": site, @"name": @"secret", @"value": @"9", @"path": @"/else"} completion:^(NSString *error) { CHECK(!error, @"another cookie: %@", error); }];
    putCookies(store, @[@{@"url": site, @"name": @"secret", @"value": @"3", @"httpOnly": @YES}]);
    CHECK(refused == 3, @"%d", refused);
    expect(@"behind httpOnly", @[@"+secret=1 explicit", @"+secret=9 explicit", @"-secret=1 overwrite", @"+secret=3 explicit"]);
    // clearData is a command too
    __block int cleared = 0;
    [store clearData:@[@"cookies"] origin:@"http://b.unit.invalid" completion:^{ cleared++; }];
    [store clearData:@[@"cookies"] origin:site completion:^{ cleared++; }];
    CHECK(waitFor(^BOOL { return cleared == 2; }));
    letPass(0.3);
    CHECK([told count] == 5 && [[told filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH '-' AND SELF ENDSWITH ' explicit'"]] count] == 5, @"%@", told);
    [told removeAllObjects];
    putCookies(store, @[of(@"one", @"1"), of(@"before", @"2")]);
    expect(@"again", @[@"+one=1 explicit", @"+before=2 explicit"]);
    [store clearData:@[@"cookies"] origin:nil completion:^{ cleared++; }];
    CHECK(waitFor(^BOOL { return cleared == 3; }));
    letPass(0.3);
    CHECK([[told sortedArrayUsingSelector:@selector(compare:)] isEqual:(@[@"-before=2 explicit", @"-one=1 explicit"])], @"%@", told);
    [told removeAllObjects];
    putCookies(store, @[of(@"one", @"1"), of(@"before", @"2")]);
    letPass(0.3);
    [told removeAllObjects];
    // Those that a page sets
    Host *host = [[Host new] autorelease];
    EHViewConfiguration *configuration = [[[EHViewConfiguration alloc] init] autorelease];
    [configuration setViewId:1];
    [configuration setDelegate:host];
    [configuration setDataStore:store];
    id<EHEngineView> view = [gEngine createViewWithConfiguration:configuration];
    show(host, view, served(@"page"));
    value(view, @"document.cookie = 'page=1'; ''");
    expect(@"a page's", @[@"+page=1 explicit"]);
    value(view, @"document.cookie = 'page=2'; ''");
    expect(@"a page's, changed", @[@"-page=1 overwrite", @"+page=2 explicit"]);
    value(view, @"document.cookie = 'page=2; max-age=0'; ''");
    expect(@"a page's, ended", @[@"-page=2 expired-overwrite"]);
    // One of each at about the same time: each once, in whichever order
    value(view, @"document.cookie = 'page=1'; ''");
    putCookies(store, @[of(@"mine", @"1")]);
    CHECK(waitFor(^BOOL { return [told count] >= 2; }), @"%@", told);
    letPass(0.3);
    CHECK([[told sortedArrayUsingSelector:@selector(compare:)] isEqual:(@[@"+mine=1 explicit", @"+page=1 explicit"])], @"%@", told);
    // ... many times, while the page goes on: WebKit's news of either mustn't be told before the command's own, and again by it
    [told removeAllObjects];
    value(view, @"window.n = 0; window.ticks = setInterval(() => { document.cookie = 'tick=' + ++n; }, 3); ''");
    NSMutableArray *mine = [NSMutableArray array];
    for (int i = 2; i < 80; i++) {
        putCookies(store, @[of(@"mine", [NSString stringWithFormat:@"%d", i])]);
        letPass((i % 5) * 0.002);
        [mine addObject:[NSString stringWithFormat:@"-mine=%d overwrite", i - 1]];
        [mine addObject:[NSString stringWithFormat:@"+mine=%d explicit", i]];
    }
    value(view, @"clearInterval(ticks); document.cookie = 'tick=0; max-age=0'; ''");
    letPass(0.3);
    CHECK([told count] > [mine count], @"the page's were told as well");
    CHECK([[told filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF CONTAINS 'mine='"]] isEqual:mine], @"%@", told);
    putCookies(store, @[of(@"mine", @"1")]);
    // ... and one of the app's that a page's script can't read
    putCookies(store, @[@{@"url": served(@""), @"name": @"hidden", @"value": @"1", @"httpOnly": @YES}, @{@"url": served(@""), @"name": @"seen", @"value": @"1"}]);
    CHECK([value(view, @"document.cookie.split('; ').sort().join()") isEqual:@"page=1,seen=1"], @"%@", value(view, @"document.cookie"));
    [view close];
    // A reading that was asked for before the observer changed says nothing to the new one, and isn't what it starts from
    letPass(0.3);
    [told removeAllObjects];
    [store setCookieObserver:hear];
    [store setCookieObserver:nil];
    putCookies(store, @[of(@"mine", @"2")]);
    [store setCookieObserver:hear];
    expect(@"observed anew", @[]);
    [store setCookieObserver:nil];
    [store setCookieObserver:hear];
    [store setCookieObserver:nil];
    [store setCookie:of(@"mine", @"3") completion:^(NSString *error) {}];
    [store setCookieObserver:hear];
    expect(@"observed anew, in one turn", @[]);
    [store setCookieObserver:nil];
    [store setCookieObserver:hear];
    putCookies(store, @[of(@"mine", @"4")]);
    expect(@"set as soon as it is observed", @[@"-mine=3 overwrite", @"+mine=4 explicit"]);
    [store setCookieObserver:nil];
    for (NSString *name in @[@"mine", @"over"]) removeIt(name);
    CHECK(waitFor(^BOOL { return removed == 6; }));
    letPass(0.3);
    NSDate *soon = [NSDate dateWithTimeIntervalSinceNow:1.2];
    putCookies(store, @[
        @{@"url": site, @"name": @"soon", @"value": @"1", @"expirationDate": @([soon timeIntervalSince1970])},
        @{@"url": @"https://a.unit.invalid/", @"name": @"safe", @"value": @"1", @"secure": @YES},
        @{@"url": site, @"name": @"deep", @"value": @"1", @"path": @"/deep"},
        @{@"url": site, @"name": @"wide", @"value": @"1", @"domain": @"unit.invalid"}]);
    CHECK([told count] == 0, @"after it stopped: %@", told);
    CHECK([cookiesOf(store, @{@"url": site}) isEqual:(@[@"before=2", @"one=1", @"soon=1", @"wide=1"])], @"%@", cookiesOf(store, @{@"url": site}));
    CHECK([cookiesOf(store, @{@"url": @"https://A.unit.invalid/deep/x"}) isEqual:(@[@"before=2", @"deep=1", @"one=1", @"safe=1", @"soon=1", @"wide=1"])]);
    CHECK([cookiesOf(store, @{@"url": @"http://a.unit.invalid/deeper", @"name": @"deep"}) count] == 0, @"/deep isn't /deeper");
    CHECK([cookiesOf(store, @{@"url": @"http://b.unit.invalid/"}) isEqual:@[@"wide=1"]], @"%@", cookiesOf(store, @{@"url": @"http://b.unit.invalid/"}));
    for (NSString *none in @[@"http://unit.invalid.other/", @"http://xunit.invalid/", @"not an address"]) CHECK([cookiesOf(store, @{@"url": none}) count] == 0, @"%@", none);
    CHECK(waitFor(^BOOL { return [soon timeIntervalSinceNow] < -1.1; }));
    CHECK([cookiesOf(store, @{@"name": @"soon"}) count] == 0, @"it has expired");
}

static NSDictionary *asked(Owner *owner, NSUInteger number) {   // the request with this number, from 0
    NSDictionary *(^get)(void) = ^NSDictionary * {
        @synchronized (owner) { return [owner->schemeRequests count] > number ? [[owner->schemeRequests[number] retain] autorelease] : nil; }
    };
    CHECK(waitFor(^BOOL { return get() != nil; }), @"request %lu", (unsigned long)number);
    return get();
}
static NSString *based(NSString *text) { return [[text dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0]; }

void wk_schemes(void) {
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    for (NSString *name in @[@"http", @"HTTPS", @"file", @"about", @"data", @"blob", @"javascript", @"ws", @"", @"a b", @"1a", @"\u00e9", @"a:"])
        CHECK(![store registerScheme:name privileges:nil] && ![store handlesScheme:name], @"%@", name);
    CHECK(![store registerScheme:nil privileges:nil]);
    CHECK(![store registerScheme:@"unit" privileges:[NSSet setWithObject:@"standard"]] && ![store handlesScheme:@"unit"], @"a privilege that isn't given");
    NSSet *withSW = [NSSet setWithObjects:@"allowServiceWorkers", @"corsEnabled", @"secure", @"standard", @"supportFetchAPI", nil];
    CHECK(![store registerScheme:@"unit" privileges:withSW] && ![store handlesScheme:@"unit"], @"AWK-20 serviceWorker.register rejected on custom schemes");
    NSSet *withCSP = [NSSet setWithObjects:@"bypassCSP", @"corsEnabled", @"secure", @"standard", @"supportFetchAPI", nil];
    CHECK(![store registerScheme:@"unit" privileges:withCSP] && ![store handlesScheme:@"unit"], @"unmeasured bypassCSP rejected");
    NSSet *wkDefault = [NSSet setWithObjects:@"corsEnabled", @"secure", @"standard", @"supportFetchAPI", nil];
    CHECK([store registerScheme:@"awk" privileges:wkDefault] && [store handlesScheme:@"awk"], @"AWK-19 exact default bundle");
    [store unregisterScheme:@"awk"];
    CHECK([store registerScheme:@"a+b-c.d" privileges:nil] && [store registerScheme:@"unit" privileges:nil]);
    CHECK(![store registerScheme:@"Unit" privileges:nil] && [store handlesScheme:@"UNIT"], @"twice");
    [store unregisterScheme:@"UNIT"];
    CHECK(![store handlesScheme:@"unit"] && [store registerScheme:@"unit" privileges:nil], @"again, once it was given up");
    [store unregisterScheme:@"unit"];
    [store unregisterScheme:@"a+b-c.d"];
    [store unregisterScheme:nil];
}

// Each session's schemes are its own: a request names its store, and in another store the scheme is as one that nobody has
void wk_schemes_by_store(void) {
    Owner *owner = [[Owner new] autorelease];
    [gEngine setDelegate:owner];
    NSArray *names = @[@"", @"schemes", @"Schemes"];
    NSMutableArray *hosts = [NSMutableArray array], *views = [NSMutableArray array];
    for (NSString *name in names) {
        id<EHEngineDataStore> store = [gEngine dataStoreForPartition:name];
        if ([name length] == 0 || [name isEqual:@"schemes"]) CHECK([store registerScheme:@"kept" privileges:nil]);
        CHECK([store handlesScheme:@"kept"] == ![name isEqual:@"Schemes"]);
        EHViewConfiguration *configuration = [[[EHViewConfiguration alloc] init] autorelease];
        [configuration setViewId:1 + [views count]];
        [hosts addObject:[[Host new] autorelease]];
        [configuration setDelegate:[hosts lastObject]];
        [configuration setDataStore:store];
        [views addObject:[gEngine createViewWithConfiguration:configuration]];
    }
    NSUInteger number = 0;
    for (int i = 0; i < 2; i++) {
        [views[i] loadURL:@"KEPT://host/a" number:7];
        CHECK([asked(owner, number)[@"partition"] isEqual:names[i]], @"%d: %@", i, asked(owner, number));
        [gEngine completeSchemeRequest:asked(owner, number++)[@"requestId"] with:@{@"data": based(@"<body>kept")}];
        Host *host = hosts[i];
        CHECK(waitFor(^BOOL { return [host->loads isEqual:@[@"start 7", @"commit 0", @"finish 7"]]; }), @"%d: %@", i, host->loads);
    }
    // As a scheme that nobody has ever taken: a load and a fetch. Then the same where it was given up
    NSString *(^tried)(NSUInteger, NSString *) = ^NSString *(NSUInteger which, NSString *scheme) {
        Host *host = hosts[which];
        id<EHEngineView> view = views[which];
        show(host, view, served(@"page"));
        NSString *fetched = value(view, [NSString stringWithFormat:@"fetch('%@://host/a').then(() => 'fetched', (e) => e.name)", scheme]);
        [host->loads removeAllObjects];
        [view loadURL:[scheme stringByAppendingString:@"://host/a"] number:8];
        CHECK(waitFor(^BOOL { return [[host->loads lastObject] isEqual:@"fail 8"]; }), @"%@", host->loads);
        return [NSString stringWithFormat:@"%@, %@, %@ %ld, at %@", fetched, [host->loads componentsJoinedByString:@" "], [host->failure domain], (long)[host->failure code], [view currentURL]];
    };
    NSString *nobodys = tried(2, @"nobodys"), *anothers = tried(2, @"kept");
    printf("  a scheme that nobody has: %s\n", [nobodys UTF8String]);
    CHECK([anothers isEqual:nobodys], @"%@", anothers);
    [[gEngine dataStoreForPartition:nil] unregisterScheme:@"kept"];
    NSString *given = tried(0, @"kept");
    CHECK([given isEqual:nobodys], @"%@", given);
    CHECK([owner->schemeRequests count] == number, @"%@", owner->schemeRequests);
    [views[1] loadURL:@"kept://host/b"];
    CHECK([asked(owner, number)[@"partition"] isEqual:@"schemes"], @"still there");
    for (id<EHEngineView> view in views) [view close];
    [[gEngine dataStoreForPartition:@"schemes"] unregisterScheme:@"kept"];
    [gEngine setDelegate:nil];
}

void wk_scheme_answers(void) {
    Owner *owner = [[Owner new] autorelease];
    [gEngine setDelegate:owner];
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    CHECK([store registerScheme:@"unit" privileges:nil]);
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    __block NSUInteger number = 0;
    void (^answer)(NSDictionary *) = ^(NSDictionary *with) { [gEngine completeSchemeRequest:asked(owner, number++)[@"requestId"] with:with]; };
    [view loadURL:@"UNIT://Host/Page"];
    CHECK([asked(owner, 0)[@"scheme"] isEqual:@"unit"], @"%@", asked(owner, 0));
    answer(@{@"data": based(@"<body>page")});
    CHECK(waitFor(^BOOL { return [host count:@"finish"] == 1; }), @"%@", host->events);
    // What a page's fetch gets
    NSString *file = [gDirectory stringByAppendingPathComponent:@"answer.css"];
    CHECK([@"b {}" writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    NSString *mixed = [gDirectory stringByAppendingPathComponent:@"mixed.CsS"];
    CHECK([@"b {}" writeToFile:mixed atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    value(view, @"window.said = []; window.ask = (path) => { fetch(path).then(async (r) => said.push([r.status, r.headers.get('content-type'), r.headers.get('x-a'), await r.text(), r.url].join('|')), () => said.push('failed')); }; ''");
    NSString *(^fetched)(NSDictionary *) = ^NSString *(NSDictionary *with) {
        value(view, @"said = []; ask('x'); ''");
        answer(with);
        if ([with[@"redirect"] hasPrefix:@"unit:"]) answer(@{@"data": based(@"other")});
        CHECK(waitFor(^BOOL { return [value(view, @"String(said.length)") isEqual:@"1"]; }), @"%@", with);
        return value(view, @"said[0]");
    };
    struct { NSDictionary *with; NSString *wanted; } cases[] = {
        {@{@"data": based(@"text"), @"statusCode": @404, @"mimeType": @"text/plain", @"headers": @{@"X-A": @"1"}}, @"404|text/plain|1|text|"},
        {@{@"data": based(@"text"), @"mimeType": @"text/plain", @"headers": @{@"content-type": @"text/x-own", @"x-a": @[@"1", @"2"], @"Content-Length": @"9"}}, @"200|text/x-own|1, 2|text|"},
        {@{@"path": file}, @"200|text/css||b {}|"},
        {@{@"path": mixed}, @"200|text/css||b {}|"},
        {@{@"path": file, @"mimeType": @"text/plain"}, @"200|text/plain||b {}|"},
        {@{@"path": file, @"headers": @{@"content-type": @"text/x-own"}}, @"200|text/x-own||b {}|"},
        {@{}, @"200|text/html|||"},
        {@{@"redirect": @"unit://host/other"}, @"200|text/html||other|"},
        {@{@"redirect": served(@"page")}, nil},
        {@{@"path": [file stringByAppendingString:@".none"]}, @"failed"}, {@{@"error": @"no"}, @"failed"}, {@{@"data": @"*"}, nil},
        {@{@"redirect": @"file:///etc/hosts"}, @"failed"}, {@{@"redirect": nobodysURL()}, @"failed"},
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        NSString *got = fetched(cases[i].with);
        if (cases[i].wanted) CHECK([got hasPrefix:cases[i].wanted], @"%@: %@", cases[i].with, got);
        else if (cases[i].with[@"redirect"]) CHECK([got hasPrefix:@"200|text/html"] && [got hasSuffix:@"|unit://Host/x"], @"%@", got);
    }
    // Nothing is touched after the task was stopped, nor by a second answer; and no address is fetched for it
    NSDictionary *late = @{@"redirect": served(@"cached/late")};
    value(view, @"window.stopper = new AbortController(); fetch('gone', { signal: stopper.signal }).catch(() => 0); ''");
    NSNumber *gone = asked(owner, number++)[@"requestId"];
    value(view, @"stopper.abort(); ''");
    letPass(0.2);
    [gEngine completeSchemeRequest:gone with:late];
    [view loadURL:@"unit://host/never" number:7];
    NSNumber *never = asked(owner, number++)[@"requestId"];
    [view stop];
    CHECK(waitFor(^BOOL { return [host->loads containsObject:@"fail 7"]; }), @"%@", host->loads);
    [gEngine completeSchemeRequest:never with:late];
    [view loadURL:@"unit://host/closed"];
    NSNumber *closed = asked(owner, number++)[@"requestId"];
    [view close];
    letPass(0.2);
    [gEngine completeSchemeRequest:closed with:late];
    [gEngine completeSchemeRequest:closed with:@{@"error": @"late"}];
    letPass(0.3);
    NSString *times = [NSString stringWithContentsOfURL:[NSURL URLWithString:served(@"cached/late")] encoding:NSUTF8StringEncoding error:NULL];
    CHECK([times isEqual:@"1"], @"this is the first to ask for it: %@", times);
    CHECK([owner->schemeRequests count] == number, @"%lu asked, not %lu", (unsigned long)[owner->schemeRequests count], (unsigned long)number);
    [store unregisterScheme:@"unit"];
    [gEngine setDelegate:nil];
}

// The page's WKWebView is replaced at the next load; its history is read back, as WebKit reports no error when it can't use it
void wk_new_scheme_keeps_history(void) {
    enum { LOAD, HTML, BACK, RELOAD, WAYS };
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    Owner *owner = [[Owner new] autorelease];
    [gEngine setDelegate:owner];
    for (int way = 0; way < WAYS; way++) {
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        NSView *itself = [view view];
        for (int i = 1; i < 4; i++) show(host, view, served([NSString stringWithFormat:@"page?%d", i]));
        CHECK([view goBack]);
        CHECK(waitFor(^BOOL { return [host count:@"finish"] == 4; }) && [[view currentURL] isEqual:served(@"page?2")] && [view canGoForward], @"%@", [view currentURL]);
        WKWebView *before = [[[itself subviews][0] retain] autorelease];
        CHECK([store registerScheme:@"new" privileges:nil]);
        CHECK([itself subviews][0] == before && [[view currentURL] isEqual:served(@"page?2")], @"not before the next load");
        [host->loads removeAllObjects];
        NSString *wanted = way == LOAD ? @"new://host/a" : way == HTML ? [kBase stringByAppendingString:@"made"] : served(way == BACK ? @"page?1" : @"page?2");
        if (way == LOAD) {
            [view loadURL:wanted number:7];
            [gEngine completeSchemeRequest:asked(owner, 0)[@"requestId"] with:@{@"data": based(@"<body>new")}];
        } else if (way == HTML) begin(view, @"made", @"<body>made");
        else if (way == BACK) CHECK([view goBack]);
        else [view reloadIgnoringCache:NO];
        CHECK(waitFor(^BOOL { return [host->loads count] >= 3; }), @"%d: %@", way, host->loads);
        letPass(0.3);
        CHECK([host->loads isEqual:(way == LOAD ? @[@"start 7", @"commit 0", @"finish 7"] : @[@"start 0", @"commit 0", @"finish 0"])], @"%d: %@", way, host->loads);
        CHECK([[view currentURL] isEqual:wanted] && [value(view, @"location.href") isEqual:wanted], @"%d: %@", way, [view currentURL]);
        CHECK([view view] == itself && [[itself subviews] count] == 1 && [itself subviews][0] != before, @"%d", way);
        CHECK([view canGoForward] == (way != LOAD) && [view canGoBack] == (way != BACK), @"%d", way);
        WKWebView *now = [itself subviews][0];
        NSMutableArray *list = [NSMutableArray array];
        for (WKBackForwardListItem *item in [[now backForwardList] backList]) [list addObject:[[item URL] query] ?: @""];
        CHECK([list isEqual:(way == LOAD ? @[@"1", @"2"] : way == BACK ? @[] : way == RELOAD ? @[@"1"] : list)], @"%d: %@", way, list);
        if (way == HTML) printf("  back from what loadHTML: showed: %s\n", [[list description] UTF8String]);
        if (way == BACK) {
            CHECK([view goToIndex:2]);
            CHECK(waitFor(^BOOL { return [[view currentURL] isEqual:served(@"page?3")]; }), @"%@", [view currentURL]);
        }
        show(host, view, served(@"page?after"));
        CHECK([itself subviews][0] == now, @"%d: replaced again", way);
        [view close];
        [store unregisterScheme:@"new"];
    }
    [gEngine setDelegate:nil];
}

static NSString *const kFill = @"(async () => {\n"
    "  localStorage.setItem('k', 'v'); document.cookie = 'k=v';\n"
    "  const done = (r) => new Promise((yes, no) => { r.onsuccess = () => yes(r.result); r.onerror = () => no(r.error); });\n"
    "  const open = indexedDB.open('db', 1); open.onupgradeneeded = () => open.result.createObjectStore('s'); window.db = await done(open);\n"
    "  await done(db.transaction('s', 'readwrite').objectStore('s').put('v', 'k'));\n"
    "  await (await caches.open('c')).put('/x', new Response('y')); return ''; })()";
static NSString *const kLook = @"(async () => {\n"
    "  const done = (r) => new Promise((yes, no) => { r.onsuccess = () => yes(r.result); r.onerror = () => no(r.error); });\n"
    "  let rows = 0; const names = (await indexedDB.databases()).map((d) => d.name);\n"
    "  if (window.db) try { rows = await done(db.transaction('s').objectStore('s').count()); } catch (e) { /* it was closed */ }\n"
    "  return ['local ' + localStorage.length, 'cookies ' + document.cookie, 'rows ' + rows, 'caches ' + (await caches.keys()).length].join(', '); })()";

void wk_clear_data(void) {
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:@"clearing"];
    // The same host at another port is another origin, but WebKit's own records name the host alone
    NSMutableArray *views = [NSMutableArray array];
    for (NSString *url in @[served(@"page"), [served(@"page") stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"localhost"]]) {
        Host *host = [[Host new] autorelease];
        EHViewConfiguration *configuration = [[[EHViewConfiguration alloc] init] autorelease];
        [configuration setViewId:[views count] + 1];
        [configuration setDelegate:host];
        [configuration setDataStore:store];
        id<EHEngineView> view = [gEngine createViewWithConfiguration:configuration];
        [views addObject:@[view, host]];
        show(host, view, url);
    }
    id<EHEngineView> one = views[0][0], other = views[1][0];
    void (^fill)(void) = ^{ for (NSArray *each in views) CHECK([value(each[0], kFill) isEqual:@""], @"%@", value(each[0], kLook)); };
    void (^clear)(NSArray *, NSString *) = ^(NSArray *types, NSString *origin) {
        __block int done = 0;
        NSDate *began = [NSDate date];
        [store clearData:types origin:origin completion:^{ done++; }];
        CHECK(waitFor(^BOOL { return done > 0; }), @"%@ %@", types, origin);
        printf("  %s in %.0f ms\n", [[types componentsJoinedByString:@" "] UTF8String] ?: "all", -[began timeIntervalSinceNow] * 1000);
        CHECK(done == 1);
    };
    NSString *full = @"local 1, cookies k=v, rows 1, caches 1", *origin = [served(@"") substringToIndex:[served(@"") length] - 1];
    fill();
    struct { NSArray *types; NSString *origin, *left; } cases[] = {
        {@[@"shadercache", @"nonsense"], nil, full},
        {@[@"localstorage"], @"nonsense", full}, {@[@"localstorage"], @"https://127.0.0.1", full},
        {@[@"localstorage"], @"http://127.0.0.1:1", full},   // another port
        {@[@"localstorage"], origin, @"local 0, cookies k=v, rows 1, caches 1"},
        {@[@"cookies"], origin, @"local 0, cookies , rows 1, caches 1"},
        {@[@"indexdb"], origin, @"local 0, cookies , rows 0, caches 1"},
        {@[@"cachestorage"], origin, @"local 0, cookies , rows 0, caches 0"},
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        clear(cases[i].types, cases[i].origin);
        CHECK([value(one, kLook) isEqual:cases[i].left], @"%@ %@: %@", cases[i].types, cases[i].origin, value(one, kLook));
        CHECK([value(other, kLook) isEqual:full], @"the other origin, %@: %@", cases[i].types, value(other, kLook));
    }
    fill();
    clear(nil, origin);
    CHECK([value(one, kLook) isEqual:@"local 0, cookies , rows 0, caches 0"] && [value(other, kLook) isEqual:full], @"%@; %@", value(one, kLook), value(other, kLook));
    clear(@[@"localstorage", @"cookies"], @"");
    CHECK([value(other, kLook) isEqual:@"local 0, cookies , rows 1, caches 1"], @"%@", value(other, kLook));
    clear(@[], nil);
    CHECK([value(other, kLook) isEqual:@"local 0, cookies , rows 0, caches 0"], @"%@", value(other, kLook));
    for (NSArray *each in views) [each[0] close];
}

void wk_no_such_call(void) {
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:@"persist:credentials"];
    NSMutableArray *noted = [NSMutableArray array];
    EHWKSetup *setup = [(EHWKEngine *)gEngine setup];
    void (^before)(NSString *, NSDictionary *) = [[[setup observe] retain] autorelease];
    [setup setObserve:^(NSString *kind, NSDictionary *fields) { [noted addObject:[NSString stringWithFormat:@"%@ %@", kind, fields[@"entry"]]]; }];
    __block int done = 0;
    [store clearCacheWithCompletion:^{ done++; }];
    CHECK(waitFor(^BOOL { return done >= 1; }) && done == 1);
    done = 0;
    for (int i = 0; i < 2; i++) {
        [store cacheSizeWithCompletion:^(unsigned long long bytes) { done++; CHECK(bytes == 0); }];
        [store clearCredentialsWithCompletion:^{ done++; }];
    }
    CHECK(waitFor(^BOOL { return done >= 4; }) && done == 4);
    // cache, which came before, may have noted the first already
    CHECK([[noted lastObject] isEqual:@"entry-used api:Session#clearAuthCache"] && [[NSSet setWithArray:noted] count] == [noted count], @"%@", noted);
    [setup setObserve:before];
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

// WebKit's process that has a connection to slow_server.py, or 0
static pid_t fetchingProcess(void) {
    int port = [[(NSURL *)[NSURL URLWithString:served(@"")] port] intValue];
    pid_t pids[4096];
    int count = proc_listpids(PROC_UID_ONLY, getuid(), pids, sizeof pids) / (int)sizeof pids[0];
    for (int i = 0; i < count; i++) {
        char path[PROC_PIDPATHINFO_MAXSIZE] = "";
        if (proc_pidpath(pids[i], path, sizeof path) <= 0 || !strstr(path, "/com.apple.WebKit.Networking")) continue;
        struct proc_fdinfo open[1024];
        int have = proc_pidinfo(pids[i], PROC_PIDLISTFDS, 0, open, sizeof open) / (int)sizeof open[0];
        for (int k = 0; k < have; k++) {
            struct socket_fdinfo info;
            if (open[k].proc_fdtype == PROX_FDTYPE_SOCKET && proc_pidfdinfo(pids[i], open[k].proc_fd, PROC_PIDFDSOCKETINFO, &info, sizeof info) == sizeof info &&
                info.psi.soi_kind == SOCKINFO_TCP && ntohs((uint16_t)info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_fport) == port) return pids[i];
        }
    }
    return 0;
}

static int filesOpenIn(pid_t pid) {
    struct proc_fdinfo open[1024];
    int have = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, open, sizeof open) / (int)sizeof open[0], files = 0;
    for (int k = 0; k < have; k++) files += open[k].proc_fdtype == PROX_FDTYPE_VNODE;
    return have > 0 ? files : -1;
}

// In that process's own directory for them; -1: there is no such directory
static int filesLeft(void) {
    char temporary[PATH_MAX];
    if (!confstr(_CS_DARWIN_USER_TEMP_DIR, temporary, sizeof temporary)) return -1;
    NSString *directory = [[NSString stringWithUTF8String:temporary] stringByAppendingPathComponent:
        [@"com.apple.WebKit.Networking+" stringByAppendingString:[[NSProcessInfo processInfo] processName]]];
    BOOL isDirectory = NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:directory isDirectory:&isDirectory] || !isDirectory) return -1;
    int files = 0;
    NSDirectoryEnumerator *each = [[NSFileManager defaultManager] enumeratorAtPath:directory];
    while ([each nextObject]) files += [[each fileAttributes] fileType] == NSFileTypeRegular;
    return files;
}

// WebKit1 leaves a file behind for each download that is refused
void wk_downloads_leave_nothing(void) {
    Fetcher *first = fetcherTo(@"first.bin");   // it stays, so the process does
    id<EHEngineDownload> stays = fetch(@"first.bin", first);
    CHECK(waitFor(^BOOL { return [fileAt(first->path) length] > 0; }), @"%@", first->events);
    pid_t pid = fetchingProcess();
    int open = pid ? filesOpenIn(pid) : -1, left = filesLeft();
    CHECK(pid && open > 0 && left >= 0, @"process %d, %d open, %d left", pid, open, left);
    for (int i = 0; i < 50; i++) @autoreleasepool {
        Fetcher *fetcher = fetcherTo([NSString stringWithFormat:@"none%d.bin", i]);
        BOOL refused = i % 2;
        if (refused) { [fetcher->path release]; fetcher->path = nil; }
        id<EHEngineDownload> download = fetch([NSString stringWithFormat:@"none%d.bin", i], fetcher);
        if (refused) {
            CHECK(waitFor(^BOOL { return [fetcher->events containsObject:@"decide"]; }), @"%d %@", i, fetcher->events);
        } else {
            CHECK(waitFor(^BOOL { return [fileAt(fetcher->path) length] > 0; }), @"%d %@", i, fetcher->events);
            __block int times = 0;
            [download cancelWithResumeData:^(NSData *data) { times++; }];
            CHECK(waitFor(^BOOL { return times == 1; }), @"%d", i);
        }
    }
    CHECK(turn(5, ^BOOL { return filesOpenIn(pid) <= open && filesLeft() <= left; }), @"%d open, was %d; %d left, was %d", filesOpenIn(pid), open,
          filesLeft(), left);
    CHECK(fetchingProcess() == pid, @"another process");
    [stays cancelWithResumeData:^(NSData *data) {}];
}
