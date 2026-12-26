#import "EHWKEngine.h"
#import "EHWKDataStore.h"
#import "EHWKView.h"

@implementation EHWKStore
@synthesize native = _native;
+ (EHWKStore *)storeWithNative:(WKWebsiteDataStore *)native {
    EHWKStore *store = [[[self alloc] init] autorelease];
    store->_native = [native retain];
    return store;
}
- (void)dealloc { [_native release]; [super dealloc]; }

- (BOOL)registerScheme:(NSString *)scheme privileges:(NSSet *)privileges { return NO; }
- (void)unregisterScheme:(NSString *)scheme {}
- (BOOL)handlesScheme:(NSString *)scheme { return NO; }
- (void)cookiesMatching:(NSDictionary *)filter completion:(void (^)(NSArray *cookies))completion { completion(@[]); }
- (void)setCookie:(NSDictionary *)details completion:(void (^)(NSString *error))completion {
    completion(@"cookies are not available in this engine yet");
}
- (void)removeCookieNamed:(NSString *)name url:(NSString *)url completion:(void (^)(void))completion { completion(); }
- (void)setCookieObserver:(void (^)(NSDictionary *change))observer {}
- (void)clearCacheWithCompletion:(void (^)(void))completion { completion(); }
- (void)cacheSizeWithCompletion:(void (^)(unsigned long long bytes))completion { completion(0); }
- (void)clearCredentialsWithCompletion:(void (^)(void))completion { completion(); }
- (void)clearData:(NSArray *)types origin:(NSString *)origin completion:(void (^)(void))completion { completion(); }
- (id<EHEngineDownload>)downloadRequest:(NSURLRequest *)request { return nil; }
- (id<EHEngineDownload>)resumeDownload:(NSData *)resumeData path:(NSString *)path { return nil; }
@end

@implementation EHWKEngine {
    EHWKStore *_defaultStore;
}
@synthesize delegate = _delegate, setup = _setup;

+ (EHWKEngine *)engineWithStore:(WKWebsiteDataStore *)native {
    EHWKEngine *engine = [[[self alloc] init] autorelease];
    engine->_defaultStore = [[EHWKStore storeWithNative:native] retain];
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

- (void)dealloc { [_defaultStore release]; [_setup release]; [super dealloc]; }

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

// The default session alone. Every other partition is Task 10's, and nil refuses the window meanwhile.
- (id<EHEngineDataStore>)dataStoreForPartition:(NSString *)partition { return [partition length] ? nil : _defaultStore; }

- (void)completeSchemeRequest:(NSNumber *)requestId with:(NSDictionary *)response {}
@end
