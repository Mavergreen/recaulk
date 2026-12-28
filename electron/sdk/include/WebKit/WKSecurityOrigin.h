#import <Foundation/Foundation.h>

#pragma clang assume_nonnull begin
@interface WKSecurityOrigin : NSObject
@property (nonatomic, readonly, copy) NSString *protocol;
@property (nonatomic, readonly, copy) NSString *host;
@property (nonatomic, readonly) NSInteger port;
@end
#pragma clang assume_nonnull end
