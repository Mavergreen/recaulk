// spec: engine_host.h
#import <netinet/in.h>
#import <sys/socket.h>
#import <sys/time.h>
#import "engine_host.h"

NSString *gServer, *gDirectory;
NSMutableArray *gOutside;
const char *gCase = "main";
int gFailures, gChecks;
char gFirstFailure[200];
const char *gNotRun, *gNoPass;
BOOL (*gMacIsFull)(void);
static const char *const kFull = "launchd can start no page here now";
BOOL gDefers;
id<EHEngine> gEngine;
const EHForms *gForms;
NSMutableArray *gPrinted;
NSArray *gPanelURLs;

BOOL turn(NSTimeInterval seconds, BOOL (^done)(void)) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!(done && done()) && [end timeIntervalSinceNow] > 0)
        @autoreleasepool { CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false); }
    return done && done();
}

BOOL waitFor(BOOL (^done)(void)) {
    if (turn(10, done)) return YES;
    NSDate *late = [NSDate date];
    if (gMacIsFull && turn(50, done)) {
        printf("  %s: late, after %.1f s\n", gCase, 10 - [late timeIntervalSinceNow]);
        return YES;
    }
    if (gMacIsFull && gMacIsFull()) gNotRun = kFull;
    checkFailed(__FILE__, __LINE__, "waitFor", gMacIsFull ? @"it did not come in 60 s" : @"it did not come in 10 s");
    return NO;
}

void checkFailed(const char *file, int line, const char *what, NSString *details) {
    if (gNotRun == kFull) { printf("%s: %d: %s: not counted, as %s\n", gCase, line, what, kFull); return; }
    static const char *last;
    const char *slash = strrchr(file, '/');
    if (last != gCase) {
        last = gCase;
        snprintf(gFirstFailure, sizeof gFirstFailure, "%s:%d: %s", slash ? slash + 1 : file, line, what);
    }
    gFailures++;
    printf("%s: %s:%d: %s: %s\n", gCase, slash ? slash + 1 : file, line, what, [details UTF8String]);
}

id keep(id object) {
    static const char *kept;
    static NSMutableArray *objects;
    if (!objects) objects = [[NSMutableArray alloc] init];
    if (kept != gCase) [objects removeAllObjects];   // an earlier case's
    kept = gCase;
    if (object) [objects addObject:object];
    return object;
}

void letPass(NSTimeInterval seconds) { turn(seconds, nil); }

#pragma mark - The host's end

@implementation Host
- (id)init {
    if (!(self = [super init])) return nil;
    events = [[NSMutableArray alloc] init];
    messages = [[NSMutableArray alloc] init];
    frames = [[NSMutableArray alloc] init];
    requests = [[NSMutableArray alloc] init];
    loads = [[NSMutableArray alloc] init];
    forResponse = EHPolicyAllow;
    return self;
}
- (void)dealloc {
    [events release]; [messages release]; [frames release]; [finishedURL release]; [failedURL release];
    [failure release]; [openURL release]; [openFrameName release]; [files release];
    [onMessage release]; [onStart release];
    [onFinish release]; [onSync release]; [onDialog release]; [onOpen release]; [onMenu release]; [onNavigate release];
    [onChoose release]; [requests release]; [loads release]; [onRequest release]; [onStage release];
    [super dealloc];
}
- (NSUInteger)count:(NSString *)event {
    return [[events indexesOfObjectsPassingTest:^BOOL(id name, NSUInteger i, BOOL *stop) {
        return [name isEqual:event]; }] count];
}
- (void)note:(NSString *)event of:(id<EHEngineView>)view {
    [loads addObject:[NSString stringWithFormat:@"%@ %ld", event, (long)[view eventLoadNumber]]];
}
- (void)view:(id<EHEngineView>)view didReceiveMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame {
    NSString *text = gForms->textOf(message);
    if (!text) return;
    [events addObject:@"message"];
    [messages addObject:text];
    [frames addObject:frame];
    if (onMessage) onMessage(view, text);
}
- (void)view:(id<EHEngineView>)view answerSyncMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame
       reply:(void (^)(EHIPCPayload *reply))reply {
    NSString *text = gForms->textOf(message);
    if (!text) { reply(nil); return; }
    [events addObject:@"sync"];
    [messages addObject:text];
    [frames addObject:frame];
    if (onSync) onSync(view, text, reply); else reply(nil);
}
- (void)view:(id<EHEngineView>)view preloadFailed:(NSString *)message { [events addObject:@"preloadFailed"]; }
- (void)viewDidStartLoading:(id<EHEngineView>)view {
    [events addObject:@"start"];
    [self note:@"start" of:view];
    if (onStart) onStart(view);
}
- (void)view:(id<EHEngineView>)view didCommitURL:(NSString *)url {
    [events addObject:@"commit"];
    [self note:@"commit" of:view];
}
- (void)view:(id<EHEngineView>)view didNavigateInPageToURL:(NSString *)url {
    [events addObject:@"inPage"];
    [self note:@"inPage" of:view];
}
- (void)view:(id<EHEngineView>)view willRedirectToURL:(NSString *)url { [events addObject:@"redirect"]; }
- (void)view:(id<EHEngineView>)view didFinishLoadOfURL:(NSString *)url {
    [events addObject:@"finish"];
    [self note:@"finish" of:view];
    [finishedURL release]; finishedURL = [url copy];
    if (onFinish) onFinish(view);
}
- (void)view:(id<EHEngineView>)view didFailLoadOfURL:(NSString *)url error:(NSError *)error {
    [events addObject:@"fail"];
    [self note:@"fail" of:view];
    [failedURL release]; failedURL = [url copy];
    [failure release]; failure = [error retain];
}
- (void)view:(id<EHEngineView>)view didChangeTitle:(NSString *)title {
    [events addObject:[@"title " stringByAppendingString:title]];
}
- (void)view:(id<EHEngineView>)view didChangeFavicons:(NSArray *)urls { [events addObject:@"favicons"]; }
- (void)view:(id<EHEngineView>)view pageProcessGone:(NSString *)reason { [events addObject:@"gone"]; }
- (void)view:(id<EHEngineView>)view decideNavigationToURL:(NSString *)url isMainFrame:(BOOL)isMainFrame
    decision:(void (^)(EHPolicy policy))decision {
    if (onNavigate) onNavigate(view, decision); else decision(EHPolicyAllow);
}
- (void)view:(id<EHEngineView>)view decideResponse:(NSURLResponse *)response canShow:(BOOL)canShow
    decision:(void (^)(EHPolicy policy))decision { decision(forResponse); }
- (id<EHEngineView>)view:(id<EHEngineView>)view openRequested:(EHOpenRequest *)request {
    [events addObject:@"open"];
    [openURL release]; openURL = [[request url] copy];
    [openFrameName release]; openFrameName = [[request frameName] copy];
    openViaLink = [request viaLink];
    CHECK([[request opener] viewId] == [view viewId]);
    if (onOpen) onOpen(view);
    return nil;
}
- (void)view:(id<EHEngineView>)view filesEntering:(NSArray *)paths {
    [events addObject:@"files"];
    [files release]; files = [paths copy];
}
- (void)view:(id<EHEngineView>)view runDialog:(NSString *)kind text:(NSString *)text
    decision:(void (^)(BOOL accepted))decision {
    [events addObject:[NSString stringWithFormat:@"%@ %@", kind, text]];
    if (onDialog) onDialog(view, decision); else decision(NO);
}
- (void)view:(id<EHEngineView>)view chooseFiles:(NSDictionary *)options decision:(void (^)(NSArray *paths))decision {
    if (onChoose) onChoose(view, options, decision); else decision(nil);
}
- (void)view:(id<EHEngineView>)view decidePermission:(NSString *)permission from:(EHFrameRef *)frame
    decision:(void (^)(BOOL allow))decision { decision(NO); }
- (NSArray *)view:(id<EHEngineView>)view menuItemsForContext:(NSDictionary *)context defaults:(NSArray *)items {
    [events addObject:@"menu"];
    if (onMenu) onMenu(view);
    return items;
}
- (void)viewWantsToClose:(id<EHEngineView>)view { [events addObject:@"wantsToClose"]; }
- (void)view:(id<EHEngineView>)view console:(NSDictionary *)entry { NSLog(@"console: %@", entry); }
- (void)view:(id<EHEngineView>)view decideRequest:(NSURLRequest *)request stage:(NSString *)stage
     details:(NSDictionary *)details decision:(void (^)(NSURLRequest *request))decision {
    if (intercepts) [requests addObject:@[stage, details]];
    decision(onRequest ? onRequest(view, request, stage, details) : request);
    decision(nil);   // a second answer is none
}
- (void)view:(id<EHEngineView>)view request:(NSString *)stage details:(NSDictionary *)details {
    if (intercepts) [requests addObject:@[stage, details]];
    if (onStage) onStage(view, stage);
}
// The stages that name a URL, in order
- (NSArray *)stagesOf:(NSString *)url {
    NSMutableArray *stages = [NSMutableArray array];
    for (NSArray *pair in requests) if ([pair[1][@"url"] isEqual:url]) [stages addObject:pair[0]];
    return stages;
}
- (NSDictionary *)detailsOf:(NSString *)stage url:(NSString *)url {
    for (NSArray *pair in requests) if ([pair[0] isEqual:stage] && [pair[1][@"url"] isEqual:url]) return pair[1];
    return nil;
}
@end

@implementation PlainHost
- (BOOL)respondsToSelector:(SEL)selector {
    return selector != @selector(view:menuItemsForContext:defaults:) && selector != @selector(viewWantsToClose:)
        && selector != @selector(view:decideRequest:stage:details:decision:) && selector != @selector(view:request:details:)
        && [super respondsToSelector:selector];
}
@end

NSString *const kUnit =
    @"const { ipcRenderer, contextBridge, webUtils } = require('electron');\n"
    "let got = '';\n"
    "ipcRenderer.on('unit', (event, text) => { got += text; });\n"
    "const unit = {\n"
    "  send: (text) => { ipcRenderer.send('unit', text); },\n"
    "  sendSync: (text) => {\n"
    "    let answer;\n"
    "    try { answer = ipcRenderer.sendSync('unit', text); } catch (e) { /* none came */ }\n"
    "    return answer === undefined ? null : answer;\n"
    "  },\n"
    "  got: () => got,\n"
    "  pathFor: (file) => webUtils.getPathForFile(file),\n"
    "};\n"
    "contextBridge.exposeInMainWorld('unit', unit);\n";

EHPreloadScript *preloadScript(NSString *source) {
    EHPreloadScript *script = [[[EHPreloadScript alloc] init] autorelease];
    [script setSource:source];
    [script setWorld:EHWorldPreload];
    return script;
}
NSArray *preloads(NSArray *sources) {
    NSMutableArray *scripts = [NSMutableArray array];
    if (gForms->runtime) [scripts addObject:preloadScript(gForms->runtime())];
    for (NSString *source in sources) [scripts addObject:preloadScript(source)];
    return scripts;
}
id<EHEngineView> viewWith(Host *host, NSInteger viewId, NSArray *scripts) {
    EHViewConfiguration *configuration = [[[EHViewConfiguration alloc] init] autorelease];
    [configuration setViewId:viewId];
    [configuration setFrame:NSMakeRect(0, 0, 300, 200)];
    [configuration setDelegate:host];
    [configuration setPreloadScripts:scripts];
    return [gEngine createViewWithConfiguration:configuration];
}
id<EHEngineView> viewFor(Host *host, NSInteger viewId, NSString *preload) {
    return viewWith(host, viewId, preload ? @[preloadScript(preload)] : nil);
}
id<EHEngineView> unitView(Host *host, NSInteger viewId, NSString *more) {
    return viewWith(host, viewId, preloads(@[[kUnit stringByAppendingString:more ?: @""]]));
}

NSString *served(NSString *path) { return [gServer stringByAppendingString:path]; }

void begin(id<EHEngineView> view, NSString *name, NSString *html) {
    [view loadHTML:html baseURL:[NSURL URLWithString:[kBase stringByAppendingString:name]]];
}

void load(Host *host, id<EHEngineView> view, NSString *name, NSString *html) {
    NSUInteger before = [host count:@"finish"];
    begin(view, name, html);
    CHECK(waitFor(^BOOL { return [host count:@"finish"] > before; }), @"%@ did not load: %@", name, host->events);
}

// What a script gives, as the engine's evaluate: reports it
NSString *value(id<EHEngineView> view, NSString *script) {
    __block NSString *given = nil;
    __block int times = 0;
    [view evaluate:script inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {
        times++;
        given = result ? [gForms->resultOf(result) retain] : nil;
    }];
    waitFor(^BOOL { return times > 0; });
    CHECK(times == 1, @"%d completions", times);
    return [given autorelease];
}

// After a close, nothing more may come: long enough for what a page still had to do
void quiet(Host *host, id<EHEngineView> view) {
    NSArray *before = [[host->events copy] autorelease];
    if ([view closed] && gForms->poke) gForms->poke(view);
    letPass(0.3);
    CHECK([host->events isEqual:before], @"%@, then %@", before, host->events);
}

// Loads this address, and returns once it has finished. Another load may finish first: clearHistory may begin one.
void show(Host *host, id<EHEngineView> view, NSString *url) {
    NSUInteger before = [host count:@"finish"];
    [view loadURL:url];
    CHECK(waitFor(^BOOL { return [host count:@"finish"] > before && [host->finishedURL isEqual:url]; }), @"%@ did not load: %@",
          url, host->events);
}

@implementation Drag
- (NSPasteboard *)draggingPasteboard { return pasteboard; }
@end
@implementation FullDrag
- (NSWindow *)draggingDestinationWindow { return nil; }
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy; }
- (NSPoint)draggingLocation { return NSMakePoint(10, 10); }
- (id)draggingSource { return nil; }
- (NSInteger)draggingSequenceNumber { return 1; }
- (NSInteger)numberOfValidItemsForDrop { return 1; }
- (void)setNumberOfValidItemsForDrop:(NSInteger)number {}
- (NSDraggingFormation)draggingFormation { return NSDraggingFormationDefault; }
- (void)setDraggingFormation:(NSDraggingFormation)formation {}
- (BOOL)animatesToDestination { return NO; }
- (void)setAnimatesToDestination:(BOOL)animates {}
- (NSImage *)draggedImage { return nil; }
- (NSPoint)draggedImageLocation { return NSZeroPoint; }
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)options forView:(NSView *)view classes:(NSArray *)classes
    searchOptions:(NSDictionary *)search usingBlock:(void (^)(NSDraggingItem *item, NSInteger index, BOOL *stop))block {}
@end

NSView *destination(NSView *view) {
    if ([[view registeredDraggedTypes] count]) return view;
    for (NSView *each in [view subviews]) {
        NSView *found = destination(each);
        if (found) return found;
    }
    return nil;
}

NSURLRequest *requestFor(NSString *url) { return [NSURLRequest requestWithURL:[NSURL URLWithString:url]]; }

// The address of a page that never answers: something listens there, and takes no connection. close(*listening) ends it.
NSString *silentURL(int *listening) {
    struct sockaddr_in address = {.sin_len = sizeof address, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t size = sizeof address;
    *listening = socket(AF_INET, SOCK_STREAM, 0);
    CHECK(bind(*listening, (struct sockaddr *)&address, size) == 0 && listen(*listening, 5) == 0
          && getsockname(*listening, (struct sockaddr *)&address, &size) == 0);
    return [NSString stringWithFormat:@"http://127.0.0.1:%d/silent", ntohs(address.sin_port)];
}

// On a port that was free a moment ago
NSString *nobodysURL(void) {
    struct sockaddr_in address = {.sin_len = sizeof address, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t size = sizeof address;
    int s = socket(AF_INET, SOCK_STREAM, 0);
    CHECK(bind(s, (struct sockaddr *)&address, size) == 0 && getsockname(s, (struct sockaddr *)&address, &size) == 0);
    close(s);
    return [NSString stringWithFormat:@"http://127.0.0.1:%d/none", ntohs(address.sin_port)];
}

// A file of this program's own, whose name is the last part, with this text and this time
NSString *datedFile(NSString *place, NSString *text, time_t modified) {
    NSString *path = [gDirectory stringByAppendingPathComponent:place];
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    struct timeval times[2] = {{modified, 0}, {modified, 0}};
    CHECK([text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL] && utimes([path UTF8String], times) == 0,
          @"%@", path);
    return path;
}

#pragma mark - What is never shown, or printed

@implementation FakePrint
- (void)setShowsPrintPanel:(BOOL)flag { [gPrinted addObject:@(flag)]; }
- (BOOL)runOperation {
    BOOL panel = [[gPrinted lastObject] isEqual:@YES];
    [gPrinted addObject:@"run"];
    return panel;
}
@end

@interface NSPrintOperation (Engine)
+ (id)standIn_printOperationWithView:(NSView *)view;
@end

@implementation NSPrintOperation (Engine)
+ (id)standIn_printOperationWithView:(NSView *)view { return [[FakePrint new] autorelease]; }
@end

@interface FakePanel : NSObject
@end

@implementation FakePanel
- (void)setCanChooseFiles:(BOOL)flag {}
- (void)setCanChooseDirectories:(BOOL)flag {}
- (void)setAllowsMultipleSelection:(BOOL)flag {}
- (NSInteger)runModal { return gPanelURLs ? NSFileHandlingPanelOKButton : NSFileHandlingPanelCancelButton; }
- (NSArray *)URLs { return gPanelURLs; }
@end

@interface NSOpenPanel (Engine)
+ (id)standIn_openPanel;
@end

@implementation NSOpenPanel (Engine)
+ (id)standIn_openPanel { return [[FakePanel new] autorelease]; }
@end

@implementation Owner
- (id)init { if ((self = [super init])) schemeRequests = [[NSMutableArray alloc] init]; return self; }
- (void)dealloc { [schemeRequests release]; [download release]; [from release]; [super dealloc]; }
- (void)engine:(id<EHEngine>)engine startedSchemeRequest:(NSDictionary *)request {
    @synchronized (self) {
        [schemeRequests addObject:request];
        askedOnMain |= [NSThread isMainThread];
    }
}
- (void)engine:(id<EHEngine>)engine startedDownload:(id<EHEngineDownload>)begun inView:(id<EHEngineView>)view {
    started++;
    [download release]; download = [begun retain];
    [from release]; from = [view retain];
    [begun setDelegate:fetcher];
}
@end

#pragma mark - Downloads

@implementation Fetcher
- (id)init { if ((self = [super init])) events = [[NSMutableArray alloc] init]; return self; }
- (void)dealloc {
    [events release]; [path release]; [name release]; [later release]; [onDecide release]; [response release]; [failure release];
    [super dealloc];
}
- (void)note:(NSString *)event { if (![events containsObject:event]) [events addObject:event]; }
- (BOOL)ended { return [events containsObject:@"finish"] || [events containsObject:@"fail"]; }
- (void)downloadDidBegin:(id<EHEngineDownload>)download { [self note:@"begin"]; }
- (void)download:(id<EHEngineDownload>)download didReceiveResponse:(NSURLResponse *)given {
    [self note:@"response"];
    [response release]; response = [given retain];
}
- (void)download:(id<EHEngineDownload>)download didReceiveBytes:(NSUInteger)length {
    [self note:@"bytes"];
    bytes += length;
}
- (void)download:(id<EHEngineDownload>)download decideDestinationForName:(NSString *)suggested
        decision:(void (^)(NSString *path, BOOL overwrite))decision {
    [self note:@"decide"];
    [name release]; name = [suggested copy];
    if (onDecide) onDecide(download);
    if (holds) { later = [decision copy]; return; }
    decision(path, overwrite);
    decision(@"/nonexistent/second", NO);   // a second answer is none
}
- (void)downloadDidFinish:(id<EHEngineDownload>)download { [self note:@"finish"]; }
- (void)download:(id<EHEngineDownload>)download didFailWithError:(NSError *)error {
    [self note:@"fail"];
    [failure release]; failure = [error retain];
}
@end

Fetcher *fetcherTo(NSString *file) {
    Fetcher *fetcher = [[Fetcher new] autorelease];
    fetcher->path = [[gDirectory stringByAppendingPathComponent:file] retain];
    return fetcher;
}

// spec: this machine may be someone's desktop -- no download here reads or writes cookies
NSMutableURLRequest *fetchRequest(NSString *name) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:served(name)]
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:10];
    [request setHTTPShouldHandleCookies:NO];
    return request;
}

id<EHEngineDownload> fetch(NSString *name, Fetcher *fetcher) {
    id<EHEngineDownload> download = [[gEngine dataStoreForPartition:nil] downloadRequest:fetchRequest(name)];
    CHECK([[download url] isEqual:served(name)], @"%@", [download url]);
    CHECK([fetcher->events count] == 0);
    [download setDelegate:fetcher];
    return download;
}

NSData *wholeFile(void) {   // slow_server.py's
    NSMutableData *data = [NSMutableData data];
    for (int i = 0; i < 64 * 1024; i++) {
        char line[16];
        [data appendBytes:line length:(NSUInteger)snprintf(line, sizeof line, "%07d\n", i)];
    }
    return data;
}

NSData *fileAt(NSString *path) { return [NSData dataWithContentsOfFile:path]; }

#pragma mark - Cookies

NSArray *cookiesFor(NSDictionary *filter) {
    __block NSArray *found = nil;
    [[gEngine dataStoreForPartition:nil] cookiesMatching:filter completion:^(NSArray *cookies) { found = [cookies retain]; }];
    CHECK(waitFor(^BOOL { return found != nil; }));
    return [found autorelease];
}

// Set, get by URL, name and domain, change, remove; and what the observer hears of each
void useCookies(void) {
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    NSMutableArray *changes = [NSMutableArray array];
    __block int answered = 0;
    __block NSString *failure = nil;
    void (^set)(NSDictionary *) = ^(NSDictionary *details) {
        int before = answered;
        if (!before && gForms->traceCookie) gForms->traceCookie("before");
        [store setCookie:details completion:^(NSString *error) { answered++; failure = keep(error); }];
        if (!before && gForms->traceCookie) gForms->traceCookie("set");
        CHECK(waitFor(^BOOL { return answered > before; }) && answered == before + 1);
        if (!before && gForms->traceCookie) gForms->traceCookie(answered > before ? "completion" : "timeout");
    };
    // the one change that the observer is told of, once, since the last call
    NSDictionary *(^change)(void) = ^NSDictionary * {
        waitFor(^BOOL { return [changes count] > 0; });
        letPass(0.2);
        CHECK([changes count] == 1, @"%lu changes", (unsigned long)[changes count]);
        NSDictionary *one = [[[changes firstObject] retain] autorelease];
        [changes removeAllObjects];
        return one;
    };
    [store setCookieObserver:^(NSDictionary *one) { [changes addObject:one]; }];
    [store setCookieObserver:^(NSDictionary *one) { [changes addObject:one]; }];   // instead of the first, not as well
    set(@{@"url": @"http://unit.invalid/", @"name": @"one", @"value": @"1"});
    CHECK(!failure, @"%@", failure);
    NSDictionary *told = change();
    CHECK([told[@"cause"] isEqual:@"explicit"] && [told[@"removed"] isEqual:@NO] && [told[@"cookie"][@"value"] isEqual:@"1"]);
    set(@{@"url": @"http://unit.invalid/", @"name": @"one", @"value": @"2"});
    // WebKit1's engine says it in one, WKWebView's as Electron does: the old one goes, the new one comes. EHEngine.h setCookieObserver:
    waitFor(^BOOL { return [[changes lastObject][@"cookie"][@"value"] isEqual:@"2"]; });
    BOOL inTwo = [changes count] == 2;
    if (inTwo) {
        told = changes[0];
        CHECK([told[@"cause"] isEqual:@"overwrite"] && [told[@"removed"] isEqual:@YES] && [told[@"cookie"][@"value"] isEqual:@"1"]);
        [changes removeObjectAtIndex:0];
    }
    told = change();
    CHECK([told[@"cause"] isEqual:inTwo ? @"explicit" : @"overwrite"] && [told[@"removed"] isEqual:@NO] && [told[@"cookie"][@"value"] isEqual:@"2"]);
    NSNumber *then = @(floor([[NSDate date] timeIntervalSince1970]) + 300 * 86400);   // WebKit keeps none for more than 400 days
    set(@{@"url": @"http://unit.invalid/", @"name": @"two", @"value": @"3", @"expirationDate": then});
    change();
    set(@{@"value": @"it names no site"});
    CHECK(failure != nil && [changes count] == 0, @"%lu changes", (unsigned long)[changes count]);

    CHECK([cookiesFor(@{@"url": @"http://unit.invalid/"}) count] == 2);
    CHECK([cookiesFor(@{@"url": @"http://other.invalid/"}) count] == 0);
    CHECK([cookiesFor(@{@"domain": @"unit.inv"}) count] == 2);
    NSArray *two = cookiesFor(@{@"url": @"http://unit.invalid/", @"name": @"two"});
    CHECK([two count] == 1 && [two[0][@"domain"] isEqual:@"unit.invalid"] && [two[0][@"path"] isEqual:@"/"]
          && [two[0][@"session"] isEqual:@NO] && [two[0][@"expirationDate"] isEqual:then], @"%lu matches", (unsigned long)[two count]);

    __block int removed = 0;
    [store removeCookieNamed:@"one" url:@"http://unit.invalid/" completion:^{ removed++; }];
    CHECK(waitFor(^BOOL { return removed > 0; }) && removed == 1);
    told = change();
    CHECK([told[@"removed"] isEqual:@YES] && [told[@"cookie"][@"name"] isEqual:@"one"]);
    CHECK([cookiesFor(@{@"url": @"http://unit.invalid/"}) count] == 1);
    __block int cleared = 0;
    [store clearData:@[@"cookies"] origin:@"http://other.invalid" completion:^{ cleared++; }];
    CHECK(waitFor(^BOOL { return cleared == 1; }) && [cookiesFor(@{@"url": @"http://unit.invalid/"}) count] == 1);
    [store clearData:@[@"cookies"] origin:@"http://unit.invalid" completion:^{ cleared++; }];
    CHECK(waitFor(^BOOL { return cleared == 2; }) && [cookiesFor(@{@"url": @"http://unit.invalid/"}) count] == 0);
    change();
    [store setCookieObserver:^(NSDictionary *one) { [changes addObject:one]; [store setCookieObserver:nil]; }];
    set(@{@"url": @"http://unit.invalid/", @"name": @"last", @"value": @"1"});
    change();
    [store removeCookieNamed:@"last" url:@"http://unit.invalid/" completion:^{}];
    set(@{@"url": @"http://unit.invalid/", @"name": @"unheard", @"value": @"1"});
    [store removeCookieNamed:@"unheard" url:@"http://unit.invalid/" completion:^{ removed++; }];
    letPass(0.3);
    CHECK(removed == 2 && [changes count] == 0, @"%lu changes", (unsigned long)[changes count]);
}
