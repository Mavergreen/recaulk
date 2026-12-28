#import <Foundation/Foundation.h>

@class WKScriptMessage, WKUserContentController;

#pragma clang assume_nonnull begin
@protocol WKScriptMessageHandlerWithReply <NSObject>
- (void)userContentController:(WKUserContentController *)userContentController didReceiveScriptMessage:(WKScriptMessage *)message replyHandler:(void (^)(id _Nullable reply, NSString *_Nullable errorMessage))replyHandler;
@end
#pragma clang assume_nonnull end
