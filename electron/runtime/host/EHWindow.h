// A BrowserWindow: an NSWindow hosting one page, whose events it reports to the app's main process.
#import "EHAcceptor.h"
#import "EHEngine.h"

@protocol EHMainProcess;

@interface EHWindow : NSObject <NSWindowDelegate, EHEngineViewDelegate>
@property (readonly) NSInteger windowId;
@property (readonly) NSWindow *window;
@property (readonly) id<EHEngineView> page;
@property (assign) id<EHMainProcess> mainProcess;

@property (readonly) NSString *partition;       // its session's; @"" for the default one

@property (retain) id<EHAccepted> accepted;     // what it was made from, for what its page opens

@property (copy) NSString *ownPreload;          // the text of its own preload script, as it was last read; nil before that

// preferences: EHAccepted's, for the page. nil if the engine can't keep their partition's session apart from the others, or can't
// make the page
- (id)initWithId:(NSInteger)windowId options:(NSDictionary *)options preferences:(NSDictionary *)preferences
       userAgent:(NSString *)userAgent mainProcess:(id<EHMainProcess>)mainProcess engine:(id<EHEngine>)engine;
- (id)initWithId:(NSInteger)windowId options:(NSDictionary *)options preferences:(NSDictionary *)preferences
       userAgent:(NSString *)userAgent mainProcess:(id<EHMainProcess>)mainProcess engine:(id<EHEngine>)engine
     openRequest:(EHOpenRequest *)request preloads:(NSArray *)preloads;
// Whether the page covers the title bar strip.
- (BOOL)hidesTitleBar;
// Shows the window, over other apps' too. From then on a load that ends doesn't: it may be minimized, or hidden with its app.
- (void)bringForward;
// Hides the window, also from a page that is still loading: only the app shows it again.
- (void)hideWindow;
// Closes the window once its page has been told that it is left, if the page lets it. The app has been asked already.
- (void)closeAfterPage;
// The app's answer to window.pagePreventsUnload or window.asksPermission; one that nobody waits for is ignored.
- (void)answer:(id)requestId with:(BOOL)yes;
// Stops the page, at once and without telling it, and cuts every path back into this window.
- (void)teardown;
- (void)applyOptions:(NSDictionary *)options;
// #rgb, #rrggbb or #aarrggbb; nil for anything else.
+ (NSColor *)colorFromCSS:(id)value;
// Electron's backgroundColor: what the app says is behind its page.
- (void)setDeclaredBackgroundColor:(NSColor *)color;
// Whether AppKit will let this window enter full screen.
- (void)setFullScreenable:(BOOL)fullScreenable;
- (BOOL)isFullScreenable;
// Initial snapshot of visibility, focus, minimized, maximized, and fullscreen state.
- (NSDictionary *)lifecycleState;
@end
