#import <Foundation/Foundation.h>

#pragma clang assume_nonnull begin
@interface WKFindConfiguration : NSObject <NSCopying>
@property (nonatomic) BOOL backwards;
@property (nonatomic) BOOL caseSensitive;
@property (nonatomic) BOOL wraps;
@end
#pragma clang assume_nonnull end
