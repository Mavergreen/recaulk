#import <arpa/inet.h>
#import "EHWKStore.h"
#import "EHWKEngine.h"

@class EHWKWipe;

@interface EHWKStore () <WKHTTPCookieStoreObserver>
- (void)wipeEnded:(EHWKWipe *)wipe;
@end

#pragma mark - Emptying one origin

// spec: EHEngine.h clearData: -- only that origin's. WebKit's own call empties a whole site, every port and subdomain of it (its
//       records are "127.0.0.1", without a port), so a page of the origin, with nothing in it, empties what is the origin's own.
static NSString *const kWipe =
    @"const failed = [];\n"
    "const step = async (type, act) => { if (types.includes(type)) try { await act(); } catch (e) { failed.push(type + ': ' + e); } };\n"
    "const done = (request) => new Promise((yes, no) => { request.onsuccess = () => yes(request.result); request.onerror = () => no(request.error); });\n"
    "await step('localstorage', () => localStorage.clear());\n"
    "await step('cachestorage', async () => { if (self.caches) for (const name of await caches.keys()) await caches.delete(name); });\n"
    "await step('serviceworkers', async () => { const all = navigator.serviceWorker; if (all) for (const each of await all.getRegistrations()) await each.unregister(); });\n"
    "await step('filesystem', async () => { const files = navigator.storage;\n"
    "  const top = files && files.getDirectory && await files.getDirectory().catch(() => null);\n"   // null: a store in memory has none
    "  if (top) { const names = []; for await (const name of top.keys()) names.push(name);\n"
    "    for (const name of names) await top.removeEntry(name, { recursive: true }); } });\n"
    // Emptied before it is deleted: a page that holds it open holds up the deletion, until it goes
    "await step('indexdb', async () => { for (const { name } of await indexedDB.databases()) {\n"
    "  const database = await done(indexedDB.open(name)), stores = [...database.objectStoreNames];\n"
    "  if (stores.length) { const change = database.transaction(stores, 'readwrite'); await Promise.all(stores.map((each) => done(change.objectStore(each).clear()))); }\n"
    "  database.close();\n"
    "  await new Promise((yes) => { const request = indexedDB.deleteDatabase(name); request.onsuccess = request.onerror = request.onblocked = yes; });\n"
    "} });\n"
    "return failed.join('; ');";
static const double kWipeSeconds = 10;   // a page that holds a database in a long transaction mustn't keep the app waiting for ever

@interface EHWKWipe : NSObject <WKNavigationDelegate> {
    EHWKStore *_store;
    WKWebView *_page;
    NSArray *_types;
    void (^_completion)(void);
}
- (id)initWithStore:(EHWKStore *)store origin:(NSURL *)origin types:(NSArray *)types completion:(void (^)(void))completion;
@end

@implementation EHWKWipe
- (id)initWithStore:(EHWKStore *)store origin:(NSURL *)origin types:(NSArray *)types completion:(void (^)(void))completion {
    if (!(self = [super init])) return nil;
    _store = [store retain];
    _types = [types copy];
    _completion = [completion copy];
    WKWebViewConfiguration *configuration = [[[WKWebViewConfiguration alloc] init] autorelease];
    [configuration setWebsiteDataStore:[store native]];
    [[store schemes] addTo:configuration];
    _page = [[WKWebView alloc] initWithFrame:NSZeroRect configuration:configuration];
    [_page setNavigationDelegate:self];
    [_page loadHTMLString:@"" baseURL:origin];
    [self performSelector:@selector(end:) withObject:@"it took too long" afterDelay:kWipeSeconds];
    return self;
}
- (void)dealloc { [_store release]; [_page release]; [_types release]; [_completion release]; [super dealloc]; }

- (void)webView:(WKWebView *)page didFinishNavigation:(WKNavigation *)navigation {
    [page callAsyncJavaScript:kWipe arguments:@{@"types": _types} inFrame:nil inContentWorld:[WKContentWorld worldWithName:@"recaulk-private"]
            completionHandler:^(NSString *failed, NSError *error) { [self end:error ? [error description] : failed]; }];
}
- (void)webView:(WKWebView *)page didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error { [self end:[error description]]; }
- (void)webView:(WKWebView *)page didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error { [self end:[error description]]; }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)page { [self end:@"its process has gone"]; }

- (void)end:(NSString *)failed {
    if (!_page) return;
    [[self retain] autorelease];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    if ([failed length]) NSLog(@"[host] not all of an origin's data was cleared: %@", failed);
    [_page setNavigationDelegate:nil];
    [_page _close];
    [_page release]; _page = nil;
    [_store wipeEnded:self];
    _completion();
}
@end

#pragma mark -

@implementation EHWKStore {
    void (^_observer)(NSDictionary *change);
    NSDictionary *_known;           // key -> the cookies as the observer last knew them; nil: they haven't been read for it yet
    NSUInteger _round;              // of the last reading for it; what an earlier one gives is dropped
    BOOL _reading, _changed;        // that one is under way; and the cookies have changed since it was asked for
    NSMutableArray *_wipes;         // EHWKWipes under way
}
@synthesize native = _native, engine = _engine, schemes = _schemes;

+ (EHWKStore *)storeWithNative:(WKWebsiteDataStore *)native {
    EHWKStore *store = [[[self alloc] init] autorelease];
    store->_native = [native retain];
    store->_schemes = [[EHWKSchemes alloc] init];
    [store->_schemes setStore:store];
    store->_wipes = [[NSMutableArray alloc] init];
    return store;
}
- (void)dealloc {
    if (_observer) [[_native httpCookieStore] removeObserver:self];
    [_schemes setStore:nil];
    [_native release]; [_schemes release]; [_observer release]; [_known release]; [_wipes release];
    [super dealloc];
}

- (BOOL)registerScheme:(NSString *)scheme privileges:(NSSet *)privileges {
    if ([privileges count]) return NO;   // none can be honoured yet: Tasks 15 and 17
    return [_schemes add:scheme];
}
- (void)unregisterScheme:(NSString *)scheme { [_schemes remove:scheme]; }
- (BOOL)handlesScheme:(NSString *)scheme { return [_schemes has:scheme]; }

#pragma mark - Cookies

// platform: Aqua WebKit 9625.2.8.11.9.3 -- it still gives cookies that have expired
- (void)readCookies:(void (^)(NSArray *cookies))act {
    [[_native httpCookieStore] getAllCookies:^(NSArray *all) {
        NSMutableArray *live = [NSMutableArray array];
        for (NSHTTPCookie *cookie in all) if (![cookie expiresDate] || [[cookie expiresDate] timeIntervalSinceNow] > 0) [live addObject:cookie];
        act(live);
    }];
}

static BOOL isOfHost(NSHTTPCookie *cookie, NSString *host) {
    NSString *domain = [[cookie domain] lowercaseString];
    host = [host lowercaseString];
    if (![domain hasPrefix:@"."]) return [host isEqual:domain];
    return [host isEqual:[domain substringFromIndex:1]] || [host hasSuffix:domain];
}

// spec: RFC 6265 5.4 -- whether a request for this address would carry it
static BOOL isSentTo(NSHTTPCookie *cookie, NSURL *url) {
    if (![[url host] length] || !isOfHost(cookie, [url host])) return NO;
    if ([cookie isSecure] && ![[[url scheme] lowercaseString] isEqual:@"https"]) return NO;
    NSString *path = [(NSString *)CFURLCopyPath((CFURLRef)[url absoluteURL]) autorelease], *its = [cookie path];
    if (![path length]) path = @"/";
    if (![its length] || [path isEqual:its]) return YES;
    return [path hasPrefix:its] && ([its hasSuffix:@"/"] || [path characterAtIndex:[its length]] == '/');
}

static NSDictionary *described(NSHTTPCookie *cookie) {
    NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithDictionary:@{
        @"name": [cookie name] ?: @"", @"value": [cookie value] ?: @"", @"domain": [cookie domain] ?: @"", @"path": [cookie path] ?: @"/",
        @"secure": @([cookie isSecure]), @"httpOnly": @([cookie isHTTPOnly]), @"session": @([cookie isSessionOnly])}];
    if ([cookie expiresDate]) entry[@"expirationDate"] = @([[cookie expiresDate] timeIntervalSince1970]);
    return entry;
}

- (void)cookiesMatching:(NSDictionary *)filter completion:(void (^)(NSArray *cookies))completion {
    NSString *address = [filter[@"url"] length] ? filter[@"url"] : nil, *name = filter[@"name"], *domain = filter[@"domain"];
    NSURL *url = address ? [NSURL URLWithString:address] : nil;
    [self readCookies:^(NSArray *cookies) {
        NSMutableArray *found = [NSMutableArray array];
        for (NSHTTPCookie *cookie in cookies)
            if ((!address || isSentTo(cookie, url)) && (!name || [[cookie name] isEqual:name])
                && (!domain || [[cookie domain] rangeOfString:domain].location != NSNotFound)) [found addObject:described(cookie)];
        completion(found);
    }];
}

// As Electron documents it for cookies.set: a domain that is given is valid for its subdomains too. A number has none.
static NSString *forSubdomains(NSString *domain) {
    struct in_addr number;
    return [domain hasPrefix:@"."] || [domain rangeOfString:@":"].location != NSNotFound || inet_aton([domain UTF8String], &number) ? domain
        : [@"." stringByAppendingString:domain];
}

- (void)setCookie:(NSDictionary *)details completion:(void (^)(NSString *error))completion {
    NSMutableDictionary *properties = [NSMutableDictionary dictionary];
    properties[NSHTTPCookieName] = details[@"name"] ?: @"";
    properties[NSHTTPCookieValue] = details[@"value"] ?: @"";
    properties[NSHTTPCookiePath] = details[@"path"] ?: @"/";
    properties[NSHTTPCookieDomain] = [details[@"domain"] length] ? forSubdomains(details[@"domain"]) : [[NSURL URLWithString:details[@"url"] ?: @""] host] ?: @"";
    if ([details[@"secure"] boolValue]) properties[NSHTTPCookieSecure] = @"TRUE";
    if ([details[@"httpOnly"] boolValue]) properties[@"HttpOnly"] = @"TRUE";
    if (details[@"expirationDate"]) properties[NSHTTPCookieExpires] = [NSDate dateWithTimeIntervalSince1970:[details[@"expirationDate"] doubleValue]];
    NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:properties];
    if (!cookie) { completion(@"not a cookie"); return; }
    [[_native httpCookieStore] setCookie:cookie completionHandler:^{ completion(nil); }];
}

- (void)removeCookiesPassing:(BOOL (^)(NSHTTPCookie *cookie))test completion:(void (^)(void))completion {
    [self readCookies:^(NSArray *cookies) {
        dispatch_group_t all = dispatch_group_create();
        for (NSHTTPCookie *cookie in cookies) if (test(cookie)) {
            dispatch_group_enter(all);
            [[_native httpCookieStore] deleteCookie:cookie completionHandler:^{ dispatch_group_leave(all); }];
        }
        dispatch_group_notify(all, dispatch_get_main_queue(), completion);
        dispatch_release(all);
    }];
}

- (void)removeCookieNamed:(NSString *)name url:(NSString *)url completion:(void (^)(void))completion {
    NSURL *address = [NSURL URLWithString:url ?: @""];
    [self removeCookiesPassing:^BOOL(NSHTTPCookie *cookie) { return [[cookie name] isEqual:name] && isSentTo(cookie, address); } completion:completion];
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- it says only that something has changed, once for two changes in one turn, and nothing
//           when a cookie expires. So what is there is compared with what was; an expired one is found missing at the next change.
- (void)setCookieObserver:(void (^)(NSDictionary *change))observer {
    if (!!observer != !!_observer) {
        if (observer) [[_native httpCookieStore] addObserver:self];
        else [[_native httpCookieStore] removeObserver:self];
    }
    [_observer autorelease];
    _observer = [observer copy];
    [_known release];
    _known = nil;
    if (_observer) [self readForObserver]; else { _round++; _reading = NO; }
}

- (void)cookiesDidChangeInCookieStore:(WKHTTPCookieStore *)store { if (_reading) _changed = YES; else if (_observer) [self readForObserver]; }

- (void)readForObserver {
    NSUInteger round = ++_round;
    _reading = YES;
    _changed = NO;
    [self readCookies:^(NSArray *cookies) {
        if (round != _round) return;
        _reading = NO;
        [self compareWith:cookies];
        if (round == _round && _observer && _changed) [self readForObserver];
    }];
}

- (void)compareWith:(NSArray *)cookies {
    void (^observer)(NSDictionary *) = [[_observer retain] autorelease];
    NSDictionary *before = [_known autorelease];
    NSMutableDictionary *now = [NSMutableDictionary dictionary];
    for (NSHTTPCookie *cookie in cookies) now[@[[cookie name] ?: @"", [cookie domain] ?: @"", [cookie path] ?: @"/"]] = described(cookie);
    _known = [now retain];
    if (!before) return;
    NSMutableArray *changes = [NSMutableArray array];
    for (NSArray *key in before) if (!now[key])
        [changes addObject:@{@"cookie": @{@"name": key[0], @"domain": key[1], @"path": key[2], @"value": @""}, @"cause": @"explicit", @"removed": @YES}];
    for (NSArray *key in now) if (![now[key] isEqual:before[key]])
        [changes addObject:@{@"cookie": now[key], @"cause": before[key] ? @"overwrite" : @"explicit", @"removed": @NO}];
    for (NSDictionary *change in changes) if (_observer == observer) observer(change);   // it may stop inside one
}

#pragma mark - Cache, credentials and the rest

- (void)removeTypes:(NSSet *)types completion:(void (^)(void))completion {
    [_native removeDataOfTypes:types modifiedSince:[NSDate distantPast] completionHandler:completion];
}

- (void)clearCacheWithCompletion:(void (^)(void))completion {
    [self removeTypes:[NSSet setWithArray:@[WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]] completion:completion];
}

// No public call gives either: the first says 0, and the second leaves what WebKit remembers until the app ends
- (void)cacheSizeWithCompletion:(void (^)(unsigned long long bytes))completion {
    [[_engine setup] noteEntry:@"api:Session#getCacheSize"];
    completion(0);
}
- (void)clearCredentialsWithCompletion:(void (^)(void))completion {
    [[_engine setup] noteEntry:@"api:Session#clearAuthCache"];
    completion();
}

- (void)clearData:(NSArray *)types origin:(NSString *)origin completion:(void (^)(void))completion {
    NSDictionary *kinds = @{   // Electron's name -> WebKit's. shadercache has none
        @"cookies": WKWebsiteDataTypeCookies, @"localstorage": WKWebsiteDataTypeLocalStorage, @"indexdb": WKWebsiteDataTypeIndexedDBDatabases,
        @"websql": WKWebsiteDataTypeWebSQLDatabases, @"serviceworkers": WKWebsiteDataTypeServiceWorkerRegistrations,
        @"cachestorage": WKWebsiteDataTypeFetchCache, @"filesystem": WKWebsiteDataTypeFileSystem};
    NSMutableArray *wanted = [NSMutableArray array];
    for (NSString *type in [types count] ? types : [kinds allKeys]) if (kinds[type]) [wanted addObject:type];
    if (![wanted count]) { completion(); return; }
    if (![origin length]) {
        [self removeTypes:[NSSet setWithArray:[kinds objectsForKeys:wanted notFoundMarker:[NSNull null]]] completion:completion];
        return;
    }
    NSURL *url = [NSURL URLWithString:origin];
    if (![[url scheme] length] || (![[url host] length] && ![url isFileURL])) {   // nothing is kept for it, and nobody else's may go
        NSLog(@"[host] not an origin whose data can be cleared");
        completion();
        return;
    }
    void (^wipe)(void) = ^{
        [wanted removeObject:@"cookies"];
        if (![wanted count]) { completion(); return; }
        [_wipes addObject:[[[EHWKWipe alloc] initWithStore:self origin:url types:wanted completion:completion] autorelease]];
    };
    if ([wanted containsObject:@"cookies"])
        [self removeCookiesPassing:^BOOL(NSHTTPCookie *cookie) { return isOfHost(cookie, [url host] ?: @""); } completion:wipe];
    else wipe();
}
- (void)wipeEnded:(EHWKWipe *)wipe { [_wipes removeObjectIdenticalTo:wipe]; }

- (id<EHEngineDownload>)downloadRequest:(NSURLRequest *)request { return nil; }
- (id<EHEngineDownload>)resumeDownload:(NSData *)resumeData path:(NSString *)path { return nil; }
@end
