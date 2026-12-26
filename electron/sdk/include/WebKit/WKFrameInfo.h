#import <Foundation/Foundation.h>

@class WKSecurityOrigin, WKWebView;

#pragma clang assume_nonnull begin
@interface WKFrameInfo : NSObject <NSCopying>
@property (nonatomic, readonly, getter=isMainFrame) BOOL mainFrame;
@property (nonatomic, readonly, copy) NSURLRequest *request;
@property (nonatomic, readonly) WKSecurityOrigin *securityOrigin;
@property (nonatomic, readonly, weak) WKWebView *webView;
@end
#pragma clang assume_nonnull end
