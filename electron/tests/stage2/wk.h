// spec: host.m, facts.m, p1.m, p5.m, p6.m -- the WebKit selectors these send, declared for the 10.9 SDK, which has no WKWebView. WebKit's
//       classes are looked up at run time. Each comment names the WebKit header, read at 9625.2.8.11.9.3; all are public but _close and
//       _webProcessIdentifier, which the engine never sends: it tells F1 and F2 whether a page got another web process.
#import <Cocoa/Cocoa.h>

// WKSecurityOrigin.h, as a static type only: Foundation has other -protocol and -port.
@interface WKSecurityOrigin : NSObject
- (NSString *)protocol;
- (NSString *)host;
- (NSInteger)port;
@end

// WKURLSchemeTask.h, a protocol, as a static type only: -request is declared elsewhere with other types.
@interface Stage2SchemeTask : NSObject
- (NSURLRequest *)request;
- (void)didReceiveResponse:(NSURLResponse *)response;
- (void)didReceiveData:(NSData *)data;
- (void)didFinish;
@end

// WKDownload.h, as a static type only: -setDelegate: is declared elsewhere with other types.
@interface Stage2Download : NSObject
- (void)setDelegate:(id)delegate;
- (NSProgress *)progress;
@end

@interface NSObject (WKStage2)
// WKWebViewConfiguration.h
- (id)userContentController;
- (void)setUserContentController:(id)controller;
- (void)setWebsiteDataStore:(id)store;
- (void)setURLSchemeHandler:(id)handler forURLScheme:(NSString *)scheme;
- (id)preferences;
// WKPreferences.h
- (void)setJavaScriptCanOpenWindowsAutomatically:(BOOL)can;
- (void)setElementFullscreenEnabled:(BOOL)enabled;
// WKWebsiteDataStore.h
+ (id)nonPersistentDataStore;
+ (id)dataStoreForIdentifier:(NSUUID *)identifier;
+ (NSSet *)allWebsiteDataTypes;
- (void)removeDataOfTypes:(NSSet *)types modifiedSince:(NSDate *)date completionHandler:(void (^)(void))handler;
// WKContentWorld.h
+ (id)worldWithName:(NSString *)name;
+ (id)pageWorld;
// WKUserScript.h; injectionTime 0 is WKUserScriptInjectionTimeAtDocumentStart
- (instancetype)initWithSource:(NSString *)source injectionTime:(NSInteger)time forMainFrameOnly:(BOOL)mainOnly inContentWorld:(id)world;
// WKUserContentController.h
- (void)addUserScript:(id)script;
- (void)addScriptMessageHandler:(id)handler contentWorld:(id)world name:(NSString *)name;
- (void)addScriptMessageHandlerWithReply:(id)handler contentWorld:(id)world name:(NSString *)name;
// WKScriptMessage.h
- (id)body;
- (id)frameInfo;
// WKFrameInfo.h
- (BOOL)isMainFrame;
- (id)securityOrigin;
// WKWebView.h
- (instancetype)initWithFrame:(NSRect)frame configuration:(id)configuration;
- (id)loadRequest:(NSURLRequest *)request;
- (id)loadFileURL:(NSURL *)url allowingReadAccessToURL:(NSURL *)readable;
- (id)reload;
- (id)goBack;
- (void)setUIDelegate:(id)delegate;
- (void)setNavigationDelegate:(id)delegate;
- (void)evaluateJavaScript:(NSString *)script inFrame:(id)frame inContentWorld:(id)world completionHandler:(void (^)(id result, NSError *error))handler __attribute__((nonnull(3)));
- (void)callAsyncJavaScript:(NSString *)body arguments:(NSDictionary *)arguments inFrame:(id)frame inContentWorld:(id)world
          completionHandler:(void (^)(id result, NSError *error))handler __attribute__((nonnull(4)));
- (void)takeSnapshotWithConfiguration:(id)configuration completionHandler:(void (^)(NSImage *image, NSError *error))handler;
- (void)createPDFWithConfiguration:(id)configuration completionHandler:(void (^)(NSData *data, NSError *error))handler;
- (id)interactionState;
- (void)setInteractionState:(id)state;
- (id)backForwardList;
// WKBackForwardList.h
- (NSArray *)backList;
- (NSArray *)forwardList;
- (id)currentItem;
// WKWebViewPrivate.h
- (void)_close;
- (pid_t)_webProcessIdentifier;
@end
