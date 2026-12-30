#import <sys/stat.h>
#import "EHWKView.h"
#import "EHWKDownload.h"
#import "EHWKPanels.h"
#import "EHWKPreferences.h"
#import "EHIPCPayload+Wire.h"

// Test core only. No script, address, result or permission details go to the guest log.
#ifdef EH_FIXTURE_TRACE
static void fixturePhase(const char *phase) {
    NSString *fixture = nil;
    for (NSString *arg in [[NSProcessInfo processInfo] arguments]) {
        if (![arg hasPrefix:@"fixture="]) continue;
        if (fixture) return;
        fixture = arg;
    }
    if ([fixture isEqual:@"fixture=browser-window-insecure-content"] ||
        [fixture isEqual:@"fixture=browser-window-permission"])
        fprintf(stderr, "fixture-phase %s\n", phase);
}

static const char *fixtureExpression(NSString *script) {
    if ([script isEqual:@"checks.where()"]) return "where";
    if ([script isEqual:@"checks.allowed()"]) return "allowed";
    if ([script isEqual:@"isSecureContext && location.protocol"]) return "secure-context";
    if ([script hasPrefix:@"checks.load('script',"]) return "script";
    if ([script hasPrefix:@"checks.load('img',"]) return "image";
    if ([script hasPrefix:@"checks.read("]) return "fetch";
    if ([script isEqual:@"typeof insecureRan"]) return "script-mark";
    return "evaluate";
}
#else
#define fixturePhase(phase) ((void)0)
#endif

typedef void (^EHWKAnswer)(id answer);

static NSString *const kHandler = @"recaulk";
static NSString *const kDropped = @"recaulkDropped";
// In every frame, in our own world, before any script of the page's: the page itself was given a drop
static NSString *const kTellsOfDrops = @"addEventListener('drop', (e) => { if (e.isTrusted) {"
    "globalThis.recaulkDrop = e;"
    "webkit.messageHandlers.recaulkDropped.postMessage(0);"
    "const files = e.dataTransfer.files, name = files.length === 1 && files[0].name;"
    "setTimeout(() => {"
    "if (name && (e.defaultPrevented || e.target.type === 'file')) webkit.messageHandlers.recaulkDropped.postMessage(name);"
    "if (globalThis.recaulkDrop === e) globalThis.recaulkDrop = { defaultPrevented: e.defaultPrevented };"
    "}, 0);"
    "} }, true)";
static NSString *const kBlank = @"about:blank";

static NSError *failure(NSInteger code, NSString *text) {
    return [NSError errorWithDomain:NSCocoaErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: text}];
}
static NSError *scriptFailed(NSString *why) {
    return [NSError errorWithDomain:@"EHWKScriptError" code:1 userInfo:@{NSLocalizedDescriptionKey: why}];
}
static NSError *pageIsGone(void) { return failure(NSUserCancelledError, @"the page is gone"); }
static NSError *loadError(NSInteger code, NSString *text) {
    return [NSError errorWithDomain:NSURLErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: text}];
}
static NSError *stoppedByPage(void) {
    return [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:@{NSLocalizedDescriptionKey: @"the page asked to stay", EHStoppedByPageKey: @YES}];
}
static NSError *cancelled(void) { return loadError(NSURLErrorCancelled, @"the load was cancelled"); }

static NSString *withoutFragment(NSString *url) {
    NSRange hash = [url rangeOfString:@"#"];
    return hash.location == NSNotFound ? url : [url substringToIndex:hash.location];
}

// The files on a pasteboard, as paths; nil if it has none
static NSArray *pathsOn(NSPasteboard *pasteboard) {
    NSArray *paths = [pasteboard propertyListForType:NSFilenamesPboardType];
    return [paths isKindOfClass:[NSArray class]] && [paths count] ? paths : nil;
}

// platform: read in handleLegacyFilesPromisePasteboard -- a file that was only promised is written into a new directory of this name, and no
//           page is told where. UNVERIFIED: a real drag of one, for the guest
static BOOL isPromised(NSString *file) {
    for (NSString *part in [[file stringByDeletingLastPathComponent] pathComponents]) {
        if ([part hasPrefix:@"KitDropDestination-"]) return YES;
    }
    return NO;
}

#pragma mark - What the view is made of

@class EHWKPage;

// The kinds of the host's come first, and those from EHWKReload on show no content that the host gave
typedef NS_ENUM(NSInteger, EHWKKind) { EHWKAddress, EHWKFile, EHWKMade, EHWKReload, EHWKStep, EHWKRestored, EHWKPages };

typedef NS_ENUM(NSInteger, EHWKStage) {
    EHWKWaits,       // until WebKit is done with what came before
    EHWKGiven,       // to WebKit, which hasn't asked about it
    EHWKAsked,       // about by WebKit, and the host hasn't answered
    EHWKAllowed,     // and hasn't started
    EHWKStarted,
    EHWKCommitted    // and hasn't finished
};

// What became of a page that asked to stay. EHWKReplaced: it stays, as the app has begun something else
typedef NS_ENUM(NSInteger, EHWKLeaving) { EHWKStays, EHWKLeaves, EHWKReplaced, EHWKGone };

// One navigation of the main frame, the page's own among them
@interface EHWKLoad : NSObject {
@public
    EHWKKind kind;
    EHWKStage stage;
    NSInteger number;          // the host's; 0: it gave none
    NSString *url, *written;   // as the host wrote it, and as WebKit does: http://host#x is http://host/#x. Where it has got to
    NSString *redirect;        // where WebKit last asked to redirect it, which it hasn't told yet
    WKNavigation *(^act)(EHWKPage *page, NSTimeInterval timeout);   // asks WebKit for it
    NSTimeInterval timeout;    // of its request, and of no other's; 0: WebKit has none of ours
    WKNavigation *navigation;
    void (^answer)(WKNavigationActionPolicy);   // WebKit's, while the host decides
    int asks, times;           // how often WebKit has asked about it, and been given it
    BOOL blankChild;           // the initial blank child document, when WebKit gave it no navigation object
    BOOL over;                 // it has its end. WebKit may still ask about it, or start it: it must not
    BOOL mayGo;                // the host has allowed its first request
    BOOL refused;              // but not a later one, or it was stopped here
    BOOL inPage;               // it only goes to another place in the page that is shown
    BOOL waited, crossed;      // crossed: see doubt:
    BOOL late;                 // it is over, and all that WebKit may still do is ask about it: see sweepWithin:then:
    NSError *error;            // of an end that the host is still to be told of
}
+ (EHWKLoad *)loadOfKind:(EHWKKind)kind url:(NSString *)url;
@end
@implementation EHWKLoad
+ (EHWKLoad *)loadOfKind:(EHWKKind)kind url:(NSString *)url {
    EHWKLoad *load = [[[self alloc] init] autorelease];
    load->kind = kind;
    load->url = [url copy];
    return load;
}
- (void)dealloc { [url release]; [written release]; [redirect release]; [act release]; [navigation release]; [answer release]; [error release]; [super dealloc]; }
@end

// What WebKit is given instead of the view: it may keep this, and answer it after the view has gone.
// spec: electron/sdk/SPI.md, implemented and never called -- WebKit calls _webView:runBeforeUnloadConfirmPanel…, a private method
@interface EHWKLink : NSObject <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler>
@property (assign) EHWKView *view;
@end

// platform: Aqua WebKit 9625.2.8.11.9.3 -- WKWebView has it (instancesRespondToSelector:), and its headers leave it out
@interface WKWebView (EHWKPaste)
- (void)paste:(id)sender;
@end

// The host is told of files before WebKit hears of them.
@interface EHWKPage : WKWebView
@property (retain) EHWKLink *link;
@end

// Top-down, so that a page which is held still keeps its top left corner while the container grows or shrinks.
@interface EHWKContainer : NSView
@property (retain) EHWKLink *link;
@property (assign) NSView *page;   // its subview
@property (nonatomic) BOOL frozen;
@end

@interface EHWKView ()
- (void)filesEntering:(NSArray *)paths;
- (void)beginDrop;
- (void)droppedFiles:(NSArray *)files;
- (void)receivedDropIn:(WKFrameInfo *)frame;
- (void)tookFileNamed:(NSString *)name;
- (void)forgetDrop;
- (void)zoomBy:(double)factor;
- (void)observed:(NSString *)key;
- (id<EHEngineViewDelegate>)heldDelegate;
- (void)received:(NSString *)text frame:(WKFrameInfo *)frame world:(WKContentWorld *)world;
- (void)prompted:(NSString *)prompt frame:(WKFrameInfo *)frame answer:(void (^)(NSString *))answer;
- (void)mayUnload:(void (^)(BOOL))answer;
- (void)decideAction:(WKNavigationAction *)action answer:(void (^)(WKNavigationActionPolicy))answer;
- (void)decideResponse:(WKNavigationResponse *)response answer:(void (^)(WKNavigationResponsePolicy))answer;
- (void)started:(WKNavigation *)navigation;
- (void)redirected:(WKNavigation *)navigation;
- (void)committed:(WKNavigation *)navigation;
- (void)finished:(WKNavigation *)navigation;
- (void)left;
- (void)failed:(WKNavigation *)navigation error:(NSError *)error;
- (void)chooseFiles:(WKOpenPanelParameters *)parameters answer:(void (^)(NSArray *))answer;
- (void)processGone;
- (void)becameDownload:(WKDownload *)native ofPage:(BOOL)ofPage;
- (WKWebView *)openWith:(WKWebViewConfiguration *)configuration action:(WKNavigationAction *)action features:(WKWindowFeatures *)features;
- (void)runDialog:(NSString *)kind text:(NSString *)text answer:(void (^)(BOOL accepted))answer;
- (void)decidePermission:(NSString *)permission frame:(WKFrameInfo *)frame answer:(void (^)(WKPermissionDecision))answer;
@end

@implementation EHWKContainer
@synthesize link = _link, page = _page, frozen = _frozen;
- (void)dealloc { [_link release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (void)resizeSubviewsWithOldSize:(NSSize)size { if (!_frozen) [_page setFrame:[self bounds]]; }
- (void)setFrozen:(BOOL)frozen {
    _frozen = frozen;
    if (!frozen) [_page setFrame:[self bounds]];
}
- (void)zoomPageIn:(id)sender { [[_link view] zoomBy:1.2]; }
- (void)zoomPageOut:(id)sender { [[_link view] zoomBy:1 / 1.2]; }
- (void)resetPageZoom:(id)sender { [[_link view] setZoomFactor:1]; }
@end

@implementation EHWKPage
@synthesize link = _link;
- (void)dealloc { [_link release]; [super dealloc]; }
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info {
    [[self retain] autorelease];   // the host may close the view, or replace this
    NSArray *paths = pathsOn([info draggingPasteboard]);
    if (paths) [[_link view] filesEntering:paths];
    return [[_link view] closed] ? NSDragOperationNone : [super draggingEntered:info];
}
// UNVERIFIED (F6): that the script which this pushes runs before the page's drop event
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
    NSArray *paths = pathsOn([info draggingPasteboard]);
    if (paths) [[_link view] noteFilePaths:paths];
    [[_link view] beginDrop];
    BOOL taken = [super performDragOperation:info];
    [[_link view] droppedFiles:taken ? paths : nil];
    return taken;
}
- (void)paste:(id)sender {
    NSArray *paths = pathsOn([NSPasteboard generalPasteboard]);
    if (paths) [[_link view] noteFilePaths:paths];
    [super paste:sender];
}
@end

@implementation EHWKLink
@synthesize view = _view;

- (void)webView:(WKWebView *)page decidePolicyForNavigationAction:(WKNavigationAction *)action
    decisionHandler:(void (^)(WKNavigationActionPolicy))handler {
    if (_view) [_view decideAction:action answer:handler]; else handler(WKNavigationActionPolicyCancel);
}
- (void)webView:(WKWebView *)page decidePolicyForNavigationResponse:(WKNavigationResponse *)response
    decisionHandler:(void (^)(WKNavigationResponsePolicy))handler {
    if (_view) [_view decideResponse:response answer:handler]; else handler(WKNavigationResponsePolicyCancel);
}
- (void)webView:(WKWebView *)page didStartProvisionalNavigation:(WKNavigation *)navigation {
    fixturePhase("navigation-start");
    [_view started:navigation];
}
- (void)webView:(WKWebView *)page didReceiveServerRedirectForProvisionalNavigation:(WKNavigation *)navigation { [_view redirected:navigation]; }
- (void)webView:(WKWebView *)page didCommitNavigation:(WKNavigation *)navigation {
    fixturePhase("navigation-commit");
    [_view committed:navigation];
}
- (void)webView:(WKWebView *)page didFinishNavigation:(WKNavigation *)navigation {
    fixturePhase("navigation-finish");
    [_view finished:navigation];
}
- (void)webView:(WKWebView *)page didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    fixturePhase("navigation-failure");
    [_view failed:navigation error:error];
}
- (void)webView:(WKWebView *)page didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    fixturePhase("navigation-failure");
    [_view failed:navigation error:error];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)page { [_view processGone]; }

- (void)webView:(WKWebView *)page runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt defaultText:(NSString *)text
    initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSString *))handler {
    if (_view) [_view prompted:prompt frame:frame answer:handler]; else handler(nil);
}
// The page would rather stay. platform: Aqua WebKit 9625.2.8.11.9.3 -- without this method it sends no page a beforeunload
// Electron asks for a person's touch first where the page is reloaded, loaded anew or goes by itself (read in its source, unmeasured),
// and lets go of a page without one. WebKit counts each script of ours as a touch, so here such a page may stay.
- (void)_webView:(WKWebView *)page runBeforeUnloadConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame
    completionHandler:(void (^)(BOOL))handler {
    if (_view) [_view mayUnload:handler]; else handler(YES);
}
- (void)webView:(WKWebView *)page runOpenPanelWithParameters:(WKOpenPanelParameters *)parameters
    initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSArray *))handler {
    if (_view) [_view chooseFiles:parameters answer:handler]; else handler(nil);
}
- (void)webView:(WKWebView *)page navigationAction:(WKNavigationAction *)action didBecomeDownload:(WKDownload *)download {
    [_view becameDownload:download ofPage:NO];
}
- (void)webView:(WKWebView *)page navigationResponse:(WKNavigationResponse *)response didBecomeDownload:(WKDownload *)download {
    [_view becameDownload:download ofPage:[response isForMainFrame]];
}
- (WKWebView *)webView:(WKWebView *)page createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
   forNavigationAction:(WKNavigationAction *)action windowFeatures:(WKWindowFeatures *)features {
    return [_view openWith:configuration action:action features:features];
}
- (void)webView:(WKWebView *)page runJavaScriptAlertPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame
    completionHandler:(void (^)(void))handler {
    if (_view) [_view runDialog:@"alert" text:message answer:^(BOOL accepted) { handler(); }]; else handler();
}
- (void)webView:(WKWebView *)page runJavaScriptConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame
    completionHandler:(void (^)(BOOL))handler {
    if (_view) [_view runDialog:@"confirm" text:message answer:handler]; else handler(NO);
}
// Without these two methods WebKit would ask the user itself
- (void)webView:(WKWebView *)page requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)origin initiatedByFrame:(WKFrameInfo *)frame
           type:(WKMediaCaptureType)type decisionHandler:(void (^)(WKPermissionDecision))handler {
    if (_view) [_view decidePermission:@"media" frame:frame answer:handler]; else handler(WKPermissionDecisionDeny);
}
- (void)webView:(WKWebView *)page requestGeolocationPermissionForOrigin:(WKSecurityOrigin *)origin initiatedByFrame:(WKFrameInfo *)frame
    decisionHandler:(void (^)(WKPermissionDecision))handler {
    fixturePhase("geolocation-request");
    if (_view) [_view decidePermission:@"geolocation" frame:frame answer:handler]; else handler(WKPermissionDecisionDeny);
}
- (void)webViewDidClose:(WKWebView *)page {
    EHWKView *view = [[_view retain] autorelease];
    id<EHEngineViewDelegate> delegate = [view heldDelegate];
    if ([delegate respondsToSelector:@selector(viewWantsToClose:)]) [delegate viewWantsToClose:view];
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if ([[message name] isEqual:kDropped]) {
        if ([[message body] isKindOfClass:[NSString class]]) [_view tookFileNamed:[message body]];
        else [_view receivedDropIn:[message frameInfo]];
        return;
    }
    [_view received:[message body] frame:[message frameInfo] world:[message world]];
}
- (void)observeValueForKeyPath:(NSString *)key ofObject:(id)page change:(NSDictionary *)change context:(void *)context {
    [_view observed:key];
}
@end

#pragma mark -

@implementation EHWKView {
    EHWKSetup *_setup;
    EHWKStore *_store;
    EHWKLink *_link;
    EHWKContainer *_container;
    EHWKPage *_page;
    EHWKBridge *_bridge;
    WKUserContentController *_controller;   // the page's
    NSSet *_schemes;                // the app's, that the page's WKWebView was made with
    NSMutableArray *_held;          // EHWKAnswers that only the end of the view gives for the host
    NSMutableArray *_loads;         // EHWKLoads that WebKit has, may still bring or is to be given, in the order they were asked for
    NSMutableArray *_untold;        // EHWKLoads that have ended, with their errors, and whose end is told on the next turn
    WKNavigation *_startedLast;     // whoever's it was, and
    NSString *_startedURL;          // its address
    NSMutableArray *_fileBlobs;     // the blob: addresses that a file: page has led to: the last few
    NSMutableArray *_dropped;       // WKNavigations of loads that were let go: the last few
    NSMutableArray *_retired;       // blocks: see newPage
    NSUInteger _pages;              // how many WKWebViews there have been
    NSUInteger _given;              // how many loads WebKit was given
    BOOL _clearing;                 // see clearWay
    NSString *_shownURL;            // the document's, as the last commit or move in the page left it
    NSString *_entryURL;            // and its history entry's
    NSString *_stoppedURL;          // what WebKit may still take for the page's address: see noteStopped
    NSString *_html; NSURL *_base;  // what loadHTML: last gave, while that is what is shown or loading
    BOOL _asking;                   // inside a call that begins a load, when WebKit changes URL before anything has happened
    BOOL _closing;
    NSMutableArray *_asked;         // EHWKAnswers that wait until the page has left; nil: it wasn't told to, or it stayed
    WKNavigation *_leave;           // to about:blank, for them; nil: it has left
    NSMutableArray *_kept;          // blocks: what would have been told since, and is if the page stays
    NSString *_allowed;             // the address that the page itself was last allowed to go to; nil: a frame of it was
    NSUInteger _news;               // how many times something that the app must hear before any message is still to be told
    NSMutableArray *_early;         // EHWKAnswers: the messages that came meanwhile, in order
    NSString *_documentId;          // of the page that the app was last told of
    BOOL _parsed;                   // the app was told that this one is parsed
    NSMutableArray *_moves;         // blocks: the steps in the page that are told on a later turn
    BOOL _expectsBlankChild;
    BOOL _isChild;                  // of window.open, and WebKit loads it first
    BOOL _dropping;
    WKFrameInfo *_dropFrame;
    NSCountedSet *_fileDrops;      // single files still to come
    NSString *_currentDropFile;
    NSUInteger _drops;              // how many there have been
    EHWKAnswer _question;           // whether the page, which asked to stay, does: a Leaving is its answer. nil: the app isn't thinking of it
    NSUInteger _limits;             // of the time to leave; only the last one counts
    BOOL _stayed;                   // since the last start of a load, one was prevented by the page's beforeunload
    double _zoomFactor;
    BOOL _webviewTag;
    NSArray *_moreArguments;        // webPreferences.additionalArguments
}
@synthesize delegate = _delegate, viewId = _viewId, closed = _closed, preloadScripts = _preloadScripts, userAgent = _userAgent;
@synthesize eventLoadNumber = _eventLoadNumber, spellChecking = _spellChecking;

- (id)initWithConfiguration:(EHViewConfiguration *)configuration setup:(EHWKSetup *)setup store:(EHWKStore *)store {
    if (!(self = [super init])) return nil;
    _viewId = [configuration viewId];
    _delegate = [configuration delegate];
    _setup = [setup retain];
    _store = [store retain];
    _userAgent = [[configuration userAgent] copy];
    _held = [[NSMutableArray alloc] init];
    _loads = [[NSMutableArray alloc] init];
    _untold = [[NSMutableArray alloc] init];
    _early = [[NSMutableArray alloc] init];
    _dropped = [[NSMutableArray alloc] init];
    _fileDrops = [[NSCountedSet alloc] init];
    _fileBlobs = [[NSMutableArray alloc] init];
    _retired = [[NSMutableArray alloc] init];
    _moves = [[NSMutableArray alloc] init];
    _zoomFactor = [EHWKZoomOf([configuration webPreferences]) ?: @1 doubleValue];
    _webviewTag = [[configuration webPreferences][@"webviewTag"] isEqual:@YES];
    _moreArguments = [EHWKArgumentsOf([configuration webPreferences]) copy];
    _link = [[EHWKLink alloc] init];
    [_link setView:self];
    _container = [[EHWKContainer alloc] initWithFrame:[configuration frame]];
    [_container setLink:_link];
    _preloadScripts = [[configuration preloadScripts] copy];
    EHWKOpenRequest *request = (EHWKOpenRequest *)[configuration openRequest];
    _isChild = request != nil;
    _expectsBlankChild = [[request url] isEqual:kBlank];
    [self makePageWith:[request configuration]];
    [self warnOfNoSurface];
    return self;
}

- (void)dealloc {
    _delegate = nil;                // a host that let go without closing has given up its events too
    [self close];
    [_link setView:nil];
    [_dropFrame release]; [_fileDrops release]; [_currentDropFile release];
    [_setup release]; [_store release]; [_link release]; [_container release]; [_held release]; [_loads release];
    [_dropped release]; [_fileBlobs release]; [_retired release]; [_untold release]; [_moves release]; [_asked release]; [_leave release]; [_kept release]; [_allowed release]; [_question release]; [_early release]; [_documentId release];
    [_shownURL release]; [_entryURL release]; [_startedLast release]; [_startedURL release]; [_stoppedURL release]; [_html release]; [_base release];
    [_preloadScripts release]; [_userAgent release]; [_schemes release]; [_moreArguments release];
    [super dealloc];
}

- (NSView *)view { return _container; }
- (NSString *)documentId { return _closed ? nil : [[_documentId retain] autorelease]; }

#pragma mark - The page

- (void)makePage { [self makePageWith:nil]; }

// given: WebKit's, for a child. It has the opener's store and schemes, and the opener's own user scripts and handlers, which mustn't be the
// child's: they have its secrets
- (void)makePageWith:(WKWebViewConfiguration *)given {
    _pages++;
    _clearing = NO;
    [self forgetDrop];
    [_fileDrops removeAllObjects];
    [self setStoppedURL:nil];
    WKWebViewConfiguration *configuration = given ?: [[[WKWebViewConfiguration alloc] init] autorelease];
    if (given) [configuration setUserContentController:[[[WKUserContentController alloc] init] autorelease]];
    else [configuration setWebsiteDataStore:[_store native]];
    [_schemes release];
    _schemes = [[[_store schemes] addTo:configuration] retain];
    [[configuration preferences] setJavaScriptCanOpenWindowsAutomatically:YES];
    _bridge = [[EHWKBridge alloc] initWithSetup:_setup viewId:_viewId];
    [_bridge setWebviewTag:_webviewTag];
    [_bridge setMoreArguments:_moreArguments];
    [_bridge setFileBlobs:_fileBlobs];
    _controller = [[configuration userContentController] retain];
    // Never in the page's own world
    [_controller addScriptMessageHandler:_link contentWorld:[_bridge preloadWorld] name:kHandler];
    [_controller addScriptMessageHandler:_link contentWorld:[_bridge privateWorld] name:kHandler];
    [_controller addScriptMessageHandler:_link contentWorld:[_bridge privateWorld] name:kDropped];
    _page = [[EHWKPage alloc] initWithFrame:[_container bounds] configuration:configuration];
    [_page setLink:_link];
    [self injectScripts];
    [_page setNavigationDelegate:_link];
    [_page setUIDelegate:_link];
    [_page addObserver:_link forKeyPath:@"URL" options:0 context:NULL];
    [_page addObserver:_link forKeyPath:@"title" options:0 context:NULL];
    if ([_userAgent length]) [_page setCustomUserAgent:_userAgent];
    [_page setPageZoom:_zoomFactor];
    [_container setPage:_page];
    [_container addSubview:_page];
}

- (void)injectScripts {
    [_controller removeAllUserScripts];
    for (WKUserScript *script in [_bridge userScriptsForPreloads:_preloadScripts]) { [_controller addUserScript:script]; }
    [_controller addUserScript:[[[WKUserScript alloc] initWithSource:kTellsOfDrops injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO
        inContentWorld:[_bridge privateWorld]] autorelease]];
}

- (void)setPreloadScripts:(NSArray *)scripts {
    if (scripts != _preloadScripts) { [_preloadScripts release]; _preloadScripts = [scripts copy]; }
    if (_closed) return;
    [self injectScripts];
    [self warnOfNoSurface];
}

- (void)warnOfNoSurface {
    if (![_preloadScripts count] || [_setup surface]) return;
    NSString *why = [NSString stringWithFormat:@"no sandbox surface for Electron %@, so no preload runs", [_setup versions][@"electron"]];
    [self later:^(EHWKView *view) { [[view heldDelegate] view:view preloadFailed:why]; }];
}

// spec: electron/sdk/SPI.md, teardown order -- the handler goes first, then _close, then the object. _close ends the page at
//       once, where releasing the view would leave its scripts running for as long as anything holds it
// The view has no page from then on. The block that this gives completes what the host still waits for from it, and so runs the host's code
- (void (^)(void))takeOutPage {
    [_loads removeAllObjects];
    [_kept removeAllObjects];   // they hold the view
    [_question autorelease]; _question = nil;   // it is among the held
    [_dropped removeAllObjects];
    EHWKPage *page = [_page autorelease];
    EHWKBridge *bridge = [_bridge autorelease];
    NSArray *held = [_held autorelease];
    _held = [[NSMutableArray alloc] init];
    [page removeObserver:_link forKeyPath:@"URL"];
    [page removeObserver:_link forKeyPath:@"title"];
    [page setNavigationDelegate:nil];
    [page setUIDelegate:nil];
    WKUserContentController *controller = [_controller autorelease];
    [controller removeScriptMessageHandlerForName:kHandler contentWorld:[bridge preloadWorld]];
    [controller removeScriptMessageHandlerForName:kHandler contentWorld:[bridge privateWorld]];
    [controller removeScriptMessageHandlerForName:kDropped contentWorld:[bridge privateWorld]];
    [controller removeAllUserScripts];
    _page = nil;
    _bridge = nil;
    _controller = nil;
    [_container setPage:nil];
    [page removeFromSuperview];
    [page setLink:nil];
    return [[^{
        [bridge expire];
        for (EHWKAnswer once in [[held copy] autorelease]) {
            once(nil);   // WebKit throws if a handler of its own is never called
        }
        [page _close];
    } copy] autorelease];
}

// Puts another in the page's place. What the old one completes comes on a later turn, when this one is there and loads.
- (void)newPage {
    for (EHWKLoad *load in [[_loads copy] autorelease]) { [self end:load error:cancelled()]; }
    void (^finish)(void) = [self takeOutPage];
    [self makePage];
    NSMutableArray *retired = _retired;
    [retired addObject:finish];
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([retired indexOfObjectIdenticalTo:finish] == NSNotFound) return;   // the view has closed, which ran it
        [retired removeObjectIdenticalTo:finish];
        finish();
    });
}

- (void)close {
    if (_closing) return;
    _closing = _closed = YES;
    NSArray *finishes = [[_retired arrayByAddingObject:[self takeOutPage]] retain];
    [_retired removeAllObjects];
    for (void (^finish)(void) in finishes) {
        finish();
    }
    [finishes release];
}

#pragma mark - Asking and telling

- (id<EHEngineViewDelegate>)heldDelegate {
    [[self retain] autorelease];
    return _closed ? nil : _delegate;
}

- (void)tellOfLoad:(NSInteger)number event:(void (^)(id<EHEngineViewDelegate> delegate))event {
    id<EHEngineViewDelegate> delegate = [self heldDelegate];
    if (!delegate) return;
    if (_asked) {   // what a page that leaves for good still says comes as messages
        EHWKLink *link = _link;
        if (_leave) [_kept addObject:[[^{ [[link view] tellOfLoad:number event:event]; } copy] autorelease]];
        return;
    }
    NSInteger outer = _eventLoadNumber;   // of an event that this one comes inside
    _eventLoadNumber = number;
    @try { event(delegate); }
    @finally { _eventLoadNumber = outer; }
}

// On a later turn, unless the view has closed or gone by then
- (void)later:(void (^)(EHWKView *view))act {
    EHWKLink *link = _link;
    dispatch_async(dispatch_get_main_queue(), ^{
        EHWKView *view = [[[link view] retain] autorelease];
        if (view && ![view closed]) act(view);
    });
}

// A block that gives answer to act once; close gives nil
- (EHWKAnswer)hold:(EHWKAnswer)act {
    __block BOOL answered = NO;
    __block EHWKAnswer mine = nil;   // not retained: _held has it
    NSMutableArray *held = _held;
    EHWKAnswer once = [[^(id answer) {
        if (answered) return;
        answered = YES;
        [[mine retain] autorelease];
        [held removeObjectIdenticalTo:mine];
        act(answer);
    } copy] autorelease];
    mine = once;
    [_held addObject:once];
    return once;
}

#pragma mark - Loading

// One navigation of the main frame is under way at a time, each with an EHWKLoad of its own. A new one that the host asks for is given
// to WebKit once all that came before has ended or is shown. WebKit's events name their WKNavigation; its questions don't.

static BOOL isIn(NSArray *list, id object) { return [list indexOfObjectIdenticalTo:object] != NSNotFound; }

// WebKit's question about it is answered, once
static void settle(EHWKLoad *load, BOOL allow) {
    void (^answer)(WKNavigationActionPolicy) = [load->answer autorelease];
    load->answer = nil;
    if (answer) answer(allow ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (EHWKLoad *)loadOf:(WKNavigation *)navigation {
    for (EHWKLoad *load in _loads) {
        if (navigation && load->navigation == navigation) return load;
    }
    return nil;
}

// What the host asked for last, if it hasn't started
- (EHWKLoad *)next {
    for (EHWKLoad *load in _loads) {
        if (!load->over && load->stage < EHWKStarted && load->kind != EHWKPages) return load;
    }
    return nil;
}

- (void)loadURL:(NSString *)url { [self loadURL:url number:0]; }

// platform: 10.9's NSURL -- URLWithString: gives nil for what a browser takes: http://x/?q=a|b, data:text/html,<p>. This keeps
//           their bytes, and WebKit loads those (addresses_as_they_are). http://a b/ stays no address, as for a browser
static NSURL *escaped(NSString *url) {
    if ([url rangeOfString:@"://"].location == [url rangeOfString:@":"].location && ![NSURL URLWithString:EHWKSiteOf(url)]) return nil;
    NSData *bytes = [url dataUsingEncoding:NSUTF8StringEncoding];
    return bytes ? [(NSURL *)CFURLCreateAbsoluteURLWithBytes(NULL, [bytes bytes], [bytes length], kCFStringEncodingUTF8, NULL, true) autorelease] : nil;
}

- (void)loadURL:(NSString *)url number:(NSInteger)number {
    if (_closed) return;
    NSURL *target = url ? [NSURL URLWithString:url] ?: escaped(url) : nil;
    EHWKLoad *load = [EHWKLoad loadOfKind:[target isFileURL] ? EHWKFile : EHWKAddress url:url];
    load->number = number;
    if (_asked) { [self end:load error:cancelled()]; return; }   // told only if the page stays
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- it says nothing of a load of a javascript: address, which runs nothing
    if (![[target scheme] length] || [[[target scheme] lowercaseString] isEqual:@"javascript"]) {
        NSLog(@"[host] view %ld: not an address that can be loaded", (long)_viewId);
        [self giveUpUnstarted];   // it replaces one that waits, as any other does
        [self sweep];
        [self end:load error:[[target scheme] length] ? cancelled() : loadError(NSURLErrorBadURL, @"the address is not one that can be loaded")];
        return;
    }
    [self takeNewSchemes];
    [self forgetHTML];
    [self begin:load by:^WKNavigation *(EHWKPage *page, NSTimeInterval timeout) {
        // As Electron's file: pages may show any file. UNVERIFIED for what a page may read of it (F10)
        if ([target isFileURL]) return [page loadFileURL:target allowingReadAccessToURL:[NSURL fileURLWithPath:@"/"]];
        return [page loadRequest:[NSURLRequest requestWithURL:target cachePolicy:NSURLRequestUseProtocolCachePolicy timeoutInterval:timeout]];
    }];
}

- (void)forgetHTML { [_html release]; _html = nil; [_base release]; _base = nil; }

- (void)loadHTML:(NSString *)html baseURL:(NSURL *)base {
    if (_closed || _asked) return;
    [self takeNewSchemes];
    [self forgetHTML];
    _html = [html copy];
    _base = [base retain];
    [self begin:[EHWKLoad loadOfKind:EHWKMade url:[base absoluteString] ?: kBlank]
             by:^WKNavigation *(EHWKPage *page, NSTimeInterval timeout) { return [page loadHTMLString:html ?: @"" baseURL:base]; }];
}

- (void)begin:(EHWKLoad *)load by:(WKNavigation *(^)(EHWKPage *page, NSTimeInterval timeout))act {
    [self giveUpUnstarted];
    load->act = [act copy];
    [_loads addObject:load];
    [self giveNext];
}

- (void)giveNext {
    EHWKLoad *next = [self next];
    if (!next || next->stage != EHWKWaits || _clearing || _closed || _asked) return;
    for (EHWKLoad *other in _loads) {
        if (other != next && !other->late && other->stage < EHWKCommitted) {
            next->waited = YES;
            [self clearWay];
            return;
        }
    }
    [self give:next];
}

// How long WebKit may be silent about a load before it is given again; each time twice as long
static const double kSilence = 4;
static const int kTimes = 3;

- (void)give:(EHWKLoad *)load {
    load->stage = EHWKGiven;
    load->times++;
    load->inPage = load->crossed = NO;
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- a request's timeoutInterval is in WebKit's question about it, and about its redirects,
    //           to the microsecond (loadRequest: 60.000021 gave 60.000021). It tells which load the question is about
    if (load->kind == EHWKAddress) {
        _given = _given % 100000 + 1;
        load->timeout = 60 + _given * 1e-6;
    }
    [[load retain] autorelease];
    _asking = YES;
    load->navigation = [load->act(_page, load->timeout) retain];
    _asking = NO;
    [load->written release];
    load->written = [[self pageURL] copy];   // while a load has only been asked for, that is its address
    if (!load->navigation && load->kind != EHWKRestored) { [self drop:load]; return; }
    if ([_bridge documentId] && (load->kind == EHWKStep || load->waited)) [self checkGiven:load];   // a new WKWebView may ask later
    [self watch:load];
}

// Runs act once WebKit is done with all that it was asked until now, or after limit seconds, if there is a limit; not if the page has been
// replaced by then. href: where the page is; nil if it can't say
- (void)afterWebKit:(double)limit do:(void (^)(EHWKView *view, NSString *href))act {
    __block BOOL done = NO;
    EHWKLink *link = _link;
    NSUInteger pages = _pages;
    void (^once)(id) = [[^(id href) {
        if (done) return;
        done = YES;
        EHWKView *view = [[[link view] retain] autorelease];
        if (view && !view->_closed && view->_pages == pages) act(view, [href isKindOfClass:[NSString class]] ? href : nil);
    } copy] autorelease];
    [_page evaluateJavaScript:@"location.href" inFrame:nil inContentWorld:[_bridge privateWorld]
            completionHandler:^(id href, NSError *error) { once(href); }];
    if (limit) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(limit * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ once(nil); });
}

// WebKit gives up all that is on its way. A page that is too busy to say so can't hold the next load up for long.
- (void)clearWay {
    _clearing = YES;
    for (EHWKLoad *load in [[_loads copy] autorelease]) {
        // platform: Aqua WebKit 9625.2.8.11.9.3 -- the error of a load that is stopped just as its answer comes is "frame load interrupted"
        if (load->stage == EHWKStarted) load->refused = YES;
        settle(load, NO);   // a redirect's
    }
    [_page stopLoading];
    [self sweepWithin:3 then:^(EHWKView *view) {
        view->_clearing = NO;
        [view giveNext];
    }];
}

- (void)sweep { [self sweepWithin:0 then:nil]; }

// platform: Aqua WebKit 9625.2.8.11.9.3 -- about a step to another document it asked 2 to 3 ms after it had answered a script that was
//           sent later, stopLoading or not
static BOOL mayBeAskedLate(EHWKLoad *load) { return load->stage == EHWKGiven && (load->kind == EHWKStep || load->kind == EHWKRestored); }

// Lets go of the loads that are on their way now and must not be: WebKit has asked about any other, if it is going to, by the time that
// the script is answered
- (void)sweepWithin:(double)limit then:(void (^)(EHWKView *view))then {
    NSMutableArray *these = [NSMutableArray array];
    for (EHWKLoad *load in _loads) {
        if ((load->over || then) && !load->late && load->stage != EHWKWaits && load->stage < EHWKCommitted) [these addObject:load];
    }
    if (![these count] && !then) return;
    [self afterWebKit:limit do:^(EHWKView *view, NSString *href) {
        for (EHWKLoad *load in these) {
            if (isIn(view->_loads, load) && load->stage < EHWKCommitted) {
                if (!mayBeAskedLate(load)) { [view drop:load]; continue; }
                [view end:load error:cancelled()];
                load->late = YES;
                [view noteStopped];
                [view after:1 do:^(EHWKView *same) { [same forget:load]; }];
            }
        }
        [view observed:@"URL"];
        if (then) then(view);
    }];
}

- (void)after:(double)seconds do:(void (^)(EHWKView *view))act {
    EHWKLink *link = _link;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        EHWKView *view = [[[link view] retain] autorelease];
        if (view && !view->_closed) act(view);
    });
}

// A step in the page is never asked about, and a load that WebKit drops isn't either.
- (void)checkGiven:(EHWKLoad *)load {
    int times = load->times;
    [self afterWebKit:0 do:^(EHWKView *view, NSString *href) {
        if (load->over || load->times != times || load->stage != EHWKGiven) return;
        if (load->kind != EHWKStep) { [view giveAgain:load]; return; }
        if (href && ![href isEqual:view->_shownURL]) { [view load:load movedTo:href]; return; }
        // WebKit asks later, or the step was to an entry of the same address
        [view after:0.25 do:^(EHWKView *same) { if (!load->over && load->stage == EHWKGiven) [same forget:load]; }];
    }];
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- it tells no public delegate of a move in the page. A script sent after it is run after
//           it, and one that turned out to load the document again has started by then. href is another address than the load's if the
//           page's popstate listener has changed it
- (void)checkMoved:(EHWKLoad *)load {
    int times = load->times;
    [self afterWebKit:0 do:^(EHWKView *view, NSString *href) {
        if (load->over || load->times != times || load->stage != EHWKAllowed) return;
        if (load->crossed || !href) [view giveAgain:load]; else [view load:load movedTo:href];
    }];
}

- (void)load:(EHWKLoad *)load movedTo:(NSString *)url {
    [[load retain] autorelease];
    load->over = YES;
    [self forget:load];
    [self movedToURL:url number:load->number];
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- seen now and then on a busy machine: it drops a load without a word, asked about or not,
//           if another was on its way
- (void)watch:(EHWKLoad *)load {
    int times = load->times;
    EHWKStage stage = load->stage;
    BOOL (^silent)(EHWKView *) = ^BOOL(EHWKView *view) { return !load->over && load->times == times && load->stage == stage && isIn(view->_loads, load); };
    [self after:kSilence * (1 << (times - 1)) do:^(EHWKView *view) {
        if (silent(view)) [view afterWebKit:0 do:^(EHWKView *same, NSString *href) {
            if (silent(same)) { if (mayBeAskedLate(load)) [same forget:load]; else [same giveAgain:load]; }
        }];   // unless the page is only busy
    }];
}

// Another navigation has come between, for which WebKit may have dropped this one
- (void)doubt:(EHWKLoad *)load {
    load->crossed = YES;
    if (load->inPage || load->stage == EHWKAsked) return;   // looked at later
    int times = load->times;
    [self afterWebKit:0 do:^(EHWKView *view, NSString *href) {
        if (!load->over && load->times == times && times < kTimes && (load->stage == EHWKGiven || load->stage == EHWKAllowed)) [view giveAgain:load];
    }];
}

- (void)giveAgain:(EHWKLoad *)load {
    [[load retain] autorelease];
    if (load->times >= kTimes || load->kind == EHWKRestored) {
        if (!load->number) { [self forget:load]; return; }   // it may still come
        [self end:load error:loadError(NSURLErrorTimedOut, @"the load was never begun")];
        [self drop:load];
        return;
    }
    EHWKLoad *first = [EHWKLoad loadOfKind:load->kind url:load->url];   // what WebKit may still bring of it
    first->stage = load->stage;
    first->timeout = load->timeout;
    first->written = [load->written copy];
    first->navigation = load->navigation;
    first->over = YES;
    [_loads insertObject:first atIndex:0];
    load->navigation = nil;
    load->stage = EHWKWaits;
    [self giveNext];
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- a load that is stopped, refused or replaced before it starts ends without a word
- (void)giveUpUnstarted {
    if (_question && !_asked) _question(@(EHWKReplaced));
    for (EHWKLoad *load in [[_loads copy] autorelease]) {
        if (!load->over && load->stage < EHWKStarted) {
            [self end:load error:cancelled()];
            if (load->stage == EHWKWaits) [self forget:load];
            else if (load->stage == EHWKAsked) { settle(load, NO); [self drop:load]; }
        }
    }
}

// The end of a load that WebKit won't tell of: on a later turn, and only to who numbered it
- (void)end:(EHWKLoad *)load error:(NSError *)error {
    if (load->over) return;
    load->over = YES;
    if (!load->number) return;
    load->error = [error retain];
    [_untold addObject:load];
    [self later:^(EHWKView *view) { [view tellEnds]; }];
}

- (void)forget:(EHWKLoad *)load { [_loads removeObjectIdenticalTo:load]; }

// Nothing that WebKit still says of it is told
- (void)drop:(EHWKLoad *)load {
    [[load retain] autorelease];
    [self end:load error:cancelled()];
    [self forget:load];
    if (load->navigation) {
        [_dropped addObject:load->navigation];
        if ([_dropped count] > 8) [_dropped removeObjectAtIndex:0];
    }
    if (load->stage < EHWKCommitted) [self noteStopped];
}

- (void)tellEnds {
    while (!_closed && [_untold count]) {
        EHWKLoad *load = [[_untold[0] retain] autorelease];
        [_untold removeObjectAtIndex:0];
        [self tellOfLoad:load->number event:^(id<EHEngineViewDelegate> delegate) {
            [delegate view:self didFailLoadOfURL:load->url ?: @"" error:load->error];
        }];
    }
}

#pragma mark - What the page view asks and tells

// nil: the page's own, but it can't go now
- (EHWKLoad *)loadAskedAbout:(WKNavigationAction *)action url:(NSString *)url {
    WKNavigationType type = [action navigationType];
    NSTimeInterval timeout = [[action request] timeoutInterval];
    if (type == WKNavigationTypeOther)
        for (EHWKLoad *load in _loads) {
            if (load->timeout && load->stage < EHWKCommitted && fabs(load->timeout - timeout) < 4e-7) return load;
        }
    for (EHWKLoad *load in _loads) {
        if (load->stage == EHWKGiven && load->kind != EHWKAddress) {
            WKNavigationType its = load->kind == EHWKStep ? WKNavigationTypeBackForward : load->kind == EHWKReload ? WKNavigationTypeReload : WKNavigationTypeOther;
            BOOL sameURL = [url isEqual:load->url] || [url isEqual:load->written];
            // platform: Aqua WebKit 9625.2.8.11.9.3 -- the type of what interactionState loads was Other once and BackForward once
            if (load->kind == EHWKRestored ? sameURL : type == its && (sameURL || type == WKNavigationTypeReload)) return load;
        }
    }
    EHWKLoad *next = [self next];
    if (next && next->inPage && next->stage == EHWKAllowed) [self load:next movedTo:next->written];   // and its listeners now go on
    else if (next && next->stage == EHWKAsked) [self giveUpUnstarted];   // the page doesn't wait for the host's answer
    else if (next) {   // the host's replaces it, but may not have started: WebKit then drops it
        if (next->stage == EHWKAllowed) [self doubt:next];   // a second line of defence: no test fails without it, as the watch does it later
        return nil;
    }
    if (_closed || _asked || [self next]) return nil;
    for (EHWKLoad *each in [[_loads copy] autorelease]) {   // it has been there: WebKit says no more of a step in the page
        if (each->kind == EHWKPages && each->stage == EHWKAllowed && each->inPage) [self forget:each];
    }
    EHWKLoad *load = [EHWKLoad loadOfKind:EHWKPages url:url];
    load->stage = EHWKGiven;
    [_loads addObject:load];
    return load;
}

- (void)decideAction:(WKNavigationAction *)action answer:(void (^)(WKNavigationActionPolicy))answer {
    [self decideAction:action checkedDrop:NO answer:answer];
}

- (void)decideAction:(WKNavigationAction *)action checkedDrop:(BOOL)checked answer:(void (^)(WKNavigationActionPolicy))answer {
    NSString *url = EHWKTextOfURL([[action request] URL]) ?: @"";
    // <a download>, which Electron begins without asking about a navigation; the app is asked where it goes
    if ([action shouldPerformDownload]) { answer(WKNavigationActionPolicyDownload); return; }
    // No target: a new window, whose request the host is asked about by itself
    if (![action targetFrame]) { answer(WKNavigationActionPolicyAllow); return; }
    BOOL isMainFrame = [[action targetFrame] isMainFrame];
    // spec: webPreferences.navigateOnDragDrop, which is always false -- what is dropped never replaces the page.
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- it shows a link or file that the page doesn't take, for a program built with an old SDK. That
    // load has the page's main frame for its source and no referrer; the host's loads have no source
    NSURL *target = [[action request] URL];
    NSString *file = [target isFileURL] ? [[target URLByStandardizingPath] path] : nil;
    BOOL pending = file && [_fileDrops containsObject:file];
    if (!checked && (_dropping || pending || isPromised(file)) && isMainFrame && [[action sourceFrame] isMainFrame] && [action navigationType] == WKNavigationTypeOther
        && ![[action request] valueForHTTPHeaderField:@"Referer"]) {
        if (pending) [_fileDrops removeObject:file];
        if (!_dropFrame || !_dropping || (pending && ![file isEqual:_currentDropFile])) { answer(WKNavigationActionPolicyCancel); return; }
        // Capture runs before the page's listeners. Only after dispatch can we distinguish
        // a page that took the drop and navigated itself from WebKit's default navigation.
        EHWKLink *link = _link;
        NSUInteger drop = _drops, pages = _pages;
        NSString *acceptedFile = pending ? nil : _currentDropFile;
        EHWKAnswer once = [self hold:^(NSNumber *prevented) {
            EHWKView *view = [link view];
            if (view && view->_pages == pages && view->_drops == drop && [prevented boolValue]) {
                // Navigation may discard the document before its timer can report acceptance.
                if (acceptedFile) [view->_fileDrops removeObject:acceptedFile];
                [view decideAction:action checkedDrop:YES answer:answer];
            } else answer(WKNavigationActionPolicyCancel);
        }];
        [_page evaluateJavaScript:@"globalThis.recaulkDrop.defaultPrevented" inFrame:_dropFrame inContentWorld:[_bridge privateWorld]
                completionHandler:^(id result, NSError *error) { once(error ? nil : result); }];
        return;
    }
    // What a child begins with. The host has allowed it with the child, and an opener writes in it at once
    if (_isChild && isMainFrame && !_shownURL && [url isEqual:kBlank]) { answer(WKNavigationActionPolicyAllow); return; }
    if (_asked && isMainFrame) {
        [self setAllowed:url];
        answer([url isEqual:kBlank] ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
        return;
    }
    EHWKLoad *started = isMainFrame ? [self provisional] : nil;
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- it is at the new address already when it asks about a redirect, and at a step's only later
    if (started && [url isEqual:[self pageURL]]) {
        [started->redirect release];
        started->redirect = [url copy];
    }
    if (isMainFrame) [self noteBlob:url of:action];
    EHWKLoad *load = isMainFrame ? [self loadAskedAbout:action url:url] : nil;
    [[load retain] autorelease];
    if (isMainFrame && (!load || load->over)) {
        answer(WKNavigationActionPolicyCancel);
        if (load && load->stage < EHWKStarted) [self drop:load];
        return;
    }
    EHWKLink *link = _link;
    EHWKAnswer once;
    if (load) {
        settle(load, NO);   // it has none, unless WebKit asks twice at once
        load->answer = [answer copy];
        if (load->stage == EHWKGiven) {
            load->stage = EHWKAsked;
            [load->written release];
            load->written = [url copy];
            if (load->mayGo) { [self load:load mayGo:YES to:url]; return; }   // given again
        }
        int asks = ++load->asks;
        once = [self hold:^(NSNumber *policy) {
            if (load->asks != asks || !load->answer) return;   // WebKit has its answer: another load took this one's place
            EHWKView *view = [link view];
            BOOL allow = [policy integerValue] == EHPolicyAllow;
            if ([policy integerValue] == EHPolicyDownload) {   // and for the load, as if it wasn't allowed
                void (^become)(WKNavigationActionPolicy) = [load->answer autorelease];
                load->answer = nil;
                become(WKNavigationActionPolicyDownload);
            }
            if (view && isIn(view->_loads, load)) [view load:load mayGo:allow to:url]; else settle(load, NO);
        }];
    } else once = [self hold:^(NSNumber *policy) {
        BOOL allow = [policy integerValue] == EHPolicyAllow;
        EHWKView *view = [link view];
        if (allow && view && !view->_asked) [view setAllowed:nil];
        answer(allow ? WKNavigationActionPolicyAllow : [policy integerValue] == EHPolicyDownload ? WKNavigationActionPolicyDownload : WKNavigationActionPolicyCancel);
    }];
    id<EHEngineViewDelegate> delegate = [self heldDelegate];
    if (!delegate) { once(@(EHPolicyCancel)); return; }
    [delegate view:self decideNavigationToURL:url isMainFrame:isMainFrame decision:^(EHPolicy policy) { once(@(policy)); }];
}

// A blob: address made by a file: page names no maker: blob:null/ and a random part, as one made by a page without an origin does. So what a
// file: page itself leads to is remembered, for when it is shown again
- (void)noteBlob:(NSString *)url of:(WKNavigationAction *)action {
    NSString *bare = withoutFragment(url);
    if (![bare hasPrefix:@"blob:null/"] || ![EHWKOriginOfFrame([action sourceFrame]) isEqual:@"file://"] || [_fileBlobs containsObject:bare]) return;
    [_fileBlobs addObject:bare];
    if ([_fileBlobs count] > 64) [_fileBlobs removeObjectAtIndex:0];
}

- (void)load:(EHWKLoad *)load mayGo:(BOOL)allow to:(NSString *)url {
    [[load retain] autorelease];
    BOOL first = load->stage == EHWKAsked;   // else a redirect's
    if (!allow) {
        settle(load, NO);
        // WebKit's question about a redirect doesn't say whose it is, but for a load with a timeout of its own
        for (EHWKLoad *each in _loads) {
            if (each == load || (load->kind == EHWKPages && !each->timeout)) each->refused = YES;
        }
        if (first) [self drop:load];
        return;
    }
    [self setAllowed:url];
    if (first) {
        load->stage = EHWKAllowed;
        load->mayGo = YES;
        load->inPage = (load->kind == EHWKAddress || load->kind == EHWKFile || load->kind == EHWKPages) && [self isInPage:url];
    }
    BOOL again = first && load->crossed && !load->inPage && load->times < kTimes;   // WebKit was told to stop while the host decided
    settle(load, !again);
    if (!first || load->kind == EHWKPages || load->over) return;
    if (again) [self giveAgain:load];
    else if (load->inPage) [self checkMoved:load];
    else [self watch:load];
}

- (void)decideResponse:(WKNavigationResponse *)response answer:(void (^)(WKNavigationResponsePolicy))answer {
    EHWKAnswer once = [self hold:^(NSNumber *policy) {
        NSInteger way = [policy integerValue];
        answer(way == EHPolicyAllow ? WKNavigationResponsePolicyAllow : way == EHPolicyDownload ? WKNavigationResponsePolicyDownload : WKNavigationResponsePolicyCancel);
    }];
    id<EHEngineViewDelegate> delegate = [self heldDelegate];
    if (!delegate) { once(@(EHPolicyCancel)); return; }
    [delegate view:self decideResponse:[response response] canShow:[response canShowMIMEType] decision:^(EHPolicy policy) { once(@(policy)); }];
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- for a page's own response this comes before the load fails, with "frame load interrupted"
- (void)becameDownload:(WKDownload *)native ofPage:(BOOL)ofPage {
    [[self retain] autorelease];
    EHWKLoad *load = ofPage ? [self provisional] : nil;
    if (load) load->refused = YES;
    EHWKDownload *download = [EHWKDownload downloadWithNative:native];
    EHWKEngine *engine = [_store engine];
    [[engine delegate] engine:engine startedDownload:download inView:self];
    [download begin];
}

// A navigation that WebKit hasn't told of yet, and that isn't one of those let go
- (EHWKLoad *)unknown:(WKNavigation *)navigation {
    EHWKLoad *load = nil;
    for (EHWKLoad *each in _loads) {
        if (!each->over && !each->navigation && each->stage == EHWKAllowed && (each->kind == EHWKPages || each->kind == EHWKRestored)) load = each;
    }
    if (!load) {
        load = [EHWKLoad loadOfKind:EHWKPages url:nil];
        [_loads addObject:load];
    }
    load->navigation = [navigation retain];
    return load;
}

- (void)started:(WKNavigation *)navigation {
    if (_asked && (!_leave || navigation == _leave)) return;
    // platform: the same -- only inside this call is WKWebView.URL surely this navigation's address: read in didStartProvisionalLoadForFrameShared
    NSString *url = [self pageURL];
    [_startedLast autorelease]; _startedLast = [navigation retain];
    [_startedURL autorelease]; _startedURL = [url copy];
    _stayed = NO;
    [self setStoppedURL:nil];
    EHWKLoad *load = [self loadOf:navigation], *next = [self next];
    // wk_panels blank_finishes on Aqua WebKit: start, commit and finish all carried nil.
    // Give only that first start its own load. A pending replacement must keep its own decision.
    if (_expectsBlankChild && !navigation && !_shownURL) {
        load = [EHWKLoad loadOfKind:EHWKPages url:kBlank];
        load->blankChild = YES;
        [_loads addObject:load];
    }
    _expectsBlankChild = NO;
    if (!load && !isIn(_dropped, navigation) && (!next || (next->kind == EHWKRestored && next->stage == EHWKAllowed))) load = [self unknown:navigation];
    if (load) {
        [load->written release];
        load->written = [url copy];
        if (!load->url) load->url = [url copy];
    }
    if (!load || load->over) {   // it was allowed, and then replaced or stopped
        if (load) load->stage = EHWKStarted;
        if (_asked) return;
        // To stop it stops the next one too, if WebKit has that
        if (next && next->times < kTimes && (next->stage == EHWKGiven || next->stage == EHWKAllowed)) { [self giveAgain:next]; return; }
        if (next && next->stage == EHWKAsked) next->crossed = YES;
        [_page stopLoading];
        return;
    }
    load->stage = EHWKStarted;
    for (EHWKLoad *each in [[_loads copy] autorelease]) {   // the page went somewhere else after all
        if (!load->blankChild && each != load && each->kind == EHWKPages && each->stage == EHWKAllowed) [self forget:each];
    }
    [self tellOfLoad:load->number event:^(id<EHEngineViewDelegate> delegate) { [delegate viewDidStartLoading:self]; }];
}

- (void)redirected:(WKNavigation *)navigation {
    EHWKLoad *load = [self loadOf:navigation];
    // If the load is forgotten before commit, its original address is no longer a safe fallback.
    if (navigation == _startedLast) { [_startedURL release]; _startedURL = nil; }
    if (!load) return;
    if (load->over) { [load->written release]; load->written = nil; return; }
    // Its own question names the address. WKWebView.URL may be that of a step which the page has begun since
    NSString *url = [[load->redirect retain] autorelease] ?: [self isPagesNext:[self pageURL]] ? load->written : [self pageURL];
    [load->redirect release]; load->redirect = nil;
    [url retain];
    [load->written release];
    load->written = url;
    if (navigation == _startedLast) _startedURL = [url copy];
    [self tellOfLoad:0 event:^(id<EHEngineViewDelegate> delegate) { [delegate view:self willRedirectToURL:url]; }];
}

- (void)setAllowed:(NSString *)url { [_allowed autorelease]; _allowed = [url copy]; }
- (void)setShownURL:(NSString *)url { [_shownURL autorelease]; _shownURL = [url copy]; }
- (void)setEntryURL:(NSString *)url { [_entryURL autorelease]; _entryURL = [url copy]; }
- (void)setStoppedURL:(NSString *)url { [_stoppedURL autorelease]; _stoppedURL = [url copy]; }

- (NSString *)currentEntryURL { return EHWKTextOfURL([[[_page backForwardList] currentItem] URL]); }

- (void)committed:(WKNavigation *)navigation {
    [self forgetDrop];
    if (_question) _question(@(EHWKGone));   // a second line of defence, as another page can come only from another site
    if (_asked) { [self left]; return; }   // whichever it is, the page is no longer shown
    EHWKLoad *load = [self loadOf:navigation], *next = [self next];
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- WKWebView.URL is now the address of whatever it was asked for last, and the history's current
    //           entry is one that the page before could still move to. Only what this navigation itself told is the new page's
    NSString *url = [[(load ? load->written : navigation && navigation == _startedLast ? _startedURL : nil) retain] autorelease];
    if (load && load->over) { [self forget:load]; load = nil; }   // shown all the same, after its end was told
    if (!navigation && !_shownURL) {
        for (EHWKLoad *each in _loads) {
            if (each->blankChild && !each->over && each->stage == EHWKStarted) {
                load = each;
                url = [[each->url retain] autorelease];   // pageURL can already name a replacement
                break;
            }
        }
    }
    if (!load) load = [self unknown:navigation];
    if (!url) {
        NSLog(@"[host] view %ld: a page is shown whose address isn't known", (long)_viewId);
        url = @"";   // until it speaks for itself
    }
    if (load->kind >= EHWKReload) [self forgetHTML];
    load->stage = EHWKCommitted;
    [self setShownURL:url];
    [self setEntryURL:[self currentEntryURL]];
    [_bridge didCommitURL:url];
    NSString *document = [_bridge documentId];
    if (![url length]) [self afterWebKit:0 do:^(EHWKView *view, NSString *href) {   // it may have no voice
        if (!href || [view->_shownURL length] || ![document isEqual:[view->_bridge documentId]]) return;
        [view setShownURL:href];
        [view->_bridge didMoveToURL:href];
    }];
    for (EHWKLoad *each in [[_loads copy] autorelease]) {
        if (each != load && each != next) {
            if (load->blankChild && each->kind == EHWKPages && each->stage < EHWKStarted) continue;
            if (each->answer) settle(each, NO);
            [self drop:each];   // WebKit leaves out the end of a load that was shown before this one
        }
    }
    if (next && next != load && next->stage != EHWKWaits) [self doubt:next];
    _news++;   // the app may show a dialog when it hears of an end, and the new page goes on under it
    [self tellEnds];   // of what was shown before this
    // Unless the page has moved on again under that dialog, and the app knows
    if ([document isEqual:[_bridge documentId]]) [self tellOfLoad:0 event:^(id<EHEngineViewDelegate> delegate) {
        [_documentId release];
        _documentId = [document copy];
        _parsed = NO;
        [delegate view:self didCommitURL:url];
    }];
    [self newsTold];
}

- (void)parsed {
    if (_parsed || !_documentId || ![_documentId isEqual:[_bridge documentId]]) return;
    _parsed = YES;
    [self tellOfLoad:0 event:^(id<EHEngineViewDelegate> delegate) {
        if ([delegate respondsToSelector:@selector(viewDOMDidLoad:)]) [delegate viewDOMDidLoad:self];
    }];
}

- (void)finished:(WKNavigation *)navigation {
    EHWKLoad *load = [[[self loadOf:navigation] retain] autorelease];
    if (!navigation) for (EHWKLoad *each in _loads) {
        if (each->blankChild && each->stage == EHWKCommitted) { load = [[each retain] autorelease]; break; }
    }
    if (!load || load->over) return;
    load->over = YES;
    [self forget:load];
    // A sandboxed document can't be heard, so the end stands for it, unless the page is on its way to another
    if (![_bridge hears] && ![self isLoadingAnother] && ![self isPagesNext:[self pageURL]]) [self parsed];
    NSString *url = [self currentURL];
    [self tellOfLoad:load->number event:^(id<EHEngineViewDelegate> delegate) { [delegate view:self didFinishLoadOfURL:url]; }];
}

- (void)failed:(WKNavigation *)navigation error:(NSError *)error {
    if (_asked && (!_leave || navigation == _leave)) { [self left]; return; }
    EHWKLoad *load = [[[self loadOf:navigation] retain] autorelease];
    if (load) [self forget:load];
    if (load ? load->over : isIn(_dropped, navigation)) return;
    if (load) load->over = YES;
    // platform: the same -- nor does it tell that the page which was shown, and still loading, was stopped for this one
    if (![_page isLoading]) for (EHWKLoad *each in [[_loads copy] autorelease]) {
        if (each->stage == EHWKCommitted) [self drop:each];
    }
    NSURL *failing = [error userInfo][NSURLErrorFailingURLErrorKey];
    NSString *url = ([failing isKindOfClass:[NSURL class]] ? EHWKTextOfURL(failing) : nil)
        ?: [error userInfo][NSURLErrorFailingURLStringErrorKey] ?: (load ? load->url : nil) ?: [self currentURL];
    // platform: the same -- "frame load interrupted", where the host refused a redirect
    if (load && load->refused) error = cancelled();
    [self tellOfLoad:load ? load->number : 0 event:^(id<EHEngineViewDelegate> delegate) {
        [delegate view:self didFailLoadOfURL:url error:error];
    }];
}

- (void)processGone {
    if (_closed) return;
    [[self retain] autorelease];
    if (_question) _question(@(EHWKGone));
    if (_asked) { [self left]; return; }
    NSArray *open = [[_loads copy] autorelease];
    _clearing = NO;
    for (EHWKLoad *load in open) {
        settle(load, NO);
        [self end:load error:loadError(NSURLErrorNetworkConnectionLost, @"the page's process has gone")];
        [self drop:load];
    }
    [_bridge expire];   // what this completes may begin a load, which goes on
    [self tellEnds];   // before what it tells next
    [self tellOfLoad:0 event:^(id<EHEngineViewDelegate> delegate) { [delegate view:self pageProcessGone:@"crashed"]; }];
}

- (void)reloadIgnoringCache:(BOOL)ignoringCache {
    if (_closed || _asked) return;
    if ([self lacksSchemes]) { [self replacePageKeepingHistory:YES]; return; }   // which loads it again
    // As Electron, measured: the first load is given up, and begins again. WKWebView would let it go on, and call that a reload
    if (!_shownURL) { [self loadAgain]; return; }
    [self begin:[EHWKLoad loadOfKind:EHWKReload url:_shownURL]
             by:^WKNavigation *(EHWKPage *page, NSTimeInterval timeout) { return ignoringCache ? [page reloadFromOrigin] : [page reload]; }];
}

- (void)stop {
    if (_closed || _asked) return;
    [self giveUpUnstarted];
    if (_clearing) return;
    for (EHWKLoad *load in _loads) {
        if (load->stage < EHWKCommitted) { [self clearWay]; return; }
    }
    [_page stopLoading];
}

// What is shown, or was to be first
- (NSString *)contentURL {
    if (_shownURL) return _shownURL;
    for (EHWKLoad *load in _loads) {
        if (!load->over) return load->url;
    }
    return nil;
}

- (void)loadAgain { [self load:[self contentURL] html:_html base:_base]; }

- (void)load:(NSString *)url html:(NSString *)html base:(NSURL *)base {
    [[html retain] autorelease]; [[base retain] autorelease];
    if (html) [self loadHTML:html baseURL:base]; else if ([url length]) [self loadURL:url];
}

// The same content again in a new WKWebView, which has a process, secrets and tokens of its own
- (void)replacePageKeepingHistory:(BOOL)keepsHistory {
    NSString *url = [[[self contentURL] retain] autorelease], *html = [[_html retain] autorelease];
    NSURL *base = [[_base retain] autorelease];
    id state = nil;
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- setting it loads its current entry, which what loadHTML: showed doesn't have
    if (keepsHistory && !html && _shownURL && [[self currentEntryURL] isEqual:url]) state = [[[_page interactionState] retain] autorelease];
    [self newPage];
    if (state) [self begin:[EHWKLoad loadOfKind:EHWKRestored url:url]
                        by:^WKNavigation *(EHWKPage *page, NSTimeInterval timeout) { [page setInteractionState:state]; return nil; }];
    else [self load:url html:html base:base];
}

- (BOOL)lacksSchemes { return ![[[_store schemes] names] isSubsetOfSet:_schemes]; }

// Before a load: a WKWebView knows only the schemes that it was made with, so another one takes its place, with the history. The page
// goes without being asked or told.
// platform: Aqua WebKit 9625.2.8.11.9.3 -- the list is there as soon as interactionState is set, and of the load that this begins
//           nothing is told if another is asked for in the same turn
- (void)takeNewSchemes {
    if (![self lacksSchemes]) return;
    WKBackForwardList *list = [_page backForwardList];
    NSUInteger before = [[list backList] count];
    BOOL more = [_page canGoForward];
    id state = [list currentItem] ? [[[_page interactionState] retain] autorelease] : nil;
    [self newPage];
    if (!state) return;
    _asking = YES;
    [_page setInteractionState:state];
    _asking = NO;
    list = [_page backForwardList];
    if ([[list backList] count] != before || [_page canGoForward] != more) NSLog(@"[host] view %ld: its history was lost", (long)_viewId);
}

- (void)reloadInFreshPage { if (!_closed && !_asked) [self replacePageKeepingHistory:YES]; }

- (EHWKLoad *)provisional {
    for (EHWKLoad *load in _loads) {
        if (load->stage == EHWKStarted) return load;
    }
    return nil;
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- URL is the address of a load that has only been asked for, if there is one. While one waits, that
//           of the load which it waits for
- (BOOL)isLoadingAnother {
    for (EHWKLoad *load in _loads) {
        if (load->stage == EHWKStarted || (load->kind != EHWKPages && !load->late && load->stage < EHWKStarted)) return YES;
    }
    return NO;
}
- (NSString *)pageURL { return EHWKTextOfURL([_page URL]) ?: @""; }
// platform: the same -- and of one that never started, which was stopped, or prevented by the page's beforeunload: with isLoading, until
//           another starts or the page moves in itself
- (void)noteStopped { if (_shownURL && [_page isLoading] && ![[self pageURL] isEqual:_shownURL]) [self setStoppedURL:[self pageURL]]; }
- (BOOL)isURLOfStopped { return _stoppedURL && [_page isLoading] && [[self pageURL] isEqual:_stoppedURL]; }
// platform: the same -- and of a step that the page itself takes to another document, as soon as that is allowed
- (BOOL)isPagesNext:(NSString *)url {
    for (EHWKLoad *load in _loads) {
        if (load->kind == EHWKPages && load->stage < EHWKStarted && [url isEqual:load->written] && ![self isInPage:url]) return YES;
    }
    return NO;
}
- (BOOL)hasInitialChildDocument { return _isChild && !_shownURL && _pages == 1; }
- (NSString *)currentURL {
    if (_closed || _asked || (_shownURL && ([self isURLOfStopped] || [self isLoadingAnother] || [self isPagesNext:[self pageURL]] || !EHWKMayMove(_shownURL, [self pageURL])))) return _shownURL ?: @"";
    if ([self hasInitialChildDocument]) return kBlank;   // its opener may write there, whatever is on its way
    EHWKLoad *next = _shownURL ? nil : [self next];
    return next && next->stage == EHWKWaits ? next->url : [self pageURL];
}

- (void)setUserAgent:(NSString *)userAgent {
    if (userAgent != _userAgent) { [_userAgent release]; _userAgent = [userAgent copy]; }
    [_page setCustomUserAgent:[userAgent length] ? userAgent : nil];
}

#pragma mark - Places in the page

// Whether a load of this address is only a step to another place in the document that is shown
- (BOOL)isInPage:(NSString *)url {
    return [url rangeOfString:@"#"].location != NSNotFound && [withoutFragment(url) isEqual:withoutFragment(_shownURL ?: @"")];
}

- (void)movedToURL:(NSString *)url number:(NSInteger)number {
    if (_shownURL && !EHWKMayMove(_shownURL, url)) {   // then it is no step in the page, whatever WKWebView.URL is now
        if (!number) return;
        url = _shownURL;
    }
    [self setShownURL:url];
    [self setEntryURL:[self currentEntryURL]];
    [_bridge didMoveToURL:url];
    [self tellOfLoad:number event:^(id<EHEngineViewDelegate> delegate) { [delegate view:self didNavigateInPageToURL:url]; }];
}

- (void)observed:(NSString *)key {
    if (_closed) return;
    if ([key isEqual:@"title"]) {
        NSString *title = [_page title];   // empty while a new document has none yet
        if ([title length]) [self tellOfLoad:0 event:^(id<EHEngineViewDelegate> delegate) { [delegate view:self didChangeTitle:title]; }];
        return;
    }
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- URL also changes when a load is asked for, and back when it fails; and for a
    //           load that the page began, just before that is told of. What is left is a step in the page.
    NSString *document = [_bridge documentId];
    if (!_asked && ![self provisional] && [self next] && [self next]->stage == EHWKWaits) {   // only the page can say whether it has moved
        [self afterWebKit:0 do:^(EHWKView *view, NSString *href) {
            if (href && [document isEqual:[view->_bridge documentId]] && ![href isEqual:view->_shownURL]) [view movedToURL:href number:0];
        }];
        return;
    }
    NSString *url = EHWKTextOfURL([_page URL]);
    if (_asking || _asked || [self isURLOfStopped] || [self isLoadingAnother] || !url || [url isEqual:_shownURL] || [self isPagesNext:url]) return;
    _news++;
    [_moves addObject:[[^(EHWKView *view) {
        if (![view provisional] && [document isEqual:[view->_bridge documentId]] && ![url isEqual:view->_shownURL]) [view movedToURL:url number:0];
        [view newsTold];
    } copy] autorelease]];
    [self later:^(EHWKView *view) { [view tellMoves]; }];
}
- (void)tellMoves {
    while (!_closed && [_moves count]) {
        void (^tell)(EHWKView *) = [[_moves[0] retain] autorelease];
        [_moves removeObjectAtIndex:0];
        tell(self);
    }
}

// spec: electron/runtime/js/electron/browser-window.js frameOf -- a document's first message from an address that the app hasn't been told
//       of is taken for that of a page which has gone. So a message never overtakes the news of its page.
- (void)holdEarly:(EHWKAnswer)act { [_early addObject:[self hold:act]]; }
- (void)newsTold {
    _news--;
    while (!_news && [_early count]) {
        EHWKAnswer once = [[_early[0] retain] autorelease];
        [_early removeObjectAtIndex:0];
        once(@YES);
    }
}

#pragma mark - History

- (BOOL)step:(NSInteger)offset {   // from the entry that is shown
    if (_closed || _asked || ![[_page backForwardList] itemAtIndex:offset]) return NO;
    [self takeNewSchemes];
    WKBackForwardListItem *item = [[_page backForwardList] itemAtIndex:offset];
    if (!item) return NO;
    [self begin:[EHWKLoad loadOfKind:EHWKStep url:EHWKTextOfURL([item URL])]
             by:^WKNavigation *(EHWKPage *page, NSTimeInterval timeout) { return [page goToBackForwardListItem:item]; }];
    return YES;
}

- (BOOL)goBack { return [self step:-1]; }
- (BOOL)goForward { return [self step:1]; }
- (BOOL)goToIndex:(NSInteger)index {
    return [self step:index - (NSInteger)[[[_page backForwardList] backList] count]];
}
- (BOOL)canGoBack { return [_page canGoBack]; }
- (BOOL)canGoForward { return [_page canGoForward]; }

// platform: Aqua WebKit 9625.2.8.11.9.3 -- the list's current entry is a step's target once that has started, and stays so if it fails
- (NSString *)historyURL {
    for (EHWKLoad *load in _loads) {
        if (load->kind == EHWKStep && !load->over && load->stage < EHWKCommitted) return load->url;
    }
    return _entryURL ?: [self currentEntryURL] ?: @"";
}

// WKWebView can't clear its list, so another one takes its place, and loads the page again.
- (void)clearHistory {
    if (_closed || _asked || (![_page canGoBack] && ![_page canGoForward])) return;
    [self replacePageKeepingHistory:NO];
}

#pragma mark - Zoom and editing

- (double)zoomFactor { return _zoomFactor; }
- (void)setZoomFactor:(double)zoomFactor {
    _zoomFactor = zoomFactor;
    [_page setPageZoom:zoomFactor];
}
- (void)zoomBy:(double)factor { [self setZoomFactor:_zoomFactor * factor]; }

- (void)performEditingCommand:(NSString *)command {
    if ([command isEqual:@"unselect"]) {
        [_page evaluateJavaScript:@"getSelection().removeAllRanges()" inFrame:nil inContentWorld:[_bridge privateWorld] completionHandler:nil];
        return;
    }
    if ([command isEqual:@"copy"]) [_page tryToPerform:@selector(copy:) with:nil];
    else if ([command isEqual:@"cut"]) [_page tryToPerform:@selector(cut:) with:nil];
    else if ([command isEqual:@"paste"]) [_page tryToPerform:@selector(paste:) with:nil];
    else if ([command isEqual:@"selectAll"]) [_page tryToPerform:@selector(selectAll:) with:nil];
    else if ([command isEqual:@"delete"]) [_page tryToPerform:@selector(delete:) with:nil];
    else if ([command isEqual:@"selectWord"]) [_page tryToPerform:@selector(selectWord:) with:nil];
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- WKWebView has no undo: of its own, and gives its window's undo manager the steps
    else if ([command isEqual:@"undo"]) [[_page undoManager] undo];
    else if ([command isEqual:@"redo"]) [[_page undoManager] redo];
}

#pragma mark - Messages

- (NSString *)wireOf:(NSDictionary *)message mode:(NSString *)mode channel:(NSString *)channel {
    NSMutableDictionary *wire = [NSMutableDictionary dictionaryWithDictionary:@{@"channel": channel ?: @"", @"mode": mode}];
    wire[@"args"] = message[@"a"] ?: EHWKCloneText(@[]);
    if (message[@"id"]) wire[@"requestId"] = message[@"id"];
    NSData *json = [NSJSONSerialization dataWithJSONObject:wire options:0 error:NULL];
    return [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease];
}

- (void)received:(NSString *)text frame:(WKFrameInfo *)frame world:(WKContentWorld *)world {
    EHWKLink *link = _link;
    if (_news) { [self holdEarly:^(id told) { if (told) [[link view] received:text frame:frame world:world]; }]; return; }
    NSString *kind = nil;
    EHFrameRef *from = _closed ? nil : [_bridge frameForText:text frame:frame world:world kind:&kind];
    if (!from) return;
    NSDictionary *message = [_bridge message];
    if ([kind isEqual:@"zoom"]) {
        NSNumber *factor = EHWKCloneValue(message[@"a"]);
        if ([factor isKindOfClass:[NSNumber class]] && [factor doubleValue] > 0 && isfinite([factor doubleValue]))
            [self setZoomFactor:[factor doubleValue]];
        return;
    }
    if ([kind isEqual:@"webview-unavailable"]) {
        if (_webviewTag) [_setup noteEntry:@"api:WebviewTag@renderer"];
        return;
    }
    if ([kind isEqual:@"unavailable"]) {
        NSString *name = EHWKCloneValue(message[@"a"]);
        // The app's world wrote it, so it must at least have a name's form; whoever writes it down looks it up in the inventory
        if ([name isKindOfClass:[NSString class]]
            && [[NSPredicate predicateWithFormat:@"SELF MATCHES '[A-Za-z]{1,40}[.][A-Za-z]{1,60}'"] evaluateWithObject:name])
            [_setup noteEntry:[NSString stringWithFormat:@"api:%@@preload", name]];
        return;
    }
    if ([kind isEqual:@"parsed"]) { [self parsed]; return; }
    id<EHEngineViewDelegate> delegate = [self heldDelegate];
    if ([kind isEqual:@"preload-error"]) {
        NSArray *both = EHWKCloneValue(message[@"a"]);
        BOOL whole = [both isKindOfClass:[NSArray class]] && [both count] == 2;
        [delegate view:self preloadFailed:whole ? [NSString stringWithFormat:@"%@: %@", both[0], both[1]] : @"a preload failed"];
        return;
    }
    NSString *channel = message[@"c"], *mode = kind;
    if ([kind isEqual:@"beat"]) { channel = @"__electron_heartbeat"; mode = @"send"; }
    else if ([kind isEqual:@"audio"]) {
        channel = @"__electron_audio_state";
        mode = @"send";
        message = @{@"a": EHWKCloneText(@[EHWKCloneValue(message[@"a"]) ?: @{}])};
    } else if ([kind isEqual:@"sync-unanswered"]) {   // the app gets it, and nobody waits for its answer
        mode = @"send";
        message = @{@"a": message[@"a"] ?: EHWKCloneText(@[])};
    }
    [delegate view:self didReceiveMessage:[EHIPCPayload payloadWithWire:[self wireOf:message mode:mode channel:channel]] from:from];
}

- (void)prompted:(NSString *)prompt frame:(WKFrameInfo *)frame answer:(void (^)(NSString *))answer {
    NSString *text = _closed ? nil : EHWKPromptText(prompt);
    if (!text) { answer(nil); return; }   // the page's own: no panel, and nothing is said of it
    // The empty page that this one is left for has no voice
    BOOL isLeft = _asked && EHWKTextOfURL([[frame request] URL]) && [EHWKTextOfURL([[frame request] URL]) isEqual:kBlank] && ![_shownURL isEqual:kBlank];
    NSString *claimed = isLeft ? nil : [_bridge answerPrompt:prompt frame:frame];
    if (claimed) {
        // What the page says of itself. A step in it that the app hasn't heard of comes in its turn
        if (![_moves count] && ![[_bridge url] isEqual:_shownURL]) [self setShownURL:[_bridge url]];
        answer(claimed);
        return;
    }
    EHWKLink *link = _link;
    if (_news) {
        [self holdEarly:^(id told) { EHWKView *view = told ? [link view] : nil; if (view) [view prompted:prompt frame:frame answer:answer]; else answer(nil); }];
        return;
    }
    NSString *kind = nil;
    EHFrameRef *from = [_bridge frameForText:text frame:frame world:nil kind:&kind];
    if (!from) { answer(nil); return; }
    if ([kind isEqual:@"zoom"]) { answer(EHWKPromptAnswer(@{@"a": EHWKCloneText(@(_zoomFactor))})); return; }
    // Never null from here on: null means that the prompt was not heard, and the page would send the message again
    EHWKAnswer once = [_bridge hold:^(EHIPCPayload *reply) {
        NSData *wire = [[reply wire] isKindOfClass:[NSString class]] ? [[reply wire] dataUsingEncoding:NSUTF8StringEncoding] : nil;
        NSDictionary *given = wire ? [NSJSONSerialization JSONObjectWithData:wire options:0 error:NULL] : nil;
        NSString *value = [given isKindOfClass:[NSDictionary class]] ? given[@"value"] : nil;
        answer(EHWKPromptAnswer([value isKindOfClass:[NSString class]] ? @{@"a": value} : @{@"e": @"sendSync: no answer from the app"}));
    }];
    NSString *wire = [self wireOf:[_bridge message] mode:@"sendSync" channel:[_bridge message][@"c"]];
    id<EHEngineViewDelegate> delegate = [self heldDelegate];
    if (delegate) [delegate view:self answerSyncMessage:[EHIPCPayload payloadWithWire:wire] from:from reply:^(EHIPCPayload *reply) { once(reply); }];
    else once(nil);
}

- (BOOL)isGone:(EHFrameRef *)frame { return !_page || (frame && ![[frame documentId] isEqual:[_bridge documentId]]); }

- (void)deliver:(NSDictionary *)message {
    if (_closed || ![_bridge hasPreload]) return;
    NSMutableDictionary *whole = [NSMutableDictionary dictionaryWithDictionary:message];
    whole[@"d"] = [_bridge documentId];
    NSData *json = [NSJSONSerialization dataWithJSONObject:whole options:0 error:NULL];
    NSString *text = [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease];
    [_page evaluateJavaScript:[NSString stringWithFormat:@"__recaulk.deliver(%@)", text] inFrame:nil inContentWorld:[_bridge preloadWorld]
            completionHandler:nil];
}

- (void)pushMessage:(EHIPCPayload *)message toFrame:(EHFrameRef *)frame {
    if ([self isGone:frame]) return;
    NSData *wire = [[message wire] isKindOfClass:[NSString class]] ? [[message wire] dataUsingEncoding:NSUTF8StringEncoding] : nil;
    NSDictionary *given = wire ? [NSJSONSerialization JSONObjectWithData:wire options:0 error:NULL] : nil;
    if (![given isKindOfClass:[NSDictionary class]]) return;
    if (given[@"requestId"]) {
        BOOL ok = [given[@"ok"] boolValue];
        [self deliver:@{@"k": @"reply", @"id": given[@"requestId"], ok ? @"a" : @"e": given[@"value"] ?: @""}];
    } else if (given[@"channel"] && given[@"args"]) [self deliver:@{@"k": @"event", @"c": given[@"channel"], @"a": given[@"args"]}];
}

// The script's completion value, and a promise's, as clone.js writes it: v and the text, e and an error's, or c where the
// page's content policy forbids eval. g: another document has come, whose performance.timeOrigin isn't the one that was meant.
static NSString *const kEvaluate =
    @"if (began !== null && performance.timeOrigin !== began) return 'g';\n"
    "const clone = (function (module) {\n%@\nreturn clone; })();\n"
    "try { (0, eval)('0'); } catch { return 'c'; }\n"
    "try { return 'v' + clone.encode(await (0, eval)(source)); } catch (e) { return 'e' + String(e); }";

- (void)evaluate:(NSString *)script inFrame:(EHFrameRef *)frame world:(EHWorld)world
      completion:(void (^)(EHIPCPayload *result, NSError *error))completion {
    fixturePhase(fixtureExpression(script));
    if ([self isGone:frame]) { fixturePhase("error"); completion(nil, pageIsGone()); return; }
    EHWKAnswer once = [_bridge hold:^(id answer) {
        fixturePhase([answer isKindOfClass:[NSString class]] ? "result" : "error");
        if ([answer isKindOfClass:[NSString class]]) completion([EHIPCPayload payloadWithWire:answer], nil);
        else completion(nil, answer ?: pageIsGone());
    }];
    WKContentWorld *where = world == EHWorldPreload ? [_bridge preloadWorld] : [WKContentWorld pageWorld];
    EHWKPage *page = _page;
    id began = (frame ? [_bridge timeOrigin] : nil) ?: [NSNull null];
    [page callAsyncJavaScript:[NSString stringWithFormat:kEvaluate, [_setup cloneText]] arguments:@{@"source": script ?: @"", @"began": began} inFrame:nil
               inContentWorld:where completionHandler:^(NSString *result, NSError *error) {
        unichar how = [result isKindOfClass:[NSString class]] && [result length] ? [result characterAtIndex:0] : 0;
        if (how == 'v') once([result substringFromIndex:1]);
        else if (how == 'g') once(pageIsGone());
        else if (how == 'e') once(scriptFailed([result substringFromIndex:1]));
        else if (how != 'c') once(error ?: scriptFailed(@"the script gave nothing"));
        else [page evaluateJavaScript:script ?: @"" inFrame:nil inContentWorld:where completionHandler:^(id value, NSError *why) {
            NSString *said = [why userInfo][@"WKJavaScriptExceptionMessage"];
            if (!why) once(EHWKCloneText(value));
            else once(scriptFailed(said ?: @"the script ran, but the page's content policy forbids eval, and "
                "without it a promise, or a value that is no plain data, can't be given back"));
        }];
    }];
}

- (void)forgetDrop {
    _dropping = NO;
    [_dropFrame release]; _dropFrame = nil;
    [_currentDropFile release]; _currentDropFile = nil;
}

// A page sees the file name alone. Leave ambiguous deliveries guarded.
- (void)tookFileNamed:(NSString *)name {
    NSString *matched = nil;
    for (NSString *path in _fileDrops) {
        if (![[path lastPathComponent] isEqual:name]) continue;
        if (matched) return;
        matched = path;
    }
    if (matched) [_fileDrops removeObject:matched];
}

- (void)receivedDropIn:(WKFrameInfo *)frame {
    if (!_dropping) return;
    [_dropFrame release]; _dropFrame = [frame retain];
}

// The pasteboard spelling need not survive WebKit's URL parser. Refuse ambiguous loads until
// WebKit answers the work queued behind the drop.
- (void)beginDrop {
    [self forgetDrop];
    _dropping = YES;
    _drops++;
}

// It has ended once WebKit is done with it. Without a load none comes any more, and what the page does is its own
// platform: read in WebViewImpl::performDragOperation -- the page is given files only after other programs have been asked for them, which
//           takes as long as it takes
- (void)droppedFiles:(NSArray *)files {
    if (_closed || !_dropping) return;
    NSUInteger drop = _drops;
    if ([files count] == 1) {
        _currentDropFile = [[[[NSURL fileURLWithPath:files[0]] URLByStandardizingPath] path] copy];
        if (_currentDropFile) [_fileDrops addObject:_currentDropFile];
    }
    [self afterWebKit:0 do:^(EHWKView *view, NSString *href) {
        if (view->_drops == drop) [view forgetDrop];
    }];
}

- (void)noteFilePaths:(NSArray *)paths {
    NSMutableArray *entries = [NSMutableArray array];
    for (NSString *path in paths) {
        struct stat file;
        if (![path length] || stat([path fileSystemRepresentation], &file) != 0) continue;   // the file a link names, as WebKit's File has it
        long long modified = file.st_mtimespec.tv_sec * 1000LL + file.st_mtimespec.tv_nsec / 1000000;
        [entries addObject:@{@"path": path, @"name": [path lastPathComponent], @"size": @((long long)file.st_size), @"modified": @(modified)}];
    }
    // WebKit gives the page's process this script and then the files, in the order it was asked
    if ([entries count]) [self deliver:@{@"k": @"files", @"a": entries}];
}

- (void)filesEntering:(NSArray *)paths {
    [self tellOfLoad:0 event:^(id<EHEngineViewDelegate> delegate) { [delegate view:self filesEntering:paths]; }];
}

- (void)chooseFiles:(WKOpenPanelParameters *)parameters answer:(void (^)(NSArray *))answer {
    EHWKAnswer once = [self hold:^(NSArray *paths) {
        NSMutableArray *urls = paths ? [NSMutableArray array] : nil;
        for (NSString *path in paths) { [urls addObject:[NSURL fileURLWithPath:path]]; }
        answer(urls);
    }];
    id<EHEngineViewDelegate> delegate = [self heldDelegate];
    if (delegate) [delegate view:self chooseFiles:@{@"multiple": @([parameters allowsMultipleSelection])} decision:^(NSArray *paths) { once(paths); }];
    else once(nil);
}

- (void)runDialog:(NSString *)kind text:(NSString *)text answer:(void (^)(BOOL accepted))answer {
    EHWKLink *link = _link;
    if (_news) {   // or the app would hear of it before what the page said and did first
        [self holdEarly:^(id told) { EHWKView *view = told ? [link view] : nil; if (view) [view runDialog:kind text:text answer:answer]; else answer(NO); }];
        return;
    }
    EHWKAnswer once = [self hold:^(NSNumber *accepted) { answer([accepted boolValue]); }];
    id<EHEngineViewDelegate> delegate = _asked ? nil : [self heldDelegate];   // a page that is told to leave can't hold that up
    if (delegate) [delegate view:self runDialog:kind text:text ?: @"" decision:^(BOOL accepted) { once(@(accepted)); }];
    else once(nil);
}

- (EHFrameRef *)frameRef:(WKFrameInfo *)frame {
    if ([frame isMainFrame] && [self hasInitialChildDocument])
        return [EHFrameRef frameWithViewId:_viewId documentId:nil frameId:@"main" isMainFrame:YES
                                       url:kBlank origin:EHWKOriginOfFrame(frame) world:EHWorldPage attributed:YES];
    return [_bridge refOfFrame:frame];
}

- (void)decidePermission:(NSString *)permission frame:(WKFrameInfo *)frame answer:(void (^)(WKPermissionDecision))answer {
    EHWKAnswer once = [self hold:^(NSNumber *allow) {
        fixturePhase("permission-decision");
        answer([allow boolValue] ? WKPermissionDecisionGrant : WKPermissionDecisionDeny);
    }];
    id<EHEngineViewDelegate> delegate = [self heldDelegate];
    if (delegate) [delegate view:self decidePermission:permission from:[self frameRef:frame] decision:^(BOOL allow) { once(@(allow)); }];
    else once(nil);
}

#pragma mark - Children

// WebKit waits here, and makes nothing by itself: window.open gives the page null unless this gives a WKWebView made of its configuration
- (WKWebView *)openWith:(WKWebViewConfiguration *)configuration action:(WKNavigationAction *)action features:(WKWindowFeatures *)features {
    [self tellMoves];   // the app must hear first what came before
    [self tellEnds];
    id<EHEngineViewDelegate> delegate = _asked ? nil : [self heldDelegate];
    if (!delegate) return nil;
    NSString *url = EHWKTextOfURL([[action request] URL]);
    WKNavigationType type = [action navigationType];
    // No public API gives the frame's name
    EHWKOpenRequest *request = (EHWKOpenRequest *)[EHWKOpenRequest requestWithURL:[url length] ? url : kBlank frameName:nil features:EHWKFeatures(features)
        viaLink:type == WKNavigationTypeLinkActivated || type == WKNavigationTypeFormSubmitted || type == WKNavigationTypeFormResubmitted
         opener:[self frameRef:[action sourceFrame]]];
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- its policy has been applied. None at all is also what noreferrer and the policy no-referrer give
    [request setReferrer:[[action request] valueForHTTPHeaderField:@"Referer"] ?: @""];
    [request setConfiguration:configuration];
    [request setStore:_store];
    id<EHEngineView> given = [delegate view:self openRequested:request];
    EHWKView *made = [[[request made] retain] autorelease];
    [request setConfiguration:nil];   // the host may keep the request
    [request setMade:nil];
    if (!made) return nil;
    if (given == made && !_closed && !made->_closed && made->_pages == 1) return made->_page;
    [made close];
    return nil;
}

#pragma mark - The window's part

- (BOOL)isFrozen { return [_container frozen]; }
- (void)setFrozen:(BOOL)frozen { [_container setFrozen:frozen]; }

// How far in from the corner to look: past a rounded corner, whose pixels are half background
static const CGFloat kCornerReach = 48;

- (void)edgeColorWithCompletion:(void (^)(NSColor *color))completion {
    NSRect bounds = [_page bounds];
    EHWKAnswer once = [self hold:^(NSColor *color) { completion(color); }];
    if (_closed || NSWidth(bounds) < 1 || NSHeight(bounds) < 1) { once(nil); return; }
    CGFloat reach = MIN(NSWidth(bounds), kCornerReach);
    NSRect row = NSMakeRect(NSWidth(bounds) - reach, NSHeight(bounds) - 1, reach, 1);
    EHWKCapture(_page, row, NO, ^(NSBitmapImageRep *pixels) {
        NSColor *found = nil;
        for (NSInteger x = [pixels pixelsWide] - 1; x >= 0 && !found; x--) {
            // platform: 10.9 colorAtX:y: -- gives the bitmap's own numbers, but calls them calibrated ones
            CGFloat is[4] = {0};
            NSColor *pixel = [pixels colorAtX:x y:0];
            if ([pixel numberOfComponents] == 4) [pixel getComponents:is];
            if (is[3] > 0.99) found = [NSColor colorWithColorSpace:[pixels colorSpace] components:is count:4];
        }
        once(found);
    });
}

- (BOOL)pointDragsWindow:(NSPoint)windowPoint { return NO; }   // no public API tells which parts of a page do

// How long a page may take to leave, but for the time that the app thinks. A busy one mustn't keep its window open.
// By Chromium's source: 500 ms, for beforeunload alone. Here the empty page's commit counts too; measured on
// 10.9.5 at load 11 to 18: under 20 ms.
static const double kLeaveSeconds = 0.5;

// The host closes the view once it is answered YES, and WebKit tells a page of that only when its messages can't reach the app any
// more. So the page is left first, for an empty one, of which nothing is told. No preload runs there: its claim is refused, as the
// bridge isn't told of that page. The page may stay instead, by its beforeunload: then all is as if nobody had asked.
// platform: Aqua WebKit 9625.2.8.11.9.3 -- the page gets beforeunload, then pagehide and visibilitychange before the new one's
//           commit, but no unload
- (void)askToUnloadWithCompletion:(void (^)(BOOL mayClose))completion {
    if (_closed || (!_asked && ![_shownURL length])) { completion(YES); return; }
    EHWKAnswer once = [self hold:^(NSNumber *stays) { completion(![stays boolValue]); }];
    if (_asked) { if (_leave) [_asked addObject:once]; else once(nil); return; }
    [self giveUpUnstarted];
    _asked = [[NSMutableArray alloc] initWithObjects:once, nil];
    [_kept release];
    _kept = [[NSMutableArray alloc] init];
    [self setAllowed:nil];
    // As Electron, which calls NotifyUserActivation here: WebKit asks nobody about a page that no one has touched
    [_page evaluateJavaScript:@"0" inFrame:nil inContentWorld:[_bridge privateWorld] completionHandler:nil];
    fixturePhase("leave");
    _leave = [[_page loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:kBlank]]] retain];
    if (!_leave) { [self left]; return; }
    [self limitLeave];
}

- (void)limitLeave {
    NSUInteger limit = ++_limits;
    [self after:kLeaveSeconds do:^(EHWKView *view) { if (view->_leave && view->_limits == limit) [view left]; }];
}

- (void)left {
    if (_closed || !_asked) return;
    [[self retain] autorelease];
    if (_question) _question(@(EHWKGone));
    [_leave release]; _leave = nil;
    [_kept removeAllObjects];
    NSArray *answers = [[_asked copy] autorelease];
    [_asked removeAllObjects];
    for (EHWKAnswer once in answers) {
        once(nil);
    }
}

// The page has prevented its beforeunload, and waits, with its whole process, until WebKit is answered
// platform: read in FrameLoader::dispatchBeforeUnloadEvent -- it asks once for each navigation, however many frames would stay
- (void)mayUnload:(void (^)(BOOL))answer {
    if (_closed || (_asked && !_leave)) { answer(YES); return; }
    if (!_allowed) { answer(NO); return; }   // only a frame of the page was to go
    if (![_delegate respondsToSelector:@selector(view:pagePreventsUnload:)]) { [self pageStays:YES]; answer(NO); return; }
    if (_question) _question(@(EHWKReplaced));   // a second line of defence: a page can't ask while it waits
    _limits++;   // the app may take its time
    EHWKLink *link = _link;
    EHWKAnswer once = [self hold:^(NSNumber *leaving) {   // nil: the view was closed, or given another page
        EHWKView *view = leaving ? [link view] : nil;
        EHWKLeaving how = leaving ? [leaving integerValue] : EHWKGone;
        if (view) {
            [view->_question autorelease];
            view->_question = nil;
            if (how == EHWKLeaves && view->_leave) [view limitLeave];
            if (how == EHWKStays || how == EHWKReplaced) [view pageStays:how == EHWKStays];
        }
        answer(how == EHWKLeaves || how == EHWKGone);
    }];
    _question = [once retain];
    void (^ask)(EHWKView *) = ^(EHWKView *view) {
        id<EHEngineViewDelegate> delegate = view->_question == once ? [view heldDelegate] : nil;
        if (delegate) [delegate view:view pagePreventsUnload:^(BOOL leaveAnyway) { once(@(leaveAnyway ? EHWKLeaves : EHWKStays)); }];
    };
    // The app hears first what the page said and did before. A second line of defence: in every test WebKit asked later
    if (_news) [self holdEarly:^(id told) { EHWKView *view = told ? [link view] : nil; if (view) ask(view); }]; else ask(self);
}

// byItself: and not because the app wants something else of it now
// platform: Aqua WebKit 9625.2.8.11.9.3 -- it tells no delegate that the load has ended
- (void)pageStays:(BOOL)byItself {
    _stayed = YES;
    // platform: the same -- it stops a load that had started, but one of another site goes on, and is shown with the wrong address
    [self later:^(EHWKView *view) { if ([view provisional] && view->_stayed) [view->_page stopLoading]; }];
    if (_asked) { [self later:^(EHWKView *view) { [view stay]; }]; return; }
    EHWKLoad *load = nil;
    for (EHWKLoad *each in _loads) {
        if (each->stage == EHWKAllowed) load = each;
    }
    BOOL untold = load && load->over;   // it was replaced: the page is asked again for the one that did
    NSInteger number = load ? load->number : 0;
    NSString *url = [[(load ? load->url : _allowed) retain] autorelease];
    if (load) {
        [[load retain] autorelease];
        if (byItself) [self end:load error:stoppedByPage()];
        [self drop:load];
    } else [self noteStopped];
    // Where the page has gone meanwhile. platform: the same -- URL was the address of the load
    NSString *document = [_bridge documentId];
    [self afterWebKit:0 do:^(EHWKView *view, NSString *href) {
        if (href && ![view provisional] && [document isEqual:[view->_bridge documentId]] && ![href isEqual:view->_shownURL]) [view movedToURL:href number:0];
    }];
    if (untold || number || !byItself) return;
    [self later:^(EHWKView *view) {
        [view tellOfLoad:0 event:^(id<EHEngineViewDelegate> delegate) { [delegate view:view didFailLoadOfURL:url error:stoppedByPage()]; }];
    }];
}

- (void)stay {
    if (!_asked || !_leave) return;
    NSArray *answers = [_asked autorelease], *kept = [_kept autorelease];
    _asked = nil;
    _kept = nil;
    [_leave release]; _leave = nil;
    [self noteStopped];
    [self sweep];
    [self observed:@"URL"];   // the page may have moved while it was asked. A second line of defence: WebKit's own news came later in every test
    for (EHWKAnswer once in answers) {
        once(@YES);
    }
    for (void (^tell)(void) in kept) {
        tell();
    }
}

#pragma mark - What is made of the page

- (void)find:(NSString *)text options:(NSDictionary *)options completion:(void (^)(BOOL found))completion {
    EHWKAnswer once = [self hold:^(NSNumber *found) { completion([found boolValue]); }];
    if (_closed) once(nil); else EHWKFind(_page, text, options, ^(BOOL found) { once(@(found)); });
}
- (void)stopFind { [self performEditingCommand:@"unselect"]; }

- (void)captureRect:(NSRect)rect completion:(void (^)(NSBitmapImageRep *image))completion {
    EHWKAnswer once = [self hold:^(NSBitmapImageRep *image) { completion(image); }];
    if (NSEqualRects(rect, NSZeroRect)) rect = [_page bounds];
    if (_closed || NSIsEmptyRect(rect)) once(nil); else EHWKCapture(_page, rect, YES, ^(NSBitmapImageRep *pixels) { once(pixels); });
}

- (void)PDFWithOptions:(NSDictionary *)options completion:(void (^)(NSData *pdf, NSError *error))completion {
    EHWKAnswer once = [self hold:^(id answer) {
        BOOL made = [answer isKindOfClass:[NSData class]];
        completion(made ? answer : nil, made ? nil : answer ?: pageIsGone());
    }];
    if (_closed) once(nil); else [_page createPDFWithConfiguration:nil completionHandler:^(NSData *pdf, NSError *error) { once(pdf ?: (id)error); }];
}

- (void)printShowingPanel:(BOOL)showsPanel completion:(void (^)(BOOL printed))completion {
    [[self retain] autorelease];   // the panel runs the loop, and the host can let go of this view meanwhile
    EHWKAnswer once = [self hold:^(NSNumber *printed) { completion([printed boolValue]); }];
    if (_closed) once(nil); else EHWKPrint(_page, [_page window], showsPanel, ^(BOOL printed) { once(@(printed)); });
}

@end
