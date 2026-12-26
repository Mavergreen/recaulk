#import "EHWKEngine.h"
#import "EHWKDataStore.h"
#import "EHWKPanels.h"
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

- (id<EHEngineView>)createViewWithConfiguration:(EHViewConfiguration *)configuration {
    id<EHEngineDataStore> store = [configuration dataStore] ?: _defaultStore;
    if (!_setup || ![(id)store isKindOfClass:[EHWKStore class]]) return nil;
    EHWKOpenRequest *request = (EHWKOpenRequest *)[configuration openRequest];
    if (request && ![self mayMake:configuration for:request in:store]) return nil;
    EHWKView *view = [[[EHWKView alloc] initWithConfiguration:configuration setup:_setup store:(EHWKStore *)store] autorelease];
    [request setMade:view];
    return view;
}

- (BOOL)mayMake:(EHViewConfiguration *)configuration for:(EHWKOpenRequest *)request in:(id<EHEngineDataStore>)store {
    NSString *why = nil;
    if (![request isKindOfClass:[EHWKOpenRequest class]] || ![request configuration] || [request made]) why = @"it is asked for once, and at once";
    else if ([request store] != store) why = @"its data store isn't its opener's";
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- the child then stays in the document that it begins with, where no script of ours runs
    else if ([[configuration preloadScripts] count] && [[[request url] lowercaseString] hasPrefix:@"javascript:"])
        why = @"no preload would run at a javascript: address";
    if (why) NSLog(@"[host] view %ld: not made for window.open: %@", (long)[configuration viewId], why);
    return !why;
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
