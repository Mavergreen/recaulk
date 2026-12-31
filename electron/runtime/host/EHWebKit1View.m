#import <sys/stat.h>
#import "EHEnvironment.h"
#import "EHWebKit1View.h"
#import "EHIPCPayload+Wire.h"
#import "EHWebKit1Bridge.h"
#import "EHWebKit1Engine.h"
#import "EHWebKit1Requests.h"
#import "WebKitLegacy.h"

typedef void (^EHAnswer)(id answer);
// Neither may name the view but by its argument: the engine may hold them while the host lets the view go.
typedef void (^EHQuestion)(id<EHEngineViewDelegate> delegate, EHWebKit1View *view, EHAnswer answer);
typedef void (^EHAct)(EHWebKit1View *view, id answer);   // answer nil: none came, and view may be nil too

// WebKit1 lays a page out synchronously whenever the view drawing it changes
// size, so dragging a window edge costs a full reflow per mouse move, which is
// what makes a live resize crawl. A page view holds the size it has for the
// length of the drag and takes the size it was last asked for once the drag is
// over: the window's edges still follow the mouse, the page inside them stays
// as it was, and the whole gesture costs one reflow.
@interface EHPageView : WebView
@property (nonatomic, getter=isFrozen) BOOL frozen;
@end

@implementation EHPageView {
    BOOL _frozen;
    BOOL _settingHeldFrame;
    NSRect _frameWhenFrozen;
    NSSize _parentSizeWhenFrozen;
}

// The frame a frozen page takes instead of the one it was handed: the size it
// already has, at the position that keeps its top-left corner against the
// top-left of what it was asked to fill. Cocoa measures from the bottom-left, so
// a page left where it is would sink as the window grew and hang its content off
// the bottom edge; a page grows downward from its top, and that is the corner
// worth holding still.
- (NSRect)heldFrameWithin:(NSRect)wanted {
    NSRect held = [self frame];
    held.origin.x = NSMinX(wanted);
    held.origin.y = [[self superview] isFlipped] ? NSMinY(wanted)
                                                : NSMaxY(wanted) - NSHeight(held);
    return held;
}

// The size a drag asks for is refused and the move that comes with it is kept.
// Sizes arriving during a drag mean different things depending on who sends
// them — autoresizing steps away from the frame the view has now, an NSWindow
// sizing its content view states a size outright — so none of them are added up;
// the size the page ends at is worked out once, at the end, from the only thing
// that is unambiguous, which is how much its parent grew.
//
// NSView is free to route a frame through any of these three, or none of them,
// so all three are answered, and the guard lets the call this one makes back
// into NSView pass through untouched rather than turning around here.
- (void)setFrame:(NSRect)frame {
    if (!_frozen || _settingHeldFrame) { [super setFrame:frame]; return; }
    _settingHeldFrame = YES;
    [super setFrame:[self heldFrameWithin:frame]];
    _settingHeldFrame = NO;
}

- (void)setFrameSize:(NSSize)size {
    if (!_frozen || _settingHeldFrame) { [super setFrameSize:size]; return; }
    NSRect wanted = [self frame];
    wanted.size = size;
    [self setFrame:wanted];
}

- (void)setFrameOrigin:(NSPoint)origin {
    if (!_frozen || _settingHeldFrame) { [super setFrameOrigin:origin]; return; }
    NSRect wanted = [self frame];
    wanted.origin = origin;
    [self setFrame:wanted];
}

- (BOOL)isFrozen { return _frozen; }

- (void)setFrozen:(BOOL)frozen {
    if (_frozen == frozen) return;
    NSView *parent = [self superview];
    if (frozen) {
        _frozen = YES;
        _frameWhenFrozen = [self frame];
        _parentSizeWhenFrozen = parent ? [parent bounds].size : [self frame].size;
        return;
    }
    _frozen = NO;
    if (!parent || NSEqualSizes(_parentSizeWhenFrozen, [parent bounds].size)) return;
    // Back to where the drag found it, because AppKit's autoresizing reads the
    // frame a view has as the frame it had before the parent grew, and the
    // corner-holding above has moved it since.
    [super setFrame:_frameWhenFrozen];
    // AppKit's own autoresizing, run once for the whole gesture instead of once
    // per mouse move. The mask and the margins are read the way every skipped
    // step would have read them, so a page that fills its window and a view
    // pinned to one of its edges both land where they would have landed.
    [self resizeWithOldSuperviewSize:_parentSizeWhenFrozen];
    [self setNeedsDisplay:YES];
}

@end

// How far in from the corner the read is willing to look. It has to clear a
// page's own rounded corner, and there is no asking a page how round it is.
static const CGFloat EHPageCornerReach = 48.0;

// The colour a page ends on at its bottom-right. The page is made to draw the
// piece being read, and that happens with the mouse already down and the window
// not yet following it, so the piece is kept to the shortest run the read can
// work from: a strip the width of the window is a beat of stillness at the top
// of every drag. The read walks in from the corner, because a page's corner is
// usually rounded and the pixels in the curve are half background; the colour
// wanted is the first one the page painted outright.
static NSColor *EHEdgeColorOfPage(NSView *page) {
    NSRect bounds = [page bounds];
    if (NSIsEmptyRect(bounds)) return nil;
    // A page's bottommost row is at its highest y when it draws top-down, which
    // a page, being what it is, does.
    CGFloat bottom = [page isFlipped] ? NSMaxY(bounds) - 1 : NSMinY(bounds);
    CGFloat reach = MIN(NSWidth(bounds), EHPageCornerReach);
    NSRect strip = NSMakeRect(NSMaxX(bounds) - reach, bottom, reach, 1);
    NSBitmapImageRep *rep = [page bitmapImageRepForCachingDisplayInRect:strip];
    if (!rep || [rep pixelsWide] < 1 || [rep pixelsHigh] < 1) return nil;
    [page cacheDisplayInRect:strip toBitmapImageRep:rep];

    for (NSInteger x = [rep pixelsWide] - 1; x >= 0; x--) {
        NSColor *pixel = [rep colorAtX:x y:0];
        // A page drawing through its own compositing layers can answer with
        // nothing at all, and a window filled with nothing would only look
        // broken; something the app or the window can say stands in for it.
        if (pixel && [pixel alphaComponent] > 0.99) return pixel;
    }
    return nil;
}

// What a page's own scripts would call its origin, near enough to tell two sites apart. Nothing decides by it.
static NSString *originOf(NSURL *url) {
    NSString *scheme = [[url scheme] lowercaseString], *host = [[url host] lowercaseString];
    if ([scheme isEqualToString:@"file"]) return @"file://";
    if (![scheme length] || ![host length]) return @"null";
    NSNumber *port = [url port];
    BOOL usual = !port || ([scheme isEqualToString:@"http"] && [port intValue] == 80)
        || ([scheme isEqualToString:@"https"] && [port intValue] == 443);
    return usual ? [NSString stringWithFormat:@"%@://%@", scheme, host]
                 : [NSString stringWithFormat:@"%@://%@:%@", scheme, host, port];
}

static NSError *pageIsGone(void) {
    return [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError
                           userInfo:@{NSLocalizedDescriptionKey: @"the page is gone"}];
}

// A loadURL:number: whose load hasn't started, and may never
@interface EHUnstarted : NSObject {
@public
    NSInteger number;
    BOOL approvedBlank;  // this numbered first blank already has the host's decision
    NSString *url;     // as the host wrote it
    NSString *asked;   // as WebKit writes it, once the host is being asked whether to go there
}
@end
@implementation EHUnstarted
- (void)dealloc { [url release]; [asked release]; [super dealloc]; }
@end

// On the request of loadURL:number:, which its load's data source keeps: which call it was, the key in _unstarted
static NSString *const EHLoadNumber = @"EHLoadNumber";

static NSNumber *modified(const struct stat *file) {
    return @(file->st_mtimespec.tv_sec * 1000LL + file->st_mtimespec.tv_nsec / 1000000);
}

@implementation EHWebKit1View {
    EHPageView *_webView;
    EHBridge *_bridge;
    EHWebKit1Requests *_requests;
    EHWebKit1Downloads *_downloads;
    NSString *_documentId;       // nil until the main frame's window object has been made
    NSMutableDictionary *_held;  // number -> EHAnswer: decisions the delegate has yet to give
    NSInteger _nextHeld;
    BOOL _closing;
    BOOL _reportsDragRegions;
    NSArray *_dragRegions;       // rects the page says drag the window
    NSArray *_controlRegions;    // rects inside those that do not
    NSInteger _provisionalNumber, _committedNumber;   // loadURL:number:'s, of the main frame's two loads
    NSString *_committedURL;
    NSInteger _lastKey;
    NSMutableDictionary *_unstarted;   // key -> EHUnstarted
    NSNumber *_following;              // the key of the load that WebKit is being allowed
    NSMutableSet *_notedPaths;         // of noteFilePaths:
}

@synthesize delegate = _delegate, viewId = _viewId, closed = _closed, preloadScripts = _preloadScripts;
@synthesize userAgent = _userAgent, eventLoadNumber = _eventLoadNumber;

- (id)initWithConfiguration:(EHViewConfiguration *)configuration downloads:(EHWebKit1Downloads *)downloads {
    if (!(self = [super init])) return nil;
    _viewId = [configuration viewId];
    _delegate = [configuration delegate];
    _reportsDragRegions = [configuration reportsDragRegions];
    _held = [[NSMutableDictionary alloc] init];
    _unstarted = [[NSMutableDictionary alloc] init];
    [self setPreloadScripts:[configuration preloadScripts]];

    _webView = [[EHPageView alloc] initWithFrame:[configuration frame]
                                       frameName:nil groupName:@"electron-webkit"];
    if ([[configuration userAgent] length]) [self setUserAgent:[configuration userAgent]];
    [_webView setFrameLoadDelegate:self];
    [_webView setUIDelegate:self];
    [_webView setPolicyDelegate:self];
    _requests = [[EHWebKit1Requests alloc] init];
    [_requests setOwner:self];
    [_webView setResourceLoadDelegate:_requests];
    _downloads = [downloads retain];
    [_webView setDownloadDelegate:_downloads];
    [_webView setDrawsBackground:YES];
    // A window with no title bar of its own is moved by dragging whatever the
    // page nominates, and WebKit reports those areas through its Dashboard
    // machinery, which has to be switched on for a page to be measured at all.
    // The behaviours named here are the ones that make it report:
    //   0 AlwaysSendMouseEventsToAllWindows  1 AlwaysSendActiveNullEventsToPlugIns
    //   3 AllowWheelScrolling                4 UseBackwardCompatibilityMode
    // EH_DASHBOARD_REGIONS overrides the set, for looking into region problems.
    const char *dashboardMode = EHSwitch("EH_DASHBOARD_REGIONS");
    if ((dashboardMode || _reportsDragRegions) &&
        [_webView respondsToSelector:@selector(_setDashboardBehavior:to:)]) {
        if (!dashboardMode) dashboardMode = "0134";
        if (strcmp(dashboardMode, "none") != 0) {
            for (const char *cursor = dashboardMode; *cursor; cursor++) {
                if (*cursor < '0' || *cursor > '9') continue;
                [_webView _setDashboardBehavior:(NSUInteger)(*cursor - '0') to:YES];
            }
        }
        if (EHSwitch("EH_DEBUG"))
            NSLog(@"[host] window drag regions enabled");
    }

    _bridge = [[EHBridge alloc] init];
    [_bridge setOwner:self];
    [self configurePreferences:[configuration webPreferences]];
    return self;
}

- (void)dealloc {
    // A host that let go without closing has given up its events too, and no event may retain this object now.
    [_webView setFrameLoadDelegate:nil];
    [_webView setUIDelegate:nil];
    [_webView setPolicyDelegate:nil];
    [_webView setResourceLoadDelegate:nil];
    [self close];
    EHForget(self);   // also what came after an earlier close
    [_bridge release]; [_requests release]; [_downloads release]; [_webView release]; [_documentId release]; [_held release];
    [_unstarted release]; [_committedURL release]; [_notedPaths release];
    [_preloadScripts release]; [_userAgent release]; [_dragRegions release]; [_controlRegions release];
    [super dealloc];
}

// Stops the page and cuts every path back into this object. The page's own
// timers can fire after this view has gone, and the bridge they call through
// holds no reference of its own.
- (void)close {
    if (_closing) return;
    _closing = YES;
    [_bridge setOwner:nil];
    [[_webView mainFrame] stopLoading];   // the delegate still hears of a load that this ends
    _closed = YES;
    [_webView setFrameLoadDelegate:nil];
    [_webView setUIDelegate:nil];
    [_webView setPolicyDelegate:nil];
    [_webView setResourceLoadDelegate:nil];
    [_webView setDownloadDelegate:nil];
    [_requests setOwner:nil];
    [_webView removeFromSuperview];
    [_unstarted removeAllObjects];
    for (EHAnswer answer in [_held allValues]) answer(nil);
    EHForget(self);
}

- (NSView *)view { return _webView; }

- (void)configurePreferences:(NSDictionary *)webPreferences {
    WebPreferences *prefs = [_webView preferences];
    [prefs setJavaScriptEnabled:YES];
    [prefs setJavaScriptCanOpenWindowsAutomatically:YES];
    [prefs setLocalStorageEnabled:YES];
    [prefs setDatabasesEnabled:YES];
    [prefs setOfflineWebApplicationCacheEnabled:YES];
    [prefs setUsesPageCache:NO];
    if ([prefs respondsToSelector:@selector(setDeveloperExtrasEnabled:)])
        [prefs setDeveloperExtrasEnabled:YES];
    if ([prefs respondsToSelector:@selector(setAcceleratedCompositingEnabled:)])
        [prefs setAcceleratedCompositingEnabled:YES];
    if ([prefs respondsToSelector:@selector(setWebGLEnabled:)])
        [prefs setWebGLEnabled:YES];
    if ([prefs respondsToSelector:@selector(setMediaSourceEnabled:)])
        [prefs setMediaSourceEnabled:YES];
    if ([prefs respondsToSelector:@selector(setFetchAPIEnabled:)])
        [prefs setFetchAPIEnabled:YES];
    // Electron's webSecurity:false maps onto the WebPreferences SPI directly.
    if ([webPreferences[@"webSecurity"] respondsToSelector:@selector(boolValue)] && ![webPreferences[@"webSecurity"] boolValue]) {
        if ([prefs respondsToSelector:@selector(setWebSecurityEnabled:)])
            [prefs setWebSecurityEnabled:NO];
        if ([prefs respondsToSelector:@selector(setAllowUniversalAccessFromFileURLs:)])
            [prefs setAllowUniversalAccessFromFileURLs:YES];
        if ([prefs respondsToSelector:@selector(setAllowFileAccessFromFileURLs:)])
            [prefs setAllowFileAccessFromFileURLs:YES];
    }
}

#pragma mark - Asking the delegate

- (id<EHEngineViewDelegate>)heldDelegate {
    [[self retain] autorelease];
    return _closed ? nil : _delegate;
}

- (EHFrameRef *)sender {
    NSURL *url = [[[[_webView mainFrame] dataSource] request] URL];
    return [EHFrameRef frameWithViewId:_viewId documentId:_documentId frameId:nil isMainFrame:NO
                                   url:[url absoluteString] origin:originOf(url) world:EHWorldPage attributed:NO];
}

- (void)tell:(void (^)(id<EHEngineViewDelegate> delegate, EHWebKit1View *view))event { [self tellOfLoad:0 event:event]; }

- (void)tellOfLoad:(NSInteger)number event:(void (^)(id<EHEngineViewDelegate> delegate, EHWebKit1View *view))event {
    EHTell(self, ^(EHWebKit1View *view) {
        id<EHEngineViewDelegate> delegate = [view heldDelegate];
        NSInteger outer = view->_eventLoadNumber;   // of an event that this one comes inside
        view->_eventLoadNumber = number;
        @try { event(delegate, view); }
        @finally { view->_eventLoadNumber = outer; }
    });
}

// Gives a completion its answer. gone: this view was closed before that could be delivered.
- (void)finish:(void (^)(BOOL gone))completion {
    EHLater(_closed ? nil : self, ^(id view) { completion(NO); }, ^{ completion(YES); });
}

// Asks the delegate, and acts once on its answer, whenever that comes.
- (void)ask:(EHQuestion)question then:(EHAct)act {
    EHLater(self, ^(EHWebKit1View *view) { [view askInTurn:question then:act]; }, ^{ act(nil, nil); });
}

// An answer still to come when the question returns is held, for close to give as nil. (It keeps this view alive until then.)
- (void)askInTurn:(EHQuestion)question then:(EHAct)act {
    NSNumber *key = @(_nextHeld++);
    __block BOOL answered = NO;
    EHAnswer once = [[^(id answer) {
        if (answered) return;
        answered = YES;
        if (_closed) act(self, answer);
        else EHAnswerLater(self, ^(EHWebKit1View *view) { act(view, answer); }, ^{ act(nil, nil); });
        [_held removeObjectForKey:key];
    } copy] autorelease];
    id<EHEngineViewDelegate> delegate = [self heldDelegate];
    if (!delegate) { once(nil); return; }
    question(delegate, self, once);
    if (answered) return;
    if (_closed) once(nil);
    else _held[key] = once;
}

#pragma mark - Loading

- (void)loadURL:(NSString *)url { [self loadURL:url number:0]; }

- (void)loadURL:(NSString *)url number:(NSInteger)number {
    if (_closed) return;
    if (number) EHKeepInOrder(self);
    NSURL *target = [NSURL URLWithString:url];
    if (!target) {
        NSLog(@"[host] bad URL: %@", url);
        if (number) [self load:number of:url gaveUp:NSURLErrorBadURL];
        return;
    }
    [self endUnstartedBut:nil];   // WebKit is no longer asking about it
    NSURLRequest *request = [NSURLRequest requestWithURL:target];
    if (!number) { [[_webView mainFrame] loadRequest:request]; return; }
    [[self retain] autorelease];
    NSNumber *key = @(++_lastKey);
    EHUnstarted *load = [[[EHUnstarted alloc] init] autorelease];
    load->number = number;
    load->url = [[target absoluteString] copy];
    _unstarted[key] = load;
    NSMutableURLRequest *numbered = [[request mutableCopy] autorelease];
    [NSURLProtocol setProperty:key forKey:EHLoadNumber inRequest:numbered];
    // The initial blank can start after the policy listener returns, even on refusal.
    // Ask before giving it to WebKit. See tests/electron/stage2.md for the callback trace.
    if (!_committedURL && [load->url isEqual:@"about:blank"]) {
        [self ask:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view, EHAnswer answer) {
            if (!view->_unstarted[key]) { answer(nil); return; }
            [delegate view:view decideNavigationToURL:load->url isMainFrame:YES
                  decision:^(EHPolicy policy) { answer(@(policy)); }];
        } then:^(EHWebKit1View *view, NSNumber *policy) {
            if (!view || !view->_unstarted[key]) return;
            if ([policy integerValue] == EHPolicyAllow) {
                load->approvedBlank = YES;
                [[view->_webView mainFrame] loadRequest:numbered];
            } else if ([policy integerValue] == EHPolicyDownload) {
                [view->_downloads startRequest:numbered inView:view];
            }
            [view endUnstarted:key];
        }];
        return;
    }
    [[_webView mainFrame] loadRequest:numbered];
    if (!load->asked) [self endUnstarted:key];
}

- (void)load:(NSInteger)number of:(NSString *)url gaveUp:(NSInteger)code {
    NSDictionary *info = @{NSURLErrorFailingURLStringErrorKey: url ?: @"", NSLocalizedDescriptionKey:
        code == NSURLErrorBadURL ? @"the address is not a valid one" : @"the load was given up"};
    NSError *error = [NSError errorWithDomain:NSURLErrorDomain code:code userInfo:info];
    [self tellOfLoad:number event:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view) {
        [delegate view:view didFailLoadOfURL:url ?: @"" error:error];
    }];
}

// Does nothing for a load that has started, or ended.
- (void)endUnstarted:(NSNumber *)key {
    EHUnstarted *load = [[_unstarted[key] retain] autorelease];
    if (!load) return;
    [_unstarted removeObjectForKey:key];
    [self load:load->number of:load->url gaveUp:NSURLErrorCancelled];
}

- (void)endUnstartedBut:(NSNumber *)spared {
    for (NSNumber *key in [[_unstarted allKeys] sortedArrayUsingSelector:@selector(compare:)])
        if (![key isEqual:spared]) [self endUnstarted:key];
}

- (NSNumber *)keyOfRequest:(NSURLRequest *)request {
    // A reload's request is a copy of the one that loaded the page, key and all; but that one is no longer in _unstarted.
    NSNumber *key = [NSURLProtocol propertyForKey:EHLoadNumber inRequest:request];
    return key && _unstarted[key] ? key : nil;
}

- (void)loadHTML:(NSString *)html baseURL:(NSURL *)base {
    if (!_closed) [[_webView mainFrame] loadHTMLString:html baseURL:base];
}

- (void)reloadIgnoringCache:(BOOL)ignoringCache {
    if (_closed) return;
    if (ignoringCache && [_webView respondsToSelector:@selector(reloadFromOrigin:)])
        [_webView reloadFromOrigin:nil];
    else
        [_webView reload:nil];
}

- (void)stop {
    [[self retain] autorelease];
    [[_webView mainFrame] stopLoading];
    [self endUnstartedBut:nil];
}

// There is no separate renderer process to end, so the page is torn down and
// loaded again, which is what the app is asking to happen.
- (void)reloadInFreshPage {
    NSString *url = [[[[[_webView mainFrame] dataSource] request] URL] absoluteString];
    [_webView stopLoading:nil];
    if ([url length]) [self loadURL:url];
}

// The URL the main frame is showing, which is authoritative however the page
// was reached — a load, a redirect, or a step through the back/forward list.
- (NSString *)documentId { return nil; }     // _documentId isn't of the frame that sent, so nothing may rest on it
- (NSString *)currentURL { return [_webView mainFrameURL] ?: @""; }

- (void)setUserAgent:(NSString *)userAgent {
    if (userAgent != _userAgent) { [_userAgent release]; _userAgent = [userAgent copy]; }
    [_webView setCustomUserAgent:userAgent];
}

#pragma mark - History

- (BOOL)goBack { return [_webView goBack]; }
- (BOOL)goForward { return [_webView goForward]; }

// The app counts entries from the start of the list; the back/forward
// list counts them relative to where the page is now.
- (BOOL)goToIndex:(NSInteger)index {
    WebBackForwardList *list = [_webView backForwardList];
    WebHistoryItem *item = [list itemAtIndex:(int)(index - [list backListCount])];
    if (item) [_webView goToBackForwardItem:item];
    return item != nil;
}

- (BOOL)canGoBack { return [_webView canGoBack]; }
- (BOOL)canGoForward { return [_webView canGoForward]; }
- (NSString *)historyURL { return [[[_webView backForwardList] currentItem] URLString] ?: @""; }

- (void)clearHistory {
    [_webView setMaintainsBackForwardList:NO];
    [_webView setMaintainsBackForwardList:YES];
}

#pragma mark - Zoom, spelling, find and editing

- (double)zoomFactor {
    return [_webView respondsToSelector:@selector(pageSizeMultiplier)] ? [_webView pageSizeMultiplier]
                                                                       : [_webView textSizeMultiplier];
}

- (void)setZoomFactor:(double)zoomFactor {
    if ([_webView respondsToSelector:@selector(setPageSizeMultiplier:)]) [_webView setPageSizeMultiplier:(float)zoomFactor];
    else [_webView setTextSizeMultiplier:(float)zoomFactor];
}

- (BOOL)spellChecking { return [_webView isContinuousSpellCheckingEnabled]; }
- (void)setSpellChecking:(BOOL)spellChecking { [_webView setContinuousSpellCheckingEnabled:spellChecking]; }

- (void)find:(NSString *)text options:(NSDictionary *)options completion:(void (^)(BOOL found))completion {
    [[self retain] autorelease];
    id backward = options[@"backward"], matchCase = options[@"matchCase"];
    BOOL backwards = [backward isKindOfClass:[NSNumber class]] ? [(NSNumber *)backward boolValue] : NO;
    BOOL sensitive = [matchCase isKindOfClass:[NSNumber class]] ? [(NSNumber *)matchCase boolValue] : NO;
    BOOL found = !_closed && [_webView searchFor:text direction:!backwards caseSensitive:sensitive wrap:YES];
    [self finish:^(BOOL gone) { completion(found && !gone); }];
}

// Clearing the selection is how a WebKit1 find is dismissed.
- (void)stopFind { [self performEditingCommand:@"unselect"]; }

- (void)performEditingCommand:(NSString *)command {
    if ([command isEqualToString:@"unselect"]) {
        [_webView stringByEvaluatingJavaScriptFromString:@"window.getSelection().removeAllRanges()"];
        return;
    }
    NSString *action = @{
        @"copy": @"copy:", @"cut": @"cut:", @"paste": @"paste:",
        @"selectAll": @"selectAll:", @"delete": @"delete:",
        @"undo": @"undo:", @"redo": @"redo:", @"selectWord": @"selectWord:"}[command ?: @""];
    SEL selector = NSSelectorFromString(action ?: @"");
    if (action && [_webView respondsToSelector:selector]) [_webView performSelector:selector withObject:nil];
}

#pragma mark - Capture, PDF and print

- (void)captureRect:(NSRect)rect completion:(void (^)(NSBitmapImageRep *image))completion {
    [[self retain] autorelease];
    if (NSEqualRects(rect, NSZeroRect)) rect = [_webView bounds];
    NSBitmapImageRep *image = _closed ? nil : [_webView bitmapImageRepForCachingDisplayInRect:rect];
    if (image) [_webView cacheDisplayInRect:rect toBitmapImageRep:image];
    [self finish:^(BOOL gone) { completion(gone ? nil : image); }];
}

- (void)edgeColorWithCompletion:(void (^)(NSColor *color))completion {
    [[self retain] autorelease];
    NSColor *color = _closed ? nil : EHEdgeColorOfPage(_webView);
    [self finish:^(BOOL gone) { completion(gone ? nil : color); }];
}

// The whole of the page, not just what the view shows; nil once the view is closed
- (NSView *)documentView {
    return _closed ? nil : [(WebFrameView *)[[_webView mainFrame] frameView] documentView];
}

- (void)PDFWithOptions:(NSDictionary *)options completion:(void (^)(NSData *pdf, NSError *error))completion {
    [[self retain] autorelease];
    NSView *document = [self documentView];
    NSData *pdf = [document dataWithPDFInsideRect:[document bounds]];
    [self finish:^(BOOL gone) {
        if (gone || !document) completion(nil, pageIsGone());
        else completion(pdf, nil);
    }];
}

- (void)printShowingPanel:(BOOL)showsPanel completion:(void (^)(BOOL printed))completion {
    [[self retain] autorelease];   // the panel runs the loop, and the host can let go of this view meanwhile
    NSView *document = [self documentView];
    BOOL printed = NO;
    if (document) {
        NSPrintOperation *operation = [NSPrintOperation printOperationWithView:document];
        [operation setShowsPrintPanel:showsPanel];
        printed = [operation runOperation];
    }
    [self finish:^(BOOL gone) { completion(printed); }];
}

#pragma mark - Scripts and messages

- (BOOL)isGone:(EHFrameRef *)frame {
    return _closed || (frame && ![[frame documentId] isEqualToString:_documentId]);
}

// WebKit1 has one world, and evaluates in the main frame.
- (void)evaluate:(NSString *)script inFrame:(EHFrameRef *)frame world:(EHWorld)world
      completion:(void (^)(EHIPCPayload *result, NSError *error))completion {
    [[self retain] autorelease];   // the script can call the host, which can let go of this view
    BOOL lost = [self isGone:frame];
    NSString *result = lost ? nil : [_webView stringByEvaluatingJavaScriptFromString:script];
    EHIPCPayload *payload = result ? [EHIPCPayload payloadWithWire:result] : nil;
    [self finish:^(BOOL gone) {
        if (gone || lost) completion(nil, pageIsGone());
        else completion(payload, nil);
    }];
}

- (void)pushMessage:(EHIPCPayload *)message toFrame:(EHFrameRef *)frame {
    if ([self isGone:frame]) return;
    NSString *script = [NSString stringWithFormat:
        @"(function(){ try { window.__electronRuntime && window.__electronRuntime.dispatch(%@); } catch(e) { } })()",
        [message wire]];
    [_webView stringByEvaluatingJavaScriptFromString:script];
}

- (void)noteFilePaths:(NSArray *)paths {
    if (_closed) return;
    NSMutableArray *entries = [NSMutableArray array];
    for (NSString *path in paths) {
        struct stat file;
        if (stat([path UTF8String], &file) != 0) continue;   // the file a link names, as WebKit's File has it
        if (!_notedPaths) _notedPaths = [[NSMutableSet alloc] init];
        [_notedPaths addObject:path];
        [entries addObject:@{@"path": path, @"name": [path lastPathComponent], @"size": @((long long)file.st_size),
                             @"modified": modified(&file)}];
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:entries options:0 error:NULL];
    NSString *encoded = [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] autorelease];
    [_webView stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:
        @"if(window.__electronNoteFilePaths)window.__electronNoteFilePaths(%@)", encoded]];
}

- (NSNumber *)timeOfNotedPath:(NSString *)path {
    struct stat file;
    if (![path isKindOfClass:[NSString class]] || ![_notedPaths containsObject:path]) return nil;
    return stat([path UTF8String], &file) == 0 ? modified(&file) : nil;
}

#pragma mark - WebFrameLoadDelegate

// Injected before any page script runs, which is the WebKit1 equivalent of a
// preload script.
- (void)webView:(WebView *)sender didClearWindowObject:(WebScriptObject *)windowObject
       forFrame:(WebFrame *)frame {
    [[self retain] autorelease];   // a preload script can close this view
    if (frame == [sender mainFrame]) {
        [_documentId release];
        _documentId = [[[NSUUID UUID] UUIDString] retain];
    }
    [windowObject setValue:_bridge forKey:@"__electronHostBridge"];
    // A window with no title bar of its own is moved by dragging whatever the
    // page nominates, so the page's runtime is told to translate those
    // declarations into the ones this engine understands.
    if (_reportsDragRegions) {
        [sender stringByEvaluatingJavaScriptFromString:@"window.__electronDragRegions=true"];
        if (EHSwitch("EH_DRAG_REGION_DEBUG"))
            [sender stringByEvaluatingJavaScriptFromString:
                @"window.__electronDragRegionsDebug=true"];
    }
    for (EHPreloadScript *script in [[_preloadScripts retain] autorelease])
        if (!_closed && [[script source] length] > 0)
            [sender stringByEvaluatingJavaScriptFromString:[script source]];
}

- (void)webView:(WebView *)sender didFinishLoadForFrame:(WebFrame *)frame {
    if (frame != [sender mainFrame]) return;
    [[self retain] autorelease];   // the page's own code runs below, and can close this view
    // The page is now the current document, so its drag regions can be read.
    if (_reportsDragRegions)
        [sender stringByEvaluatingJavaScriptFromString:
            @"window.__electronScanDragRegions&&window.__electronScanDragRegions()"];
    if (EHSwitch("EH_DEBUG")) {
        NSString *cookies = [sender stringByEvaluatingJavaScriptFromString:
            @"(document.cookie||'').split('; ').map(function(c){return c.split('=')[0];}).join(',')"];
        NSLog(@"[host] window %ld loaded %@ | cookies: %@", (long)_viewId,
              [self urlForFrame:frame],
              [cookies length] ? cookies : @"(none visible to JS)");
    }
    NSString *url = [self currentURL];
    NSInteger number = _committedNumber;
    _committedNumber = 0;
    [self tellOfLoad:number event:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view) { [delegate view:view didFinishLoadOfURL:url]; }];
}

- (NSString *)urlForFrame:(WebFrame *)frame {
    NSURLRequest *request = [[frame dataSource] request];
    NSString *url = [[request URL] absoluteString];
    return url ?: @"";
}

- (void)webView:(WebView *)sender didStartProvisionalLoadForFrame:(WebFrame *)frame {
    if (frame != [sender mainFrame]) return;
    NSNumber *key = [self keyOfRequest:[[frame provisionalDataSource] initialRequest]];
    [self endUnstartedBut:key];   // a frame has one load to come
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- by now it has stopped a page that was shown and hadn't finished, and tells of no
    //           end of it, even if the new load fails and that page stays
    if (_committedNumber) [self load:_committedNumber of:_committedURL gaveUp:NSURLErrorCancelled];
    _committedNumber = 0;
    _provisionalNumber = key ? ((EHUnstarted *)_unstarted[key])->number : 0;
    if (key) [_unstarted removeObjectForKey:key];
    [self tellOfLoad:_provisionalNumber event:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view) {
        [delegate viewDidStartLoading:view];
    }];
}

- (void)webView:(WebView *)sender didCommitLoadForFrame:(WebFrame *)frame {
    if (frame != [sender mainFrame]) return;
    _committedNumber = _provisionalNumber;
    _provisionalNumber = 0;
    NSString *url = [self urlForFrame:frame];
    [_committedURL release]; _committedURL = [url copy];
    [self tell:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view) { [delegate view:view didCommitURL:url]; }];
}

- (void)webView:(WebView *)sender didChangeLocationWithinPageForFrame:(WebFrame *)frame {
    if (frame != [sender mainFrame]) return;
    NSString *url = [self urlForFrame:frame];
    // The page's own code can move in the page too, meanwhile: when it is asked whether it may be left, for one.
    EHUnstarted *load = _following ? _unstarted[_following] : nil;
    NSInteger number = load && [load->asked isEqualToString:url] ? load->number : 0;
    if (number) [_unstarted removeObjectForKey:_following];
    [self tellOfLoad:number event:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view) {
        [delegate view:view didNavigateInPageToURL:url];
    }];
}

- (void)webView:(WebView *)sender willPerformClientRedirectToURL:(NSURL *)url
          delay:(NSTimeInterval)delay fireDate:(NSDate *)date forFrame:(WebFrame *)frame {
    if (frame != [sender mainFrame]) return;
    NSString *target = [url absoluteString] ?: @"";
    [self tell:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view) { [delegate view:view willRedirectToURL:target]; }];
}

- (void)webView:(WebView *)sender didFailLoadWithError:(NSError *)error forFrame:(WebFrame *)frame {
    if (frame != [sender mainFrame]) return;
    NSInteger number = _committedNumber;
    _committedNumber = 0;
    [self loadOfFrame:frame number:number failed:error];
}

- (void)loadOfFrame:(WebFrame *)frame number:(NSInteger)number failed:(NSError *)error {
    NSString *url = [[error userInfo] objectForKey:NSURLErrorFailingURLStringErrorKey] ?: [self urlForFrame:frame];
    [self tellOfLoad:number event:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view) {
        [delegate view:view didFailLoadOfURL:url error:error];
    }];
}

- (void)webView:(WebView *)sender didFailProvisionalLoadWithError:(NSError *)error forFrame:(WebFrame *)frame {
    if (frame != [sender mainFrame]) return;
    NSInteger number = _provisionalNumber;
    _provisionalNumber = 0;
    [self loadOfFrame:frame number:number failed:error];
}

- (void)webView:(WebView *)sender didReceiveTitle:(NSString *)title forFrame:(WebFrame *)frame {
    if (frame != [sender mainFrame]) return;
    [self tell:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view) { [delegate view:view didChangeTitle:title ?: @""]; }];
}

#pragma mark - WebUIDelegate

// WebKit1 wants the answer when these return, so a later one is ignored.
- (BOOL)runDialog:(NSString *)kind text:(NSString *)text {
    __block BOOL accepted = NO, answered = NO;
    [[self retain] autorelease];
    EHAskNow(self, ^{
        [[self heldDelegate] view:self runDialog:kind text:text ?: @"" decision:^(BOOL given) {
            if (!answered) accepted = given;
            answered = YES;
        }];
    });
    answered = YES;
    return accepted;
}

- (void)webView:(WebView *)sender runJavaScriptAlertPanelWithMessage:(NSString *)message
        initiatedByFrame:(WebFrame *)frame {
    [self runDialog:@"alert" text:message];
}

- (BOOL)webView:(WebView *)sender runJavaScriptConfirmPanelWithMessage:(NSString *)message
        initiatedByFrame:(WebFrame *)frame {
    return [self runDialog:@"confirm" text:message];
}

- (void)webView:(WebView *)sender setStatusText:(NSString *)text { }

- (NSArray *)webView:(WebView *)sender contextMenuItemsForElement:(NSDictionary *)element
    defaultMenuItems:(NSArray *)defaultMenuItems {
    NSURL *linkURL = element[@"WebElementLinkURL"];
    NSURL *imageURL = element[@"WebElementImageURL"];
    NSString *selection = [sender stringByEvaluatingJavaScriptFromString:
        @"(window.getSelection && window.getSelection().toString()) || ''"];
    NSDictionary *context = @{
        @"linkURL": [linkURL absoluteString] ?: @"",
        @"srcURL": [imageURL absoluteString] ?: @"",
        @"selectionText": selection ?: @"",
        @"isEditable": @([[element[@"WebElementIsSelected"] class] isSubclassOfClass:[NSNumber class]]
                         ? [element[@"WebElementIsSelected"] boolValue] : NO)};
    __block NSArray *items = defaultMenuItems;
    [[self retain] autorelease];
    EHAskNow(self, ^{
        id<EHEngineViewDelegate> delegate = [self heldDelegate];
        if ([delegate respondsToSelector:@selector(view:menuItemsForContext:defaults:)])
            items = [delegate view:self menuItemsForContext:context defaults:defaultMenuItems];
    });
    return items;
}

- (void)requestOpen:(NSURL *)url named:(NSString *)frameName viaLink:(BOOL)viaLink {
    if (!url) return;
    [[self retain] autorelease];
    EHOpenRequest *request = [EHOpenRequest requestWithURL:[url absoluteString] frameName:frameName features:nil viaLink:viaLink
                                                    opener:[self sender]];
    EHAskNow(self, ^{ [[self heldDelegate] view:self openRequested:request]; });
}

// window.open. The engine makes no child views (EHWebKit1Engine.m), so the page is always given nil.
- (WebView *)webView:(WebView *)sender createWebViewWithRequest:(NSURLRequest *)request {
    [self requestOpen:[request URL] named:nil viaLink:NO];
    return nil;
}

// Page console output, including uncaught exceptions, so a renderer that fails
// silently can be diagnosed.
- (void)webView:(WebView *)sender addMessageToConsole:(NSDictionary *)message
     withSource:(NSString *)source {
    if (source && !message[@"sourceURL"]) {
        NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithDictionary:message];
        entry[@"sourceURL"] = source;
        message = entry;
    }
    [self tell:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view) { [delegate view:view console:message]; }];
}

- (void)webView:(WebView *)sender addMessageToConsole:(NSDictionary *)message {
    [self webView:sender addMessageToConsole:message withSource:nil];
}

- (NSUInteger)webView:(WebView *)sender
    dragDestinationActionMaskForDraggingInfo:(id <NSDraggingInfo>)info {
    NSArray *paths = [[info draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    if ([paths isKindOfClass:[NSArray class]])
        [self tell:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view) { [delegate view:view filesEntering:paths]; }];
    return NSUIntegerMax;   // every drag action stays available
}

- (void)webView:(WebView *)sender runOpenPanelForFileButtonWithResultListener:(id)listener {
    [self chooseFilesWithListener:listener allowMultiple:NO];
}

- (void)webView:(WebView *)sender
    runOpenPanelForFileButtonWithResultListener:(id)listener
                              allowMultipleFiles:(BOOL)allowMultiple {
    [self chooseFilesWithListener:listener allowMultiple:allowMultiple];
}

- (void)chooseFilesWithListener:(id)listener allowMultiple:(BOOL)allowMultiple {
    [self ask:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view, EHAnswer answer) {
        [delegate view:view chooseFiles:@{@"multiple": @(allowMultiple)} decision:^(NSArray *paths) { answer(paths); }];
    } then:^(EHWebKit1View *view, NSArray *paths) {
        if (!paths) {
            if ([listener respondsToSelector:@selector(cancel)]) [listener cancel];
        } else if (allowMultiple && [listener respondsToSelector:@selector(chooseFilenames:)])
            [listener chooseFilenames:paths];
        else if ([listener respondsToSelector:@selector(chooseFilename:)])
            [listener chooseFilename:[paths firstObject]];
    }];
}

#pragma mark - WebPolicyDelegate

- (void)follow:(NSNumber *)policy for:(NSURLRequest *)request listener:(id<WebPolicyDecisionListener>)listener {
    if ([policy integerValue] == EHPolicyAllow) { [listener use]; return; }
    // Handing a download to WebKit would tie it to this web view, and apps
    // routinely close the window that started it the moment the load reports
    // failure. The engine owning the download lets it outlive the window.
    if ([policy integerValue] == EHPolicyDownload && request) [_downloads startRequest:request inView:self];
    [listener ignore];
}

- (void)webView:(WebView *)sender decidePolicyForNavigationAction:(NSDictionary *)actionInformation
        request:(NSURLRequest *)request frame:(WebFrame *)frame
        decisionListener:(id<WebPolicyDecisionListener>)listener {
    BOOL isMainFrame = frame == [sender mainFrame];
    NSNumber *key = isMainFrame ? [self keyOfRequest:request] : nil;
    if (key) {
        EHUnstarted *load = _unstarted[key];
        if (load->approvedBlank && [[[request URL] absoluteString] isEqual:load->url]) {
            load->approvedBlank = NO;
            [listener use];
            return;
        }
        [load->asked release]; load->asked = [[[request URL] absoluteString] copy];
    }
    [self ask:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view, EHAnswer answer) {
        [delegate view:view decideNavigationToURL:[[request URL] absoluteString] ?: @"" isMainFrame:isMainFrame
              decision:^(EHPolicy policy) { answer(@(policy)); }];
    } then:^(EHWebKit1View *view, NSNumber *policy) {
        if (view) [view follow:policy ofLoad:key for:request listener:listener];
        else [listener ignore];
    }];
}

// key: nil for a load with no number
- (void)follow:(NSNumber *)policy ofLoad:(NSNumber *)key for:(NSURLRequest *)request
      listener:(id<WebPolicyDecisionListener>)listener {
    if (!key) { [self follow:policy for:request listener:listener]; return; }
    if (!_unstarted[key]) { [listener ignore]; return; }   // the host was told of its end while it was being asked
    [[self retain] autorelease];
    NSNumber *outer = _following;
    _following = key;
    [self follow:policy for:request listener:listener];
    _following = outer;
    [self endUnstarted:key];
}

- (void)webView:(WebView *)sender decidePolicyForMIMEType:(NSString *)type
        request:(NSURLRequest *)request frame:(WebFrame *)frame
        decisionListener:(id<WebPolicyDecisionListener>)listener {
    NSURLResponse *response = [[frame provisionalDataSource] response];
    BOOL canShow = [WebView canShowMIMEType:type];
    [self ask:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view, EHAnswer answer) {
        [delegate view:view decideResponse:response canShow:canShow
              decision:^(EHPolicy policy) { answer(@(policy)); }];
    } then:^(EHWebKit1View *view, NSNumber *policy) {
        if (view) [view follow:policy for:request listener:listener];
        else [listener ignore];
    }];
}

- (void)webView:(WebView *)sender decidePolicyForNewWindowAction:(NSDictionary *)actionInformation
        request:(NSURLRequest *)request newFrameName:(NSString *)frameName
        decisionListener:(id<WebPolicyDecisionListener>)listener {
    [[listener retain] autorelease];     // the app is asked, and may close this view
    [self requestOpen:[request URL] named:frameName viaLink:YES];
    [listener ignore];
}

#pragma mark - Drag regions

// WebKit recomputes these whenever layout changes, which is how the set of
// draggable areas keeps up with a page that rearranges itself.
- (void)webView:(WebView *)sender dashboardRegionsChanged:(NSDictionary *)regions {
    [self takeRegions:regions];
    if (EHSwitch("EH_DEBUG")) {
        NSMutableArray *shown = [NSMutableArray array];
        for (NSValue *v in _dragRegions) [shown addObject:NSStringFromRect([v rectValue])];
        NSLog(@"[host] drag regions: %@", [shown componentsJoinedByString:@" "]);
    }
}

// Sorts a region dictionary into the two lists the hit test needs.
- (void)takeRegions:(NSDictionary *)regions {
    NSMutableArray *drag = [NSMutableArray array];
    NSMutableArray *control = [NSMutableArray array];
    for (NSString *label in regions) {
        for (id region in regions[label]) {
            NSValue *rect = [NSValue valueWithRect:
                [[region valueForKey:@"dashboardRegionRect"] rectValue]];
            if ([label isEqualToString:@"drag"]) [drag addObject:rect];
            else [control addObject:rect];
        }
    }
    [_dragRegions release]; _dragRegions = [drag copy];
    [_controlRegions release]; _controlRegions = [control copy];
}

- (BOOL)pointDragsWindow:(NSPoint)windowPoint {
    // WebKit reports regions when it recomputes them, which can be long after
    // the page declared them, so they are asked for afresh here instead.
    if ([_webView respondsToSelector:@selector(_dashboardRegions)]) {
        NSDictionary *current = [_webView _dashboardRegions];
        if ([current count]) [self takeRegions:current];
    }
    if (![_dragRegions count]) return NO;
    // Regions are page coordinates: measured from the top of the document, and
    // shifted by however far it has been scrolled. The frame's document view
    // counts the same way, so converting there lands in the same space; the
    // WebView itself does not, being an ordinary bottom-up view.
    NSView *frameView = (NSView *)[[_webView mainFrame] frameView];
    NSView *documentView = [frameView respondsToSelector:@selector(documentView)]
        ? [(WebFrameView *)frameView documentView] : _webView;
    NSPoint inView = [documentView convertPoint:windowPoint fromView:nil];
    for (NSValue *value in _controlRegions)
        if (NSPointInRect(inView, [value rectValue])) return NO;
    for (NSValue *value in _dragRegions)
        if (NSPointInRect(inView, [value rectValue])) return YES;
    return NO;
}

#pragma mark - The window's part

- (BOOL)isFrozen { return [_webView isFrozen]; }
- (void)setFrozen:(BOOL)frozen { [_webView setFrozen:frozen]; }

- (void)askToUnloadWithCompletion:(void (^)(BOOL mayClose))completion {
    [self finish:^(BOOL gone) { completion(YES); }];
}

@end
