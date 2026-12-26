#import "EHWebKit1Engine.h"
#import "EHWebKit1View.h"

@implementation EHWebKit1Engine

@synthesize delegate = _delegate;

+ (id<EHEngine>)engine { return [[[self alloc] init] autorelease]; }

// WebKit1 makes no child for window.open: the page is answered nil, whatever the host says.
- (id<EHEngineView>)createViewWithConfiguration:(EHViewConfiguration *)configuration {
    if ([configuration openRequest]) return nil;
    return [[[EHWebKit1View alloc] initWithConfiguration:configuration] autorelease];
}

// Until Task 8 of the stage-1 plan, EHApp keeps cookies, storage, downloads and schemes itself.
- (id<EHEngineDataStore>)dataStoreForPartition:(NSString *)partition { EH_NOT_YET(); }
- (void)completeSchemeRequest:(NSNumber *)requestId with:(NSDictionary *)response { EH_NOT_YET(); }

@end
