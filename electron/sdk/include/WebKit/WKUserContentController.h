#import <Foundation/Foundation.h>

@class WKContentWorld, WKUserScript;
@protocol WKScriptMessageHandler, WKScriptMessageHandlerWithReply;

#pragma clang assume_nonnull begin
@interface WKUserContentController : NSObject <NSSecureCoding>
- (void)addUserScript:(WKUserScript *)userScript;
- (void)removeAllUserScripts;
- (void)addScriptMessageHandler:(id <WKScriptMessageHandler>)scriptMessageHandler contentWorld:(WKContentWorld *)world name:(NSString *)name;
- (void)addScriptMessageHandlerWithReply:(id <WKScriptMessageHandlerWithReply>)scriptMessageHandlerWithReply contentWorld:(WKContentWorld *)contentWorld name:(NSString *)name;
- (void)removeScriptMessageHandlerForName:(NSString *)name contentWorld:(WKContentWorld *)contentWorld;
@end
#pragma clang assume_nonnull end
