// One partition's store.
#import "EHEngine.h"
#import "EHWKSchemes.h"

@class EHWKEngine;

@interface EHWKStore : NSObject <EHEngineDataStore>
+ (EHWKStore *)storeWithNative:(WKWebsiteDataStore *)native;
@property (readonly) WKWebsiteDataStore *native;
@property (assign) EHWKEngine *engine;     // nil once that has gone
@property (readonly) EHWKSchemes *schemes;
@end
