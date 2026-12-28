// Application delegate: owns the main process, the window table, and the
// dispatch table mapping Electron main-process calls onto AppKit.
#import <Cocoa/Cocoa.h>
#import "EHAcceptor.h"
#import "EHEngine.h"
#import "EHMainProcess.h"

// The build SDK declares NSApp as id. Both hosts start NSApplication
// before EHApp. Read the current application without creating one.
static inline NSApplication *EHCurrentApplication(void) {
    return NSApp;
}

@class EHWindow;

@interface EHApp : NSObject <NSApplicationDelegate, EHMainProcessDelegate, EHEngineDelegate,
                            EHEngineDownloadDelegate, NSUserNotificationCenterDelegate>
// Whoever makes it sets this object as its delegate, and starts it after setting it here.
@property (retain) id<EHMainProcess> mainProcess;
// What says whether the app may create or use something. nil: it may not, whatever it is.
@property (retain) id<EHAcceptor> acceptor;
@property BOOL createsChildren;                    // the selected engine can make a view for an open request
@property (copy) NSString *resourcePath;            // the payload's parent
// Both are WebKit1's, whose pages have no world for a preload: a script that comes before all others, and what each of the app's is
// made into. nil: the engine gets the app's as they are.
@property (copy) NSString *rendererRuntimeSource;
@property (copy) NSString *(^preloadForm)(NSString *script);
// Asked once, when the app's process is about to load the app's main script, if that process asks at all (bootstrap.js asksToStart).
// nil: it may. Anything else is why not, and ends the app. So does a process that ends before it has asked. snapshot: whether its
// Node says that it began from its startup snapshot.
@property (copy) NSString *(^willStart)(BOOL snapshot);
@property (copy) NSString *userAgent;               // every page's, unless the app sets another
@property (retain) NSMenu *dockMenu;
- (id)initWithEngine:(id<EHEngine>)engine;          // which makes every window's page
- (id)init __attribute__((unavailable("it needs an engine")));
+ (id)new __attribute__((unavailable("it needs an engine")));
- (EHWindow *)windowWithId:(NSInteger)windowId;
// Closes the window and its page, and forgets both.
- (void)closeWindow:(EHWindow *)window;
// The accepted child, if the engine supplied a configuration and the app allowed it.
- (id<EHEngineView>)window:(EHWindow *)window open:(EHOpenRequest *)request answer:(id)answer;
// A page called window.open, and the engine wasn't told whether it named the window. The app gets "" for it, as if it hadn't.
- (void)windowNameIsUnknown;
// The page that is drawn in this very view; nil if none is.
- (id<EHEngineView>)pageInView:(NSView *)view;

// webRequest support, for each window to consult about its page's requests.
// partition: that of the session whose page it is; nil or "" is the default one
- (BOOL)hasWebRequestListenerFor:(NSString *)stage url:(NSString *)url partition:(NSString *)partition;
- (NSDictionary *)askWebRequest:(NSString *)stage details:(NSDictionary *)details;
- (void)noteWebRequest:(NSString *)stage details:(NSDictionary *)details;

@end
