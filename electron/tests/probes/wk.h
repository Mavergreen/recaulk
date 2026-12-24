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

@interface NSObject (WKProbe)
// WKWebViewConfiguration.h
- (id)userContentController;
// WKUserContentController.h
- (void)addScriptMessageHandler:(id)handler name:(NSString *)name;
- (void)removeScriptMessageHandlerForName:(NSString *)name;
// WKScriptMessage.h
- (id)body;
- (id)frameInfo;
// WKFrameInfo.h
- (BOOL)isMainFrame;
- (id)securityOrigin;
// WKWebView.h
- (instancetype)initWithFrame:(NSRect)frame configuration:(id)configuration;
- (id)loadRequest:(NSURLRequest *)request;
// WKWebViewPrivate.h
- (pid_t)_webProcessIdentifier;
- (void)_close;
@end
