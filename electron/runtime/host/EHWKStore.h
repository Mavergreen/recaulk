// One partition's store. Its downloads are Task 11's: until then there are none.
#import "EHEngine.h"
#import "EHWKSchemes.h"

@class EHWKEngine;

@interface EHWKStore : NSObject <EHEngineDataStore>
+ (EHWKStore *)storeWithNative:(WKWebsiteDataStore *)native;
@property (readonly) WKWebsiteDataStore *native;
@property (assign) EHWKEngine *engine;     // nil once that has gone
@property (readonly) EHWKSchemes *schemes;
@end
