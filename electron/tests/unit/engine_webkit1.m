// The cases that look inside the WebKit1 engine, or test what only it does.
#import <mach-o/getsect.h>
#import <mach-o/ldsyms.h>
#import <sys/socket.h>
#import "dated_file.h"
#import "engine_host.h"
#import "EHApp.h"
#import "EHChildMainProcess.h"
#import "EHTestAcceptor.h"
#import "EHWebKit1Bridge.h"
#import "EHWebKit1Engine.h"
#import "EHIPCPayload+Wire.h"
#import "WebKitLegacy.h"
#import "fake_node.h"
#import "stand_in.h"
#import "outside.h"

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

static EHBridge *bridgeOf(id<EHEngineView> view) {
    return [[(WebView *)[view view] windowScriptObject] valueForKey:@"__electronHostBridge"];
}

// What is due by now: at once, or in the next few turns
static void settle(void) { if (gDefers) turn(0.1, nil); }

static EHIPCPayload *payload(NSString *wire) { return [EHIPCPayload payloadWithWire:wire]; }
// What a script gives, also in a view that is closed
static NSString *valueInWebView(NSView *webView, NSString *script) {
    return [(WebView *)webView stringByEvaluatingJavaScriptFromString:script];
}

#pragma mark - Cases

void raw_message_in(void) {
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

// The page's own runtime is a function that this makes, and a message is JavaScript text
static NSString *const kReceiver =
    @"<script>window.got = ''; window.__electronRuntime = {dispatch: function (m) { got += JSON.stringify(m); }};</script>";

void raw_push(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", kReceiver);
    [view pushMessage:payload(@"{\"channel\":\"c\",\"args\":[1,\"x\"]}") toFrame:nil];
    CHECK([value(view, @"got") isEqual:@"{\"channel\":\"c\",\"args\":[1,\"x\"]}"], @"%@", value(view, @"got"));
    CHECK([value(view, @"undefined") isEqual:@""], @"%@", value(view, @"undefined"));
    load(host, view, @"b", @"");
    [view pushMessage:payload(@"1") toFrame:nil];
    [view close];
    [view pushMessage:payload(@"1") toFrame:nil];
}

void raw_sync_answer(void) {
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

void sync_close_inside(void) {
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

void draws_background_by_default(void) {
    WebView *webView = [[[WebView alloc] initWithFrame:NSMakeRect(0, 0, 10, 10) frameName:nil groupName:nil] autorelease];
    CHECK([webView drawsBackground]);
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    CHECK([(WebView *)[view view] drawsBackground]);
    [view close];
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- window.open passes a nil request, which gets no further; so this question is asked
//           by a direct call
void open_requested_by_script(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"");
    host->onOpen = [^(id<EHEngineView> from) { [from close]; } copy];
    CHECK([(id)view webView:(WebView *)[view view] createWebViewWithRequest:requestFor(@"http://unit.invalid/new")] == nil);
    CHECK([host->openURL isEqual:@"http://unit.invalid/new"] && !host->openViaLink, @"%@", host->openURL);
    CHECK([view closed]);
    quiet(host, view);
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- it gives the target as the page wrote it, of a form too
void link_names_its_window(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<a href='http://unit.invalid/new' target=mine>x</a><a href='http://unit.invalid/new' target=_BLANK>x</a>"
        "<form action='http://unit.invalid/new' target=theirs><input type=submit></form>");
    NSArray *names = @[@"mine", @"_BLANK", @"theirs"];
    for (NSString *name in names) {
        [host->openURL release]; host->openURL = nil;
        [view evaluate:[NSString stringWithFormat:@"document.querySelector('[target=%@]').%@(); ''", name, name == [names lastObject] ? @"submit" : @"click"]
               inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {}];
        CHECK(waitFor(^BOOL { return host->openURL != nil; }));
        CHECK([host->openFrameName isEqual:name] && host->openViaLink, @"%@", host->openFrameName);
    }
    [view close];
    quiet(host, view);
}

void dialog_answer_while_closing(void) {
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

// spec: EHWindow.m teardown, before there was an engine -- the page is stopped while its delegates still listen, so the
//       host hears of the load that ends
void close_tells_of_its_load(void) {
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

// spec: EHEngine.h -- a decision may come on a later turn, once; and close gives the ones that have not come
void policy_listener_told_once(void) {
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
void policy_listener_without_delegate(void) {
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

void file_listener_kinds(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    __block NSArray *paths = nil;
    __block id asked = nil;
    host->onChoose = [^(id<EHEngineView> from, NSDictionary *options, void (^decision)(NSArray *)) {
        asked = keep(options[@"multiple"]);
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

void edge_color_of_a_clear_page(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    __block NSColor *color = nil;
    __block int times = 0;
    void (^completion)(NSColor *) = ^(NSColor *given) { times++; color = keep(given); };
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
void view_lost_during_a_call(void) {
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

void frozen_frame(void) {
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

void files_entering(void) {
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

void menu_items_unasked(void) {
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
void page_closes_itself(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>word</body>");
    value(view, @"window.close(); ''");
    turn(0.2, nil);
    CHECK([host->events count] && [host count:@"wantsToClose"] == 0 && ![view closed], @"%@", host->events);
    [view close];
}

// spec: CMakeLists.txt -- the preload that WebKit1's host gives each page is a section of this program
static NSString *renderer(void) {
    unsigned long size = 0;
    uint8_t *bytes = getsectiondata(&_mh_execute_header, "__TEXT", "__renderer", &size);
    return [[[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding] autorelease];
}

// spec: electron/runtime/js/renderer.js getPathForFile -- no path is better than another file's
void file_paths_checked(void) {
    Host *host = [[Host new] autorelease];
    CHECK([renderer() length] > 0);
    id<EHEngineView> view = viewFor(host, 1, renderer());
    __block int asked = 0;
    // What the page is given for this file, when its input has it
    NSString *(^pathFor)(NSString *) = ^NSString *(NSString *file) {
        [host->onChoose release];
        host->onChoose = [^(id<EHEngineView> from, NSDictionary *options, void (^decision)(NSArray *)) {
            asked++;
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
    NSString *one = datedFile(@"one/same.txt", @"12345", then), *twin = datedFile(@"twin/same.txt", @"abcde", then + 60);
    load(host, view, @"b", @"<body></body>");
    CHECK([pathFor(one) isEqual:@""], @"%@", pathFor(one));         // a new document knows of none
    NSString *(^timeOf)(NSString *) = ^NSString *(NSString *path) {
        return value(view, [NSString stringWithFormat:@"String(__electronHostBridge.timeOfNotedPath(%@))", path]);
    };
    NSString *quoted = [NSString stringWithFormat:@"'%@'", one], *none = timeOf(@"'/etc/hosts'");
    CHECK([none length] && [timeOf(quoted) isEqual:none] && [none integerValue] == 0, @"%@ %@", none, timeOf(quoted));
    [view noteFilePaths:@[one]];
    CHECK([timeOf(quoted) isEqual:@"1700000000000"], @"%@", timeOf(quoted));
    for (NSString *other in @[@"'/etc/hosts'", @"{}", @"undefined", @"7"]) CHECK([timeOf(other) isEqual:none], @"%@", timeOf(other));
    CHECK([pathFor(one) isEqual:one], @"%@", pathFor(one));
    // Never noted: another file of that name and size, and one that the page makes
    CHECK([pathFor(twin) isEqual:@""], @"%@", pathFor(twin));
    NSString *made = value(view, @"__electronRuntime.electron.webUtils.getPathForFile(new File(['12345'], 'same.txt'))");
    CHECK([made isEqual:@""], @"%@", made);
    // Saved again since
    datedFile(@"one/same.txt", @"54321", then + 30);
    CHECK([pathFor(one) isEqual:one], @"%@", pathFor(one));
    // Another one, copied over it with its time
    [view noteFilePaths:@[twin]];
    datedFile(@"one/same.txt", @"abcde", then + 60);
    CHECK([pathFor(one) hasPrefix:@"Error: webUtils.getPathForFile: cannot tell which file"], @"%@", pathFor(one));

    [view close];
    id<EHEngineView> plain = viewFor(host, 2, nil);
    load(host, plain, @"c", @"<body></body>");
    [plain noteFilePaths:@[one]];
    CHECK([value(plain, @"typeof __electronNoteFilePaths") isEqual:@"undefined"]);
    [plain close];
}

#pragma mark - Requests

void request_stages(void) {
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
void request_cancelled(void) {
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

void request_redirected(void) {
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
    [view loadURL:from];
    CHECK(waitFor(^BOOL { return [host count:@"finish"] > 0; }), @"%@", host->events);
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
void request_load_lost(void) {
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
void close_inside_headers_received(void) {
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

// It goes on at the end of the file it is given. It asks for no destination, and tells of no response.
void download_resumed(void) {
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

// It has one, and gives that for every partition. A scheme's request is never inside a call of the host's, so it isn't made to
// wait (EHWebKit1Engine.h).
void one_session(void) {
    Owner *owner = [[Owner new] autorelease];
    [gEngine setDelegate:owner];
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    CHECK(store && [gEngine dataStoreForPartition:@"persist:x"] == store && [gEngine dataStoreForPartition:@"x"] == store);
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    [store registerScheme:@"unit" privileges:[NSSet set]];
    [view loadURL:@"unit://host/"];
    CHECK(turn(10, ^BOOL { @synchronized (owner) { return [owner->schemeRequests count] == 1; } }));
    CHECK(!owner->askedOnMain);
    [gEngine completeSchemeRequest:[owner->schemeRequests lastObject][@"requestId"] with:@{@"error": @"x"}];
    [store unregisterScheme:@"unit"];
    [view close];
    [gEngine setDelegate:nil];
}

// WebKit1 can't wait for the answer. The host hears that, not that a file it didn't place is finished.
void download_decided_too_late(void) {
    Fetcher *fetcher = fetcherTo(@"late.bin");
    fetcher->holds = YES;
    fetch(@"whole.bin", fetcher);
    CHECK(turn(10, ^BOOL { return [fetcher ended]; }), @"%@", fetcher->events);
    CHECK(fetcher->later && [fetcher->failure code] == NSURLErrorCannotCreateFile, @"%@", fetcher->events);
    if (fetcher->later) fetcher->later(fetcher->path, NO);
    turn(0.3, nil);
    CHECK(![fetcher->events containsObject:@"finish"] && !fileAt(fetcher->path), @"%@", fetcher->events);
}

// One that WebKit starts by itself, as for "Download Linked File": the engine is told neither its view nor its address.
void webkit_download(void) {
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

#pragma mark - Cache and cookies

void foundations_cache(void) {   // main's, which is nobody else's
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

void stand_in_cookies(void) {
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

void stand_in_credentials(void) {
    gCredentials->kept[@"a"] = [NSMutableDictionary dictionaryWithDictionary:@{@"one": @"1", @"two": @"2"}];
    gCredentials->kept[@"b"] = [NSMutableDictionary dictionaryWithDictionary:@{@"three": @"3"}];
    __block int times = 0;
    [[gEngine dataStoreForPartition:nil] clearCredentialsWithCompletion:^{ times++; }];
    CHECK(turn(5, ^BOOL { return times > 0; }) && times == 1);
    for (id space in @[@"a", @"b"]) CHECK([gCredentials->kept[space] count] == 0, @"%@", gCredentials->kept);
}

#pragma mark - The engine, answering a turn late

// Every completion and every event: before the call that causes it returns, or on a later turn; never the other way.
void defer_is_really_deferred(void) {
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

void defer_send_then_sync_keeps_order(void) {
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
void defer_asks_after_what_came_before(void) {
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
void defer_evaluate_inside_callsync(void) {
    int ends[2];
    CHECK(socketpair(AF_UNIX, SOCK_STREAM, 0, ends) == 0);
    UnitApp *app = [[[UnitApp alloc] initWithEngine:gEngine] autorelease];
    EHChildMainProcess *process = [[[EHChildMainProcess alloc] initWithFileDescriptor:ends[0]] autorelease];
    [process setDelegate:app];
    [app setMainProcess:process];
    [app setAcceptor:[[[EHTestAcceptor alloc] init] autorelease]];
    [process startWithEntry:nil values:nil error:NULL];
    [app mainProcess:process didReceiveCommand:@"window.create" payload:@{@"windowId": @5, @"options": @{@"hostedInWindowId": @99},
        @"creation": @{@"kind": @"browser-window", @"explicit": @{}}}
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

void defer_close_drops_events_and_completes_once(void) {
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

// spec: EHWebKit1Engine.h EHKeepInOrder -- WebKit1 loads about:blank inside the call, for the host and in a frame. An app and
//       its pages count on that, with numbers as without.
void blank_page_at_once(void) {
    // Exercise the first numbered load before any ordinary document has committed.
    Host *first = [[Host new] autorelease];
    __block int firstAsks = 0;
    first->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) { firstAsks++; decision(EHPolicyAllow); } copy];
    id<EHEngineView> fresh = viewFor(first, 1, nil);
    [fresh loadURL:@"about:blank" number:1];
    CHECK(![first count:@"finish"] && ![first count:@"fail"], @"%@", first->loads);
    if (!gDefers) valueInWebView([fresh view], @"document.body.textContent = 'first'");
    turn(10, ^BOOL { return [first count:@"finish"] || [first count:@"fail"]; });
    turn(0.1, nil);
    CHECK(firstAsks == 1 && [first->loads isEqual:(@[@"start 1", @"commit 0", @"finish 1"])]
          && [first->finishedURL isEqual:@"about:blank"], @"first blank %@ %@ %@", first->loads, first->finishedURL, first->failure);
    if (!gDefers) CHECK([valueInWebView([fresh view], @"document.body.textContent") isEqual:@"first"]);
    [fresh close];

    Host *blocked = [[Host new] autorelease];
    blocked->onNavigate = [^(id<EHEngineView> view, void (^decision)(EHPolicy)) { decision(EHPolicyCancel); } copy];
    id<EHEngineView> denied = viewFor(blocked, 1, nil);
    [denied loadURL:@"about:blank" number:2];
    turn(10, ^BOOL { return [blocked count:@"fail"] || [blocked count:@"finish"]; });
    turn(0.1, nil);
    CHECK([blocked->loads isEqual:@[@"fail 2"]] && [blocked->failure code] == NSURLErrorCancelled, @"%@", blocked->loads);
    [denied close];

    if (gDefers) {
        Host *host = [[Host new] autorelease];
        __block int asks = 0;
        host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) { asks++; decision(EHPolicyAllow); } copy];
        id<EHEngineView> view = viewFor(host, 1, nil);
        [view loadURL:@"about:blank" number:5];
        [view stop];
        turn(0.2, nil);
        CHECK(!asks && [host->loads isEqual:@[@"fail 5"]], @"%d stale questions, %@", asks, host->loads);
        [view close];
    }

    // A late decision belongs only to the request that asked for it.
    for (NSString *action in @[@"allow", @"stop", @"replace", @"close"]) {
        Host *host = [[Host new] autorelease];
        __block void (^held)(EHPolicy) = nil;
        __block int asks = 0;
        host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {
            if (++asks == 1) held = [decision copy]; else decision(EHPolicyAllow);
        } copy];
        id<EHEngineView> view = viewFor(host, 1, nil);
        [view loadURL:@"about:blank" number:3];
        CHECK(turn(5, ^BOOL { return held != nil; }));
        turn(0.1, nil);
        CHECK(![host->loads count], @"%@", host->loads);
        if ([action isEqual:@"stop"]) [view stop];
        if ([action isEqual:@"replace"]) [view loadURL:@"about:blank" number:4];
        if ([action isEqual:@"close"]) [view close];
        if (held) held(EHPolicyAllow);
        [held release];
        if ([action isEqual:@"allow"] || [action isEqual:@"replace"])
            turn(5, ^BOOL { return [host count:@"finish"] > 0; });
        turn(0.1, nil);
        NSArray *wanted = [action isEqual:@"allow"] ? @[@"start 3", @"commit 0", @"finish 3"] :
            [action isEqual:@"replace"] ? @[@"fail 3", @"start 4", @"commit 0", @"finish 4"] :
            [action isEqual:@"stop"] ? @[@"fail 3"] : @[];
        CHECK([host->loads isEqual:wanted] && asks == ([action isEqual:@"replace"] ? 2 : 1),
              @"%@ %d questions, %@", action, asks, host->loads);
        [view close];
    }

    for (int number = 0; number < 3; number++) {
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        NSUInteger (^finished)(void) = ^NSUInteger { return [host count:@"finish"]; };
        [view loadURL:served(@"page") number:number];
        CHECK(turn(10, ^BOOL { return finished() == 1; }), @"%@", host->events);
        // Something of this view's waits meanwhile, as the message does
        valueInWebView([view view], @"__electronHostBridge.send('first'); var f = document.createElement('iframe');"
            "f.src = 'about:blank'; document.body.appendChild(f); f.contentDocument.body.textContent = 'kept'");
        turn(0.3, nil);
        NSString *kept = valueInWebView([view view], @"document.querySelector('iframe').contentDocument.body.textContent");
        if (!gDefers) CHECK([kept isEqual:@"kept"], @"number %d: the frame has \"%@\"", number, kept);
        [view loadURL:@"about:blank" number:number ? number + 10 : 0];
        valueInWebView([view view], @"document.body.textContent = 'mine'");
        CHECK(turn(10, ^BOOL { return finished() == 2; }), @"%@", host->events);
        turn(0.1, nil);
        NSString *mine = valueInWebView([view view], @"document.body.textContent");
        if (!gDefers) CHECK([mine isEqual:@"mine"], @"number %d: the page has \"%@\"", number, mine);
        [view close];
    }
}

// spec: EHWebKit1Engine.h EHAnswerLater -- while the page's script waits for an answer, its frame is not given a new document
void defer_leaves_webkit_alone_while_it_waits(void) {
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

// spec: EHWebKit1Engine.h EHAskNow -- a question inside another of the same view, as a link's in a page's sendSync, is not the
//       end of the outer one
void question_inside_another(void) {
    NSObject *owner = [[NSObject new] autorelease];
    EHKeepInOrder(owner);
    __block BOOL answered = NO, during = YES;
    EHAskNow(owner, ^{
        EHAskNow(owner, ^{});
        EHAnswerLater(owner, ^(id its) { answered = YES; }, nil);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
        during = answered;
    });
    CHECK(!during);
    CHECK(turn(2, ^BOOL { return answered; }));
    EHForget(owner);
}

// spec: electron/runtime/js/electron/browser-window.js didStartLoading, didFailLoad -- what they derive from WebKit's order: measured
//       on 10.9.5
static NSArray *loadsOf(NSString *first, NSString *second, void (^then)(id<EHEngineView> view), NSString *last) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) { [host->loads addObject:@"asked"]; decision(EHPolicyAllow); } copy];
    [view loadURL:served(first) number:1];
    if (second) {
        CHECK(waitFor(^BOOL { return [host->loads containsObject:@"finish 1"]; }), @"%@", host->loads);
        [host->loads removeAllObjects];
        [view loadURL:served(second) number:2];
    }
    if (then) {
        CHECK(waitFor(^BOOL { return [host->loads containsObject:second ? @"start 2" : @"commit 0"]; }), @"%@", host->loads);
        then(view);
    }
    CHECK(waitFor(^BOOL { return [host->loads containsObject:last]; }), @"%@", host->loads);
    settle();
    NSArray *loads = [[host->loads copy] autorelease];
    [view close];
    return loads;
}
void page_goes_elsewhere(void) {
    void (^goes)(id<EHEngineView>) = ^(id<EHEngineView> view) { valueInWebView([view view], @"location = '/page/other'; ''"); };
    void (^goesToPlace)(id<EHEngineView>) = ^(id<EHEngineView> view) { valueInWebView([view view], @"location = '#place'; ''"); };
    void (^stops)(id<EHEngineView>) = ^(id<EHEngineView> view) { [view stop]; };
    NSArray *cases = @[   // what, the events in order; the number is the load's
        @[@"a page whose script moves on", loadsOf(@"moves/page", nil, nil, @"finish 0"),
          @"asked, start 1, commit 0, finish 1, asked, start 0, commit 0, finish 0"],
        @[@"to a late one", loadsOf(@"moves/late", nil, nil, @"finish 0"),
          @"asked, start 1, commit 0, finish 1, asked, start 0, commit 0, finish 0"],
        @[@"to a place in it", loadsOf(@"moves/%23x", nil, nil, @"finish 1"), @"asked, start 1, commit 0, asked, finish 1, inPage 0"],
        // here the end comes even before the question
        @[@"the page goes itself during a load", loadsOf(@"page", @"late", goes, @"finish 0"),
          @"asked, start 2, fail 2, asked, start 0, commit 0, finish 0"],
        @[@"it goes to a place in it", loadsOf(@"page", @"late", goesToPlace, @"inPage 0"), @"asked, start 2, asked, fail 2, inPage 0"],
        @[@"an unfinished page goes", loadsOf(@"unfinished", nil, goes, @"finish 0"),
          @"asked, start 1, commit 0, asked, fail 1, start 0, commit 0, finish 0"],
        @[@"it is stopped", loadsOf(@"unfinished", nil, stops, @"fail 1"), @"asked, start 1, commit 0, fail 1"],
    ];
    for (NSArray *each in cases)
        CHECK([[each[1] componentsJoinedByString:@", "] isEqual:each[2]], @"%@: %@", each[0], [each[1] componentsJoinedByString:@", "]);
}

#pragma mark - What the shared cases need of this engine

static NSString *textOf(EHIPCPayload *message) {
    NSString *wire = [message wire];
    NSDictionary *said = [NSJSONSerialization JSONObjectWithData:[wire dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
    NSString *channel = [said isKindOfClass:[NSDictionary class]] ? said[@"channel"] : nil;
    if ([channel hasPrefix:@"__electron_"]) return nil;
    return [channel isEqual:@"unit"] ? said[@"args"][0] : wire;   // the cases above send wires of their own
}
static NSString *resultOf(EHIPCPayload *result) { return [result wire]; }
static EHIPCPayload *json(NSDictionary *object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
    return payload([[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease]);
}
static EHIPCPayload *pushed(NSString *text) { return json(@{@"channel": @"unit", @"args": @[text]}); }
static EHIPCPayload *reply(NSString *text) { return json(@{@"value": text}); }
static void poke(id<EHEngineView> closed) {
    valueInWebView([closed view], @"window.__electronHostBridge && __electronHostBridge.send('after'); document.title = 'after'");
}

// spec: the session's own cookies are used only in the disposable guest, and there always: a guest run that forgot to ask
//       for them fails
static NSString *const kGuestMarker = @"/usr/local/sbin/guest-macosx-shutdown";
static void traceCookie(const char *phase) {
    NSHTTPCookieStorage *jar = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    BOOL found = NO, matches = NO;
    for (NSHTTPCookie *cookie in [jar cookiesForURL:[NSURL URLWithString:@"http://unit.invalid/"]])
        if ([[cookie name] isEqual:@"one"]) { found = YES; matches = [[cookie value] isEqual:@"1"]; }
    fprintf(stderr, "cookie probe %s jar=%s policy=%ld present=%d match=%d\n", phase,
            !jar ? "nil" : (id)jar == gJar ? "stand-in" : "Foundation", jar ? (long)[jar cookieAcceptPolicy] : -1L, (int)found, (int)matches);
}

static void withCookies(void (*use)(void)) {
    if (access([kGuestMarker fileSystemRepresentation], X_OK) != 0) { gNotRun = "not the guest"; return; }
    const char *asked = getenv("RECAULK_ELECTRON_PROBES");
    if (!asked || strcmp(asked, "true") != 0) { CHECK(NO, @"this is the guest, but RECAULK_ELECTRON_PROBES is not true"); return; }
    BOOL exchanged = exchangeCookies();
    @try {
        CHECK(exchanged);
        if (exchanged) CHECK(withGuestCookieWrites(use));
    }
    @finally { CHECK(exchangeCookies()); }
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- a page that browses privately keeps nothing in Foundation's cache, and main left that no
//           room. Cookies and credentials are stood in for, and the home directory is the program's own.
static void withCache(void (*use)(void)) {
    [[NSURLCache sharedURLCache] setMemoryCapacity:1 << 20];
    [[WebPreferences standardPreferences] setPrivateBrowsingEnabled:NO];
    @try { use(); }
    @finally {
        [[WebPreferences standardPreferences] setPrivateBrowsingEnabled:YES];
        [[NSURLCache sharedURLCache] setMemoryCapacity:0];
    }
}

const EHForms kWebKit1Forms = {
    .runtime = renderer, .textOf = textOf, .resultOf = resultOf, .push = pushed, .reply = reply, .poke = poke,
    .withCookies = withCookies, .traceCookie = traceCookie, .withCache = withCache,
    .savesSpelling = @"WebContinuousSpellCheckingEnabled", .attributed = NO,
};

// platform: Aqua WebKit 9625.2.8.11.9.3 -- WKWebView hands the CFHTTPCookieStorage inside the shared cookie storage to its
//           network process, and crashes on a stand-in, which has none (seen on 10.9, in identifyingDataFromCookieStorage)
BOOL prepareWebKit1(BOOL drawing) {
    gJar = [[StandInJar alloc] init];
    gCredentials = [[StandInCredentials alloc] init];
    if (!standIn([NSURLCredentialStorage class], @selector(sharedCredentialStorage), @selector(standIn_storage))
        || (drawing && !exchangeCookies())) return NO;
    [NSURLProtocol registerClass:[DatedFile class]];
    // platform: WebKit's standard preferences save themselves to the user's defaults unless told not to
    [[WebPreferences standardPreferences] setAutosaves:NO];
    [[WebPreferences standardPreferences] setPrivateBrowsingEnabled:YES];
    return YES;
}
id<EHEngine> makeWebKit1Engine(void) { return [EHWebKit1Engine engine]; }
