#import "EHEnvironment.h"
#import "EHWindow.h"
#import <QuartzCore/QuartzCore.h>
#import "EHMainProcess.h"
#import "EHApp.h"

// A window's content view is laid out below its title bar, and this OS has no
// full-size content view to ask for instead, so the view that holds the page
// keeps the whole of the window's frame whatever it is handed. The page then
// lives inside the content view, which is where a window's content belongs:
// the resize border along the window's edges, the wider reach at its corners
// and its buttons all keep working, and none of it is reimplemented here.
@interface EHFullFrameView : NSView {
    NSColor *_declaredGround;   // the app's own backgroundColor, if it named one
    NSColor *_ground;           // what to paint while the page is held still
    NSUInteger _hold;           // changes when the page is held, and when it is let go
}
// Electron's backgroundColor, for an app that sets one.
- (void)setDeclaredGround:(NSColor *)color;
// The colour to stand in for the page for as long as it is being held still, so
// that what a drag uncovers beside it carries on from the page rather than
// interrupting it.
- (void)holdGroundOfPage:(id<EHEngineView>)page;
- (void)releaseGround;
@end

@implementation EHFullFrameView

- (void)dealloc {
    [self releaseGround];
    [_declaredGround release];
    [super dealloc];
}

- (void)setDeclaredGround:(NSColor *)color {
    [color retain];
    [_declaredGround release];
    _declaredGround = color;
}

- (void)setFrameSize:(NSSize)size {
    NSWindow *window = [self window];
    [super setFrameSize:window ? [window frame].size : size];
}

- (void)holdGroundOfPage:(id<EHEngineView>)page {
    [self releaseGround];
    // The page's own edge first. An app's backgroundColor answers a different
    // question — what lies behind the page — and only sometimes the same one:
    // Slack names white for behind a page whose edges are aubergine. The read
    // is of the very pixels the uncovered ground has to sit beside, so it wins,
    // and what the app named is what there is to fall back on.
    // Until the engine has answered, which may take it a turn or more, what the app named has to do.
    _ground = [_declaredGround retain];
    NSUInteger hold = _hold;
    __block BOOL late = NO;
    [page edgeColorWithCompletion:^(NSColor *color) {
        if (!color || hold != _hold) return;
        [_ground release]; _ground = [color retain];
        if (late) [self setNeedsDisplay:YES];
    }];
    late = YES;
}

- (void)releaseGround {
    [_ground release]; _ground = nil;
    _hold++;
}

// The title bar this view stands in front of is still drawn underneath it, and
// a page held still while the window's edge is dragged stops covering it. The
// ground the page leaves is painted here, in the one colour the page ends on,
// so that a window opening up around its page opens onto the page's own edge
// rather than onto the title bar it was put here to replace. Before there is a
// page to take a colour from, the window's background colour is all there is.
- (void)drawRect:(NSRect)dirty {
    NSColor *ground = _ground ?: _declaredGround ?: [[self window] backgroundColor];
    if (!ground) return;
    [ground set];
    NSRectFillUsingOperation(dirty, NSCompositeSourceOver);
}

@end

// Every page in a window: the window's own, and any view hosted inside it. A page holds the size it has for the length
// of a drag, so a view that paints the ground beside it takes the page's colour first, while the page still covers it.
static void EHSetPagesFrozen(NSView *view, BOOL frozen) {
    id<EHEngineView> page = [(EHApp *)[EHCurrentApplication() delegate] pageInView:view];
    if (page && [page isFrozen] != frozen) {
        NSView *parent = [view superview];
        EHFullFrameView *ground = [parent isKindOfClass:[EHFullFrameView class]] ? (EHFullFrameView *)parent : nil;
        if (frozen) [ground holdGroundOfPage:page];
        else [ground releaseGround];
        [page setFrozen:frozen];
    }
    for (NSView *child in [view subviews]) {
        EHSetPagesFrozen(child, frozen);
    }
}

// EH_LIVE_RESIZE=1 lays the page out on every step of a drag instead, which is
// how Electron on an OS whose engine can afford it behaves.
static BOOL EHReflowsDuringLiveResize(void) {
    const char *value = EHSwitch("EH_LIVE_RESIZE");
    return value && *value && strcmp(value, "0") != 0;
}

#pragma mark - Window

static BOOL EHOptBool(NSDictionary *options, NSString *key, BOOL fallback) {
    id value = options[key];
    return [value isKindOfClass:[NSNumber class]] ? [(NSNumber *)value boolValue] : fallback;
}
static NSInteger EHOptInteger(NSDictionary *options, NSString *key) {
    id value = options[key];
    return [value isKindOfClass:[NSNumber class]] ? [(NSNumber *)value integerValue] : 0;
}
static double EHOptDouble(NSDictionary *options, NSString *key) {
    id value = options[key];
    return [value isKindOfClass:[NSNumber class]] ? [(NSNumber *)value doubleValue] : 0.0;
}

@implementation EHWindow {
    BOOL _showWhenReady;
    BOOL _closed;              // the window has closed, whoever closed it
    BOOL _startsFullScreen;    // the app asked for fullscreen: true
    NSInteger _hostWindowId;   // non-zero when this is a view inside a window
    id _dragMonitor;           // watches for presses that should move the window
    BOOL _hidesTitleBar;       // page covers the title bar strip
    BOOL _hidesWindowButtons;  // the app draws its own close and minimise
    BOOL _insetWindowButtons;  // the buttons sit further in, as hiddenInset does
    NSView *_cornerClip;       // clips the page to the window's rounded top
    NSMutableDictionary *_statuses;     // address without its fragment -> HTTP status, of what was answered since the last page came
    NSMutableDictionary *_questions;      // requestId -> the engine's block, of a page that asked to stay or for a permission
    NSInteger _asked;
    NSMutableSet *_responsesHeld;   // requestIds whose headers the app is being asked about, before responseStarted
}

- (id)initWithId:(NSInteger)windowId options:(NSDictionary *)options preferences:(NSDictionary *)preferences
       userAgent:(NSString *)userAgent mainProcess:(id<EHMainProcess>)mainProcess engine:(id<EHEngine>)engine {
    return [self initWithId:windowId options:options preferences:preferences userAgent:userAgent mainProcess:mainProcess
                     engine:engine openRequest:nil preloads:nil];
}

- (id)initWithId:(NSInteger)windowId options:(NSDictionary *)options preferences:(NSDictionary *)preferences
       userAgent:(NSString *)userAgent mainProcess:(id<EHMainProcess>)mainProcess engine:(id<EHEngine>)engine
     openRequest:(EHOpenRequest *)request preloads:(NSArray *)preloads {
    if (!(self = [super init])) return nil;
    NSString *partition = preferences[@"partition"];
    id<EHEngineDataStore> store = [engine dataStoreForPartition:[partition length] ? partition : nil];
    if (!store) { [self release]; return nil; }
    _partition = [([partition isEqual:@"persist:"] ? @"" : partition ?: @"") copy];
    _windowId = windowId;
    _mainProcess = mainProcess;

    CGFloat width = EHOptDouble(options, @"width") ?: 800;
    CGFloat height = EHOptDouble(options, @"height") ?: 600;

    // An app asks for a hidden title bar either by naming a style or by asking
    // for no frame at all. Both keep a real titled window here — that is what
    // draws the rounded corners, the shadow and the window buttons — and the
    // page is laid over the whole of it, including the title bar strip.
    NSString *titleBarStyle = [options[@"titleBarStyle"] isKindOfClass:[NSString class]]
        ? options[@"titleBarStyle"] : nil;
    BOOL wantsFrame = EHOptBool(options, @"frame", YES);
    _hidesTitleBar = !wantsFrame ||
        [titleBarStyle isEqualToString:@"hidden"] ||
        [titleBarStyle isEqualToString:@"hiddenInset"] ||
        [titleBarStyle isEqualToString:@"customButtonsOnHover"];
    // A named title bar style keeps the window buttons — that is the whole
    // point of "hidden": no title bar, but the buttons stay. Only an app that
    // asks for no frame at all and names no style is drawing its own.
    _hidesWindowButtons = !wantsFrame && !titleBarStyle;
    _insetWindowButtons = [titleBarStyle isEqualToString:@"hiddenInset"];
    // Apps that ask for a frameless window still get a title bar here. This OS
    // has no full-size content view, and WebKit does not honour
    // -webkit-app-region, so a frameless window would have no way to be moved,
    // no working close or minimise buttons, and square corners. A real title bar
    // costs a strip of height and gets all of that right.
    NSUInteger style = NSTitledWindowMask | NSClosableWindowMask |
                       NSMiniaturizableWindowMask | NSResizableWindowMask;

    // A view lives inside another window's content view instead of owning a
    // window, which is what BrowserView and WebContentsView are.
    _hostWindowId = EHOptInteger(options, @"hostedInWindowId");
    if (!_hostWindowId) {
        _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, width, height)
                                              styleMask:style
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
        [_window setDelegate:self];
        [_window setReleasedWhenClosed:NO];
        [_window center];
        [self setFullScreenable:YES];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(applicationDidHide:) name:NSApplicationDidHideNotification object:nil];
        [nc addObserver:self selector:@selector(applicationDidUnhide:) name:NSApplicationDidUnhideNotification object:nil];
    }

    EHViewConfiguration *configuration = [[[EHViewConfiguration alloc] init] autorelease];
    [configuration setViewId:windowId];
    [configuration setFrame:NSMakeRect(0, 0, width, height)];
    [configuration setDataStore:store];
    [configuration setOpenRequest:request];
    [configuration setPreloadScripts:preloads];
    [configuration setWebPreferences:preferences];
    [configuration setReportsDragRegions:_hidesTitleBar];
    [configuration setDelegate:self];
    // Every request the page makes carries the user agent an Electron build of
    // this app would have sent, rather than the engine's own, which names
    // Safari. Servers do read it. An app that sets its own through
    // webContents.setUserAgent replaces this afterwards.
    if ([userAgent length]) [configuration setUserAgent:userAgent];
    _page = [[engine createViewWithConfiguration:configuration] retain];
    if (!_page) { [self release]; return nil; }
    NSView *pageView = [_page view];
    [pageView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    if (EHSwitch("EH_DASHBOARD_REGIONS") || _hidesTitleBar) {
        // A press that lands on a region the page declared as draggable moves
        // the window instead of reaching the page.
        EHWindow *window = self;
        _dragMonitor = [[NSEvent addLocalMonitorForEventsMatchingMask:NSLeftMouseDownMask
            handler:^NSEvent *(NSEvent *event) {
                if ([event window] != [window window]) return event;
                if (![window pointDragsWindow:[event locationInWindow]]) return event;
                [window dragWindowFromEvent:event];
                return nil;
            }] retain];
    }
    if (_window && _hidesTitleBar) {
        [self layerContentOverTitleBar];
    } else if (_window) {
        [_window setContentView:pageView];
    } else {
        [pageView setAutoresizingMask:NSViewNotSizable];
        EHWindow *host = [(EHApp *)[EHCurrentApplication() delegate] windowWithId:_hostWindowId];
        NSView *content = [[host window] contentView];
        [content addSubview:pageView];
    }

    [self applyOptions:options];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_page setDelegate:nil];   // closing it can still report a load that ends, and no event may retain this object now
    [self teardown];
    [_page release]; [_window release]; [_responsesHeld release]; [_statuses release]; [_questions release]; [_partition release]; [_accepted release]; [_ownPreload release];

    [super dealloc];
}

- (BOOL)hidesTitleBar { return _hidesTitleBar; }

// Closes the page and cuts every path back into this object.
- (void)teardown {
    _closed = YES;             // also a view, which has no window to say so
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    for (id requestId in [_questions allKeys]) { [self answer:requestId with:NO]; }
    [_page close];
    [_window setDelegate:nil];
    if (_dragMonitor) {
        [NSEvent removeMonitor:_dragMonitor];
        [_dragMonitor release]; _dragMonitor = nil;
    }
}

// Accepts #rgb, #rrggbb and #aarrggbb, the forms Electron takes.
+ (NSColor *)colorFromCSS:(id)value {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSString *hex = [(NSString *)value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]];
    if ([hex hasPrefix:@"#"]) hex = [hex substringFromIndex:1];
    if ([hex length] == 3) {
        NSMutableString *expanded = [NSMutableString string];
        for (NSUInteger i = 0; i < 3; i++)
            [expanded appendFormat:@"%C%C", [hex characterAtIndex:i], [hex characterAtIndex:i]];
        hex = expanded;
    }
    if ([hex length] != 6 && [hex length] != 8) return nil;
    unsigned int packed = 0;
    NSScanner *scanner = [NSScanner scannerWithString:hex];
    if (![scanner scanHexInt:&packed]) return nil;
    CGFloat alpha = 1.0, red, green, blue;
    if ([hex length] == 8) {
        alpha = ((packed >> 24) & 0xff) / 255.0;
        red = ((packed >> 16) & 0xff) / 255.0;
        green = ((packed >> 8) & 0xff) / 255.0;
        blue = (packed & 0xff) / 255.0;
    } else {
        red = ((packed >> 16) & 0xff) / 255.0;
        green = ((packed >> 8) & 0xff) / 255.0;
        blue = (packed & 0xff) / 255.0;
    }
    return [NSColor colorWithCalibratedRed:red green:green blue:blue alpha:alpha];
}

// Electron's backgroundColor is what the app says is behind its page, so it is
// also what stands in for the page while the page is held still through a drag.
// A window always has a background colour of some sort, which is why the one the
// app named is kept apart from it rather than read back off the window.
- (void)setDeclaredBackgroundColor:(NSColor *)color {
    if (!color) return;
    [_window setBackgroundColor:color];
    NSView *pageHost = [[_page view] superview];
    if ([pageHost isKindOfClass:[EHFullFrameView class]])
        [(EHFullFrameView *)pageHost setDeclaredGround:color];
}

- (void)applyOptions:(NSDictionary *)options {
    if ([options[@"title"] isKindOfClass:[NSString class]]) [_window setTitle:options[@"title"]];
    _showWhenReady = EHOptBool(options, @"show", YES);
    if (EHOptBool(options, @"alwaysOnTop", NO))
        [_window setLevel:NSFloatingWindowLevel];
    // Electron's backgroundColor paints the window behind the page. It shows
    // wherever the page does not: during load, and in the corners of apps that
    // round their own root element expecting a frameless window.
    NSColor *background = [EHWindow colorFromCSS:options[@"backgroundColor"]];
    if (background) [self setDeclaredBackgroundColor:background];
    id minWidth = options[@"minWidth"], minHeight = options[@"minHeight"];
    double minW = [minWidth isKindOfClass:[NSNumber class]] ? [(NSNumber *)minWidth doubleValue] : 0;
    double minH = [minHeight isKindOfClass:[NSNumber class]] ? [(NSNumber *)minHeight doubleValue] : 0;
    if (minW || minH)
        [_window setContentMinSize:NSMakeSize(minW, minH)];
    if ([options[@"fullscreenable"] isKindOfClass:[NSNumber class]])
        [self setFullScreenable:EHOptBool(options, @"fullscreenable", YES)];
    if ([options[@"fullscreen"] isKindOfClass:[NSNumber class]])
        _startsFullScreen = EHOptBool(options, @"fullscreen", NO);
}

// A window enters AppKit's full screen only if it declares that it can. Without
// this, toggleFullScreen: does nothing and the green button only zooms.
- (void)setFullScreenable:(BOOL)fullScreenable {
    NSUInteger behavior = [_window collectionBehavior] &
        ~(NSWindowCollectionBehaviorFullScreenPrimary |
          NSWindowCollectionBehaviorFullScreenAuxiliary);
    [_window setCollectionBehavior:behavior | (fullScreenable
        ? NSWindowCollectionBehaviorFullScreenPrimary
        : NSWindowCollectionBehaviorFullScreenAuxiliary)];
}

- (BOOL)isFullScreenable {
    return ([_window collectionBehavior] & NSWindowCollectionBehaviorFullScreenPrimary) != 0;
}

#pragma mark - What the page reports

// The page goes on using this object after some of these return, and any that
// asks the app can close the window meanwhile: those hold it until they are done.

- (void)view:(id<EHEngineView>)view didReceiveMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame {
    [_mainProcess sendMessage:message from:frame];
}

- (void)view:(id<EHEngineView>)view answerSyncMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame
       reply:(void (^)(EHIPCPayload *reply))reply {
    [[self retain] autorelease];
    [_mainProcess sendSyncMessage:message from:frame timeout:30.0 reply:reply];
}

- (void)view:(id<EHEngineView>)view preloadFailed:(NSString *)message {
    [_mainProcess emit:@"window.preloadError" payload:@{
        @"windowId": @(_windowId), @"error": message ?: @""}];
}

// Navigation lifecycle. Apps drive auth and routing off these, so a converted
// app that never sees them silently stops mid-flow.
// loadId: which of the app's loads an event is about, 0 for one that the page began. Here and in a move within the page only a
// load of the app's puts it.
- (void)viewDidStartLoading:(id<EHEngineView>)view {
    NSInteger loadId = [view eventLoadNumber];
    [_mainProcess emit:@"window.didStartLoading" payload:loadId
        ? @{@"windowId": @(_windowId), @"loadId": @(loadId)} : @{@"windowId": @(_windowId)}];
}

static NSString *withoutFragment(NSString *url) { return [url componentsSeparatedByString:@"#"][0]; }
// It can be a frame's too, which the engine doesn't say. Only a page that adds frames for ever reaches the limit.
- (void)noteStatusOf:(NSHTTPURLResponse *)response {
    if (![response URL]) return;
    if (!_statuses || [_statuses count] >= 64) { [_statuses release]; _statuses = [[NSMutableDictionary alloc] init]; }
    _statuses[withoutFragment([[response URL] absoluteString])] = @([response statusCode]);
}

- (void)view:(id<EHEngineView>)view didCommitURL:(NSString *)url {
    NSMutableDictionary *told = [NSMutableDictionary dictionaryWithDictionary:@{@"windowId": @(_windowId), @"url": url}];
    if ([view documentId]) told[@"documentId"] = [view documentId];
    NSNumber *status = _statuses[withoutFragment(url)];
    if (status) told[@"status"] = status;
    [_statuses removeAllObjects];
    [_mainProcess emit:@"window.didNavigate" payload:told];
}

- (void)viewDOMDidLoad:(id<EHEngineView>)view { [_mainProcess emit:@"window.domReady" payload:@{@"windowId": @(_windowId)}]; }

- (void)view:(id<EHEngineView>)view didNavigateInPageToURL:(NSString *)url {
    NSInteger loadId = [view eventLoadNumber];
    [_mainProcess emit:@"window.didNavigateInPage" payload:loadId
        ? @{@"windowId": @(_windowId), @"loadId": @(loadId), @"url": url} : @{@"windowId": @(_windowId), @"url": url}];
}

- (void)view:(id<EHEngineView>)view willRedirectToURL:(NSString *)url {
    [_mainProcess emit:@"window.willRedirect" payload:@{@"windowId": @(_windowId), @"url": url}];
}

- (void)view:(id<EHEngineView>)view didFinishLoadOfURL:(NSString *)url {
    [_mainProcess emit:@"window.didFinishLoad" payload:@{
        @"windowId": @(_windowId), @"loadId": @([view eventLoadNumber]), @"url": url}];
    // EH_FORCE_SHOW reveals windows the app created hidden and never showed,
    // which is how a stalled startup handshake is diagnosed.
    BOOL forceShow = EHSwitch("EH_FORCE_SHOW") != NULL;
    if ((_showWhenReady || forceShow) && !_closed && ![_window isVisible]) [self showWindow];
    _showWhenReady = NO;
}

- (void)view:(id<EHEngineView>)view didFailLoadOfURL:(NSString *)url error:(NSError *)error {
    [_mainProcess emit:@"window.didFailLoad" payload:@{
        @"windowId": @(_windowId),
        @"loadId": @([view eventLoadNumber]),
        @"errorCode": @([error code]),
        @"errorDescription": [error localizedDescription] ?: @"",
        @"url": url}];
}

- (void)view:(id<EHEngineView>)view didChangeTitle:(NSString *)title {
    [_window setTitle:title];
    [_mainProcess emit:@"window.pageTitleUpdated" payload:@{@"windowId": @(_windowId), @"title": title}];
}

- (void)view:(id<EHEngineView>)view didChangeFavicons:(NSArray *)urls { }
- (void)view:(id<EHEngineView>)view pageProcessGone:(NSString *)reason { }

- (void)view:(id<EHEngineView>)view decideNavigationToURL:(NSString *)url isMainFrame:(BOOL)isMainFrame
    decision:(void (^)(EHPolicy policy))decision {
    if (isMainFrame)
        [_mainProcess emit:@"window.willNavigate" payload:@{@"windowId": @(_windowId), @"url": url}];
    decision(EHPolicyAllow);
}

// Content the engine cannot display becomes a download, which is what a
// browser does and what apps expect when a user clicks a file link.
- (void)view:(id<EHEngineView>)view decideResponse:(NSURLResponse *)response canShow:(BOOL)canShow
    decision:(void (^)(EHPolicy policy))decision {
    // A server can ask for a download regardless of type, and apps rely on that
    // for file links; the engine on its own would just display an image or PDF.
    BOOL attachment = NO;
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        NSString *disposition = [[(NSHTTPURLResponse *)response allHeaderFields]
                                 objectForKey:@"Content-Disposition"];
        attachment = [[disposition lowercaseString] hasPrefix:@"attachment"];
        [self noteStatusOf:(NSHTTPURLResponse *)response];
    }
    if (EHSwitch("EH_DEBUG"))
        NSLog(@"[host] MIME policy: %@ canShow=%d attachment=%d",
              [response MIMEType], (int)canShow, (int)attachment);
    decision(attachment || !canShow ? EHPolicyDownload : EHPolicyAllow);
}

// The app can close this window while answering. A closed opener makes no child.
- (id<EHEngineView>)view:(id<EHEngineView>)view openRequested:(EHOpenRequest *)request {
    [[self retain] autorelease];
    EHApp *app = (EHApp *)[EHCurrentApplication() delegate];
    if (![request frameName] && ![request viaLink]) [app windowNameIsUnknown];
    NSMutableDictionary *question = [NSMutableDictionary dictionaryWithDictionary:@{
        @"windowId": @(_windowId), @"url": [request url], @"frameName": [request frameName] ?: @"",
        @"viaLink": @([request viaLink]), @"features": [request features] ?: @{}}];
    if ([app createsChildren]) question[@"child"] = @YES;
    id decision = [_mainProcess callSync:@"window.openRequest" payload:question timeout:5.0];
    if (_closed || [app windowWithId:_windowId] != self) return nil;
    return [app window:self open:request answer:decision];
}

- (void)view:(id<EHEngineView>)view runDialog:(NSString *)kind text:(NSString *)text
    decision:(void (^)(BOOL accepted))decision {
    [[self retain] autorelease];
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];
    [alert setMessageText:text];
    if ([kind isEqualToString:@"confirm"]) {
        [alert addButtonWithTitle:@"OK"];
        [alert addButtonWithTitle:@"Cancel"];
    }
    decision([alert runModal] == NSAlertFirstButtonReturn);
}

- (void)view:(id<EHEngineView>)view decidePermission:(NSString *)permission from:(EHFrameRef *)frame
    decision:(void (^)(BOOL allow))decision {
    if (!_mainProcess || _closed) { decision(NO); return; }
    [_mainProcess emit:@"window.asksPermission" payload:@{@"windowId": @(_windowId), @"requestId": [self keep:decision],
        @"permission": permission, @"url": [frame url] ?: @"", @"isMainFrame": @([frame isMainFrame])}];
}

- (NSArray *)view:(id<EHEngineView>)view menuItemsForContext:(NSDictionary *)context defaults:(NSArray *)items {
    [_mainProcess emit:@"window.contextMenu" payload:@{
        @"windowId": @(_windowId),
        @"linkURL": context[@"linkURL"],
        @"srcURL": context[@"srcURL"],
        @"selectionText": context[@"selectionText"],
        @"isEditable": context[@"isEditable"]}];
    return items;
}

- (void)view:(id<EHEngineView>)view console:(NSDictionary *)entry {
    NSLog(@"[console] %@:%@ %@",
          entry[@"sourceURL"] ?: @"?",
          entry[@"lineNumber"] ?: @"?",
          entry[@"message"] ?: entry);
}

// browser-window.js will-prevent-unload. The app takes the time it needs, as for close.
- (void)view:(id<EHEngineView>)view pagePreventsUnload:(void (^)(BOOL leaveAnyway))answer {
    if (!_mainProcess || _closed) { answer(NO); return; }
    NSNumber *requestId = [self keep:answer];
    [_mainProcess emit:@"window.pagePreventsUnload" payload:@{@"windowId": @(_windowId), @"requestId": requestId}];
}

- (NSNumber *)keep:(void (^)(BOOL))answer {
    if (!_questions) _questions = [[NSMutableDictionary alloc] init];
    NSNumber *requestId = @(++_asked);
    _questions[requestId] = [[answer copy] autorelease];
    return requestId;
}

- (void)answer:(id)requestId with:(BOOL)yes {
    void (^answer)(BOOL) = requestId ? [[_questions[requestId] retain] autorelease] : nil;
    if (!answer) return;
    [_questions removeObjectForKey:requestId];
    answer(yes);
}

// window.close() in the page. The app isn't asked: UNVERIFIED, read in Electron v28.3.3, WebContents::CloseContents
- (void)viewWantsToClose:(id<EHEngineView>)view { [self closeAfterPage]; }

- (void)closeAfterPage {
    [[self retain] autorelease];
    void (^leave)(BOOL) = ^(BOOL mayClose) {
        if (mayClose) [(EHApp *)[EHCurrentApplication() delegate] closeWindow:self];
        else [_mainProcess emit:@"window.stays" payload:@{@"windowId": @(_windowId)}];
    };
    if (_page) [_page askToUnloadWithCompletion:leave]; else leave(YES);
}

#pragma mark - Window lifecycle

- (void)applicationDidHide:(NSNotification *)notification {
    if (!_closed && _window && [_window isVisible])
        [_mainProcess emit:@"window.hide" payload:@{@"windowId": @(_windowId)}];
}

- (void)applicationDidUnhide:(NSNotification *)notification {
    if (!_closed && _window && [_window isVisible])
        [_mainProcess emit:@"window.show" payload:@{@"windowId": @(_windowId)}];
}

- (void)bringForward {
    _showWhenReady = NO;
    if (_closed || !_window) return;
    // Emit window.show before makeKeyAndOrderFront: so a synchronous windowDidBecomeKey: sees isVisible() == true.
    [_mainProcess emit:@"window.show" payload:@{@"windowId": @(_windowId)}];
    [_window makeKeyAndOrderFront:nil];
    [EHCurrentApplication() activateIgnoringOtherApps:YES];
}

- (void)showWindow {
    [self bringForward];
    // A window can only be sent full screen once it is on screen.
    if (_startsFullScreen && ([_window styleMask] & NSFullScreenWindowMask) == 0)
        [_window toggleFullScreen:nil];
}

- (void)hideWindow {
    _showWhenReady = NO;
    if (_closed || !_window) return;
    [_window orderOut:nil];
    [_mainProcess emit:@"window.hide" payload:@{@"windowId": @(_windowId)}];
}

- (NSDictionary *)lifecycleState {
    if (!_window) return @{@"isVisible": @NO, @"isFocused": @NO, @"isMinimized": @NO,
                           @"isMaximized": @NO, @"isFullScreen": @NO};
    return @{@"isVisible": @([_window isVisible]),
             @"isFocused": @([_window isKeyWindow]),
             @"isMinimized": @([_window isMiniaturized]),
             @"isMaximized": @([_window isZoomed]),
             @"isFullScreen": (([_window styleMask] & NSFullScreenWindowMask) != 0) ? @YES : @NO};
}

// The button and Cmd-W. The app hears `close` first, and may keep the window or ask to close it, on its own time: browser-window.js
// close, which then sends window.close. Until it does the window stays, also if the app never answers.
- (BOOL)windowShouldClose:(id)sender {
    [_mainProcess emit:@"window.close" payload:@{@"windowId": @(_windowId)}];
    return !_mainProcess;
}

// Its page can still end a load inside closeWindow:, which must not show it.
- (void)windowWillClose:(NSNotification *)notification {
    _closed = YES;
    [_mainProcess emit:@"window.closed" payload:@{@"windowId": @(_windowId)}];
}

// A drag of a window's edge is one gesture rather than a stream of sizes: the
// pages in the window hold still for its length and lay out once at the end.
- (void)windowWillStartLiveResize:(NSNotification *)notification {
    if (EHReflowsDuringLiveResize()) return;
    NSView *contentView = [_window contentView];
    EHSetPagesFrozen([contentView superview] ?: contentView, YES);
}

- (void)windowDidEndLiveResize:(NSNotification *)notification {
    NSView *contentView = [_window contentView];
    EHSetPagesFrozen([contentView superview] ?: contentView, NO);
}

- (void)windowDidResize:(NSNotification *)notification {
    [self updateCornerMask];

    // A window that is not opaque has its shadow traced from what it has
    // actually drawn, and nothing has been drawn yet at this point, so the
    // shadow is asked for again once the first frame is on screen.
    [_window setHasShadow:YES];
    [_mainProcess emit:@"window.resize" payload:[self framePayload]];
}

- (void)windowDidMove:(NSNotification *)notification {
    [_mainProcess emit:@"window.move" payload:[self framePayload]];
}

// Bounds are the window's own rectangle, counted from the top left; Cocoa
// counts frames from the bottom left.
- (NSDictionary *)framePayload {
    NSRect frame = [_window frame];
    CGFloat screenHeight = [[NSScreen mainScreen] frame].size.height;
    return @{@"windowId": @(_windowId),
             @"width": @(frame.size.width), @"height": @(frame.size.height),
             @"x": @(frame.origin.x),
             @"y": @(screenHeight - NSMaxY(frame)),
             @"isMaximized": @([_window isZoomed])};
}

- (void)windowDidEnterFullScreen:(NSNotification *)notification {
    [_mainProcess emit:@"window.enterFullScreen" payload:@{@"windowId": @(_windowId)}];
}

- (void)windowDidExitFullScreen:(NSNotification *)notification {
    [_mainProcess emit:@"window.leaveFullScreen" payload:@{@"windowId": @(_windowId)}];
}

- (void)windowDidMiniaturize:(NSNotification *)notification {
    [_mainProcess emit:@"window.minimize" payload:@{@"windowId": @(_windowId)}];
}

- (void)windowDidDeminiaturize:(NSNotification *)notification {
    [_mainProcess emit:@"window.restore" payload:@{@"windowId": @(_windowId)}];
}

// Cocoa's zoom covers both directions, so the current state decides which
// Electron event this is.
- (BOOL)windowShouldZoom:(NSWindow *)window toFrame:(NSRect)newFrame {
    [_mainProcess emit:([window isZoomed] ? @"window.unmaximize" : @"window.maximize")
           payload:@{@"windowId": @(_windowId)}];
    return YES;
}

- (void)windowDidBecomeKey:(NSNotification *)notification {
    [_mainProcess emit:@"window.focus" payload:@{@"windowId": @(_windowId)}];
}

- (void)windowDidResignKey:(NSNotification *)notification {
    [_mainProcess emit:@"window.blur" payload:@{@"windowId": @(_windowId)}];
}

#pragma mark - webRequest

// The engine asks about every resource the page loads, which is where the app's
// webRequest listeners get their say. The app side is only consulted when it
// has a listener whose filter matches, so a page with no listeners never waits
// for it. The engine describes each resource all the same.
- (void)view:(id<EHEngineView>)view decideRequest:(NSURLRequest *)request stage:(NSString *)stage
     details:(NSDictionary *)details decision:(void (^)(NSURLRequest *request))decision {
    [[self retain] autorelease];
    EHApp *app = [self listener];
    NSString *url = details[@"url"];
    if (![app hasWebRequestListenerFor:stage url:url partition:_partition]) { decision(request); return; }
    NSDictionary *reply = [app askWebRequest:stage details:[self withWindowId:details]];
    if ([reply[@"cancel"] boolValue]) { decision(nil); return; }

    NSString *redirect = reply[@"redirectURL"];
    if ([stage isEqualToString:@"beforeRequest"] && [redirect length] && ![redirect isEqualToString:url]) {
        NSMutableURLRequest *moved = [[request mutableCopy] autorelease];
        [moved setURL:[NSURL URLWithString:redirect]];
        request = moved;
    }
    NSDictionary *headers = reply[@"requestHeaders"];
    if ([stage isEqualToString:@"beforeSendHeaders"] && [headers isKindOfClass:[NSDictionary class]]) {
        NSMutableURLRequest *rewritten = [[request mutableCopy] autorelease];
        for (NSString *name in [request allHTTPHeaderFields]) {
            if (!headers[name]) [rewritten setValue:nil forHTTPHeaderField:name];
        }
        for (NSString *name in headers) {
            [rewritten setValue:[headers[name] description] forHTTPHeaderField:name];
        }
        request = rewritten;
    }
    decision(request);
}

- (void)view:(id<EHEngineView>)view request:(NSString *)stage details:(NSDictionary *)details {
    [[self retain] autorelease];
    EHApp *app = [self listener];
    NSString *requestId = details[@"requestId"];
    if ([stage isEqualToString:@"responseStarted"]) [_responsesHeld removeObject:requestId];
    // The app is asked about these headers, but its answer changes nothing.
    if (![stage isEqualToString:@"headersReceived"]) [app noteWebRequest:stage details:[self withWindowId:details]];
    else if ([app hasWebRequestListenerFor:stage url:details[@"url"] partition:_partition]) {
        NSDictionary *whole = [self withWindowId:details];
        if (!_responsesHeld) _responsesHeld = [[NSMutableSet alloc] init];
        [_responsesHeld addObject:requestId];
        [app askWebRequest:stage details:whole];
        // The app can have destroyed this window meanwhile. The engine then says no more of it, but the app has always been
        // told that this response started, and in the same words. Unless the engine did say so, while the app was asked.
        if ([view closed] && [_responsesHeld containsObject:requestId]) [app noteWebRequest:@"responseStarted" details:whole];
        [_responsesHeld removeObject:requestId];
    }
}

// nil for a page that is not the app's (EHApp's control window): it has no main process, and no listener hears of it.
- (EHApp *)listener { return _mainProcess ? (EHApp *)[EHCurrentApplication() delegate] : nil; }

- (NSDictionary *)withWindowId:(NSDictionary *)details {
    NSMutableDictionary *whole = [NSMutableDictionary dictionaryWithDictionary:details];
    whole[@"windowId"] = @(_windowId);
    if ([_partition length]) whole[@"partition"] = _partition;
    return whole;
}

#pragma mark - hidden title bar

// This OS has no full-size content view, so the page is put into the window's
// own content view, grown to span the whole window including the title bar
// strip. The window stays a titled one, so its rounded corners, its shadow and
// its resize border are all still the system's own; the buttons are lifted back
// above the page so they stay visible and clickable.
- (void)layerContentOverTitleBar {
    NSView *contentView = [_window contentView];
    NSView *frameView = [contentView superview];
    if (!frameView) { [_window setContentView:[_page view]]; return; }

    // The window was sized as though a title bar would take a strip of it.
    NSRect frame = [_window frame];
    NSRect content = [_window contentRectForFrameRect:frame];
    frame.size.height -= NSHeight(frame) - NSHeight(content);
    [_window setFrame:frame display:NO];
    [_window center];

    // The window's content view is grown to the whole of the frame and the page
    // fills it, so the page covers the title bar strip as well as the area
    // below it. The page is inside the content view rather than beside it,
    // which is what leaves the window resizing from its own edges and corners.
    EHFullFrameView *pageHost =
        [[[EHFullFrameView alloc] initWithFrame:[frameView bounds]] autorelease];
    [_window setContentView:pageHost];
    [pageHost setFrame:[frameView bounds]];
    // Over the title bar's own decoration, which the page is replacing.
    [frameView addSubview:pageHost positioned:NSWindowAbove relativeTo:nil];
    [[_page view] setFrame:[pageHost bounds]];
    [[_page view] setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [pageHost addSubview:[_page view]];

    // The window's bottom corners are clipped for us, but its top corners were
    // drawn by the title bar this page is now covering, so the page has to be
    // clipped to the same curve or the window gains square shoulders.
    // The mask goes on the window's own frame view: clipping just the page
    // uncovers what the frame paints underneath, which is what showed as a
    // white notch in the corner. The window itself stays opaque: made
    // see-through instead, it loses its shadow.
    _cornerClip = frameView;
    [_cornerClip setWantsLayer:YES];
    [self updateCornerMask];

    if (EHSwitch("EH_DEBUG"))
        NSLog(@"[host] window %ld covers its title bar (buttons %@)", (long)_windowId,
              _hidesWindowButtons ? @"hidden" : @"kept");
    NSArray *buttons = @[@(NSWindowCloseButton), @(NSWindowMiniaturizeButton),
                         @(NSWindowZoomButton)];
    for (NSNumber *which in buttons) {
        NSButton *button = [_window standardWindowButton:[which unsignedIntegerValue]];
        if (!button) continue;
        if (_hidesWindowButtons) { [button setHidden:YES]; continue; }
        if (_insetWindowButtons) {
            NSRect box = [button frame];
            box.origin.x += 6;
            box.origin.y -= 3;
            [button setFrame:box];
        }
        [button removeFromSuperview];
        [frameView addSubview:button positioned:NSWindowAbove relativeTo:pageHost];
    }
}

// Rebuilds the rounded-top mask. Only the top corners are shaped: the window
// already clips its own bottom.
- (void)updateCornerMask {
    if (!_cornerClip) return;
    NSRect bounds = [_cornerClip bounds];
    if (NSIsEmptyRect(bounds)) return;
    CGFloat radius = 4.0;   // what this OS uses for a window corner

    CGMutablePathRef path = CGPathCreateMutable();
    CGPathMoveToPoint(path, NULL, 0, 0);
    CGPathAddLineToPoint(path, NULL, 0, NSHeight(bounds) - radius);
    CGPathAddArcToPoint(path, NULL, 0, NSHeight(bounds), radius, NSHeight(bounds), radius);
    CGPathAddLineToPoint(path, NULL, NSWidth(bounds) - radius, NSHeight(bounds));
    CGPathAddArcToPoint(path, NULL, NSWidth(bounds), NSHeight(bounds),
                        NSWidth(bounds), NSHeight(bounds) - radius, radius);
    CGPathAddLineToPoint(path, NULL, NSWidth(bounds), 0);
    CGPathCloseSubpath(path);

    CAShapeLayer *mask = [CAShapeLayer layer];
    [mask setPath:path];
    [mask setFrame:NSRectToCGRect(bounds)];
    [[_cornerClip layer] setMask:mask];
    CGPathRelease(path);
}

#pragma mark - files entering the page

// A File object carries no path, so the paths are captured where they enter:
// a drop onto the page, and the panel behind a file input. The page is then
// able to answer webUtils.getPathForFile. The engine has them before the page
// can hold a file of them, as a drop can come in the turn its drag enters.
- (void)view:(id<EHEngineView>)view filesEntering:(NSArray *)paths {
    if ([paths count]) [_page noteFilePaths:paths];
}

- (void)view:(id<EHEngineView>)view chooseFiles:(NSDictionary *)options decision:(void (^)(NSArray *paths))decision {
    [[self retain] autorelease];
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:EHOptBool(options, @"multiple", NO)];
    if ([panel runModal] != NSFileHandlingPanelOKButton) { decision(nil); return; }
    NSMutableArray *paths = [NSMutableArray array];
    for (NSURL *url in [panel URLs]) [paths addObject:[url path]];
    if ([paths count]) [_page noteFilePaths:paths];
    decision(paths);
}

// Whether a press at this point in the window should move the window rather
// than reach the page.
- (BOOL)pointDragsWindow:(NSPoint)windowPoint {
    // The window's own buttons sit above the page and inside what the page
    // calls its title bar. A press that lands on one of them belongs to the
    // button, not to the window drag.
    NSView *contentView = [_window contentView];
    NSView *windowFrame = [contentView superview];
    NSView *hit = [windowFrame hitTest:[windowFrame convertPoint:windowPoint fromView:nil]];
    if (hit && hit != [_page view] && ![hit isDescendantOf:[_page view]]) return NO;
    return [_page pointDragsWindow:windowPoint];
}

// Moves the window with the pointer until the button comes back up. This OS has
// no -performWindowDragWithEvent:, so the loop is run here.
- (void)dragWindowFromEvent:(NSEvent *)event {
    NSPoint startMouse = [NSEvent mouseLocation];
    NSRect startFrame = [_window frame];
    for (;;) {
        NSEvent *next = [_window nextEventMatchingMask:
            (NSLeftMouseDraggedMask | NSLeftMouseUpMask)];
        if ([next type] == NSLeftMouseUp) break;
        NSPoint now = [NSEvent mouseLocation];
        [_window setFrameOrigin:NSMakePoint(
            startFrame.origin.x + (now.x - startMouse.x),
            startFrame.origin.y + (now.y - startMouse.y))];
    }
}

@end
