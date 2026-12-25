#import "EHWebKit1DataStore.h"
#import "EHProtocol.h"
#import "EHWebKit1View.h"
#import "WebKitLegacy.h"

@implementation EHWebKit1DataStore {
    id<EHEngine> _engine;
    EHWebKit1Downloads *_downloads;
}

- (id)initWithEngine:(id<EHEngine>)engine downloads:(EHWebKit1Downloads *)downloads {
    if (!(self = [super init])) return nil;
    _engine = engine;
    _downloads = [downloads retain];
    return self;
}

- (void)dealloc { [_downloads release]; [super dealloc]; }

#pragma mark - Downloads

- (id<EHEngineDownload>)downloadRequest:(NSURLRequest *)request { return [_downloads downloadRequest:request]; }
- (id<EHEngineDownload>)resumeDownload:(NSData *)resumeData path:(NSString *)path {
    return [_downloads resumeDownload:resumeData path:path];
}

#pragma mark - Schemes

- (BOOL)registerScheme:(NSString *)scheme privileges:(NSSet *)privileges {
    [NSURLProtocol registerClass:[EHProtocol class]];
    [EHProtocol setEngine:_engine];
    [EHProtocol registerScheme:scheme];
    // WebKit treats a registered scheme as local so pages served from it can
    // load their own resources.
    if ([privileges count]) [WebView registerURLSchemeAsLocal:scheme ?: @""];
    return YES;
}

- (void)unregisterScheme:(NSString *)scheme { [EHProtocol unregisterScheme:scheme]; }
- (BOOL)handlesScheme:(NSString *)scheme { return [EHProtocol handlesScheme:scheme]; }

#pragma mark - Still in the host

- (void)cookiesMatching:(NSDictionary *)filter completion:(void (^)(NSArray *cookies))completion { EH_NOT_YET(); }
- (void)setCookie:(NSDictionary *)details completion:(void (^)(NSString *error))completion { EH_NOT_YET(); }
- (void)removeCookieNamed:(NSString *)name url:(NSString *)url completion:(void (^)(void))completion { EH_NOT_YET(); }
- (void)setCookieObserver:(void (^)(NSDictionary *change))observer { EH_NOT_YET(); }
- (void)clearCacheWithCompletion:(void (^)(void))completion { EH_NOT_YET(); }
- (void)cacheSizeWithCompletion:(void (^)(unsigned long long bytes))completion { EH_NOT_YET(); }
- (void)clearCredentialsWithCompletion:(void (^)(void))completion { EH_NOT_YET(); }
- (void)clearData:(NSArray *)types origin:(NSString *)origin completion:(void (^)(void))completion { EH_NOT_YET(); }

@end
