// platform: 10.9 x86_64 -- WebKit1 views in no window, showing local HTML
// spec: electron/runtime/host/EHEngine.h -- what the host may count on from an engine, as EHWebKit1Engine keeps it
//
//   usage: engine PORT DIR
//     PORT  slow_server.py's; DIR  a scratch directory, which is also this program's home
//     RECAULK_ENGINE_DEFER=1 makes the engine answer a turn later, and then every case must pass too.
//   Exit 0: every case passed, and no window was ever made.
#import <netinet/in.h>
#import <mach-o/getsect.h>
#import <mach-o/ldsyms.h>
#import <objc/runtime.h>
#import <sys/socket.h>
#import <sys/time.h>
#import "dated_file.h"
#import "EHApp.h"
#import "EHChildMainProcess.h"
#import "EHIPCPayload+Wire.h"
#import "EHWebKit1Bridge.h"
#import "EHWebKit1Engine.h"
#import "EHWindow.h"
#import "WebKitLegacy.h"
#import "fake_node.h"
#import "leftovers.h"
#import "stand_in.h"

@interface WebPreferences (Engine)
+ (WebPreferences *)standardPreferences;
- (void)setAutosaves:(BOOL)autosaves;
- (void)setPrivateBrowsingEnabled:(BOOL)enabled;
@end
@interface WebView (Engine)
- (BOOL)drawsBackground;
- (id)UIDelegate;
- (void)_downloadURL:(NSURL *)url;
@end

static NSString *gServer, *gDirectory;
static const char *gCase = "main";
static int gFailures;
static const char *gNotRun;   // why the case did nothing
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

static BOOL gDefers;   // RECAULK_ENGINE_DEFER=1
// What is due by now: at once, or in the next few turns
static void settle(void) { if (gDefers) turn(0.1, nil); }

#pragma mark - The host's end

// Records what one view reports. A block, where there is one, answers or acts for the host.
@interface Host : NSObject <EHEngineViewDelegate> {
@public
    NSMutableArray *events, *messages, *frames;   // names; wires; EHFrameRefs
    NSString *finishedURL, *failedURL;
    NSError *failure;
    NSString *openURL;
    BOOL openViaLink;
    NSArray *files;
    void (^onMessage)(id<EHEngineView> view, NSString *wire);
    void (^onStart)(id<EHEngineView> view);
    void (^onFinish)(id<EHEngineView> view);
    void (^onSync)(id<EHEngineView> view, NSString *wire, void (^reply)(EHIPCPayload *));
    void (^onDialog)(id<EHEngineView> view, void (^decision)(BOOL));
    void (^onOpen)(id<EHEngineView> view);
    void (^onMenu)(id<EHEngineView> view);
    void (^onNavigate)(id<EHEngineView> view, void (^decision)(EHPolicy));
    EHPolicy forResponse;                         // what decideResponse: is answered
    void (^onChoose)(id<EHEngineView> view, NSDictionary *options, void (^decision)(NSArray *));
    BOOL intercepts;                              // whether requests below holds what the engine asks and says of them
    NSMutableArray *requests;                     // @[stage, details]
    NSMutableArray *loads;                        // "start 1": an event of a load, and its eventLoadNumber
    void (^onStage)(id<EHEngineView> view, NSString *stage);
    NSURLRequest *(^onRequest)(id<EHEngineView> view, NSURLRequest *request, NSString *stage, NSDictionary *details);
}
- (NSUInteger)count:(NSString *)event;
- (NSArray *)stagesOf:(NSString *)url;
- (NSDictionary *)detailsOf:(NSString *)stage url:(NSString *)url;
@end

@implementation Host
- (id)init {
    if (!(self = [super init])) return nil;
    events = [[NSMutableArray alloc] init];
    messages = [[NSMutableArray alloc] init];
    frames = [[NSMutableArray alloc] init];
    requests = [[NSMutableArray alloc] init];
    loads = [[NSMutableArray alloc] init];
    forResponse = EHPolicyAllow;
    return self;
}
- (void)dealloc {
    [events release]; [messages release]; [frames release]; [finishedURL release]; [failedURL release];
    [failure release]; [openURL release]; [files release];
    [onMessage release]; [onStart release];
    [onFinish release]; [onSync release]; [onDialog release]; [onOpen release]; [onMenu release]; [onNavigate release];
    [onChoose release]; [requests release]; [loads release]; [onRequest release]; [onStage release];
    [super dealloc];
}
- (NSUInteger)count:(NSString *)event {
    return [[events indexesOfObjectsPassingTest:^BOOL(id name, NSUInteger i, BOOL *stop) {
        return [name isEqual:event]; }] count];
}
- (void)note:(NSString *)event of:(id<EHEngineView>)view {
    [loads addObject:[NSString stringWithFormat:@"%@ %ld", event, (long)[view eventLoadNumber]]];
}
- (void)view:(id<EHEngineView>)view didReceiveMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame {
    [events addObject:@"message"];
    [messages addObject:[message wire]];
    [frames addObject:frame];
    if (onMessage) onMessage(view, [message wire]);
}
- (void)view:(id<EHEngineView>)view answerSyncMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame
       reply:(void (^)(EHIPCPayload *reply))reply {
    [events addObject:@"sync"];
    [messages addObject:[message wire]];
    [frames addObject:frame];
    if (onSync) onSync(view, [message wire], reply); else reply(nil);
}
- (void)view:(id<EHEngineView>)view preloadFailed:(NSString *)message { [events addObject:@"preloadFailed"]; }
- (void)viewDidStartLoading:(id<EHEngineView>)view {
    [events addObject:@"start"];
    [self note:@"start" of:view];
    if (onStart) onStart(view);
}
- (void)view:(id<EHEngineView>)view didCommitURL:(NSString *)url {
    [events addObject:@"commit"];
    [self note:@"commit" of:view];
}
- (void)view:(id<EHEngineView>)view didNavigateInPageToURL:(NSString *)url { [events addObject:@"inPage"]; }
- (void)view:(id<EHEngineView>)view willRedirectToURL:(NSString *)url { [events addObject:@"redirect"]; }
- (void)view:(id<EHEngineView>)view didFinishLoadOfURL:(NSString *)url {
    [events addObject:@"finish"];
    [self note:@"finish" of:view];
    [finishedURL release]; finishedURL = [url copy];
    if (onFinish) onFinish(view);
}
- (void)view:(id<EHEngineView>)view didFailLoadOfURL:(NSString *)url error:(NSError *)error {
    [events addObject:@"fail"];
    [self note:@"fail" of:view];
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
    decision:(void (^)(EHPolicy policy))decision { decision(forResponse); }
- (id<EHEngineView>)view:(id<EHEngineView>)view openRequested:(EHOpenRequest *)request {
    [events addObject:@"open"];
    [openURL release]; openURL = [[request url] copy];
    openViaLink = [request viaLink];
    CHECK([[request opener] viewId] == [view viewId]);
    if (onOpen) onOpen(view);
    return nil;
}
- (void)view:(id<EHEngineView>)view filesEntering:(NSArray *)paths {
    [events addObject:@"files"];
    [files release]; files = [paths copy];
}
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
- (NSArray *)view:(id<EHEngineView>)view menuItemsForContext:(NSDictionary *)context defaults:(NSArray *)items {
    [events addObject:@"menu"];
    if (onMenu) onMenu(view);
    return items;
}
- (void)viewWantsToClose:(id<EHEngineView>)view { [events addObject:@"wantsToClose"]; }
- (void)view:(id<EHEngineView>)view console:(NSDictionary *)entry { NSLog(@"console: %@", entry); }
- (void)view:(id<EHEngineView>)view decideRequest:(NSURLRequest *)request stage:(NSString *)stage
     details:(NSDictionary *)details decision:(void (^)(NSURLRequest *request))decision {
    if (intercepts) [requests addObject:@[stage, details]];
    decision(onRequest ? onRequest(view, request, stage, details) : request);
    decision(nil);   // a second answer is none
}
- (void)view:(id<EHEngineView>)view request:(NSString *)stage details:(NSDictionary *)details {
    if (intercepts) [requests addObject:@[stage, details]];
    if (onStage) onStage(view, stage);
}
// The stages that name a URL, in order
- (NSArray *)stagesOf:(NSString *)url {
    NSMutableArray *stages = [NSMutableArray array];
    for (NSArray *pair in requests) if ([pair[1][@"url"] isEqual:url]) [stages addObject:pair[0]];
    return stages;
}
- (NSDictionary *)detailsOf:(NSString *)stage url:(NSString *)url {
    for (NSArray *pair in requests) if ([pair[0] isEqual:stage] && [pair[1][@"url"] isEqual:url]) return pair[1];
    return nil;
}
@end

// One that leaves out what a delegate may leave out
@interface PlainHost : Host
@end
@implementation PlainHost
- (BOOL)respondsToSelector:(SEL)selector {
    return selector != @selector(view:menuItemsForContext:defaults:) && [super respondsToSelector:selector];
}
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
- (NSUInteger)webView:(WebView *)sender dragDestinationActionMaskForDraggingInfo:(id<NSDraggingInfo>)info;
- (void)webView:(WebView *)sender runOpenPanelForFileButtonWithResultListener:(id)listener;
- (void)webView:(WebView *)sender runOpenPanelForFileButtonWithResultListener:(id)listener
    allowMultipleFiles:(BOOL)allowMultiple;
- (void)webView:(WebView *)sender decidePolicyForNavigationAction:(NSDictionary *)action request:(NSURLRequest *)request
          frame:(WebFrame *)frame decisionListener:(id<WebPolicyDecisionListener>)listener;
- (WebView *)webView:(WebView *)sender createWebViewWithRequest:(NSURLRequest *)request;
- (NSArray *)webView:(WebView *)sender contextMenuItemsForElement:(NSDictionary *)element defaultMenuItems:(NSArray *)items;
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
static NSString *served(NSString *path) { return [gServer stringByAppendingString:path]; }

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
    if (gDefers) {   // the failure could only come after the close, and so never does
        host->onStart = [^(id<EHEngineView> from) { [from close]; } copy];
        [view loadURL:served(@"page")];   // not loadHTML:, which EHEngine.h excepts from a close at this moment
        CHECK(turn(5, ^BOOL { return [view closed]; }));
        quiet(host, view);
        CHECK([host->events isEqual:@[@"start"]], @"%@", host->events);
        return;
    }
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
    CHECK([host->events isEqual:before] && [[before lastObject] isEqual:gDefers ? @"finish" : @"start"], @"%@", host->events);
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
    settle();
    CHECK([held count] == 2, @"%@", held);
    if ([held count] != 2) return;
    NSString *(^told)(int) = ^NSString *(int i) { return ((Listener *)listeners[i])->told; };
    CHECK([told(0) isEqual:@""] && [told(1) isEqual:@""]);
    ((void (^)(EHPolicy))held[0])(EHPolicyAllow);
    ((void (^)(EHPolicy))held[0])(EHPolicyCancel);
    settle();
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
    settle();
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
        settle();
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
    settle();
    CHECK([late->told count] == 0 && [held count] == 2);
    if ([held count] != 2) return;
    ((void (^)(NSArray *))held[0])(paths);
    ((void (^)(NSArray *))held[0])(nil);
    settle();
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

static void edge_color(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    __block NSColor *color = nil;
    __block int times = 0;
    void (^completion)(NSColor *) = ^(NSColor *given) { times++; color = [[given retain] autorelease]; };
    // The colour's channels, 0 to 255, or "nil"
    NSString *(^edge)(void) = ^NSString *{
        times = 0;
        color = nil;
        [view edgeColorWithCompletion:completion];
        CHECK(times == (gDefers ? 0 : 1), @"%d completions at once", times);
        turn(5, ^BOOL { return times > 0; });
        settle();
        CHECK(times == 1, @"%d completions", times);
        if (!color) return @"nil";
        CGFloat channels[4];
        [[color colorUsingColorSpaceName:NSDeviceRGBColorSpace] getComponents:channels];
        return [NSString stringWithFormat:@"%.0f %.0f %.0f", channels[0] * 255, channels[1] * 255, channels[2] * 255];
    };
    BOOL (^near)(NSString *, int, int, int) = ^BOOL(NSString *got, int red, int green, int blue) {
        int is[3] = {-9, -9, -9};
        sscanf([got UTF8String], "%d %d %d", &is[0], &is[1], &is[2]);
        return abs(is[0] - red) <= 2 && abs(is[1] - green) <= 2 && abs(is[2] - blue) <= 2;
    };
    // The last row alone, and only its right end, is the colour; "right" is how far that ends from the edge
    NSString *(^page)(int) = ^NSString *(int right) {
        return [NSString stringWithFormat:@"<body style='margin:0'><style>div { position: fixed; bottom: 0; height: 1px }</style>"
            "<div style='left:0;width:200px;background:rgb(200,0,0)'></div>"
            "<div style='right:%dpx;width:60px;background:rgb(10,20,30)'></div>", right];
    };
    load(host, view, @"a", page(0));
    NSString *got = edge();
    CHECK(near(got, 10, 20, 30), @"%@", got);
    load(host, view, @"b", @"<body>word</body>");
    got = edge();
    CHECK(near(got, 255, 255, 255), @"%@", got);
    [(WebView *)[view view] setDrawsBackground:NO];
    load(host, view, @"c", @"<body>word</body>");
    CHECK([edge() isEqual:@"nil"], @"%@", color);
    load(host, view, @"d", page(20));   // as beside a rounded corner
    got = edge();
    CHECK(near(got, 10, 20, 30), @"%@", got);
    load(host, view, @"e", page(48));   // further in than that
    CHECK([edge() isEqual:@"nil"], @"%@", color);
    [(WebView *)[view view] setDrawsBackground:YES];
    load(host, view, @"f", page(0));
    times = 0;
    [view edgeColorWithCompletion:completion];
    [view close];
    CHECK(times == 1 && (color == nil) == gDefers, @"%d %@", times, color);
    CHECK([edge() isEqual:@"nil"], @"%@", color);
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
    turn(5, ^BOOL { return times > 1; });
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
+ (id)standIn_printOperationWithView:(NSView *)view;
@end
@implementation NSPrintOperation (Engine)
+ (id)standIn_printOperationWithView:(NSView *)view { return [[FakePrint new] autorelease]; }
@end

static void print_operation(void) {
    gPrinted = [[NSMutableArray alloc] init];
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>text</body>");
    __block int times = 0;
    __block BOOL printed = NO;
    void (^completion)(BOOL) = ^(BOOL given) { times++; printed = given; };
    [view printShowingPanel:YES completion:completion];
    settle();
    CHECK([gPrinted isEqual:(@[@YES, @"run"])] && times == 1 && printed, @"%@ %d", gPrinted, times);
    [gPrinted removeAllObjects];
    [view printShowingPanel:NO completion:completion];
    settle();
    CHECK([gPrinted isEqual:(@[@NO, @"run"])] && times == 2 && !printed, @"%@ %d", gPrinted, times);
    [gPrinted removeAllObjects];
    [view close];
    [view printShowingPanel:YES completion:completion];
    settle();
    CHECK([gPrinted count] == 0 && times == 3 && !printed, @"%@ %d", gPrinted, times);
}

static BOOL gCalling, gFreedInCall;
static int gFreed;
static void (*gViewDealloc)(id, SEL);
// In place of the view's dealloc: a view let go too soon is noted and its memory kept, so that a later use does no harm.
static void notedDealloc(id self, SEL command) {
    gFreed++;
    if (!gCalling) { gViewDealloc(self, command); return; }
    gFreedInCall = YES;
    [self close];
}

// spec: electron/runtime/host/EHApp.m askEngine: -- it holds neither page nor window, and either can go while WebKit or a
//       panel runs the loop: a page's timer calls sendSync, and Node destroys the window before it answers
static void view_lost_during_a_call(void) {
    for (NSString *what in @[@"print", @"evaluate", @"find", @"capture", @"PDF"]) {
        Host *host = [[Host new] autorelease];
        __block id<EHEngineView> view = nil;
        __block int times = 0, lost = 0;
        @autoreleasepool {
            view = [viewFor(host, 1, nil) retain];
            load(host, view, @"a", @"<body>word</body>");
            settle();
        }
        Class page = [[view view] class];
        Class document = [[(WebFrameView *)[[(WebView *)[view view] mainFrame] frameView] documentView] class];
        Method method = [what isEqual:@"print"] ? class_getInstanceMethod([FakePrint class], @selector(runOperation))
            : [what isEqual:@"evaluate"] ? class_getInstanceMethod(page, @selector(stringByEvaluatingJavaScriptFromString:))
            : [what isEqual:@"find"] ? class_getInstanceMethod(page, @selector(searchFor:direction:caseSensitive:wrap:))
            : [what isEqual:@"capture"] ? class_getInstanceMethod(page, @selector(cacheDisplayInRect:toBitmapImageRep:))
            : class_getInstanceMethod(document, @selector(dataWithPDFInsideRect:));
        Method dealloc = class_getInstanceMethod([(id)view class], @selector(dealloc));
        CHECK(method && dealloc, @"%@", what);
        if (!method || !dealloc) { [view close]; [view release]; continue; }
        // What WebKit or the panel would do meanwhile, in a pool of its own as the loop has; its result is nothing
        IMP real = method_setImplementation(method, imp_implementationWithBlock(^id(id receiver) {
            if (lost++) return nil;
            @autoreleasepool { [view close]; [view release]; }
            return nil;
        }));
        gViewDealloc = (void (*)(id, SEL))method_setImplementation(dealloc, (IMP)notedDealloc);
        gFreed = 0;
        gFreedInCall = NO;
        @autoreleasepool {
            gCalling = YES;
            if ([what isEqual:@"print"]) [view printShowingPanel:NO completion:^(BOOL printed) { times++; }];
            else if ([what isEqual:@"evaluate"])
                [view evaluate:@"1" inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) { times++; }];
            else if ([what isEqual:@"find"]) [view find:@"word" options:nil completion:^(BOOL found) { times++; }];
            else if ([what isEqual:@"capture"]) [view captureRect:NSZeroRect completion:^(NSBitmapImageRep *image) { times++; }];
            else [view PDFWithOptions:nil completion:^(NSData *pdf, NSError *error) { times++; }];
            gCalling = NO;
        }
        method_setImplementation(method, real);
        settle();
        method_setImplementation(dealloc, (IMP)gViewDealloc);
        CHECK(!gFreedInCall, @"%@: the view was freed inside its own method", what);
        CHECK(lost == 1 && gFreed == 1 && times == 1, @"%@: %d %d %d", what, lost, gFreed, times);
    }
}

static void freeze_one_view(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> first = viewFor(host, 1, nil), second = viewFor(host, 2, nil);
    NSView *parent = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 200)] autorelease];
    for (id<EHEngineView> view in @[first, second]) {
        [[view view] setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        [parent addSubview:[view view]];
    }
    CHECK(![first isFrozen]);
    [first setFrozen:YES];
    CHECK([first isFrozen] && ![second isFrozen]);
    [parent setFrameSize:NSMakeSize(400, 260)];
    CHECK(NSEqualRects([[second view] frame], NSMakeRect(0, 0, 400, 260)), @"%@", NSStringFromRect([[second view] frame]));
    // its size held, and its top left corner where it was
    CHECK(NSEqualRects([[first view] frame], NSMakeRect(0, 60, 300, 200)), @"%@", NSStringFromRect([[first view] frame]));
    [parent setFrameSize:NSMakeSize(420, 250)];
    CHECK(NSEqualRects([[first view] frame], NSMakeRect(0, 50, 300, 200)), @"%@", NSStringFromRect([[first view] frame]));
    [first setFrozen:NO];
    CHECK(![first isFrozen]);
    CHECK(NSEqualRects([[first view] frame], NSMakeRect(0, 0, 420, 250)), @"%@", NSStringFromRect([[first view] frame]));
    CHECK(NSEqualRects([[second view] frame], NSMakeRect(0, 0, 420, 250)), @"%@", NSStringFromRect([[second view] frame]));
    [first close];
    [second close];
}

// A drag over the page, with a pasteboard of its own
@interface Drag : NSObject { @public NSPasteboard *pasteboard; }
@end
@implementation Drag
- (NSPasteboard *)draggingPasteboard { return pasteboard; }
@end

static void files_entering(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    Drag *drag = [[Drag new] autorelease];
    drag->pasteboard = [NSPasteboard pasteboardWithUniqueName];
    [drag->pasteboard declareTypes:@[NSStringPboardType] owner:nil];
    [drag->pasteboard setString:@"text" forType:NSStringPboardType];
    id delegate = [(WebView *)[view view] UIDelegate];
    CHECK([delegate webView:(WebView *)[view view] dragDestinationActionMaskForDraggingInfo:(id)drag] == NSUIntegerMax);
    settle();
    CHECK([host->events count] == 0, @"%@", host->events);
    NSArray *paths = @[@"/etc/hosts", @"/etc/services"];
    [drag->pasteboard declareTypes:@[NSFilenamesPboardType] owner:nil];
    [drag->pasteboard setPropertyList:paths forType:NSFilenamesPboardType];
    CHECK([delegate webView:(WebView *)[view view] dragDestinationActionMaskForDraggingInfo:(id)drag] == NSUIntegerMax);
    settle();
    CHECK([host->files isEqual:paths], @"%@", host->files);
    [view close];
    [drag->pasteboard releaseGlobally];
}

#pragma mark - Requests and schemes

static NSURLRequest *requestFor(NSString *url) { return [NSURLRequest requestWithURL:[NSURL URLWithString:url]]; }

static void menu_items_unasked(void) {
    NSArray *items = @[[[[NSMenuItem alloc] initWithTitle:@"Copy" action:NULL keyEquivalent:@""] autorelease]];
    for (Class kind in @[[Host class], [PlainHost class]]) {
        Host *host = [[kind new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        NSArray *given = [(id)view webView:(WebView *)[view view] contextMenuItemsForElement:@{} defaultMenuItems:items];
        CHECK([given isEqual:items] && [host count:@"menu"] == (kind == [Host class]), @"%@ %@", given, host->events);
        [view close];
    }
}

// spec: EHEngine.h viewWantsToClose: -- WebKit1 doesn't tell the host of it
static void page_closes_itself(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>word</body>");
    value(view, @"window.close(); ''");
    turn(0.2, nil);
    CHECK([host->events count] && [host count:@"wantsToClose"] == 0 && ![view closed], @"%@", host->events);
    [view close];
}

#pragma mark - The number of a load

// The address of a page that never answers: something listens there, and takes no connection. close(*listening) ends it.
static NSString *silentURL(int *listening) {
    struct sockaddr_in address = {.sin_len = sizeof address, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t size = sizeof address;
    *listening = socket(AF_INET, SOCK_STREAM, 0);
    CHECK(bind(*listening, (struct sockaddr *)&address, size) == 0 && listen(*listening, 5) == 0
          && getsockname(*listening, (struct sockaddr *)&address, &size) == 0);
    return [NSString stringWithFormat:@"http://127.0.0.1:%d/silent", ntohs(address.sin_port)];
}

static NSString *nobodysURL(void);

static void load_numbers(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    // Acts, waits for one more of this event, and compares all the events since
    void (^expect)(NSString *, NSArray *, void (^)(void)) = ^(NSString *event, NSArray *wanted, void (^act)(void)) {
        NSUInteger before = [host count:event];
        act();
        CHECK(turn(10, ^BOOL { return [host count:event] > before; }), @"no %@: %@", event, host->loads);
        CHECK([host->loads isEqual:wanted], @"%@, not %@", host->loads, wanted);
        CHECK([view eventLoadNumber] == 0, @"%ld outside an event", (long)[view eventLoadNumber]);
        [host->loads removeAllObjects];
    };
    void (^link)(NSString *) = ^(NSString *url) {
        value(view, [NSString stringWithFormat:@"var a = document.createElement('a'); a.href = '%@'; "
            "document.body.appendChild(a); a.click(); ''", url]);
    };
    NSArray *none = @[@"start 0", @"commit 0", @"finish 0"];
    int listening;
    NSString *silent = silentURL(&listening), *page = served(@"page");

    expect(@"start", @[@"start 1"], ^{ [view loadURL:silent number:1]; });
    expect(@"finish", @[@"fail 1", @"start 2", @"commit 0", @"finish 2"], ^{ [view loadURL:page number:2]; });
    // What nobody numbered, though each is a load of a page that had a number
    expect(@"finish", none, ^{ link(served(@"page?link")); });
    expect(@"finish", @[@"start 3", @"commit 0", @"finish 3"], ^{ [view loadURL:page number:3]; });
    expect(@"finish", none, ^{ [view reloadIgnoringCache:NO]; });
    expect(@"finish", none, ^{ [view reloadIgnoringCache:YES]; });
    expect(@"finish", none, ^{ value(view, @"location.reload()"); });
    expect(@"finish", none, ^{ [view reloadInFreshPage]; });
    expect(@"finish", none, ^{ [view loadURL:served(@"page?plain")]; });
    expect(@"finish", none, ^{ CHECK([view goBack]); });
    // Its own end, and not that of what the page began instead
    expect(@"finish", @[@"start 4", @"commit 0", @"finish 4"], ^{ [view loadURL:served(@"redirect") number:4]; });
    expect(@"fail", @[@"start 5", @"fail 5"], ^{ [view loadURL:nobodysURL() number:5]; });
    expect(@"finish", @[@"start 6", @"fail 6", @"start 0", @"commit 0", @"finish 0"], ^{
        [view loadURL:silent number:6];
        CHECK(turn(5, ^BOOL { return [host->loads count] == 1; }));
        link(page);
    });
    // One that never started: a place in the page that is shown
    expect(@"inPage", @[], ^{ [view loadURL:[page stringByAppendingString:@"#there"] number:7]; });
    expect(@"finish", none, ^{ link(served(@"page?after")); });
    // One replaced before it started, and one begun inside another's event
    __block void (^held)(EHPolicy) = nil;
    host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {
        if (held) decision(EHPolicyAllow); else held = [decision copy];
    } copy];
    [view loadURL:page number:8];
    settle();
    expect(@"finish", @[@"start 9", @"commit 0", @"finish 9"], ^{ [view loadURL:page number:9]; });
    held(EHPolicyAllow);
    [held release];
    turn(0.1, nil);
    CHECK([host->loads count] == 0, @"%@", host->loads);
    __block NSInteger after = -1;
    host->onFinish = [^(id<EHEngineView> from) {
        if (after >= 0) return;
        [from loadURL:page number:11];
        after = [from eventLoadNumber];
    } copy];
    [view loadURL:page number:10];
    CHECK(turn(10, ^BOOL { return [[host->loads lastObject] isEqual:@"finish 11"]; }), @"%@", host->loads);
    CHECK(after == 10, @"%ld", (long)after);
    CHECK([host->loads isEqual:(@[@"start 10", @"commit 0", @"finish 10", @"start 11", @"commit 0", @"finish 11"])], @"%@", host->loads);
    [view close];
    close(listening);
}

// On a port that was free a moment ago
static NSString *nobodysURL(void) {
    struct sockaddr_in address = {.sin_len = sizeof address, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t size = sizeof address;
    int s = socket(AF_INET, SOCK_STREAM, 0);
    CHECK(bind(s, (struct sockaddr *)&address, size) == 0 && getsockname(s, (struct sockaddr *)&address, &size) == 0);
    close(s);
    return [NSString stringWithFormat:@"http://127.0.0.1:%d/none", ntohs(address.sin_port)];
}

static void request_stages(void) {
    Host *host = [[Host new] autorelease];
    host->intercepts = YES;
    id<EHEngineView> view = viewFor(host, 1, nil);
    NSString *page = served(@"page");
    show(host, view, page);
    CHECK([[host stagesOf:page] isEqual:(@[@"beforeRequest", @"beforeSendHeaders", @"sendHeaders", @"headersReceived",
                                           @"responseStarted", @"completed"])], @"%@", [host stagesOf:page]);
    NSDictionary *before = [host detailsOf:@"beforeRequest" url:page], *after = [host detailsOf:@"headersReceived" url:page];
    CHECK([before[@"method"] isEqual:@"GET"]
          && [before[@"requestHeaders"] isKindOfClass:[NSDictionary class]], @"%@", before);
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- it adds headers to a page's own request first, which is then not the one its
    //           data source names; so webRequest has always been told "xhr" of it, and "mainFrame" only of its response
    CHECK([before[@"resourceType"] isEqual:@"xhr"] && [after[@"resourceType"] isEqual:@"mainFrame"], @"%@ %@", before, after);
    CHECK([after[@"statusCode"] isEqual:@200] && [after[@"responseHeaders"][@"Content-Type"] isEqual:@"text/html"], @"%@", after);
    CHECK([before[@"requestId"] length] && [before[@"requestId"] isEqual:after[@"requestId"]]);
    CHECK([[host detailsOf:@"completed" url:page][@"requestId"] isEqual:before[@"requestId"]]);
    [host->requests removeAllObjects];
    NSString *nobody = nobodysURL();
    [view loadURL:nobody];
    CHECK(turn(10, ^BOOL { return [host count:@"fail"] == 1; }));
    CHECK([[host stagesOf:nobody] isEqual:(@[@"beforeRequest", @"beforeSendHeaders", @"sendHeaders"])], @"%@", host->requests);
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- the data source of a page that never arrived names no URL by now
    NSArray *last = [host->requests lastObject];
    CHECK([last[0] isEqual:@"errorOccurred"] && [last[1][@"url"] isEqual:@""] && [last[1][@"error"] length], @"%@", last);
    CHECK([last[1][@"requestId"] isEqual:[host detailsOf:@"sendHeaders" url:nobody][@"requestId"]]);
    [view close];
}

// spec: EHEngine.h decideRequest: -- nil cancels, and then the engine asks and says nothing more of that request
static void request_cancelled(void) {
    for (NSString *stage in @[@"beforeRequest", @"beforeSendHeaders"]) {
        Host *host = [[Host new] autorelease];
        host->intercepts = YES;
        NSString *image = served(@"page?image");
        host->onRequest = [^NSURLRequest *(id<EHEngineView> from, NSURLRequest *request, NSString *asked, NSDictionary *details) {
            return [asked isEqual:stage] && [details[@"url"] isEqual:image] ? nil : request;
        } copy];
        id<EHEngineView> view = viewFor(host, 1, nil);
        // the page still finishes, which a request dropped by WebKit would prevent
        load(host, view, @"a", [NSString stringWithFormat:@"<img src='%@'>", image]);
        NSArray *asked = [stage isEqual:@"beforeRequest"] ? @[stage] : @[@"beforeRequest", stage];
        CHECK([[host stagesOf:image] isEqual:asked], @"%@", host->requests);
        CHECK([[host stagesOf:@"data:text/plain,"] indexOfObject:@"sendHeaders"] == NSNotFound, @"%@", host->requests);
        [view close];
    }
}

static void request_redirected(void) {
    Host *host = [[Host new] autorelease];
    host->intercepts = YES;
    NSString *from = served(@"slow.bin"), *to = served(@"page.png");
    host->onRequest = [^NSURLRequest *(id<EHEngineView> view, NSURLRequest *request, NSString *stage, NSDictionary *details) {
        if (![stage isEqual:@"beforeRequest"] || ![details[@"url"] isEqual:from]) return request;
        NSMutableURLRequest *moved = [[request mutableCopy] autorelease];
        [moved setURL:[NSURL URLWithString:to]];
        return moved;
    } copy];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, from);
    CHECK([value(view, @"document.body.innerText") isEqual:@"page"], @"%@", value(view, @"document.body.innerText"));
    CHECK([[host stagesOf:from] isEqual:@[@"beforeRequest"]], @"%@", host->requests);
    CHECK([[host detailsOf:@"beforeRequest" url:from][@"resourceType"] isEqual:@"xhr"]);
    // the details are the new request's
    CHECK([[host detailsOf:@"beforeSendHeaders" url:to][@"resourceType"] isEqual:@"image"], @"%@", host->requests);
    CHECK([host detailsOf:@"sendHeaders" url:to] != nil, @"%@", host->requests);
    [view close];
}

// What WebKit is given for a request, asked of the view directly, as WebKit asks
static NSMutableArray *gGiven;
static NSURLRequest *(*gWillSend)(id, SEL, WebView *, id, NSURLRequest *, NSURLResponse *, WebDataSource *);
static NSURLRequest *willSend(id self, SEL command, WebView *sender, id identifier, NSURLRequest *request,
                              NSURLResponse *redirect, WebDataSource *source) {
    NSURLRequest *given = gWillSend(self, command, sender, identifier, request, redirect, source);
    [gGiven addObject:@[[[request URL] absoluteString], given ? [[given URL] absoluteString] : @"nil"]];
    return given;
}

// spec: EHEngine.h close -- a decision whose view is closed, or whose load is stopped or replaced meanwhile, is not used
static void request_load_lost(void) {
    Class class = NSClassFromString(@"EHWebKit1Requests");
    SEL selector = @selector(webView:resource:willSendRequest:redirectResponse:fromDataSource:);
    Method method = class_getInstanceMethod(class, selector);
    CHECK(method != NULL);
    if (!method) return;
    gWillSend = (void *)method_setImplementation(method, (IMP)willSend);
    gGiven = [[NSMutableArray alloc] init];
    NSString *page = served(@"page"), *other = @"data:text/html,other";
    for (NSString *stage in @[@"beforeRequest", @"beforeSendHeaders"])
        for (NSString *what in @[@"close", @"stop", @"load"])
            for (int cancelled = 0; cancelled < 2; cancelled++) {
                Host *host = [[Host new] autorelease];
                NSString *name = [NSString stringWithFormat:@"%@ in %@, cancelled %d", what, stage, cancelled];
                host->intercepts = YES;
                [gGiven removeAllObjects];
                __block BOOL acted = NO;
                __block NSUInteger events = 0, stages = 0;
                host->onRequest = [^NSURLRequest *(id<EHEngineView> from, NSURLRequest *request, NSString *asked, NSDictionary *details) {
                    if (acted || ![asked isEqual:stage]) return request;
                    acted = YES;
                    if ([what isEqual:@"close"]) [from close];
                    else if ([what isEqual:@"stop"]) [from stop];
                    else [from loadURL:other];
                    events = [host->events count];
                    stages = [[host stagesOf:page] count];
                    return cancelled ? nil : request;
                } copy];
                @autoreleasepool {
                    id<EHEngineView> view = viewFor(host, 1, nil);
                    [view loadURL:page];
                    if ([what isEqual:@"load"]) CHECK(turn(10, ^BOOL { return [host count:@"finish"] == 1; }), @"%@", name);
                    else turn(0.3, nil);
                    CHECK(acted && [[host stagesOf:page] count] == stages, @"%@: %@", name, [host stagesOf:page]);
                    CHECK([gGiven containsObject:(@[page, @"nil"])], @"%@: %@", name, gGiven);
                    if ([what isEqual:@"load"]) CHECK([host->finishedURL isEqual:other], @"%@: %@", name, host->finishedURL);
                    // a stop is told of as a failure: at once, or later. A close is not, or no later.
                    else CHECK([host->events count] == events + (gDefers && [what isEqual:@"stop"]), @"%@: %@", name, host->events);
                    [view close];
                }
            }
    method_setImplementation(method, (IMP)gWillSend);
}

// spec: EHEngine.h close -- a response is told of in two stages, and the first can close the view
static void close_inside_headers_received(void) {
    Host *host = [[Host new] autorelease];
    host->intercepts = YES;
    host->onStage = [^(id<EHEngineView> from, NSString *stage) { if ([stage isEqual:@"headersReceived"]) [from close]; } copy];
    id<EHEngineView> view = viewFor(host, 1, nil);
    [view loadURL:served(@"page")];
    CHECK(turn(10, ^BOOL { return [view closed]; }));
    turn(0.3, nil);
    NSArray *stages = [host stagesOf:served(@"page")];
    CHECK([stages containsObject:@"headersReceived"] && ![stages containsObject:@"responseStarted"], @"%@", stages);
}

// The engine's delegate
@interface Owner : NSObject <EHEngineDelegate> {
@public
    NSMutableArray *schemeRequests;
    id<EHEngineDownloadDelegate> fetcher;   // given to each download the engine starts
    id<EHEngineDownload> download;          // the last of those, and its view
    id<EHEngineView> from;
    int started;
    BOOL askedOnMain;                       // whether any of schemeRequests came on the main thread
}
@end
@implementation Owner
- (id)init { if ((self = [super init])) schemeRequests = [[NSMutableArray alloc] init]; return self; }
- (void)dealloc { [schemeRequests release]; [download release]; [from release]; [super dealloc]; }
- (void)engine:(id<EHEngine>)engine startedSchemeRequest:(NSDictionary *)request {
    @synchronized (self) {
        [schemeRequests addObject:request];
        askedOnMain |= [NSThread isMainThread];
    }
}
- (void)engine:(id<EHEngine>)engine startedDownload:(id<EHEngineDownload>)begun inView:(id<EHEngineView>)view {
    started++;
    [download release]; download = [begun retain];
    [from release]; from = [view retain];
    [begun setDelegate:fetcher];
}
@end

static void scheme_request(void) {
    Owner *owner = [[Owner new] autorelease];
    [gEngine setDelegate:owner];
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, @"about:blank");
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    CHECK(store && [gEngine dataStoreForPartition:nil] == store && [gEngine dataStoreForPartition:@"persist:x"] == store);
    CHECK(![store handlesScheme:@"unit"] && ![store handlesScheme:nil]);
    CHECK([store registerScheme:@"Unit" privileges:[NSSet set]]);
    CHECK([store handlesScheme:@"unit"] && [store handlesScheme:@"UNIT"]);
    NSUInteger (^asked)(void) = ^NSUInteger { @synchronized (owner) { return [owner->schemeRequests count]; } };
    NSUInteger before = [host count:@"finish"];
    [view loadURL:@"unit://host/a?b"];
    CHECK(turn(10, ^BOOL { return asked() == 1; }), @"%@", host->events);
    // spec: EHWebKit1Engine.h -- so it is never inside a call of the host's, and is not made to wait
    CHECK(!owner->askedOnMain);
    NSDictionary *request = [owner->schemeRequests lastObject];
    CHECK([request[@"url"] isEqual:@"unit://host/a?b"] && [request[@"method"] isEqual:@"GET"] && [request[@"scheme"] isEqual:@"unit"]
          && [request[@"headers"] isKindOfClass:[NSDictionary class]], @"%@", request);
    [gEngine completeSchemeRequest:@-1 with:@{}];   // no such request
    [gEngine completeSchemeRequest:request[@"requestId"] with:@{@"data": @"PGI+aGVsbG88L2I+", @"mimeType": @"text/html"}];
    CHECK(turn(10, ^BOOL { return [host count:@"finish"] > before; }), @"%@", host->events);
    CHECK([value(view, @"document.body.innerHTML") isEqual:@"<b>hello</b>"], @"%@", value(view, @"document.body.innerHTML"));
    [store unregisterScheme:@"unit"];
    CHECK(![store handlesScheme:@"unit"]);
    [view loadURL:@"unit://host/again"];
    turn(0.3, nil);
    CHECK(asked() == 1);
    [view close];
    [gEngine setDelegate:nil];
}

#pragma mark - Downloads

// Records what one download reports, and says where it goes
@interface Fetcher : NSObject <EHEngineDownloadDelegate> {
@public
    NSMutableArray *events;    // each once, however often it comes
    NSString *path, *name;
    BOOL overwrite, holds;     // holds: the decision is kept in "later"
    void (^later)(NSString *, BOOL);
    void (^onDecide)(id<EHEngineDownload> download);
    NSURLResponse *response;
    unsigned long long bytes;
    NSError *failure;
}
@end
@implementation Fetcher
- (id)init { if ((self = [super init])) events = [[NSMutableArray alloc] init]; return self; }
- (void)dealloc {
    [events release]; [path release]; [name release]; [later release]; [onDecide release]; [response release]; [failure release];
    [super dealloc];
}
- (void)note:(NSString *)event { if (![events containsObject:event]) [events addObject:event]; }
- (BOOL)ended { return [events containsObject:@"finish"] || [events containsObject:@"fail"]; }
- (void)downloadDidBegin:(id<EHEngineDownload>)download { [self note:@"begin"]; }
- (void)download:(id<EHEngineDownload>)download didReceiveResponse:(NSURLResponse *)given {
    [self note:@"response"];
    [response release]; response = [given retain];
}
- (void)download:(id<EHEngineDownload>)download didReceiveBytes:(NSUInteger)length {
    [self note:@"bytes"];
    bytes += length;
}
- (void)download:(id<EHEngineDownload>)download decideDestinationForName:(NSString *)suggested
        decision:(void (^)(NSString *path, BOOL overwrite))decision {
    [self note:@"decide"];
    [name release]; name = [suggested copy];
    if (onDecide) onDecide(download);
    if (holds) { later = [decision copy]; return; }
    decision(path, overwrite);
    decision(@"/nonexistent/second", NO);   // a second answer is none
}
- (void)downloadDidFinish:(id<EHEngineDownload>)download { [self note:@"finish"]; }
- (void)download:(id<EHEngineDownload>)download didFailWithError:(NSError *)error {
    [self note:@"fail"];
    [failure release]; failure = [error retain];
}
@end

static Fetcher *fetcherTo(NSString *file) {
    Fetcher *fetcher = [[Fetcher new] autorelease];
    fetcher->path = [[gDirectory stringByAppendingPathComponent:file] retain];
    return fetcher;
}
// spec: this machine may be someone's desktop -- no download here reads or writes cookies
static NSMutableURLRequest *fetchRequest(NSString *name) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:served(name)]
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:10];
    [request setHTTPShouldHandleCookies:NO];
    return request;
}
static id<EHEngineDownload> fetch(NSString *name, Fetcher *fetcher) {
    id<EHEngineDownload> download = [[gEngine dataStoreForPartition:nil] downloadRequest:fetchRequest(name)];
    CHECK([[download url] isEqual:served(name)], @"%@", [download url]);
    CHECK([fetcher->events count] == 0);
    [download setDelegate:fetcher];
    return download;
}
static NSData *wholeFile(void) {   // slow_server.py's
    NSMutableData *data = [NSMutableData data];
    for (int i = 0; i < 64 * 1024; i++) {
        char line[16];
        [data appendBytes:line length:(NSUInteger)snprintf(line, sizeof line, "%07d\n", i)];
    }
    return data;
}
static NSData *fileAt(NSString *path) { return [NSData dataWithContentsOfFile:path]; }

static void download_events(void) {
    Fetcher *fetcher = fetcherTo(@"events.bin");
    fetch(@"whole.bin", fetcher);
    CHECK(turn(10, ^BOOL { return [fetcher ended]; }), @"%@", fetcher->events);
    NSArray *events = fetcher->events;
    CHECK([events count] == 5 && [events[0] isEqual:@"begin"] && [events[1] isEqual:@"response"]
          && [[events lastObject] isEqual:@"finish"] && [events containsObject:@"decide"], @"%@ %@", events, fetcher->failure);
    CHECK([(NSHTTPURLResponse *)fetcher->response statusCode] == 200, @"%@", fetcher->response);
    CHECK([fetcher->name isEqual:@"whole.bin"], @"%@", fetcher->name);
    CHECK(fetcher->bytes == [wholeFile() length], @"%llu", fetcher->bytes);
    CHECK([fileAt(fetcher->path) isEqual:wholeFile()]);
}

// WebKit1 can't wait for the answer. The host hears that, not that a file it didn't place is finished.
static void download_decided_too_late(void) {
    Fetcher *fetcher = fetcherTo(@"late.bin");
    fetcher->holds = YES;
    fetch(@"whole.bin", fetcher);
    CHECK(turn(10, ^BOOL { return [fetcher ended]; }), @"%@", fetcher->events);
    CHECK(fetcher->later && [fetcher->failure code] == NSURLErrorCannotCreateFile, @"%@", fetcher->events);
    if (fetcher->later) fetcher->later(fetcher->path, NO);
    turn(0.3, nil);
    CHECK(![fetcher->events containsObject:@"finish"] && !fileAt(fetcher->path), @"%@", fetcher->events);
}

static void download_overwrites_only_if_told(void) {
    for (int overwrite = 0; overwrite < 2; overwrite++) {
        Fetcher *fetcher = fetcherTo(@"there.bin");
        [[NSData dataWithBytes:"old" length:3] writeToFile:fetcher->path atomically:NO];
        fetcher->overwrite = overwrite;
        fetch(@"whole.bin", fetcher);
        CHECK(turn(10, ^BOOL { return [fetcher ended]; }), @"%@", fetcher->events);
        CHECK([fileAt(fetcher->path) length] == (overwrite ? [wholeFile() length] : 3), @"overwrite %d: %@", overwrite,
              fetcher->events);
    }
}

// Against a file that would arrive: another download of it, begun later, does.
static void download_nil_path_cancels(void) {
    Fetcher *fetcher = [[Fetcher new] autorelease];
    __block unsigned long long before = 0;   // what came before it was asked
    fetcher->onDecide = [^(id<EHEngineDownload> asking) { before = fetcher->bytes; } copy];
    id<EHEngineDownload> download = fetch(@"whole.bin", fetcher);
    CHECK(turn(10, ^BOOL { return [fetcher->events containsObject:@"decide"]; }), @"%@", fetcher->events);
    Fetcher *other = fetcherTo(@"other.bin");
    fetch(@"whole.bin", other);
    CHECK(turn(10, ^BOOL { return [other ended]; }), @"%@", other->events);
    turn(0.3, nil);
    CHECK(![fetcher ended] && fetcher->bytes == before, @"%@ %llu %llu", fetcher->events, before, fetcher->bytes);
    __block int times = 0;
    [download cancelWithResumeData:^(NSData *data) { times++; }];
    CHECK(turn(5, ^BOOL { return times > 0; }) && times == 1);
}

// The delegate cancels inside the event, and doesn't answer it: it asked for this end, so it hears of no failure.
static void download_cancelled_unanswered(void) {
    Fetcher *fetcher = fetcherTo(@"unanswered.bin");
    fetcher->holds = YES;
    __block int times = 0;
    fetcher->onDecide = [^(id<EHEngineDownload> download) {
        [download cancelWithResumeData:^(NSData *data) { times++; }];
    } copy];
    fetch(@"slow.bin", fetcher);
    CHECK(turn(10, ^BOOL { return times > 0; }), @"%@", fetcher->events);
    turn(0.3, nil);
    CHECK(times == 1 && ![fetcher ended], @"%d %@ %@", times, fetcher->events, fetcher->failure);
}

// The delegate cancels inside the event, and answers it all the same.
static void download_cancelled_while_deciding(void) {
    Fetcher *fetcher = fetcherTo(@"cancelled.bin");
    __block int times = 0;
    fetcher->onDecide = [^(id<EHEngineDownload> download) {
        [download cancelWithResumeData:^(NSData *data) { times++; }];
    } copy];
    fetch(@"slow.bin", fetcher);
    CHECK(turn(10, ^BOOL { return times > 0; }), @"%@", fetcher->events);
    turn(0.3, nil);
    CHECK(times == 1 && ![fetcher ended], @"%d %@", times, fetcher->events);
    CHECK(![[NSFileManager defaultManager] fileExistsAtPath:fetcher->path]);
}

// It goes on at the end of the file it is given. It asks for no destination, and tells of no response.
static void download_resumed(void) {
    Fetcher *fetcher = fetcherTo(@"dated.bin");
    gDatedRequests = 0;
    id<EHEngineDownload> download = [[gEngine dataStoreForPartition:nil] downloadRequest:requestFor(@"http://dated.invalid/dated.bin")];
    [download setDelegate:fetcher];
    CHECK(turn(10, ^BOOL { return [fileAt(fetcher->path) length] >= 65536; }), @"%@", fetcher->events);
    CHECK(gDatedRequests == 1, @"%d", gDatedRequests);
    __block NSData *offered = nil;
    [download cancelWithResumeData:^(NSData *data) { offered = [data retain]; }];
    turn(5, ^BOOL { return offered != nil; });
    CHECK(offered != nil);
    if (!offered || gDatedRequests != 1) return;
    Fetcher *rest = fetcherTo(@"elsewhere.bin");   // where it would go if it were asked
    id<EHEngineDownload> second = [[gEngine dataStoreForPartition:nil] resumeDownload:offered path:fetcher->path];
    CHECK([[second url] isEqual:@"http://dated.invalid/dated.bin"], @"%@", [second url]);
    [second setDelegate:rest];
    CHECK(turn(10, ^BOOL { return [rest ended]; }), @"%@", rest->events);
    CHECK([rest->events isEqual:(@[@"begin", @"bytes", @"finish"])] && gDatedRequests == 2, @"%@ %@", rest->events, rest->failure);
    CHECK(rest->bytes == [wholeFile() length] - 65536, @"%llu", rest->bytes);
    CHECK([fileAt(fetcher->path) isEqual:wholeFile()] && !fileAt(rest->path));
    [offered release];
}

// NSURLDownload offers nothing to resume from when the server names no date; then the host asks for the missing range.
static void download_cancel_then_resume(void) {
    Fetcher *fetcher = fetcherTo(@"resumed.bin");
    id<EHEngineDownload> download = fetch(@"slow.bin", fetcher);
    CHECK(turn(10, ^BOOL { return [fileAt(fetcher->path) length] > 0; }), @"%@", fetcher->events);
    __block int times = 0;
    __block NSData *offered = nil;
    [download cancelWithResumeData:^(NSData *data) { times++; offered = [data retain]; }];
    CHECK(turn(5, ^BOOL { return times > 0; }) && times == 1 && ![fetcher ended], @"%d %@", times, fetcher->events);
    NSData *kept = fileAt(fetcher->path);
    CHECK([kept length] && [kept isEqual:[wholeFile() subdataWithRange:NSMakeRange(0, [kept length])]], @"%lu bytes",
          (unsigned long)[kept length]);
    printf("  resume data: %s\n", offered ? "offered" : "none");
    Fetcher *rest = fetcherTo(offered ? @"resumed.bin" : @"resumed.part");
    id<EHEngineDownload> second = nil;
    if (offered) second = [[gEngine dataStoreForPartition:nil] resumeDownload:offered path:rest->path];
    else {
        NSMutableURLRequest *request = fetchRequest(@"slow.bin");
        [request setValue:[NSString stringWithFormat:@"bytes=%lu-", (unsigned long)[kept length]] forHTTPHeaderField:@"Range"];
        second = [[gEngine dataStoreForPartition:nil] downloadRequest:request];
    }
    CHECK(second != nil && second != download);
    [second setDelegate:rest];
    CHECK(turn(10, ^BOOL { return [rest ended]; }), @"%@", rest->events);
    NSMutableData *all = [NSMutableData data];
    if (!offered) [all appendData:kept];
    [all appendData:fileAt(rest->path) ?: [NSData data]];
    CHECK([all isEqual:wholeFile()], @"%@ %@", rest->events, rest->failure);
    [offered release];
}

// slow_server.py never sends the rest of this file, so only the client can end the connection.
static void download_without_delegate(void) {
    NSMutableURLRequest *request = fetchRequest(@"undelegated.bin");
    [request setTimeoutInterval:100];   // which would end it too
    [[gEngine dataStoreForPartition:nil] downloadRequest:request];
    NSString *closed = nil;
    for (int i = 0; i < 20 && ![closed isEqual:@"yes"]; i++) {
        turn(0.25, nil);   // measured: asked without a pause, the server is all that this thread hears of
        NSData *answer = [NSURLConnection sendSynchronousRequest:fetchRequest(@"closed/undelegated.bin") returningResponse:NULL
                                                           error:NULL];
        closed = [[[NSString alloc] initWithData:answer encoding:NSUTF8StringEncoding] autorelease];
    }
    CHECK([closed isEqual:@"yes"], @"it goes on: %@", closed);
}

// Content the view cannot show: the engine starts the download, and names the view.
static void response_download(void) {
    Fetcher *fetcher = fetcherTo(@"response.bin");
    Owner *owner = [[Owner new] autorelease];
    owner->fetcher = fetcher;
    [gEngine setDelegate:owner];
    Host *host = [[Host new] autorelease];
    host->forResponse = EHPolicyDownload;
    id<EHEngineView> view = viewFor(host, 1, nil);
    [view loadURL:served(@"whole.bin")];
    CHECK(turn(10, ^BOOL { return [fetcher ended]; }), @"%@ %@", host->events, fetcher->events);
    CHECK(owner->started == 1 && owner->from == view, @"%d", owner->started);
    CHECK([[owner->download url] isEqual:served(@"whole.bin")], @"%@", [owner->download url]);
    CHECK([fileAt(fetcher->path) isEqual:wholeFile()], @"%@", fetcher->events);
    [gEngine setDelegate:nil];
}

static void download_survives_close(void) {
    Fetcher *fetcher = fetcherTo(@"survives.bin");
    Owner *owner = [[Owner new] autorelease];
    owner->fetcher = fetcher;
    [gEngine setDelegate:owner];
    Host *host = [[Host new] autorelease];
    host->forResponse = EHPolicyDownload;
    @autoreleasepool {
        id<EHEngineView> view = viewFor(host, 1, nil);
        fetcher->onDecide = [^(id<EHEngineDownload> download) { [owner->from close]; } copy];
        [view loadURL:served(@"whole.bin")];
        CHECK(turn(10, ^BOOL { return [fetcher->events containsObject:@"decide"]; }), @"%@ %@", host->events, fetcher->events);
        CHECK([view closed]);
        [owner->from release]; owner->from = nil;
    }
    CHECK(turn(10, ^BOOL { return [fetcher ended]; }), @"%@", fetcher->events);
    CHECK([fileAt(fetcher->path) isEqual:wholeFile()], @"%@", fetcher->events);
    [gEngine setDelegate:nil];
}

// One that WebKit starts by itself, as for "Download Linked File": the engine is told neither its view nor its address.
static void webkit_download(void) {
    Fetcher *fetcher = fetcherTo(@"webkit.bin");
    Owner *owner = [[Owner new] autorelease];
    owner->fetcher = fetcher;
    [gEngine setDelegate:owner];
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, @"about:blank");
    [(WebView *)[view view] _downloadURL:[NSURL URLWithString:served(@"whole.bin")]];
    CHECK(turn(10, ^BOOL { return [fetcher ended]; }), @"%d %@", owner->started, fetcher->events);
    CHECK(owner->started == 1 && !owner->from && [[owner->download url] isEqual:@""], @"%d", owner->started);
    CHECK([[fetcher->events firstObject] isEqual:@"begin"] && [fileAt(fetcher->path) isEqual:wholeFile()], @"%@", fetcher->events);
    [view close];
    [gEngine setDelegate:nil];
}

// A download that does nothing by itself, not even answer a cancel, unless told to report a failure inside it
@interface IdleDownload : NSObject <EHEngineDownload> { @public void (^cancelled)(NSData *); BOOL failsInside; }
@end
@implementation IdleDownload
@synthesize delegate = _delegate;
- (void)dealloc { [cancelled release]; [super dealloc]; }
- (NSString *)url { return @""; }
- (void)cancelWithResumeData:(void (^)(NSData *resumeData))completion {
    [cancelled release]; cancelled = [completion copy];
    if (failsInside) [_delegate download:self didFailWithError:
        [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]];
}
@end

// The engine and its downloads may outlive the app object, and hold no reference to it.
static void app_goes_first(void) {
    EHApp *app = [[EHApp alloc] init];
    id<EHEngine> engine = [[object_getIvar(app, class_getInstanceVariable([EHApp class], "_engine")) retain] autorelease];
    IdleDownload *download = [[IdleDownload new] autorelease];
    [app engine:engine startedDownload:download inView:nil];
    CHECK([engine delegate] == app && [download delegate] == app);
    [app release];
    CHECK([engine delegate] == nil && [download delegate] == nil);
}

#pragma mark - Cache and cookies

static void cache(void) {   // main's, which is nobody else's
    NSURLRequest *request = requestFor(kBase);
    NSURLResponse *response = [[[NSURLResponse alloc] initWithURL:[request URL] MIMEType:@"text/plain"
        expectedContentLength:1 textEncodingName:nil] autorelease];
    [[NSURLCache sharedURLCache] setMemoryCapacity:1 << 20];
    [[NSURLCache sharedURLCache] storeCachedResponse:[[[NSCachedURLResponse alloc] initWithResponse:response
        data:[NSData dataWithBytes:"x" length:1]] autorelease] forRequest:request];
    CHECK([[NSURLCache sharedURLCache] cachedResponseForRequest:request] != nil);
    __block int times = 0;
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    [store cacheSizeWithCompletion:^(unsigned long long bytes) {
        times++;
        CHECK(bytes == [[NSURLCache sharedURLCache] currentDiskUsage], @"%llu", bytes);
    }];
    CHECK(turn(5, ^BOOL { return times > 0; }) && times == 1);
    [store clearCacheWithCompletion:^{ times++; }];
    CHECK(turn(5, ^BOOL { return times > 1; }) && times == 2);
    CHECK([[NSURLCache sharedURLCache] cachedResponseForRequest:request] == nil);
    [[NSURLCache sharedURLCache] setMemoryCapacity:0];
}

static NSArray *cookiesFor(NSDictionary *filter) {
    __block NSArray *found = nil;
    [[gEngine dataStoreForPartition:nil] cookiesMatching:filter completion:^(NSArray *cookies) { found = [cookies retain]; }];
    CHECK(turn(5, ^BOOL { return found != nil; }));
    return [found autorelease];
}

// Set, get by URL, name and domain, change, remove; and what the observer hears of each
static void useCookies(void) {
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    NSMutableArray *changes = [NSMutableArray array];
    __block int answered = 0;
    __block NSString *failure = nil;
    void (^set)(NSDictionary *) = ^(NSDictionary *details) {
        int before = answered;
        [store setCookie:details completion:^(NSString *error) { answered++; failure = [[error copy] autorelease]; }];
        CHECK(turn(5, ^BOOL { return answered > before; }) && answered == before + 1);
    };
    // the one change that the observer is told of, once, since the last call
    NSDictionary *(^change)(void) = ^NSDictionary * {
        turn(5, ^BOOL { return [changes count] > 0; });
        turn(0.2, nil);
        CHECK([changes count] == 1, @"%@", changes);
        NSDictionary *one = [[[changes firstObject] retain] autorelease];
        [changes removeAllObjects];
        return one;
    };
    [store setCookieObserver:^(NSDictionary *one) { [changes addObject:one]; }];
    [store setCookieObserver:^(NSDictionary *one) { [changes addObject:one]; }];   // instead of the first, not as well
    set(@{@"url": @"http://unit.invalid/", @"name": @"one", @"value": @"1"});
    CHECK(!failure, @"%@", failure);
    NSDictionary *told = change();
    CHECK([told[@"cause"] isEqual:@"explicit"] && [told[@"removed"] isEqual:@NO] && [told[@"cookie"][@"value"] isEqual:@"1"],
          @"%@", told);
    set(@{@"url": @"http://unit.invalid/", @"name": @"one", @"value": @"2"});
    told = change();
    CHECK([told[@"cause"] isEqual:@"overwrite"] && [told[@"cookie"][@"value"] isEqual:@"2"], @"%@", told);
    set(@{@"url": @"http://unit.invalid/", @"name": @"two", @"value": @"3", @"expirationDate": @4102444800});
    change();
    set(@{@"value": @"it names no site"});
    CHECK(failure != nil && [changes count] == 0, @"%@", changes);

    CHECK([cookiesFor(@{@"url": @"http://unit.invalid/"}) count] == 2, @"%@", cookiesFor(@{@"url": @"http://unit.invalid/"}));
    CHECK([cookiesFor(@{@"url": @"http://other.invalid/"}) count] == 0);
    CHECK([cookiesFor(@{@"domain": @"unit.inv"}) count] == 2);
    NSArray *two = cookiesFor(@{@"url": @"http://unit.invalid/", @"name": @"two"});
    CHECK([two count] == 1 && [two[0][@"domain"] isEqual:@"unit.invalid"] && [two[0][@"path"] isEqual:@"/"]
          && [two[0][@"session"] isEqual:@NO] && [two[0][@"expirationDate"] isEqual:@4102444800], @"%@", two);

    __block int removed = 0;
    [store removeCookieNamed:@"one" url:@"http://unit.invalid/" completion:^{ removed++; }];
    CHECK(turn(5, ^BOOL { return removed > 0; }) && removed == 1);
    told = change();
    CHECK([told[@"removed"] isEqual:@YES] && [told[@"cookie"][@"name"] isEqual:@"one"], @"%@", told);
    CHECK([cookiesFor(@{@"url": @"http://unit.invalid/"}) count] == 1);
    __block int cleared = 0;
    [store clearData:@[@"cookies"] origin:@"http://other.invalid" completion:^{ cleared++; }];
    CHECK(turn(5, ^BOOL { return cleared == 1; }) && [cookiesFor(@{@"url": @"http://unit.invalid/"}) count] == 1);
    [store clearData:@[@"cookies"] origin:@"http://unit.invalid" completion:^{ cleared++; }];
    CHECK(turn(5, ^BOOL { return cleared == 2; }) && [cookiesFor(@{@"url": @"http://unit.invalid/"}) count] == 0);
    change();
    [store setCookieObserver:^(NSDictionary *one) { [changes addObject:one]; [store setCookieObserver:nil]; }];
    set(@{@"url": @"http://unit.invalid/", @"name": @"last", @"value": @"1"});
    change();
    [store removeCookieNamed:@"last" url:@"http://unit.invalid/" completion:^{}];
    set(@{@"url": @"http://unit.invalid/", @"name": @"unheard", @"value": @"1"});
    [store removeCookieNamed:@"unheard" url:@"http://unit.invalid/" completion:^{ removed++; }];
    turn(0.3, nil);
    CHECK(removed == 2 && [changes count] == 0, @"%@", changes);
}

// Cookies and credentials that this program keeps to itself, in the session's place for all of it but cookies_round_trip.
// They have what EHWebKit1DataStore.m calls, and the policy that WebKit reads. Any other message fails the case, and is
// answered with nothing.
@interface StandIn : NSObject
@end
@implementation StandIn
- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
    return [super methodSignatureForSelector:selector] ?: [NSMethodSignature signatureWithObjCTypes:"@@:"];
}
- (void)forwardInvocation:(NSInvocation *)call { CHECK(NO, @"%@ has no %s", [self class], sel_getName([call selector])); }
@end
@interface StandInJar : StandIn { @public NSMutableArray *kept; }
@end
@implementation StandInJar
- (NSHTTPCookieAcceptPolicy)cookieAcceptPolicy { return NSHTTPCookieAcceptPolicyOnlyFromMainDocumentDomain; }
- (NSHTTPCookieAcceptPolicy)wk_cookieAcceptPolicy { return [self cookieAcceptPolicy]; }
- (id)init { if ((self = [super init])) kept = [[NSMutableArray alloc] init]; return self; }
- (void)dealloc { [kept release]; [super dealloc]; }
- (NSArray *)cookies { return [[kept copy] autorelease]; }
- (NSArray *)cookiesForURL:(NSURL *)url {
    return [kept filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSHTTPCookie *cookie, NSDictionary *bindings) {
        return [[cookie domain] isEqual:[url host]]; }]];
}
- (void)changed {
    [[NSNotificationCenter defaultCenter] postNotificationName:NSHTTPCookieManagerCookiesChangedNotification object:self];
}
- (void)setCookie:(NSHTTPCookie *)cookie {
    for (NSHTTPCookie *old in [self cookies]) if ([[old name] isEqual:[cookie name]]) [kept removeObject:old];
    [kept addObject:cookie];
    [self changed];
}
- (void)deleteCookie:(NSHTTPCookie *)cookie { [kept removeObject:cookie]; [self changed]; }
@end
@interface StandInCredentials : StandIn { @public NSMutableDictionary *kept; }
@end
@implementation StandInCredentials
- (id)init { if ((self = [super init])) kept = [[NSMutableDictionary alloc] init]; return self; }
- (void)dealloc { [kept release]; [super dealloc]; }
- (NSDictionary *)allCredentials {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (id space in kept) all[space] = [[kept[space] copy] autorelease];
    return all;
}
- (void)removeCredential:(id)credential forProtectionSpace:(id)space {
    [kept[space] removeObjectsForKeys:[kept[space] allKeysForObject:credential]];
}
@end
static StandInJar *gJar;
static StandInCredentials *gCredentials;
@interface NSHTTPCookieStorage (Engine)
+ (id)standIn_storage;
@end
@implementation NSHTTPCookieStorage (Engine)
+ (id)standIn_storage { return gJar; }
@end
@interface NSURLCredentialStorage (Engine)
+ (id)standIn_storage;
@end
@implementation NSURLCredentialStorage (Engine)
+ (id)standIn_storage { return gCredentials; }
@end
static BOOL exchangeCookies(void) {
    return standIn([NSHTTPCookieStorage class], @selector(sharedHTTPCookieStorage), @selector(standIn_storage));
}

static void stand_in_cookies(void) {
    useCookies();
    // two changes, told of at once, to an observer that wants no more after the first
    __block int told = 0;
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    [store setCookieObserver:^(NSDictionary *change) { told++; [store setCookieObserver:nil]; }];
    for (NSString *name in @[@"one", @"two"])
        [gJar->kept addObject:[NSHTTPCookie cookieWithProperties:@{NSHTTPCookieName: name, NSHTTPCookieValue: @"1",
            NSHTTPCookiePath: @"/", NSHTTPCookieDomain: @"unit.invalid"}]];
    [gJar changed];
    settle();
    CHECK(told == 1, @"%d", told);
    [gJar->kept removeAllObjects];
}

static void stand_in_credentials(void) {
    gCredentials->kept[@"a"] = [NSMutableDictionary dictionaryWithDictionary:@{@"one": @"1", @"two": @"2"}];
    gCredentials->kept[@"b"] = [NSMutableDictionary dictionaryWithDictionary:@{@"three": @"3"}];
    __block int times = 0;
    [[gEngine dataStoreForPartition:nil] clearCredentialsWithCompletion:^{ times++; }];
    CHECK(turn(5, ^BOOL { return times > 0; }) && times == 1);
    for (id space in @[@"a", @"b"]) CHECK([gCredentials->kept[space] count] == 0, @"%@", gCredentials->kept);
}

// spec: the session's own cookies are used only in the disposable guest, and there always: a guest run that forgot to ask
//       for them fails
static NSString *const kGuestMarker = @"/usr/local/sbin/guest-macosx-shutdown";
static void cookies_round_trip(void) {
    if (access([kGuestMarker fileSystemRepresentation], X_OK) != 0) { gNotRun = "not the guest"; return; }
    const char *asked = getenv("RECAULK_ELECTRON_PROBES");
    if (!asked || strcmp(asked, "true") != 0) { CHECK(NO, @"this is the guest, but RECAULK_ELECTRON_PROBES is not true"); return; }
    exchangeCookies();
    @try { useCookies(); }
    @finally { exchangeCookies(); }
}

#pragma mark - The host, on an engine that answers later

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
- (void)setDelegate:(id)delegate {}
- (NSInteger)eventLoadNumber { return 0; }
- (void)noteFilePaths:(NSArray *)paths {}
- (void)edgeColorWithCompletion:(void (^)(NSColor *color))done { done(nil); }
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
- (id)dataStoreForPartition:(NSString *)partition { return nil; }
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
+ (id)standIn_openPanel;
@end
@implementation NSOpenPanel (Engine)
+ (id)standIn_openPanel { return [[FakePanel new] autorelease]; }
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
}

// A file of this program's own, whose name is the last part, with this text and this time
static NSString *datedFile(NSString *place, NSString *text, time_t modified) {
    NSString *path = [gDirectory stringByAppendingPathComponent:place];
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    struct timeval times[2] = {{modified, 0}, {modified, 0}};
    CHECK([text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL] && utimes([path UTF8String], times) == 0,
          @"%@", path);
    return path;
}

// spec: CMakeLists.txt -- the preload that WebKit1's host gives each page is a section of this program
static NSString *renderer(void) {
    unsigned long size = 0;
    uint8_t *bytes = getsectiondata(&_mh_execute_header, "__TEXT", "__renderer", &size);
    return [[[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding] autorelease];
}

static void file_paths_noted(void) {
    Host *host = [[Host new] autorelease];
    CHECK([renderer() length] > 0);
    id<EHEngineView> view = viewFor(host, 1, renderer());
    __block NSArray *noted = nil;
    __block int asked = 0;
    // What the page is given for this file, when its input has it, and what the host noted just before
    NSString *(^pathFor)(NSString *, NSArray *) = ^NSString *(NSString *file, NSArray *note) {
        [host->onChoose release];
        host->onChoose = [^(id<EHEngineView> from, NSDictionary *options, void (^decision)(NSArray *)) {
            asked++;
            if (note) [from noteFilePaths:note];
            decision(@[file]);
        } copy];
        int before = asked;
        value(view, @"document.body.innerHTML = '<input type=file>'; document.querySelector('input').click(); ''");
        CHECK(turn(5, ^BOOL { return [value(view, @"document.querySelector('input').files.length") isEqual:@"1"]; })
              && asked == before + 1, @"the input took no file: %@, asked %d", file, asked - before);
        return value(view, @"(function () { try { return __electronRuntime.electron.webUtils.getPathForFile("
            "document.querySelector('input').files[0]); } catch (e) { return String(e); } })()");
    };
    time_t then = 1700000000;
    NSString *one = datedFile(@"one/same.txt", @"12345", then), *later = datedFile(@"later/same.txt", @"54321", then + 60),
        *longer = datedFile(@"longer/same.txt", @"1234567", then), *twin = datedFile(@"twin/same.txt", @"abcde", then),
        *odd = datedFile(@"odd/a\"b\u2028'.txt", @"1", then), *link = [gDirectory stringByAppendingPathComponent:@"link.txt"];
    CHECK([[NSFileManager defaultManager] createSymbolicLinkAtPath:link withDestinationPath:one error:NULL]);

    load(host, view, @"a", @"<body></body>");
    noted = @[one, later];
    CHECK([pathFor(one, noted) isEqual:one], @"%@", pathFor(one, nil));
    CHECK([pathFor(later, nil) isEqual:later], @"%@", pathFor(later, nil));   // the same name and size, and another time
    CHECK([pathFor(longer, nil) isEqual:@""], @"%@", pathFor(longer, nil));   // the same name and time, and another size
    CHECK([pathFor(longer, @[longer]) isEqual:longer], @"%@", pathFor(longer, nil));
    CHECK([pathFor(one, @[one]) isEqual:one], @"%@", pathFor(one, nil));      // noted twice
    CHECK([pathFor(odd, @[odd]) isEqual:odd], @"%@", pathFor(odd, nil));
    CHECK([pathFor(link, @[link, @"/nonexistent/x", @""]) isEqual:link], @"%@", pathFor(link, nil));
    NSString *why = @"Error: webUtils.getPathForFile: cannot tell which file same.txt is, of 2 with its name, size and time";
    CHECK([pathFor(twin, @[twin]) isEqual:why], @"%@", pathFor(twin, nil));
    CHECK([pathFor(one, nil) isEqual:why], @"%@", pathFor(one, nil));
    CHECK([pathFor(later, nil) isEqual:later], @"%@", pathFor(later, nil));

    // spec: EHWindow.m notePaths: -- as the host itself notes them today: no time, and the last one noted counts
    load(host, view, @"b", @"<body></body>");
    CHECK([pathFor(one, nil) isEqual:@""], @"%@", pathFor(one, nil));         // a new document knows of none
    for (NSString *path in @[one, twin])
        value(view, [NSString stringWithFormat:@"__electronNoteFilePaths([{path: '%@', name: 'same.txt', size: 5}])", path]);
    CHECK([pathFor(one, nil) isEqual:twin], @"%@", pathFor(one, nil));

    [view close];
    [view noteFilePaths:noted];
    id<EHEngineView> plain = viewFor(host, 2, nil);
    load(host, plain, @"c", @"<body></body>");
    [plain noteFilePaths:noted];
    CHECK([value(plain, @"typeof __electronNoteFilePaths") isEqual:@"undefined"]);
    [plain close];
}

#pragma mark - The engine, answering a turn late

// Every completion and every event: before the call that causes it returns, or on a later turn; never the other way.
static void defer_is_really_deferred(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>word</body>");
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    __block int times = 0;
    NSURLRequest *blank = requestFor(@"about:blank");
    Listener *listener = [[Listener new] autorelease];
    FilesListener *files = [[FilesListener new] autorelease];
    id webView = [view view], delegate = view;
    host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) { times++; decision(EHPolicyAllow); } copy];
    host->onChoose = [^(id<EHEngineView> from, NSDictionary *options, void (^decision)(NSArray *)) { times++; decision(nil); } copy];
    host->onMessage = [^(id<EHEngineView> from, NSString *wire) { times++; } copy];
    gPrinted = [[NSMutableArray alloc] init];
    void (^calls[])(void) = {
        ^{ [view evaluate:@"1" inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) { times++; }]; },
        ^{ [view find:@"word" options:nil completion:^(BOOL found) { times++; }]; },
        ^{ [view captureRect:NSZeroRect completion:^(NSBitmapImageRep *image) { times++; }]; },
        ^{ [view PDFWithOptions:nil completion:^(NSData *pdf, NSError *error) { times++; }]; },
        ^{ [view printShowingPanel:NO completion:^(BOOL printed) { times++; }]; },
        ^{ [view askToUnloadWithCompletion:^(BOOL mayClose) { times++; CHECK(mayClose); }]; },
        ^{ [store cookiesMatching:@{} completion:^(NSArray *cookies) { times++; }]; },
        ^{ [store setCookie:@{} completion:^(NSString *error) { times++; }]; },
        ^{ [store removeCookieNamed:@"none" url:@"http://unit.invalid/" completion:^{ times++; }]; },
        ^{ [store clearCacheWithCompletion:^{ times++; }]; },
        ^{ [store cacheSizeWithCompletion:^(unsigned long long bytes) { times++; }]; },
        ^{ [store clearCredentialsWithCompletion:^{ times++; }]; },
        ^{ [store clearData:@[@"nothing"] origin:nil completion:^{ times++; }]; },
        ^{ valueInWebView(webView, @"__electronHostBridge.send('x')"); },
        ^{ [delegate webView:webView decidePolicyForNavigationAction:@{} request:blank frame:[webView mainFrame]
             decisionListener:listener]; },
        ^{ [delegate webView:webView runOpenPanelForFileButtonWithResultListener:files]; },
    };
    // spec: EHMainProcess.h EHMainProcessWaitMode -- the last of these modes is the one that a blocking call runs
    NSArray *modes = @[NSDefaultRunLoopMode, NSEventTrackingRunLoopMode, NSModalPanelRunLoopMode, EHMainProcessWaitMode];
    for (size_t i = 0; i < sizeof calls / sizeof calls[0]; i++)
        for (NSString *mode in modes) {
            times = 0;
            @autoreleasepool { calls[i](); }
            CHECK(times == !gDefers, @"call %zu: %d before it returned", i, times);
            for (int n = 0; n < 100 && !times; n++) CFRunLoopRunInMode((CFStringRef)mode, 0.01, false);
            CHECK(times == 1, @"call %zu in %@: %d", i, mode, times);
        }
    settle();
    CHECK([listener->told isEqual:@"use use use use "] && [files->told count] == 4, @"%@ %@", listener->told, files->told);

    // and events that no block above counts
    for (NSString *script in @[@"location.hash = String(Math.random())", @"console.log('said'); document.title = 'new'",
                               @"__electronHostBridge.preloadFailed('x')"]) {
        NSUInteger before = [host->events count];
        valueInWebView(webView, script);
        if (gDefers) CHECK([host->events count] == before, @"%@: %@", script, host->events);
        CHECK(turn(5, ^BOOL { return [host->events count] > before; }), @"%@", script);
    }
    __block int changes = 0;
    [store setCookieObserver:^(NSDictionary *change) { changes++; }];
    [gJar changed];
    [gJar->kept addObject:[NSHTTPCookie cookieWithProperties:@{NSHTTPCookieName: @"c", NSHTTPCookieValue: @"1",
        NSHTTPCookiePath: @"/", NSHTTPCookieDomain: @"unit.invalid"}]];
    [gJar changed];
    CHECK(changes == !gDefers, @"%d", changes);
    if (gDefers) {   // a change that was waiting when the observer went is not told
        [store setCookieObserver:nil];
        turn(0.2, nil);
        CHECK(changes == 0, @"%d", changes);
    }
    [store setCookieObserver:nil];
    [gJar->kept removeAllObjects];
    [view close];
}

static void defer_send_then_sync_keeps_order(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"");
    valueInWebView([view view], @"__electronHostBridge.send('0')");
    CHECK([host->messages count] == !gDefers, @"%@", host->messages);
    host->onSync = [^(id<EHEngineView> from, NSString *wire, void (^reply)(EHIPCPayload *)) {
        CHECK([host->messages isEqual:(@[@"0", @"a", @"b"])], @"%@", host->messages);
        reply(payload(@"\"yes\""));
    } copy];
    NSString *answer = valueInWebView([view view],
        @"var bridge = __electronHostBridge; bridge.send('a'); var r = bridge.sendSync('b'); bridge.send('c'); r");
    CHECK([answer isEqual:@"\"yes\""], @"%@", answer);
    CHECK([host->messages count] == (gDefers ? 3 : 4), @"%@", host->messages);
    settle();
    CHECK([host->messages isEqual:(@[@"0", @"a", @"b", @"c"])], @"%@", host->messages);

    // a message that closes the view: the question behind it is not asked
    [host->messages removeAllObjects];
    host->onMessage = [^(id<EHEngineView> from, NSString *wire) { if ([wire isEqual:@"close"]) [from close]; } copy];
    answer = valueInWebView([view view], @"bridge.send('close'); bridge.sendSync('d')");
    CHECK([view closed] && [answer isEqual:@"{}"] && [host->messages isEqual:@[@"close"]], @"%@ %@", answer, host->messages);
}

// The other questions that WebKit wants answered at once
static void defer_asks_after_what_came_before(void) {
    for (int closes = 0; closes < 2; closes++)
        for (NSString *what in @[@"dialog", @"open", @"menu", @"request"]) {
            Host *host = [[Host new] autorelease];
            id<EHEngineView> view = viewFor(host, 1, nil);
            load(host, view, @"a", @"");
            settle();
            NSMutableArray *order = [NSMutableArray array];
            host->onMessage = [^(id<EHEngineView> from, NSString *wire) {
                [order addObject:@"message"];
                if (closes) [from close];
            } copy];
            host->onDialog = [^(id<EHEngineView> from, void (^decision)(BOOL)) { [order addObject:@"asked"]; decision(YES); } copy];
            host->onOpen = [^(id<EHEngineView> from) { [order addObject:@"asked"]; } copy];
            host->onMenu = [^(id<EHEngineView> from) { [order addObject:@"asked"]; } copy];
            host->onRequest = [^NSURLRequest *(id<EHEngineView> from, NSURLRequest *request, NSString *stage, NSDictionary *details) {
                if ([stage isEqual:@"beforeRequest"]) [order addObject:@"asked"];
                return request;
            } copy];
            NSString *answer = nil;
            @autoreleasepool {
                valueInWebView([view view], @"__electronHostBridge.send('m')");
                CHECK([order count] == !gDefers, @"%@: %@", what, order);
                if ([what isEqual:@"dialog"]) answer = [valueInWebView([view view], @"String(confirm('x'))") retain];
                else if ([what isEqual:@"open"])
                    [(id)view webView:(WebView *)[view view] createWebViewWithRequest:requestFor(@"http://unit.invalid/new")];
                else if ([what isEqual:@"menu"]) {
                    NSArray *items = @[@"item"];
                    NSArray *given = [(id)view webView:(WebView *)[view view] contextMenuItemsForElement:@{} defaultMenuItems:items];
                    CHECK([given isEqual:items], @"%@", given);
                } else valueInWebView([view view], [NSString stringWithFormat:
                    @"var x = new XMLHttpRequest(); x.open('GET', '%@', false); try { x.send(); } catch (e) {} ''", served(@"page")]);
            }
            if (closes) CHECK([order isEqual:@[@"message"]], @"%@: %@", what, order);
            else CHECK([order isEqual:(@[@"message", @"asked"])], @"%@: %@", what, order);
            if (answer && !closes) CHECK([answer isEqual:@"true"], @"%@", answer);
            [answer release];
            [view close];
        }
    if (!gDefers) return;
    // the page's own load, which the host stops when it hears of its start: too late to keep WebKit from asking the engine
    Host *host = [[Host new] autorelease];
    host->intercepts = YES;
    host->onStart = [^(id<EHEngineView> from) { [from stop]; } copy];
    id<EHEngineView> view = viewFor(host, 1, nil);
    [view loadURL:served(@"page")];
    CHECK(turn(5, ^BOOL { return [host count:@"fail"] > 0; }), @"%@", host->events);
    turn(0.3, nil);
    CHECK([[host stagesOf:served(@"page")] count] == 0 && [host->events isEqual:(@[@"start", @"fail"])], @"%@ %@", host->events,
          host->requests);
    [view close];
}

// The app object, whose main process this program plays
@interface UnitApp : EHApp { @public int answeredAtOnce, answeredLater; }
@end
@implementation UnitApp
- (void)mainProcess:(id<EHMainProcess>)process didExitWithStatus:(int)status {}
- (void)mainProcess:(id<EHMainProcess>)process didReceiveCommand:(NSString *)method payload:(NSDictionary *)given
              reply:(EHReply)reply {
    __block BOOL inside = YES;
    [super mainProcess:process didReceiveCommand:method payload:given reply:^(id result, NSString *error) {
        if (inside) answeredAtOnce++; else answeredLater++;
        reply(result, error);
    }];
    inside = NO;
}
@end

// Node waits for the page's answer before it gives its own, which the host is waiting for. This shows that the engine's own
// queue is served then; not that WKWebView would be.
static void defer_evaluate_inside_callsync(void) {
    int ends[2];
    CHECK(socketpair(AF_UNIX, SOCK_STREAM, 0, ends) == 0);
    UnitApp *app = [[UnitApp new] autorelease];
    EHChildMainProcess *process = [[[EHChildMainProcess alloc] initWithFileDescriptor:ends[0]] autorelease];
    [process setDelegate:app];
    [app setMainProcess:process];
    [process startWithEntry:nil environment:nil error:NULL];
    [app mainProcess:process didReceiveCommand:@"window.create" payload:@{@"windowId": @5, @"options": @{@"hostedInWindowId": @99}}
               reply:^(id result, NSString *error) {}];
    app->answeredAtOnce = 0;
    __block id asked = nil;
    [FakeNode nodeWithFileDescriptor:ends[1] handler:^(FakeNode *node, NSDictionary *frame) {
        if ([frame[@"t"] isEqual:@"call"]) {
            asked = [frame[@"id"] retain];
            [node command:@"window.executeJavaScript" payload:@{@"windowId": @5, @"script": @"String(6 * 7)"}];
        } else if ([frame[@"t"] isEqual:@"res"]) {
            [node answer:asked with:frame[@"r"]];
            [asked release];
        }
    }];
    NSDate *begun = [NSDate date];
    id answer = [process callSync:@"unit" payload:@{} timeout:3];
    CHECK([answer isEqual:@"42"] && -[begun timeIntervalSinceNow] < 1, @"%@ after %f s", answer, -[begun timeIntervalSinceNow]);
    CHECK(app->answeredAtOnce == !gDefers && app->answeredLater == gDefers, @"%d %d", app->answeredAtOnce, app->answeredLater);
    [app mainProcess:process didReceiveCommand:@"window.destroy" payload:@{@"windowId": @5} reply:^(id result, NSString *error) {}];
    [process setDelegate:nil];
    [app setMainProcess:nil];
    shutdown(ends[0], SHUT_RDWR);
    turn(0.1, nil);
}

static void defer_close_drops_events_and_completes_once(void) {
    for (int inside = 0; inside < 2; inside++) {   // the close: by itself, or inside an event that had to wait like the rest
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        load(host, view, @"a", @"<body>word</body>");
        settle();
        [host->events removeAllObjects];
        host->onMessage = [^(id<EHEngineView> from, NSString *wire) { if ([wire isEqual:@"close"]) [from close]; } copy];
        __block int navigations = 0;
        host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) { navigations++; decision(EHPolicyAllow); } copy];
        Listener *listener = [[Listener new] autorelease];
        FilesListener *files = [[FilesListener new] autorelease];
        __block int evaluated = 0, sought = 0, captured = 0, made = 0, empty = 0;
        if (inside) valueInWebView([view view], @"__electronHostBridge.send('close')");
        if (gDefers) CHECK([host->events count] == 0 && ![view closed], @"%@", host->events);
        valueInWebView([view view], @"document.title = 'x'; __electronHostBridge.send('dropped')");
        [view evaluate:@"1" inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {
            evaluated++; empty += !result && error; }];
        [view find:@"word" options:nil completion:^(BOOL found) { sought++; empty += !found; }];
        [view captureRect:NSZeroRect completion:^(NSBitmapImageRep *image) { captured++; empty += !image; }];
        [view PDFWithOptions:nil completion:^(NSData *pdf, NSError *error) { made++; empty += !pdf && error; }];
        [(id)view webView:(WebView *)[view view] decidePolicyForNavigationAction:@{} request:requestFor(@"about:blank")
                    frame:[(WebView *)[view view] mainFrame] decisionListener:listener];
        [(id)view webView:(WebView *)[view view] runOpenPanelForFileButtonWithResultListener:files];
        if (!inside) [view close];
        else turn(5, ^BOOL { return [view closed]; });
        // spec: EHEngine.h close: -- by the time it returns
        CHECK([view closed] && evaluated == 1 && sought == 1 && captured == 1 && made == 1,
              @"%d %d %d %d", evaluated, sought, captured, made);
        if (gDefers) {
            CHECK(empty == 4 && navigations == 0, @"%d %d", empty, navigations);
            CHECK([listener->told isEqual:@"ignore "] && [files->told isEqual:@[@"cancel"]], @"%@ %@", listener->told, files->told);
            CHECK([host->events isEqual:inside ? @[@"message"] : @[]], @"%@", host->events);
        }
        NSUInteger events = [host->events count];
        turn(0.3, nil);
        CHECK([host->events count] == events && evaluated == 1 && sought == 1 && captured == 1 && made == 1, @"%@", host->events);
        // and once it is closed
        [view evaluate:@"1" inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {
            evaluated++; empty += !result && error; }];
        CHECK(evaluated == (gDefers ? 1 : 2));
        settle();
        CHECK(evaluated == 2);
    }
}

// spec: EHWebKit1Engine.h EHAnswerLater -- while the page's script waits for an answer, its frame is not given a new document
static void defer_leaves_webkit_alone_while_it_waits(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"");
    Listener *listener = [[Listener new] autorelease];
    __block NSString *during = nil;
    host->onSync = [^(id<EHEngineView> from, NSString *wire, void (^reply)(EHIPCPayload *)) {
        // as a blocking call would, with the question put just before still to be asked
        for (int i = 0; i < 5; i++) CFRunLoopRunInMode((CFStringRef)EHMainProcessWaitMode, 0.01, false);
        during = [listener->told copy];
        reply(nil);
    } copy];
    [(id)view webView:(WebView *)[view view] decidePolicyForNavigationAction:@{} request:requestFor(@"about:blank")
                frame:[(WebView *)[view view] mainFrame] decisionListener:listener];
    CHECK([listener->told isEqual:gDefers ? @"" : @"use "], @"%@", listener->told);
    valueInWebView([view view], @"__electronHostBridge.sendSync('q')");
    CHECK([during isEqual:gDefers ? @"" : @"use "], @"%@", during);
    settle();
    CHECK([listener->told isEqual:@"use "], @"%@", listener->told);
    [during release];
    [view close];
}

// The app's main process, which only remembers what it is told
@interface Told : NSObject { @public NSMutableArray *names; }
@end
@implementation Told
- (id)init { if ((self = [super init])) names = [[NSMutableArray alloc] init]; return self; }
- (void)dealloc { [names release]; [super dealloc]; }
- (void)emit:(NSString *)name payload:(NSDictionary *)given {
    [names addObject:[NSString stringWithFormat:@"%@ %@", name, given[@"state"]]];
}
- (id)callSync:(NSString *)method payload:(NSDictionary *)given timeout:(NSTimeInterval)timeout {
    [names addObject:method];
    return nil;
}
@end

// spec: EHApp.m download.cancel -- the app is told at once that the download is over; the engine may stop it only later
static void cancelled_download_says_no_more(void) {
    for (int inside = 0; inside < 2; inside++) {   // the cancel itself, reporting a failure
        EHApp *app = [[EHApp new] autorelease];
        Told *told = [[Told new] autorelease];
        [app setMainProcess:(id<EHMainProcess>)told];
        IdleDownload *download = [[IdleDownload new] autorelease];
        download->failsInside = inside;
        [app engine:gEngine startedDownload:download inView:nil];
        [app downloadDidBegin:download];
        [app mainProcess:nil didReceiveCommand:@"download.cancel" payload:@{@"downloadId": @1} reply:^(id result, NSString *error) {}];
        NSArray *all = @[@"download.started progressing", @"download.updated cancelled", @"download.done cancelled"];
        CHECK([told->names isEqual:all], @"%d %@", inside, told->names);
        __block int decisions = 0;
        __block NSString *path = @"unanswered";
        [app download:download decideDestinationForName:@"x" decision:^(NSString *given, BOOL overwrite) { decisions++; path = given; }];
        CHECK(decisions == 1 && !path, @"%d %@", decisions, path);
        [app downloadDidBegin:download];
        [app download:download didReceiveResponse:[[[NSURLResponse alloc] init] autorelease]];
        [app download:download didReceiveBytes:5];
        [app downloadDidFinish:download];
        [app download:download didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]];
        CHECK([told->names isEqual:all], @"%d %@", inside, told->names);
        [app setMainProcess:nil];
    }
}

// spec: EHApp.m download.pause -- nothing is said to be paused before the engine has stopped, or once it has ended first
static void pause_answered_late(void) {
    for (int ends = 0; ends < 2; ends++) {
        EHApp *app = [[EHApp new] autorelease];
        Told *told = [[Told new] autorelease];
        [app setMainProcess:(id<EHMainProcess>)told];
        IdleDownload *download = [[IdleDownload new] autorelease];
        [app engine:gEngine startedDownload:download inView:nil];
        [app download:download didReceiveResponse:[[[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:kBase] statusCode:200
            HTTPVersion:@"HTTP/1.1" headerFields:@{@"Accept-Ranges": @"bytes", @"ETag": @"x"}] autorelease]];
        __block int replies = 0;
        __block id paused = nil;
        [app mainProcess:nil didReceiveCommand:@"download.pause" payload:@{@"downloadId": @1} reply:^(id result, NSString *error) {
            replies++;
            paused = [[result[@"paused"] retain] autorelease];
        }];
        CHECK(replies == 0 && download->cancelled);
        if (ends) [app downloadDidFinish:download];
        if (download->cancelled) download->cancelled(nil);
        CHECK(replies == 1 && [paused isEqual:ends ? @NO : @YES], @"%d %@", replies, paused);
        CHECK([[told->names lastObject] isEqual:ends ? @"download.done completed" : @"download.updated progressing"], @"%@", told->names);
        [app setMainProcess:nil];
    }
}

#define CASE(name) {#name, name}
static const struct { const char *name; void (*run)(void); } kCases[] = {
    CASE(preload_before_page), CASE(message_in), CASE(sync_answer), CASE(sync_close_inside), CASE(push), CASE(evaluate),
    CASE(document_id_changes), CASE(push_to_old_document_is_dropped), CASE(delegate_per_view), CASE(view_object_is_stable),
    CASE(draws_background_by_default), CASE(event_order), CASE(close_inside_event), CASE(close_inside_open_requested),
    CASE(close_inside_dialog), CASE(close_twice), CASE(close_while_loading), CASE(released_unclosed),
    CASE(held_decision), CASE(decision_without_delegate), CASE(choose_files), CASE(files_are_noted_before_the_answer),
    CASE(file_paths_noted),
    CASE(zoom_round_trip), CASE(find_hit_and_miss), CASE(history), CASE(clear_history), CASE(editing_select_all),
    CASE(capture_size), CASE(edge_color), CASE(pdf_header), CASE(print_operation), CASE(view_lost_during_a_call),
    CASE(freeze_one_view), CASE(files_entering),
    CASE(menu_items_unasked), CASE(page_closes_itself), CASE(load_numbers),
    CASE(request_stages), CASE(request_cancelled), CASE(request_redirected), CASE(request_load_lost),
    CASE(close_inside_headers_received), CASE(scheme_request),
    CASE(download_events), CASE(download_decided_too_late), CASE(download_overwrites_only_if_told),
    CASE(download_nil_path_cancels), CASE(download_cancelled_unanswered), CASE(download_cancelled_while_deciding),
    CASE(download_cancel_then_resume), CASE(download_resumed),
    CASE(download_without_delegate), CASE(response_download), CASE(download_survives_close),
    CASE(webkit_download), CASE(app_goes_first),
    CASE(defer_is_really_deferred), CASE(defer_send_then_sync_keeps_order), CASE(defer_asks_after_what_came_before),
    CASE(defer_evaluate_inside_callsync), CASE(defer_close_drops_events_and_completes_once),
    CASE(defer_leaves_webkit_alone_while_it_waits),
    CASE(cancelled_download_says_no_more), CASE(pause_answered_late),
    CASE(cache), CASE(cookies_round_trip), CASE(stand_in_cookies), CASE(stand_in_credentials),
};

int main(int argc, char **argv) {
    if (argc != 3) { fprintf(stderr, "usage: engine PORT DIR\n"); return 2; }
    // platform: CFFIXED_USER_HOME moves NSHomeDirectory() on 10.9, and is read early; MallocScribble overwrites freed memory
    if (!getenv("ENGINE_HOME_SET")) {
        setenv("ENGINE_HOME_SET", "1", 1);
        setenv("CFFIXED_USER_HOME", argv[2], 1);
        setenv("MallocScribble", "1", 1);
        execv(argv[0], argv);
        perror("engine: execv");
        return 2;
    }
    alarm(120);
    time_t begun = time(NULL);
    gDefers = getenv("RECAULK_ENGINE_DEFER") && strcmp(getenv("RECAULK_ENGINE_DEFER"), "1") == 0;
    @autoreleasepool {
        gJar = [[StandInJar alloc] init];
        gCredentials = [[StandInCredentials alloc] init];
        if (!standIn([NSPrintOperation class], @selector(printOperationWithView:), @selector(standIn_printOperationWithView:))
            || !standIn([NSOpenPanel class], @selector(openPanel), @selector(standIn_openPanel))
            || !standIn([NSURLCredentialStorage class], @selector(sharedCredentialStorage), @selector(standIn_storage))
            || !exchangeCookies()) {
            fprintf(stderr, "engine: a stand-in is not in place\n");
            return 2;
        }
        [NSURLProtocol registerClass:[DatedFile class]];
        gServer = [[NSString stringWithFormat:@"http://127.0.0.1:%s/", argv[1]] retain];
        gDirectory = [@(argv[2]) retain];
        [NSURLCache setSharedURLCache:[[[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:0
            diskPath:[gDirectory stringByAppendingPathComponent:@"cache"]] autorelease]];
        [[NSApplication sharedApplication] setActivationPolicy:NSApplicationActivationPolicyProhibited];
        // platform: WebKit's standard preferences save themselves to the user's defaults unless told not to
        [[WebPreferences standardPreferences] setAutosaves:NO];
        [[WebPreferences standardPreferences] setPrivateBrowsingEnabled:YES];
        gEngine = [[EHWebKit1Engine engine] retain];
        for (size_t i = 0; i < sizeof kCases / sizeof kCases[0]; i++) {
            gCase = kCases[i].name;
            int before = gFailures;
            gNotRun = NULL;
            @autoreleasepool {
                @try { kCases[i].run(); }
                @catch (NSException *e) { CHECK(NO, @"%@", e); }
                CHECK([[NSApp windows] count] == 0);
            }
            if (gNotRun) printf("%s: NOTRUN %s\n", gCase, gNotRun);
            else printf("%s: %s\n", gCase, gFailures == before ? "ok" : "FAILED");
            fflush(stdout);
        }
    }
    removeLeftovers(begun);
    return gFailures ? 1 : 0;
}
