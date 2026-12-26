// Serves the custom URL schemes an app registers with EHWebKit1DataStore, by handing each request to the engine's
// delegate and returning what the app's handler produces.
#import <Foundation/Foundation.h>

@protocol EHEngine;

@interface EHProtocol : NSURLProtocol
// Schemes the app has registered; requests for anything else are left alone.
+ (void)registerScheme:(NSString *)scheme;
+ (void)unregisterScheme:(NSString *)scheme;
+ (BOOL)handlesScheme:(NSString *)scheme;
// Whose delegate is told of each request. Retained, because requests arrive on threads of their own.
+ (void)setEngine:(id<EHEngine>)engine;
// Called when the app has produced a response for a pending request.
+ (void)completeRequest:(NSNumber *)requestId with:(NSDictionary *)response;
@end
