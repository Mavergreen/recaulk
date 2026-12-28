#import <Foundation/Foundation.h>

@class WKScriptMessage, WKUserContentController;

#pragma clang assume_nonnull begin
@protocol WKScriptMessageHandler <NSObject>
@required
- (void)userContentController:(WKUserContentController *)userContentController didReceiveScriptMessage:(WKScriptMessage *)message;
@end
#pragma clang assume_nonnull end
