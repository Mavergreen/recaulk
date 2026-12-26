#import "EHWKEngine.h"
#import "EHWKDataStore.h"
#import "EHWKStore.h"
#import "EHWKView.h"

@implementation EHWKEngine {
    EHWKStore *_defaultStore;
    NSMutableDictionary *_inMemory;   // a partition's name, as the app wrote it -> its store, until the app ends
}
@synthesize delegate = _delegate, setup = _setup;

+ (EHWKEngine *)engineWithStore:(WKWebsiteDataStore *)native {
    EHWKEngine *engine = [[[self alloc] init] autorelease];
    engine->_defaultStore = [[EHWKStore storeWithNative:native] retain];
    [engine->_defaultStore setEngine:engine];
    engine->_inMemory = [[NSMutableDictionary alloc] init];
    return engine;
}

+ (EHWKEngine *)engineWithBundleIdentifier:(NSString *)bundleId scripts:(NSString *)directory error:(NSError **)error {
    NSUUID *identifier = EHStoreIdentifier(bundleId, @"");
    if (!identifier) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSKeyValueValidationError
            userInfo:@{NSLocalizedDescriptionKey: @"an app without a bundle identifier has no store"}];
        return nil;
    }
    EHWKEngine *engine = [self engineWithStore:[WKWebsiteDataStore dataStoreForIdentifier:identifier]];
    return [engine readScripts:directory error:error] ? engine : nil;
}

+ (EHWKEngine *)engineForTests { return [self engineWithStore:[WKWebsiteDataStore nonPersistentDataStore]]; }

- (NSArray *)stores { return [[_inMemory allValues] arrayByAddingObject:_defaultStore]; }

- (void)dealloc {
    for (EHWKStore *store in [self stores]) [store setEngine:nil];
    [_defaultStore release]; [_inMemory release]; [_setup release];
    [super dealloc];
}

- (BOOL)readScripts:(NSString *)directory error:(NSError **)error {
    EHWKSetup *setup = [[EHWKSetup alloc] initWithDirectory:directory error:error];
    if (!setup) return NO;
    [_setup release];
    _setup = setup;
    return YES;
}

// No child of window.open yet: that is Task 11's, and nil is what a page is given when there is none.
- (id<EHEngineView>)createViewWithConfiguration:(EHViewConfiguration *)configuration {
    if ([configuration openRequest] || !_setup) return nil;
    id<EHEngineDataStore> store = [configuration dataStore] ?: _defaultStore;
    if (![(id)store isKindOfClass:[EHWKStore class]]) return nil;
    return [[[EHWKView alloc] initWithConfiguration:configuration setup:_setup store:(EHWKStore *)store] autorelease];
}

- (id<EHEngineDataStore>)dataStoreForPartition:(NSString *)partition {
    NSString *form = nil;
    if (EHPartitionForm(partition, &form) == EHPartitionStored)
        return [form length] ? nil : _defaultStore;   // Task 16: whether two apps' stored partitions stay apart isn't measured
    EHWKStore *store = _inMemory[partition];
    if (store) return store;
    store = [EHWKStore storeWithNative:[WKWebsiteDataStore nonPersistentDataStore]];
    [store setEngine:self];
    return _inMemory[partition] = store;
}

- (void)completeSchemeRequest:(NSNumber *)requestId with:(NSDictionary *)response {
    for (EHWKStore *store in [self stores]) [[store schemes] complete:requestId with:response];
}
@end
