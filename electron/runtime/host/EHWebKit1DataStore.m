#import "EHWebKit1DataStore.h"
#import "EHProtocol.h"
#import "EHWebKit1Engine.h"
#import "WebKitLegacy.h"

@implementation EHWebKit1DataStore {
    id<EHEngine> _engine;
    EHWebKit1Downloads *_downloads;
    void (^_cookieObserver)(NSDictionary *change);
    NSMutableDictionary *_cookieSnapshot;   // name, domain and path -> value
}

- (id)initWithEngine:(id<EHEngine>)engine downloads:(EHWebKit1Downloads *)downloads {
    if (!(self = [super init])) return nil;
    _engine = engine;
    _downloads = [downloads retain];
    return self;
}

- (void)dealloc {
    [self setCookieObserver:nil];
    [_downloads release];
    [super dealloc];
}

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

#pragma mark - Cookies

// The shared cookie storage is the one the WebViews already use, so what the
// app reads here is what the pages actually got.
- (void)cookiesMatching:(NSDictionary *)filter completion:(void (^)(NSArray *cookies))completion {
    NSHTTPCookieStorage *storage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    NSArray *cookies = filter[@"url"] && [filter[@"url"] length]
        ? [storage cookiesForURL:[NSURL URLWithString:filter[@"url"]]]
        : [storage cookies];
    NSMutableArray *out = [NSMutableArray array];
    for (NSHTTPCookie *cookie in cookies) {
        if (filter[@"name"] && ![[cookie name] isEqualToString:filter[@"name"]]) continue;
        if (filter[@"domain"] && [[cookie domain] rangeOfString:filter[@"domain"]].location == NSNotFound)
            continue;
        [out addObject:[self describeCookie:cookie]];
    }
    EHLater(nil, ^(id owner) { completion(out); }, nil);
}

- (void)setCookie:(NSDictionary *)details completion:(void (^)(NSString *error))completion {
    NSURL *url = [NSURL URLWithString:details[@"url"] ?: @""];
    NSMutableDictionary *properties = [NSMutableDictionary dictionary];
    properties[NSHTTPCookieName] = details[@"name"] ?: @"";
    properties[NSHTTPCookieValue] = details[@"value"] ?: @"";
    properties[NSHTTPCookiePath] = details[@"path"] ?: @"/";
    properties[NSHTTPCookieDomain] = details[@"domain"] ?: [url host] ?: @"";
    if ([details[@"secure"] boolValue]) properties[NSHTTPCookieSecure] = @"TRUE";
    if (details[@"expirationDate"])
        properties[NSHTTPCookieExpires] =
            [NSDate dateWithTimeIntervalSince1970:[details[@"expirationDate"] doubleValue]];
    NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:properties];
    if (cookie) [[NSHTTPCookieStorage sharedHTTPCookieStorage] setCookie:cookie];
    EHLater(nil, ^(id owner) { completion(cookie ? nil : @"not a cookie"); }, nil);
}

- (void)removeCookieNamed:(NSString *)name url:(NSString *)url completion:(void (^)(void))completion {
    NSHTTPCookieStorage *storage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    for (NSHTTPCookie *cookie in [storage cookiesForURL:[NSURL URLWithString:url ?: @""]]) {
        if ([[cookie name] isEqualToString:name]) [storage deleteCookie:cookie];
    }
    EHLater(nil, ^(id owner) { completion(); }, nil);
}

- (NSDictionary *)describeCookie:(NSHTTPCookie *)cookie {
    NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithDictionary:@{
        @"name": [cookie name] ?: @"", @"value": [cookie value] ?: @"",
        @"domain": [cookie domain] ?: @"", @"path": [cookie path] ?: @"/",
        @"secure": @([cookie isSecure]), @"httpOnly": @([cookie isHTTPOnly]),
        @"session": @([cookie isSessionOnly])}];
    if ([cookie expiresDate])
        entry[@"expirationDate"] = @([[cookie expiresDate] timeIntervalSince1970]);
    return entry;
}

// Apps wait on cookie changes to detect sign-in, so the shared storage's change
// notification is translated into per-cookie events. The notification says only
// that something changed, so the set is diffed to find what.
- (void)setCookieObserver:(void (^)(NSDictionary *change))observer {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center removeObserver:self name:NSHTTPCookieManagerCookiesChangedNotification object:nil];
    [_cookieObserver autorelease];
    _cookieObserver = [observer copy];
    [_cookieSnapshot release];
    _cookieSnapshot = nil;
    if (!observer) return;
    NSHTTPCookieStorage *storage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    _cookieSnapshot = [[NSMutableDictionary alloc] init];
    for (NSHTTPCookie *cookie in [storage cookies])
        _cookieSnapshot[[self keyForCookie:cookie]] = [cookie value] ?: @"";
    [center addObserver:self selector:@selector(cookiesChanged:)
                   name:NSHTTPCookieManagerCookiesChangedNotification object:storage];
}

- (NSString *)keyForCookie:(NSHTTPCookie *)cookie {
    return [NSString stringWithFormat:@"%@\t%@\t%@",
            [cookie name] ?: @"", [cookie domain] ?: @"", [cookie path] ?: @"/"];
}

// Tells the observer, unless there is another by then, or none
- (void)tell:(void (^)(NSDictionary *))observer change:(NSDictionary *)change {
    EHLater(nil, ^(id owner) { if (_cookieObserver == observer) observer(change); }, nil);
}

- (void)cookiesChanged:(NSNotification *)notification {
    void (^observer)(NSDictionary *) = _cookieObserver;
    NSMutableDictionary *current = [NSMutableDictionary dictionary];
    NSMutableDictionary *cookiesByKey = [NSMutableDictionary dictionary];
    for (NSHTTPCookie *cookie in [[NSHTTPCookieStorage sharedHTTPCookieStorage] cookies]) {
        NSString *key = [self keyForCookie:cookie];
        current[key] = [cookie value] ?: @"";
        cookiesByKey[key] = cookie;
    }
    NSDictionary *before = [_cookieSnapshot autorelease];   // the observer may let go of what is there now
    _cookieSnapshot = [current mutableCopy];
    for (NSString *key in current) {
        NSString *previous = before[key];
        if (previous && [previous isEqualToString:current[key]]) continue;
        if (_cookieObserver != observer) return;   // it stopped inside the change before
        [self tell:observer change:@{
            @"cookie": [self describeCookie:cookiesByKey[key]],
            @"cause": previous ? @"overwrite" : @"explicit",
            @"removed": @NO}];
    }
    for (NSString *key in before) {
        if (current[key]) continue;
        if (_cookieObserver != observer) return;
        NSArray *parts = [key componentsSeparatedByString:@"\t"];
        [self tell:observer change:@{
            @"cookie": @{@"name": parts[0], @"domain": [parts count] > 1 ? parts[1] : @"",
                         @"path": [parts count] > 2 ? parts[2] : @"/", @"value": @""},
            @"cause": @"explicit", @"removed": @YES}];
    }
}

#pragma mark - Cache, credentials and the rest

- (void)clearCacheWithCompletion:(void (^)(void))completion {
    [[NSURLCache sharedURLCache] removeAllCachedResponses];
    EHLater(nil, ^(id owner) { completion(); }, nil);
}

- (void)cacheSizeWithCompletion:(void (^)(unsigned long long bytes))completion {
    unsigned long long bytes = [[NSURLCache sharedURLCache] currentDiskUsage];
    EHLater(nil, ^(id owner) { completion(bytes); }, nil);
}

- (void)clearCredentialsWithCompletion:(void (^)(void))completion {
    NSURLCredentialStorage *storage = [NSURLCredentialStorage sharedCredentialStorage];
    NSDictionary *all = [storage allCredentials];
    for (NSURLProtectionSpace *space in all) {
        NSDictionary *credentials = all[space];
        for (NSString *user in credentials)
            [storage removeCredential:credentials[user] forProtectionSpace:space];
    }
    EHLater(nil, ^(id owner) { completion(); }, nil);
}

- (void)clearData:(NSArray *)types origin:(NSString *)origin completion:(void (^)(void))completion {
    BOOL all = [types count] == 0;
    // An origin narrows this to one site. Without one it clears everything,
    // which is what the app asked for.
    NSString *originHost = [origin length] ? [[NSURL URLWithString:origin] host] : nil;
    if (all || [types containsObject:@"cookies"]) {
        NSHTTPCookieStorage *cookies = [NSHTTPCookieStorage sharedHTTPCookieStorage];
        for (NSHTTPCookie *cookie in [[[cookies cookies] copy] autorelease]) {
            if ([originHost length]) {
                NSString *domain = [[cookie domain] hasPrefix:@"."]
                    ? [[cookie domain] substringFromIndex:1] : [cookie domain];
                if (![originHost isEqualToString:domain] &&
                    ![originHost hasSuffix:[@"." stringByAppendingString:domain]]) continue;
            }
            [cookies deleteCookie:cookie];
        }
    }
    if (all || [types containsObject:@"cachestorage"] || [types containsObject:@"filesystem"])
        [[NSURLCache sharedURLCache] removeAllCachedResponses];
    if (all || [types containsObject:@"localstorage"]) {
        // WebKit1 keeps local storage as files under the app's Caches folder.
        NSString *root = [NSSearchPathForDirectoriesInDomains(
            NSCachesDirectory, NSUserDomainMask, YES) firstObject];
        NSString *identifier = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
        NSString *storage = [[root stringByAppendingPathComponent:identifier]
            stringByAppendingPathComponent:@"LocalStorage"];
        [[NSFileManager defaultManager] removeItemAtPath:storage error:NULL];
    }
    EHLater(nil, ^(id owner) { completion(); }, nil);
}

@end
