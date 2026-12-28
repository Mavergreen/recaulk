#import <Foundation/Foundation.h>

@class WKWebView;
@protocol WKURLSchemeTask;

#pragma clang assume_nonnull begin
@protocol WKURLSchemeHandler <NSObject>
- (void)webView:(WKWebView *)webView startURLSchemeTask:(id <WKURLSchemeTask>)urlSchemeTask;
- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id <WKURLSchemeTask>)urlSchemeTask;
@end
#pragma clang assume_nonnull end
