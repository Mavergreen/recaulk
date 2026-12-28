// One partition's store.
#import "EHEngine.h"
#import "EHWKSchemes.h"

@class EHWKEngine;

@interface EHWKStore : NSObject <EHEngineDataStore>
+ (EHWKStore *)storeWithNative:(WKWebsiteDataStore *)native;
// Same website data and cookie command order, separate session handlers.
+ (EHWKStore *)storeSharingDataWith:(EHWKStore *)first;
@property (copy) NSString *name;           // the partition's, as the app wrote it; "" for the default one
@property (readonly) WKWebsiteDataStore *native;
@property (assign) EHWKEngine *engine;     // nil once that has gone
@property (readonly) EHWKSchemes *schemes;
@end
