// spec: probe.m -- the WebKit selectors wkprobe sends, declared for the 10.9 SDK, which has no WKWebView;
//       WebKit's classes are looked up at run time. Declare only what a mode sends, each with a comment naming
//       the WebKit header it comes from.
#import <Cocoa/Cocoa.h>

// WKSecurityOrigin.h, as a static type only: NSURL and Foundation have other -protocol and -port.
@interface WKSecurityOrigin : NSObject
- (NSString *)protocol;
- (NSString *)host;
- (NSInteger)port;
@end

// WKURLSchemeTask.h, a protocol, as a static type only: -request is declared elsewhere with other types.
@interface WKProbeSchemeTask : NSObject
- (NSURLRequest *)request;
- (void)didReceiveResponse:(NSURLResponse *)response;
- (void)didReceiveData:(NSData *)data;
- (void)didFinish;
@end

@interface NSObject (WKProbe)
// WKWebViewConfiguration.h
- (id)userContentController;
- (void)setURLSchemeHandler:(id)handler forURLScheme:(NSString *)scheme;
- (void)setWebsiteDataStore:(id)store;
// WKWebsiteDataStore.h
+ (id)nonPersistentDataStore;
+ (id)defaultDataStore;
+ (id)dataStoreForIdentifier:(NSUUID *)identifier;
// WKWebsiteDataStorePrivate.h
- (instancetype)_initWithConfiguration:(id)configuration;
// _WKWebsiteDataStoreConfiguration.h
- (instancetype)initWithDirectory:(NSURL *)directory;
// WKWebViewConfiguration.h
- (id)websiteDataStore;
- (id)preferences;
// WKPreferences.h
- (void)setJavaScriptCanOpenWindowsAutomatically:(BOOL)can;
// WKContentWorld.h
+ (id)worldWithName:(NSString *)name;
+ (id)pageWorld;
// WKUserScript.h; injectionTime is its WKUserScriptInjectionTime, an NSInteger
- (instancetype)initWithSource:(NSString *)source injectionTime:(NSInteger)time forMainFrameOnly:(BOOL)mainOnly
                inContentWorld:(id)world;
// WKUserContentController.h
- (void)addUserScript:(id)script;
- (void)addScriptMessageHandlerWithReply:(id)handler contentWorld:(id)world name:(NSString *)name;
- (void)removeScriptMessageHandlerForName:(NSString *)name contentWorld:(id)world;
- (void)addScriptMessageHandler:(id)handler name:(NSString *)name;
- (void)removeScriptMessageHandlerForName:(NSString *)name;
// WKScriptMessage.h
- (id)body;
- (id)frameInfo;
- (id)world;
// WKFrameInfo.h
- (BOOL)isMainFrame;
- (id)securityOrigin;
// WKWebView.h
- (instancetype)initWithFrame:(NSRect)frame configuration:(id)configuration;
- (id)loadRequest:(NSURLRequest *)request;
- (void)setUIDelegate:(id)delegate;
- (void)evaluateJavaScript:(NSString *)script completionHandler:(void (^)(id result, NSError *error))handler;
- (void)evaluateJavaScript:(NSString *)script inFrame:(id)frame inContentWorld:(id)world
         completionHandler:(void (^)(id result, NSError *error))handler;
// WKWebViewPrivate.h
- (pid_t)_webProcessIdentifier;
- (void)_close;
@end
