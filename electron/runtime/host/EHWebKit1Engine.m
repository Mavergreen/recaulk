#import "EHWebKit1Engine.h"
#import "EHProtocol.h"
#import "EHWebKit1DataStore.h"
#import "EHWebKit1View.h"

@implementation EHWebKit1Engine {
    EHWebKit1DataStore *_dataStore;
}

@synthesize delegate = _delegate;

+ (id<EHEngine>)engine { return [[[self alloc] init] autorelease]; }

- (id)init {
    if ((self = [super init])) _dataStore = [[EHWebKit1DataStore alloc] initWithEngine:self];
    return self;
}

- (void)dealloc { [_dataStore release]; [super dealloc]; }

// WebKit1 makes no child for window.open: the page is answered nil, whatever the host says.
- (id<EHEngineView>)createViewWithConfiguration:(EHViewConfiguration *)configuration {
    if ([configuration openRequest]) return nil;
    return [[[EHWebKit1View alloc] initWithConfiguration:configuration] autorelease];
}

// WebKit1 keeps no partition apart, and has never refused a window that asks for one: all of them are this session.
- (id<EHEngineDataStore>)dataStoreForPartition:(NSString *)partition { return _dataStore; }

- (void)completeSchemeRequest:(NSNumber *)requestId with:(NSDictionary *)response {
    [EHProtocol completeRequest:requestId with:response];
}

@end
