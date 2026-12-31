// platform: 10.9 x86_64 -- AppKit only
#import "stand_in_engine.h"

NSString *standInText(id value) {
    if (!value || value == [NSNull null]) return @"null";
    if (CFGetTypeID(value) == CFBooleanGetTypeID()) return [value boolValue] ? @"true" : @"false";
    if ([value isKindOfClass:[NSString class]]) return [NSString stringWithFormat:@"\"%@\"", value];
    NSMutableArray *parts = [NSMutableArray array];
    if ([value isKindOfClass:[NSArray class]]) {
        for (id each in value) [parts addObject:standInText(each)];
        return [NSString stringWithFormat:@"[%@]", [parts componentsJoinedByString:@", "]];
    }
    if ([value isKindOfClass:[NSSet class]]) {
        for (id each in value) [parts addObject:standInText(each)];
        [parts sortUsingSelector:@selector(compare:)];
        return [NSString stringWithFormat:@"[%@]", [parts componentsJoinedByString:@", "]];
    }
    if ([value isKindOfClass:[NSDictionary class]]) {
        for (id key in [[value allKeys] sortedArrayUsingSelector:@selector(compare:)])
            [parts addObject:[NSString stringWithFormat:@"%@: %@", key, standInText(value[key])]];
        return [NSString stringWithFormat:@"{%@}", [parts componentsJoinedByString:@", "]];
    }
    return [value description];
}

static void nextTurn(void (^act)(void)) {
    NSArray *modes = @[(NSString *)kCFRunLoopCommonModes, EHMainProcessWaitMode];
    CFRunLoopPerformBlock(CFRunLoopGetMain(), (CFArrayRef)modes, act);
    CFRunLoopWakeUp(CFRunLoopGetMain());
}
static void whenDue(BOOL late, void (^act)(void)) { if (late) nextTurn(act); else act(); }

#define NOTE(...) [_calls addObject:[NSString stringWithFormat:__VA_ARGS__]]

@implementation StandInDownload {
    NSMutableArray *_calls;
}
@synthesize url = _url, delegate = _delegate, late = _late, resumeData = _resumeData;
- (id)initWithURL:(NSString *)url calls:(NSMutableArray *)calls {
    if (!(self = [super init])) return nil;
    _url = [url copy];
    _calls = [calls retain];
    return self;
}
- (void)dealloc { [_calls release]; [_url release]; [_resumeData release]; [super dealloc]; }
- (void)cancelWithResumeData:(void (^)(NSData *resumeData))completion {
    NOTE(@"download cancelWithResumeData:");
    whenDue(_late, ^{ completion(_resumeData); });
}
@end

@implementation StandInStore
@synthesize calls = _calls, late = _late, cookies = _cookies, cacheSize = _cacheSize, lastDownload = _lastDownload, name = _name, observer = _observer;
#define TELL(format, ...) NOTE(@"%@ " format, _name ?: @"store", ##__VA_ARGS__)
- (void)dealloc { [_calls release]; [_cookies release]; [_lastDownload release]; [_name release]; [_observer release]; [_cookieError release]; [super dealloc]; }
- (BOOL)registerScheme:(NSString *)scheme privileges:(NSSet *)privileges {
    TELL(@"registerScheme: %@ privileges: %@", scheme, standInText(privileges));
    return YES;
}
- (void)unregisterScheme:(NSString *)scheme { TELL(@"unregisterScheme: %@", scheme); }
- (BOOL)handlesScheme:(NSString *)scheme { TELL(@"handlesScheme: %@", scheme); return NO; }
- (void)cookiesMatching:(NSDictionary *)filter completion:(void (^)(NSArray *cookies))completion {
    TELL(@"cookiesMatching: %@", standInText(filter));
    whenDue(_late, ^{ completion(_cookies ?: @[]); });
}
- (void)setCookie:(NSDictionary *)details completion:(void (^)(NSString *error))completion {
    TELL(@"setCookie: %@", standInText(details));
    whenDue(_late, ^{ completion(_cookieError); });
}
- (void)removeCookieNamed:(NSString *)name url:(NSString *)url completion:(void (^)(void))completion {
    TELL(@"removeCookieNamed: %@ url: %@", name, url);
    whenDue(_late, ^{ completion(); });
}
- (void)setCookieObserver:(void (^)(NSDictionary *change))observer {
    TELL(@"setCookieObserver: %@", observer ? @"one" : @"nil");
    [self setObserver:observer];
}
- (void)clearCacheWithCompletion:(void (^)(void))completion {
    TELL(@"clearCache");
    whenDue(_late, ^{ completion(); });
}
- (void)cacheSizeWithCompletion:(void (^)(unsigned long long bytes))completion {
    TELL(@"cacheSize");
    whenDue(_late, ^{ completion(_cacheSize); });
}
- (void)clearCredentialsWithCompletion:(void (^)(void))completion {
    TELL(@"clearCredentials");
    whenDue(_late, ^{ completion(); });
}
- (void)clearData:(NSArray *)types origin:(NSString *)origin completion:(void (^)(void))completion {
    TELL(@"clearData: %@ origin: %@", standInText(types), origin);
    whenDue(_late, ^{ completion(); });
}
- (id<EHEngineDownload>)downloadTo:(NSString *)url {
    if (_makesNoDownload) return nil;
    [_lastDownload release];
    _lastDownload = [[StandInDownload alloc] initWithURL:url calls:_calls];
    [_lastDownload setLate:_late];
    return _lastDownload;
}
- (id<EHEngineDownload>)downloadRequest:(NSURLRequest *)request {
    TELL(@"downloadRequest: %@", [[request URL] absoluteString]);
    return [self downloadTo:[[request URL] absoluteString]];
}
- (id<EHEngineDownload>)resumeDownload:(NSData *)resumeData path:(NSString *)path {
    TELL(@"resumeDownload:path: %@", path);
    return [self downloadTo:@""];
}
@end

@implementation StandInView {
    NSView *_view;
    BOOL _closed;
    NSMutableArray *_waiting;   // blocks, each given whether the view closed first
    NSMutableDictionary *_loads;   // number -> address, of the loads with a number that haven't ended
    NSMutableSet *_started;        // those of them that have started
}
@synthesize calls = _calls, late = _late, entries = _entries, at = _at, result = _result, found = _found, printed = _printed;
@synthesize dragsWindow = _dragsWindow, image = _image, pdf = _pdf, delegate = _delegate, viewId = _viewId;
@synthesize preloadScripts = _preloadScripts, userAgent = _userAgent, zoomFactor = _zoomFactor, spellChecking = _spellChecking;
@synthesize frozen = _frozen, eventLoadNumber = _eventLoadNumber, edgeColor = _edgeColor, stays = _stays, dataStore = _dataStore,
    webPreferences = _webPreferences, shownDocument = _shownDocument;

#define SAY(format, ...) NOTE(@"view %ld " format, (long)_viewId, ##__VA_ARGS__)

- (id)initWithConfiguration:(EHViewConfiguration *)configuration calls:(NSMutableArray *)calls late:(BOOL)late {
    if (!(self = [super init])) return nil;
    _calls = [calls retain];
    _late = late;
    _viewId = [configuration viewId];
    _delegate = [configuration delegate];
    _dataStore = (StandInStore *)[[configuration dataStore] retain];
    _webPreferences = [[configuration webPreferences] copy];
    _preloadScripts = [[configuration preloadScripts] copy];
    _userAgent = [[configuration userAgent] copy];
    _view = [[NSView alloc] initWithFrame:[configuration frame]];
    _waiting = [[NSMutableArray alloc] init];
    _loads = [[NSMutableDictionary alloc] init];
    _started = [[NSMutableSet alloc] init];
    _zoomFactor = 1;
    return self;
}
- (void)dealloc {
    [self close];
    [_calls release]; [_entries release]; [_result release]; [_image release]; [_pdf release]; [_edgeColor release]; [_preloadScripts release];
    [_failure release]; [_userAgent release]; [_view release]; [_waiting release]; [_loads release];
    [_started release]; [_shownDocument release]; [_dataStore release]; [_webPreferences release];
    [super dealloc];
}

- (void)finish:(void (^)(BOOL gone))completion {
    if (!_late || _closed) { completion(_closed); return; }
    void (^waiting)(BOOL) = [[completion copy] autorelease];
    [_waiting addObject:waiting];
    nextTurn(^{
        if ([_waiting indexOfObjectIdenticalTo:waiting] == NSNotFound) return;   // close has answered it
        [_waiting removeObjectIdenticalTo:waiting];
        waiting(NO);
    });
}
- (NSError *)gone:(BOOL)gone {
    return gone ? [NSError errorWithDomain:@"StandInView" code:1 userInfo:nil] : nil;
}

- (NSString *)documentId { return _shownDocument; }
- (NSView *)view { return _view; }
- (BOOL)closed { return _closed; }
- (void)loadURL:(NSString *)url { SAY(@"loadURL: %@", url); [self replaceWith:url number:0]; }
- (void)loadURL:(NSString *)url number:(NSInteger)number {
    SAY(@"loadURL: %@ number: %ld", url, (long)number);
    [self replaceWith:url number:number];
}
- (void)replaceWith:(NSString *)url number:(NSInteger)number {
    BOOL valid = [NSURL URLWithString:url] != nil;
    if (valid) [self giveUp];
    if (!number || _closed) return;
    _loads[@(number)] = url;
    if (!valid) [self end:number later:NSURLErrorBadURL];
}
- (void)giveUp { for (NSNumber *number in [_loads allKeys]) [self end:[number integerValue] later:NSURLErrorCancelled]; }
- (void)end:(NSInteger)number later:(NSInteger)code {
    NSString *url = [[_loads[@(number)] retain] autorelease];
    [_loads removeObjectForKey:@(number)];
    [_started removeObject:@(number)];
    nextTurn(^{
        NSError *error = [NSError errorWithDomain:NSURLErrorDomain code:code userInfo:nil];
        if (!_closed) [self tellOf:number event:^{ [_delegate view:self didFailLoadOfURL:url error:error]; }];
    });
}
// As an engine does, it holds itself and the delegate meanwhile
- (void)tellOf:(NSInteger)number event:(void (^)(void))event {
    [[self retain] autorelease];
    [[(id)_delegate retain] autorelease];
    NSInteger outer = _eventLoadNumber;
    _eventLoadNumber = number;
    event();
    _eventLoadNumber = outer;
}
- (void)start:(NSInteger)number {
    if (number && (!_loads[@(number)] || [_started containsObject:@(number)]))
        [NSException raise:NSInvalidArgumentException format:@"load %ld can't start", (long)number];
    if (number) [_started addObject:@(number)];
    [self tellOf:number event:^{ [_delegate viewDidStartLoading:self]; }];
}
- (NSString *)end:(NSInteger)number url:(NSString *)url {
    if (!number) return url;
    NSString *its = [[_loads[@(number)] retain] autorelease];
    if (!its) [NSException raise:NSInvalidArgumentException format:@"load %ld has ended, or never began", (long)number];
    [_loads removeObjectForKey:@(number)];
    [_started removeObject:@(number)];
    return its;
}
- (void)finish:(NSInteger)number url:(NSString *)url {
    url = [self end:number url:url];
    [self tellOf:number event:^{ [_delegate view:self didFinishLoadOfURL:url]; }];
}
- (void)move:(NSInteger)number url:(NSString *)url {
    url = [self end:number url:url];
    [self tellOf:number event:^{ [_delegate view:self didNavigateInPageToURL:url]; }];
}
- (void)fail:(NSInteger)number url:(NSString *)url code:(NSInteger)code {
    url = [self end:number url:url];
    NSError *error = [NSError errorWithDomain:NSURLErrorDomain code:code userInfo:nil];
    [self tellOf:number event:^{ [_delegate view:self didFailLoadOfURL:url error:error]; }];
}
- (void)loadHTML:(NSString *)html baseURL:(NSURL *)base { SAY(@"loadHTML:"); }
- (void)reloadIgnoringCache:(BOOL)ignoringCache { SAY(@"reloadIgnoringCache: %d", ignoringCache); }
- (void)stop { SAY(@"stop"); [self giveUp]; }
- (void)reloadInFreshPage { SAY(@"reloadInFreshPage"); }
- (BOOL)moveTo:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)[_entries count]) return NO;
    _at = index;
    return YES;
}
- (BOOL)goBack { SAY(@"goBack"); return [self moveTo:_at - 1]; }
- (BOOL)goForward { SAY(@"goForward"); return [self moveTo:_at + 1]; }
- (BOOL)goToIndex:(NSInteger)index { SAY(@"goToIndex: %ld", (long)index); return [self moveTo:index]; }
- (void)clearHistory { SAY(@"clearHistory"); }
- (BOOL)canGoBack { return _at > 0; }
- (BOOL)canGoForward { return _at + 1 < (NSInteger)[_entries count]; }
- (NSString *)historyURL { return [_entries count] ? _entries[_at] : @""; }
- (NSString *)currentURL { return [self historyURL]; }
- (void)evaluate:(NSString *)script inFrame:(EHFrameRef *)frame world:(EHWorld)world
      completion:(void (^)(EHIPCPayload *result, NSError *error))completion {
    SAY(@"evaluate: %@ world: %ld%@", script, (long)world, frame ? [@" in " stringByAppendingString:[frame documentId]] : @"");
    [self finish:^(BOOL gone) { completion(gone || _failure ? nil : _result, [self gone:gone] ?: _failure); }];
}
- (void)pushMessage:(EHIPCPayload *)message toFrame:(EHFrameRef *)frame { SAY(@"pushMessage:"); }
- (void)find:(NSString *)text options:(NSDictionary *)options completion:(void (^)(BOOL found))completion {
    SAY(@"find: %@ options: %@", text, standInText(options));
    [self finish:^(BOOL gone) { completion(!gone && _found); }];
}
- (void)stopFind { SAY(@"stopFind"); }
- (void)performEditingCommand:(NSString *)command { SAY(@"performEditingCommand: %@", command); }
- (void)captureRect:(NSRect)rect completion:(void (^)(NSBitmapImageRep *image))completion {
    SAY(@"captureRect: %@", NSStringFromRect(rect));
    [self finish:^(BOOL gone) { completion(gone ? nil : _image); }];
}
- (void)edgeColorWithCompletion:(void (^)(NSColor *color))completion {
    SAY(@"edgeColor, frozen: %d", _frozen);
    NSColor *color = [[_edgeColor retain] autorelease];
    [self finish:^(BOOL gone) { completion(gone ? nil : color); }];
}
- (void)PDFWithOptions:(NSDictionary *)options completion:(void (^)(NSData *pdf, NSError *error))completion {
    SAY(@"PDFWithOptions: %@", standInText(options));
    [self finish:^(BOOL gone) { completion(gone ? nil : _pdf, [self gone:gone]); }];
}
- (void)printShowingPanel:(BOOL)showsPanel completion:(void (^)(BOOL printed))completion {
    SAY(@"printShowingPanel: %d", showsPanel);
    [self finish:^(BOOL gone) { completion(!gone && _printed); }];
}
- (void)noteFilePaths:(NSArray *)paths { SAY(@"noteFilePaths: %@", standInText(paths)); }
- (BOOL)pointDragsWindow:(NSPoint)windowPoint { return _dragsWindow; }
- (void)askToUnloadWithCompletion:(void (^)(BOOL mayClose))completion {
    SAY(@"askToUnload");
    BOOL stays = _stays;
    [self finish:^(BOOL gone) { completion(gone || !stays); }];
}
- (void)close {
    if (_closed) return;
    _closed = YES;
    SAY(@"close, delegate %@", _delegate ? @"set" : @"nil");
    [_loads removeAllObjects];
    NSArray *waiting = [[_waiting copy] autorelease];
    [_waiting removeAllObjects];
    for (void (^each)(BOOL) in waiting) each(YES);
    [_view removeFromSuperview];
}
@end

@implementation StandInEngine {
    NSMutableDictionary *_stores;
}
@synthesize reportsParsing = _reportsParsing, keepsApart = _keepsApart, refused = _refused, makesNone = _makesNone, delegate = _delegate, calls = _calls, late = _late, store = _store, lastView = _lastView;
- (id)initWithCalls:(NSMutableArray *)calls {
    if (!(self = [super init])) return nil;
    _calls = [calls retain];
    _store = [[StandInStore alloc] init];
    [_store setCalls:calls];
    _stores = [[NSMutableDictionary alloc] init];
    return self;
}
- (void)dealloc {
    [_calls release]; [_store release]; [_lastView release]; [_stores release]; [_refused release];
    [super dealloc];
}
- (StandInStore *)storeOf:(NSString *)partition {
    if ([partition length] && [partition isEqual:_refused]) return nil;
    if (![partition length] || !_keepsApart) return _store;
    if (!_stores[partition]) {
        StandInStore *store = [[[StandInStore alloc] init] autorelease];
        [store setCalls:_calls];
        [store setLate:_late];
        [store setName:[@"store " stringByAppendingString:partition]];
        _stores[partition] = store;
    }
    return _stores[partition];
}
- (void)setLate:(BOOL)late { _late = late; [_store setLate:late]; }
- (id<EHEngineView>)createViewWithConfiguration:(EHViewConfiguration *)configuration {
    NOTE(@"engine createView: %ld", (long)[configuration viewId]);
    if ([configuration openRequest]) {
        NOTE(@"engine child request");
        for (EHPreloadScript *script in [configuration preloadScripts]) NOTE(@"engine initial child preload %@", [script source]);
    }
    if (_makesNone) return nil;
    [_lastView release];
    _lastView = [[StandInView alloc] initWithConfiguration:configuration calls:_calls late:_late];
    return _lastView;
}
- (id<EHEngineDataStore>)dataStoreForPartition:(NSString *)partition {
    NOTE(@"engine dataStoreForPartition: %@", standInText(partition));
    return [self storeOf:partition];
}
- (void)completeSchemeRequest:(NSNumber *)requestId with:(NSDictionary *)response {
    NOTE(@"engine completeSchemeRequest: %@ with: %@", requestId, standInText(response));
}
@end

@implementation StandInMainProcess
@synthesize delegate = _delegate, calls = _calls, late = _late, answer = _answer, syncReply = _syncReply;
- (void)dealloc { [_calls release]; [_answer release]; [_syncReply release]; [super dealloc]; }
- (BOOL)startWithEntry:(NSString *)entry values:(NSDictionary *)values error:(NSError **)error { return YES; }
- (void)emit:(NSString *)name payload:(NSDictionary *)payload { NOTE(@"app told %@ %@", name, standInText(payload)); }
- (id)callSync:(NSString *)method payload:(NSDictionary *)payload timeout:(NSTimeInterval)timeout {
    NOTE(@"app asked %@ %@ within %g s", method, standInText(payload), timeout);
    return _answer ? _answer(method, payload) : nil;
}
- (void)sendMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame { NOTE(@"app sent a message"); }
- (void)sendSyncMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame timeout:(NSTimeInterval)timeout
                  reply:(void (^)(EHIPCPayload *reply))reply {
    NOTE(@"app sent a synchronous message, %g s", timeout);
    whenDue(_late, ^{ reply(_syncReply); });
}
- (void)stopWithCompletion:(void (^)(int status))completion {
    NOTE(@"app stop");
    whenDue(_late, ^{ completion(0); });
}
@end
