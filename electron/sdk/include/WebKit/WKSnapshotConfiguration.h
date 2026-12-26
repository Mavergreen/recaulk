#import <Foundation/Foundation.h>

#pragma clang assume_nonnull begin
@interface WKSnapshotConfiguration : NSObject <NSCopying>
@property (nonatomic) CGRect rect;
@property (nullable, nonatomic, copy) NSNumber *snapshotWidth;
@property (nonatomic) BOOL afterScreenUpdates;
@end
#pragma clang assume_nonnull end
