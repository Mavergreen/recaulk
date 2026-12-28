// platform: 10.9 x86_64 with Aqua WebKit -- WKWebViews in no window, with stores that keep nothing. No panel is shown and nothing is
//           printed: the delegate answers, and FakePrint stands in for the print
// spec: electron/runtime/host/EHWKPanels.h, EHWKDownload.h, EHWKPreferences.h -- what a page asks for beside itself, what it is given and
//       refused, and what the shared cases don't ask
//
//   usage: wk_panels PORT DIR [CASE...]
//     PORT  slow_server.py's; DIR  a scratch directory, which is also this program's home
//   Prints "CASE wk NAME PASS", FAIL or NOTRUN and why. Exit 0: none failed.
#import <fcntl.h>
#import <objc/message.h>
#import "engine_host.h"
#import "wk_scripts.h"
#import "faults.h"
#import "EHWKDownload.h"
#import "EHWKEngine.h"
#import "EHWKPanels.h"
#import "EHWKPreferences.h"

#pragma mark - Helpers

// Answers openRequested: with a view, and keeps what it was asked
@interface Opener : Host {
@public
    NSMutableArray *asked;     // dictionaries of what each request had
    NSMutableArray *decided;   // the addresses of decideNavigationToURL:
    NSMutableArray *permissions;
    id<EHEngineView> (^onOpenRequest)(id<EHEngineView> view, EHOpenRequest *request);
    void (^onPermission)(NSString *permission, EHFrameRef *frame, void (^decision)(BOOL));
}
@end
@implementation Opener
- (id)init {
    if ((self = [super init])) { asked = [[NSMutableArray alloc] init]; decided = [[NSMutableArray alloc] init]; permissions = [[NSMutableArray alloc] init]; }
    return self;
}
- (void)dealloc { [asked release]; [decided release]; [permissions release]; [onOpenRequest release]; [onPermission release]; [super dealloc]; }
- (id<EHEngineView>)view:(id<EHEngineView>)view openRequested:(EHOpenRequest *)request {
    [super view:view openRequested:request];
    [asked addObject:@{@"url": [request url], @"name": [request frameName] ?: [NSNull null], @"features": [request features], @"referrer": [request referrer] ?: [NSNull null], @"link": @([request viaLink]),
                       @"opener": [request opener]}];
    return onOpenRequest ? onOpenRequest(view, request) : nil;
}
- (void)view:(id<EHEngineView>)view decideNavigationToURL:(NSString *)url isMainFrame:(BOOL)isMainFrame decision:(void (^)(EHPolicy))decision {
    [decided addObject:url];
    [super view:view decideNavigationToURL:url isMainFrame:isMainFrame decision:decision];
}
- (void)view:(id<EHEngineView>)view decidePermission:(NSString *)permission from:(EHFrameRef *)frame decision:(void (^)(BOOL))decision {
    [permissions addObject:permission];
    if (onPermission) onPermission(permission, frame, decision); else decision(NO);
}
@end

static WKWebView *pageOf(id<EHEngineView> view) { return [[[view view] subviews] firstObject]; }
static Opener *opener(void) { return [[Opener new] autorelease]; }

static EHViewConfiguration *childOf(EHOpenRequest *request, Host *host, NSInteger viewId, NSArray *scripts) {
    EHViewConfiguration *configuration = [[[EHViewConfiguration alloc] init] autorelease];
    [configuration setViewId:viewId];
    [configuration setFrame:NSMakeRect(0, 0, 300, 200)];
    [configuration setDelegate:host];
    [configuration setPreloadScripts:scripts];
    [configuration setOpenRequest:request];
    return configuration;
}

// An opener's view that shows a page, and gives each child to `child`, with a preload that says where it runs
static NSString *const kSays = @"const { ipcRenderer, contextBridge } = require('electron');\n"
    "contextBridge.exposeInMainWorld('say', (text) => ipcRenderer.send('unit', text));\n"
    "contextBridge.exposeInMainWorld('ask', (text) => ipcRenderer.sendSync('unit', text));\n"
    "ipcRenderer.send('unit', 'preload at ' + location.href);";
static id<EHEngineView> gChild;   // held; the last one
static void keepChild(id<EHEngineView> view) { [gChild autorelease]; gChild = [view retain]; }
static id<EHEngineView> openingView(Opener *host, Host *child) {
    host->onOpenRequest = [^id<EHEngineView>(id<EHEngineView> view, EHOpenRequest *request) {
        keepChild([gEngine createViewWithConfiguration:childOf(request, child, 2, @[preloadScript(kSays)])]);
        return gChild;
    } copy];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    return view;
}
static void endBoth(id<EHEngineView> view) { [gChild close]; keepChild(nil); [view close]; }
static void run(id<EHEngineView> view, NSString *script) {
    [view evaluate:script inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {}];
}
static NSString *const kClick = @"(() => { const a = document.createElement('a'); Object.assign(a, %@); document.body.append(a); a.click(); })(); ''";

#pragma mark - Children

// spec: EHEngine.h EHOpenRequest
static void open_tells_the_host(void) {
    Opener *host = opener();
    id<EHEngineView> view = viewFor(host, 1, kSays);
    show(host, view, served(@"page"));
    NSDictionary *(^last)(void) = ^{ return (NSDictionary *)[host->asked lastObject]; };
    CHECK([value(view, @"String(open('/page?a', 'name', 'width=310,height=210,left=5,top=6'))") isEqual:@"null"]);
    CHECK([last()[@"url"] isEqual:served(@"page?a")] && [last()[@"features"] isEqual:(@{@"x": @5, @"y": @6, @"width": @310, @"height": @210})]
          && ![last()[@"link"] boolValue], @"%@", last());
    CHECK(last()[@"name"] == [NSNull null], @"WebKit tells of it now: %@", last()[@"name"]);
    EHFrameRef *from = last()[@"opener"];
    CHECK([from viewId] == 1 && [from isMainFrame] && [from attributed] && [[from url] isEqual:served(@"page")]
          && [[from documentId] isEqual:[view documentId]] && [[from origin] isEqual:[gServer substringToIndex:[gServer length] - 1]], @"%@ %@ %@", [from url], [from origin], [from documentId]);
    for (NSString *call in @[@"open()", @"open('')", @"open('about:blank')"]) {
        CHECK([value(view, [NSString stringWithFormat:@"String(%@)", call]) isEqual:@"null"]);
        CHECK([last()[@"url"] isEqual:@"about:blank"] && [last()[@"features"] count] == 0, @"%@: %@", call, last());
    }
    CHECK([host->asked count] == 4);
    CHECK([value(view, @"String(open('about:blank#x'))") isEqual:@"null"] && [last()[@"url"] isEqual:@"about:blank#x"], @"%@", last());
    [host->asked removeLastObject];
    value(view, [NSString stringWithFormat:kClick, @"{ href: '/page?link', target: '_blank' }"]);
    CHECK(waitFor(^BOOL { return [host->asked count] == 5; }) && [last()[@"link"] boolValue] && [last()[@"url"] isEqual:served(@"page?link")], @"%@", last());
    value(view, @"(() => { const f = document.createElement('form'); f.action = '/page'; f.target = '_blank'; document.body.append(f); f.submit(); })(); ''");
    CHECK(waitFor(^BOOL { return [host->asked count] == 6; }) && [last()[@"link"] boolValue], @"%@", last());

    // What tells a popup from a tab, as far as WebKit says. `popup`, `location` and `scrollbars` it keeps to itself
    struct { NSString *text; NSDictionary *has; } given[] = {
        {@"popup", @{}}, {@"popup=0", @{}}, {@"location=no,scrollbars=no", @{}}, {@"toolbar", @{@"toolbar": @YES}},
        {@"menubar=no,toolbar=no,status=no,resizable=no", @{@"menubar": @NO, @"toolbar": @NO, @"status": @NO, @"resizable": @NO}},
        {@"menubar=yes,status=yes,resizable=yes", @{@"menubar": @YES, @"status": @YES, @"resizable": @YES}},
    };
    for (size_t i = 0; i < sizeof given / sizeof given[0]; i++) {
        CHECK([value(view, [NSString stringWithFormat:@"String(open('/page?a', '', '%@'))", given[i].text]) isEqual:@"null"]);
        CHECK([last()[@"features"] isEqual:given[i].has], @"%@: %@", given[i].text, last());
    }
    // The referrer that the new page would have, after the policy
    NSString *here = served(@"page"), *site = served(@""), *away = [site stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"localhost"];
    struct { NSString *script, *referrer; } sent[] = {
        {@"open('/page?a')", here}, {[NSString stringWithFormat:@"open('%@')", away], site}, {@"open('/page?a', '', 'noreferrer')", @""},
        {[NSString stringWithFormat:kClick, @"{ href: '/page?link', target: '_blank' }"], here},
        {[NSString stringWithFormat:kClick, @"{ href: '/page?link', target: '_blank', rel: 'noreferrer' }"], @""},
        {[NSString stringWithFormat:kClick, @"{ href: '/page?link', target: '_blank', referrerPolicy: 'origin' }"], site},
        {@"document.head.append(Object.assign(document.createElement('meta'), { name: 'referrer', content: 'no-referrer' })); open('/page?a')", @""},
    };
    for (size_t i = 0; i < sizeof sent / sizeof sent[0]; i++) {
        NSUInteger before = [host->asked count];
        value(view, [sent[i].script stringByAppendingString:@"; ''"]);
        CHECK(waitFor(^BOOL { return [host->asked count] == before + 1; }), @"%@", sent[i].script);
        CHECK([last()[@"referrer"] isEqual:sent[i].referrer], @"%@: %@", sent[i].script, last());
    }

    // What the page did just before is told first
    [host->events removeAllObjects];
    value(view, @"history.pushState(1, '', '/page?moved'); say('before'); open('/page?b'); ''");
    CHECK([host->events count] >= 3 && [host->events indexOfObject:@"inPage"] < [host->events indexOfObject:@"open"], @"%@", host->events);
    CHECK([[last()[@"opener"] url] isEqual:served(@"page?moved")], @"%@", [last()[@"opener"] url]);
    for (int i = 0; i < 10; i++) {   // and with nothing between them
        [host->events removeAllObjects];
        value(view, [NSString stringWithFormat:@"history.pushState(1, '', '/page?moved%d'); open('/page?b'); ''", i]);
        CHECK([host->events count] == 2 && [host->events[0] isEqual:@"inPage"], @"%@", host->events);
    }

    // A frame of another site has no document that the app could be told of
    NSString *other = [gServer stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"localhost"];
    [host->asked removeAllObjects];
    value(view, [NSString stringWithFormat:@"(() => { const f = document.createElement('iframe'); f.name = 'f'; document.body.append(f);"
        " f.srcdoc = '<script>parent.name; open(\"%@page?f\")</script>'; })(); ''", other]);
    CHECK(waitFor(^BOOL { return [host->asked count] == 1; }));
    from = last()[@"opener"];
    CHECK(![from isMainFrame] && ![from documentId] && [from viewId] == 1, @"%@", from);
    [view close];
}

// No view is made, of ours or of WebKit's, unless the host makes one
static void no_child_no_view(void) {
    Opener *host = opener();
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    __block int made = 0;
    Method method = class_getInstanceMethod([WKWebView class], @selector(initWithFrame:configuration:));
    typedef id (*Make)(id, SEL, CGRect, id);
    __block Make real = (Make)method_getImplementation(method);
    IMP counting = imp_implementationWithBlock(^id(id self, CGRect frame, id configuration) {
        made++;
        return real(self, @selector(initWithFrame:configuration:), frame, configuration);
    });
    real = (Make)method_setImplementation(method, counting);
    CHECK([value(view, @"String(open('/page?a'))") isEqual:@"null"] && [host->asked count] == 1);
    letPass(0.3);
    CHECK(made == 0, @"%d", made);
    host->onOpenRequest = [^id<EHEngineView>(id<EHEngineView> from, EHOpenRequest *request) {   // made, and not given
        keepChild([gEngine createViewWithConfiguration:childOf(request, [[Host new] autorelease], 2, nil)]);
        return nil;
    } copy];
    CHECK([value(view, @"String(open('/page?a'))") isEqual:@"null"] && made == 1 && [gChild closed], @"%d", made);
    method_setImplementation(method, (IMP)real);
    endBoth(view);
}

static void child_and_opener(void) {
    Opener *host = opener();
    Opener *child = opener();
    id<EHEngineView> view = openingView(host, child);
    value(view, @"localStorage.setItem('k', 'shared'); document.cookie = 'c=1'; window.mine = 7; ''");
    CHECK([value(view, @"window.w = open('/page?child', 'kid', 'width=200'); String(w !== null && w.closed === false)") isEqual:@"true"]);
    CHECK(waitFor(^BOOL { return [child->loads containsObject:@"finish 0"]; }), @"%@", child->loads);
    CHECK([child->decided isEqual:@[served(@"page?child")]] && [child->loads isEqual:(@[@"start 0", @"commit 0", @"finish 0"])], @"%@ %@", child->decided, child->loads);
    CHECK([[gChild currentURL] isEqual:served(@"page?child")], @"%@", [gChild currentURL]);
    CHECK([value(gChild, @"`${window.opener !== null} ${opener.mine} ${name} ${localStorage.getItem('k')} ${document.cookie}`") isEqual:@"true 7 kid shared c=1"],
          @"%@", value(gChild, @"`${window.opener !== null} ${opener && opener.mine} ${name} ${localStorage.getItem('k')} ${document.cookie}`"));
    // Its own preload, once, which speaks for itself alone; and the opener, which has none, still has none
    CHECK(waitFor(^BOOL { return [child->messages count] > 0; }) && [child->messages isEqual:@[[@"preload at " stringByAppendingString:served(@"page?child")]]], @"%@", child->messages);
    CHECK([(EHFrameRef *)[child->frames lastObject] viewId] == 2 && [host->messages count] == 0, @"%@", host->messages);
    CHECK([value(view, @"typeof say + typeof w.say") isEqual:@"undefinedfunction"]);
    child->onSync = [^(id<EHEngineView> from, NSString *text, void (^reply)(EHIPCPayload *)) { reply(wkAnswer([text stringByAppendingString:@" heard"])); } copy];
    CHECK([value(gChild, @"ask('it')") isEqual:@"it heard"]);
    // The opener writes in it, moves it, and closes it
    value(view, @"w.document.body.textContent = 'written'; ''");
    CHECK([value(gChild, @"document.body.textContent") isEqual:@"written"]);
    value(view, @"w.location = '/page?moved'; ''");
    CHECK(waitFor(^BOOL { return [child->finishedURL isEqual:served(@"page?moved")]; }) && [value(gChild, @"typeof say + (opener !== null)") isEqual:@"functiontrue"], @"%@", child->finishedURL);
    value(view, @"w.close(); ''");
    CHECK(waitFor(^BOOL { return [child count:@"wantsToClose"] == 1; }) && ![gChild closed]);
    [gChild close];
    CHECK(waitFor(^BOOL { return [value(view, @"String(w.closed)") isEqual:@"true"]; }));
    endBoth(view);
}

// Until its page comes, a child is a blank document in which its opener writes: it must not pass for the page
static void child_on_its_way(void) {
    NSString *other = [gServer stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"localhost"];
    for (NSString *site in @[gServer, other]) @autoreleasepool {
        Opener *host = opener(), *child = opener();
        id<EHEngineView> view = openingView(host, child);
        NSString *late = [site stringByAppendingString:@"late"];
        value(view, [NSString stringWithFormat:@"window.w = open('%@'); w.document.body.textContent = 'not the page'; w.open('about:blank'); ''", late]);
        EHFrameRef *from = [child->asked lastObject][@"opener"];
        CHECK([[from url] isEqual:@"about:blank"] && [[from origin] isEqual:[gServer substringToIndex:[gServer length] - 1]],
              @"%@ %@", [from url], [from origin]);
        CHECK(![child count:@"commit"] && [[gChild currentURL] isEqual:@"about:blank"], @"%@", [gChild currentURL]);
        BOOL early = NO;
        for (int i = 0; i < 1000 && ![child count:@"commit"]; i++) {
            early = early || ![[gChild currentURL] isEqual:@"about:blank"];
            letPass(0.01);
        }
        CHECK(!early && [child count:@"commit"] == 1, @"%@: %@", site, child->events);
        CHECK([[gChild currentURL] isEqual:late], @"%@", [gChild currentURL]);
        endBoth(view);
    }
}

// Genuine run 52160476272, blank-popup. The child must finish without document.write or another navigation.
static void blank_finishes(void) {
    @autoreleasepool {
        Opener *host = opener(), *child = opener();
        id<EHEngineView> view = openingView(host, child);
        value(view, @"window.w = open(); w.location = '/page?next'; ''");
        CHECK(waitFor(^BOOL { return [child->finishedURL isEqual:served(@"page?next")]; }), @"%@", child->events);
        letPass(0.1);
        CHECK([child->finishedURL isEqual:served(@"page?next")] && [[gChild currentURL] isEqual:child->finishedURL],
              @"%@, %@", child->finishedURL, child->events);
        CHECK([child count:@"fail"] == 0 && [child count:@"finish"] == 2 && [child count:@"commit"] == 2, @"%@", child->events);
        endBoth(view);
    }
    for (NSString *call in @[@"open()", @"open('')", @"open('about:blank')"]) @autoreleasepool {
        Opener *host = opener(), *child = opener();
        id<EHEngineView> view = openingView(host, child);
        value(view, [NSString stringWithFormat:@"window.w = %@; ''", call]);
        CHECK(turn(1.5, ^BOOL { return [child count:@"finish"] > 0; }), @"%@: %@", call, child->events);
        CHECK([child->finishedURL isEqual:@"about:blank"], @"%@: %@", call, child->finishedURL);
        value(view, @"w.location.href = '/page?next'; ''");
        CHECK(waitFor(^BOOL { return [child->finishedURL isEqual:served(@"page?next")]; }), @"%@", child->events);
        CHECK([child count:@"finish"] == 2 && [child count:@"commit"] == 2, @"%@: %@", call, child->events);
        endBoth(view);
    }
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- it runs a new WKWebView's own scripts in the blank document that such a child begins with
static void blank_child(void) {
    for (NSString *call in @[@"open()", @"open('about:blank')", @"open('about:blank', 'n', 'width=100,height=100')"]) @autoreleasepool {
        Opener *host = opener();
        Opener *child = opener();
        id<EHEngineView> view = openingView(host, child);
        child->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {   // an app answers later than its opener's script goes on
            decision = [[decision copy] autorelease];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ decision(EHPolicyAllow); });
        } copy];
        value(view, [NSString stringWithFormat:@"window.w = %@; w.document.write('<p id=p>written</p><script>window.ran = typeof say</script>'); w.document.close(); ''", call]);
        letPass(0.5);
        CHECK([value(gChild, @"`${document.getElementById('p') && document.getElementById('p').textContent} ${window.ran} ${opener !== null}`") isEqual:@"written function true"],
              @"%@: %@", call, value(gChild, @"document.documentElement.outerHTML"));
        CHECK([child->messages count] > 0 && [child->messages[0] isEqual:@"preload at about:blank"], @"%@: %@", call, child->messages);
        CHECK([child->decided count] == 0, @"%@: %@", call, child->decided);   // the host has allowed it with the child
        CHECK([child count:@"preloadFailed"] == 0 && [child count:@"commit"] == 1, @"%@: %@", call, child->events);
        value(gChild, @"say('still'); ''");
        CHECK(waitFor(^BOOL { return [child->messages containsObject:@"still"]; }), @"%@: %@", call, child->messages);
        CHECK([[(EHFrameRef *)[child->frames lastObject] documentId] isEqual:[gChild documentId]]);
        value(view, @"w.document.open(); w.document.write('<p id=p>again</p>'); w.document.close(); ''");
        letPass(0.3);
        value(gChild, @"say('and still'); ''");
        CHECK(waitFor(^BOOL { return [child->messages containsObject:@"and still"]; }), @"%@: %@", call, child->messages);
        CHECK([[child->messages filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'preload'"]] count] == 1, @"%@: %@", call, child->messages);
        endBoth(view);
    }
}

// What isn't made, and that nothing raises
static void child_refused(void) {
    Opener *host = opener();
    Host *child = [[Host new] autorelease];
    __block id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    __block EHOpenRequest *held = nil;
    __block id<EHEngineView> made = nil, second = nil;
    __block id<EHEngineDataStore> store = nil;
    __block NSArray *scripts = nil;
    host->onOpenRequest = [^id<EHEngineView>(id<EHEngineView> from, EHOpenRequest *request) {
        EHViewConfiguration *configuration = childOf(request, child, 2, scripts);
        [configuration setDataStore:store];
        [held release]; held = [request retain];
        made = keep([gEngine createViewWithConfiguration:configuration]);
        second = made ? [gEngine createViewWithConfiguration:configuration] : nil;
        return made;
    } copy];
    BOOL (^opens)(NSString *) = ^BOOL(NSString *url) { return [value(view, [NSString stringWithFormat:@"String(open('%@') !== null)", url]) isEqual:@"true"]; };
    store = [gEngine dataStoreForPartition:@"another"];
    CHECK(!opens(@"/page") && !made, @"another store");
    store = [gEngine dataStoreForPartition:nil];
    CHECK(opens(@"/page") && made && !second, @"the opener's own store, once");
    [made close];
    CHECK([gEngine createViewWithConfiguration:childOf(held, child, 3, nil)] == nil, @"too late");
    CHECK([gEngine createViewWithConfiguration:childOf([EHOpenRequest requestWithURL:@"about:blank" frameName:nil features:nil viaLink:NO opener:nil], child, 3, nil)] == nil, @"not this engine's");
    scripts = @[preloadScript(kSays)];
    CHECK(!opens(@"javascript:1") && !made, @"no preload would run");
    scripts = nil;
    CHECK(opens(@"javascript:1") && made);
    [made close];
    [held release];
    [view close];

    // The opener is in another partition: its child is there too, and only there
    id<EHEngineDataStore> other = [gEngine dataStoreForPartition:@"another"];
    EHViewConfiguration *configuration = childOf(nil, host, 1, nil);
    [configuration setDataStore:other];
    view = [gEngine createViewWithConfiguration:configuration];
    show(host, view, served(@"page"));
    store = nil;
    held = nil;
    CHECK(!opens(@"/page") && !made);
    store = other;
    CHECK(opens(@"/page") && made);
    [made close];
    [held release];
    [view close];
}

// The host closes either of them, or gives another view, inside the question
static void close_while_opening(void) {
    enum { ITS_OWN, OPENER, OTHER, WAYS };
    for (int way = 0; way < WAYS; way++) @autoreleasepool {
        Opener *host = opener();
        Host *child = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil), other = viewFor(child, 3, nil);
        show(host, view, served(@"page"));
        host->onOpenRequest = [^id<EHEngineView>(id<EHEngineView> from, EHOpenRequest *request) {
            keepChild([gEngine createViewWithConfiguration:childOf(request, child, 2, nil)]);
            if (way == ITS_OWN) [gChild close]; else if (way == OPENER) [from close];
            return way == OTHER ? other : gChild;
        } copy];
        __block int times = 0;
        __block NSString *gave = nil;
        [view evaluate:@"String(open('/page?x'))" inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) { times++; gave = keep(result ? wkResultOf(result) : nil); }];
        CHECK(waitFor(^BOOL { return times > 0; }) && times == 1 && [host->asked count] == 1);
        CHECK(way == OPENER ? [view closed] && !gave : [gave isEqual:@"null"], @"%d: %@", way, gave);
        CHECK([gChild closed], @"%d", way);
        letPass(0.2);
        CHECK([child->events count] == 0, @"%d: %@", way, child->events);
        [other close];
        endBoth(view);
    }
}

// An app's own scheme, whose handler the child's configuration has already
static void child_with_schemes(void) {
    Owner *owner = [[Owner new] autorelease];
    [gEngine setDelegate:owner];
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    CHECK([store registerScheme:@"kid" privileges:nil]);
    Opener *host = opener();
    Host *child = [[Host new] autorelease];
    id<EHEngineView> view = openingView(host, child);
    value(view, @"open('kid://host/a'); ''");
    CHECK(waitFor(^BOOL { return [owner->schemeRequests count] == 1; }), @"%@", child->loads);
    NSString *(^answer)(NSString *) = ^(NSString *text) { return [[text dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0]; };
    if ([owner->schemeRequests count])
        [gEngine completeSchemeRequest:owner->schemeRequests[0][@"requestId"] with:@{@"data": answer(@"<body>kid</body>"), @"statusCode": @200, @"mimeType": @"text/html"}];
    CHECK(waitFor(^BOOL { return [child count:@"finish"] == 1; }) && [value(gChild, @"document.body.textContent") isEqual:@"kid"], @"%@", child->events);
    [store unregisterScheme:@"kid"];
    [gEngine setDelegate:nil];
    endBoth(view);
}

// An opener that writes at once in a child whose address is still on its way: the page is WebKit's, and the app hears of the one that comes
static void child_written_in_early(void) {
    Opener *host = opener();
    Host *child = [[Host new] autorelease];
    id<EHEngineView> view = openingView(host, child);
    value(view, @"window.w = open('/late'); w.document.body.textContent = 'early'; ''");
    CHECK(waitFor(^BOOL { return [child->finishedURL isEqual:served(@"late")]; }), @"%@", child->loads);
    CHECK([child->messages isEqual:@[[@"preload at " stringByAppendingString:served(@"late")]]], @"%@", child->messages);
    endBoth(view);
}

#pragma mark - Dialogs

static void dialogs_answered_late(void) {
    Opener *host = opener();
    __block id<EHEngineView> view = viewFor(host, 1, kSays);
    show(host, view, served(@"page"));
    NSMutableArray *decisions = [NSMutableArray array];
    host->onDialog = [^(id<EHEngineView> from, void (^decision)(BOOL)) { [decisions addObject:[[decision copy] autorelease]]; } copy];
    void (^decide)(NSUInteger, BOOL) = ^(NSUInteger which, BOOL accepted) { ((void (^)(BOOL))decisions[which])(accepted); };
    __block NSString *gave = nil;
    __block int times = 0;
    void (^asks)(NSString *) = ^(NSString *script) {
        gave = nil; times = 0;
        NSUInteger before = [decisions count];
        [view evaluate:script inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) { times++; gave = keep(result ? wkResultOf(result) : nil); }];
        CHECK(waitFor(^BOOL { return [decisions count] == before + 1; }), @"%@", script);
        letPass(0.2);
        CHECK(times == 0, @"%@ didn't wait", script);
    };
    asks(@"history.pushState(1, '', '/page?m'); say('first'); alert('look'); 'on'");
    CHECK([[host->events lastObject] isEqual:@"alert look"] && [host->messages containsObject:@"first"]
          && [host->events indexOfObject:@"inPage"] < [host->events indexOfObject:@"alert look"], @"%@", host->events);
    decide(0, NO);
    decide(0, YES);
    CHECK(waitFor(^BOOL { return times > 0; }) && times == 1 && [gave isEqual:@"on"], @"%@", gave);
    for (int accepted = 0; accepted < 2; accepted++) {
        asks(@"String(confirm('sure?'))");
        decide([decisions count] - 1, accepted);
        CHECK(waitFor(^BOOL { return times > 0; }) && [gave isEqual:accepted ? @"true" : @"false"], @"%@", gave);
    }
    for (int i = 0; i < 10; i++) {   // a move, and nothing between it and the dialog
        [host->events removeAllObjects];
        asks([NSString stringWithFormat:@"history.pushState(1, '', '/page?m%d'); alert('moved'); ''", i]);
        CHECK([host->events count] == 2 && [host->events[0] isEqual:@"inPage"], @"%@", host->events);
        decide([decisions count] - 1, YES);
        CHECK(waitFor(^BOOL { return times > 0; }));
    }
    [decisions removeAllObjects];
    // The page's own prompt() has no panel in Electron
    CHECK([value(view, @"String(prompt('who?'))") isEqual:@"null"] && [decisions count] == 0);
    [view setDelegate:nil];
    CHECK([value(view, @"alert('x'); String(confirm('y'))") isEqual:@"false"] && [decisions count] == 0);
    [view setDelegate:host];
    for (NSString *script in @[@"alert('last'); 'x'", @"String(confirm('last'))"]) {
        if ([view closed]) { view = viewFor(host, 1, nil); show(host, view, served(@"page")); }
        asks(script);
        [view close];
        CHECK(waitFor(^BOOL { return times > 0; }) && times == 1, @"%d", times);
        decide([decisions count] - 1, YES);
        letPass(0.1);
        CHECK(times == 1);
    }
}

#pragma mark - Permissions

@interface FakeOrigin : NSObject
@end
@implementation FakeOrigin
- (NSString *)protocol { return @"https"; }
- (NSString *)host { return @"asks.invalid"; }
- (NSInteger)port { return 0; }
@end
@interface OwnOrigin : FakeOrigin   // slow_server.py's
@end
@implementation OwnOrigin
- (NSString *)protocol { return @"http"; }
- (NSString *)host { return @"127.0.0.1"; }
- (NSInteger)port { return [[(NSURL *)[NSURL URLWithString:gServer] port] integerValue]; }
@end
@interface FakeFrame : NSObject { @public BOOL isMain, isPages; }
@end
@implementation FakeFrame
- (BOOL)isMainFrame { return isMain; }
- (NSURLRequest *)request { return requestFor(@"https://asks.invalid/frame"); }
- (id)securityOrigin { return isPages ? [[OwnOrigin new] autorelease] : [[FakeOrigin new] autorelease]; }
@end

// platform: Aqua WebKit 9625.2.8.11.9.3 -- it asks for no page in no window (getUserMedia and getCurrentPosition stayed unanswered), so what
//           it calls is called here; and no camera is opened, whatever is answered
static void permissions(void) {
    Opener *host = opener();
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    id<WKUIDelegate> asks = [pageOf(view) UIDelegate];
    FakeFrame *frame = [[FakeFrame new] autorelease];
    __block WKPermissionDecision gave = WKPermissionDecisionPrompt;
    __block int times = 0;
    void (^handler)(WKPermissionDecision) = ^(WKPermissionDecision decision) { times++; gave = decision; };
    void (^media)(void) = ^{ times = 0; [asks webView:pageOf(view) requestMediaCapturePermissionForOrigin:(id)[[FakeOrigin new] autorelease] initiatedByFrame:(id)frame type:WKMediaCaptureTypeCamera decisionHandler:handler]; };
    void (^place)(void) = ^{ times = 0; [asks webView:pageOf(view) requestGeolocationPermissionForOrigin:(id)[[FakeOrigin new] autorelease] initiatedByFrame:(id)frame decisionHandler:handler]; };
    media();
    CHECK(times == 1 && gave == WKPermissionDecisionDeny && [host->permissions isEqual:@[@"media"]], @"%@", host->permissions);
    place();
    CHECK(times == 1 && gave == WKPermissionDecisionDeny && [host->permissions isEqual:(@[@"media", @"geolocation"])], @"%@", host->permissions);
    __block EHFrameRef *from = nil;
    __block void (^later)(BOOL) = nil;
    host->onPermission = [^(NSString *permission, EHFrameRef *asked, void (^decision)(BOOL)) { from = keep(asked); later = keep([[decision copy] autorelease]); } copy];
    place();
    CHECK(times == 0 && ![from isMainFrame] && ![from documentId] && [[from origin] isEqual:@"https://asks.invalid"] && [[from url] isEqual:@"https://asks.invalid/frame"], @"%@ %@", [from origin], [from url]);
    if (later) { later(YES); later(NO); }
    CHECK(times == 1 && gave == WKPermissionDecisionGrant);
    frame->isMain = YES;
    media();
    CHECK([[from url] isEqual:@"https://asks.invalid"], @"not the address of a page of another origin: %@", [from url]);
    if (later) later(NO);
    frame->isPages = YES;
    media();
    CHECK([from isMainFrame] && [[from documentId] isEqual:[view documentId]] && [[from url] isEqual:served(@"page")], @"%@", [from url]);
    [view close];
    CHECK(times == 1 && gave == WKPermissionDecisionDeny, @"%d", times);
    if (later) later(YES);
    CHECK(times == 1);
    view = viewFor(nil, 2, nil);
    asks = [pageOf(view) UIDelegate];
    media();
    CHECK(times == 1 && gave == WKPermissionDecisionDeny, @"nobody to ask");
    [view close];
}

// WebKit has only a private question for them, which isn't answered here
static void notifications_denied(void) {
    Opener *host = opener();
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    run(view, @"Notification.requestPermission().then((r) => { window.said = r; }); ''");
    CHECK(waitFor(^BOOL { return [value(view, @"String(window.said)") isEqual:@"denied"]; }), @"%@", value(view, @"String(window.said)"));
    CHECK([host->permissions count] == 0);
    [view close];
}

#pragma mark - What is made of the page

static void capture_what_was_asked(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body style='margin:0'><div style='width:100px;height:50px;background:rgb(10,200,30)'></div>"
        "<div id=d style='position:absolute;left:100px;top:50px;width:200px;height:150px;background:rgb(200,20,30)'></div></body>");
    __block NSBitmapImageRep *image = nil;
    __block int times = 0;
    BOOL (^has)(NSRect, NSInteger, NSInteger, int, int, int) = ^BOOL(NSRect rect, NSInteger x, NSInteger y, int red, int green, int blue) {
        times = 0;
        [view captureRect:rect completion:^(NSBitmapImageRep *given) { times++; image = keep(given); }];
        waitFor(^BOOL { return times > 0; });
        CHECK(times == 1 && NSEqualSizes([image size], NSEqualRects(rect, NSZeroRect) ? NSMakeSize(300, 200) : rect.size), @"%@", image);
        CGFloat scale = [image pixelsWide] / [image size].width, is[4] = {0};
        [[image colorAtX:x * scale y:y * scale] getComponents:is];
        return fabs(is[0] * 255 - red) <= 2 && fabs(is[1] * 255 - green) <= 2 && fabs(is[2] * 255 - blue) <= 2;
    };
    CHECK(has(NSZeroRect, 10, 10, 10, 200, 30) && has(NSZeroRect, 290, 190, 200, 20, 30), @"%@", image);
    CHECK(has(NSMakeRect(90, 40, 20, 20), 5, 5, 10, 200, 30) && has(NSMakeRect(90, 40, 20, 20), 15, 15, 200, 20, 30), @"measured from the top left");
    value(view, @"document.getElementById('d').style.background = 'rgb(1,2,250)'; ''");
    CHECK(has(NSZeroRect, 290, 190, 1, 2, 250), @"what was drawn before");
    times = 0;
    [view captureRect:NSMakeRect(5, 5, 0, 9) completion:^(NSBitmapImageRep *given) { times++; image = keep(given); }];
    CHECK(waitFor(^BOOL { return times == 1; }) && !image);
    [view close];
}

static void each_ends_once_on_close(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>word word</body>");
    __block int found = 0, captured = 0, printed = 0;
    __block BOOL gave = NO;
    [view find:@"word" options:nil completion:^(BOOL yes) { found++; gave |= yes; }];
    [view captureRect:NSZeroRect completion:^(NSBitmapImageRep *image) { captured++; gave |= image != nil; }];
    [view PDFWithOptions:nil completion:^(NSData *pdf, NSError *error) { printed++; gave |= pdf != nil || !error; }];
    CHECK(found + captured + printed == 0, @"%d %d %d", found, captured, printed);
    [view close];
    letPass(0.3);
    CHECK(found == 1 && captured == 1 && printed == 1 && !gave, @"%d %d %d", found, captured, printed);
}

// A window's print runs beside the main thread, which WebKit draws the pages on
@interface WindowPrint : NSObject { @public NSMutableArray *told; void (^end)(BOOL); }
@end
@implementation WindowPrint
- (void)setShowsPrintPanel:(BOOL)shows { [told addObject:@(shows)]; }
- (BOOL)runOperation { [told addObject:@"in no window"]; return YES; }
- (void)runOperationModalForWindow:(NSWindow *)window delegate:(id)delegate didRunSelector:(SEL)selector contextInfo:(void *)context {
    [told addObject:window];
    end = [^(BOOL printed) { ((void (*)(id, SEL, id, BOOL, void *))objc_msgSend)(delegate, selector, self, printed, context); } copy];
}
@end
@interface PrintedPage : NSObject { @public WindowPrint *print; }
@end
@implementation PrintedPage
- (id)printOperationWithPrintInfo:(NSPrintInfo *)info { return print; }
@end
static void print_of_a_window(void) {
    PrintedPage *page = [[PrintedPage new] autorelease];
    WindowPrint *print = page->print = [[WindowPrint new] autorelease];
    print->told = [NSMutableArray array];
    __block int times = 0;
    __block BOOL gave = NO;
    void (^completion)(BOOL) = ^(BOOL printed) { times++; gave = printed; };
    EHWKPrint((id)page, (id)@"the window", NO, completion);
    CHECK([print->told isEqual:(@[@NO, @"the window"])] && times == 0, @"%@", print->told);
    print->end(YES);
    CHECK(times == 1 && gave);
    [print->told removeAllObjects];
    EHWKPrint((id)page, nil, YES, completion);
    CHECK([print->told isEqual:(@[@YES, @"in no window"])] && times == 2 && gave, @"%@", print->told);
    [print->end release];
}

#pragma mark - Downloads

static NSString *textFrom(NSString *name) {
    NSData *answer = [NSURLConnection sendSynchronousRequest:fetchRequest(name) returningResponse:NULL error:NULL];
    return [[[NSString alloc] initWithData:answer encoding:NSUTF8StringEncoding] autorelease];
}

static void cancelled_before_it_begins(void) {
    Fetcher *fetcher = fetcherTo(@"never.bin");
    __block int times = 0;
    __block BOOL offered = NO;
    void (^completion)(NSData *) = ^(NSData *data) { times++; offered |= data != nil; };
    id<EHEngineDownload> download = fetch(@"cached/never", fetcher);
    [download cancelWithResumeData:completion];
    CHECK(times == 0);
    letPass(0.5);
    CHECK(times == 1 && !offered && [fetcher->events count] == 0, @"%d %@", times, fetcher->events);
    CHECK([textFrom(@"cached/never") isEqual:@"1"], @"it was fetched");
    [download cancelWithResumeData:completion];
    CHECK(waitFor(^BOOL { return times == 2; }) && !offered);

    // A turn later WebKit has been asked, and may not have answered
    for (int i = 0; i < 5; i++) {
        Fetcher *other = fetcherTo([NSString stringWithFormat:@"soon%d.bin", i]);
        times = 0;
        offered = NO;
        download = fetch(@"soon.bin", other);
        turn(0.0005 * i, ^BOOL { return NO; });
        [download cancelWithResumeData:completion];
        CHECK(waitFor(^BOOL { return times == 1; }), @"%d", i);
        letPass(0.2);
        CHECK(times == 1 && (!offered || other->bytes) && ![other ended], @"%d: %d %@", i, times, other->events);
    }
}

// spec: EHApp.m pauseDownload: -- a pause is a cancel. What goes on after it doesn't ask again, if there is anything to go on from
static void paused_while_it_asks(void) {
    for (int answered = 0; answered < 2; answered++) @autoreleasepool {
        Fetcher *fetcher = fetcherTo(answered ? @"p1.bin" : @"p0.bin");
        fetcher->holds = YES;
        __block int times = 0;
        __block NSData *offered = nil;
        id<EHEngineDownload> download = fetch(@"dated.bin", fetcher);
        CHECK(waitFor(^BOOL { return fetcher->later != nil; }));
        if (answered) fetcher->later(fetcher->path, NO);
        [download cancelWithResumeData:^(NSData *data) { times++; offered = [data retain]; }];
        if (!answered) fetcher->later(fetcher->path, NO);
        CHECK(waitFor(^BOOL { return times > 0; }));
        letPass(0.2);
        CHECK(times == 1 && ![fetcher ended], @"%d %@", times, fetcher->events);
        CHECK(answered || (!offered && !fileAt(fetcher->path)), @"nothing was there yet");
        printf("  paused %s its answer: %s, and %lu bytes\n", answered ? "after" : "before", offered ? "resume data" : "none", (unsigned long)[fileAt(fetcher->path) length]);
        Fetcher *rest = fetcherTo(@"unasked.bin");
        if (offered) {
            [[[gEngine dataStoreForPartition:nil] resumeDownload:offered path:fetcher->path] setDelegate:rest];
            CHECK(waitFor(^BOOL { return [rest ended]; }) && ![rest->events containsObject:@"decide"], @"%@ %@", rest->events, rest->failure);
        } else {   // from the start, and the host knows the place
            unlink([fetcher->path fileSystemRepresentation]);
            [rest->path release]; rest->path = [fetcher->path copy];
            fetch(@"whole.bin", rest);
            CHECK(waitFor(^BOOL { return [rest ended]; }), @"%@", rest->events);
        }
        CHECK([fileAt(fetcher->path) isEqual:wholeFile()], @"%@ %@", rest->events, rest->failure);
        [offered release];
    }
}

static void unreadable_resume_data(void) {
    NSData *plain = [NSPropertyListSerialization dataWithPropertyList:@{@"a": @1} format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
    NSData *list = [NSPropertyListSerialization dataWithPropertyList:@[@1] format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
    for (NSData *data in @[[@"garbage" dataUsingEncoding:NSUTF8StringEncoding], [NSData data], plain, list]) {
        Fetcher *fetcher = fetcherTo(@"unread.bin");
        id<EHEngineDownload> download = [[gEngine dataStoreForPartition:nil] resumeDownload:data path:fetcher->path];
        CHECK(download && [[download url] isEqual:@""]);
        [download setDelegate:fetcher];
        CHECK(waitFor(^BOOL { return [fetcher ended]; }), @"%@", fetcher->events);
        letPass(0.1);
        CHECK([[fetcher->events lastObject] isEqual:@"fail"] && ![fetcher->events containsObject:@"decide"] && fetcher->failure && !fileAt(fetcher->path), @"%@", fetcher->events);
        printf("  %lu bytes: %s\n", (unsigned long)[data length], [[fetcher->failure localizedDescription] UTF8String]);
    }
}

// The file isn't as the download left it, or has gone
static void resumed_from_another_file(void) {
    for (int gone = 0; gone < 2; gone++) @autoreleasepool {
        Fetcher *fetcher = fetcherTo(gone ? @"gone.bin" : @"cut.bin");
        id<EHEngineDownload> download = fetch(@"dated.bin", fetcher);
        CHECK(waitFor(^BOOL { return fetcher->bytes >= 16384; }), @"%@", fetcher->events);
        __block NSData *offered = nil;
        __block int times = 0;
        [download cancelWithResumeData:^(NSData *data) { times++; offered = [data retain]; }];
        CHECK(waitFor(^BOOL { return times > 0; }) && offered);
        if (gone) unlink([fetcher->path fileSystemRepresentation]); else truncate([fetcher->path fileSystemRepresentation], 100);
        Fetcher *rest = fetcherTo(@"unasked.bin");
        [[[gEngine dataStoreForPartition:nil] resumeDownload:offered path:fetcher->path] setDelegate:rest];
        CHECK(waitFor(^BOOL { return [rest ended]; }) && [rest->events isEqual:@[@"fail"]], @"%d: %@", gone, rest->events);
        CHECK([fileAt(fetcher->path) length] == (gone ? 0 : 100));
        [offered release];
    }
}

static void places_it_cannot_go(void) {
    NSString *directory = [gDirectory stringByAppendingPathComponent:@"folder"], *inside = [directory stringByAppendingPathComponent:@"kept"];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    [[NSData dataWithBytes:"x" length:1] writeToFile:inside atomically:NO];
    for (NSString *place in @[@"nowhere/file.bin", @"folder"]) for (int overwrite = 0; overwrite < 2; overwrite++) {
        Fetcher *fetcher = fetcherTo(place);
        fetcher->overwrite = overwrite;
        fetch(@"whole.bin", fetcher);
        CHECK(waitFor(^BOOL { return [fetcher ended]; }), @"%@", fetcher->events);
        CHECK([[fetcher->events lastObject] isEqual:@"fail"] && [fetcher->failure code] == NSURLErrorCannotCreateFile, @"%@ %d: %@", place, overwrite, fetcher->failure);
    }
    CHECK([fileAt(inside) length] == 1);
}

// A load of a page that becomes a download ends as one that wasn't allowed, and the download is told of once, with its view
static void loads_that_become_downloads(void) {
    enum { ASKED, ANSWERED, WAYS };
    for (int way = 0; way < WAYS; way++) @autoreleasepool {
        Fetcher *fetcher = fetcherTo(way ? @"answered.bin" : @"asked.bin");
        Owner *owner = [[Owner new] autorelease];
        owner->fetcher = fetcher;
        [gEngine setDelegate:owner];
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        show(host, view, served(@"page"));
        if (way == ASKED) host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) { decision(EHPolicyDownload); } copy];
        else host->forResponse = EHPolicyDownload;
        [host->loads removeAllObjects];
        [view loadURL:served(@"whole.bin") number:5];
        CHECK(waitFor(^BOOL { return [fetcher ended] && [host->loads containsObject:@"fail 5"]; }), @"%d: %@ %@", way, host->loads, fetcher->events);
        letPass(0.2);
        CHECK([[host->loads filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'fail'"]] count] == 1, @"%d: %@", way, host->loads);
        CHECK([host->failure code] == NSURLErrorCancelled && [[host->failure domain] isEqual:NSURLErrorDomain], @"%d: %@", way, host->failure);
        CHECK(owner->started == 1 && owner->from == view && [[owner->download url] isEqual:served(@"whole.bin")], @"%d: %d", way, owner->started);
        CHECK([fetcher->events isEqual:(@[@"begin", @"response", @"decide", @"bytes", @"finish"])] && [fileAt(fetcher->path) isEqual:wholeFile()], @"%d: %@", way, fetcher->events);
        CHECK([[view currentURL] isEqual:served(@"page")], @"%d: %@", way, [view currentURL]);
        [host->onNavigate release]; host->onNavigate = nil;
        host->forResponse = EHPolicyAllow;
        show(host, view, served(@"page?after"));
        [gEngine setDelegate:nil];
        [view close];
    }
}

// Those a page asks for with <a download>, and by a frame: the app hears of the download, and of no navigation of the page
static void page_begins_downloads(void) {
    Owner *owner = [[Owner new] autorelease];
    [gEngine setDelegate:owner];
    Opener *host = opener();
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    [host->decided removeAllObjects];
    [host->loads removeAllObjects];
    NSArray *kinds = @[@[@"{ href: '/whole.bin', download: '' }", @(512 * 1024)], @[@"{ href: URL.createObjectURL(new Blob(['hello'])), download: 'b.txt' }", @5],
                       @[@"{ href: 'data:text/plain,hey', download: 'd.txt' }", @3], @[@"{ href: '/whole.bin', download: '', target: '_blank' }", @(512 * 1024)]];
    int begun = 0;
    for (NSArray *kind in kinds) {
        Fetcher *fetcher = owner->fetcher = fetcherTo([NSString stringWithFormat:@"begun%d", begun]);
        value(view, [NSString stringWithFormat:kClick, kind[0]]);
        CHECK(waitFor(^BOOL { return [fetcher ended]; }) && owner->started == ++begun && owner->from == view, @"%@: %@", kind, fetcher->events);
        CHECK([fileAt(fetcher->path) length] == [kind[1] unsignedIntegerValue] && fetcher->bytes == [kind[1] unsignedLongLongValue], @"%@: %llu, %@", kind, fetcher->bytes, fetcher->failure);
        CHECK([kind[0] rangeOfString:@".txt"].location == NSNotFound || [kind[0] rangeOfString:fetcher->name].location != NSNotFound, @"%@", fetcher->name);
    }
    CHECK([host->decided count] == 0 && [host->loads count] == 0 && [host->asked count] == 0, @"%@ %@", host->decided, host->loads);
    host->forResponse = EHPolicyDownload;
    Fetcher *fetcher = owner->fetcher = fetcherTo(@"framed.bin");
    value(view, @"(() => { const f = document.createElement('iframe'); f.src = '/whole.bin'; document.body.append(f); })(); ''");
    CHECK(waitFor(^BOOL { return [fetcher ended]; }) && owner->started == ++begun && [fileAt(fetcher->path) isEqual:wholeFile()], @"%@", fetcher->events);
    CHECK([host->loads count] == 0 && [[view currentURL] isEqual:served(@"page")], @"%@", host->loads);
    [gEngine setDelegate:nil];
    // With nobody to tell, there is nobody to say where it goes
    value(view, [NSString stringWithFormat:kClick, @"{ href: '/untold.bin', download: '' }"]);
    CHECK(waitFor(^BOOL { letPass(0.2); return [textFrom(@"closed/untold.bin") isEqual:@"yes"]; }));
    [view close];
}

// The delegate lets go of a download, or cancels it, inside each of its events
static void ended_inside_its_events(void) {
    for (int cancels = 0; cancels < 2; cancels++) @autoreleasepool {
        Fetcher *fetcher = fetcherTo(cancels ? @"inside1.bin" : @"inside0.bin");
        __block int times = 0;
        id<EHEngineDownload> download = fetch(@"whole.bin", fetcher);
        fetcher->onDecide = [^(id<EHEngineDownload> asking) {
            if (cancels) {
                for (int i = 0; i < 2; i++) [asking cancelWithResumeData:^(NSData *data) { times++; }];
                // One that fails before WebKit has cancelled it
                [(id<WKDownloadDelegate>)asking download:(id)[NSNull null] didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil] resumeData:nil];
            } else [asking setDelegate:nil];
        } copy];
        CHECK(waitFor(^BOOL { return cancels ? times == 2 : [fileAt(fetcher->path) isEqual:wholeFile()]; }), @"%d: %d %@", cancels, times, fetcher->events);
        letPass(0.2);
        CHECK(![fetcher ended] && times == 2 * cancels && (cancels ? !fileAt(fetcher->path) : YES), @"%d: %d %@", cancels, times, fetcher->events);
        [download setDelegate:nil];
    }
}

#pragma mark - Preferences

static EHViewConfiguration *asking(Host *host, NSDictionary *preferences) {
    EHViewConfiguration *configuration = childOf(nil, host, 1, @[preloadScript(kSays)]);
    [configuration setWebPreferences:preferences];
    return configuration;
}
static NSDictionary *with(NSDictionary *preferences, NSString *name, id value) {
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:preferences];
    all[name] = value;
    return all;
}
// What a class of the content's asks for, and Electron's defaults beside it, as 28.3.3 has them
static NSDictionary *usual(void) {
    return @{@"allowRunningInsecureContent": @NO, @"contextIsolation": @YES, @"nodeIntegration": @NO, @"nodeIntegrationInSubFrames": @NO,
             @"nodeIntegrationInWorker": @NO, @"sandbox": @YES, @"webSecurity": @YES, @"webviewTag": @NO, @"partition": [NSNull null], @"preload": @"app/p.js",
             @"images": @YES, @"javascript": @YES, @"webgl": @YES, @"plugins": @NO, @"experimentalFeatures": @NO, @"navigateOnDragDrop": @NO,
             @"enableBlinkFeatures": [NSNull null], @"defaultFontSize": @16, @"zoomFactor": @1, @"additionalArguments": [NSNull null], @"spellcheck": @YES};
}
static NSString *logOf(void (^doing)(void)) {   // what NSLog wrote meanwhile
    NSString *path = [gDirectory stringByAppendingPathComponent:@"log"];
    fflush(stderr);
    int kept = dup(2), file = open([path fileSystemRepresentation], O_CREAT | O_TRUNC | O_WRONLY, 0600);
    dup2(file, 2); close(file);
    doing();
    fflush(stderr);
    dup2(kept, 2); close(kept);
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}

// spec: EHWKPreferences.h -- each value is had, refused by name, or logged once
static void preferences_had_or_refused(void) {
    Opener *host = opener();
    NSArray *refused = @[@[@"contextIsolation", @NO], @[@"sandbox", @NO], @[@"webSecurity", @NO], @[@"nodeIntegration", @YES], @[@"nodeIntegrationInWorker", @YES],
        @[@"nodeIntegrationInSubFrames", @YES], @[@"allowRunningInsecureContent", @YES], @[@"enableRemoteModule", @YES], @[@"javascript", @NO], @[@"images", @NO],
        @[@"webgl", @NO], @[@"webaudio", @NO], @[@"plugins", @YES], @[@"experimentalFeatures", @YES], @[@"navigateOnDragDrop", @YES], @[@"nativeWindowOpen", @NO],
        @[@"enableBlinkFeatures", @"X"], @[@"disableBlinkFeatures", @"X"], @[@"affinity", @"x"], @[@"enableDeprecatedPaste", @YES],
        // Not what it says: a number, a word, nothing
        @[@"contextIsolation", @1], @[@"contextIsolation", @"true"], @[@"sandbox", [NSNull null]],
        @[@"session", @{}], @[@"partition", @"another"], @[@"commandLineSwitches", @"--x"], @[@"inventedToday", [NSNull null]]];
    for (NSArray *each in refused) {
        __block id made = nil;
        NSString *log = logOf(^{ made = [gEngine createViewWithConfiguration:asking(host, with(usual(), each[0], each[1]))]; });
        CHECK(!made && [log rangeOfString:[@"webPreferences." stringByAppendingString:each[0]]].location != NSNotFound, @"%@: %@", each, log);
    }
    CHECK([host->events count] == 0);

    CHECK(EHWKProgramSDK() == 0x000A0B00, @"%x", EHWKProgramSDK());
    CHECK(!EHWKRefusal(usual(), 0x000A0B00, YES) && !EHWKRefusal(nil, 0x000A0900, NO));
    CHECK([EHWKRefusal(nil, 0x000A0B00, YES) rangeOfString:@"isn't stated"].location != NSNotFound);
    for (NSString *name in @[@"allowRunningInsecureContent", @"contextIsolation", @"nodeIntegration", @"nodeIntegrationInSubFrames", @"nodeIntegrationInWorker", @"sandbox", @"webSecurity"]) {
        NSMutableDictionary *without = [[usual() mutableCopy] autorelease];
        [without removeObjectForKey:name];
        NSString *why = EHWKRefusal(without, 0x000A0B00, YES), *wanted = [NSString stringWithFormat:@"webPreferences.%@ isn't stated", name];
        CHECK([why isEqual:wanted] && !EHWKRefusal(without, 0x000A0B00, NO), @"%@", name);
    }
    CHECK([EHWKRefusal(usual(), 0x000A0900, YES) rangeOfString:@"allowRunningInsecureContent can't be false in a program linked with the SDK of 10.9"].location != NSNotFound);
    CHECK(EHWKRefusal(usual(), 0, YES) != nil);

    __block id<EHEngineView> view = nil;
    void (^make)(NSDictionary *) = ^(NSDictionary *preferences) { [view close]; view = [gEngine createViewWithConfiguration:asking(host, preferences)]; };
    CHECK([logOf(^{ make(usual()); }) isEqual:@""] && view);
    CHECK([logOf(^{ make(nil); }) isEqual:@""] && view);
    [(EHWKEngine *)gEngine setRunsWithoutReceipt:NO];
    make(usual());
    CHECK(view != nil);
    CHECK([logOf(^{ make(nil); }) rangeOfString:@"isn't stated"].location != NSNotFound && !view);
    [(EHWKEngine *)gEngine setRunsWithoutReceipt:YES];
    NSDictionary *losing = with(with(with(usual(), @"enableWebSQL", @YES), @"webviewTag", @YES), @"minimumFontSize", @9);
    NSString *first = logOf(^{ make(with(losing, @"worldSafeExecuteJavaScript", @NO)); });
    CHECK(view && [[first componentsSeparatedByString:@"has no effect"] count] == 4, @"%@", first);
    for (NSString *name in @[@"enableWebSQL", @"webviewTag", @"minimumFontSize"]) CHECK([first rangeOfString:name].location != NSNotFound, @"%@: %@", name, first);
    CHECK([logOf(^{ make(losing); }) isEqual:@""] && view, @"the app was told already");
    [view close];

    // The store that the preferences name is the view's
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:@"apart"];
    EHViewConfiguration *configuration = asking(host, with(usual(), @"partition", @"apart"));
    CHECK(![gEngine createViewWithConfiguration:configuration], @"it would have used the default store");
    [configuration setDataStore:store];
    view = [gEngine createViewWithConfiguration:configuration];
    CHECK(view != nil);
    [view close];
    [configuration setWebPreferences:usual()];
    CHECK(![gEngine createViewWithConfiguration:configuration], @"the default was named");
}

// A child is refused as any view is, and window.open then gives null
static void preferences_of_a_child(void) {
    Opener *host = opener();
    Host *child = [[Host new] autorelease];
    __block NSDictionary *its = with(usual(), @"sandbox", @NO);
    host->onOpenRequest = [^id<EHEngineView>(id<EHEngineView> view, EHOpenRequest *request) {
        EHViewConfiguration *configuration = childOf(request, child, 2, nil);
        [configuration setWebPreferences:its];
        keepChild([gEngine createViewWithConfiguration:configuration]);
        return gChild;
    } copy];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    CHECK([value(view, @"String(open('/page?child'))") isEqual:@"null"] && !gChild);
    its = with(usual(), @"zoomFactor", @2);
    CHECK([value(view, @"String(open('/page?child'))") isEqual:@"[object Window]"] && [gChild zoomFactor] == 2 && [view zoomFactor] == 1);
    endBoth(view);
}

static void preferences_applied(void) {
    Opener *host = opener();
    [[(EHWKEngine *)gEngine setup] setArgv:@[@"/app"]];
    id<EHEngineView> view = [gEngine createViewWithConfiguration:asking(host, with(with(usual(), @"zoomFactor", @1.5), @"additionalArguments", @[@"--window=7", @"b"]))];
    [view setPreloadScripts:@[preloadScript(@"require('electron').ipcRenderer.send('unit', process.argv.join())")]];
    for (int i = 0; i < 2; i++) {   // and in a page put in its place
        if (i) [view reloadInFreshPage];
        else [view loadURL:served(@"page") number:1];
        CHECK(waitFor(^BOOL { return [host->messages count] == i + 1; }) && [[host->messages lastObject] isEqual:@"/app,--window=7,b"], @"%@", host->messages);
        CHECK(waitFor(^BOOL { return [host count:@"finish"] == i + 1; }) && [value(view, @"String(innerWidth)") isEqual:@"200"], @"%@", value(view, @"String(innerWidth)"));
    }
    [view close];
    [[(EHWKEngine *)gEngine setup] setArgv:nil];
    view = [gEngine createViewWithConfiguration:asking(host, with(usual(), @"zoomFactor", @-1))];
    CHECK([view zoomFactor] == 1);
    [view close];
}

static NSString *settled(id<EHEngineView> view, NSString *body) {
    value(view, [NSString stringWithFormat:@"window.done = null; (async () => { %@ })().then((x) => { done = String(x); }, (e) => { done = 'rejects ' + e; }); ''", body]);
    waitFor(^BOOL { return ![value(view, @"String(done)") isEqual:@"null"]; });
    return value(view, @"String(done)");
}

// What EHWKPreferences.m says that every page has
static void preferences_as_they_are(void) {
    Opener *host = opener();
    id<EHEngineView> view = [gEngine createViewWithConfiguration:asking(host, usual())];
    show(host, view, served(@"page"));
    NSDictionary *facts = @{
        @"typeof require + typeof process + typeof module + typeof Buffer": @"undefinedundefinedundefinedundefined",   // nodeIntegration, sandbox
        @"typeof ipcRenderer + typeof contextBridge + typeof say": @"undefinedundefinedfunction",                       // contextIsolation
        @"typeof document.createElement('webview').loadURL": @"undefined",                                              // webviewTag
        @"typeof openDatabase": @"undefined", @"typeof AudioContext": @"function",                                      // enableWebSQL, webaudio
        @"String(document.createElement('canvas').getContext('webgl'))": @"[object WebGLRenderingContext]",
        @"document.characterSet": @"windows-1252", @"getComputedStyle(document.body).fontSize": @"16px",
        @"(() => { const e = document.createElement('pre'); document.body.append(e); return getComputedStyle(e).fontSize; })()": @"13px",
        @"(() => { const e = document.createElement('p'); e.style.fontSize = '1px'; document.body.append(e); return getComputedStyle(e).fontSize; })()": @"1px",
        @"(() => { const e = document.createElement('textarea'); document.body.append(e); return getComputedStyle(e).resize; })()": @"both"};
    for (NSString *script in facts) CHECK([value(view, script) isEqual:facts[script]], @"%@: %@", script, value(view, script));
    CHECK([settled(view, @"return await new Promise((ok) => { const w = new Worker(URL.createObjectURL(new Blob(['postMessage(typeof require + typeof process)']))); w.onmessage = (e) => ok(e.data); w.onerror = ok; })") isEqual:@"undefinedundefined"]);
    CHECK([settled(view, @"return await new Promise((ok) => { const f = document.createElement('iframe'); f.onload = () => ok(typeof f.contentWindow.require + typeof f.contentWindow.process + typeof f.contentWindow.say); f.src = '/page?f'; document.body.append(f); })") isEqual:@"undefinedundefinedundefined"]);
    CHECK([settled(view, @"return await new Promise((ok) => { const i = new Image(); i.onload = () => ok(i.width); i.onerror = () => ok('none'); i.src = 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7'; })") isEqual:@"1"]);
    // webSecurity: another origin's answer, which came, can't be read
    NSString *foreign = [served(@"cached/foreign") stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"localhost"];
    NSString *both = settled(view, [NSString stringWithFormat:@"return (await fetch('%@', { mode: 'no-cors' })).type + await fetch('%@').then(() => ' read', () => ' unread')", foreign, foreign]);
    CHECK([both isEqual:@"opaque unread"], @"%@", both);
    // allowRunningInsecureContent. The server counts what reaches it, by address; a WebSocket has no exception for this Mac's own
    NSString *(^asked)(NSString *) = ^(NSString *name) { return settled(view, [NSString stringWithFormat:@"return await (await fetch('/cached/%@')).text()", name]); };
    void (^connect)(NSString *) = ^(NSString *name) {
        settled(view, [NSString stringWithFormat:@"return await new Promise((ok) => { const s = new WebSocket('%@'); s.onerror = s.onopen = ok; })",
                       [served([@"cached/" stringByAppendingString:name]) stringByReplacingOccurrencesOfString:@"http:" withString:@"ws:"]]);
    };
    connect(@"plain");
    [view loadHTML:@"<body>secure</body>" baseURL:[NSURL URLWithString:@"https://unit.invalid/"]];
    CHECK(waitFor(^BOOL { return [value(view, @"location.protocol + document.body.textContent") isEqual:@"https:secure"]; }));
    connect(@"mixed");
    for (NSString *tag in @[@"script", @"iframe", @"img"])
        value(view, [NSString stringWithFormat:@"(() => { const e = document.createElement('%@'); e.src = '%@'; document.body.append(e); })(); ''", tag, served([@"cached/" stringByAppendingString:tag])]);
    letPass(2);
    show(host, view, served(@"page"));
    CHECK([asked(@"plain") isEqual:@"2"] && [asked(@"mixed") isEqual:@"1"], @"the page's, and the one that asks");
    CHECK([asked(@"script") isEqual:@"1"] && [asked(@"iframe") isEqual:@"1"], @"a script or a frame came through");
    CHECK([asked(@"img") isEqual:@"2"], @"WebKit now stops an image too: a difference less");
    [view close];
}

#pragma mark - What a page can do to the user

static void drop(WKWebView *page, NSArray *types, void (^fill)(NSPasteboard *)) {
    FullDrag *drag = [[FullDrag new] autorelease];
    drag->pasteboard = [NSPasteboard pasteboardWithUniqueName];
    [drag->pasteboard declareTypes:types owner:nil];
    fill(drag->pasteboard);
    [page draggingEntered:(id)drag];
    CHECK(waitFor(^BOOL { letPass(0.1); return [page draggingUpdated:(id)drag] != NSDragOperationNone; }));
    CHECK([page prepareForDragOperation:(id)drag] && [page performDragOperation:(id)drag]);
    [page concludeDragOperation:(id)drag];
    letPass(1);
    [drag->pasteboard releaseGlobally];
}
static void dropLink(WKWebView *page, NSString *url) {
    drop(page, @[NSURLPboardType, NSStringPboardType], ^(NSPasteboard *to) { [[NSURL URLWithString:url] writeToPasteboard:to]; [to setString:url forType:NSStringPboardType]; });
}

// spec: webPreferences.navigateOnDragDrop false
static void dropped_things_replace_no_page(void) {
    Opener *host = opener();
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    [host->decided removeAllObjects]; [host->loads removeAllObjects];
    NSString *file = [gDirectory stringByAppendingPathComponent:@"dropped.html"];
    CHECK([[NSFileManager defaultManager] createDirectoryAtPath:[gDirectory stringByAppendingPathComponent:@"x"] withIntermediateDirectories:YES attributes:nil error:NULL]);
    [@"<body>dropped</body>" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    void (^dropFile)(void) = ^{ drop(pageOf(view), @[NSFilenamesPboardType], ^(NSPasteboard *to) { [to setPropertyList:@[file] forType:NSFilenamesPboardType]; }); };
    for (int i = 0; i < 2; i++) {
        dropLink(pageOf(view), served(@"page?dropped"));
        dropFile();
    }
    // However it is written
    dropLink(pageOf(view), [[served(@"") stringByReplacingOccurrencesOfString:@"http://127.0.0.1" withString:@"HTTP://LocalHost"] stringByAppendingString:@"%70age?%7Edropped"]);
    dropLink(pageOf(view), [[served(@"") stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"LocalHost"] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]]);
    for (NSString *path in @[@"./page", @"a/../page", @"a/%2e%2e/page"]) dropLink(pageOf(view), served(path));
    drop(pageOf(view), @[NSStringPboardType], ^(NSPasteboard *to) { [to setString:served(@"a/../page") forType:NSStringPboardType]; });
    for (NSString *hostName in @[@"127.1", @"0x7f.1", @"loc%61lhost", @"@127.0.0.1"])
        dropLink(pageOf(view), [served(@"page") stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:hostName]);
    for (NSString *prefix in @[@"http:", @"http:////"])
        dropLink(pageOf(view), [served(@"page") stringByReplacingOccurrencesOfString:@"http://" withString:prefix]);
    dropLink(pageOf(view), [served(@"page") stringByReplacingOccurrencesOfString:@"127.0.0.1:" withString:@"127.0.0.1:0"]);
    for (NSString *name in @[@"./dropped.html", @"x/../dropped.html"])
        drop(pageOf(view), @[NSFilenamesPboardType], ^(NSPasteboard *to) {
            [to setPropertyList:@[[gDirectory stringByAppendingPathComponent:name]] forType:NSFilenamesPboardType];
        });
    // A page that was busy when it came
    run(view, @"setTimeout(() => { const end = Date.now() + 3000; while (Date.now() < end); }, 200); ''");
    dropLink(pageOf(view), served(@"page?busy"));
    letPass(3);
    CHECK([host->decided count] == 0 && [host->loads count] == 0 && [[view currentURL] isEqual:served(@"page")] && [value(view, @"location.href") isEqual:served(@"page")],
          @"%@ %@ %@", host->decided, host->loads, [view currentURL]);
    // The app's next load, and the page's, go as ever
    show(host, view, served(@"page?next"));
    dropLink(pageOf(view), served(@"page?dropped"));
    run(view, @"location = '/page?own'; ''");
    CHECK(waitFor(^BOOL { return [[view currentURL] isEqual:served(@"page?own")]; }));
    // One that goes by itself before WebKit gets to the drop: that move is its own, and the drop still replaces nothing
    run(view, @"setTimeout(() => { const end = Date.now() + 3000; while (Date.now() < end); location = '/page?later'; }, 200); ''");
    dropLink(pageOf(view), served(@"page?dropped"));
    CHECK(waitFor(^BOOL { return [[view currentURL] isEqual:served(@"page?later")]; }), @"%@", [view currentURL]);
    letPass(1);
    CHECK([[view currentURL] isEqual:served(@"page?later")] && ![host->decided containsObject:served(@"page?dropped")], @"%@", host->decided);
    [view close];
}

static void an_unhandled_drop(void) {
    Opener *host = opener();
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    value(view, @"addEventListener('dragover', e => e.preventDefault()); addEventListener('drop', () => window.got = 1); ''");
    [host->decided removeAllObjects];
    dropLink(pageOf(view), served(@"page?dropped"));
    CHECK([host->decided count] == 0 && [value(view, @"String(window.got)") isEqual:@"1"], @"%@", host->decided);
    [view close];
}

static void local_navigation_after_files(void) {
    NSMutableArray *paths = [NSMutableArray array];
    for (NSString *name in @[@"a.html", @"b.html", @"start.html", @"next.html"]) {
        NSString *file = [gDirectory stringByAppendingPathComponent:name];
        CHECK([@"<body>local</body>" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        [paths addObject:file];
    }
    Opener *host = opener();
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, [[NSURL fileURLWithPath:paths[2]] absoluteString]);
    drop(pageOf(view), @[NSFilenamesPboardType], ^(NSPasteboard *to) { [to setPropertyList:@[paths[0], paths[1]] forType:NSFilenamesPboardType]; });
    run(view, @"location = 'next.html'; ''");
    CHECK(turn(5, ^BOOL { return [[view currentURL] isEqual:[[NSURL fileURLWithPath:paths[3]] absoluteString]]; }), @"%@", [view currentURL]);
    value(view, @"addEventListener('dragover', e => e.preventDefault()); addEventListener('drop', e => { e.preventDefault(); window.got = e.dataTransfer.files[0].name; }); ''");
    drop(pageOf(view), @[NSFilenamesPboardType], ^(NSPasteboard *to) { [to setPropertyList:@[paths[0]] forType:NSFilenamesPboardType]; });
    CHECK([value(view, @"window.got") isEqual:@"a.html"]);
    run(view, @"location = 'a.html?KitDropDestination-test'; ''");
    NSString *wanted = [[[NSURL fileURLWithPath:paths[0]] absoluteString] stringByAppendingString:@"?KitDropDestination-test"];
    CHECK(turn(5, ^BOOL { return [[view currentURL] isEqual:wanted]; }), @"%@", [view currentURL]);
    // The accepting document may disappear before any of its timers run.
    value(view, @"addEventListener('dragover', e => e.preventDefault()); addEventListener('drop', e => { e.preventDefault(); location = 'next.html'; }); ''");
    drop(pageOf(view), @[NSFilenamesPboardType], ^(NSPasteboard *to) { [to setPropertyList:@[paths[1]] forType:NSFilenamesPboardType]; });
    CHECK(turn(5, ^BOOL { return [[view currentURL] isEqual:[[NSURL fileURLWithPath:paths[3]] absoluteString]]; }), @"%@", [view currentURL]);
    run(view, @"location = 'b.html'; ''");
    CHECK(turn(5, ^BOOL { return [[view currentURL] isEqual:[[NSURL fileURLWithPath:paths[1]] absoluteString]]; }), @"%@", [view currentURL]);
    [view close];
}

// A page that takes what is dropped, and goes there by itself, still may, with a referrer or without
static void a_page_goes_where_it_was_dropped(void) {
    for (NSString *policy in @[@"unsafe-url", @"no-referrer"]) @autoreleasepool {
        Opener *host = opener();
        id<EHEngineView> view = viewFor(host, 1, nil);
        show(host, view, served(@"page"));
        value(view, [NSString stringWithFormat:@"document.head.innerHTML = '<meta name=referrer content=%@>'; addEventListener('dragover', (e) => e.preventDefault());"
            "addEventListener('drop', (e) => { e.preventDefault(); e.stopImmediatePropagation(); location = e.dataTransfer.getData('text/uri-list'); }, true); ''", policy]);
        [host->decided removeAllObjects];
        dropLink(pageOf(view), served(@"page?dropped"));
        CHECK(waitFor(^BOOL { return [[view currentURL] isEqual:served(@"page?dropped")]; }) && [host->decided isEqual:@[served(@"page?dropped")]], @"%@: %@", policy, host->decided);
        [view close];
    }
}

// A drop that WebKit takes without a word to our script and without a load. What the page does next is its own, at once and wherever it goes
static void a_drop_that_ends_in_nothing(void) {
    NSString *none = [gDirectory stringByAppendingPathComponent:@"one.html"], *other = [gDirectory stringByAppendingPathComponent:@"two.html"];
    for (NSString *file in @[none, other]) [@"<body>dropped</body>" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    enum { TWO_FILES, TEXT_IN_A_SANDBOX, LINK_IN_A_SANDBOX, FILE_IN_A_SANDBOX, WRITTEN_ANEW, WAYS };
    for (int way = 0; way < WAYS; way++) @autoreleasepool {
        Opener *host = opener();
        id<EHEngineView> view = viewFor(host, 1, nil);
        show(host, view, served(@"page"));
        NSString *referrer = @"document.head.innerHTML = '<meta name=referrer content=no-referrer>';";
        if (way == WRITTEN_ANEW) value(view, [NSString stringWithFormat:@"document.open(); document.write('<html><head></head><body>anew</body></html>'); document.close(); %@"
            "addEventListener('dragover', (e) => e.preventDefault()); addEventListener('drop', (e) => { e.preventDefault(); window.took = 1; }); ''", referrer]);
        else if (way >= TEXT_IN_A_SANDBOX) {
            value(view, [referrer stringByAppendingString:@"document.body.innerHTML = '<iframe sandbox style=\"position:fixed;inset:0;width:100%;height:100%;border:0\" srcdoc=\"<textarea style=\\'position:fixed;inset:0;width:100%;height:100%\\'></textarea>\"></iframe>'; ''"]);
            CHECK([value(view, @"String(frames.length)") isEqual:@"1"]);
            letPass(1);   // until it is laid out
        } else value(view, [referrer stringByAppendingString:@"''"]);
        [host->decided removeAllObjects];
        NSString *link = served(@"page?dropped");
        if (way == TEXT_IN_A_SANDBOX) drop(pageOf(view), @[NSStringPboardType], ^(NSPasteboard *to) { [to setString:@"words" forType:NSStringPboardType]; });
        else if (way == LINK_IN_A_SANDBOX || way == WRITTEN_ANEW) dropLink(pageOf(view), link);
        else drop(pageOf(view), @[NSFilenamesPboardType], ^(NSPasteboard *to) {
            [to setPropertyList:way == TWO_FILES ? @[none, other] : @[none] forType:NSFilenamesPboardType]; });
        CHECK([host->decided count] == 0 && [[view currentURL] isEqual:served(@"page")], @"%d: %@", way, host->decided);
        if (way == WRITTEN_ANEW) CHECK([value(view, @"String(window.took)") isEqual:@"1"]);
        NSString *to = way == LINK_IN_A_SANDBOX || way == WRITTEN_ANEW ? link : served(@"page?own");
        run(view, [NSString stringWithFormat:@"location = '%@'; ''", to]);
        CHECK(turn(5, ^BOOL { return [[view currentURL] isEqual:to]; }), @"%d: %@ %@", way, [view currentURL], host->decided);
        [view close];
    }
}

// The same where a frame of the page took it: what the page does next is its own
static void a_frame_takes_a_drop(void) {
    Opener *host = opener();
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    value(view, @"document.head.innerHTML = '<meta name=referrer content=no-referrer>'; document.body.innerHTML = '<iframe style=\"position:fixed;inset:0;width:100%;height:100%;border:0\"></iframe>';"
        "document.querySelector('iframe').srcdoc = '<script>addEventListener(\"dragover\", (e) => e.preventDefault()); addEventListener(\"drop\", (e) => { e.preventDefault(); parent.took = true; });</' + 'script>'; ''");
    CHECK(waitFor(^BOOL { return [value(view, @"document.querySelector('iframe').contentDocument.URL + document.querySelector('iframe').contentDocument.readyState") isEqual:@"about:srcdoccomplete"]; }));
    letPass(0.5);   // until it is laid out
    dropLink(pageOf(view), served(@"page?dropped"));
    CHECK(waitFor(^BOOL { return [value(view, @"String(window.took)") isEqual:@"true"]; }));
    run(view, @"location = '/page?own'; ''");
    CHECK(waitFor(^BOOL { return [[view currentURL] isEqual:served(@"page?own")]; }), @"%@", host->decided);
    [view close];
}

// Counts instead of being put away; it is never shown
@interface StandInMenu : NSMenu { @public int putAway; }
@end
@implementation StandInMenu
- (void)cancelTrackingWithoutAnimation { putAway++; }
@end
@interface MenuOwner : NSObject <NSMenuDelegate>
@end
@implementation MenuOwner
- (void)take {}
@end
// A stand-in: the real menu would be on the screen, and is for the guest. Shaped as WebViewImpl::requestDOMPasteAccess makes it
static void paste_menu_is_put_away(void) {
    MenuOwner *owner = [[MenuOwner new] autorelease], *other = [[MenuOwner new] autorelease];
    int (^opened)(NSString *, NSArray *, id, id) = ^(NSString *title, NSArray *items, id target, id delegate) {
        StandInMenu *menu = [[[StandInMenu alloc] initWithTitle:title] autorelease];
        for (NSString *item in items) [[menu addItemWithTitle:item action:@selector(take) keyEquivalent:@""] setTarget:target];
        [menu setDelegate:delegate];
        [[NSNotificationCenter defaultCenter] postNotificationName:NSMenuDidBeginTrackingNotification object:menu];
        letPass(0.1);
        return menu->putAway;
    };
    CHECK(opened(@"Paste", @[@"Paste"], owner, owner) == 2, @"at once, and once more when it is up");
    CHECK(opened(@"", @[@"Paste"], owner, owner) == 0, @"a context menu has no title");
    CHECK(opened(@"Edit", @[@"Paste"], owner, owner) == 0);
    CHECK(opened(@"Paste", @[@"Paste", @"Copy"], owner, owner) == 0);
    CHECK(opened(@"Paste", @[@"Paste"], other, owner) == 0);
    CHECK(opened(@"Paste", @[@"Paste"], nil, nil) == 0, @"an app's own menu");
    CHECK(opened(@"Paste", @[], nil, owner) == 0);
}

#pragma mark -

static NSString *textOf(EHIPCPayload *message) { return [firstArgument(message, @"unit") description]; }
static EHIPCPayload *replied(NSString *text) { return wkAnswer(text); }
static const EHForms kForms = {.textOf = textOf, .resultOf = wkResultOf, .reply = replied, .attributed = YES};

#define CASE(name) {#name, name, 0, NULL}
static const EHCase kCases[] = {
    CASE(open_tells_the_host), CASE(no_child_no_view), CASE(child_and_opener), CASE(child_on_its_way), CASE(blank_finishes), CASE(blank_child), CASE(child_refused), CASE(close_while_opening),
    CASE(child_with_schemes), CASE(child_written_in_early), CASE(dialogs_answered_late), CASE(permissions), CASE(notifications_denied),
    CASE(capture_what_was_asked), CASE(each_ends_once_on_close), CASE(print_of_a_window), CASE(cancelled_before_it_begins), CASE(paused_while_it_asks),
    CASE(unreadable_resume_data), CASE(resumed_from_another_file), CASE(places_it_cannot_go), CASE(loads_that_become_downloads), CASE(page_begins_downloads), CASE(ended_inside_its_events),
    CASE(preferences_had_or_refused), CASE(preferences_of_a_child), CASE(preferences_applied), CASE(preferences_as_they_are),
    CASE(an_unhandled_drop), CASE(local_navigation_after_files),
    CASE(dropped_things_replace_no_page), CASE(a_page_goes_where_it_was_dropped), CASE(a_drop_that_ends_in_nothing), CASE(a_frame_takes_a_drop), CASE(paste_menu_is_put_away),
};
id<EHEngine> makeTestEngine(void) { return wkTestEngine(); }

int main(int argc, char **argv) {
    leaveNoCrashReport();
    return wkMain(argc, argv, kCases, sizeof kCases / sizeof kCases[0], &kForms, 300, nil);
}
