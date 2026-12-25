// WebKit1's one session: every partition, and every view, shares its cookies, cache, credentials and schemes.
#import "EHEngine.h"

@interface EHWebKit1DataStore : NSObject <EHEngineDataStore>
- (id)initWithEngine:(id<EHEngine>)engine;   // which owns this store, and so is not retained
@end
