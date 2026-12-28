#import <Foundation/Foundation.h>

@class WKContentWorld, WKFrameInfo;

#pragma clang assume_nonnull begin
@interface WKScriptMessage : NSObject
@property (nonatomic, readonly, copy) id body;
@property (nonatomic, readonly, copy) WKFrameInfo *frameInfo;
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly) WKContentWorld *world;
@end
#pragma clang assume_nonnull end
