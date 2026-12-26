#import <sys/stat.h>
#import "EHWKView.h"
#import "EHIPCPayload+Wire.h"

typedef void (^EHWKAnswer)(id answer);

static NSString *const kHandler = @"recaulk";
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

#pragma mark - What the view is made of

@class EHWKPage;

// One loadURL: or loadHTML:. What the page or the history begins has none.
@interface EHWKLoad : NSObject {
@public
    NSInteger number;
    NSString *url, *written;   // as the host wrote it, and as WebKit does: http://host#x is http://host/#x
    WKNavigation *(^act)(EHWKPage *page);   // asks WebKit for it
    BOOL asked, watched, started, committed, ended;   // asked: WebKit has asked about its request; watched: see watchInPage:
    NSError *error;            // of an end that the host is still to be told of
    BOOL again;                // the host has allowed it, and WebKit is asked for it once more: see started:
}
@end
@implementation EHWKLoad
- (void)dealloc { [url release]; [written release]; [act release]; [error release]; [super dealloc]; }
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
- (void)zoomBy:(double)factor;
- (void)observed:(NSString *)key;
- (id<EHEngineViewDelegate>)heldDelegate;
- (void)received:(NSString *)text frame:(WKFrameInfo *)frame world:(WKContentWorld *)world;
- (void)prompted:(NSString *)prompt frame:(WKFrameInfo *)frame answer:(void (^)(NSString *))answer;
- (BOOL)mayUnload;
- (void)decideAction:(WKNavigationAction *)action answer:(void (^)(WKNavigationActionPolicy))answer;
- (void)decideResponse:(WKNavigationResponse *)response answer:(void (^)(WKNavigationResponsePolicy))answer;
- (void)started:(WKNavigation *)navigation;
- (void)redirected;
- (void)committed:(WKNavigation *)navigation;
- (void)finished:(WKNavigation *)navigation;
- (void)left;
- (void)failed:(WKNavigation *)navigation error:(NSError *)error;
- (void)chooseFiles:(WKOpenPanelParameters *)parameters answer:(void (^)(NSArray *))answer;
- (void)processGone;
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
    return [super performDragOperation:info];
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
- (void)webView:(WKWebView *)page didStartProvisionalNavigation:(WKNavigation *)navigation { [_view started:navigation]; }
- (void)webView:(WKWebView *)page didReceiveServerRedirectForProvisionalNavigation:(WKNavigation *)navigation { [_view redirected]; }
- (void)webView:(WKWebView *)page didCommitNavigation:(WKNavigation *)navigation { [_view committed:navigation]; }
- (void)webView:(WKWebView *)page didFinishNavigation:(WKNavigation *)navigation { [_view finished:navigation]; }
- (void)webView:(WKWebView *)page didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [_view failed:navigation error:error];
}
- (void)webView:(WKWebView *)page didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [_view failed:navigation error:error];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)page { [_view processGone]; }

- (void)webView:(WKWebView *)page runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt defaultText:(NSString *)text
    initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSString *))handler {
    if (_view) [_view prompted:prompt frame:frame answer:handler]; else handler(nil);
}
// The page would rather stay. platform: Aqua WebKit 9625.2.8.11.9.3 -- without this method it sends no page a beforeunload
- (void)_webView:(WKWebView *)page runBeforeUnloadConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame
    completionHandler:(void (^)(BOOL))handler {
    handler(_view ? [_view mayUnload] : YES);
}
- (void)webView:(WKWebView *)page runOpenPanelWithParameters:(WKOpenPanelParameters *)parameters
    initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSArray *))handler {
    if (_view) [_view chooseFiles:parameters answer:handler]; else handler(nil);
}
- (void)webViewDidClose:(WKWebView *)page {
    EHWKView *view = [[_view retain] autorelease];
    id<EHEngineViewDelegate> delegate = [view heldDelegate];
    if ([delegate respondsToSelector:@selector(viewWantsToClose:)]) [delegate viewWantsToClose:view];
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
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
    NSMutableArray *_loads;         // EHWKLoads that haven't ended, in the order they were asked for
    NSMutableArray *_refused;       // EHWKLoads that ended before WebKit asked about them, and that it may still ask about
    NSMutableArray *_untold;        // EHWKLoads that have ended, with their errors, and whose end is told on the next turn
    NSMapTable *_loadOf;            // WKNavigation -> EHWKLoad
    WKNavigation *_provisional;     // one that has started, and hasn't committed or failed
    NSString *_shownURL;            // the document's, as the last commit or move in the page left it
    NSString *_historyTarget;       // the entry being moved to; nil: none is
    NSString *_html; NSURL *_base;  // what loadHTML: last gave, while that is what is shown or loading
    BOOL _asking;                   // inside a call that begins a load, when WebKit changes URL before anything has happened
    BOOL _closing;
    NSMutableArray *_asked;         // EHWKAnswers that wait until the page has left; nil: it wasn't told to, or it stayed
    WKNavigation *_leave;           // to about:blank, for them; nil: it has left
    NSMutableArray *_kept;          // blocks: what would have been told since, and is if the page stays
    NSString *_allowed;             // the address that the page itself was last allowed to go to; nil: a frame of it was
    BOOL _stayed;                   // since the last start of a load, one was stopped by the page's beforeunload
    double _zoomFactor;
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
    _refused = [[NSMutableArray alloc] init];
    _untold = [[NSMutableArray alloc] init];
    _loadOf = [[NSMapTable strongToStrongObjectsMapTable] retain];
    _zoomFactor = 1;
    _link = [[EHWKLink alloc] init];
    [_link setView:self];
    _container = [[EHWKContainer alloc] initWithFrame:[configuration frame]];
    [_container setLink:_link];
    _preloadScripts = [[configuration preloadScripts] copy];
    [self makePage];
    [self warnOfNoSurface];
    return self;
}

- (void)dealloc {
    _delegate = nil;                // a host that let go without closing has given up its events too
    [self close];
    [_link setView:nil];
    [_setup release]; [_store release]; [_link release]; [_container release]; [_held release]; [_loads release]; [_refused release];
    [_untold release]; [_asked release]; [_leave release]; [_kept release]; [_allowed release]; [_loadOf release];
    [_provisional release]; [_shownURL release]; [_historyTarget release]; [_html release]; [_base release];
    [_preloadScripts release]; [_userAgent release]; [_schemes release];
    [super dealloc];
}

- (NSView *)view { return _container; }

#pragma mark - The page

- (void)makePage {
    WKWebViewConfiguration *configuration = [[[WKWebViewConfiguration alloc] init] autorelease];
    [configuration setWebsiteDataStore:[_store native]];
    [_schemes release];
    _schemes = [[[_store schemes] addTo:configuration] retain];
    [[configuration preferences] setJavaScriptCanOpenWindowsAutomatically:YES];
    _bridge = [[EHWKBridge alloc] initWithSetup:_setup viewId:_viewId];
    _controller = [[configuration userContentController] retain];
    // Never in the page's own world
    [_controller addScriptMessageHandler:_link contentWorld:[_bridge preloadWorld] name:kHandler];
    [_controller addScriptMessageHandler:_link contentWorld:[_bridge privateWorld] name:kHandler];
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
    for (WKUserScript *script in [_bridge userScriptsForPreloads:_preloadScripts]) [_controller addUserScript:script];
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
- (void)endPage {
    for (EHWKLoad *load in _loads) load->ended = YES;
    [_loads removeAllObjects];
    [_refused removeAllObjects];
    [_loadOf removeAllObjects];
    [_kept removeAllObjects];   // they hold the view
    [_provisional release]; _provisional = nil;
    EHWKPage *page = [_page autorelease];
    EHWKBridge *bridge = [_bridge autorelease];
    [page removeObserver:_link forKeyPath:@"URL"];
    [page removeObserver:_link forKeyPath:@"title"];
    [page setNavigationDelegate:nil];
    [page setUIDelegate:nil];
    WKUserContentController *controller = [_controller autorelease];
    [controller removeScriptMessageHandlerForName:kHandler contentWorld:[bridge preloadWorld]];
    [controller removeScriptMessageHandlerForName:kHandler contentWorld:[bridge privateWorld]];
    [controller removeAllUserScripts];
    _page = nil;
    _bridge = nil;
    _controller = nil;
    [_container setPage:nil];
    [bridge expire];
    for (EHWKAnswer once in [[_held copy] autorelease]) once(nil);   // WebKit throws if a handler of its own is never called
    [page removeFromSuperview];
    [page setLink:nil];
    [page _close];
}

- (void)close {
    if (_closing) return;
    _closing = _closed = YES;
    [self endPage];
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

- (void)loadURL:(NSString *)url { [self loadURL:url number:0]; }

- (void)loadURL:(NSString *)url number:(NSInteger)number {
    if (_closed) return;
    EHWKLoad *load = [[[EHWKLoad alloc] init] autorelease];
    load->number = number;
    load->url = [url copy];
    if (_asked) { [self end:load error:cancelled()]; return; }   // told only if the page stays
    NSURL *target = url ? [NSURL URLWithString:url] : nil;
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- it says nothing of a load of a javascript: address, which runs nothing
    if (![[target scheme] length] || [[[target scheme] lowercaseString] isEqual:@"javascript"]) {
        NSLog(@"[host] view %ld: not an address that can be loaded", (long)_viewId);
        [self endUnstarted];   // it replaces one that waits, as any other does
        if (number) [self end:load error:[[target scheme] length] ? cancelled() : loadError(NSURLErrorBadURL, @"the address is not one that can be loaded")];
        return;
    }
    if (![self takeNewSchemes]) return;
    [self forgetHTML];
    [self begin:load by:^WKNavigation *(EHWKPage *page) {
        // As Electron's file: pages may show any file. UNVERIFIED for what a page may read of it (F10)
        if ([target isFileURL]) return [page loadFileURL:target allowingReadAccessToURL:[NSURL fileURLWithPath:@"/"]];
        return [page loadRequest:[NSURLRequest requestWithURL:target]];
    }];
}

- (void)forgetHTML { [_html release]; _html = nil; [_base release]; _base = nil; }

- (void)loadHTML:(NSString *)html baseURL:(NSURL *)base {
    if (_closed || _asked || ![self takeNewSchemes]) return;
    [self forgetHTML];
    _html = [html copy];
    _base = [base retain];
    EHWKLoad *load = [[[EHWKLoad alloc] init] autorelease];
    load->url = [([base absoluteString] ?: @"about:blank") copy];
    [self begin:load by:^WKNavigation *(EHWKPage *page) { return [page loadHTMLString:html ?: @"" baseURL:base]; }];
}

- (void)begin:(EHWKLoad *)load by:(WKNavigation *(^)(EHWKPage *page))act {
    [self endUnstarted];
    [_loads addObject:load];
    load->act = [act copy];
    [self setHistoryTarget:nil];
    [self ask:load];
}

// What its first request still brings belongs to a load that has ended.
- (void)askAgain:(EHWKLoad *)load {
    EHWKLoad *first = [[[EHWKLoad alloc] init] autorelease];
    first->ended = YES;
    for (WKNavigation *each in [[_loadOf keyEnumerator] allObjects]) if ([_loadOf objectForKey:each] == load) [_loadOf setObject:first forKey:each];
    load->asked = NO;
    load->again = YES;
    [self ask:load];
}

- (void)ask:(EHWKLoad *)load {
    _asking = YES;
    WKNavigation *navigation = load->act(_page);
    _asking = NO;
    [load->written release];
    load->written = [[self pageURL] copy];   // while a load has only been asked for, that is its address
    if (navigation) [_loadOf setObject:load forKey:navigation];
    else [self end:load error:cancelled()];
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- a load that is stopped, refused or replaced before it starts ends without a word
- (void)endUnstarted {
    NSUInteger refused = [_refused count];
    for (EHWKLoad *load in [[_loads copy] autorelease]) if (!load->started) {
        if (!load->asked) [_refused addObject:load];
        [self end:load error:cancelled()];
    }
    if ([_refused count] == refused) return;
    // WebKit has asked about them, if it is going to, before it runs a script that is sent now
    NSArray *these = [[_refused copy] autorelease];
    EHWKLink *link = _link;
    [_page evaluateJavaScript:@"0" inFrame:nil inContentWorld:[_bridge privateWorld] completionHandler:^(id value, NSError *error) {
        EHWKView *view = [[[link view] retain] autorelease];
        if (view) [view->_refused removeObjectsInArray:these];
    }];
}

// The end of a load that WebKit won't tell of: on a later turn, and only to who numbered it
- (void)end:(EHWKLoad *)load error:(NSError *)error {
    if (load->ended) return;
    load->ended = YES;
    [_loads removeObjectIdenticalTo:load];
    if (!load->number) return;
    load->error = [error retain];
    [_untold addObject:load];
    [self later:^(EHWKView *view) { [view tellEnds]; }];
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

- (void)decideAction:(WKNavigationAction *)action answer:(void (^)(WKNavigationActionPolicy))answer {
    NSString *url = [[[action request] URL] absoluteString] ?: @"";
    // No target: a new window, whose request the host is asked about by itself
    if (![action targetFrame]) { answer(WKNavigationActionPolicyAllow); return; }
    BOOL isMainFrame = [[action targetFrame] isMainFrame];
    if (_asked && isMainFrame) {
        [self setAllowed:url];
        answer([url isEqual:kBlank] ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
        return;
    }
    EHWKLoad *load = nil;
    if (isMainFrame && [action navigationType] == WKNavigationTypeOther) {
        for (EHWKLoad *each in [_refused arrayByAddingObjectsFromArray:_loads])
            if (!load && !each->asked && ([url isEqual:each->url] || [url isEqual:each->written])) load = each;
        [[load retain] autorelease];
        // WebKit asks in the order in which it was asked. If it were let begin one that has been replaced, that one could win.
        if (load) while ([_refused count]) { BOOL found = _refused[0] == load; [_refused removeObjectAtIndex:0]; if (found) break; }
    }
    if (load) load->asked = YES;
    if (load && (load->ended || load->again)) {
        if (!load->ended) [self setAllowed:url];
        answer(load->ended ? WKNavigationActionPolicyCancel : WKNavigationActionPolicyAllow);
        return;
    }
    EHWKLink *link = _link;
    EHWKAnswer once = [self hold:^(NSNumber *policy) {
        EHWKView *view = [link view];
        BOOL allowed = [policy integerValue] == EHPolicyAllow && !(load && load->ended);   // a download is Task 11's
        BOOL inPage = allowed && load && [view isInPage:url];
        if (allowed && view && !view->_asked) [view setAllowed:isMainFrame ? url : nil];
        answer(allowed ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
        if (!load && isMainFrame && !allowed) [view setHistoryTarget:nil];   // WebKit says nothing of a step that was refused
        if (!load) return;
        if (inPage) [view watchInPage:load to:url]; else if (!allowed) [view end:load error:cancelled()];
    }];
    id<EHEngineViewDelegate> delegate = [self heldDelegate];
    if (!delegate) { once(@(EHPolicyCancel)); return; }
    [delegate view:self decideNavigationToURL:url isMainFrame:isMainFrame decision:^(EHPolicy policy) { once(@(policy)); }];
}

- (void)decideResponse:(WKNavigationResponse *)response answer:(void (^)(WKNavigationResponsePolicy))answer {
    EHWKAnswer once = [self hold:^(NSNumber *policy) {
        // A download is Task 11's: until then it is refused, and the load fails
        answer([policy integerValue] == EHPolicyAllow ? WKNavigationResponsePolicyAllow : WKNavigationResponsePolicyCancel);
    }];
    id<EHEngineViewDelegate> delegate = [self heldDelegate];
    if (!delegate) { once(@(EHPolicyCancel)); return; }
    [delegate view:self decideResponse:[response response] canShow:[response canShowMIMEType] decision:^(EHPolicy policy) { once(@(policy)); }];
}

- (void)setProvisional:(WKNavigation *)navigation {
    if (navigation == _provisional) return;
    [_provisional release];
    _provisional = [navigation retain];
}

- (EHWKLoad *)loadOf:(WKNavigation *)navigation { return navigation ? [_loadOf objectForKey:navigation] : nil; }

- (void)started:(WKNavigation *)navigation {
    if (_asked && (!_leave || navigation == _leave)) return;
    _stayed = NO;
    EHWKLoad *load = [self loadOf:navigation];
    if (load && load->ended) {   // it was allowed, and then replaced or stopped
        // platform: Aqua WebKit 9625.2.8.11.9.3 -- seen: the load that replaced it is then dropped without a word
        EHWKLoad *last = [_loads lastObject];
        if (last && !last->started && last->asked && !last->watched && !last->again) [self askAgain:last];
        else if (!last) [_page stopLoading];
        return;
    }
    if (load) load->started = YES;
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- it drops, without a word, a load that it had asked about and that another overtook
    for (EHWKLoad *each in [[_loads copy] autorelease]) if (each->asked && !each->started && !each->watched) [self end:each error:cancelled()];
    [self setProvisional:navigation];
    [_bridge didMoveToURL:[NSURL URLWithString:_shownURL ?: @""]];   // observed: took it for a step in the page
    [self tellOfLoad:load ? load->number : 0 event:^(id<EHEngineViewDelegate> delegate) { [delegate viewDidStartLoading:self]; }];
}

- (void)redirected {
    NSString *url = [self pageURL];
    [self tellOfLoad:0 event:^(id<EHEngineViewDelegate> delegate) { [delegate view:self willRedirectToURL:url]; }];
}

- (void)setAllowed:(NSString *)url { [_allowed autorelease]; _allowed = [url copy]; }
- (void)setShownURL:(NSString *)url { [_shownURL autorelease]; _shownURL = [url copy]; }
- (void)setHistoryTarget:(NSString *)url { [_historyTarget autorelease]; _historyTarget = [url copy]; }

- (void)committed:(WKNavigation *)navigation {
    if (_asked) { [self left]; return; }   // whichever it is, the page is no longer shown
    EHWKLoad *its = [self loadOf:navigation];
    [self setProvisional:nil];
    [self setHistoryTarget:nil];
    if (its) its->committed = YES; else [self forgetHTML];
    NSString *url = [self pageURL];
    [self setShownURL:url];
    [_bridge didCommitURL:[_page URL]];
    // A load that was shown before this one, and whose end WebKit leaves out; or one that a load which had ended won over after all
    for (EHWKLoad *load in [[_loads copy] autorelease])
        if (load != its && (load->started || (its && its->ended && load->asked))) [self end:load error:cancelled()];
    [self tellOfLoad:0 event:^(id<EHEngineViewDelegate> delegate) { [delegate view:self didCommitURL:url]; }];
}

- (void)finished:(WKNavigation *)navigation {
    EHWKLoad *load = [self loadOf:navigation];
    if (load) {
        if (load->ended) return;
        load->ended = YES;
        [_loads removeObjectIdenticalTo:load];
    }
    NSString *url = [self currentURL];
    [self tellOfLoad:load ? load->number : 0 event:^(id<EHEngineViewDelegate> delegate) { [delegate view:self didFinishLoadOfURL:url]; }];
}

- (void)failed:(WKNavigation *)navigation error:(NSError *)error {
    if (_asked && (!_leave || navigation == _leave)) { [self left]; return; }
    EHWKLoad *load = [self loadOf:navigation];
    if (navigation == _provisional) { [self setProvisional:nil]; [self setHistoryTarget:nil]; }
    if (load) {
        if (load->ended) return;
        load->ended = YES;
        [_loads removeObjectIdenticalTo:load];
    }
    // platform: the same -- nor does it tell that the page which was shown, and still loading, was stopped for this one
    if (![_page isLoading]) for (EHWKLoad *each in [[_loads copy] autorelease]) if (each->committed) [self end:each error:cancelled()];
    NSURL *failing = [error userInfo][NSURLErrorFailingURLErrorKey];
    NSString *url = [error userInfo][NSURLErrorFailingURLStringErrorKey]
        ?: ([failing isKindOfClass:[NSURL class]] ? [failing absoluteString] : nil) ?: (load ? load->url : nil) ?: [self currentURL];
    [self tellOfLoad:load ? load->number : 0 event:^(id<EHEngineViewDelegate> delegate) {
        [delegate view:self didFailLoadOfURL:url error:error];
    }];
}

- (void)processGone {
    if (_closed) return;
    [[self retain] autorelease];
    if (_asked) { [self left]; return; }
    [self setProvisional:nil];
    [self setHistoryTarget:nil];
    [_bridge expire];
    for (EHWKLoad *load in [[_loads copy] autorelease])
        [self end:load error:loadError(NSURLErrorNetworkConnectionLost, @"the page's process has gone")];
    [self tellEnds];   // before what it tells next
    [self tellOfLoad:0 event:^(id<EHEngineViewDelegate> delegate) { [delegate view:self pageProcessGone:@"crashed"]; }];
}

- (void)reloadIgnoringCache:(BOOL)ignoringCache {
    if (_closed || _asked) return;
    if ([self lacksSchemes]) { [self replacePageKeepingHistory:YES]; return; }   // which loads it again
    [self endUnstarted];
    if (ignoringCache) [_page reloadFromOrigin]; else [_page reload];
}

- (void)stop {
    if (_closed || _asked) return;
    [self endUnstarted];
    if (!_provisional) [self setHistoryTarget:nil];
    [_page stopLoading];
}

// The same content again in a new WKWebView, which has a process, secrets and tokens of its own
- (void)replacePageKeepingHistory:(BOOL)keepsHistory {
    NSString *url = _shownURL, *html = _html;
    NSURL *base = _base;
    id state = nil;
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- setting it loads its current entry, which what loadHTML: showed doesn't have
    if (keepsHistory && !html && [[[[[_page backForwardList] currentItem] URL] absoluteString] isEqual:url]) state = [_page interactionState];
    [[url retain] autorelease]; [[html retain] autorelease]; [[base retain] autorelease]; [[state retain] autorelease];
    [[self retain] autorelease];
    NSArray *open = [[_loads copy] autorelease];
    for (EHWKLoad *load in open) [self end:load error:cancelled()];
    [self setHistoryTarget:nil];
    [self endPage];
    if (_closed) return;   // what endPage completes may do that
    [self makePage];
    if (state) {
        _asking = YES;
        [_page setInteractionState:state];
        _asking = NO;
    } else if (html) [self loadHTML:html baseURL:base];
    else if ([url length]) [self loadURL:url];
}

- (BOOL)lacksSchemes { return ![[[_store schemes] names] isSubsetOfSet:_schemes]; }

// Before a load: a WKWebView knows only the schemes that it was made with, so another one takes its place, with the history. The page
// goes without being asked or told. NO: the view has closed meanwhile.
// platform: Aqua WebKit 9625.2.8.11.9.3 -- the list is there as soon as interactionState is set, and of the load that this begins
//           nothing is told if another is asked for in the same turn
- (BOOL)takeNewSchemes {
    if (![self lacksSchemes]) return YES;
    [[self retain] autorelease];
    WKBackForwardList *list = [_page backForwardList];
    NSUInteger before = [[list backList] count];
    BOOL more = [_page canGoForward];
    id state = [list currentItem] ? [[[_page interactionState] retain] autorelease] : nil;
    for (EHWKLoad *load in [[_loads copy] autorelease]) [self end:load error:cancelled()];
    [self setHistoryTarget:nil];
    [self endPage];
    if (_closed) return NO;
    [self makePage];
    if (!state) return YES;
    _asking = YES;
    [_page setInteractionState:state];
    _asking = NO;
    list = [_page backForwardList];
    if ([[list backList] count] != before || [_page canGoForward] != more) NSLog(@"[host] view %ld: its history was lost", (long)_viewId);
    return YES;
}

- (void)reloadInFreshPage { if (!_closed && !_asked) [self replacePageKeepingHistory:YES]; }

// platform: Aqua WebKit 9625.2.8.11.9.3 -- URL is the address of a load that has only been asked for, if there is one
- (BOOL)isLoadingAnother {
    for (EHWKLoad *load in _loads) if (!load->committed) return YES;
    return _provisional != nil;
}
- (NSString *)pageURL { return [[_page URL] absoluteString] ?: @""; }
// platform: the same -- and of one that beforeunload stopped, with isLoading, until another starts or the page moves in itself
- (BOOL)isURLOfStopped { return _stayed && [_page isLoading]; }
- (NSString *)currentURL {
    return _closed || _asked || [self isURLOfStopped] || (_shownURL && (_historyTarget || [self isLoadingAnother])) ? _shownURL ?: @"" : [self pageURL];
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

// platform: Aqua WebKit 9625.2.8.11.9.3 -- it tells no public delegate of such a step. A script sent after it is run after it,
//           and one that turned out to load the document again has started by then
- (void)watchInPage:(EHWKLoad *)load to:(NSString *)url {   // url: as WebKit writes it
    load->watched = YES;
    EHWKLink *link = _link;
    [_page evaluateJavaScript:@"location.href" inFrame:nil inContentWorld:[_bridge privateWorld] completionHandler:^(id href, NSError *error) {
        EHWKView *view = [[[link view] retain] autorelease];
        if (!view || load->started || load->ended) return;
        if (![href isEqual:url]) { [view end:load error:cancelled()]; return; }
        load->ended = YES;
        [view->_loads removeObjectIdenticalTo:load];
        [view movedToURL:href number:load->number];
    }];
}

- (void)movedToURL:(NSString *)url number:(NSInteger)number {
    [self setShownURL:url];
    [self setHistoryTarget:nil];
    [_bridge didMoveToURL:[NSURL URLWithString:url]];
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
    NSString *url = [[_page URL] absoluteString];
    if (_asking || _asked || [self isURLOfStopped] || [self isLoadingAnother] || !url || [url isEqual:_shownURL]) return;
    [_bridge didMoveToURL:[_page URL]];   // for a message that comes before the next turn; a load's commit replaces it
    NSString *document = [_bridge documentId];
    [self later:^(EHWKView *view) {
        if (view->_provisional || ![document isEqual:[view->_bridge documentId]]) return;
        [view movedToURL:url number:0];
    }];
}

#pragma mark - History

- (BOOL)step:(NSInteger)offset {   // from the entry that is shown
    if (_closed || _asked || ![[_page backForwardList] itemAtIndex:offset] || ![self takeNewSchemes]) return NO;
    WKBackForwardListItem *item = [[_page backForwardList] itemAtIndex:offset];
    if (!item) return NO;
    [self endUnstarted];
    _asking = YES;
    [_page goToBackForwardListItem:item];
    _asking = NO;
    [self setHistoryTarget:[[item URL] absoluteString]];
    [self watchStep];
    return YES;
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- URL has changed already when the call returns, so a step in the page isn't seen by it
- (void)watchStep {
    NSString *target = _historyTarget, *document = [_bridge documentId];
    EHWKLink *link = _link;
    [_page evaluateJavaScript:@"location.href" inFrame:nil inContentWorld:[_bridge privateWorld] completionHandler:^(id href, NSError *error) {
        EHWKView *view = [[[link view] retain] autorelease];
        if (!view || view->_provisional || ![document isEqual:[view->_bridge documentId]]) return;
        if ([href isEqual:target] && ![href isEqual:view->_shownURL]) [view movedToURL:href number:0];
    }];
}

- (BOOL)goBack { return [self step:-1]; }
- (BOOL)goForward { return [self step:1]; }
- (BOOL)goToIndex:(NSInteger)index {
    return [self step:index - (NSInteger)[[[_page backForwardList] backList] count]];
}
- (BOOL)canGoBack { return [_page canGoBack]; }
- (BOOL)canGoForward { return [_page canGoForward]; }
- (NSString *)historyURL { return _historyTarget ?: [[[[_page backForwardList] currentItem] URL] absoluteString] ?: @""; }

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
    if ([kind isEqual:@"unavailable"]) {
        NSString *name = EHWKCloneValue(message[@"a"]);
        // The app's world wrote it, so it must at least have a name's form; whoever writes it down looks it up in the inventory
        if ([name isKindOfClass:[NSString class]]
            && [[NSPredicate predicateWithFormat:@"SELF MATCHES '[A-Za-z]{1,40}[.][A-Za-z]{1,60}'"] evaluateWithObject:name])
            [_setup noteEntry:[NSString stringWithFormat:@"api:%@@preload", name]];
        return;
    }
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
    NSString *claimed = [_bridge answerPrompt:prompt frame:frame];
    if (claimed) { answer(claimed); return; }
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
// page's content policy forbids eval.
static NSString *const kEvaluate =
    @"const clone = (function (module) {\n%@\nreturn clone; })();\n"
    "try { (0, eval)('0'); } catch { return 'c'; }\n"
    "try { return 'v' + clone.encode(await (0, eval)(source)); } catch (e) { return 'e' + String(e); }";

- (void)evaluate:(NSString *)script inFrame:(EHFrameRef *)frame world:(EHWorld)world
      completion:(void (^)(EHIPCPayload *result, NSError *error))completion {
    if ([self isGone:frame]) { completion(nil, pageIsGone()); return; }
    EHWKAnswer once = [_bridge hold:^(id answer) {
        if ([answer isKindOfClass:[NSString class]]) completion([EHIPCPayload payloadWithWire:answer], nil);
        else completion(nil, answer ?: pageIsGone());
    }];
    WKContentWorld *where = world == EHWorldPreload ? [_bridge preloadWorld] : [WKContentWorld pageWorld];
    EHWKPage *page = _page;
    [page callAsyncJavaScript:[NSString stringWithFormat:kEvaluate, [_setup cloneText]] arguments:@{@"source": script ?: @""} inFrame:nil
               inContentWorld:where completionHandler:^(NSString *result, NSError *error) {
        unichar how = [result isKindOfClass:[NSString class]] && [result length] ? [result characterAtIndex:0] : 0;
        if (how == 'v') once([result substringFromIndex:1]);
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
        for (NSString *path in paths) [urls addObject:[NSURL fileURLWithPath:path]];
        answer(urls);
    }];
    id<EHEngineViewDelegate> delegate = [self heldDelegate];
    if (delegate) [delegate view:self chooseFiles:@{@"multiple": @([parameters allowsMultipleSelection])} decision:^(NSArray *paths) { once(paths); }];
    else once(nil);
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
    WKSnapshotConfiguration *row = [[[WKSnapshotConfiguration alloc] init] autorelease];
    [row setRect:NSMakeRect(NSWidth(bounds) - reach, NSHeight(bounds) - 1, reach, 1)];   // measured from the top
    [row setAfterScreenUpdates:NO];
    [_page takeSnapshotWithConfiguration:row completionHandler:^(NSImage *image, NSError *error) {
        CGImageRef drawn = [image CGImageForProposedRect:NULL context:nil hints:nil];   // a TIFF would lose its colour space
        NSBitmapImageRep *pixels = drawn ? [[[NSBitmapImageRep alloc] initWithCGImage:drawn] autorelease] : nil;
        NSColor *found = nil;
        for (NSInteger x = [pixels pixelsWide] - 1; x >= 0 && !found; x--) {
            // platform: 10.9 colorAtX:y: -- gives the bitmap's own numbers, but calls them calibrated ones
            CGFloat is[4] = {0};
            NSColor *pixel = [pixels colorAtX:x y:0];
            if ([pixel numberOfComponents] == 4) [pixel getComponents:is];
            if (is[3] > 0.99) found = [NSColor colorWithColorSpace:[pixels colorSpace] components:is count:4];
        }
        once(found);
    }];
}

- (BOOL)pointDragsWindow:(NSPoint)windowPoint { return NO; }   // no public API tells which parts of a page do

// How long a page may take to leave. A busy one mustn't keep its window open
static const double kLeaveSeconds = 2;

// The host closes the view once it is answered YES, and WebKit tells a page of that only when its messages can't reach the app any
// more. So the page is left first, for an empty one, of which nothing is told. No preload runs there: its claim is refused, as the
// bridge isn't told of that page. The page may stay instead, by its beforeunload: then all is as if nobody had asked.
// platform: Aqua WebKit 9625.2.8.11.9.3 -- the page gets beforeunload, then pagehide and visibilitychange before the new one's
//           commit, but no unload
- (void)askToUnloadWithCompletion:(void (^)(BOOL mayClose))completion {
    if (_closed || (!_asked && ![_shownURL length])) { completion(YES); return; }
    EHWKAnswer once = [self hold:^(NSNumber *stays) { completion(![stays boolValue]); }];
    if (_asked) { if (_leave) [_asked addObject:once]; else once(nil); return; }
    [self endUnstarted];
    _asked = [[NSMutableArray alloc] initWithObjects:once, nil];
    [_kept release];
    _kept = [[NSMutableArray alloc] init];
    [self setAllowed:nil];
    // As Electron, which calls NotifyUserActivation here: WebKit asks nobody about a page that no one has touched
    [_page evaluateJavaScript:@"0" inFrame:nil inContentWorld:[_bridge privateWorld] completionHandler:nil];
    WKNavigation *leave = _leave = [[_page loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:kBlank]]] retain];
    if (!leave) { [self left]; return; }
    EHWKLink *link = _link;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kLeaveSeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        EHWKView *view = [link view];
        if (view && view->_leave == leave) [view left];
    });
}

- (void)left {
    if (_closed || !_asked) return;
    [[self retain] autorelease];
    [_leave release]; _leave = nil;
    [_kept removeAllObjects];
    NSArray *answers = [[_asked copy] autorelease];
    [_asked removeAllObjects];
    for (EHWKAnswer once in answers) once(nil);
}

// The page has prevented its beforeunload. It stays, and nobody is asked: there is no event of the host's for will-prevent-unload
// platform: Aqua WebKit 9625.2.8.11.9.3 -- it tells no delegate that the load has ended
- (BOOL)mayUnload {
    if (_closed || (_asked && !_leave)) return YES;
    if (!_allowed) return NO;   // only a frame of the page was to go
    _stayed = YES;
    // platform: the same -- it stops a load that had started, but one of another site goes on, and is shown with the wrong address
    [self later:^(EHWKView *view) { if (view->_provisional && view->_stayed) [view->_page stopLoading]; }];
    if (_asked) { [self later:^(EHWKView *view) { [view stay]; }]; return NO; }
    [self setHistoryTarget:nil];
    EHWKLoad *load = nil;
    for (EHWKLoad *each in _loads) if (each->asked && !each->started) load = each;
    [[load retain] autorelease];
    if (load) [self end:load error:cancelled()];
    if (load && load->number) return NO;
    NSString *url = [[(load ? load->url : _allowed) retain] autorelease];
    [self later:^(EHWKView *view) {
        [view tellOfLoad:0 event:^(id<EHEngineViewDelegate> delegate) { [delegate view:view didFailLoadOfURL:url error:cancelled()]; }];
    }];
    return NO;
}

- (void)stay {
    if (!_asked || !_leave) return;
    NSArray *answers = [_asked autorelease], *kept = [_kept autorelease];
    _asked = nil;
    _kept = nil;
    [_leave release]; _leave = nil;
    [self observed:@"URL"];
    for (EHWKAnswer once in answers) once(@YES);
    for (void (^tell)(void) in kept) tell();
}

#pragma mark - Not built yet: Task 11's

static NSError *notBuilt(void) { return failure(NSFeatureUnsupportedError, @"not available in this engine yet"); }

- (void)find:(NSString *)text options:(NSDictionary *)options completion:(void (^)(BOOL found))completion { completion(NO); }
- (void)stopFind { [self performEditingCommand:@"unselect"]; }
- (void)captureRect:(NSRect)rect completion:(void (^)(NSBitmapImageRep *image))completion { completion(nil); }
- (void)PDFWithOptions:(NSDictionary *)options completion:(void (^)(NSData *pdf, NSError *error))completion {
    completion(nil, _closed ? pageIsGone() : notBuilt());
}
- (void)printShowingPanel:(BOOL)showsPanel completion:(void (^)(BOOL printed))completion { completion(NO); }

@end
