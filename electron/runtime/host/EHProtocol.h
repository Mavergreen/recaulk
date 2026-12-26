// Serves the custom URL schemes an app registers, by handing each request to
// the app's handler in the Node process and returning what it produces.
#import <Foundation/Foundation.h>

@protocol EHMainProcess;

@interface EHProtocol : NSURLProtocol
// Schemes the app has registered; requests for anything else are left alone.
+ (void)registerScheme:(NSString *)scheme;
+ (void)unregisterScheme:(NSString *)scheme;
+ (BOOL)handlesScheme:(NSString *)scheme;
+ (void)setMainProcess:(id<EHMainProcess>)mainProcess;
// Called when the Node side has produced a response for a pending request.
+ (void)completeRequest:(NSNumber *)requestId with:(NSDictionary *)response;
@end
