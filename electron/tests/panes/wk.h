// spec: host.m, probes.m -- the WebKit selectors the pane probes send, declared for the 10.9 SDK, which has no WKWebView.
//       WebKit's classes are looked up at run time. Each comment names the WebKit header, read at 9625.2.8.11.9.3.
#import <Cocoa/Cocoa.h>

@interface NSObject (WKPaneProbe)
// WKWebViewConfiguration.h
- (id)userContentController;
- (void)setWebsiteDataStore:(id)store;
// WKWebsiteDataStore.h
+ (id)nonPersistentDataStore;
// WKContentWorld.h
+ (id)worldWithName:(NSString *)name;
+ (id)pageWorld;
// WKUserScript.h
- (instancetype)initWithSource:(NSString *)source injectionTime:(NSInteger)time forMainFrameOnly:(BOOL)mainOnly
                inContentWorld:(id)world;
// WKUserContentController.h
- (void)addUserScript:(id)script;
- (void)addScriptMessageHandler:(id)handler contentWorld:(id)world name:(NSString *)name;
- (void)removeScriptMessageHandlerForName:(NSString *)name contentWorld:(id)world;
// WKScriptMessage.h
- (id)body;
- (id)webView;
// WKWebView.h
- (instancetype)initWithFrame:(NSRect)frame configuration:(id)configuration;
- (id)loadRequest:(NSURLRequest *)request;
- (id)loadSimulatedRequest:(NSURLRequest *)request responseHTMLString:(NSString *)html;
- (void)setUIDelegate:(id)delegate;
- (void)setNavigationDelegate:(id)delegate;
- (void)evaluateJavaScript:(NSString *)script inFrame:(id)frame inContentWorld:(id)world
         completionHandler:(void (^)(id result, NSError *error))handler;
- (void)takeSnapshotWithConfiguration:(id)configuration completionHandler:(void (^)(NSImage *image, NSError *error))handler;
// WKWebViewPrivate.h
- (pid_t)_webProcessIdentifier;
- (void)_close;
// WKProcessPoolPrivate.h
+ (void)_setLinkedOnOrAfterEverything;
- (NSSet *)_prewarmedProcessIdentifiersForTesting;
- (NSUInteger)_processCacheSize;
// WKWebViewConfiguration.h
- (id)processPool;
- (id)configuration;
@end
