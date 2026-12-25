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
}
// Electron's backgroundColor, for an app that sets one.
- (void)setDeclaredGround:(NSColor *)color;
// The colour to stand in for the page for as long as it is being held still, so
// that what a drag uncovers beside it carries on from the page rather than
// interrupting it.
- (void)holdGroundOfPage:(NSView *)page;
- (void)releaseGround;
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

- (void)holdGroundOfPage:(NSView *)page {
    [self releaseGround];
    // The page's own edge first. An app's backgroundColor answers a different
    // question — what lies behind the page — and only sometimes the same one:
    // Slack names white for behind a page whose edges are aubergine. The read
    // is of the very pixels the uncovered ground has to sit beside, so it wins,
    // and what the app named is what there is to fall back on.
    _ground = [(EHEdgeColorOfPage(page) ?: _declaredGround) retain];
}

- (void)releaseGround {
    [_ground release]; _ground = nil;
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

// WebKit1 lays a page out synchronously whenever the view drawing it changes
// size, so dragging a window edge costs a full reflow per mouse move, which is
// what makes a live resize crawl. A page view holds the size it has for the
// length of the drag and takes the size it was last asked for once the drag is
// over: the window's edges still follow the mouse, the page inside them stays
// as it was, and the whole gesture costs one reflow.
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

- (void)setFrozen:(BOOL)frozen {
    if (_frozen == frozen) return;
    NSView *parent = [self superview];
    BOOL parentPaintsGround = [parent isKindOfClass:[EHFullFrameView class]];
    if (frozen) {
        // Before the flag, while the page is still the size the window is.
        if (parentPaintsGround) [(EHFullFrameView *)parent holdGroundOfPage:self];
        _frozen = YES;
        _frameWhenFrozen = [self frame];
        _parentSizeWhenFrozen = parent ? [parent bounds].size : [self frame].size;
        return;
    }
    _frozen = NO;
    if (parentPaintsGround) [(EHFullFrameView *)parent releaseGround];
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

// Every page in a window: the window's own, and any view hosted inside it.
static void EHSetPagesFrozen(NSView *view, BOOL frozen) {
    if ([view isKindOfClass:[EHPageView class]]) [(EHPageView *)view setFrozen:frozen];
    for (NSView *child in [view subviews]) EHSetPagesFrozen(child, frozen);
}

// EH_LIVE_RESIZE=1 lays the page out on every step of a drag instead, which is
// how Electron on an OS whose engine can afford it behaves.
static BOOL EHReflowsDuringLiveResize(void) {
    const char *value = getenv("EH_LIVE_RESIZE");
    return value && *value && strcmp(value, "0") != 0;
}

#pragma mark - Window

@implementation EHWindow {
    BOOL _showWhenReady;
    BOOL _startsFullScreen;    // the app asked for fullscreen: true
    NSInteger _hostWindowId;   // non-zero when this is a view inside a window
    id _dragMonitor;           // watches for presses that should move the window
    BOOL _hidesTitleBar;       // page covers the title bar strip
    BOOL _hidesWindowButtons;  // the app draws its own close and minimise
    BOOL _insetWindowButtons;  // the buttons sit further in, as hiddenInset does
    NSView *_cornerClip;       // clips the page to the window's rounded top
}

- (id)initWithId:(NSInteger)windowId options:(NSDictionary *)options
     mainProcess:(id<EHMainProcess>)mainProcess engine:(id<EHEngine>)engine {
    if (!(self = [super init])) return nil;
    _windowId = windowId;
    _mainProcess = mainProcess;

    CGFloat width = [options[@"width"] doubleValue] ?: 800;
    CGFloat height = [options[@"height"] doubleValue] ?: 600;

    // An app asks for a hidden title bar either by naming a style or by asking
    // for no frame at all. Both keep a real titled window here — that is what
    // draws the rounded corners, the shadow and the window buttons — and the
    // page is laid over the whole of it, including the title bar strip.
    NSString *titleBarStyle = [options[@"titleBarStyle"] isKindOfClass:[NSString class]]
        ? options[@"titleBarStyle"] : nil;
    BOOL wantsFrame = options[@"frame"] ? [options[@"frame"] boolValue] : YES;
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
    _hostWindowId = options[@"hostedInWindowId"] ?
        [options[@"hostedInWindowId"] integerValue] : 0;
    if (!_hostWindowId) {
        _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, width, height)
                                              styleMask:style
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
        [_window setDelegate:self];
        [_window setReleasedWhenClosed:NO];
        [_window center];
        [self setFullScreenable:YES];
    }

    EHViewConfiguration *configuration = [[[EHViewConfiguration alloc] init] autorelease];
    [configuration setViewId:windowId];
    [configuration setFrame:NSMakeRect(0, 0, width, height)];
    [configuration setWebPreferences:options[@"webPreferences"]];
    [configuration setReportsDragRegions:_hidesTitleBar];
    [configuration setDelegate:self];
    // Every request the page makes carries the user agent an Electron build of
    // this app would have sent, rather than the engine's own, which names
    // Safari. Servers do read it. An app that sets its own through
    // webContents.setUserAgent replaces this afterwards.
    const char *defaultUserAgent = getenv("EH_DEFAULT_UA");
    if (defaultUserAgent && *defaultUserAgent)
        [configuration setUserAgent:[NSString stringWithUTF8String:defaultUserAgent]];
    _page = [[engine createViewWithConfiguration:configuration] retain];
    NSView *pageView = [_page view];
    [pageView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [(WebView *)pageView setResourceLoadDelegate:self];   // until Task 8 of the stage-1 plan
    if ((getenv("EH_DASHBOARD_REGIONS") || _hidesTitleBar) &&
        [pageView respondsToSelector:@selector(_setDashboardBehavior:to:)]) {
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
        EHWindow *host = [(EHApp *)[NSApp delegate] windowWithId:_hostWindowId];
        [[[host window] contentView] addSubview:pageView];
    }

    [self applyOptions:options];
    return self;
}

- (void)dealloc {
    [self teardown];
    [_page release]; [_window release];

    [super dealloc];
}

// Closes the page and cuts every path back into this object.
- (void)teardown {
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
    if (![[NSScanner scannerWithString:hex] scanHexInt:&packed]) return nil;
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
    if (options[@"title"]) [_window setTitle:options[@"title"]];
    if (options[@"show"]) _showWhenReady = [options[@"show"] boolValue];
    else _showWhenReady = YES;
    if (options[@"alwaysOnTop"] && [options[@"alwaysOnTop"] boolValue])
        [_window setLevel:NSFloatingWindowLevel];
    // Electron's backgroundColor paints the window behind the page. It shows
    // wherever the page does not: during load, and in the corners of apps that
    // round their own root element expecting a frameless window.
    NSColor *background = [EHWindow colorFromCSS:options[@"backgroundColor"]];
    if (background) [self setDeclaredBackgroundColor:background];
    NSNumber *minWidth = options[@"minWidth"], *minHeight = options[@"minHeight"];
    if (minWidth || minHeight)
        [_window setContentMinSize:NSMakeSize([minWidth doubleValue], [minHeight doubleValue])];
    if (options[@"fullscreenable"])
        [self setFullScreenable:[options[@"fullscreenable"] boolValue]];
    if (options[@"fullscreen"]) _startsFullScreen = [options[@"fullscreen"] boolValue];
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
- (void)viewDidStartLoading:(id<EHEngineView>)view {
    [_mainProcess emit:@"window.didStartLoading" payload:@{@"windowId": @(_windowId)}];
}

- (void)view:(id<EHEngineView>)view didCommitURL:(NSString *)url {
    [_mainProcess emit:@"window.didNavigate" payload:@{@"windowId": @(_windowId), @"url": url}];
}

- (void)view:(id<EHEngineView>)view didNavigateInPageToURL:(NSString *)url {
    [_mainProcess emit:@"window.didNavigateInPage" payload:@{@"windowId": @(_windowId), @"url": url}];
}

- (void)view:(id<EHEngineView>)view willRedirectToURL:(NSString *)url {
    [_mainProcess emit:@"window.willRedirect" payload:@{@"windowId": @(_windowId), @"url": url}];
}

- (void)view:(id<EHEngineView>)view didFinishLoadOfURL:(NSString *)url {
    [_mainProcess emit:@"window.didFinishLoad" payload:@{
        @"windowId": @(_windowId), @"loadId": @(_loadId), @"url": url}];
    // EH_FORCE_SHOW reveals windows the app created hidden and never showed,
    // which is how a stalled startup handshake is diagnosed.
    BOOL forceShow = getenv("EH_FORCE_SHOW") != NULL;
    if ((_showWhenReady || forceShow) && ![_window isVisible]) [self showWindow];
}

- (void)view:(id<EHEngineView>)view didFailLoadOfURL:(NSString *)url error:(NSError *)error {
    [_mainProcess emit:@"window.didFailLoad" payload:@{
        @"windowId": @(_windowId),
        @"loadId": @(_loadId),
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
    }
    if (getenv("EH_DEBUG"))
        NSLog(@"[host] MIME policy: %@ canShow=%d attachment=%d",
              [response MIMEType], (int)canShow, (int)attachment);
    decision(attachment || !canShow ? EHPolicyDownload : EHPolicyAllow);
}

// window.open and target=_blank. Electron apps route these to the browser; with
// no window-open handler implemented, opening externally is the useful default.
- (id<EHEngineView>)view:(id<EHEngineView>)view openRequested:(EHOpenRequest *)request {
    [[self retain] autorelease];
    NSString *url = [request url];
    if (![request viaLink]) {
        // The app decides: it may want its own window, or the browser.
        id decision = [_mainProcess callSync:@"window.openRequest" payload:@{
            @"windowId": @(_windowId), @"url": url} timeout:5.0];
        NSString *action = [decision isKindOfClass:[NSDictionary class]] ? decision[@"action"] : nil;
        if ([action isEqualToString:@"deny"]) return nil;
    }
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:url]];
    return nil;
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
    decision:(void (^)(BOOL allow))decision { decision(NO); }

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

#pragma mark - Window lifecycle

- (void)showWindow {
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    // A window can only be sent full screen once it is on screen.
    if (_startsFullScreen && ([_window styleMask] & NSFullScreenWindowMask) == 0)
        [_window toggleFullScreen:nil];
}

- (BOOL)windowShouldClose:(id)sender {
    [_mainProcess emit:@"window.close" payload:@{@"windowId": @(_windowId)}];
    return YES;
}

- (void)windowWillClose:(NSNotification *)notification {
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
             @"y": @(screenHeight - NSMaxY(frame))};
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

#pragma mark - resource loading

// WebKit asks about every resource the page loads, which is where the app's
// webRequest listeners get their say. The app side is only consulted when it
// has a listener whose filter matches, so pages with no listeners load at full
// speed.

- (BOOL)hidesTitleBar { return _hidesTitleBar; }

// A cancelled request is pointed at an empty document rather than dropped.
// Returning nil does stop the load, but the frame goes on waiting for a
// resource that never reports back, so the page never finishes loading.
- (NSURLRequest *)cancelledRequest {
    return [NSURLRequest requestWithURL:[NSURL URLWithString:@"data:text/plain,"]];
}

// A request's kind, named the way webRequest names it.
- (NSString *)resourceTypeForRequest:(NSURLRequest *)request dataSource:(WebDataSource *)source {
    if (source && [[source request] isEqual:request]) return @"mainFrame";
    NSString *accept = [request valueForHTTPHeaderField:@"Accept"] ?: @"";
    if ([accept rangeOfString:@"text/css"].location != NSNotFound) return @"stylesheet";
    if ([accept rangeOfString:@"image/"].location != NSNotFound) return @"image";
    NSString *path = [[[request URL] path] pathExtension];
    if ([path isEqualToString:@"js"]) return @"script";
    if ([path isEqualToString:@"css"]) return @"stylesheet";
    if ([@[@"png", @"jpg", @"jpeg", @"gif", @"svg", @"webp", @"ico"] containsObject:path])
        return @"image";
    if ([@[@"woff", @"woff2", @"ttf", @"otf"] containsObject:path]) return @"font";
    return @"xhr";
}

- (NSDictionary *)describeRequest:(NSURLRequest *)request
                       dataSource:(WebDataSource *)source
                       identifier:(id)identifier {
    return @{
        @"windowId": @(_windowId),
        @"requestId": [NSString stringWithFormat:@"%lu", (unsigned long)[identifier hash]],
        @"url": [[request URL] absoluteString] ?: @"",
        @"method": [request HTTPMethod] ?: @"GET",
        @"resourceType": [self resourceTypeForRequest:request dataSource:source],
        @"requestHeaders": [request allHTTPHeaderFields] ?: @{},
    };
}

// A command that callSync: runs can close the window, or stop or replace the page's load. WebKit still goes on with the
// request it is given, for a page that has gone; so the answer must then be nil.
- (BOOL)hasLost:(WebDataSource *)source wasProvisional:(BOOL)provisional {
    return [_page closed] || (provisional && [[source webFrame] provisionalDataSource] != source);
}

- (NSURLRequest *)webView:(WebView *)sender
                 resource:(id)identifier
          willSendRequest:(NSURLRequest *)request
         redirectResponse:(NSURLResponse *)redirectResponse
           fromDataSource:(WebDataSource *)source {
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- once such a command has ended a redirected load, self and identifier
    //           were seen freed here
    [[self retain] autorelease];
    [[identifier retain] autorelease];
    [[source retain] autorelease];
    BOOL provisional = [[source webFrame] provisionalDataSource] == source;
    EHApp *app = (EHApp *)[NSApp delegate];
    NSString *url = [[request URL] absoluteString] ?: @"";

    if ([app hasWebRequestListenerFor:@"beforeRequest" url:url]) {
        NSDictionary *reply = [app askWebRequest:@"beforeRequest"
                                         details:[self describeRequest:request
                                                            dataSource:source
                                                            identifier:identifier]];
        if ([self hasLost:source wasProvisional:provisional]) return nil;
        if ([reply[@"cancel"] boolValue]) return [self cancelledRequest];
        NSString *redirect = reply[@"redirectURL"];
        if ([redirect length] && ![redirect isEqualToString:url]) {
            NSMutableURLRequest *moved = [[request mutableCopy] autorelease];
            [moved setURL:[NSURL URLWithString:redirect]];
            request = moved;
            url = redirect;
        }
    }

    if ([app hasWebRequestListenerFor:@"beforeSendHeaders" url:url]) {
        NSDictionary *reply = [app askWebRequest:@"beforeSendHeaders"
                                         details:[self describeRequest:request
                                                            dataSource:source
                                                            identifier:identifier]];
        if ([self hasLost:source wasProvisional:provisional]) return nil;
        if ([reply[@"cancel"] boolValue]) return [self cancelledRequest];
        NSDictionary *headers = reply[@"requestHeaders"];
        if ([headers isKindOfClass:[NSDictionary class]]) {
            NSMutableURLRequest *rewritten = [[request mutableCopy] autorelease];
            for (NSString *name in [request allHTTPHeaderFields])
                if (!headers[name]) [rewritten setValue:nil forHTTPHeaderField:name];
            for (NSString *name in headers)
                [rewritten setValue:[headers[name] description] forHTTPHeaderField:name];
            request = rewritten;
        }
    }

    [app noteWebRequest:@"sendHeaders"
                details:[self describeRequest:request dataSource:source identifier:identifier]];
    return request;
}

- (void)webView:(WebView *)sender
       resource:(id)identifier
didReceiveResponse:(NSURLResponse *)response
 fromDataSource:(WebDataSource *)source {
    EHApp *app = (EHApp *)[NSApp delegate];
    NSString *url = [[response URL] absoluteString] ?: @"";
    if (![app hasWebRequestListenerFor:@"headersReceived" url:url] &&
        ![app hasWebRequestListenerFor:@"responseStarted" url:url]) return;

    NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ?
        (NSHTTPURLResponse *)response : nil;
    NSMutableDictionary *details = [NSMutableDictionary dictionaryWithDictionary:@{
        @"windowId": @(_windowId),
        @"requestId": [NSString stringWithFormat:@"%lu", (unsigned long)[identifier hash]],
        @"url": url,
        @"statusCode": @(http ? [http statusCode] : 200),
        @"responseHeaders": http ? ([http allHeaderFields] ?: @{}) : @{},
        @"resourceType": [self resourceTypeForRequest:[source request] dataSource:source],
    }];
    if ([app hasWebRequestListenerFor:@"headersReceived" url:url])
        [app askWebRequest:@"headersReceived" details:details];
    [app noteWebRequest:@"responseStarted" details:details];
}

- (void)webView:(WebView *)sender
       resource:(id)identifier
didFinishLoadingFromDataSource:(WebDataSource *)source {
    [(EHApp *)[NSApp delegate] noteWebRequest:@"completed" details:@{
        @"windowId": @(_windowId),
        @"requestId": [NSString stringWithFormat:@"%lu", (unsigned long)[identifier hash]],
        @"url": [[[source request] URL] absoluteString] ?: @"",
    }];
}

- (void)webView:(WebView *)sender
       resource:(id)identifier
didFailLoadingWithError:(NSError *)error
 fromDataSource:(WebDataSource *)source {
    [(EHApp *)[NSApp delegate] noteWebRequest:@"errorOccurred" details:@{
        @"windowId": @(_windowId),
        @"requestId": [NSString stringWithFormat:@"%lu", (unsigned long)[identifier hash]],
        @"url": [[[source request] URL] absoluteString] ?: @"",
        @"error": [error localizedDescription] ?: @"net::ERR_FAILED",
    }];
}

#pragma mark - hidden title bar

// This OS has no full-size content view, so the page is put into the window's
// own content view, grown to span the whole window including the title bar
// strip. The window stays a titled one, so its rounded corners, its shadow and
// its resize border are all still the system's own; the buttons are lifted back
// above the page so they stay visible and clickable.
- (void)layerContentOverTitleBar {
    NSView *frameView = [[_window contentView] superview];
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

    if (getenv("EH_DEBUG"))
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
// able to answer webUtils.getPathForFile by name.
// done: called once the page knows them.
- (void)notePaths:(NSArray *)paths then:(void (^)(void))done {
    if (![paths count]) { done(); return; }
    NSMutableArray *entries = [NSMutableArray array];
    for (NSString *path in paths) {
        NSDictionary *attributes = [[NSFileManager defaultManager]
            attributesOfItemAtPath:path error:NULL];
        [entries addObject:@{
            @"path": path,
            @"name": [path lastPathComponent],
            @"size": attributes[NSFileSize] ?: @0,
        }];
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:entries options:0 error:NULL];
    NSString *encoded = [[[NSString alloc] initWithData:json
                                               encoding:NSUTF8StringEncoding] autorelease];
    [_page evaluate:[NSString stringWithFormat:
        @"if(window.__electronNoteFilePaths)window.__electronNoteFilePaths(%@)", encoded]
            inFrame:nil world:EHWorldPreload completion:^(EHIPCPayload *result, NSError *error) { done(); }];
}

- (void)view:(id<EHEngineView>)view filesEntering:(NSArray *)paths {
    [[self retain] autorelease];
    [self notePaths:paths then:^{ }];
}

- (void)view:(id<EHEngineView>)view chooseFiles:(NSDictionary *)options decision:(void (^)(NSArray *paths))decision {
    [[self retain] autorelease];
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:[options[@"multiple"] boolValue]];
    if ([panel runModal] != NSFileHandlingPanelOKButton) { decision(nil); return; }
    NSMutableArray *paths = [NSMutableArray array];
    for (NSURL *url in [panel URLs]) [paths addObject:[url path]];
    [self notePaths:paths then:^{ decision(paths); }];
}

// Whether a press at this point in the window should move the window rather
// than reach the page.
- (BOOL)pointDragsWindow:(NSPoint)windowPoint {
    // The window's own buttons sit above the page and inside what the page
    // calls its title bar. A press that lands on one of them belongs to the
    // button, not to the window drag.
    NSView *windowFrame = [[_window contentView] superview];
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
