// The cases for WKWebView only. Those at the top need no engine of ours: they measure what the engine is built on.
#import "EHWKImports.h"
#import "engine_host.h"

// This program links nothing of WKWebView's, so a class is looked up; nil where WebKit lacks it
#define LOOKED_UP(class) NSClassFromString(@#class)

id<EHEngine> makeWKEngine(void) { return nil; }   // there is none yet

// Notes what a view tells of, in order: "commit", "finish", "fail" and the text of each prompt()
@interface Watcher : NSObject <WKNavigationDelegate, WKUIDelegate> { @public NSMutableArray *told; }
@end
@implementation Watcher
- (id)init { if ((self = [super init])) told = [[NSMutableArray alloc] init]; return self; }
- (void)dealloc { [told release]; [super dealloc]; }
- (NSUInteger)count:(NSString *)what { return [[told indexesOfObjectsPassingTest:^BOOL(id each, NSUInteger i, BOOL *stop) {
    return [each isEqual:what]; }] count]; }
- (void)webView:(WKWebView *)webView didCommitNavigation:(WKNavigation *)navigation { [told addObject:@"commit"]; }
- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation { [told addObject:@"finish"]; }
- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [told addObject:[NSString stringWithFormat:@"fail %@", error]];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView { [told addObject:@"gone"]; }
- (void)webView:(WKWebView *)webView runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt defaultText:(NSString *)text
    initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSString *result))handler {
    [told addObject:prompt];
    handler(@"yes");
}
@end

// In no window, with a store that keeps nothing. scripts: WKUserScripts
static WKWebView *plainView(Watcher *watcher, NSArray *scripts) {
    WKWebViewConfiguration *configuration = [[LOOKED_UP(WKWebViewConfiguration) new] autorelease];
    [configuration setWebsiteDataStore:[LOOKED_UP(WKWebsiteDataStore) nonPersistentDataStore]];
    for (WKUserScript *script in scripts) [[configuration userContentController] addUserScript:script];
    WKWebView *view = [[[LOOKED_UP(WKWebView) alloc] initWithFrame:NSMakeRect(0, 0, 300, 200) configuration:configuration] autorelease];
    [view setNavigationDelegate:watcher];
    [view setUIDelegate:watcher];
    return view;
}
static void closePlain(WKWebView *view) {
    [view setNavigationDelegate:nil];
    [view setUIDelegate:nil];
    [view _close];
}

// The plan's F4. If this can't be, no other case can run here: it would need a window.
void windowless_page(void) {
    if (!LOOKED_UP(WKWebView)) { gNotRun = gNoPass = "this WebKit has no WKWebView"; return; }
    Watcher *watcher = [[Watcher new] autorelease];
    WKWebView *view = plainView(watcher, nil);
    [view loadHTMLString:@"<body style='background:#ff0000'><script>setTimeout(function () { prompt('timer ' + document.visibilityState); }, 50);"
        "requestAnimationFrame(function () { prompt('frame'); })</script></body>" baseURL:[NSURL URLWithString:kBase]];
    BOOL (^timer)(void) = ^BOOL { return [watcher count:@"timer hidden"] || [watcher count:@"timer visible"]; };
    BOOL ran = turn(10, ^BOOL { return timer() && [watcher count:@"finish"]; });
    __block NSImage *image = nil;
    __block int times = 0;
    [view takeSnapshotWithConfiguration:nil completionHandler:^(NSImage *given, NSError *error) {
        times++;
        image = [given retain];
        if (error) printf("  snapshot: %s\n", [[error description] UTF8String]);
    }];
    turn(10, ^BOOL { return times > 0; });
    NSBitmapImageRep *pixels = image ? [NSBitmapImageRep imageRepWithData:[image TIFFRepresentation]] : nil;
    NSColor *color = [[pixels colorAtX:[pixels pixelsWide] / 2 y:[pixels pixelsHigh] / 2] colorUsingColorSpaceName:NSDeviceRGBColorSpace];
    BOOL drawn = color && [color redComponent] > 0.9 && [color blueComponent] < 0.2;
    printf("  told: %s; snapshot %ld x %ld of %s\n", [[watcher->told componentsJoinedByString:@", "] UTF8String], (long)[pixels pixelsWide],
           (long)[pixels pixelsHigh], [[color description] UTF8String]);
    if (!ran || !drawn) gNotRun = gNoPass = "a WKWebView in no window doesn't run or draw a page here";
    [image release];
    closePlain(view);
}

void windowless_pdf(void) {
    Watcher *watcher = [[Watcher new] autorelease];
    WKWebView *view = plainView(watcher, nil);
    [view loadHTMLString:@"<body>word</body>" baseURL:nil];
    CHECK(waitFor(^BOOL { return [watcher count:@"finish"] > 0; }), @"%@", watcher->told);
    __block int times = 0;
    __block NSData *pdf = nil;
    [view createPDFWithConfiguration:nil completionHandler:^(NSData *given, NSError *error) { times++; pdf = [given retain]; }];
    CHECK(waitFor(^BOOL { return times > 0; }));
    CHECK([pdf length] > 4 && memcmp([pdf bytes], "%PDF", 4) == 0, @"%lu bytes", (unsigned long)[pdf length]);
    [pdf release];
    closePlain(view);
}

// The plan's F1: a script in a world of its own calls prompt() at document start. The host has been told of the commit by
// then, and no script of the page has run.
void commit_before_claim(void) {
    Watcher *watcher = [[Watcher new] autorelease];
    WKUserScript *script = [[[LOOKED_UP(WKUserScript) alloc] initWithSource:
        @"prompt('claim'); addEventListener('pageshow', function (e) { if (e.persisted) prompt('claim again'); });"
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES
        inContentWorld:[LOOKED_UP(WKContentWorld) worldWithName:@"recaulk-preload"]] autorelease];
    WKWebView *view = plainView(watcher, @[script]);
    NSArray *(^loaded)(void) = ^NSArray * {   // what it told of one load
        CHECK(waitFor(^BOOL { return [watcher count:@"finish"] > 0; }), @"%@", watcher->told);
        NSArray *told = [[watcher->told copy] autorelease];
        [watcher->told removeAllObjects];
        return told;
    };
    for (int i = 0; i < 10; i++) {   // two sites in turn, so that the page's process changes too
        [view loadHTMLString:@"<script>prompt('page')</script>" baseURL:[NSURL URLWithString:kBase]];
        NSArray *told = loaded();
        CHECK([told isEqual:(@[@"commit", @"claim", @"page", @"finish"])], @"%@", told);
        [view loadRequest:requestFor(served([NSString stringWithFormat:@"page?%d", i]))];
        told = loaded();
        CHECK([told isEqual:(@[@"commit", @"claim", @"finish"])], @"%@", told);
    }
    [view loadRequest:requestFor(served(@"page?next"))];
    loaded();
    [view goBack];
    NSArray *told = loaded();
    BOOL kept = [told containsObject:@"claim again"];
    printf("  the page gone back to was %s\n", kept ? "kept" : "loaded again");
    CHECK([told isEqual:(@[@"commit", kept ? @"claim again" : @"claim", @"finish"])], @"%@", told);
    closePlain(view);
}
