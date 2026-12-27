// platform: 10.9 x86_64 with Aqua WebKit -- WKWebViews in no window, with stores that keep nothing
// spec: electron/runtime/host/EHWKView.m, "Loading" -- which navigation an event is about, whatever came between
//
//   usage: wk_loads PORT DIR [CASE...]
//     PORT  slow_server.py's; DIR  a scratch directory, which is also this program's home
//     WK_LOADS_SEED=N  other orders for at_random than the usual ones
//   Prints "CASE wk NAME PASS", or FAIL and why. Exit 0: none failed.
#import <objc/runtime.h>
#import "engine_host.h"
#import "faults.h"
#import "wk_scripts.h"

#pragma mark - Helpers

// Notes the addresses that events name, and asks onDecide about each request
@interface Hearer : Host {
@public
    NSMutableArray *told;    // "finish 3 ADDRESS"
    void (^onDecide)(id<EHEngineView> view, NSString *url, BOOL isMainFrame, void (^decision)(EHPolicy));
}
@end
@implementation Hearer
- (id)init { if ((self = [super init])) told = [[NSMutableArray alloc] init]; return self; }
- (void)dealloc { [told release]; [onDecide release]; [super dealloc]; }
- (void)tell:(NSString *)what of:(id<EHEngineView>)view url:(NSString *)url { [told addObject:[NSString stringWithFormat:@"%@ %ld %@", what, (long)[view eventLoadNumber], url]]; }
- (void)view:(id<EHEngineView>)view didCommitURL:(NSString *)url { [self tell:@"commit" of:view url:url]; [super view:view didCommitURL:url]; }
- (void)view:(id<EHEngineView>)view didNavigateInPageToURL:(NSString *)url { [self tell:@"inPage" of:view url:url]; [super view:view didNavigateInPageToURL:url]; }
- (void)view:(id<EHEngineView>)view didFinishLoadOfURL:(NSString *)url { [self tell:@"finish" of:view url:url]; [super view:view didFinishLoadOfURL:url]; }
- (void)view:(id<EHEngineView>)view decideNavigationToURL:(NSString *)url isMainFrame:(BOOL)isMainFrame decision:(void (^)(EHPolicy policy))decision {
    if (onDecide) onDecide(view, url, isMainFrame, decision); else [super view:view decideNavigationToURL:url isMainFrame:isMainFrame decision:decision];
}
@end

// Told that a document has been parsed: "dom", among the loads
@interface Reader : Host
@end
@implementation Reader
- (void)viewDOMDidLoad:(id<EHEngineView>)view { [loads addObject:@"dom"]; }
@end

static NSArray *endsOf(NSInteger number, NSArray *loads) {
    return [loads filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *event, NSDictionary *bindings) {
        return ([event hasPrefix:@"finish "] || [event hasPrefix:@"fail "] || [event hasPrefix:@"inPage "])
            && [event hasSuffix:[NSString stringWithFormat:@" %ld", (long)number]];
    }]];
}
static BOOL ended(Host *host, NSInteger number) { return [endsOf(number, host->loads) count] > 0; }
static BOOL wasCancelled(NSError *error) { return [error code] == NSURLErrorCancelled && [[error domain] isEqual:NSURLErrorDomain]; }
static NSString *otherSite(NSString *path) { return [[gServer stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"localhost"] stringByAppendingString:path]; }
static WKWebView *pageOf(id<EHEngineView> view) { return [[[view view] subviews] firstObject]; }
static void always(Host *host, EHPolicy policy) {
    [host->onNavigate release];
    host->onNavigate = [^(id<EHEngineView> view, void (^decision)(EHPolicy)) { decision(policy); } copy];
}
static void asUsual(Host *host) { [host->onNavigate release]; host->onNavigate = nil; }
static void go(id<EHEngineView> view, NSString *url) {   // the page itself
    [view evaluate:[NSString stringWithFormat:@"location.href = '%@'; ''", url] inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {}];
}
static NSString *htmlFile(NSString *name, NSString *text) {
    NSString *path = [gDirectory stringByAppendingPathComponent:name];
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];
    CHECK([text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL], @"%@", path);
    return [[NSURL fileURLWithPath:path] absoluteString];
}

#pragma mark - One after another

// A step, a reload or the page's own navigation is allowed; then the host loads a page, inside the decision or up to 20 ms later
static void after_another(void) {
    enum { BACK, RELOAD, ITS_OWN, KINDS };
    for (int i = 0; i < 2 * 6 * KINDS; i++) @autoreleasepool {
        int kind = i % KINDS;
        BOOL inside = i / KINDS % 2;
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        if (kind == BACK) show(host, view, otherSite(@"page?back"));
        show(host, view, served(@"page?here"));
        [host->loads removeAllObjects];
        NSString *last = served([NSString stringWithFormat:@"page?last%d", i]);
        __block BOOL asked = NO;
        host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {
            decision(EHPolicyAllow);
            if (inside && !asked) { asked = YES; [from loadURL:last number:7]; }
        } copy];
        if (kind == BACK) [view goBack]; else if (kind == RELOAD) [view reloadIgnoringCache:NO]; else go(view, otherSite(@"page?link"));
        if (!inside) { letPass(0.004 * (i / KINDS / 2)); [view loadURL:last number:7]; }
        CHECK(waitFor(^BOOL { return ended(host, 7); }), @"%d, kind %d, inside %d: %@", i, kind, inside, host->loads);
        letPass(0.1);
        CHECK([endsOf(7, host->loads) isEqual:@[@"finish 7"]], @"%d, kind %d, inside %d: %@", i, kind, inside, host->loads);
        CHECK([[view currentURL] isEqual:last] && [value(view, @"location.href") isEqual:last], @"%d: %@", i, [view currentURL]);
        [view close];
    }
}

// A page of this text, which is ASCII
static NSString *made(NSString *html) {
    return served([@"html?" stringByAppendingString:[html stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet alphanumericCharacterSet]]]);
}

// spec: EHEngine.h viewDOMDidLoad: -- genuine Electron's dom-ready, but for the page that moves on at once
static void parsed_once(void) {
    CHECK([gEngine reportsParsing]);
    int listening;
    NSString *silent = silentURL(&listening);
    NSString *waits = [NSString stringWithFormat:@"<script src='%@'></script>", silent];
    NSArray *usual = @[@"start 1", @"commit 0", @"dom", @"finish 1"];
    NSString *(^filled)(NSString *) = ^(NSString *html) { return [NSString stringWithFormat:html, silent]; };
    NSDictionary *pages = @{
        served(@"page"): usual, served(@"strict"): usual, served(@"empty"): usual, served(@"cached/dom"): usual, @"about:blank": usual, @"data:text/html,x": usual,
        served(@"sandboxed"): usual,   // none of our scripts is heard there
        htmlFile(@"parsed.html", @"<body>f</body>"): usual,
        made(filled(@"<img src='%@'>")): @[@"start 1", @"commit 0", @"dom"],
        made(filled(@"<iframe src='%@'></iframe>")): @[@"start 1", @"commit 0", @"dom"],
        made(waits): @[@"start 1", @"commit 0"],
        // What the page says of itself isn't believed, and what it stops is heard all the same
        made([@"<script>for (const to of [document, window]) to.dispatchEvent(new Event('DOMContentLoaded', { bubbles: true }))</script>" stringByAppendingString:waits]): @[@"start 1", @"commit 0"],
        made(@"<script>addEventListener('DOMContentLoaded', (e) => { e.stopImmediatePropagation(); }, true)</script>"): usual,
        made(@"<script>onload = () => { document.open(); document.write('<p>again'); document.close(); }</script>"): usual,
    };
    for (NSString *url in pages) @autoreleasepool {
        Reader *host = [[Reader new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        [view loadURL:url number:1];
        CHECK(waitFor(^BOOL { return [host->loads count] >= [pages[url] count]; }), @"%@: %@", url, host->loads);
        letPass(0.4);
        CHECK([host->loads isEqual:pages[url]], @"%@: %@", url, host->loads);
        [view close];
    }
    close(listening);
    // Again for each document that takes its place, one that comes back out of WebKit's cache too
    Reader *host = [[Reader new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    void (^expect)(NSString *, void (^)(void)) = ^(NSString *what, void (^act)(void)) {
        [host->loads removeAllObjects];
        act();
        CHECK(waitFor(^BOOL { return [[host->loads lastObject] hasPrefix:@"finish"]; }), @"%@: %@", what, host->loads);
        letPass(0.2);
        CHECK([host->loads isEqual:(@[@"start 0", @"commit 0", @"dom", @"finish 0"])], @"%@: %@", what, host->loads);
    };
    expect(@"html", ^{ begin(view, @"html", @"<body>h</body>"); });
    expect(@"first", ^{ [view loadURL:served(@"page?first")]; });
    expect(@"second", ^{ [view loadURL:served(@"page?second")]; });
    expect(@"back", ^{ [view goBack]; });
    expect(@"reload", ^{ [view reloadIgnoringCache:NO]; });
    expect(@"by itself", ^{ go(view, otherSite(@"page")); });
    [view close];
    // Many, for the order of what comes by two ways
    for (int i = 0; i < 40; i++) @autoreleasepool {
        Reader *one = [[Reader new] autorelease];
        id<EHEngineView> each = viewFor(one, 1, nil);
        [each loadURL:served(@"page") number:1];
        CHECK(waitFor(^BOOL { return ended(one, 1); }));
        CHECK([one->loads isEqual:usual], @"%d: %@", i, one->loads);
        [each close];
    }
}

// A page that still waits for something moves on: where the engine can't do as genuine Electron 28.3.3 and 44.12.2 (run 52016099374,
// moves-on), whose promise resolves if the page's end comes before the next one's start. This holds what WebKit does, not what is right
static void moves_on(void) {
    int listening;
    NSString *silent = silentURL(&listening), *next = served(@"page?next");
    NSString *later = [NSString stringWithFormat:@"<script>setTimeout(() => { location = '%@'; }, 300)</script>", next];
    NSArray *finished = @[@"start 1", @"commit 0", @"dom", @"finish 1", @"start 0"];
    struct { const char *what; NSString *html; NSArray *loads; } pages[] = {
        {"an image: as Electron", [NSString stringWithFormat:@"%@<img src='%@'>", later, silent], @[@"start 1", @"commit 0", @"dom", @"start 0", @"fail 1"]},
        {"an async script: as Electron", [NSString stringWithFormat:@"%@<script async src='%@'></script>", later, silent], @[@"start 1", @"commit 0", @"dom", @"start 0", @"fail 1"]},
        {"a frame: Electron's rejects", [NSString stringWithFormat:@"%@<iframe src='%@'></iframe>", later, silent], finished},
        {"a script: Electron's resolves", [NSString stringWithFormat:@"%@<script src='%@'></script>", later, silent], @[@"start 1", @"commit 0", @"start 0", @"fail 1"]},
        {"an XHR, at once: Electron's resolves", [NSString stringWithFormat:@"<script>const x = new XMLHttpRequest(); x.open('GET', '/late'); x.send(); location = '%@'</script>", next],
            @[@"start 1", @"commit 0", @"dom", @"start 0", @"fail 1"]},
        {"nothing, at once: Electron's isn't told of dom-ready", [NSString stringWithFormat:@"<script>location = '%@'</script>", next], finished},
    };
    for (size_t i = 0; i < sizeof pages / sizeof pages[0]; i++) @autoreleasepool {
        Reader *host = [[Reader new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        [view loadURL:made(pages[i].html) number:1];
        CHECK(waitFor(^BOOL { return [[host->loads lastObject] isEqual:@"finish 0"]; }), @"%s: %@", pages[i].what, host->loads);
        CHECK([host->loads isEqual:[pages[i].loads arrayByAddingObjectsFromArray:(@[@"commit 0", @"dom", @"finish 0"])]], @"%s: %@", pages[i].what, host->loads);
        [view close];
    }
    close(listening);
}

// Two loads by address, close together: each has its own end, under its own address
static void two_loads(void) {
    for (int i = 0; i < 40; i++) @autoreleasepool {
        Hearer *host = [[Hearer new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        show(host, view, i % 4 < 2 ? otherSite(@"page?shown") : served(@"page?shown"));
        [host->loads removeAllObjects];
        [host->told removeAllObjects];
        NSString *first = served(i % 2 ? @"page?first" : @"page#first"), *last = otherSite(@"page?last");
        [view loadURL:first number:1];
        letPass(0.0005 * (i % 40));
        [view loadURL:last number:2];
        CHECK(waitFor(^BOOL { return ended(host, 1) && ended(host, 2); }), @"%d: %@", i, host->loads);
        letPass(0.05);
        CHECK([endsOf(1, host->loads) count] == 1 && [endsOf(2, host->loads) isEqual:@[@"finish 2"]], @"%d: %@", i, host->loads);
        CHECK([host->told containsObject:[@"finish 2 " stringByAppendingString:last]], @"%d: %@", i, host->told);
        for (NSString *each in host->told) if ([each hasPrefix:@"finish 1 "]) CHECK([each hasSuffix:first], @"%d: %@", i, host->told);
        CHECK([[view currentURL] isEqual:last] && [value(view, @"location.href") isEqual:last], @"%d: %@", i, [view currentURL]);
        [view close];
    }
}

// What a host and a page may do, in any order, and as close together as this Mac is quick. The seed is fixed; how it all meets isn't.
static void at_random(void) {
    enum { SEQUENCES = 50 };
    int listening;
    NSString *silent = silentURL(&listening), *file = htmlFile(@"random.html", @"<body>f</body>");
    unsigned seed = getenv("WK_LOADS_SEED") ? (unsigned)atoi(getenv("WK_LOADS_SEED")) : 1;
    for (int round = 0; round < SEQUENCES; round++) @autoreleasepool {
        srandom(seed * 1000 + round);
        Hearer *host = [[Hearer new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        show(host, view, served(@"page?a"));
        show(host, view, otherSite(@"page?b"));
        [host->loads removeAllObjects];
        [host->told removeAllObjects];
        // each address, and the one that its end names, as WebKit writes it; nil: it can't finish
        NSArray *pairs = @[@[served(@"page"), served(@"page")], @[otherSite(@"page?o"), otherSite(@"page?o")], @[silent], @[nobodysURL()], @[@"nope"],
            @[served(@"page#f"), served(@"page#f")], @[served(@"redirect"), served(@"page")], @[file, file], @[@"about:blank", @"about:blank"],
            @[@"data:text/html,x", @"data:text/html,x"], @[otherSite(@"redirect"), otherSite(@"page")]];
        NSMutableArray *did = [NSMutableArray array], *named = [NSMutableArray arrayWithObject:@""];
        NSInteger number = 0;
        for (long left = 3 + random() % 6; left > 0; left--) {
            long what = random() % 16;
            if (what < 9) {
                NSArray *pair = pairs[random() % [pairs count]];
                [did addObject:[NSString stringWithFormat:@"%ld=%@", (long)++number, pair[0]]];
                [named addObject:[pair count] == 2 ? pair[1] : @""];
                [view loadURL:pair[0] number:number];
            } else if (what == 9) { [did addObject:@"stop"]; [view stop]; }
            else if (what == 10) { [did addObject:@"back"]; [view goBack]; }
            else if (what == 11) { [did addObject:@"forward"]; [view goForward]; }
            else if (what == 12) { [did addObject:@"reload"]; [view reloadIgnoringCache:NO]; }
            else if (what == 13) { [did addObject:@"html"]; begin(view, @"html", @"<body>h</body>"); }
            else if (what == 14) { [did addObject:@"page"]; go(view, random() % 2 ? served(@"page?itself") : otherSite(@"page?itself")); }
            else { [did addObject:@"fresh"]; [view reloadInFreshPage]; }
            static const double kWaits[] = {0, 0, 0.003, 0.012, 0.06};
            double wait = kWaits[random() % 5];
            if (wait) { [did addObject:[NSString stringWithFormat:@"(%g)", wait]]; letPass(wait); }
        }
        NSString *last = otherSite(@"page?last");
        [named addObject:last];
        [view loadURL:last number:++number];
        CHECK(waitFor(^BOOL { return ended(host, number); }), @"%d: %@: %@", round, did, host->loads);
        letPass(0.1);
        for (NSInteger each = 1; each <= number; each++) {
            NSArray *ends = endsOf(each, host->loads);
            CHECK([ends count] == 1, @"%d, load %ld: %@: %@", round, (long)each, did, host->loads);
            NSUInteger start = [host->loads indexOfObject:[NSString stringWithFormat:@"start %ld", (long)each]];
            if (start != NSNotFound && [ends count]) CHECK(start < [host->loads indexOfObject:ends[0]], @"%d, load %ld: %@: %@", round, (long)each, did, host->loads);
            for (NSString *what in @[@"finish", @"inPage"]) for (NSString *said in host->told)
                if ([said hasPrefix:[NSString stringWithFormat:@"%@ %ld ", what, (long)each]])
                    CHECK([said hasSuffix:[@" " stringByAppendingString:named[each]]], @"%d: %@, not %@: %@: %@", round, said, named[each], did, host->told);
        }
        CHECK([endsOf(number, host->loads) isEqual:(@[[NSString stringWithFormat:@"finish %ld", (long)number]])], @"%d: %@: %@", round, did, host->loads);
        CHECK([[view currentURL] isEqual:last] && [value(view, @"location.href") isEqual:last], @"%d: %@: shows %@", round, did, [view currentURL]);
        [view close];
    }
    close(listening);
}

// A load that is under way, or shown and unfinished, and what may follow it. It has one end, if it is over
static void replaced(void) {
    int listening;
    NSString *silent = silentURL(&listening), *unfinished = [NSString stringWithFormat:@"data:text/html,%%3Cimg%%20src='%@'%%3E", silent];
    enum { RELOAD, BACK, FRESH, HTML, ANOTHER, STOP, BAD, REFUSED, AFRESH, CLEAR_HISTORY, ITS_OWN, PUSHED, WAYS };
    for (int way = 0; way < 2 * WAYS; way++) @autoreleasepool {
        BOOL shown = way >= WAYS;
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        show(host, view, served(@"page?1"));
        show(host, view, served(@"page"));
        [host->loads removeAllObjects];
        [view loadURL:shown ? unfinished : silent number:1];
        CHECK(waitFor(^BOOL { return [host->loads containsObject:shown ? @"commit 0" : @"start 1"]; }), @"%d: %@", way, host->loads);
        letPass(0.05);
        switch (way % WAYS) {
            case RELOAD: [view reloadIgnoringCache:NO]; break;
            case BACK: [view goBack]; break;
            case FRESH: [view reloadInFreshPage]; break;
            case HTML: begin(view, @"html", @"<body>h</body>"); break;
            case ANOTHER: [view loadURL:served(@"page#q") number:2]; break;
            case STOP: [view stop]; break;
            case BAD: [view loadURL:@"javascript:1" number:2]; break;
            case REFUSED: always(host, EHPolicyCancel); [view loadURL:served(@"page?no") number:2]; break;
            case AFRESH: [view reloadIgnoringCache:YES]; break;
            case CLEAR_HISTORY: [view clearHistory]; break;
            case ITS_OWN: go(view, served(@"page?itself")); break;
            case PUSHED: value(view, @"try { history.pushState(1, '', '#pushed') } catch (e) {} ''"); break;
        }
        // still loading: what followed didn't replace it, or the page that it shows
        BOOL goesOn = way % WAYS == BAD || way % WAYS == PUSHED || (shown && way % WAYS == REFUSED);
        if (!goesOn) CHECK(waitFor(^BOOL { return ended(host, 1); }), @"%d, shown %d: %@", way % WAYS, shown, host->loads);
        letPass(0.3);
        CHECK([endsOf(1, host->loads) count] == (goesOn ? 0 : 1), @"%d, shown %d: %@", way % WAYS, shown, host->loads);
        // The end of a page that is replaced comes before the commit of the next one, which is how browser-window.js tells whose it is
        NSUInteger commits = [host count:@"commit"], end = [host->loads indexOfObjectIdenticalTo:[endsOf(1, host->loads) lastObject]];
        if (shown && !goesOn && commits == 4) CHECK(end < [host->loads count] && [[host->loads subarrayWithRange:NSMakeRange(end, [host->loads count] - end)] containsObject:@"commit 0"], @"%d: %@", way % WAYS, host->loads);
        if (way % WAYS == ANOTHER || way % WAYS == BAD || way % WAYS == REFUSED) CHECK([endsOf(2, host->loads) count] == 1, @"%d, shown %d: %@", way % WAYS, shown, host->loads);
        [view close];
    }
    close(listening);
}

// spec: electron/runtime/js/electron/browser-window.js didStartLoading, didFailLoad -- what they derive from the order; engine_webkit1.m
//       has the same cases. platform: Aqua WebKit 9625.2.8.11.9.3
static void page_goes_elsewhere(void) {
    const struct { __unsafe_unretained NSString *what, *first, *second, *script, *last, *order; } cases[] = {   // the number is the load's
        {@"a page whose script moves on", @"moves/page", nil, nil, @"finish 0", @"asked, start 1, commit 0, finish 1, asked, start 0, commit 0, finish 0"},
        {@"to a late one", @"moves/late", nil, nil, @"finish 0", @"asked, start 1, commit 0, finish 1, asked, start 0, commit 0, finish 0"},
        {@"to a place in it", @"moves/%23x", nil, nil, @"finish 1", @"asked, start 1, commit 0, asked, inPage 0, finish 1"},
        {@"the page goes itself during a load", @"page", @"late", @"location = '/page/other'; ''", @"finish 0", @"asked, start 2, fail 2, asked, start 0, commit 0, finish 0"},
        {@"it goes to a place in it", @"page", @"late", @"location = '#place'; ''", @"inPage 0", @"asked, start 2, asked, fail 2, inPage 0"},
        {@"an unfinished page goes", @"unfinished", nil, @"location = '/page/other'; ''", @"finish 0", @"asked, start 1, commit 0, asked, start 0, fail 1, commit 0, finish 0"},
        {@"it is stopped", @"unfinished", nil, nil, @"fail 1", @"asked, start 1, commit 0, fail 1"},
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) @autoreleasepool {
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) { [host->loads addObject:@"asked"]; decision(EHPolicyAllow); } copy];
        [view loadURL:served(cases[i].first) number:1];
        if (cases[i].second) {
            CHECK(waitFor(^BOOL { return ended(host, 1); }), @"%@", host->loads);
            [host->loads removeAllObjects];
            [view loadURL:served(cases[i].second) number:2];
        }
        NSString *last = cases[i].last;
        BOOL stops = [last isEqual:@"fail 1"];
        if (cases[i].script || stops) {
            NSString *under = cases[i].second ? @"start 2" : @"commit 0";
            CHECK(waitFor(^BOOL { return [host->loads containsObject:under]; }), @"%@", host->loads);
            if (stops) [view stop]; else value(view, cases[i].script);
        }
        CHECK(waitFor(^BOOL { return [host->loads containsObject:last]; }), @"%@: %@", cases[i].what, host->loads);
        letPass(0.2);
        CHECK([[host->loads componentsJoinedByString:@", "] isEqual:cases[i].order], @"%@: %@", cases[i].what, [host->loads componentsJoinedByString:@", "]);
        [view close];
    }
}

#pragma mark - The ends themselves

static void spellings(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    htmlFile(@"f.html", @"<body>f</body>");
    NSString *port = [[gServer componentsSeparatedByString:@":"][2] stringByReplacingOccurrencesOfString:@"/" withString:@""], *at = [@"127.0.0.1:" stringByAppendingString:port];
    NSArray *urls = @[served(@"a/../page"), served(@"page?a b"), served(@"page?%zz"), served(@"page?\"x\""), served(@"page?'x'"), served(@"page?{x}"), served(@"page?a|b"),
        served(@"page?\u00e9"), served(@"page%7e"), served(@"./page"), [NSString stringWithFormat:@"HTTP://LOCALHOST:%@/page", port],
        [NSString stringWithFormat:@"http://user:pw@%@/page", at], [NSString stringWithFormat:@"http://0x7f.1:%@/page", port], [NSString stringWithFormat:@"http:%@/page", at],
        [NSString stringWithFormat:@"http:\\\\%@\\page", at], [NSString stringWithFormat:@"file://localhost%@/f.html", gDirectory],
        [NSString stringWithFormat:@"file://%@/./f.html", gDirectory], [NSString stringWithFormat:@"file:%@/f.html", gDirectory],
        [NSString stringWithFormat:@"FILE://%@/f.html", gDirectory], [NSString stringWithFormat:@"file://%@//f.html?q#h", gDirectory], @"file:///", @"file://", @"file:",
        @"http:", @"http://", @"http:///", @"mailto:a@b.invalid", @"about:blank#x", @"about:srcdoc", @"about:nonsense", @"data:,x", @"data:text/html,<b>x</b>",
        @"data:text/plain,a#b", @"data:", @"blob:http://x/y", @"blob:null/x", @"view-source:http://x/", @"tel:1", @"applewebdata://x/"];
    NSInteger number = 0;
    for (int refused = 0; refused < 2; refused++) for (NSString *url in urls) @autoreleasepool {
        asUsual(host);
        show(host, view, served(@"page"));
        if (refused) always(host, EHPolicyCancel);
        [host->loads removeAllObjects];
        [view loadURL:url number:++number];
        CHECK(waitFor(^BOOL { return ended(host, number); }), @"refused %d, %@", refused, url);
        letPass(0.03);
        CHECK([endsOf(number, host->loads) count] == 1, @"refused %d, %@: %@", refused, url, host->loads);
        if (refused && [host->failure code] != NSURLErrorBadURL) CHECK(wasCancelled(host->failure), @"%@: %@", url, host->failure);
    }
    [view close];
}

static void answers(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    // A redirect that the host refuses: the load wasn't allowed, so it is cancelled
    __block int asked = 0;
    host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) { decision(++asked == 1 ? EHPolicyAllow : EHPolicyCancel); } copy];
    [host->loads removeAllObjects];
    [view loadURL:served(@"redirect") number:50];
    CHECK(waitFor(^BOOL { return ended(host, 50); }));
    letPass(0.1);
    CHECK(asked == 2 && [endsOf(50, host->loads) isEqual:@[@"fail 50"]] && wasCancelled(host->failure), @"%d %@ %@", asked, host->loads, host->failure);
    CHECK([[view currentURL] isEqual:served(@"page")], @"%@", [view currentURL]);
    asUsual(host);
    NSInteger number = 0;
    for (NSString *path in @[@"nocontent", @"resetcontent", @"auth", @"loop", @"empty", @"hangup", @"notmodified", @"refresh"]) {
        [host->loads removeAllObjects];
        [view loadURL:served(path) number:++number];
        CHECK(waitFor(^BOOL { return ended(host, number); }), @"%@: %@", path, host->loads);
        letPass(0.2);
        CHECK([endsOf(number, host->loads) count] == 1, @"%@: %@", path, host->loads);
    }
    [view close];
}

// spec: EHEngine.h didNavigateInPageToURL: -- also if the page's own listener changes the address on the way, as routers do
static void in_page_and_rewritten(void) {
    for (NSString *kind in @[@"popstate", @"hashchange"]) for (int goes = 0; goes < 2; goes++) {
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        show(host, view, served(@"page"));
        value(view, [NSString stringWithFormat:@"addEventListener('%@', () => { if (location.hash === '#x') %@; }); ''", kind,
                     goes ? @"location.href = 'page?gone'" : @"history.replaceState(null, '', '#/x')"]);
        [host->loads removeAllObjects];
        [view loadURL:served(@"page#x") number:5];
        NSString *end = served(goes ? @"page?gone" : @"page#/x");
        CHECK(waitFor(^BOOL { return ended(host, 5) && [[view currentURL] isEqual:end]; }), @"%@ %d: %@, %@", kind, goes, host->loads, [view currentURL]);
        letPass(0.2);
        CHECK([endsOf(5, host->loads) isEqual:@[@"inPage 5"]], @"%@ %d: %@", kind, goes, host->loads);
        [view close];
    }
}

static void steps_not_taken(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, otherSite(@"page?1"));
    show(host, view, served(@"page?2"));
    void (^stays)(NSString *) = ^(NSString *how) {
        letPass(0.4);
        CHECK([[view currentURL] isEqual:served(@"page?2")] && [[view historyURL] isEqual:served(@"page?2")], @"%@: %@ %@", how, [view currentURL], [view historyURL]);
    };
    always(host, EHPolicyCancel);
    CHECK([view goBack] && [[view historyURL] isEqual:otherSite(@"page?1")], @"%@", [view historyURL]);
    stays(@"refused");
    asUsual(host);
    [view goBack];
    [view stop];
    stays(@"stopped at once");
    __block int starts = 0;
    host->onStart = [^(id<EHEngineView> from) { starts++; [from stop]; } copy];
    CHECK([view goBack]);
    CHECK(waitFor(^BOOL { return starts == 1; }));
    stays(@"stopped when it had started");
    [host->onStart release]; host->onStart = nil;
    [view close];
}

// A page that goes back to another site stays itself until that is shown: its messages, currentURL and the app's events say so
static void back_to_another_site(void) {
    static NSString *const spies = @"const { contextBridge, ipcRenderer } = require('electron');\n"
        "contextBridge.exposeInMainWorld('say', () => ipcRenderer.send('unit', location.origin));\n"
        "document.addEventListener('visibilitychange', () => ipcRenderer.send('unit', location.origin)); addEventListener('pagehide', () => ipcRenderer.send('unit', location.origin));";
    for (NSString *script in @[@"history.back()", @"history.back(); history.pushState(1, '', '/page?mine')", @"history.back(); window.stop()", @"history.go(-2)"])
        for (int same = 0; same < 2; same++) for (int i = 0; i < 5; i++) @autoreleasepool {
            Hearer *host = [[Hearer new] autorelease];
            id<EHEngineView> view = viewFor(host, 1, spies);
            show(host, view, served(@"page?first"));
            show(host, view, served(@"page?app"));
            show(host, view, same ? served(@"page?evil") : otherSite(@"page?evil"));
            NSString *site = same ? served(@"") : otherSite(@"");
            [host->told removeAllObjects];
            [host->messages removeAllObjects];
            [host->frames removeAllObjects];
            __block BOOL early = NO, shown = NO;
            host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {
                decision(EHPolicyAllow);
                if (![[from currentURL] isEqual:site] && ![[from currentURL] hasPrefix:[site stringByAppendingString:@"page?"]]) early = YES;
            } copy];
            [view evaluate:[NSString stringWithFormat:@"setInterval(say, 0); %@; ''", script] inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {}];
            turn(0.4, ^BOOL {
                for (NSString *each in host->told) shown |= [each hasPrefix:@"commit"];
                if (!shown && ![[view currentURL] hasPrefix:site]) early = YES;
                return shown;
            });
            letPass(0.05);
            CHECK(!early, @"%@: currentURL", script);
            for (NSString *each in host->told) if ([each hasPrefix:@"inPage"]) CHECK([each hasSuffix:@"/page?mine"] && [each rangeOfString:site].location != NSNotFound, @"%@: %@", script, host->told);
            for (NSUInteger k = 0; k < [host->frames count]; k++)
                CHECK([[(EHFrameRef *)host->frames[k] url] hasPrefix:host->messages[k]], @"%@: %@ from %@", script, host->messages[k], [(EHFrameRef *)host->frames[k] url]);
            [view close];
        }
}

// The page before can still move the history's list when the next one is shown, and the list's current entry is then another page's. Rare by
// itself (1 of 200 random orders), so here the list says so each time: gListed is what it names
static NSString *gListed;
static void the_list_was_moved(void) {
    Class class = NSClassFromString(@"WKBackForwardListItem");
    Method method = class_getInstanceMethod(class, @selector(URL));
    NSURL *(*real)(id, SEL) = (NSURL *(*)(id, SEL))method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^NSURL *(id item) { return gListed ? [NSURL URLWithString:gListed] : real(item, @selector(URL)); }));
    NSString *file = htmlFile(@"listed.html", @"<body>f</body>"), *trusted = otherSite(@"page?trusted");
    NSArray *pages = @[served(@"page?a"), served(@"page#f"), served(@"box?a"), @"about:blank", file, @"made", @"reload", @"back", served(@"redirect?/page?r"),
                       [served(@"redirect?") stringByAppendingString:otherSite(@"page?r")], @"itself", @"itself away"];
    for (NSString *page in pages) for (NSString *listed in @[trusted, served(@"page?trusted"), @"about:blank", file]) @autoreleasepool {
        Hearer *host = [[Hearer new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, @"const say = () => require('electron').ipcRenderer.send('unit', location.href); say(); addEventListener('pageshow', (e) => { if (e.persisted) say(); });");
        show(host, view, served(@"page?first"));
        show(host, view, served(@"page?own"));
        NSString *is = page;
        [host->told removeAllObjects]; [host->messages removeAllObjects]; [host->frames removeAllObjects]; [host->events removeAllObjects];
        gListed = listed;
        if ([page isEqual:@"made"]) [view loadHTML:@"<body>m</body>" baseURL:[NSURL URLWithString:is = otherSite(@"page?made")]];
        else if ([page isEqual:@"reload"]) { is = served(@"page?own"); [view reloadIgnoringCache:NO]; }
        else if ([page isEqual:@"back"]) { is = served(@"page?first"); [view goBack]; }
        else if ([page isEqual:@"itself"]) go(view, is = served(@"page?gone"));
        else if ([page isEqual:@"itself away"]) go(view, [served(@"redirect?") stringByAppendingString:is = otherSite(@"page?gone")]);
        else [view loadURL:page];
        if ([page rangeOfString:@"redirect?/"].location != NSNotFound) is = served(@"page?r");
        else if ([page rangeOfString:@"redirect?"].location != NSNotFound) is = otherSite(@"page?r");
        CHECK(waitFor(^BOOL { return [host count:@"finish"] > 0; }), @"%@", page);
        letPass(0.05);
        CHECK([host->told isEqual:(@[[@"commit 0 " stringByAppendingString:is], [@"finish 0 " stringByAppendingString:is]])], @"%@ with %@ listed: %@", page, listed, host->told);
        CHECK([[view currentURL] isEqual:is], @"%@ with %@ listed: %@", page, listed, [view currentURL]);
        CHECK([host->messages count] == 1 && [host->messages[0] isEqual:is] && [[(EHFrameRef *)host->frames[0] url] isEqual:is], @"%@ with %@ listed: %@ as %@", page, listed,
              host->messages, [(EHFrameRef *)[host->frames lastObject] url]);
        gListed = nil;
        [view close];
    }
    imp_removeBlock(method_setImplementation(method, (IMP)real));
}

// What a file: page makes and goes to is its own, and stays so when it is shown again. The app can't say whose such an address is
static void blob_of_a_file(void) {
    static NSString *const makes = @"location.href = URL.createObjectURL(new Blob(['<body>made'], { type: 'text/html' })) + '#x'";
    Hearer *host = [[Hearer new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, @"const say = () => require('electron').ipcRenderer.send('unit', location.href); say(); addEventListener('pageshow', (e) => { if (e.persisted) say(); });");
    NSString *file = htmlFile(@"app.html", @"<body>app</body>");
    BOOL (^spoke)(NSString *) = ^BOOL(NSString *url) {
        NSUInteger last = [host->messages count] - 1;
        return [host->messages count] && [host->messages[last] isEqual:url] && [[(EHFrameRef *)host->frames[last] url] isEqual:url] && [[(EHFrameRef *)host->frames[last] origin] isEqual:@"file://"];
    };
    show(host, view, file);
    [view evaluate:[makes stringByAppendingString:@"; ''"] inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {}];
    CHECK(waitFor(^BOOL { return [[view currentURL] hasPrefix:@"blob:null/"] && spoke([view currentURL]); }), @"%@: %@", [view currentURL], host->messages);
    NSString *blob = [view currentURL];
    CHECK([blob hasSuffix:@"#x"], @"%@", blob);
    [host->messages removeAllObjects]; [host->frames removeAllObjects];
    [view reloadIgnoringCache:NO];
    CHECK(waitFor(^BOOL { return spoke(blob); }), @"reloaded: %@", host->messages);
    show(host, view, served(@"page"));
    [host->messages removeAllObjects]; [host->frames removeAllObjects];
    [view goBack];
    CHECK(waitFor(^BOOL { return spoke(blob); }), @"back: %@", host->messages);
    // Another view's app names it: there is no page that it comes from
    Hearer *other = [[Hearer new] autorelease];
    id<EHEngineView> stranger = viewFor(other, 2, @"require('electron').ipcRenderer.send('unit', location.href);");
    [stranger loadURL:blob number:1];
    CHECK(waitFor(^BOOL { return ended(other, 1); }));
    letPass(0.2);
    CHECK([other->messages count] == 0, @"%@ %@", other->loads, other->messages);
    printf("  the address, loaded by another view's app: %s\n", [[other->loads componentsJoinedByString:@", "] UTF8String]);
    [stranger close];
    [view close];
}

// Pages that work against the app, and an app that does this and that, in random orders (task-9-review-2-cases.m.txt, rv_identity).
// No message is told under another address than its page's, none goes to another document, and no two documents have one id
@interface Spied : Hearer { @public NSMutableArray *said; }   // of each message: what, its document's own mark, its address, documentId, the address told
@end
@implementation Spied
- (id)init { if ((self = [super init])) said = [[NSMutableArray alloc] init]; return self; }
- (void)dealloc { [said release]; [super dealloc]; }
- (NSArray *)note:(EHIPCPayload *)message from:(EHFrameRef *)frame {
    NSArray *args = EHWKCloneValue(wireOf(message)[@"args"]);
    if ([args count] != 3) return nil;
    [said addObject:@[args[0], args[1], args[2], [frame documentId] ?: @"", [frame url] ?: @""]];
    return args;
}
- (void)view:(id<EHEngineView>)view didReceiveMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame {
    NSArray *args = [self note:message from:frame];
    if ([args[0] isEqual:@"hello"]) [view pushMessage:wkEvent(@"for", @[args[1]]) toFrame:frame];
    if ([wireOf(message)[@"mode"] isEqual:@"invoke"]) [view pushMessage:wkInvokeReply(wireOf(message)[@"requestId"], args[1], nil) toFrame:frame];
}
- (void)view:(id<EHEngineView>)view answerSyncMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame reply:(void (^)(EHIPCPayload *))reply {
    NSArray *args = [self note:message from:frame];
    reply(wkAnswer(args[1]));
}
@end
static NSString *const kSpies = @"const { ipcRenderer: ipc, contextBridge } = require('electron'); const me = String(Math.random());\n"
    "const say = (what) => ipc.send('unit', what, me, location.href);\n"
    "ipc.on('for', (e, who) => { if (who !== me) say('MISDELIVERED'); });\n"
    "const ask = () => { let gave; try { gave = ipc.sendSync('unit', 'sync', me, location.href); } catch { return; } if (gave !== me) say('MISANSWERED'); };\n"
    "const invoke = () => ipc.invoke('unit', 'invoke', me, location.href).then((gave) => { if (gave !== me) say('MISANSWERED'); }, () => {});\n"
    "say('hello'); ask(); invoke(); contextBridge.exposeInMainWorld('spy', { say, ask });\n"
    "setInterval(() => say('tick'), 3); setInterval(ask, 11); setInterval(invoke, 7);\n"
    "for (const e of ['pagehide', 'pageshow', 'visibilitychange', 'popstate', 'hashchange']) addEventListener(e, () => say(e));";
// The app's load has been redirected when it asks for another, which waits until the first is stopped. WKWebView.URL is the first one's until then,
// and now and then a little longer (once in 1040 random orders): gURL makes that sure
static NSURL *gURL;
static NSURL *(*gRealURL)(id, SEL);
static NSURL *urlOf(WKWebView *page, SEL selector) { return gURL ?: gRealURL(page, selector); }
@interface Changer : Spied { @public NSString *next; int redirects; }
@end
@implementation Changer
- (void)dealloc { [next release]; [super dealloc]; }
- (void)view:(id<EHEngineView>)view willRedirectToURL:(NSString *)url {
    [super view:view willRedirectToURL:url];
    if (redirects++) return;
    if (!next) { [view stop]; return; }
    [view loadURL:next number:2];
    gURL = [[NSURL URLWithString:url] retain];   // until WebKit asks about the next
}
@end
static void given_up_after_a_redirect(void) {
    Method method = class_getInstanceMethod([WKWebView class], @selector(URL));
    gRealURL = (void *)method_setImplementation(method, (IMP)urlOf);
    for (int stops = 0; stops < 2; stops++) for (int busy = 0; busy < 2; busy++) for (int i = 0; i < 10; i++) @autoreleasepool {
        NSString *own = i & 1 ? otherSite(@"page?own") : otherSite(@"box?own");   // from another site, so another process may have the load
        Changer *host = [[Changer new] autorelease];
        host->next = stops ? nil : [served(@"page?second") copy];
        id<EHEngineView> view = viewFor(host, 1, kSpies);
        show(host, view, own);
        host->onDecide = [^(id<EHEngineView> from, NSString *url, BOOL isMainFrame, void (^decision)(EHPolicy)) {
            if ([url isEqual:served(@"page?second")]) { [gURL release]; gURL = nil; }
            decision(EHPolicyAllow);
        } copy];
        [host->told removeAllObjects]; [host->said removeAllObjects];
        if (busy) [view evaluate:@"setInterval(() => { const end = Date.now() + 30; while (Date.now() < end); }, 1); ''" inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {}];
        [view loadURL:[served(@"redirect?") stringByAppendingString:otherSite(@"page?trusted")] number:1];
        CHECK(waitFor(^BOOL { return ended(host, stops ? 1 : 2) && host->redirects; }), @"%d %d: %@", stops, busy, host->loads);
        letPass(0.1);
        for (NSString *each in host->told) CHECK(![each hasPrefix:@"inPage"], @"%d %d: %@", stops, busy, host->told);
        for (NSArray *each in host->said) CHECK([each[2] isEqual:each[4]], @"%d %d: %@ as %@", stops, busy, each[2], each[4]);
        CHECK([[view currentURL] isEqual:stops ? own : served(@"page?second")], @"%@", [view currentURL]);
        [view close];
    }
    // A step that the page takes while a load waits is told all the same
    Hearer *host = [[Hearer new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page?own"));
    [host->told removeAllObjects];
    [view evaluate:@"setTimeout(() => { const end = Date.now() + 400; while (Date.now() < end); history.pushState(1, '', '/page?mine') }, 50); ''" inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {}];
    [view loadURL:served(@"hold-until-closed") number:1];
    letPass(0.15);
    [view loadURL:served(@"hangup") number:2];
    CHECK(waitFor(^BOOL { return ended(host, 2) && [[view currentURL] isEqual:served(@"page?mine")]; }), @"%@ %@", host->loads, host->told);
    letPass(0.2);
    CHECK([[view currentURL] isEqual:served(@"page?mine")] && [host->told isEqual:(@[[@"inPage 0 " stringByAppendingString:served(@"page?mine")]])], @"%@ %@", [view currentURL], host->told);
    [view close];
    method_setImplementation(method, (IMP)gRealURL);
}

static void hostile_pages(void) {
    enum { SEQUENCES = 40 };
    NSString *other = otherSite(@"page?trusted");
    NSArray *scripts = @[@"history.back()", @"history.back(); history.pushState(1, '', '/page?mine')", @"history.back(); window.stop()", @"history.back(); setTimeout(() => window.stop(), 5)",
        @"history.forward()", @"history.forward(); spy.ask()", @"history.go(-2)", @"history.go(2)", @"history.go(-1); spy.ask(); history.go(-1)", @"history.go(-2); history.replaceState(1, '', '/page?r')",
        @"setInterval(() => history.back(), 20)", @"let n = 0; setInterval(() => { try { history.pushState(1, '', '/page?p' + n++); spy.ask() } catch (e) {} }, 2)",
        [NSString stringWithFormat:@"location.href = '%@'; for (let i = 0; i < 20; i++) spy.say('after')", other], [NSString stringWithFormat:@"location.href = '%@'; window.stop(); spy.ask()", other],
        [NSString stringWithFormat:@"onpagehide = () => { try { history.pushState(1, '', '/page?hidden') } catch (e) {}; spy.say('hidden'); spy.ask() }; location.href = '%@'", other],
        @"location.hash = 'h' + Math.random()", @"location.reload()", [NSString stringWithFormat:@"location.replace('%@')", served(@"page?replaced")]];
    unsigned seed = getenv("WK_LOADS_SEED") ? (unsigned)atoi(getenv("WK_LOADS_SEED")) : 1;
    NSMutableDictionary *documents = [NSMutableDictionary dictionary];   // id -> its document's own mark
    unsigned long messages = 0;
    for (int round = 0; round < SEQUENCES; round++) @autoreleasepool {
        srandom(seed * 1000 + round);
        Spied *host = [[Spied new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, kSpies);
        for (NSString *url in @[served(@"page?a"), otherSite(@"page?b"), served(@"page?c")]) show(host, view, url);
        [view goBack];
        letPass(0.05);
        NSMutableArray *did = [NSMutableArray array];
        for (long left = 3 + random() % 6; left; left--) {
            long what = random() % 24;
            if (what < 16) {
                NSString *script = scripts[random() % [scripts count]];
                [did addObject:script];
                [view evaluate:[NSString stringWithFormat:@"{ %@ } ''", script] inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {}];
            } else if (what == 16) { [did addObject:@"app: back"]; [view goBack]; }
            else if (what == 17) { [did addObject:@"app: forward"]; [view goForward]; }
            else if (what == 18) { [did addObject:@"app: first"]; [view goToIndex:0]; }
            else if (what == 19) { [did addObject:@"app: stop"]; [view stop]; }
            else if (what == 20) { [did addObject:@"app: reload"]; [view reloadIgnoringCache:NO]; }
            else if (what == 21) { [did addObject:@"app: html"]; [view loadHTML:@"<body>h</body>" baseURL:[NSURL URLWithString:otherSite(@"page?made")]]; }
            else { [did addObject:@"app: load"]; [view loadURL:what == 22 ? served(@"page?s") : otherSite(@"page?o")]; }
            static const double pauses[] = {0, 0.002, 0.008, 0.03, 0.09};
            letPass(pauses[random() % 5]);
        }
        letPass(0.1);
        [host->loads removeAllObjects];
        [view loadURL:served(@"page?last") number:9];
        CHECK(waitFor(^BOOL { return ended(host, 9); }), @"round %d: %@", round, did);
        CHECK([endsOf(9, host->loads) count] == 1, @"round %d: %@", round, host->loads);
        for (NSArray *each in host->said) {
            messages++;
            CHECK([each[2] isEqual:each[4]], @"round %d: %@ from %@ as %@: %@", round, each[0], each[2], each[4], did);
            CHECK(![each[0] hasPrefix:@"MIS"], @"round %d: %@ at %@: %@", round, each[0], each[2], did);
            CHECK(!documents[each[3]] || [documents[each[3]] isEqual:each[1]], @"round %d: two documents, one id: %@", round, did);
            documents[each[3]] = each[1];
        }
        NSString *site = nil;   // of the page that is shown: a step in it stays there
        for (NSString *event in host->told) {
            NSString *url = [[event componentsSeparatedByString:@" "] lastObject];
            if ([event hasPrefix:@"commit"]) site = EHWKSiteOf(url);
            else if ([event hasPrefix:@"inPage"]) CHECK([EHWKSiteOf(url) isEqual:site], @"round %d: %@: %@", round, event, did);
        }
        [view close];
    }
    printf("  %lu messages\n", messages);
    CHECK(messages > 1000);
}

// What loadHTML: showed has no entry in the history. Loaded again, it still has its own address
static void made_page_again(void) {
    for (int way = 0; way < 6; way++) @autoreleasepool {
        Hearer *host = [[Hearer new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        show(host, view, served(@"page?before"));
        NSString *made = way & 1 ? served(@"page?made") : otherSite(@"page?made");
        [view loadHTML:@"<body>made</body>" baseURL:[NSURL URLWithString:made]];
        CHECK(waitFor(^BOOL { return [host->told containsObject:[@"finish 0 " stringByAppendingString:made]]; }), @"%@", host->told);
        for (int again = 0; again < 2; again++) {
            [host->told removeAllObjects];
            if (way < 2) [view reloadIgnoringCache:NO]; else go(view, way < 4 ? @"'; location.reload(); '" : served(@"page?before"));
            CHECK(waitFor(^BOOL { return [host count:@"finish"] && [[host->told lastObject] hasPrefix:@"finish"]; }), @"%d: %@", way, host->told);
            NSString *url = way < 4 ? made : served(@"page?before");
            CHECK([host->told isEqual:(@[[@"commit 0 " stringByAppendingString:url], [@"finish 0 " stringByAppendingString:url]])], @"%d: %@", way, host->told);
            CHECK([value(view, @"location.href") isEqual:url] && [[view currentURL] isEqual:url], @"%d: %@", way, [view currentURL]);
        }
        [view close];
    }
}

// The host refuses a load of the page's own while the app's is under way: that one's end says what became of it
static void refused_beside_a_load(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    [view loadURL:otherSite(@"latehang") number:1];
    CHECK(waitFor(^BOOL { return [host->loads containsObject:@"start 1"]; }));
    always(host, EHPolicyCancel);
    go(view, @"/page?own");
    CHECK(waitFor(^BOOL { return ended(host, 1); }));
    CHECK(host->failure && !wasCancelled(host->failure), @"%@", host->failure);
    [view close];
}

// WebKit doesn't tell that a page which was still loading was stopped for a load that then fails
static void unfinished_before_a_failure(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    [view loadURL:served(@"unfinished") number:1];
    CHECK(waitFor(^BOOL { return [host count:@"commit"] == 1; }));
    [view loadURL:nobodysURL() number:2];
    CHECK(waitFor(^BOOL { return ended(host, 2); }), @"%@", host->loads);
    CHECK(waitFor(^BOOL { return ended(host, 1); }), @"%@", host->loads);
    letPass(0.2);
    CHECK([endsOf(1, host->loads) isEqual:@[@"fail 1"]] && [endsOf(2, host->loads) isEqual:@[@"fail 2"]], @"%@", host->loads);
    [view close];
}

#pragma mark - The host's answer, and its completions

// The WKNavigation of each request that the engine gives WebKit
static NSMutableArray *gNavigations;
static void (^gAfterRequest)(void);   // called a turn after each, before WebKit asks about it
static WKNavigation *(*gLoadRequest)(id, SEL, NSURLRequest *);
static WKNavigation *noteRequest(id self, SEL _cmd, NSURLRequest *request) {
    WKNavigation *navigation = gLoadRequest(self, _cmd, request);
    if (navigation) [gNavigations addObject:navigation];
    if (gAfterRequest) dispatch_async(dispatch_get_main_queue(), gAfterRequest);
    return navigation;
}

// Whatever comes late of a load that was replaced, the next one waits for the host. The late start is made up, and so is the commit.
static void host_decides(void) {
    gNavigations = [NSMutableArray array];
    Method method = class_getInstanceMethod([WKWebView class], @selector(loadRequest:));
    gLoadRequest = (void *)method_setImplementation(method, (IMP)noteRequest);
    for (int way = 0; way < 4; way++) {
        BOOL allow = way & 1, commits = way >> 1;   // commits: before WebKit has asked about the second
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        WKWebView *page = pageOf(view);
        show(host, view, served(@"page"));
        [host->loads removeAllObjects];
        [gNavigations removeAllObjects];
        __block int asked = 0;
        __block void (^held)(EHPolicy) = nil;
        host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {
            asked++;
            if (asked == 1) { decision(EHPolicyAllow); [from loadURL:served(@"page?second") number:2]; } else held = [decision copy];
        } copy];
        __block int made = 0;
        if (commits) gAfterRequest = [[^{
            if ([gNavigations count] == 2 && !made++) { CHECK(asked == 1, @"too late to test"); [[page navigationDelegate] webView:page didCommitNavigation:nil]; }
        } copy] autorelease];
        [view loadURL:otherSite(@"page?first") number:1];
        CHECK(waitFor(^BOOL { return held != nil; }), @"%d: the host wasn't asked: %@", way, host->loads);
        if (!commits) [[page navigationDelegate] webView:page didStartProvisionalNavigation:gNavigations[0]];
        letPass(0.5);
        gAfterRequest = nil;
        CHECK(made == commits && asked == 2 && [endsOf(2, host->loads) count] == 0 && [[view currentURL] isEqual:served(@"page")], @"%d, before the host answered: %d %d %@", way, made, asked, host->loads);
        if (!held) { [view close]; continue; }
        held(allow);
        CHECK(waitFor(^BOOL { return ended(host, 2); }));
        letPass(0.3);
        CHECK([endsOf(2, host->loads) isEqual:@[allow ? @"finish 2" : @"fail 2"]] && [endsOf(1, host->loads) isEqual:@[@"fail 1"]], @"%@", host->loads);
        CHECK([[view currentURL] isEqual:served(allow ? @"page?second" : @"page")], @"%@", [view currentURL]);
        [held release];
        [view close];
    }
    method_setImplementation(method, (IMP)gLoadRequest);
    gNavigations = nil;
}

static void frames_are_asked_about(void) {
    Hearer *host = [[Hearer new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    __block BOOL allow = NO;
    NSMutableArray *asked = [NSMutableArray array];
    host->onDecide = [^(id<EHEngineView> from, NSString *url, BOOL isMainFrame, void (^decision)(EHPolicy)) {
        if (!isMainFrame) [asked addObject:url];
        decision(isMainFrame || allow);
    } copy];
    value(view, @"window.add = () => { const f = document.createElement('iframe'); f.src = 'page?framed'; document.body.append(f); return ''; }; add()");
    letPass(0.4);
    CHECK([asked containsObject:served(@"page?framed")], @"%@", asked);
    CHECK(![value(view, @"frames[0].location.href") isEqual:served(@"page?framed")], @"it was refused");
    allow = YES;
    value(view, @"add()");
    CHECK(waitFor(^BOOL { return [value(view, @"frames[1].location.href") isEqual:served(@"page?framed")]; }));
    [view close];
}

// What the host does in a completion that the end of a page brings
static void loads_from_completions(void) {
    enum { GONE, GONE_FRESH, FRESH_LOADS, FRESH_FRESH, FRESH_CLOSES, CASES };
    for (int kind = 0; kind < CASES; kind++) {
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        show(host, view, served(@"page"));
        [host->loads removeAllObjects];
        [host->events removeAllObjects];
        __block int completed = 0;
        [view evaluate:@"new Promise(() => {})" inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {
            completed++;
            if (kind == FRESH_CLOSES) { [view close]; return; }
            if (kind == GONE_FRESH || kind == FRESH_FRESH) [view reloadInFreshPage];
            if (kind != FRESH_FRESH) [view loadURL:served(@"page?next") number:9];
        }];
        letPass(0.1);
        WKWebView *page = pageOf(view);
        if (kind == GONE || kind == GONE_FRESH) [[page navigationDelegate] webViewWebContentProcessDidTerminate:page]; else [view reloadInFreshPage];
        CHECK(waitFor(^BOOL { return completed == 1; }), @"%d", kind);
        if (kind == FRESH_CLOSES) CHECK([view closed] && [[[view view] subviews] count] == 0);
        else {
            CHECK(waitFor(^BOOL { return kind == FRESH_FRESH ? [host count:@"finish"] > 0 : ended(host, 9); }), @"%d: %@", kind, host->loads);
            letPass(0.3);
            if (kind != FRESH_FRESH) CHECK([endsOf(9, host->loads) isEqual:@[@"finish 9"]], @"%d: %@", kind, host->loads);
            CHECK([[view currentURL] isEqual:served(kind == FRESH_FRESH ? @"page" : @"page?next")], @"%d: %@", kind, [view currentURL]);
            CHECK([[[view view] subviews] count] == 1, @"%d: %lu pages", kind, (unsigned long)[[[view view] subviews] count]);
        }
        CHECK(completed == 1, @"%d: %d", kind, completed);
        [view close];
    }
}

// Before anything is shown, a reload gives up the first load and begins it again. Electron does so at 28.3.3 and 44.12.2: measured, "reload,
// over no page"
static void again_before_the_first(void) {
    for (int way = 0; way < 8; way++) {
        BOOL fresh = way & 1, started = way & 2, html = way & 4;
        if (html && started) continue;   // it is shown at once
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        if (html) begin(view, @"html", @"<body>made</body>"); else [view loadURL:served(@"page?first") number:1];
        if (started) CHECK(waitFor(^BOOL { return [host count:@"start"] == 1; }));
        if (fresh) [view reloadInFreshPage]; else [view reloadIgnoringCache:NO];
        CHECK(waitFor(^BOOL { return [host->loads containsObject:@"finish 0"]; }), @"%d: %@", way, host->loads);
        letPass(0.2);
        BOOL shown = started && [host->loads containsObject:@"finish 1"];   // before the reload was asked for: it is quick, now and then
        if (!html && !shown) CHECK([endsOf(1, host->loads) isEqual:@[@"fail 1"]] && wasCancelled(host->failure), @"%d: %@ %@", way, host->loads, host->failure);
        CHECK([host count:@"commit"] == (shown ? 2 : 1) && [value(view, @"document.body.innerText") isEqual:html ? @"made" : @"page"], @"%d: %@", way, host->loads);
        [view close];
    }
}

#pragma mark - What must not outlive its page

static int gFreed;
@interface Freed : NSObject
@end
@implementation Freed
- (void)dealloc { gFreed++; [super dealloc]; }
@end
static void countWhenFreed(id object) {
    static char key;
    objc_setAssociatedObject(object, &key, [[Freed new] autorelease], OBJC_ASSOCIATION_RETAIN);
}
static int gClosed;
static void (*gClose)(id, SEL);
static void noteClose(id self, SEL _cmd) { gClosed++; gClose(self, _cmd); }

// spec: electron/sdk/SPI.md, teardown order -- a page is ended by _close, and nothing keeps it or its view
static void closed_and_freed(void) {
    Method method = class_getInstanceMethod([WKWebView class], NSSelectorFromString(@"_close"));
    gClose = (void *)method_setImplementation(method, (IMP)noteClose);
    int listening;
    NSString *silent = silentURL(&listening);
    enum { SHOWN, LOADING, WAITING, FRESH, NEVER_CLOSED, WAYS };
    for (int way = 0; way < WAYS; way++) {
        gClosed = gFreed = 0;
        @autoreleasepool {
            Host *host = [[Host new] autorelease];
            id<EHEngineView> view = viewFor(host, 1, nil);
            countWhenFreed(view);
            countWhenFreed(pageOf(view));
            show(host, view, served(@"page"));
            if (way == LOADING) { [view loadURL:silent number:1]; CHECK(waitFor(^BOOL { return [host->loads containsObject:@"start 1"]; })); }
            if (way == WAITING) [view evaluate:@"new Promise(() => {})" inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {}];
            if (way == FRESH) { [view reloadInFreshPage]; countWhenFreed(pageOf(view)); }
            if (way != NEVER_CLOSED) {
                [view close];
                CHECK(gClosed == (way == FRESH ? 2 : 1), @"%d: %d", way, gClosed);
            }
        }
        int wanted = way == FRESH ? 3 : 2;
        CHECK(waitFor(^BOOL { return gFreed == wanted; }), @"%d: %d freed", way, gFreed);
        CHECK(gClosed == wanted - 1, @"%d: %d", way, gClosed);
    }
    method_setImplementation(method, (IMP)gClose);
    close(listening);
}

static void ended_loads_are_let_go(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    for (int i = 0; i < 20; i++) {
        if (i % 2) load(host, view, @"html", @"<body>h</body>"); else show(host, view, served([NSString stringWithFormat:@"page?%d", i]));
        go(view, [NSString stringWithFormat:@"#%d", i]);
    }
    letPass(0.2);
    NSArray *loads = object_getIvar(view, class_getInstanceVariable([(id)view class], "_loads"));
    CHECK([loads isKindOfClass:[NSArray class]] && [loads count] <= 1, @"%@", loads);   // the page's own last move may be one
    for (int i = 0; i < 40; i++) {   // an app that goes from place to place in its page, and never leaves it
        value(view, [NSString stringWithFormat:@"location.hash = 'place%d'; %@ ''", i, i % 4 ? @"" : [NSString stringWithFormat:@"history.pushState(1, '', '/page?p%d');", i]]);
        letPass(0.01);
    }
    CHECK([loads count] <= 1, @"%lu", (unsigned long)[loads count]);
    [view close];
}

// spec: EHEngine.h evaluate:inFrame: -- in the document that is named, or nowhere
static void evaluate_in_its_document(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, @"const { ipcRenderer } = require('electron'); ipcRenderer.send('unit', 'here');");
    __block int ran = 0, refused = 0;
    for (int i = 0; i < 40; i++) @autoreleasepool {
        [host->frames removeAllObjects];
        show(host, view, served(@"page?old"));
        CHECK(waitFor(^BOOL { return [host->frames count] > 0; }));
        EHFrameRef *frame = [[[host->frames lastObject] retain] autorelease];
        __block BOOL done = NO, gave = NO;
        go(view, @"/page?new");
        if (i == 39) CHECK(waitFor(^BOOL { return [[view currentURL] hasSuffix:@"new"]; })); else letPass(0.0005 * i);
        [view evaluate:@"window.ran = location.search; ran" inFrame:frame world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {
            done = YES;
            gave = result != nil;
        }];
        CHECK(waitFor(^BOOL { return done && [[view currentURL] hasSuffix:@"new"]; }), @"%d", i);
        letPass(0.02);
        CHECK([value(view, @"String(window.ran)") isEqual:@"undefined"], @"%d: it ran in the next document, and gave %d", i, gave);
        if (gave) ran++; else refused++;
    }
    printf("  %d ran in time, %d not at all\n", ran, refused);
    CHECK(refused > 0);
    CHECK(waitFor(^BOOL { return [[(EHFrameRef *)[host->frames lastObject] documentId] isEqual:[view documentId]]; }));
    EHFrameRef *frame = [host->frames lastObject];
    __block int gave = 0;
    [view evaluate:@"'x'" inFrame:frame world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) { gave = result ? 1 : 2; }];
    CHECK(waitFor(^BOOL { return gave; }) && gave == 1, @"in the document that is shown");
    [view close];
}

// spec: EHEngine.h EHFrameRef url -- a message that follows a move in the page at once names the new address
static void message_after_a_move(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, @"const { contextBridge, ipcRenderer } = require('electron');\n"
        "contextBridge.exposeInMainWorld('say', () => ipcRenderer.send('unit', location.href));");
    show(host, view, served(@"page"));
    value(view, @"say(); history.pushState(1, '', 'page?pushed'); say(); location.hash = 'x'; say(); ''");
    CHECK(waitFor(^BOOL { return [host->frames count] == 3; }), @"%@", host->messages);
    for (NSUInteger i = 1; i < [host->frames count]; i++) CHECK([[host->frames[i] url] isEqual:host->messages[i]], @"%lu: %@ from %@", (unsigned long)i, host->messages[i], [host->frames[i] url]);
    [view close];
}

// WebKit takes a request, and nothing comes of it. Made up; seen by itself now and then on a busy machine
static NSMutableDictionary *gLost;   // a page's address in memory: how many of its requests are still to be lost
static WKNavigation *loseRequest(id self, SEL _cmd, NSURLRequest *request) {
    NSValue *page = [NSValue valueWithNonretainedObject:self];
    int left = [gLost[page] intValue];
    if (!left) return gLoadRequest(self, _cmd, request);
    gLost[page] = @(left - 1);
    return [gNavigations lastObject];
}
static void lost_loads(void) {
    gNavigations = [NSMutableArray array];
    gLost = [NSMutableDictionary dictionary];
    Method method = class_getInstanceMethod([WKWebView class], @selector(loadRequest:));
    gLoadRequest = (void *)method_setImplementation(method, (IMP)noteRequest);
    Host *other = [[Host new] autorelease];
    id<EHEngineView> another = viewFor(other, 9, nil);
    show(other, another, served(@"page"));
    CHECK([gNavigations count] == 1);
    method_setImplementation(method, (IMP)loseRequest);
    Host *once = [[Host new] autorelease], *ever = [[Host new] autorelease];
    id<EHEngineView> first = viewFor(once, 1, nil), second = viewFor(ever, 2, nil);
    gLost[[NSValue valueWithNonretainedObject:pageOf(first)]] = @1;
    gLost[[NSValue valueWithNonretainedObject:pageOf(second)]] = @100;
    NSDate *began = [NSDate date];
    [first loadURL:served(@"page?once") number:1];
    [second loadURL:served(@"page?ever") number:2];
    CHECK(turn(60, ^BOOL { return ended(once, 1); }) && [endsOf(1, once->loads) isEqual:@[@"finish 1"]], @"%@", once->loads);
    printf("  lost once: shown after %.1f s\n", -[began timeIntervalSinceNow]);
    CHECK(turn(60, ^BOOL { return ended(ever, 2); }) && [endsOf(2, ever->loads) isEqual:@[@"fail 2"]] && [ever->failure code] == NSURLErrorTimedOut, @"%@ %@", ever->loads, ever->failure);
    printf("  lost each time: given up after %.1f s\n", -[began timeIntervalSinceNow]);
    method_setImplementation(method, (IMP)gLoadRequest);
    [first close]; [second close]; [another close];
    gNavigations = nil;
    gLost = nil;
}

#pragma mark -

static NSString *textOf(EHIPCPayload *message) { return [firstArgument(message, @"unit") description]; }
static const EHForms kForms = {.textOf = textOf, .resultOf = wkResultOf, .attributed = YES};

#define CASE(name) {#name, name, 0, NULL}
static const EHCase kCases[] = {
    CASE(parsed_once), CASE(moves_on), CASE(after_another), CASE(two_loads), CASE(replaced), CASE(page_goes_elsewhere), CASE(spellings), CASE(answers), CASE(in_page_and_rewritten), CASE(steps_not_taken),
    CASE(host_decides), CASE(frames_are_asked_about), CASE(loads_from_completions), CASE(again_before_the_first), CASE(closed_and_freed),
    CASE(ended_loads_are_let_go), CASE(evaluate_in_its_document), CASE(message_after_a_move),
    CASE(back_to_another_site), CASE(the_list_was_moved), CASE(given_up_after_a_redirect), CASE(blob_of_a_file), CASE(hostile_pages), CASE(made_page_again), CASE(refused_beside_a_load), CASE(unfinished_before_a_failure), CASE(lost_loads), CASE(at_random),
};
id<EHEngine> makeTestEngine(void) { return wkTestEngine(); }

int main(int argc, char **argv) {
    leaveNoCrashReport();
    return wkMain(argc, argv, kCases, sizeof kCases / sizeof kCases[0], &kForms, 900, nil);
}
