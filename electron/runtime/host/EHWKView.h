// One page, in a container that stays the same while the WKWebView inside it is replaced.
#import "EHEngine.h"
#import "EHWKEngine.h"

@interface EHWKView : NSObject <EHEngineView>
- (id)initWithConfiguration:(EHViewConfiguration *)configuration setup:(EHWKSetup *)setup store:(EHWKStore *)store;
@end
