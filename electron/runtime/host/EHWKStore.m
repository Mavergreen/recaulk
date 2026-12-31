#import <arpa/inet.h>
#import "EHWKStore.h"
#import "EHWKDownload.h"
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
    BOOL _warnedAboutCredentials;
    EHWKStore *_owner;              // the first spelling of a stored name coordinates cookie access
    NSMutableDictionary *_listeners; // exact session name -> change handler, on the owner
    void (^_observer)(NSDictionary *change);
    NSDictionary *_known;           // key -> the cookies as the observer last knew them; nil: they haven't been read for it yet
    NSUInteger _round;              // of the last reading for it; what an earlier one gives is dropped
    BOOL _reading, _changed;        // one for WebKit's news is under way; and the cookies have changed since it was asked for
    NSMutableArray *_turns;         // what is to be done with the cookies, in the app's order: the first is under way
    NSMutableArray *_wipes;         // EHWKWipes under way
    WKWebView *_loader;             // starts the downloads that no page began. It shows nothing, and loads nothing
}
@synthesize name = _name, native = _native, engine = _engine, schemes = _schemes;

+ (EHWKStore *)storeWithNative:(WKWebsiteDataStore *)native {
    EHWKStore *store = [[[self alloc] init] autorelease];
    store->_native = [native retain];
    store->_name = @"";
    store->_schemes = [[EHWKSchemes alloc] init];
    [store->_schemes setStore:store];
    store->_wipes = [[NSMutableArray alloc] init];
    store->_turns = [[NSMutableArray alloc] init];
    return store;
}
+ (EHWKStore *)storeSharingDataWith:(EHWKStore *)first {
    EHWKStore *store = [self storeWithNative:[first native]];
    store->_owner = [first retain];
    return store;
}
- (void)dealloc {
    if (_owner) [self setCookieObserver:nil];
    [_owner release];
    [_listeners release];
    if (_observer) [[_native httpCookieStore] removeObserver:self];
    [_schemes setStore:nil];
    [_loader _close];
    [_loader release]; [_native release]; [_name release]; [_schemes release]; [_observer release]; [_known release]; [_wipes release]; [_turns release];
    [super dealloc];
}

- (BOOL)registerScheme:(NSString *)scheme privileges:(NSSet *)privileges {
    if ([privileges count]) {
        // AWK-19 (matches EHSchemePrivilegesMatchWK in EHAccept.c): only the exact bundle Aqua WebKit enables by default.
        // Empty/nil remains accepted here for unprivileged handler callers (engine_shared.m, engine_wk.m);
        // EHSchemePrivilegesMatchWK("none") == 0 refuses "none" at the scheme_privileges acceptance layer.
        NSSet *wkDefault = [NSSet setWithObjects:@"corsEnabled", @"secure", @"standard", @"supportFetchAPI", nil];
        if (![privileges isEqualToSet:wkDefault]) return NO;
    }
    return [_schemes add:scheme];
}
- (void)unregisterScheme:(NSString *)scheme { [_schemes remove:scheme]; }
- (BOOL)handlesScheme:(NSString *)scheme { return [_schemes has:scheme]; }

#pragma mark - Cookies

// One command at a time, each once WebKit has answered the last: a removal must read before it can ask, and a cookie set after it
// mustn't be the one removed.
// platform: Aqua WebKit 9625.2.8.11.9.3 -- a reading asked for right after a removal mostly shows it, but not always (wk_cookies)
- (void)inTurn:(void (^)(void (^next)(void)))act {
    [_turns addObject:[[act copy] autorelease]];
    if ([_turns count] == 1) [self takeTurn];
}
- (void)takeTurn {
    void (^act)(void (^)(void)) = [[_turns[0] retain] autorelease];
    act(^{
        [_turns removeObjectAtIndex:0];
        if ([_turns count]) [self takeTurn];
    });
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- it still gives cookies that have expired
- (void)readCookies:(void (^)(NSArray *cookies))act {
    [[_native httpCookieStore] getAllCookies:^(NSArray *all) {
        NSMutableArray *live = [NSMutableArray array];
        for (NSHTTPCookie *cookie in all) {
            if (![cookie expiresDate] || [[cookie expiresDate] timeIntervalSinceNow] > 0) [live addObject:cookie];
        }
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
    if (_owner) { [_owner cookiesMatching:filter completion:completion]; return; }
    NSString *address = [filter[@"url"] length] ? filter[@"url"] : nil, *name = filter[@"name"], *domain = filter[@"domain"];
    NSURL *url = address ? [NSURL URLWithString:address] : nil;
    [self inTurn:^(void (^next)(void)) {
        [self readCookies:^(NSArray *cookies) {
            NSMutableArray *found = [NSMutableArray array];
            for (NSHTTPCookie *cookie in cookies) {
                if ((!address || isSentTo(cookie, url)) && (!name || [[cookie name] isEqual:name])
                    && (!domain || [[cookie domain] rangeOfString:domain].location != NSNotFound)) [found addObject:described(cookie)];
            }
            next();
            completion(found);
        }];
    }];
}

// As Electron documents it for cookies.set: a domain that is given is valid for its subdomains too. A number has none.
static NSString *forSubdomains(NSString *domain) {
    struct in_addr number;
    return [domain hasPrefix:@"."] || [domain rangeOfString:@":"].location != NSNotFound || inet_aton([domain UTF8String], &number) ? domain
        : [@"." stringByAppendingString:domain];
}

static NSArray *keyOf(NSHTTPCookie *cookie) { return @[[cookie name] ?: @"", [[cookie domain] lowercaseString] ?: @"", [cookie path] ?: @"/"]; }

// spec: genuine Electron 28.3.3 and 44.12.2 (run 52016099374, app-cookies) -- what it rejects with; one that has ended is no exception
static NSString *const kBehindHTTPOnly = @"The cookie would have overwritten an HttpOnly cookie, and was not allowed to do so";

- (void)setCookie:(NSDictionary *)details completion:(void (^)(NSString *error))completion {
    if (_owner) { [_owner setCookie:details completion:completion]; return; }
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
    [self inTurn:^(void (^next)(void)) {
        NSUInteger round = _round;
        [self readCookies:^(NSArray *cookies) {
            if (![cookie isHTTPOnly]) for (NSHTTPCookie *each in cookies) {
                if ([each isHTTPOnly] && [keyOf(each) isEqual:keyOf(cookie)]) {
                    next();
                    completion(kBehindHTTPOnly);
                    return;
                }
            }
            [[_native httpCookieStore] setCookie:cookie completionHandler:^{
                [self tellOfSetting:cookie removing:nil since:round then:^{ next(); completion(nil); }];
            }];
        }];
    }];
}

- (void)removeCookiesPassing:(BOOL (^)(NSHTTPCookie *cookie))test completion:(void (^)(void))completion {
    [self inTurn:^(void (^next)(void)) {
        NSUInteger round = _round;
        [self readCookies:^(NSArray *cookies) {
            dispatch_group_t all = dispatch_group_create();
            NSMutableSet *gone = [NSMutableSet set];
            for (NSHTTPCookie *cookie in cookies) {
                if (test(cookie)) {
                    [gone addObject:keyOf(cookie)];
                    dispatch_group_enter(all);
                    [[_native httpCookieStore] deleteCookie:cookie completionHandler:^{ dispatch_group_leave(all); }];
                }
            }
            dispatch_group_notify(all, dispatch_get_main_queue(), ^{ [self tellOfSetting:nil removing:gone since:round then:^{ next(); completion(); }]; });
            dispatch_release(all);
        }];
    }];
}

- (void)removeCookieNamed:(NSString *)name url:(NSString *)url completion:(void (^)(void))completion {
    if (_owner) { [_owner removeCookieNamed:name url:url completion:completion]; return; }
    NSURL *address = [NSURL URLWithString:url ?: @""];
    [self removeCookiesPassing:^BOOL(NSHTTPCookie *cookie) { return [[cookie name] isEqual:name] && isSentTo(cookie, address); } completion:completion];
}

// The app's own changes are told from a reading made right after each: that has the cookie as WebKit keeps it, and tells whatever else
// has changed by then. For what pages and servers change there is only WebKit's news, and a reading then. Every reading is compared
// with the one before, so nothing is told twice.
// platform: Aqua WebKit 9625.2.8.11.9.3 -- it says only that something has changed, once for two changes in one turn, and nothing
//           when a cookie expires; an expired one is found missing at the next change
- (void)setCookieObserver:(void (^)(NSDictionary *change))observer {
    EHWKStore *owner = _owner ?: self;
    if (!owner->_listeners && observer) owner->_listeners = [[NSMutableDictionary alloc] init];
    NSMutableDictionary *listeners = owner->_listeners;
    if (observer) listeners[_name] = [[observer copy] autorelease];
    else [listeners removeObjectForKey:_name];
    if (!![listeners count] == !!owner->_observer) return;
    if (![listeners count]) [owner watchCookies:nil];
    else [owner watchCookies:^(NSDictionary *change) {
        NSDictionary *snapshot = [[listeners copy] autorelease];
        for (NSString *name in snapshot) {
            void (^hear)(NSDictionary *) = snapshot[name];
            if (listeners[name] == hear) hear(change);
        }
    }];
}
- (void)watchCookies:(void (^)(NSDictionary *change))observer {
    if (!!observer != !!_observer) {
        if (observer) [[_native httpCookieStore] addObserver:self];
        else [[_native httpCookieStore] removeObserver:self];
    }
    [_observer autorelease];
    _observer = [observer copy];
    [_known release];
    _known = nil;
    _round++;
    _reading = NO;
    if (_observer) [self readForNews];
}

- (void)cookiesDidChangeInCookieStore:(WKHTTPCookieStore *)store { if (_reading) _changed = YES; else if (_observer) [self readForNews]; }

- (void)readForNews {
    NSUInteger round = _round;
    _reading = YES;
    [self inTurn:^(void (^next)(void)) {   // or it might tell of a command's change before the command does
        if (round == _round) _changed = NO;
        [self tellOfSetting:nil removing:nil since:round then:^{
            next();
            if (round != _round) return;
            _reading = NO;
            if (_changed) [self readForNews];
        }];
    }];
}

// Nothing, if the observer has changed since the command was given: what it did may be in what the new one starts from
// cookie, gone: what the command set, and the keys of what it removed. nil: of whatever has changed
- (void)tellOfSetting:(NSHTTPCookie *)cookie removing:(NSSet *)gone since:(NSUInteger)round then:(void (^)(void))act {
    if (!_observer) { act(); return; }
    [self readCookies:^(NSArray *cookies) {
        if (round == _round) [self compareWith:cookies set:cookie removed:gone];
        act();
    }];
}

// spec: net/cookies/cookie_monster.cc at 152.0.7977.169, by reading -- a cookie that takes another's place first removes that, as
//       "overwrite"; genuine Electron does so at 28.3.3 and 44.12.2 (run 51949593053, stores). sameSite isn't in this: 10.9 has none
// Without a command, pages and servers can only set one that has ended already in its place: "expired-overwrite", as when the app does that
// (run 52016099374, app-cookies and page-cookies). One whose own time has passed by then may have gone either way: "expired"
- (void)compareWith:(NSArray *)cookies set:(NSHTTPCookie *)cookie removed:(NSSet *)gone {
    void (^observer)(NSDictionary *) = [[_observer retain] autorelease];
    NSDictionary *before = [_known autorelease];
    NSMutableDictionary *now = [NSMutableDictionary dictionary];
    for (NSHTTPCookie *each in cookies) { now[keyOf(each)] = described(each); }
    _known = [now retain];
    if (!before) return;
    NSArray *set = cookie ? keyOf(cookie) : nil;
    // Not kept, or changed again already: then it is a change like any other
    if (set) {
        NSDictionary *entry = now[set];
        if (![entry[@"value"] isEqual:[cookie value]]) set = nil;
    }
    NSMutableArray *changes = [NSMutableArray array];
    double time = [[NSDate date] timeIntervalSince1970];
    for (NSArray *key in before) {
        if (!now[key]) {
            NSDictionary *entry = before[key];
            NSNumber *end = entry[@"expirationDate"];
            NSString *cause = [gone containsObject:key] ? @"explicit" : end && [end doubleValue] <= time ? @"expired" : @"expired-overwrite";
            [changes addObject:@{@"cookie": entry, @"cause": cause, @"removed": @YES}];
        }
    }
    for (NSArray *key in now) {
        NSDictionary *is = now[key], *was = before[key];
        if ([is isEqual:was] && ![key isEqual:set]) continue;
        if (was) [changes addObject:@{@"cookie": was, @"cause": @"overwrite", @"removed": @YES}];
        NSString *cause = !was || ![is[@"value"] isEqual:was[@"value"]] ? @"explicit" : [is isEqual:was] ? @"unchanged" : @"unchanged-value";
        [changes addObject:@{@"cookie": is, @"cause": cause, @"removed": @NO}];
    }
    for (NSDictionary *change in changes) if (_observer == observer) observer(change);   // it may stop inside one
}

#pragma mark - Cache, credentials and the rest

- (void)removeTypes:(NSSet *)types completion:(void (^)(void))completion {
    [_native removeDataOfTypes:types modifiedSince:[NSDate distantPast] completionHandler:completion];
}

- (void)clearCacheWithCompletion:(void (^)(void))completion {
    [self removeTypes:[NSSet setWithArray:@[WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]] completion:completion];
}

// The public API gives no cache size.
- (void)cacheSizeWithCompletion:(void (^)(unsigned long long bytes))completion {
    [[_engine setup] noteEntry:@"api:Session#getCacheSize"];
    completion(0);
}
- (void)clearCredentialsWithCompletion:(void (^)(void))completion {
    // P1 in tests/electron/stage2.md. Clearing all website data still left this store's own credentials.
    if (!_warnedAboutCredentials) {
        _warnedAboutCredentials = YES;
        NSLog(@"[host] session.clearAuthCache is partial. This session may still use saved HTTP credentials.");
    }
    [[_engine setup] noteEntry:@"api:Session#clearAuthCache"];
    completion();
}

- (void)clearData:(NSArray *)types origin:(NSString *)origin completion:(void (^)(void))completion {
    if (_owner) { [_owner clearData:types origin:origin completion:completion]; return; }
    NSDictionary *kinds = @{   // Electron's name -> WebKit's. shadercache has none
        @"cookies": WKWebsiteDataTypeCookies, @"localstorage": WKWebsiteDataTypeLocalStorage, @"indexdb": WKWebsiteDataTypeIndexedDBDatabases,
        @"websql": WKWebsiteDataTypeWebSQLDatabases, @"serviceworkers": WKWebsiteDataTypeServiceWorkerRegistrations,
        @"cachestorage": WKWebsiteDataTypeFetchCache, @"filesystem": WKWebsiteDataTypeFileSystem};
    NSMutableArray *wanted = [NSMutableArray array];
    for (NSString *type in [types count] ? types : [kinds allKeys]) {
        if (kinds[type]) [wanted addObject:type];
    }
    if (![wanted count]) { completion(); return; }
    if (![origin length]) {
        void (^clear)(void (^)(void)) = ^(void (^then)(void)) {
            [self removeTypes:[NSSet setWithArray:[kinds objectsForKeys:wanted notFoundMarker:[NSNull null]]] completion:then];
        };
        if (![wanted containsObject:@"cookies"]) { clear(completion); return; }
        [self inTurn:^(void (^next)(void)) {   // a command like any other: the cookies go by the app's order
            NSUInteger round = _round;
            [self readCookies:^(NSArray *cookies) {
                NSMutableSet *gone = [NSMutableSet set];
                for (NSHTTPCookie *cookie in cookies) { [gone addObject:keyOf(cookie)]; }
                clear(^{ [self tellOfSetting:nil removing:gone since:round then:^{ next(); completion(); }]; });
            }];
        }];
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

#pragma mark - Downloads

- (WKWebView *)loader {
    if (_loader) return _loader;
    WKWebViewConfiguration *configuration = [[[WKWebViewConfiguration alloc] init] autorelease];
    [configuration setWebsiteDataStore:_native];
    return _loader = [[WKWebView alloc] initWithFrame:NSZeroRect configuration:configuration];
}

- (id<EHEngineDownload>)downloadRequest:(NSURLRequest *)request {
    return [EHWKDownload downloadOfURL:EHWKTextOfURL([request URL]) ?: @"" had:0 by:^(EHWKTakeNative take) {
        [[self loader] startDownloadUsingRequest:request completionHandler:take];
    }];
}

- (id<EHEngineDownload>)resumeDownload:(NSData *)resumeData path:(NSString *)path {
    return [EHWKDownload downloadOfURL:EHWKResumeURL(resumeData) had:EHWKResumeOffset(resumeData) by:^(EHWKTakeNative take) {
        [[self loader] resumeDownloadFromResumeData:EHWKResumeData(resumeData, path) completionHandler:take];
    }];
}
@end
