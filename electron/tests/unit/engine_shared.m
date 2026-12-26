// The cases that every engine must pass.
#import <mach-o/getsect.h>
#import <mach-o/ldsyms.h>
#import <sys/time.h>
#import "engine_host.h"
#import "EHApp.h"
#import "EHWindow.h"

void preload_before_page(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, @"window.order = 'preload'");
    load(host, view, @"a", @"<script>window.order += ' page'</script>");
    CHECK([value(view, @"window.order") isEqual:@"preload page"], @"%@", value(view, @"window.order"));
    EHPreloadScript *first = [[EHPreloadScript new] autorelease], *second = [[EHPreloadScript new] autorelease];
    [first setSource:@"window.order = 'one'"];
    [second setSource:@"window.order += ' two'"];
    [view setPreloadScripts:@[first, second]];
    CHECK([value(view, @"window.order") isEqual:@"preload page"], @"it changed the document already there");
    load(host, view, @"b", @"");
    CHECK([value(view, @"window.order") isEqual:@"one two"], @"%@", value(view, @"window.order"));
    [view close];
}

void message_in(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 41, nil);
    NSString *sent = @"{\"channel\": \"a\",  \"args\":[\"\u2028\\u2028\u00e9\"]}";
    load(host, view, @"a", [NSString stringWithFormat:@"<meta charset=utf-8><script>__electronHostBridge.send('%@')</script>",
        [sent stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"]]);
    CHECK([host->messages isEqual:@[sent]], @"%@", host->messages);
    EHFrameRef *frame = [host->frames firstObject];
    CHECK([frame viewId] == 41 && ![frame attributed]);
    CHECK([[frame documentId] length] && ![frame frameId]);
    CHECK([[frame url] isEqual:@"http://unit.invalid/a"], @"%@", [frame url]);
    CHECK([[frame origin] isEqual:@"http://unit.invalid"], @"%@", [frame origin]);
    [view close];
}

static NSString *const kReceiver =
    @"<script>window.got = ''; window.__electronRuntime = {dispatch: function (m) { got += JSON.stringify(m); }};</script>";

void push(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", kReceiver);
    [view pushMessage:payload(@"{\"channel\":\"c\",\"args\":[1,\"x\"]}") toFrame:nil];
    CHECK([value(view, @"got") isEqual:@"{\"channel\":\"c\",\"args\":[1,\"x\"]}"], @"%@", value(view, @"got"));
    load(host, view, @"b", @"");
    [view pushMessage:payload(@"1") toFrame:nil];   // a page without the runtime: nothing happens
    [view close];
    [view pushMessage:payload(@"1") toFrame:nil];
}

void evaluate(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"");
    CHECK([value(view, @"1+1") isEqual:@"2"], @"%@", value(view, @"1+1"));
    CHECK([value(view, @"undefined") isEqual:@""] , @"%@", value(view, @"undefined"));   // as WebKit1 gives it
    [view close];
}

void document_id_changes(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, @"__electronHostBridge.send('preload')");
    NSString *page = @"<iframe></iframe><script>frames[0].x = 1; __electronHostBridge.send('page')</script>";
    load(host, view, @"a", page);
    load(host, view, @"b", page);
    NSMutableOrderedSet *ids = [NSMutableOrderedSet orderedSet];
    for (EHFrameRef *frame in host->frames) [ids addObject:[frame documentId]];
    CHECK([ids count] == 2, @"%@ from %@", ids, host->messages);
    CHECK([[[host->frames firstObject] documentId] isEqual:ids[0]] && [[[host->frames lastObject] documentId] isEqual:ids[1]]);
    CHECK([[(EHFrameRef *)[host->frames firstObject] url] hasSuffix:@"/a"]);
    CHECK([[(EHFrameRef *)[host->frames lastObject] url] hasSuffix:@"/b"]);
    [view close];
}

void push_to_old_document_is_dropped(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    NSString *page = [kReceiver stringByAppendingString:@"<script>__electronHostBridge.send('here')</script>"];
    load(host, view, @"a", page);
    EHFrameRef *old = [host->frames lastObject];
    load(host, view, @"b", page);
    [view pushMessage:payload(@"1") toFrame:old];
    CHECK([value(view, @"got") isEqual:@""], @"%@", value(view, @"got"));
    [view pushMessage:payload(@"2") toFrame:nil];
    [view pushMessage:payload(@"3") toFrame:[host->frames lastObject]];
    CHECK([value(view, @"got") isEqual:@"23"], @"%@", value(view, @"got"));
    [view close];
}

void delegate_per_view(void) {
    Host *one = [[Host new] autorelease], *two = [[Host new] autorelease];
    id<EHEngineView> first = viewFor(one, 1, nil), second = viewFor(two, 2, nil);
    CHECK([first viewId] == 1 && [second viewId] == 2 && [first delegate] == one && [second delegate] == two);
    load(one, first, @"a", @"<title>one</title><script>__electronHostBridge.send('1')</script>");
    CHECK([two->events count] == 0, @"%@", two->events);
    NSArray *before = [[one->events copy] autorelease];
    load(two, second, @"b", @"<title>two</title><script>__electronHostBridge.send('2')</script>");
    CHECK([one->events isEqual:before], @"%@", one->events);
    CHECK([one->messages isEqual:@[@"1"]] && [two->messages isEqual:@[@"2"]]);
    CHECK([[two->frames lastObject] viewId] == 2);
    [first close];
    CHECK([value(second, @"document.title") isEqual:@"two"]);
    [second close];
}

void view_object_is_stable(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    NSView *object = [view view];
    CHECK(object != nil && NSEqualRects([object frame], NSMakeRect(0, 0, 300, 200)));
    [view loadURL:@"about:blank"];
    CHECK(turn(10, ^BOOL { return [host count:@"finish"] == 1; }), @"%@", host->events);
    CHECK([[view currentURL] isEqual:@"about:blank"], @"%@", [view currentURL]);
    [view reloadInFreshPage];
    CHECK(turn(10, ^BOOL { return [host count:@"finish"] == 2; }), @"%@", host->events);
    CHECK([view view] == object);
    // spec: EHEngine.h view -- what menus send down the responder chain
    for (NSString *action in @[@"zoomPageIn:", @"zoomPageOut:", @"resetPageZoom:"])
        CHECK([object respondsToSelector:NSSelectorFromString(action)], @"%@", action);
    [view close];
    CHECK([view view] == object);
}

void event_order(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<title>T</title>");
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- the title comes on a timer of its own, before or after the finish
    CHECK(turn(5, ^BOOL { return [host count:@"title T"] > 0; }), @"%@", host->events);
    CHECK([host->events count] == 4 && [host->events indexOfObject:@"title T"] > 1, @"%@", host->events);
    [host->events removeObject:@"title T"];
    CHECK([host->events isEqual:(@[@"start", @"commit", @"finish"])], @"%@", host->events);
    CHECK([host->finishedURL isEqual:@"http://unit.invalid/a"], @"%@", host->finishedURL);
    [view close];
}

void close_inside_event(void) {
    Host *host = [[Host new] autorelease];
    @autoreleasepool {
        id<EHEngineView> view = viewFor(host, 1, nil);
        host->onFinish = [^(id<EHEngineView> from) { [from close]; } copy];
        load(host, view, @"a", @"<title>T</title><script>setInterval(function () { document.title += 'x'; }, 5)</script>");
        CHECK([view closed]);
        quiet(host, view);
        begin(view, @"b", @"");
        [view loadURL:@"about:blank"];
        [view reloadIgnoringCache:NO];
        quiet(host, view);
    }
    turn(0.1, nil);   // and now without the view
}

void close_inside_dialog(void) {
    for (int accepted = 0; accepted < 2; accepted++) {
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        load(host, view, @"a", @"");
        host->onDialog = [^(id<EHEngineView> from, void (^decision)(BOOL)) { [from close]; decision(accepted); } copy];
        NSString *given = value(view, @"String(confirm('sure?'))");
        CHECK([given isEqual:accepted ? @"true" : @"false"], @"%@", given);
        CHECK([[host->events lastObject] isEqual:@"confirm sure?"]);
        CHECK([view closed]);
        quiet(host, view);
    }
}

void close_twice(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"");
    [view close];
    [view close];
    CHECK([view closed]);
    __block int times = 0;
    __block BOOL failed = NO;
    [view evaluate:@"1" inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) {
        times++;
        failed = !result && error;
    }];
    turn(0.3, nil);
    CHECK(times == 1 && failed, @"%d completions", times);
}

// spec: EHWindow.m teardown, before there was an engine -- the page is stopped while its delegates still listen, so the
//       host hears of the load that ends
void close_while_loading(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    if (gDefers) {   // the failure could only come after the close, and so never does
        host->onStart = [^(id<EHEngineView> from) { [from close]; } copy];
        [view loadURL:served(@"page")];   // not loadHTML:, which EHEngine.h excepts from a close at this moment
        CHECK(turn(5, ^BOOL { return [view closed]; }));
        quiet(host, view);
        CHECK([host->events isEqual:@[@"start"]], @"%@", host->events);
        return;
    }
    begin(view, @"a", @"");
    CHECK([host->events isEqual:@[@"start"]], @"%@", host->events);
    [view close];
    CHECK([host->events isEqual:(@[@"start", @"fail"])], @"%@", host->events);
    CHECK([host->failure code] == NSURLErrorCancelled && [host->failedURL isEqual:@"http://unit.invalid/a"],
          @"%@ %@", host->failure, host->failedURL);
    quiet(host, view);
}

// What find: gives, and whether it gave it once
static BOOL found(id<EHEngineView> view, NSString *text, NSDictionary *options) {
    __block int times = 0;
    __block BOOL result = NO;
    [view find:text options:options completion:^(BOOL given) { times++; result = given; }];
    turn(5, ^BOOL { return times > 0; });
    CHECK(times == 1, @"%d completions", times);
    return result;
}

static NSString *const kSelected = @"getSelection().toString()";

static NSString *const kSelectedAt = @"String(getSelection().rangeCount && getSelection().getRangeAt(0).startOffset)";

void find_hit_and_miss(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>word Word word</body>");
    CHECK(!found(view, @"absent", nil));
    CHECK(found(view, @"word", nil) && [value(view, kSelectedAt) isEqual:@"0"], @"%@", value(view, kSelectedAt));
    CHECK(found(view, @"word", nil) && [value(view, kSelectedAt) isEqual:@"5"], @"%@", value(view, kSelectedAt));
    CHECK(found(view, @"word", @{@"backward": @YES}) && [value(view, kSelectedAt) isEqual:@"0"], @"%@", value(view, kSelectedAt));
    CHECK(found(view, @"word", @{@"matchCase": @YES}) && [value(view, kSelectedAt) isEqual:@"10"], @"%@", value(view, kSelectedAt));
    CHECK(found(view, @"word", nil) && [value(view, kSelectedAt) isEqual:@"0"], @"it did not wrap: %@", value(view, kSelectedAt));
    CHECK([value(view, kSelected) isEqual:@"word"]);
    [view stopFind];
    CHECK([value(view, kSelected) isEqual:@""]);
    [view close];
    CHECK(!found(view, @"word", nil));
}

void history(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    CHECK([[view historyURL] isEqual:@""] && ![view goBack] && ![view goToIndex:0], @"%@", [view historyURL]);
    NSString *one = @"data:text/html,one", *two = @"data:text/html,two", *three = @"data:text/html,three";
    show(host, view, one);
    CHECK(![view canGoBack] && ![view canGoForward]);
    show(host, view, two);
    show(host, view, three);
    CHECK([view canGoBack] && ![view canGoForward]);
    CHECK([[view historyURL] isEqual:three], @"%@", [view historyURL]);
    // spec: EHEngine.h historyURL -- the entry being moved to, before that load commits
    void (^arrives)(NSString *) = ^(NSString *text) {
        CHECK(turn(5, ^BOOL { return [value(view, @"document.body.innerText") isEqual:text]; }), @"not at %@", text);
    };
    CHECK([view goBack] && [[view historyURL] isEqual:two], @"%@", [view historyURL]);
    arrives(@"two");
    CHECK([view canGoForward] && [view goForward] && [[view historyURL] isEqual:three], @"%@", [view historyURL]);
    arrives(@"three");
    CHECK([view goToIndex:0] && [[view historyURL] isEqual:one], @"%@", [view historyURL]);
    arrives(@"one");
    CHECK(![view canGoBack] && [view goToIndex:2] && [[view historyURL] isEqual:three], @"%@", [view historyURL]);
    arrives(@"three");
    CHECK(![view goToIndex:3] && [[view historyURL] isEqual:three], @"%@", [view historyURL]);
    [view close];
}

void clear_history(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, @"data:text/html,one");
    show(host, view, @"data:text/html,two");
    CHECK([view canGoBack]);
    [view clearHistory];
    CHECK(![view canGoBack] && ![view canGoForward] && ![view goBack]);
    show(host, view, @"data:text/html,three");
    show(host, view, @"data:text/html,four");
    CHECK([view canGoBack], @"it keeps no history any more");
    [view close];
}

void editing_select_all(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>all of <b>this</b></body>");
    [view performEditingCommand:@"selectAll"];
    CHECK([value(view, kSelected) isEqual:@"all of this"], @"%@", value(view, kSelected));
    [view performEditingCommand:@"unselect"];
    CHECK([value(view, kSelected) isEqual:@""], @"%@", value(view, kSelected));
    [view performEditingCommand:@"no such command"];
    [view performEditingCommand:nil];
    load(host, view, @"b", @"<body contenteditable>text</body>");
    value(view, @"document.body.focus()");
    [view performEditingCommand:@"selectAll"];
    [view performEditingCommand:@"delete"];
    CHECK([value(view, @"document.body.innerText.trim()") isEqual:@""], @"%@", value(view, @"document.body.innerText"));
    [view close];
}

void capture_size(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body style='margin:0;background:#ff0000'><div style='height:20px;background:#0000ff'></div></body>");
    __block NSBitmapImageRep *image = nil;
    __block int times = 0;
    NSBitmapImageRep *(^capture)(NSRect) = ^NSBitmapImageRep *(NSRect rect) {
        times = 0;
        [view captureRect:rect completion:^(NSBitmapImageRep *given) { times++; image = [[given retain] autorelease]; }];
        turn(5, ^BOOL { return times > 0; });
        CHECK(times == 1, @"%d completions", times);
        return image;
    };
    CHECK(NSEqualSizes([capture(NSZeroRect) size], NSMakeSize(300, 200)), @"%@", image);
    CGFloat red = 0, green = 0, blue = 0, alpha = 0;
    [[[image colorAtX:[image pixelsWide] / 2 y:[image pixelsHigh] - 2] colorUsingColorSpaceName:NSDeviceRGBColorSpace]
        getRed:&red green:&green blue:&blue alpha:&alpha];
    CHECK(red > 0.9 && blue < 0.2, @"the page is not in it: %f %f %f %f", red, green, blue, alpha);
    CHECK(NSEqualSizes([capture(NSMakeRect(10, 20, 40, 30)) size], NSMakeSize(40, 30)), @"%@", image);
    [view close];
    CHECK(capture(NSZeroRect) == nil);
}

void pdf_header(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>text</body>");
    __block NSData *pdf = nil;
    __block NSError *failure = nil;
    __block int times = 0;
    void (^completion)(NSData *, NSError *) = ^(NSData *data, NSError *error) {
        times++;
        pdf = [[data retain] autorelease];
        failure = [[error retain] autorelease];
    };
    [view PDFWithOptions:nil completion:completion];
    turn(5, ^BOOL { return times > 0; });
    CHECK(times == 1 && !failure && [pdf length] > 4 && memcmp([pdf bytes], "%PDF", 4) == 0, @"%d %@", times, failure);
    [view close];
    [view PDFWithOptions:nil completion:completion];
    turn(5, ^BOOL { return times > 1; });
    CHECK(times == 2 && !pdf && failure, @"%d %@", times, failure);
}

void print_operation(void) {
    gPrinted = [[NSMutableArray alloc] init];
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>text</body>");
    __block int times = 0;
    __block BOOL printed = NO;
    void (^completion)(BOOL) = ^(BOOL given) { times++; printed = given; };
    [view printShowingPanel:YES completion:completion];
    settle();
    CHECK([gPrinted isEqual:(@[@YES, @"run"])] && times == 1 && printed, @"%@ %d", gPrinted, times);
    [gPrinted removeAllObjects];
    [view printShowingPanel:NO completion:completion];
    settle();
    CHECK([gPrinted isEqual:(@[@NO, @"run"])] && times == 2 && !printed, @"%@ %d", gPrinted, times);
    [gPrinted removeAllObjects];
    [view close];
    [view printShowingPanel:YES completion:completion];
    settle();
    CHECK([gPrinted count] == 0 && times == 3 && !printed, @"%@ %d", gPrinted, times);
}

void freeze_one_view(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> first = viewFor(host, 1, nil), second = viewFor(host, 2, nil);
    NSView *parent = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 200)] autorelease];
    for (id<EHEngineView> view in @[first, second]) {
        [[view view] setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        [parent addSubview:[view view]];
    }
    CHECK(![first isFrozen]);
    [first setFrozen:YES];
    CHECK([first isFrozen] && ![second isFrozen]);
    [parent setFrameSize:NSMakeSize(400, 260)];
    CHECK(NSEqualRects([[second view] frame], NSMakeRect(0, 0, 400, 260)), @"%@", NSStringFromRect([[second view] frame]));
    // its size held, and its top left corner where it was
    CHECK(NSEqualRects([[first view] frame], NSMakeRect(0, 60, 300, 200)), @"%@", NSStringFromRect([[first view] frame]));
    [parent setFrameSize:NSMakeSize(420, 250)];
    CHECK(NSEqualRects([[first view] frame], NSMakeRect(0, 50, 300, 200)), @"%@", NSStringFromRect([[first view] frame]));
    [first setFrozen:NO];
    CHECK(![first isFrozen]);
    CHECK(NSEqualRects([[first view] frame], NSMakeRect(0, 0, 420, 250)), @"%@", NSStringFromRect([[first view] frame]));
    CHECK(NSEqualRects([[second view] frame], NSMakeRect(0, 0, 420, 250)), @"%@", NSStringFromRect([[second view] frame]));
    [first close];
    [second close];
}

// spec: EHEngine.h viewWantsToClose: -- WebKit1 doesn't tell the host of it
void page_closes_itself(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<body>word</body>");
    value(view, @"window.close(); ''");
    turn(0.2, nil);
    CHECK([host->events count] && [host count:@"wantsToClose"] == 0 && ![view closed], @"%@", host->events);
    [view close];
}

#pragma mark - The number of a load

void load_numbers(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    // Acts, waits for one more of this event, and compares all the events since
    void (^expect)(NSString *, NSArray *, void (^)(void)) = ^(NSString *event, NSArray *wanted, void (^act)(void)) {
        NSUInteger before = [host count:event];
        act();
        CHECK(turn(10, ^BOOL { return [host count:event] > before; }), @"no %@: %@", event, host->loads);
        CHECK([host->loads isEqual:wanted], @"%@, not %@", host->loads, wanted);
        CHECK([view eventLoadNumber] == 0, @"%ld outside an event", (long)[view eventLoadNumber]);
        [host->loads removeAllObjects];
    };
    void (^link)(NSString *) = ^(NSString *url) {
        value(view, [NSString stringWithFormat:@"var a = document.createElement('a'); a.href = '%@'; "
            "document.body.appendChild(a); a.click(); ''", url]);
    };
    NSArray *none = @[@"start 0", @"commit 0", @"finish 0"];
    int listening;
    NSString *silent = silentURL(&listening), *page = served(@"page");

    expect(@"start", @[@"start 1"], ^{ [view loadURL:silent number:1]; });
    expect(@"finish", @[@"fail 1", @"start 2", @"commit 0", @"finish 2"], ^{ [view loadURL:page number:2]; });
    // What nobody numbered, though each is a load of a page that had a number
    expect(@"finish", none, ^{ link(served(@"page?link")); });
    expect(@"finish", @[@"start 3", @"commit 0", @"finish 3"], ^{ [view loadURL:page number:3]; });
    expect(@"finish", none, ^{ [view reloadIgnoringCache:NO]; });
    expect(@"finish", none, ^{ [view reloadIgnoringCache:YES]; });
    expect(@"finish", none, ^{ value(view, @"location.reload()"); });
    expect(@"finish", none, ^{ [view reloadInFreshPage]; });
    expect(@"finish", none, ^{ [view loadURL:served(@"page?plain")]; });
    expect(@"finish", none, ^{ CHECK([view goBack]); });
    // Its own end, and not that of what the page began instead
    expect(@"finish", @[@"start 4", @"commit 0", @"finish 4"], ^{ [view loadURL:served(@"redirect") number:4]; });
    expect(@"fail", @[@"start 5", @"fail 5"], ^{ [view loadURL:nobodysURL() number:5]; });
    expect(@"finish", @[@"start 6", @"fail 6", @"start 0", @"commit 0", @"finish 0"], ^{
        [view loadURL:silent number:6];
        CHECK(turn(5, ^BOOL { return [host->loads count] == 1; }));
        link(page);
    });
    // One that never started: a place in the page that is shown
    expect(@"inPage", @[], ^{ [view loadURL:[page stringByAppendingString:@"#there"] number:7]; });
    expect(@"finish", none, ^{ link(served(@"page?after")); });
    // One replaced before it started, and one begun inside another's event
    __block void (^held)(EHPolicy) = nil;
    host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {
        if (held) decision(EHPolicyAllow); else held = [decision copy];
    } copy];
    [view loadURL:page number:8];
    settle();
    expect(@"finish", @[@"start 9", @"commit 0", @"finish 9"], ^{ [view loadURL:page number:9]; });
    held(EHPolicyAllow);
    [held release];
    turn(0.1, nil);
    CHECK([host->loads count] == 0, @"%@", host->loads);
    __block NSInteger after = -1;
    host->onFinish = [^(id<EHEngineView> from) {
        if (after >= 0) return;
        [from loadURL:page number:11];
        after = [from eventLoadNumber];
    } copy];
    [view loadURL:page number:10];
    CHECK(turn(10, ^BOOL { return [[host->loads lastObject] isEqual:@"finish 11"]; }), @"%@", host->loads);
    CHECK(after == 10, @"%ld", (long)after);
    CHECK([host->loads isEqual:(@[@"start 10", @"commit 0", @"finish 10", @"start 11", @"commit 0", @"finish 11"])], @"%@", host->loads);
    [view close];
    close(listening);
}

#pragma mark - Schemes

void scheme_request(void) {
    Owner *owner = [[Owner new] autorelease];
    [gEngine setDelegate:owner];
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, @"about:blank");
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    CHECK(store && [gEngine dataStoreForPartition:nil] == store && [gEngine dataStoreForPartition:@"persist:x"] == store);
    CHECK(![store handlesScheme:@"unit"] && ![store handlesScheme:nil]);
    CHECK([store registerScheme:@"Unit" privileges:[NSSet set]]);
    CHECK([store handlesScheme:@"unit"] && [store handlesScheme:@"UNIT"]);
    NSUInteger (^asked)(void) = ^NSUInteger { @synchronized (owner) { return [owner->schemeRequests count]; } };
    NSUInteger before = [host count:@"finish"];
    [view loadURL:@"unit://host/a?b"];
    CHECK(turn(10, ^BOOL { return asked() == 1; }), @"%@", host->events);
    // spec: EHWebKit1Engine.h -- so it is never inside a call of the host's, and is not made to wait
    CHECK(!owner->askedOnMain);
    NSDictionary *request = [owner->schemeRequests lastObject];
    CHECK([request[@"url"] isEqual:@"unit://host/a?b"] && [request[@"method"] isEqual:@"GET"] && [request[@"scheme"] isEqual:@"unit"]
          && [request[@"headers"] isKindOfClass:[NSDictionary class]], @"%@", request);
    [gEngine completeSchemeRequest:@-1 with:@{}];   // no such request
    [gEngine completeSchemeRequest:request[@"requestId"] with:@{@"data": @"PGI+aGVsbG88L2I+", @"mimeType": @"text/html"}];
    CHECK(turn(10, ^BOOL { return [host count:@"finish"] > before; }), @"%@", host->events);
    CHECK([value(view, @"document.body.innerHTML") isEqual:@"<b>hello</b>"], @"%@", value(view, @"document.body.innerHTML"));
    [store unregisterScheme:@"unit"];
    CHECK(![store handlesScheme:@"unit"]);
    [view loadURL:@"unit://host/again"];
    turn(0.3, nil);
    CHECK(asked() == 1);
    [view close];
    [gEngine setDelegate:nil];
}

#pragma mark - Downloads

void download_events(void) {
    Fetcher *fetcher = fetcherTo(@"events.bin");
    fetch(@"whole.bin", fetcher);
    CHECK(turn(10, ^BOOL { return [fetcher ended]; }), @"%@", fetcher->events);
    NSArray *events = fetcher->events;
    CHECK([events count] == 5 && [events[0] isEqual:@"begin"] && [events[1] isEqual:@"response"]
          && [[events lastObject] isEqual:@"finish"] && [events containsObject:@"decide"], @"%@ %@", events, fetcher->failure);
    CHECK([(NSHTTPURLResponse *)fetcher->response statusCode] == 200, @"%@", fetcher->response);
    CHECK([fetcher->name isEqual:@"whole.bin"], @"%@", fetcher->name);
    CHECK(fetcher->bytes == [wholeFile() length], @"%llu", fetcher->bytes);
    CHECK([fileAt(fetcher->path) isEqual:wholeFile()]);
}

// WebKit1 can't wait for the answer. The host hears that, not that a file it didn't place is finished.
void download_decided_too_late(void) {
    Fetcher *fetcher = fetcherTo(@"late.bin");
    fetcher->holds = YES;
    fetch(@"whole.bin", fetcher);
    CHECK(turn(10, ^BOOL { return [fetcher ended]; }), @"%@", fetcher->events);
    CHECK(fetcher->later && [fetcher->failure code] == NSURLErrorCannotCreateFile, @"%@", fetcher->events);
    if (fetcher->later) fetcher->later(fetcher->path, NO);
    turn(0.3, nil);
    CHECK(![fetcher->events containsObject:@"finish"] && !fileAt(fetcher->path), @"%@", fetcher->events);
}

void download_overwrites_only_if_told(void) {
    for (int overwrite = 0; overwrite < 2; overwrite++) {
        Fetcher *fetcher = fetcherTo(@"there.bin");
        [[NSData dataWithBytes:"old" length:3] writeToFile:fetcher->path atomically:NO];
        fetcher->overwrite = overwrite;
        fetch(@"whole.bin", fetcher);
        CHECK(turn(10, ^BOOL { return [fetcher ended]; }), @"%@", fetcher->events);
        CHECK([fileAt(fetcher->path) length] == (overwrite ? [wholeFile() length] : 3), @"overwrite %d: %@", overwrite,
              fetcher->events);
    }
}

// Against a file that would arrive: another download of it, begun later, does.
void download_nil_path_cancels(void) {
    Fetcher *fetcher = [[Fetcher new] autorelease];
    __block unsigned long long before = 0;   // what came before it was asked
    fetcher->onDecide = [^(id<EHEngineDownload> asking) { before = fetcher->bytes; } copy];
    id<EHEngineDownload> download = fetch(@"whole.bin", fetcher);
    CHECK(turn(10, ^BOOL { return [fetcher->events containsObject:@"decide"]; }), @"%@", fetcher->events);
    Fetcher *other = fetcherTo(@"other.bin");
    fetch(@"whole.bin", other);
    CHECK(turn(10, ^BOOL { return [other ended]; }), @"%@", other->events);
    turn(0.3, nil);
    CHECK(![fetcher ended] && fetcher->bytes == before, @"%@ %llu %llu", fetcher->events, before, fetcher->bytes);
    __block int times = 0;
    [download cancelWithResumeData:^(NSData *data) { times++; }];
    CHECK(turn(5, ^BOOL { return times > 0; }) && times == 1);
}

// The delegate cancels inside the event, and doesn't answer it: it asked for this end, so it hears of no failure.
void download_cancelled_unanswered(void) {
    Fetcher *fetcher = fetcherTo(@"unanswered.bin");
    fetcher->holds = YES;
    __block int times = 0;
    fetcher->onDecide = [^(id<EHEngineDownload> download) {
        [download cancelWithResumeData:^(NSData *data) { times++; }];
    } copy];
    fetch(@"slow.bin", fetcher);
    CHECK(turn(10, ^BOOL { return times > 0; }), @"%@", fetcher->events);
    turn(0.3, nil);
    CHECK(times == 1 && ![fetcher ended], @"%d %@ %@", times, fetcher->events, fetcher->failure);
}

// The delegate cancels inside the event, and answers it all the same.
void download_cancelled_while_deciding(void) {
    Fetcher *fetcher = fetcherTo(@"cancelled.bin");
    __block int times = 0;
    fetcher->onDecide = [^(id<EHEngineDownload> download) {
        [download cancelWithResumeData:^(NSData *data) { times++; }];
    } copy];
    fetch(@"slow.bin", fetcher);
    CHECK(turn(10, ^BOOL { return times > 0; }), @"%@", fetcher->events);
    turn(0.3, nil);
    CHECK(times == 1 && ![fetcher ended], @"%d %@", times, fetcher->events);
    CHECK(![[NSFileManager defaultManager] fileExistsAtPath:fetcher->path]);
}

// NSURLDownload offers nothing to resume from when the server names no date; then the host asks for the missing range.
void download_cancel_then_resume(void) {
    Fetcher *fetcher = fetcherTo(@"resumed.bin");
    id<EHEngineDownload> download = fetch(@"slow.bin", fetcher);
    CHECK(turn(10, ^BOOL { return [fileAt(fetcher->path) length] > 0; }), @"%@", fetcher->events);
    __block int times = 0;
    __block NSData *offered = nil;
    [download cancelWithResumeData:^(NSData *data) { times++; offered = [data retain]; }];
    CHECK(turn(5, ^BOOL { return times > 0; }) && times == 1 && ![fetcher ended], @"%d %@", times, fetcher->events);
    NSData *kept = fileAt(fetcher->path);
    CHECK([kept length] && [kept isEqual:[wholeFile() subdataWithRange:NSMakeRange(0, [kept length])]], @"%lu bytes",
          (unsigned long)[kept length]);
    printf("  resume data: %s\n", offered ? "offered" : "none");
    Fetcher *rest = fetcherTo(offered ? @"resumed.bin" : @"resumed.part");
    id<EHEngineDownload> second = nil;
    if (offered) second = [[gEngine dataStoreForPartition:nil] resumeDownload:offered path:rest->path];
    else {
        NSMutableURLRequest *request = fetchRequest(@"slow.bin");
        [request setValue:[NSString stringWithFormat:@"bytes=%lu-", (unsigned long)[kept length]] forHTTPHeaderField:@"Range"];
        second = [[gEngine dataStoreForPartition:nil] downloadRequest:request];
    }
    CHECK(second != nil && second != download);
    [second setDelegate:rest];
    CHECK(turn(10, ^BOOL { return [rest ended]; }), @"%@", rest->events);
    NSMutableData *all = [NSMutableData data];
    if (!offered) [all appendData:kept];
    [all appendData:fileAt(rest->path) ?: [NSData data]];
    CHECK([all isEqual:wholeFile()], @"%@ %@", rest->events, rest->failure);
    [offered release];
}

// slow_server.py never sends the rest of this file, so only the client can end the connection.
void download_without_delegate(void) {
    NSMutableURLRequest *request = fetchRequest(@"undelegated.bin");
    [request setTimeoutInterval:100];   // which would end it too
    [[gEngine dataStoreForPartition:nil] downloadRequest:request];
    NSString *closed = nil;
    for (int i = 0; i < 20 && ![closed isEqual:@"yes"]; i++) {
        turn(0.25, nil);   // measured: asked without a pause, the server is all that this thread hears of
        NSData *answer = [NSURLConnection sendSynchronousRequest:fetchRequest(@"closed/undelegated.bin") returningResponse:NULL
                                                           error:NULL];
        closed = [[[NSString alloc] initWithData:answer encoding:NSUTF8StringEncoding] autorelease];
    }
    CHECK([closed isEqual:@"yes"], @"it goes on: %@", closed);
}

// Content the view cannot show: the engine starts the download, and names the view.
void response_download(void) {
    Fetcher *fetcher = fetcherTo(@"response.bin");
    Owner *owner = [[Owner new] autorelease];
    owner->fetcher = fetcher;
    [gEngine setDelegate:owner];
    Host *host = [[Host new] autorelease];
    host->forResponse = EHPolicyDownload;
    id<EHEngineView> view = viewFor(host, 1, nil);
    [view loadURL:served(@"whole.bin")];
    CHECK(turn(10, ^BOOL { return [fetcher ended]; }), @"%@ %@", host->events, fetcher->events);
    CHECK(owner->started == 1 && owner->from == view, @"%d", owner->started);
    CHECK([[owner->download url] isEqual:served(@"whole.bin")], @"%@", [owner->download url]);
    CHECK([fileAt(fetcher->path) isEqual:wholeFile()], @"%@", fetcher->events);
    [gEngine setDelegate:nil];
}

void download_survives_close(void) {
    Fetcher *fetcher = fetcherTo(@"survives.bin");
    Owner *owner = [[Owner new] autorelease];
    owner->fetcher = fetcher;
    [gEngine setDelegate:owner];
    Host *host = [[Host new] autorelease];
    host->forResponse = EHPolicyDownload;
    @autoreleasepool {
        id<EHEngineView> view = viewFor(host, 1, nil);
        fetcher->onDecide = [^(id<EHEngineDownload> download) { [owner->from close]; } copy];
        [view loadURL:served(@"whole.bin")];
        CHECK(turn(10, ^BOOL { return [fetcher->events containsObject:@"decide"]; }), @"%@ %@", host->events, fetcher->events);
        CHECK([view closed]);
        [owner->from release]; owner->from = nil;
    }
    CHECK(turn(10, ^BOOL { return [fetcher ended]; }), @"%@", fetcher->events);
    CHECK([fileAt(fetcher->path) isEqual:wholeFile()], @"%@", fetcher->events);
    [gEngine setDelegate:nil];
}

#pragma mark - The host itself, with an engine or a download that this program plays

// A download that does nothing by itself, not even answer a cancel, unless told to report a failure inside it
@interface IdleDownload : NSObject <EHEngineDownload> { @public void (^cancelled)(NSData *); BOOL failsInside; }
@end

@implementation IdleDownload
@synthesize delegate = _delegate;
- (void)dealloc { [cancelled release]; [super dealloc]; }
- (NSString *)url { return @""; }
- (void)cancelWithResumeData:(void (^)(NSData *resumeData))completion {
    [cancelled release]; cancelled = [completion copy];
    if (failsInside) [_delegate download:self didFailWithError:
        [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]];
}
@end

// The engine and its downloads may outlive the app object, and hold no reference to it.
void app_goes_first(void) {
    EHApp *app = [[EHApp alloc] init];
    id<EHEngine> engine = [[object_getIvar(app, class_getInstanceVariable([EHApp class], "_engine")) retain] autorelease];
    IdleDownload *download = [[IdleDownload new] autorelease];
    [app engine:engine startedDownload:download inView:nil];
    CHECK([engine delegate] == app && [download delegate] == app);
    [app release];
    CHECK([engine delegate] == nil && [download delegate] == nil);
}

// The app's main process, which only remembers what it is told
@interface Told : NSObject { @public NSMutableArray *names; }
@end

@implementation Told
- (id)init { if ((self = [super init])) names = [[NSMutableArray alloc] init]; return self; }
- (void)dealloc { [names release]; [super dealloc]; }
- (void)emit:(NSString *)name payload:(NSDictionary *)given {
    [names addObject:[NSString stringWithFormat:@"%@ %@", name, given[@"state"]]];
}
- (id)callSync:(NSString *)method payload:(NSDictionary *)given timeout:(NSTimeInterval)timeout {
    [names addObject:method];
    return nil;
}
@end

// spec: EHApp.m download.cancel -- the app is told at once that the download is over; the engine may stop it only later
void cancelled_download_says_no_more(void) {
    for (int inside = 0; inside < 2; inside++) {   // the cancel itself, reporting a failure
        EHApp *app = [[EHApp new] autorelease];
        Told *told = [[Told new] autorelease];
        [app setMainProcess:(id<EHMainProcess>)told];
        IdleDownload *download = [[IdleDownload new] autorelease];
        download->failsInside = inside;
        [app engine:gEngine startedDownload:download inView:nil];
        [app downloadDidBegin:download];
        [app mainProcess:nil didReceiveCommand:@"download.cancel" payload:@{@"downloadId": @1} reply:^(id result, NSString *error) {}];
        NSArray *all = @[@"download.started progressing", @"download.updated cancelled", @"download.done cancelled"];
        CHECK([told->names isEqual:all], @"%d %@", inside, told->names);
        __block int decisions = 0;
        __block NSString *path = @"unanswered";
        [app download:download decideDestinationForName:@"x" decision:^(NSString *given, BOOL overwrite) { decisions++; path = given; }];
        CHECK(decisions == 1 && !path, @"%d %@", decisions, path);
        [app downloadDidBegin:download];
        [app download:download didReceiveResponse:[[[NSURLResponse alloc] init] autorelease]];
        [app download:download didReceiveBytes:5];
        [app downloadDidFinish:download];
        [app download:download didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]];
        CHECK([told->names isEqual:all], @"%d %@", inside, told->names);
        [app setMainProcess:nil];
    }
}

// spec: EHApp.m download.pause -- nothing is said to be paused before the engine has stopped, or once it has ended first
void pause_answered_late(void) {
    for (int ends = 0; ends < 2; ends++) {
        EHApp *app = [[EHApp new] autorelease];
        Told *told = [[Told new] autorelease];
        [app setMainProcess:(id<EHMainProcess>)told];
        IdleDownload *download = [[IdleDownload new] autorelease];
        [app engine:gEngine startedDownload:download inView:nil];
        [app download:download didReceiveResponse:[[[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:kBase] statusCode:200
            HTTPVersion:@"HTTP/1.1" headerFields:@{@"Accept-Ranges": @"bytes", @"ETag": @"x"}] autorelease]];
        __block int replies = 0;
        __block id paused = nil;
        [app mainProcess:nil didReceiveCommand:@"download.pause" payload:@{@"downloadId": @1} reply:^(id result, NSString *error) {
            replies++;
            paused = [[result[@"paused"] retain] autorelease];
        }];
        CHECK(replies == 0 && download->cancelled);
        if (ends) [app downloadDidFinish:download];
        if (download->cancelled) download->cancelled(nil);
        CHECK(replies == 1 && [paused isEqual:ends ? @NO : @YES], @"%d %@", replies, paused);
        CHECK([[told->names lastObject] isEqual:ends ? @"download.done completed" : @"download.updated progressing"], @"%@", told->names);
        [app setMainProcess:nil];
    }
}

@interface LateView : NSObject {
@public
    NSView *view;
    NSString *script;
    void (^completion)(EHIPCPayload *, NSError *);
}
@end

@implementation LateView
- (id)init { if ((self = [super init])) view = [[NSView alloc] init]; return self; }
- (void)dealloc { [view release]; [script release]; [completion release]; [super dealloc]; }
- (NSView *)view { return view; }
- (void)close {}
- (void)setDelegate:(id)delegate {}
- (NSInteger)eventLoadNumber { return 0; }
- (void)noteFilePaths:(NSArray *)paths {}
- (void)edgeColorWithCompletion:(void (^)(NSColor *color))done { done(nil); }
- (void)evaluate:(NSString *)source inFrame:(EHFrameRef *)frame world:(EHWorld)world
      completion:(void (^)(EHIPCPayload *result, NSError *error))done {
    script = [source copy];
    completion = [done copy];
}
@end

@interface LateEngine : NSObject { @public LateView *page; }
@end

@implementation LateEngine
- (id)createViewWithConfiguration:(EHViewConfiguration *)configuration { return page; }
- (id)dataStoreForPartition:(NSString *)partition { return nil; }
@end

// spec: EHWindow.m chooseFiles: -- the page's change event may run as soon as the panel is answered, and asks for the
//       paths; so they are noted first, however late the engine runs that script
void files_are_noted_before_the_answer(void) {
    LateEngine *engine = [[LateEngine new] autorelease];
    engine->page = [[LateView new] autorelease];
    EHWindow *window = [[[EHWindow alloc] initWithId:1 options:@{@"hostedInWindowId": @99} mainProcess:nil
                                              engine:(id<EHEngine>)engine] autorelease];
    __block int times = 0;
    __block NSArray *answer = nil;
    void (^decision)(NSArray *) = ^(NSArray *paths) { times++; answer = [[paths retain] autorelease]; };
    gPanelURLs = nil;
    [window view:(id<EHEngineView>)engine->page chooseFiles:@{} decision:decision];
    CHECK(times == 1 && !answer && !engine->page->script, @"cancelled: %d %@", times, answer);
    gPanelURLs = @[];
    [window view:(id<EHEngineView>)engine->page chooseFiles:@{} decision:decision];
    CHECK(times == 2 && [answer isEqual:@[]] && !engine->page->script, @"no file: %d %@", times, answer);
    gPanelURLs = @[[NSURL fileURLWithPath:@"/etc/hosts"]];
    [window view:(id<EHEngineView>)engine->page chooseFiles:@{} decision:decision];
    CHECK([engine->page->script rangeOfString:@"hosts"].location != NSNotFound, @"%@", engine->page->script);
    CHECK(times == 2, @"answered before the script ran");
    if (engine->page->completion) engine->page->completion(nil, nil);
    CHECK(times == 3 && [answer isEqual:@[@"/etc/hosts"]], @"%d %@", times, answer);
}

#pragma mark - Files

// A file of this program's own, whose name is the last part, with this text and this time
static NSString *datedFile(NSString *place, NSString *text, time_t modified) {
    NSString *path = [gDirectory stringByAppendingPathComponent:place];
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    struct timeval times[2] = {{modified, 0}, {modified, 0}};
    CHECK([text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL] && utimes([path UTF8String], times) == 0,
          @"%@", path);
    return path;
}

// spec: CMakeLists.txt -- the preload that WebKit1's host gives each page is a section of this program
static NSString *renderer(void) {
    unsigned long size = 0;
    uint8_t *bytes = getsectiondata(&_mh_execute_header, "__TEXT", "__renderer", &size);
    return [[[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding] autorelease];
}

void file_paths_noted(void) {
    Host *host = [[Host new] autorelease];
    CHECK([renderer() length] > 0);
    id<EHEngineView> view = viewFor(host, 1, renderer());
    __block NSArray *noted = nil;
    __block int asked = 0;
    // What the page is given for this file, when its input has it, and what the host noted just before
    NSString *(^pathFor)(NSString *, NSArray *) = ^NSString *(NSString *file, NSArray *note) {
        [host->onChoose release];
        host->onChoose = [^(id<EHEngineView> from, NSDictionary *options, void (^decision)(NSArray *)) {
            asked++;
            if (note) [from noteFilePaths:note];
            decision(@[file]);
        } copy];
        int before = asked;
        value(view, @"document.body.innerHTML = '<input type=file>'; document.querySelector('input').click(); ''");
        CHECK(turn(5, ^BOOL { return [value(view, @"document.querySelector('input').files.length") isEqual:@"1"]; })
              && asked == before + 1, @"the input took no file: %@, asked %d", file, asked - before);
        return value(view, @"(function () { try { return __electronRuntime.electron.webUtils.getPathForFile("
            "document.querySelector('input').files[0]); } catch (e) { return String(e); } })()");
    };
    time_t then = 1700000000;
    NSString *one = datedFile(@"one/same.txt", @"12345", then), *later = datedFile(@"later/same.txt", @"54321", then + 60),
        *longer = datedFile(@"longer/same.txt", @"1234567", then), *twin = datedFile(@"twin/same.txt", @"abcde", then),
        *odd = datedFile(@"odd/a\"b\u2028'.txt", @"1", then), *link = [gDirectory stringByAppendingPathComponent:@"link.txt"];
    CHECK([[NSFileManager defaultManager] createSymbolicLinkAtPath:link withDestinationPath:one error:NULL]);

    load(host, view, @"a", @"<body></body>");
    noted = @[one, later];
    CHECK([pathFor(one, noted) isEqual:one], @"%@", pathFor(one, nil));
    CHECK([pathFor(later, nil) isEqual:later], @"%@", pathFor(later, nil));   // the same name and size, and another time
    CHECK([pathFor(longer, nil) isEqual:@""], @"%@", pathFor(longer, nil));   // the same name and time, and another size
    CHECK([pathFor(longer, @[longer]) isEqual:longer], @"%@", pathFor(longer, nil));
    CHECK([pathFor(one, @[one]) isEqual:one], @"%@", pathFor(one, nil));      // noted twice
    CHECK([pathFor(odd, @[odd]) isEqual:odd], @"%@", pathFor(odd, nil));
    CHECK([pathFor(link, @[link, @"/nonexistent/x", @""]) isEqual:link], @"%@", pathFor(link, nil));
    NSString *why = @"Error: webUtils.getPathForFile: cannot tell which file same.txt is, of 2 with its name, size and time";
    CHECK([pathFor(twin, @[twin]) isEqual:why], @"%@", pathFor(twin, nil));
    CHECK([pathFor(one, nil) isEqual:why], @"%@", pathFor(one, nil));
    CHECK([pathFor(later, nil) isEqual:later], @"%@", pathFor(later, nil));

    // spec: EHWindow.m notePaths: -- as the host itself notes them today: no time, and the last one noted counts
    load(host, view, @"b", @"<body></body>");
    CHECK([pathFor(one, nil) isEqual:@""], @"%@", pathFor(one, nil));         // a new document knows of none
    for (NSString *path in @[one, twin])
        value(view, [NSString stringWithFormat:@"__electronNoteFilePaths([{path: '%@', name: 'same.txt', size: 5}])", path]);
    CHECK([pathFor(one, nil) isEqual:twin], @"%@", pathFor(one, nil));

    [view close];
    [view noteFilePaths:noted];
    id<EHEngineView> plain = viewFor(host, 2, nil);
    load(host, plain, @"c", @"<body></body>");
    [plain noteFilePaths:noted];
    CHECK([value(plain, @"typeof __electronNoteFilePaths") isEqual:@"undefined"]);
    [plain close];
}
