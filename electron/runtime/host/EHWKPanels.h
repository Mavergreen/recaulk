// What a page asks for beside itself: a new window. And what is made of it on demand: a find, a picture, a PDF, a print.
#import "EHEngine.h"
#import "EHWKImports.h"

@class EHWKStore, EHWKView;

// WebKit's configuration for the child, which takes no other, is here only until openRequested: has returned
@interface EHWKOpenRequest : EHOpenRequest
@property (retain) WKWebViewConfiguration *configuration;
@property (retain) EHWKStore *store;                          // the opener's
@property (retain) EHWKView *made;                            // the child; one at most
@end

NSDictionary *EHWKFeatures(WKWindowFeatures *features);      // "x", "y", "width", "height", "menubar" and "resizable": those that were given

void EHWKFind(WKWebView *page, NSString *text, NSDictionary *options, void (^completion)(BOOL found));
// rect: from the top left, as Electron's. pixels: the colours that were drawn, in the colour space they were drawn in
void EHWKCapture(WKWebView *page, NSRect rect, BOOL afterUpdates, void (^completion)(NSBitmapImageRep *pixels));
void EHWKPrint(WKWebView *page, NSWindow *window, BOOL showsPanel, void (^completion)(BOOL printed));
