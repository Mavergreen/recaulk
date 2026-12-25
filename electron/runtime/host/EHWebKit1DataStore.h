// WebKit1's one session: every partition, and every view, shares its cookies, cache, credentials and schemes.
#import "EHWebKit1Download.h"

@interface EHWebKit1DataStore : NSObject <EHEngineDataStore>
- (id)initWithEngine:(id<EHEngine>)engine    // which owns this store, and so is not retained
         downloads:(EHWebKit1Downloads *)downloads;
@end
