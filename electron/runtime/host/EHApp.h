// Application delegate: owns the main process, the window table, and the
// dispatch table mapping Electron main-process calls onto AppKit.
#import <Cocoa/Cocoa.h>
#import "EHEngine.h"
#import "EHMainProcess.h"

@class EHWindow;

@interface EHApp : NSObject <NSApplicationDelegate, EHMainProcessDelegate, EHEngineDelegate,
                            NSURLDownloadDelegate, NSUserNotificationCenterDelegate>
// Whoever makes it sets this object as its delegate, and starts it after setting it here.
@property (retain) id<EHMainProcess> mainProcess;
@property (copy) NSString *resourcePath;
@property (copy) NSString *rendererRuntimeSource;
@property (retain) NSMenu *dockMenu;
// Takes ownership of a download so it outlives the window that started it.
- (void)beginDownloadWithRequest:(NSURLRequest *)request;
- (EHWindow *)windowWithId:(NSInteger)windowId;
// The page that is drawn in this very view; nil if none is.
- (id<EHEngineView>)pageInView:(NSView *)view;

// webRequest support, for each window to consult about its page's requests.
- (BOOL)hasWebRequestListenerFor:(NSString *)stage url:(NSString *)url;
- (NSDictionary *)askWebRequest:(NSString *)stage details:(NSDictionary *)details;
- (void)noteWebRequest:(NSString *)stage details:(NSDictionary *)details;

@end
