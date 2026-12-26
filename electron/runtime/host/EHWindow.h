// A BrowserWindow: an NSWindow hosting one page, whose events it reports to the app's main process.
#import "EHEngine.h"

@protocol EHMainProcess;

@interface EHWindow : NSObject <NSWindowDelegate, EHEngineViewDelegate>
@property (readonly) NSInteger windowId;
@property (readonly) NSWindow *window;
@property (readonly) id<EHEngineView> page;
@property (assign) id<EHMainProcess> mainProcess;

- (id)initWithId:(NSInteger)windowId options:(NSDictionary *)options
     mainProcess:(id<EHMainProcess>)mainProcess engine:(id<EHEngine>)engine;
// Whether the page covers the title bar strip.
- (BOOL)hidesTitleBar;
// Hides the window, also from a page that is still loading: only the app shows it again.
- (void)hideWindow;
// Stops the page and cuts every path back into this window.
- (void)teardown;
// Identifies the load in progress, so the app can tell which one an event is
// about when several follow each other closely.
@property (assign) NSInteger loadId;
- (void)applyOptions:(NSDictionary *)options;
// #rgb, #rrggbb or #aarrggbb; nil for anything else.
+ (NSColor *)colorFromCSS:(id)value;
// Electron's backgroundColor: what the app says is behind its page.
- (void)setDeclaredBackgroundColor:(NSColor *)color;
// Whether AppKit will let this window enter full screen.
- (void)setFullScreenable:(BOOL)fullScreenable;
- (BOOL)isFullScreenable;
@end
