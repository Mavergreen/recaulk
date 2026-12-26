#import <Foundation/Foundation.h>

// Foundation's own, from the 10.11 SDK on. Aqua WebKit's headers declare it for older ones, here too.
@protocol NSProgressReporting <NSObject>
@property (readonly) NSProgress *progress;
@end
