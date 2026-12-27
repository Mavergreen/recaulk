// Application delegate: owns the main process, the window table, and the
// dispatch table mapping Electron main-process calls onto AppKit.
#import <Cocoa/Cocoa.h>
#import "EHAcceptor.h"
#import "EHEngine.h"
#import "EHMainProcess.h"

@class EHWindow;

@interface EHApp : NSObject <NSApplicationDelegate, EHMainProcessDelegate, EHEngineDelegate,
                            EHEngineDownloadDelegate, NSUserNotificationCenterDelegate>
// Whoever makes it sets this object as its delegate, and starts it after setting it here.
@property (retain) id<EHMainProcess> mainProcess;
// What says whether the app may create or use something. nil: it may not, whatever it is.
@property (retain) id<EHAcceptor> acceptor;
@property (copy) NSString *resourcePath;            // the payload's parent
@property (copy) NSString *rendererRuntimeSource;
@property (copy) NSString *userAgent;               // every page's, unless the app sets another
@property (retain) NSMenu *dockMenu;
- (EHWindow *)windowWithId:(NSInteger)windowId;
// Closes the window and its page, and forgets both.
- (void)closeWindow:(EHWindow *)window;
// Whether the page of WINDOW may have the window that it asks for, by what the app answered to window.openRequest.
- (BOOL)window:(EHWindow *)window mayOpen:(EHOpenRequest *)request answer:(id)answer;
// The page that is drawn in this very view; nil if none is.
- (id<EHEngineView>)pageInView:(NSView *)view;

// webRequest support, for each window to consult about its page's requests.
// partition: that of the session whose page it is; nil or "" is the default one
- (BOOL)hasWebRequestListenerFor:(NSString *)stage url:(NSString *)url partition:(NSString *)partition;
- (NSDictionary *)askWebRequest:(NSString *)stage details:(NSDictionary *)details;
- (void)noteWebRequest:(NSString *)stage details:(NSDictionary *)details;

@end
