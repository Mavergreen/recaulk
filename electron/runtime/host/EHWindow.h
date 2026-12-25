// A BrowserWindow: an NSWindow hosting one page, whose events it reports to the app's main process.
#import "EHEngine.h"
#import "WebKitLegacy.h"

@protocol EHMainProcess;

// The view EHWebKit1View puts a page in. Here until Task 8 of the stage-1 plan, because EHWindow freezes it.
@interface EHPageView : WebView
- (void)setFrozen:(BOOL)frozen;
@end

@interface EHWindow : NSObject <NSWindowDelegate, EHEngineViewDelegate>
@property (readonly) NSInteger windowId;
@property (readonly) NSWindow *window;
@property (readonly) id<EHEngineView> page;
@property (assign) id<EHMainProcess> mainProcess;

- (id)initWithId:(NSInteger)windowId options:(NSDictionary *)options
     mainProcess:(id<EHMainProcess>)mainProcess engine:(id<EHEngine>)engine;
// Whether the page covers the title bar strip.
- (BOOL)hidesTitleBar;
// Stops the page and cuts every path back into this window.
- (void)teardown;
// Identifies the load in progress, so the app can tell which one an event is
// about when several follow each other closely.
@property (assign) NSInteger loadId;
- (void)applyOptions:(NSDictionary *)options;
// Electron's backgroundColor: what the app says is behind its page.
- (void)setDeclaredBackgroundColor:(NSColor *)color;
// Whether AppKit will let this window enter full screen.
- (void)setFullScreenable:(BOOL)fullScreenable;
- (BOOL)isFullScreenable;
@end
