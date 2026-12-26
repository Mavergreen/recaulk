#import <Foundation/Foundation.h>

#pragma clang assume_nonnull begin
@interface WKContentWorld : NSObject
@property (class, nonatomic, readonly) WKContentWorld *pageWorld;
+ (WKContentWorld *)worldWithName:(NSString *)name;
@end
#pragma clang assume_nonnull end
