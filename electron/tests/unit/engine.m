// platform: 10.9 x86_64 -- WebKit1 views in no window, showing local HTML
// spec: electron/runtime/host/EHEngine.h -- what the host may count on from an engine, as EHWebKit1Engine keeps it
//
//   usage: engine DIR
//     DIR  a scratch directory, which is also this program's home
//   Exit 0: every case passed, and no window was ever made.
#import <objc/runtime.h>
#import "EHIPCPayload+Wire.h"
#import "EHWebKit1Bridge.h"
#import "EHWebKit1Engine.h"
#import "EHWindow.h"
#import "WebKitLegacy.h"

@interface WebPreferences (Engine)
+ (WebPreferences *)standardPreferences;
- (void)setAutosaves:(BOOL)autosaves;
- (void)setPrivateBrowsingEnabled:(BOOL)enabled;
@end
@interface WebView (Engine)
- (BOOL)drawsBackground;
@end

static const char *gCase;
static int gFailures;
#define CHECK(condition, ...) do { if (!(condition)) { \
    gFailures++; \
    printf("%s: line %d: %s: %s\n", gCase, __LINE__, #condition, [[NSString stringWithFormat:@"" __VA_ARGS__] UTF8String]); \
} } while (0)

static BOOL turn(NSTimeInterval seconds, BOOL (^done)(void)) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!(done && done()) && [end timeIntervalSinceNow] > 0)
        @autoreleasepool { CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false); }
    return done && done();
}

#pragma mark - The host's end

// Records what one view reports. A block, where there is one, answers or acts for the host.
@interface Host : NSObject <EHEngineViewDelegate> {
@public
    NSMutableArray *events, *messages, *frames;   // names; wires; EHFrameRefs
    NSString *finishedURL, *failedURL;
    NSError *failure;
    NSString *openURL;
    BOOL openViaLink;
    void (^onFinish)(id<EHEngineView> view);
    void (^onSync)(id<EHEngineView> view, NSString *wire, void (^reply)(EHIPCPayload *));
    void (^onDialog)(id<EHEngineView> view, void (^decision)(BOOL));
    void (^onOpen)(id<EHEngineView> view);
    void (^onNavigate)(id<EHEngineView> view, void (^decision)(EHPolicy));
    void (^onChoose)(id<EHEngineView> view, NSDictionary *options, void (^decision)(NSArray *));
}
- (NSUInteger)count:(NSString *)event;
@end

@implementation Host
- (id)init {
    if (!(self = [super init])) return nil;
    events = [[NSMutableArray alloc] init];
    messages = [[NSMutableArray alloc] init];
    frames = [[NSMutableArray alloc] init];
    return self;
}
- (void)dealloc {
    [events release]; [messages release]; [frames release]; [finishedURL release]; [failedURL release];
    [failure release]; [openURL release];
    [onFinish release]; [onSync release]; [onDialog release]; [onOpen release]; [onNavigate release];
    [onChoose release];
    [super dealloc];
}
- (NSUInteger)count:(NSString *)event {
    return [[events indexesOfObjectsPassingTest:^BOOL(id name, NSUInteger i, BOOL *stop) {
        return [name isEqual:event]; }] count];
}
- (void)view:(id<EHEngineView>)view didReceiveMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame {
    [events addObject:@"message"];
    [messages addObject:[message wire]];
    [frames addObject:frame];
}
- (void)view:(id<EHEngineView>)view answerSyncMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame
       reply:(void (^)(EHIPCPayload *reply))reply {
    [events addObject:@"sync"];
    [messages addObject:[message wire]];
    [frames addObject:frame];
    if (onSync) onSync(view, [message wire], reply); else reply(nil);
}
- (void)view:(id<EHEngineView>)view preloadFailed:(NSString *)message { [events addObject:@"preloadFailed"]; }
- (void)viewDidStartLoading:(id<EHEngineView>)view { [events addObject:@"start"]; }
- (void)view:(id<EHEngineView>)view didCommitURL:(NSString *)url { [events addObject:@"commit"]; }
- (void)view:(id<EHEngineView>)view didNavigateInPageToURL:(NSString *)url { [events addObject:@"inPage"]; }
- (void)view:(id<EHEngineView>)view willRedirectToURL:(NSString *)url { [events addObject:@"redirect"]; }
- (void)view:(id<EHEngineView>)view didFinishLoadOfURL:(NSString *)url {
    [events addObject:@"finish"];
    [finishedURL release]; finishedURL = [url copy];
    if (onFinish) onFinish(view);
}
- (void)view:(id<EHEngineView>)view didFailLoadOfURL:(NSString *)url error:(NSError *)error {
    [events addObject:@"fail"];
    [failedURL release]; failedURL = [url copy];
    [failure release]; failure = [error retain];
}
- (void)view:(id<EHEngineView>)view didChangeTitle:(NSString *)title {
    [events addObject:[@"title " stringByAppendingString:title]];
}
- (void)view:(id<EHEngineView>)view didChangeFavicons:(NSArray *)urls { [events addObject:@"favicons"]; }
- (void)view:(id<EHEngineView>)view pageProcessGone:(NSString *)reason { [events addObject:@"gone"]; }
- (void)view:(id<EHEngineView>)view decideNavigationToURL:(NSString *)url isMainFrame:(BOOL)isMainFrame
    decision:(void (^)(EHPolicy policy))decision {
    if (onNavigate) onNavigate(view, decision); else decision(EHPolicyAllow);
}
- (void)view:(id<EHEngineView>)view decideResponse:(NSURLResponse *)response canShow:(BOOL)canShow
    decision:(void (^)(EHPolicy policy))decision { decision(EHPolicyAllow); }
- (id<EHEngineView>)view:(id<EHEngineView>)view openRequested:(EHOpenRequest *)request {
    [events addObject:@"open"];
    [openURL release]; openURL = [[request url] copy];
    openViaLink = [request viaLink];
    CHECK([[request opener] viewId] == [view viewId]);
    if (onOpen) onOpen(view);
    return nil;
}
- (void)view:(id<EHEngineView>)view filesEntering:(NSArray *)paths { [events addObject:@"files"]; }
- (void)view:(id<EHEngineView>)view runDialog:(NSString *)kind text:(NSString *)text
    decision:(void (^)(BOOL accepted))decision {
    [events addObject:[NSString stringWithFormat:@"%@ %@", kind, text]];
    if (onDialog) onDialog(view, decision); else decision(NO);
}
- (void)view:(id<EHEngineView>)view chooseFiles:(NSDictionary *)options decision:(void (^)(NSArray *paths))decision {
    if (onChoose) onChoose(view, options, decision); else decision(nil);
}
- (void)view:(id<EHEngineView>)view decidePermission:(NSString *)permission from:(EHFrameRef *)frame
    decision:(void (^)(BOOL allow))decision { decision(NO); }
- (NSArray *)view:(id<EHEngineView>)view menuItemsForContext:(NSDictionary *)context defaults:(NSArray *)items { return items; }
- (void)view:(id<EHEngineView>)view console:(NSDictionary *)entry { NSLog(@"console: %@", entry); }
@end

// A WebKit1 policy listener that only remembers what it was told
@interface Listener : NSObject <WebPolicyDecisionListener> { @public NSMutableString *told; }
@end
@implementation Listener
- (id)init { if ((self = [super init])) told = [[NSMutableString alloc] init]; return self; }
- (void)dealloc { [told release]; [super dealloc]; }
- (void)use { [told appendString:@"use "]; }
- (void)ignore { [told appendString:@"ignore "]; }
- (void)download { [told appendString:@"download "]; }
@end
// A file input's listener that only remembers what it was told. OneFileListener is the kind that takes one file at most.
@interface OneFileListener : NSObject { @public NSMutableArray *told; }
@end
@implementation OneFileListener
- (id)init { if ((self = [super init])) told = [[NSMutableArray alloc] init]; return self; }
- (void)dealloc { [told release]; [super dealloc]; }
- (void)cancel { [told addObject:@"cancel"]; }
- (void)chooseFilename:(NSString *)path { [told addObject:path ?: @"nil"]; }
@end
@interface FilesListener : OneFileListener
@end
@implementation FilesListener
- (void)chooseFilenames:(NSArray *)paths { [told addObject:paths]; }
@end
@interface NSObject (Engine)
- (void)webView:(WebView *)sender runOpenPanelForFileButtonWithResultListener:(id)listener;
- (void)webView:(WebView *)sender runOpenPanelForFileButtonWithResultListener:(id)listener
    allowMultipleFiles:(BOOL)allowMultiple;
- (void)webView:(WebView *)sender decidePolicyForNavigationAction:(NSDictionary *)action request:(NSURLRequest *)request
          frame:(WebFrame *)frame decisionListener:(id<WebPolicyDecisionListener>)listener;
- (WebView *)webView:(WebView *)sender createWebViewWithRequest:(NSURLRequest *)request;
@end

static id<EHEngine> gEngine;

static id<EHEngineView> viewFor(Host *host, NSInteger viewId, NSString *preload) {
    EHViewConfiguration *configuration = [[[EHViewConfiguration alloc] init] autorelease];
    [configuration setViewId:viewId];
    [configuration setFrame:NSMakeRect(0, 0, 300, 200)];
    [configuration setDelegate:host];
    if (preload) {
        EHPreloadScript *script = [[[EHPreloadScript alloc] init] autorelease];
        [script setSource:preload];
        [script setWorld:EHWorldPreload];
        [configuration setPreloadScripts:@[script]];
    }
    return [gEngine createViewWithConfiguration:configuration];
}

static NSString *const kBase = @"http://unit.invalid/";   // named by the pages, and never fetched

static void begin(id<EHEngineView> view, NSString *name, NSString *html) {
    [view loadHTML:html baseURL:[NSURL URLWithString:[kBase stringByAppendingString:name]]];
}
static void load(Host *host, id<EHEngineView> view, NSString *name, NSString *html) {
    NSUInteger before = [host count:@"finish"];
    begin(view, name, html);
    CHECK(turn(10, ^BOOL { return [host count:@"finish"] > before; }), @"%@ did not load: %@", name, host->events);
}

// What a script gives, as the engine's evaluate: reports it
static NSString *value(id<EHEngineView> view, NSString *script) {
    __block NSString *wire = nil;
    __block int times = 0;
    [view evaluate:script inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {
        times++;
        wire = [[result wire] retain];
    }];
    turn(5, ^BOOL { return times > 0; });
    CHECK(times == 1, @"%d completions", times);
    return [wire autorelease];
}
// The same, for a view that is closed
static NSString *valueInWebView(NSView *webView, NSString *script) {
    return [(WebView *)webView stringByEvaluatingJavaScriptFromString:script];
}
static EHBridge *bridgeOf(id<EHEngineView> view) {
    return [[(WebView *)[view view] windowScriptObject] valueForKey:@"__electronHostBridge"];
}
static EHIPCPayload *payload(NSString *wire) { return [EHIPCPayload payloadWithWire:wire]; }

#pragma mark - Cases

static void preload_before_page(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, @"window.order = 'preload'");
    load(host, view, @"a", @"<script>window.order += ' page'</script>");
    CHECK([value(view, @"window.order") isEqual:@"preload page"], @"%@", value(view, @"window.order"));
    EHPreloadScript *first = [[EHPreloadScript new] autorelease], *second = [[EHPreloadScript new] autorelease];
    [first setSource:@"window.order = 'one'"];
    [second setSource:@"window.order += ' two'"];
    [view setPreloadScripts:@[first, second]];
    CHECK([value(view, @"window.order") isEqual:@"preload page"], @"it changed the document already there");
    load(host, view, @"b", @"");
    CHECK([value(view, @"window.order") isEqual:@"one two"], @"%@", value(view, @"window.order"));
    [view close];
}

static void message_in(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 41, nil);
    NSString *sent = @"{\"channel\": \"a\",  \"args\":[\"\u2028\\u2028\u00e9\"]}";
    load(host, view, @"a", [NSString stringWithFormat:@"<meta charset=utf-8><script>__electronHostBridge.send('%@')</script>",
        [sent stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"]]);
    CHECK([host->messages isEqual:@[sent]], @"%@", host->messages);
    EHFrameRef *frame = [host->frames firstObject];
    CHECK([frame viewId] == 41 && ![frame attributed]);
    CHECK([[frame documentId] length] && ![frame frameId]);
    CHECK([[frame url] isEqual:@"http://unit.invalid/a"], @"%@", [frame url]);
    CHECK([[frame origin] isEqual:@"http://unit.invalid"], @"%@", [frame origin]);
    [view close];
}

static void sync_answer(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"");
    __block void (^late)(EHIPCPayload *) = nil;
    host->onSync = [^(id<EHEngineView> from, NSString *wire, void (^reply)(EHIPCPayload *)) {
        if ([wire isEqual:@"late"]) { late = [reply copy]; return; }
        reply([wire isEqual:@"nil"] ? nil : payload([NSString stringWithFormat:@"{\"value\": \"%@\"}", wire]));
        reply(payload(@"a second reply"));
    } copy];
    CHECK([value(view, @"__electronHostBridge.sendSync('q')") isEqual:@"{\"value\": \"q\"}"]);
    CHECK([value(view, @"__electronHostBridge.sendSync('nil')") isEqual:@"null"]);
    CHECK([value(view, @"__electronHostBridge.sendSync('late')") isEqual:@"null"]);
    late(payload(@"too late"));
    [late release];
    EHBridge *bridge = [[bridgeOf(view) retain] autorelease];
    CHECK(bridge != nil);
    [view close];
    CHECK([[bridge sendSync:@"q"] isEqual:@"{}"]);
    [bridge send:@"q"];
    CHECK([host->messages count] == 3, @"%@", host->messages);
}

static void sync_close_inside(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"");
    host->onSync = [^(id<EHEngineView> from, NSString *wire, void (^reply)(EHIPCPayload *)) {
        [from close];
        reply(payload(@"{\"value\":7}"));
    } copy];
    EHBridge *bridge = [[bridgeOf(view) retain] autorelease];
    CHECK([[bridge sendSync:@"q"] isEqual:@"{\"value\":7}"]);
    CHECK([view closed]);
    CHECK([[bridge sendSync:@"q"] isEqual:@"{}"]);
}

static NSString *const kReceiver =
    @"<script>window.got = ''; window.__electronRuntime = {dispatch: function (m) { got += JSON.stringify(m); }};</script>";

static void push(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", kReceiver);
    [view pushMessage:payload(@"{\"channel\":\"c\",\"args\":[1,\"x\"]}") toFrame:nil];
    CHECK([value(view, @"got") isEqual:@"{\"channel\":\"c\",\"args\":[1,\"x\"]}"], @"%@", value(view, @"got"));
    load(host, view, @"b", @"");
    [view pushMessage:payload(@"1") toFrame:nil];   // a page without the runtime: nothing happens
    [view close];
    [view pushMessage:payload(@"1") toFrame:nil];
}

static void evaluate(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"");
    CHECK([value(view, @"1+1") isEqual:@"2"], @"%@", value(view, @"1+1"));
    CHECK([value(view, @"undefined") isEqual:@""] , @"%@", value(view, @"undefined"));   // as WebKit1 gives it
    [view close];
}

static void document_id_changes(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, @"__electronHostBridge.send('preload')");
    NSString *page = @"<iframe></iframe><script>frames[0].x = 1; __electronHostBridge.send('page')</script>";
    load(host, view, @"a", page);
    load(host, view, @"b", page);
    NSMutableOrderedSet *ids = [NSMutableOrderedSet orderedSet];
    for (EHFrameRef *frame in host->frames) [ids addObject:[frame documentId]];
    CHECK([ids count] == 2, @"%@ from %@", ids, host->messages);
    CHECK([[[host->frames firstObject] documentId] isEqual:ids[0]] && [[[host->frames lastObject] documentId] isEqual:ids[1]]);
    CHECK([[(EHFrameRef *)[host->frames firstObject] url] hasSuffix:@"/a"]);
    CHECK([[(EHFrameRef *)[host->frames lastObject] url] hasSuffix:@"/b"]);
    [view close];
}

static void push_to_old_document_is_dropped(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    NSString *page = [kReceiver stringByAppendingString:@"<script>__electronHostBridge.send('here')</script>"];
    load(host, view, @"a", page);
    EHFrameRef *old = [host->frames lastObject];
    load(host, view, @"b", page);
    [view pushMessage:payload(@"1") toFrame:old];
    CHECK([value(view, @"got") isEqual:@""], @"%@", value(view, @"got"));
    [view pushMessage:payload(@"2") toFrame:nil];
    [view pushMessage:payload(@"3") toFrame:[host->frames lastObject]];
    CHECK([value(view, @"got") isEqual:@"23"], @"%@", value(view, @"got"));
    [view close];
}

static void delegate_per_view(void) {
    Host *one = [[Host new] autorelease], *two = [[Host new] autorelease];
    id<EHEngineView> first = viewFor(one, 1, nil), second = viewFor(two, 2, nil);
    CHECK([first viewId] == 1 && [second viewId] == 2 && [first delegate] == one && [second delegate] == two);
    load(one, first, @"a", @"<title>one</title><script>__electronHostBridge.send('1')</script>");
    CHECK([two->events count] == 0, @"%@", two->events);
    NSArray *before = [[one->events copy] autorelease];
    load(two, second, @"b", @"<title>two</title><script>__electronHostBridge.send('2')</script>");
    CHECK([one->events isEqual:before], @"%@", one->events);
    CHECK([one->messages isEqual:@[@"1"]] && [two->messages isEqual:@[@"2"]]);
    CHECK([[two->frames lastObject] viewId] == 2);
    [first close];
    CHECK([value(second, @"document.title") isEqual:@"two"]);
    [second close];
}

static void view_object_is_stable(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    NSView *object = [view view];
    CHECK(object != nil && NSEqualRects([object frame], NSMakeRect(0, 0, 300, 200)));
    [view loadURL:@"about:blank"];
    CHECK(turn(10, ^BOOL { return [host count:@"finish"] == 1; }), @"%@", host->events);
    CHECK([[view currentURL] isEqual:@"about:blank"], @"%@", [view currentURL]);
    [view reloadInFreshPage];
    CHECK(turn(10, ^BOOL { return [host count:@"finish"] == 2; }), @"%@", host->events);
    CHECK([view view] == object);
    // spec: EHEngine.h view -- what menus send down the responder chain
    for (NSString *action in @[@"zoomPageIn:", @"zoomPageOut:", @"resetPageZoom:"])
        CHECK([object respondsToSelector:NSSelectorFromString(action)], @"%@", action);
    [view close];
    CHECK([view view] == object);
}

static void draws_background_by_default(void) {
    WebView *webView = [[[WebView alloc] initWithFrame:NSMakeRect(0, 0, 10, 10) frameName:nil groupName:nil] autorelease];
    CHECK([webView drawsBackground]);
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    CHECK([(WebView *)[view view] drawsBackground]);
    [view close];
}

static void event_order(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<title>T</title>");
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- the title comes on a timer of its own, before or after the finish
    CHECK(turn(5, ^BOOL { return [host count:@"title T"] > 0; }), @"%@", host->events);
    CHECK([host->events count] == 4 && [host->events indexOfObject:@"title T"] > 1, @"%@", host->events);
    [host->events removeObject:@"title T"];
    CHECK([host->events isEqual:(@[@"start", @"commit", @"finish"])], @"%@", host->events);
    CHECK([host->finishedURL isEqual:@"http://unit.invalid/a"], @"%@", host->finishedURL);
    [view close];
}

// After a close, nothing more may come: long enough for what a page still had to do
static void quiet(Host *host, id<EHEngineView> view) {
    NSArray *before = [[host->events copy] autorelease];
    valueInWebView([view view], @"window.__electronHostBridge && __electronHostBridge.send('after'); document.title = 'after'");
    turn(0.3, nil);
    CHECK([host->events isEqual:before], @"%@, then %@", before, host->events);
}

static void close_inside_event(void) {
    Host *host = [[Host new] autorelease];
    @autoreleasepool {
        id<EHEngineView> view = viewFor(host, 1, nil);
        host->onFinish = [^(id<EHEngineView> from) { [from close]; } copy];
        load(host, view, @"a", @"<title>T</title><script>setInterval(function () { document.title += 'x'; }, 5)</script>");
        CHECK([view closed]);
        quiet(host, view);
        begin(view, @"b", @"");
        [view loadURL:@"about:blank"];
        [view reloadIgnoringCache:NO];
        quiet(host, view);
    }
    turn(0.1, nil);   // and now without the view
}

static void close_inside_open_requested(void) {
    for (int link = 0; link < 2; link++) {
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        load(host, view, @"a", @"<a id=a href='http://unit.invalid/new' target=_blank>x</a>");
        host->onOpen = [^(id<EHEngineView> from) { [from close]; } copy];
        // platform: Aqua WebKit 9625.2.8.11.9.3 -- window.open passes a nil request, which gets no further; so this
        //           question is asked by a direct call
        if (link) valueInWebView([view view], @"document.getElementById('a').click()");
        else CHECK([(id)view webView:(WebView *)[view view] createWebViewWithRequest:
            [NSURLRequest requestWithURL:[NSURL URLWithString:@"http://unit.invalid/new"]]] == nil);
        CHECK(turn(5, ^BOOL { return host->openURL != nil; }));
        CHECK([host->openURL isEqual:@"http://unit.invalid/new"] && host->openViaLink == link, @"%@", host->openURL);
        CHECK([view closed]);
        quiet(host, view);
    }
}

static void close_inside_dialog(void) {
    for (int accepted = 0; accepted < 2; accepted++) {
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        load(host, view, @"a", @"");
        host->onDialog = [^(id<EHEngineView> from, void (^decision)(BOOL)) { [from close]; decision(accepted); } copy];
        NSString *given = value(view, @"String(confirm('sure?'))");
        CHECK([given isEqual:accepted ? @"true" : @"false"], @"%@", given);
        CHECK([[host->events lastObject] isEqual:@"confirm sure?"]);
        CHECK([view closed]);
        quiet(host, view);
    }
}

static void close_twice(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"");
    [view close];
    [view close];
    CHECK([view closed]);
    __block int times = 0;
    __block BOOL failed = NO;
    [view evaluate:@"1" inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {
        times++;
        failed = !result && error;
    }];
    turn(0.3, nil);
    CHECK(times == 1 && failed, @"%d completions", times);
}

// spec: EHWindow.m teardown, before there was an engine -- the page is stopped while its delegates still listen, so the
//       host hears of the load that ends
static void close_while_loading(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    begin(view, @"a", @"");
    CHECK([host->events isEqual:@[@"start"]], @"%@", host->events);
    [view close];
    CHECK([host->events isEqual:(@[@"start", @"fail"])], @"%@", host->events);
    CHECK([host->failure code] == NSURLErrorCancelled && [host->failedURL isEqual:@"http://unit.invalid/a"],
          @"%@ %@", host->failure, host->failedURL);
    quiet(host, view);
}

// spec: EHWebKit1View.m dealloc -- a host that lets go without closing gets no event from it
static void released_unclosed(void) {
    Host *host = [[Host new] autorelease];
    EHBridge *bridge;
    @autoreleasepool {
        id<EHEngineView> view = viewFor(host, 1, nil);
        load(host, view, @"a", @"");
        bridge = [bridgeOf(view) retain];
        begin(view, @"b", @"");
    }
    CHECK([bridge owner] == nil, @"the view is still there");
    [bridge release];
    NSArray *before = [[host->events copy] autorelease];
    turn(0.3, nil);
    CHECK([host->events isEqual:before] && [[before lastObject] isEqual:@"start"], @"%@", host->events);
}

// spec: EHEngine.h -- a decision may come on a later turn, once; and close gives the ones that have not come
static void held_decision(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    NSMutableArray *held = [NSMutableArray array];
    host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {
        [held addObject:[[decision copy] autorelease]];
    } copy];
    NSMutableArray *listeners = [NSMutableArray array];
    for (int i = 0; i < 2; i++) {
        [listeners addObject:[[Listener new] autorelease]];
        [(id)view webView:(WebView *)[view view] decidePolicyForNavigationAction:@{}
            request:[NSURLRequest requestWithURL:[NSURL URLWithString:@"about:blank"]]
              frame:[(WebView *)[view view] mainFrame] decisionListener:listeners[i]];
    }
    NSString *(^told)(int) = ^NSString *(int i) { return ((Listener *)listeners[i])->told; };
    CHECK([told(0) isEqual:@""] && [told(1) isEqual:@""]);
    ((void (^)(EHPolicy))held[0])(EHPolicyAllow);
    ((void (^)(EHPolicy))held[0])(EHPolicyCancel);
    CHECK([told(0) isEqual:@"use "], @"%@", told(0));
    [view close];
    CHECK([told(0) isEqual:@"use "] && [told(1) isEqual:@"ignore "], @"%@", told(1));
    ((void (^)(EHPolicy))held[1])(EHPolicyAllow);
    CHECK([told(1) isEqual:@"ignore "], @"%@", told(1));
}

// spec: EHWebKit1View.m ask:then: -- nobody would ever answer
static void decision_without_delegate(void) {
    id<EHEngineView> view = viewFor(nil, 1, nil);
    Listener *listener = [[Listener new] autorelease];
    [(id)view webView:(WebView *)[view view] decidePolicyForNavigationAction:@{}
        request:[NSURLRequest requestWithURL:[NSURL URLWithString:@"about:blank"]]
          frame:[(WebView *)[view view] mainFrame] decisionListener:listener];
    CHECK([listener->told isEqual:@"ignore "], @"%@", listener->told);
    [view close];
    CHECK([listener->told isEqual:@"ignore "], @"%@", listener->told);
}

static void choose_files(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    __block NSArray *paths = nil;
    __block id asked = nil;
    host->onChoose = [^(id<EHEngineView> from, NSDictionary *options, void (^decision)(NSArray *)) {
        asked = options[@"multiple"];
        decision(paths);
        decision(@[@"/again"]);
    } copy];
    NSArray *(^told)(Class, int) = ^NSArray *(Class kind, int multiple) {   // multiple -1: the older question
        OneFileListener *listener = [[kind new] autorelease];
        asked = nil;
        if (multiple < 0) [(id)view webView:(WebView *)[view view] runOpenPanelForFileButtonWithResultListener:listener];
        else [(id)view webView:(WebView *)[view view] runOpenPanelForFileButtonWithResultListener:listener
                allowMultipleFiles:(BOOL)multiple];
        CHECK([asked isEqual:@(multiple > 0)], @"%@", asked);
        return listener->told;
    };
    Class one = [OneFileListener class], many = [FilesListener class];
    for (int multiple = -1; multiple < 2; multiple++) CHECK([told(many, multiple) isEqual:@[@"cancel"]]);
    paths = @[@"/a"];
    CHECK([told(many, -1) isEqual:@[@"/a"]]);
    CHECK([told(many, 0) isEqual:@[@"/a"]]);
    CHECK([told(many, 1) isEqual:@[paths]]);
    paths = @[@"/a", @"/b"];
    CHECK([told(many, 1) isEqual:@[paths]]);
    CHECK([told(one, 1) isEqual:@[@"/a"]]);

    NSMutableArray *held = [NSMutableArray array];
    [host->onChoose release];
    host->onChoose = [^(id<EHEngineView> from, NSDictionary *options, void (^decision)(NSArray *)) {
        [held addObject:[[decision copy] autorelease]];
    } copy];
    FilesListener *late = [[FilesListener new] autorelease], *never = [[FilesListener new] autorelease];
    for (FilesListener *listener in @[late, never])
        [(id)view webView:(WebView *)[view view] runOpenPanelForFileButtonWithResultListener:listener allowMultipleFiles:YES];
    CHECK([late->told count] == 0);
    ((void (^)(NSArray *))held[0])(paths);
    ((void (^)(NSArray *))held[0])(nil);
    CHECK([late->told isEqual:@[paths]], @"%@", late->told);
    [view close];
    ((void (^)(NSArray *))held[1])(paths);
    CHECK([late->told isEqual:@[paths]] && [never->told isEqual:@[@"cancel"]], @"%@ %@", late->told, never->told);
}

// The last page shown, once the view has finished showing it
static void show(Host *host, id<EHEngineView> view, NSString *url) {
    NSUInteger before = [host count:@"finish"];
    [view loadURL:url];
    CHECK(turn(10, ^BOOL { return [host count:@"finish"] > before; }), @"%@ did not load: %@", url, host->events);
}

static void zoom_round_trip(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    CHECK([view zoomFactor] == 1);
    load(host, view, @"a", @"<div id=d style='width:100px'>x</div>");
    [view setZoomFactor:1.5];
    CHECK([view zoomFactor] == 1.5, @"%f", [view zoomFactor]);
    CHECK([(WebView *)[view view] pageSizeMultiplier] == 1.5f);
    [view setSpellChecking:YES];
    CHECK([view spellChecking]);
    [view setSpellChecking:NO];
    CHECK(![view spellChecking]);
    [view close];
}

// What find: gives, and whether it gave it once
static BOOL found(id<EHEngineView> view, NSString *text, NSDictionary *options) {
    __block int times = 0;
    __block BOOL result = NO;
    [view find:text options:options completion:^(BOOL given) { times++; result = given; }];
    turn(5, ^BOOL { return times > 0; });
    CHECK(times == 1, @"%d completions", times);
    return result;
}
static NSString *const kSelected = @"getSelection().toString()";
static NSString *const kSelectedAt = @"String(getSelection().rangeCount && getSelection().getRangeAt(0).startOffset)";

static void find_hit_and_miss(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>word Word word</body>");
    CHECK(!found(view, @"absent", nil));
    CHECK(found(view, @"word", nil) && [value(view, kSelectedAt) isEqual:@"0"], @"%@", value(view, kSelectedAt));
    CHECK(found(view, @"word", nil) && [value(view, kSelectedAt) isEqual:@"5"], @"%@", value(view, kSelectedAt));
    CHECK(found(view, @"word", @{@"backward": @YES}) && [value(view, kSelectedAt) isEqual:@"0"], @"%@", value(view, kSelectedAt));
    CHECK(found(view, @"word", @{@"matchCase": @YES}) && [value(view, kSelectedAt) isEqual:@"10"], @"%@", value(view, kSelectedAt));
    CHECK(found(view, @"word", nil) && [value(view, kSelectedAt) isEqual:@"0"], @"it did not wrap: %@", value(view, kSelectedAt));
    CHECK([value(view, kSelected) isEqual:@"word"]);
    [view stopFind];
    CHECK([value(view, kSelected) isEqual:@""]);
    [view close];
    CHECK(!found(view, @"word", nil));
}

static void history(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    CHECK([[view historyURL] isEqual:@""] && ![view goBack] && ![view goToIndex:0], @"%@", [view historyURL]);
    NSString *one = @"data:text/html,one", *two = @"data:text/html,two", *three = @"data:text/html,three";
    show(host, view, one);
    CHECK(![view canGoBack] && ![view canGoForward]);
    show(host, view, two);
    show(host, view, three);
    CHECK([view canGoBack] && ![view canGoForward]);
    CHECK([[view historyURL] isEqual:three], @"%@", [view historyURL]);
    // spec: EHEngine.h historyURL -- the entry being moved to, before that load commits
    void (^arrives)(NSString *) = ^(NSString *text) {
        CHECK(turn(5, ^BOOL { return [value(view, @"document.body.innerText") isEqual:text]; }), @"not at %@", text);
    };
    CHECK([view goBack] && [[view historyURL] isEqual:two], @"%@", [view historyURL]);
    arrives(@"two");
    CHECK([view canGoForward] && [view goForward] && [[view historyURL] isEqual:three], @"%@", [view historyURL]);
    arrives(@"three");
    CHECK([view goToIndex:0] && [[view historyURL] isEqual:one], @"%@", [view historyURL]);
    arrives(@"one");
    CHECK(![view canGoBack] && [view goToIndex:2] && [[view historyURL] isEqual:three], @"%@", [view historyURL]);
    arrives(@"three");
    CHECK(![view goToIndex:3] && [[view historyURL] isEqual:three], @"%@", [view historyURL]);
    [view close];
}

static void clear_history(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, @"data:text/html,one");
    show(host, view, @"data:text/html,two");
    CHECK([view canGoBack]);
    [view clearHistory];
    CHECK(![view canGoBack] && ![view canGoForward] && ![view goBack]);
    show(host, view, @"data:text/html,three");
    show(host, view, @"data:text/html,four");
    CHECK([view canGoBack], @"it keeps no history any more");
    [view close];
}

static void editing_select_all(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>all of <b>this</b></body>");
    [view performEditingCommand:@"selectAll"];
    CHECK([value(view, kSelected) isEqual:@"all of this"], @"%@", value(view, kSelected));
    [view performEditingCommand:@"unselect"];
    CHECK([value(view, kSelected) isEqual:@""], @"%@", value(view, kSelected));
    [view performEditingCommand:@"no such command"];
    [view performEditingCommand:nil];
    load(host, view, @"b", @"<body contenteditable>text</body>");
    value(view, @"document.body.focus()");
    [view performEditingCommand:@"selectAll"];
    [view performEditingCommand:@"delete"];
    CHECK([value(view, @"document.body.innerText.trim()") isEqual:@""], @"%@", value(view, @"document.body.innerText"));
    [view close];
}

static void capture_size(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body style='margin:0;background:#ff0000'><div style='height:20px;background:#0000ff'></div></body>");
    __block NSBitmapImageRep *image = nil;
    __block int times = 0;
    NSBitmapImageRep *(^capture)(NSRect) = ^NSBitmapImageRep *(NSRect rect) {
        times = 0;
        [view captureRect:rect completion:^(NSBitmapImageRep *given) { times++; image = [[given retain] autorelease]; }];
        turn(5, ^BOOL { return times > 0; });
        CHECK(times == 1, @"%d completions", times);
        return image;
    };
    CHECK(NSEqualSizes([capture(NSZeroRect) size], NSMakeSize(300, 200)), @"%@", image);
    CGFloat red = 0, green = 0, blue = 0, alpha = 0;
    [[[image colorAtX:[image pixelsWide] / 2 y:[image pixelsHigh] - 2] colorUsingColorSpaceName:NSDeviceRGBColorSpace]
        getRed:&red green:&green blue:&blue alpha:&alpha];
    CHECK(red > 0.9 && blue < 0.2, @"the page is not in it: %f %f %f %f", red, green, blue, alpha);
    CHECK(NSEqualSizes([capture(NSMakeRect(10, 20, 40, 30)) size], NSMakeSize(40, 30)), @"%@", image);
    [view close];
    CHECK(capture(NSZeroRect) == nil);
}

static void pdf_header(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>text</body>");
    __block NSData *pdf = nil;
    __block NSError *failure = nil;
    __block int times = 0;
    void (^completion)(NSData *, NSError *) = ^(NSData *data, NSError *error) {
        times++;
        pdf = [[data retain] autorelease];
        failure = [[error retain] autorelease];
    };
    [view PDFWithOptions:nil completion:completion];
    turn(5, ^BOOL { return times > 0; });
    CHECK(times == 1 && !failure && [pdf length] > 4 && memcmp([pdf bytes], "%PDF", 4) == 0, @"%d %@", times, failure);
    [view close];
    [view PDFWithOptions:nil completion:completion];
    CHECK(times == 2 && !pdf && failure, @"%d %@", times, failure);
}

// platform: +[NSPrintOperation printOperationWithView:] gives a private subclass with a runOperation of its own, so only
//           replacing the operation itself keeps a print panel off the screen, and a job out of the printer
@interface FakePrint : NSObject
@end
static NSMutableArray *gPrinted;
@implementation FakePrint
- (void)setShowsPrintPanel:(BOOL)flag { [gPrinted addObject:@(flag)]; }
- (BOOL)runOperation { [gPrinted addObject:@"run"]; return [gPrinted[0] boolValue]; }
@end
@interface NSPrintOperation (Engine)
+ (id)engine_printOperationWithView:(NSView *)view;
@end
@implementation NSPrintOperation (Engine)
+ (id)engine_printOperationWithView:(NSView *)view { return [[FakePrint new] autorelease]; }
@end

static void print_operation(void) {
    Method real = class_getClassMethod([NSPrintOperation class], @selector(printOperationWithView:));
    Method fake = class_getClassMethod([NSPrintOperation class], @selector(engine_printOperationWithView:));
    method_exchangeImplementations(real, fake);
    gPrinted = [[NSMutableArray alloc] init];
    if (![[NSPrintOperation printOperationWithView:nil] isKindOfClass:[FakePrint class]]) {
        CHECK(NO, @"printing was not replaced");
        return;   // without printing
    }
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>text</body>");
    __block int times = 0;
    __block BOOL printed = NO;
    void (^completion)(BOOL) = ^(BOOL given) { times++; printed = given; };
    [view printShowingPanel:YES completion:completion];
    CHECK([gPrinted isEqual:(@[@YES, @"run"])] && times == 1 && printed, @"%@ %d", gPrinted, times);
    [gPrinted removeAllObjects];
    [view printShowingPanel:NO completion:completion];
    CHECK([gPrinted isEqual:(@[@NO, @"run"])] && times == 2 && !printed, @"%@ %d", gPrinted, times);
    [gPrinted removeAllObjects];
    [view close];
    [view printShowingPanel:YES completion:completion];
    CHECK([gPrinted count] == 0 && times == 3 && !printed, @"%@ %d", gPrinted, times);
    method_exchangeImplementations(real, fake);
}

#pragma mark - The host, on an engine that answers later

@interface NSView (UntilTask8)   // EHWindow sets the resource load delegate itself
- (void)setResourceLoadDelegate:(id)delegate;
@end
@implementation NSView (UntilTask8)
- (void)setResourceLoadDelegate:(id)delegate {}
@end
@interface LateView : NSObject {
@public
    NSView *view;
    NSString *script;
    void (^completion)(EHIPCPayload *, NSError *);
}
@end
@implementation LateView
- (id)init { if ((self = [super init])) view = [[NSView alloc] init]; return self; }
- (void)dealloc { [view release]; [script release]; [completion release]; [super dealloc]; }
- (NSView *)view { return view; }
- (void)close {}
- (void)evaluate:(NSString *)source inFrame:(EHFrameRef *)frame world:(EHWorld)world
      completion:(void (^)(EHIPCPayload *result, NSError *error))done {
    script = [source copy];
    completion = [done copy];
}
@end
@interface LateEngine : NSObject { @public LateView *page; }
@end
@implementation LateEngine
- (id)createViewWithConfiguration:(EHViewConfiguration *)configuration { return page; }
@end

// An open panel that is never shown, and gives these files
static NSArray *gPanelURLs;
@interface FakePanel : NSObject
@end
@implementation FakePanel
- (void)setCanChooseFiles:(BOOL)flag {}
- (void)setCanChooseDirectories:(BOOL)flag {}
- (void)setAllowsMultipleSelection:(BOOL)flag {}
- (NSInteger)runModal { return gPanelURLs ? NSFileHandlingPanelOKButton : NSFileHandlingPanelCancelButton; }
- (NSArray *)URLs { return gPanelURLs; }
@end
@interface NSOpenPanel (Engine)
+ (id)engine_openPanel;
@end
@implementation NSOpenPanel (Engine)
+ (id)engine_openPanel { return [[FakePanel new] autorelease]; }
@end

// spec: EHWindow.m chooseFiles: -- the page's change event may run as soon as the panel is answered, and asks for the
//       paths; so they are noted first, however late the engine runs that script
static void files_are_noted_before_the_answer(void) {
    LateEngine *engine = [[LateEngine new] autorelease];
    engine->page = [[LateView new] autorelease];
    EHWindow *window = [[[EHWindow alloc] initWithId:1 options:@{@"hostedInWindowId": @99} mainProcess:nil
                                              engine:(id<EHEngine>)engine] autorelease];
    __block int times = 0;
    __block NSArray *answer = nil;
    void (^decision)(NSArray *) = ^(NSArray *paths) { times++; answer = [[paths retain] autorelease]; };
    Method real = class_getClassMethod([NSOpenPanel class], @selector(openPanel));
    Method fake = class_getClassMethod([NSOpenPanel class], @selector(engine_openPanel));
    method_exchangeImplementations(real, fake);
    if ([[NSOpenPanel openPanel] isKindOfClass:[FakePanel class]]) {
        gPanelURLs = nil;
        [window view:(id<EHEngineView>)engine->page chooseFiles:@{} decision:decision];
        CHECK(times == 1 && !answer && !engine->page->script, @"cancelled: %d %@", times, answer);
        gPanelURLs = @[];
        [window view:(id<EHEngineView>)engine->page chooseFiles:@{} decision:decision];
        CHECK(times == 2 && [answer isEqual:@[]] && !engine->page->script, @"no file: %d %@", times, answer);
        gPanelURLs = @[[NSURL fileURLWithPath:@"/etc/hosts"]];
        [window view:(id<EHEngineView>)engine->page chooseFiles:@{} decision:decision];
        CHECK([engine->page->script rangeOfString:@"hosts"].location != NSNotFound, @"%@", engine->page->script);
        CHECK(times == 2, @"answered before the script ran");
        if (engine->page->completion) engine->page->completion(nil, nil);
        CHECK(times == 3 && [answer isEqual:@[@"/etc/hosts"]], @"%d %@", times, answer);
    } else CHECK(NO, @"the open panel was not replaced");
    method_exchangeImplementations(real, fake);
}

#define CASE(name) {#name, name}
static const struct { const char *name; void (*run)(void); } kCases[] = {
    CASE(preload_before_page), CASE(message_in), CASE(sync_answer), CASE(sync_close_inside), CASE(push), CASE(evaluate),
    CASE(document_id_changes), CASE(push_to_old_document_is_dropped), CASE(delegate_per_view), CASE(view_object_is_stable),
    CASE(draws_background_by_default), CASE(event_order), CASE(close_inside_event), CASE(close_inside_open_requested),
    CASE(close_inside_dialog), CASE(close_twice), CASE(close_while_loading), CASE(released_unclosed),
    CASE(held_decision), CASE(decision_without_delegate), CASE(choose_files), CASE(files_are_noted_before_the_answer),
    CASE(zoom_round_trip), CASE(find_hit_and_miss), CASE(history), CASE(clear_history), CASE(editing_select_all),
    CASE(capture_size), CASE(pdf_header), CASE(print_operation),
};

int main(int argc, char **argv) {
    if (argc != 2) { fprintf(stderr, "usage: engine DIR\n"); return 2; }
    // platform: CFFIXED_USER_HOME moves NSHomeDirectory() on 10.9, and is read early; MallocScribble overwrites freed memory
    if (!getenv("ENGINE_HOME_SET")) {
        setenv("ENGINE_HOME_SET", "1", 1);
        setenv("CFFIXED_USER_HOME", argv[1], 1);
        setenv("MallocScribble", "1", 1);
        execv(argv[0], argv);
        perror("engine: execv");
        return 2;
    }
    alarm(120);
    @autoreleasepool {
        [NSURLCache setSharedURLCache:[[[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:0
            diskPath:[@(argv[1]) stringByAppendingPathComponent:@"cache"]] autorelease]];
        [[NSApplication sharedApplication] setActivationPolicy:NSApplicationActivationPolicyProhibited];
        // platform: WebKit's standard preferences save themselves to the user's defaults unless told not to
        [[WebPreferences standardPreferences] setAutosaves:NO];
        [[WebPreferences standardPreferences] setPrivateBrowsingEnabled:YES];
        gEngine = [[EHWebKit1Engine engine] retain];
        for (size_t i = 0; i < sizeof kCases / sizeof kCases[0]; i++) {
            gCase = kCases[i].name;
            int before = gFailures;
            @autoreleasepool {
                @try { kCases[i].run(); }
                @catch (NSException *e) { CHECK(NO, @"%@", e); }
                CHECK([[NSApp windows] count] == 0);
            }
            printf("%s: %s\n", gCase, gFailures == before ? "ok" : "FAILED");
            fflush(stdout);
        }
    }
    return gFailures ? 1 : 0;
}
