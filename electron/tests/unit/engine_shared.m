// The cases that every engine must pass. They know an engine only by EHEngine.h, and wait for what must come with waitFor, never
// for a number of turns; tests/electron/engine-cases.sh sees to both. Those listed as "host" test the host.
#import "engine_host.h"
#import "EHApp.h"
#import "EHWindow.h"

void preload_before_page(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = unitView(host, 1, @"unit.send('preload');");
    NSString *page = @"<script>unit.send('page')</script>";
    load(host, view, @"a", page);
    CHECK([host->messages isEqual:(@[@"preload", @"page"])], @"%@", host->messages);
    [view setPreloadScripts:preloads(@[[kUnit stringByAppendingString:@"unit.send('one');"],
                                       @"require('electron').ipcRenderer.send('unit', 'two');"])];
    letPass(0.3);
    CHECK([host->messages count] == 2, @"it changed the document already there: %@", host->messages);
    load(host, view, @"b", page);
    CHECK([host->messages isEqual:(@[@"preload", @"page", @"one", @"two", @"page"])], @"%@", host->messages);
    [view close];
}

void message_in(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = unitView(host, 41, nil);
    load(host, view, @"a", @"<meta charset=utf-8><script>unit.send('\"\\\\ \\n\\u2028 \u00e9')</script>");
    CHECK([host->messages isEqual:@[@"\"\\ \n\u2028 \u00e9"]], @"%@", host->messages);
    EHFrameRef *frame = [host->frames firstObject];
    CHECK([frame viewId] == 41 && [frame attributed] == gForms->attributed);
    CHECK([[frame documentId] length] && ([frame attributed] ? [frame isMainFrame] : ![frame frameId]));
    CHECK([frame attributed] ? [[view documentId] isEqual:[frame documentId]] : ![view documentId], @"%@", [view documentId]);
    CHECK([[frame url] isEqual:@"http://unit.invalid/a"], @"%@", [frame url]);
    CHECK([[frame origin] isEqual:@"http://unit.invalid"], @"%@", [frame origin]);
    [view close];
}

void sync_answer(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = unitView(host, 1, nil);
    load(host, view, @"a", @"");
    __block void (^late)(EHIPCPayload *) = nil;
    host->onSync = [^(id<EHEngineView> from, NSString *text, void (^reply)(EHIPCPayload *)) {
        if ([text isEqual:@"nil"]) { late = [reply copy]; reply(nil); return; }
        reply(gForms->reply([@"to " stringByAppendingString:text]));
        reply(gForms->reply(@"a second reply"));
    } copy];
    CHECK([value(view, @"unit.sendSync('q')") isEqual:@"to q"], @"%@", value(view, @"unit.sendSync('q')"));
    CHECK([value(view, @"String(unit.sendSync('nil'))") isEqual:@"null"], @"%@", host->messages);
    if (late) late(gForms->reply(@"too late"));
    [late release];
    // what was sent before the question comes before it
    [host->messages removeAllObjects];
    CHECK([value(view, @"unit.send('1'); unit.send('2'); unit.sendSync('3')") isEqual:@"to 3"]);
    CHECK([host->messages isEqual:(@[@"1", @"2", @"3"])], @"%@", host->messages);
    [view close];
}

// What has been pushed to the page, once it is as long as wanted, or never is
static NSString *gotten(id<EHEngineView> view, NSString *wanted) {
    __block NSString *got = nil;
    turn(2, ^BOOL { got = value(view, @"unit.got()"); return [got length] >= [wanted length]; });
    return got;
}

void push(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = unitView(host, 1, nil);
    load(host, view, @"a", @"");
    NSString *text = @"\"\\ \n\u2028 \u00e9";
    [view pushMessage:gForms->push(text) toFrame:nil];
    CHECK([gotten(view, text) isEqual:text], @"%@", value(view, @"unit.got()"));
    [view setPreloadScripts:@[]];
    load(host, view, @"b", @"");
    [view pushMessage:gForms->push(@"x") toFrame:nil];   // a page without the runtime: nothing happens
    CHECK([value(view, @"typeof unit") isEqual:@"undefined"]);
    [view close];
    [view pushMessage:gForms->push(@"x") toFrame:nil];
}

void evaluate(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<script>var x = 'the page\\'s';</script>");
    CHECK([value(view, @"1+1") isEqual:@"2"], @"%@", value(view, @"1+1"));
    CHECK([value(view, @"var y = 1; x") isEqual:@"the page's"], @"%@", value(view, @"x"));
    [view close];
}

void document_id_changes(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = unitView(host, 1, @"unit.send('preload');");
    NSString *page = @"<iframe></iframe><script>frames[0].x = 1; unit.send('page')</script>";
    load(host, view, @"a", page);
    load(host, view, @"b", page);
    CHECK([host->messages count] == 4, @"%@", host->messages);
    NSMutableOrderedSet *ids = [NSMutableOrderedSet orderedSet];
    for (EHFrameRef *frame in host->frames) [ids addObject:[frame documentId]];
    CHECK([ids count] == 2, @"%@ from %@", ids, host->messages);
    if ([ids count] != 2) return;
    CHECK([[[host->frames firstObject] documentId] isEqual:ids[0]] && [[[host->frames lastObject] documentId] isEqual:ids[1]]);
    CHECK([[(EHFrameRef *)[host->frames firstObject] url] hasSuffix:@"/a"]);
    CHECK([[(EHFrameRef *)[host->frames lastObject] url] hasSuffix:@"/b"]);
    [view close];
}

void push_to_old_document_is_dropped(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = unitView(host, 1, nil);
    NSString *page = @"<script>unit.send('here')</script>";
    load(host, view, @"a", page);
    EHFrameRef *old = [host->frames lastObject];
    load(host, view, @"b", page);
    [view pushMessage:gForms->push(@"1") toFrame:old];
    [view pushMessage:gForms->push(@"2") toFrame:nil];
    [view pushMessage:gForms->push(@"3") toFrame:[host->frames lastObject]];
    CHECK([gotten(view, @"23") isEqual:@"23"], @"%@", value(view, @"unit.got()"));
    [view close];
}

void delegate_per_view(void) {
    Host *one = [[Host new] autorelease], *two = [[Host new] autorelease];
    id<EHEngineView> first = unitView(one, 1, nil), second = unitView(two, 2, nil);
    CHECK([first viewId] == 1 && [second viewId] == 2 && [first delegate] == one && [second delegate] == two);
    load(one, first, @"a", @"<title>one</title><script>unit.send('1')</script>");
    CHECK(waitFor(^BOOL { return [one count:@"title one"] > 0; }), @"%@", one->events);
    CHECK([two->events count] == 0, @"%@", two->events);
    NSArray *before = [[one->events copy] autorelease];
    load(two, second, @"b", @"<title>two</title><script>unit.send('2')</script>");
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
    CHECK(waitFor(^BOOL { return [host count:@"finish"] == 1; }), @"%@", host->events);
    CHECK([[view currentURL] isEqual:@"about:blank"], @"%@", [view currentURL]);
    [view reloadInFreshPage];
    CHECK(waitFor(^BOOL { return [host count:@"finish"] == 2; }), @"%@", host->events);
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
    // Its title too, once, whenever that comes. An engine may also tell of its icons, and of nothing else.
    CHECK(waitFor(^BOOL { return [host count:@"title T"] > 0; }), @"%@", host->events);
    letPass(0.1);
    NSMutableArray *others = [[host->events mutableCopy] autorelease];
    [others removeObjectsInArray:@[@"start", @"commit", @"finish", @"favicons"]];
    CHECK([others isEqual:@[@"title T"]], @"%@", host->events);
    CHECK([host->loads isEqual:(@[@"start 0", @"commit 0", @"finish 0"])], @"%@", host->events);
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
    letPass(0.1);   // and now without the view
}

void close_inside_open_requested(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"<a id=a href='http://unit.invalid/new' target=_blank>x</a>");
    host->onOpen = [^(id<EHEngineView> from) { [from close]; } copy];
    [view evaluate:@"document.getElementById('a').click(); ''" inFrame:nil world:EHWorldPage
        completion:^(EHIPCPayload *result, NSError *error) {}];
    CHECK(waitFor(^BOOL { return host->openURL != nil; }));
    CHECK([host->openURL isEqual:@"http://unit.invalid/new"] && host->openViaLink, @"%@", host->openURL);
    CHECK([view closed]);
    quiet(host, view);
}

void close_inside_dialog(void) {
    for (int accepted = 0; accepted < 2; accepted++) {
        Host *host = [[Host new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        load(host, view, @"a", @"");
        host->onDialog = [^(id<EHEngineView> from, void (^decision)(BOOL)) { decision(accepted); decision(!accepted); } copy];
        NSString *given = value(view, @"String(confirm('sure?'))");
        CHECK([given isEqual:accepted ? @"true" : @"false"], @"%@", given);
        [host->onDialog release];
        host->onDialog = [^(id<EHEngineView> from, void (^decision)(BOOL)) { [from close]; decision(accepted); } copy];
        __block int times = 0;
        [view evaluate:@"String(confirm('really?'))" inFrame:nil world:EHWorldPage
            completion:^(EHIPCPayload *result, NSError *error) { times++; }];
        CHECK(waitFor(^BOOL { return [view closed] && times > 0; }) && times == 1, @"%d completions", times);
        CHECK([[host->events lastObject] isEqual:@"confirm really?"], @"%@", host->events);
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
    letPass(0.3);
    CHECK(times == 1 && failed, @"%d completions", times);
}

// The page is stopped while its delegate still listens, so the host may hear by then that the load failed; and never later.
void close_while_loading(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    int listening;
    [view loadURL:silentURL(&listening)];
    CHECK(waitFor(^BOOL { return [host count:@"start"] > 0; }), @"%@", host->events);
    [view close];
    CHECK([host->events isEqual:@[@"start"]] || [host->events isEqual:(@[@"start", @"fail"])], @"%@", host->events);
    quiet(host, view);
    close(listening);
}

// Tells when what it is attached to has gone
@interface Gone : NSObject { @public BOOL *flag; }
@end
@implementation Gone
- (void)dealloc { *flag = YES; [super dealloc]; }
@end

// A host that lets go without closing gets no event from it
void released_unclosed(void) {
    Host *host = [[Host new] autorelease];
    static BOOL gone;
    gone = NO;
    int listening;
    @autoreleasepool {
        id<EHEngineView> view = viewFor(host, 1, nil);
        load(host, view, @"a", @"<script>setInterval(function () { document.title += 'x'; }, 20)</script>");
        [view loadURL:silentURL(&listening)];
        Gone *mark = [[Gone new] autorelease];
        mark->flag = &gone;
        objc_setAssociatedObject(view, &gone, mark, OBJC_ASSOCIATION_RETAIN);
    }
    CHECK(waitFor(^BOOL { return gone; }), @"the view is still there");
    NSArray *before = [[host->events copy] autorelease];
    letPass(0.3);
    CHECK([host->events isEqual:before], @"%@, then %@", before, host->events);
    close(listening);
}

// spec: EHEngine.h -- a decision may come on a later turn, once; and close gives the ones that have not come
void held_decision(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    load(host, view, @"a", @"");
    __block void (^held)(EHPolicy) = nil;
    __block int asked = 0;
    host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {
        asked++;
        [held release]; held = [decision copy];
    } copy];
    [host->loads removeAllObjects];
    [view loadURL:served(@"page?held")];
    CHECK(waitFor(^BOOL { return asked == 1; }));
    letPass(0.3);
    CHECK([host->loads count] == 0, @"it did not wait: %@", host->loads);
    if (!held) return;
    held(EHPolicyAllow);
    held(EHPolicyCancel);
    CHECK(waitFor(^BOOL { return [host->loads count] == 3; }), @"%@", host->loads);
    CHECK([host->finishedURL isEqual:served(@"page?held")], @"%@", host->finishedURL);
    [view loadURL:served(@"page?refused")];
    CHECK(waitFor(^BOOL { return asked == 2; }));
    held(EHPolicyCancel);
    held(EHPolicyAllow);
    letPass(0.3);
    CHECK([value(view, @"location.search") isEqual:@"?held"], @"%@", value(view, @"location.href"));
    [view loadURL:served(@"page?closed")];
    CHECK(waitFor(^BOOL { return asked == 3; }));
    [view close];
    held(EHPolicyAllow);
    quiet(host, view);
    [held release];
}

// Nobody would ever answer, so nothing is loaded
void decision_without_delegate(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page?one"));
    [view setDelegate:nil];
    [view loadURL:served(@"page?two")];
    letPass(0.5);
    CHECK([value(view, @"location.search") isEqual:@"?one"], @"%@", value(view, @"location.href"));
    [view setDelegate:host];
    show(host, view, served(@"page?three"));
    [view close];
}

void choose_files(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    __block NSArray *paths = nil;
    __block NSMutableArray *held = nil;   // the decisions, if they are kept
    __block NSNumber *multiple = nil;
    __block int asked = 0;
    host->onChoose = [^(id<EHEngineView> from, NSDictionary *options, void (^decision)(NSArray *)) {
        asked++;
        multiple = keep(options[@"multiple"]);
        if (held) { [held addObject:[[decision copy] autorelease]]; return; }
        decision(paths);
        decision(@[@"/etc/hosts"]);
    } copy];
    NSString *const names = @"[].map.call(document.querySelector('input').files, function (f) { return f.name; }).join()";
    void (^ask)(NSString *) = ^(NSString *input) {   // a new input, and a click on it
        int before = asked;
        value(view, [NSString stringWithFormat:@"document.body.innerHTML = '%@'; document.querySelector('input').click(); ''", input]);
        CHECK(waitFor(^BOOL { return asked > before; }) && asked == before + 1, @"asked %d", asked - before);
    };
    void (^has)(NSString *) = ^(NSString *wanted) {
        turn(5, ^BOOL { return [value(view, names) isEqual:wanted]; });
        letPass(0.1);   // and stays so
        CHECK([value(view, names) isEqual:wanted], @"%@, not %@", value(view, names), wanted);
    };
    NSString *const one = @"<input type=file>", *const many = @"<input type=file multiple>";
    NSString *a = datedFile(@"a.txt", @"a", 1700000000), *b = datedFile(@"b.txt", @"b", 1700000000);
    load(host, view, @"a", @"<body></body>");
    ask(one);
    CHECK([multiple isEqual:@NO], @"%@", multiple);
    has(@"");
    paths = @[a];
    ask(one);
    has(@"a.txt");
    paths = @[a, b];
    ask(many);
    CHECK([multiple isEqual:@YES], @"%@", multiple);
    has(@"a.txt,b.txt");

    held = [NSMutableArray array];
    ask(many);
    has(@"");
    CHECK([held count] == 1);
    if ([held count] != 1) return;
    ((void (^)(NSArray *))held[0])(paths);
    ((void (^)(NSArray *))held[0])(nil);
    has(@"a.txt,b.txt");
    ask(many);
    [view close];
    ((void (^)(NSArray *))[held lastObject])(paths);
    quiet(host, view);
}

void zoom_round_trip(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    CHECK([view zoomFactor] == 1);
    load(host, view, @"a", @"<body>x</body>");
    BOOL (^wide)(int) = ^BOOL(int width) { return abs([value(view, @"innerWidth") intValue] - width) <= 1; };
    CHECK(wide(300), @"%@", value(view, @"innerWidth"));
    [view setZoomFactor:1.5];
    CHECK([view zoomFactor] == 1.5, @"%f", [view zoomFactor]);
    CHECK(waitFor(^BOOL { return wide(200); }), @"%@", value(view, @"innerWidth"));
    [view setZoomFactor:1];
    CHECK(waitFor(^BOOL { return wide(300); }), @"%@", value(view, @"innerWidth"));
    [view setSpellChecking:YES];
    CHECK([view spellChecking]);
    [view setSpellChecking:NO];
    CHECK(![view spellChecking]);
    NSArray *saved = [gOutside filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF CONTAINS 'NSUserDefaults set' AND SELF CONTAINS 'Spell'"]];
    CHECK((gForms->savesSpelling != nil) == ([saved count] > 0), @"%@", gOutside);
    for (NSString *each in saved) CHECK([each hasSuffix:gForms->savesSpelling], @"%@", each);
    [view close];
}

// What find: gives, and whether it gave it once
static BOOL found(id<EHEngineView> view, NSString *text, NSDictionary *options) {
    __block int times = 0;
    __block BOOL result = NO;
    [view find:text options:options completion:^(BOOL given) { times++; result = given; }];
    waitFor(^BOOL { return times > 0; });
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
        CHECK(waitFor(^BOOL { return [value(view, @"document.body.innerText") isEqual:text]; }), @"not at %@", text);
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
        [view captureRect:rect completion:^(NSBitmapImageRep *given) { times++; image = keep(given); }];
        waitFor(^BOOL { return times > 0; });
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

void edge_color(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    __block NSColor *color = nil;
    __block int times = 0;
    void (^completion)(NSColor *) = ^(NSColor *given) { times++; color = keep(given); };
    BOOL (^near)(int, int, int) = ^BOOL(int red, int green, int blue) {   // whether the edge has this colour
        times = 0;
        color = nil;
        [view edgeColorWithCompletion:completion];
        waitFor(^BOOL { return times > 0; });
        letPass(0.1);
        CHECK(times == 1, @"%d completions", times);
        if (!color) return NO;
        CGFloat is[4];
        [[color colorUsingColorSpaceName:NSDeviceRGBColorSpace] getComponents:is];
        return fabs(is[0] * 255 - red) <= 2 && fabs(is[1] * 255 - green) <= 2 && fabs(is[2] * 255 - blue) <= 2;
    };
    // The last row alone, and only its right end, is the colour
    NSString *page = @"<body style='margin:0'><style>div { position: fixed; bottom: 0; height: 1px }</style>"
        "<div style='left:0;width:200px;background:rgb(200,0,0)'></div><div style='right:0;width:60px;background:rgb(10,20,30)'></div>";
    load(host, view, @"a", page);
    CHECK(near(10, 20, 30), @"%@", color);
    load(host, view, @"b", @"<body>word</body>");
    CHECK(near(255, 255, 255), @"%@", color);
    times = 0;
    [view edgeColorWithCompletion:completion];
    [view close];
    CHECK(times == 1, @"%d completions", times);
    CHECK(!near(0, 0, 0) && !color, @"%@", color);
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
        pdf = keep(data);
        failure = keep(error);
    };
    [view PDFWithOptions:nil completion:completion];
    waitFor(^BOOL { return times > 0; });
    CHECK(times == 1 && !failure && [pdf length] > 4 && memcmp([pdf bytes], "%PDF", 4) == 0, @"%d %@", times, failure);
    [view close];
    [view PDFWithOptions:nil completion:completion];
    waitFor(^BOOL { return times > 1; });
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
    for (NSNumber *panel in @[@YES, @NO]) {
        times = 0;
        [gPrinted removeAllObjects];
        [view printShowingPanel:[panel boolValue] completion:completion];
        CHECK(waitFor(^BOOL { return times > 0; }));
        // Run once, with the panel as asked by then; FakePrint says that it printed only if it had one.
        CHECK([[gPrinted lastObject] isEqual:@"run"] && [gPrinted indexOfObject:@"run"] == [gPrinted count] - 1
              && [gPrinted count] > 1 && [gPrinted[[gPrinted count] - 2] isEqual:panel], @"%@", gPrinted);
        CHECK(times == 1 && printed == [panel boolValue], @"%d %d", times, printed);
    }
    times = 0;
    [gPrinted removeAllObjects];
    [view close];
    [view printShowingPanel:YES completion:completion];
    CHECK(waitFor(^BOOL { return times > 0; }));
    CHECK([gPrinted count] == 0 && times == 1 && !printed, @"%@ %d", gPrinted, times);
}

void freeze_one_view(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> first = viewFor(host, 1, nil), second = viewFor(host, 2, nil);
    NSView *parent = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 200)] autorelease];
    for (id<EHEngineView> view in @[first, second]) {
        [[view view] setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        [parent addSubview:[view view]];
        load(host, view, @"a", @"<body>x</body>");
    }
    NSString *(^size)(id<EHEngineView>) = ^NSString *(id<EHEngineView> view) { return value(view, @"innerWidth + ' ' + innerHeight"); };
    CHECK([size(first) isEqual:@"300 200"] && [size(second) isEqual:@"300 200"], @"%@, %@", size(first), size(second));
    CHECK(![first isFrozen]);
    [first setFrozen:YES];
    CHECK([first isFrozen] && ![second isFrozen]);
    [parent setFrameSize:NSMakeSize(400, 260)];
    CHECK(waitFor(^BOOL { return [size(second) isEqual:@"400 260"]; }), @"%@", size(second));
    CHECK([size(first) isEqual:@"300 200"], @"%@", size(first));
    [parent setFrameSize:NSMakeSize(420, 250)];
    [first setFrozen:NO];
    CHECK(![first isFrozen]);
    CHECK(waitFor(^BOOL { return [size(first) isEqual:@"420 250"] && [size(second) isEqual:@"420 250"]; }), @"%@, %@", size(first),
          size(second));
    [first close];
    [second close];
}

#pragma mark - The number of a load

// spec: EHEngine.h eventLoadNumber -- a commit carries no number, whichever load it is of
static NSArray *commitsIn(NSArray *loads) {
    return [loads filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'commit'"]];
}
// Of the events in loads, those of the load with this number, but for its commit
static NSArray *eventsOf(NSInteger number, NSArray *loads) {
    NSString *end = [NSString stringWithFormat:@" %ld", (long)number];
    return [loads filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *event, NSDictionary *bindings) {
        return [event hasSuffix:end] && ![event hasPrefix:@"commit"];
    }]];
}
// Acts, waits for these events, and then compares each load's own. How the events of two loads mix isn't promised.
static void expectLoads(Host *host, id<EHEngineView> view, NSArray *wanted, void (^act)(void)) {
    [host->loads removeAllObjects];
    act();
    CHECK(waitFor(^BOOL { return [host->loads count] >= [wanted count]; }), @"%@, not %@", host->loads, wanted);
    letPass(0.05);
    NSMutableSet *numbers = [NSMutableSet set];
    for (NSString *event in [wanted arrayByAddingObjectsFromArray:host->loads])
        [numbers addObject:@([[[event componentsSeparatedByString:@" "] lastObject] integerValue])];
    for (NSNumber *number in numbers) {
        NSArray *its = eventsOf([number integerValue], host->loads);
        CHECK([its isEqual:eventsOf([number integerValue], wanted)], @"load %@: %@, not %@", number, host->loads, wanted);
    }
    CHECK([commitsIn(host->loads) isEqual:commitsIn(wanted)], @"%@, not %@", host->loads, wanted);
    CHECK([view eventLoadNumber] == 0, @"%ld outside an event", (long)[view eventLoadNumber]);
}

void load_numbers(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    void (^expect)(NSArray *, void (^)(void)) = ^(NSArray *wanted, void (^act)(void)) { expectLoads(host, view, wanted, act); };
    void (^link)(NSString *) = ^(NSString *url) {
        value(view, [NSString stringWithFormat:@"var a = document.createElement('a'); a.href = '%@'; "
            "document.body.appendChild(a); a.click(); ''", url]);
    };
    NSArray *none = @[@"start 0", @"commit 0", @"finish 0"];
    int listening;
    NSString *silent = silentURL(&listening), *page = served(@"page");

    expect(@[@"start 1"], ^{ [view loadURL:silent number:1]; });
    expect(@[@"fail 1", @"start 2", @"commit 0", @"finish 2"], ^{ [view loadURL:page number:2]; });
    // What nobody numbered, though each is a load of a page that had a number
    expect(none, ^{ link(served(@"page?link")); });
    expect(@[@"start 3", @"commit 0", @"finish 3"], ^{ [view loadURL:page number:3]; });
    expect(none, ^{ [view reloadIgnoringCache:NO]; });
    expect(none, ^{ [view reloadIgnoringCache:YES]; });
    expect(none, ^{ value(view, @"location.reload()"); });
    expect(none, ^{ [view reloadInFreshPage]; });
    expect(none, ^{ [view loadURL:served(@"page?plain")]; });
    expect(none, ^{ CHECK([view goBack]); });
    // Its own end, and not that of what the page began instead
    expect(@[@"start 4", @"commit 0", @"finish 4"], ^{ [view loadURL:served(@"redirect") number:4]; });
    expect(@[@"start 5", @"fail 5"], ^{ [view loadURL:nobodysURL() number:5]; });
    expect(@[@"start 6", @"fail 6", @"start 0", @"commit 0", @"finish 0"], ^{
        [view loadURL:silent number:6];
        CHECK(waitFor(^BOOL { return [host->loads count] == 1; }));
        link(page);
    });
    // One that never starts: a place in the page that is shown
    expect(@[@"inPage 7"], ^{ [view loadURL:[page stringByAppendingString:@"#there"] number:7]; });
    expect(none, ^{ link(served(@"page?after")); });
    // One replaced before it started, and one begun inside another's event
    __block void (^held)(EHPolicy) = nil;
    host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {
        if (held) decision(EHPolicyAllow); else held = [decision copy];
    } copy];
    [view loadURL:page number:8];
    CHECK(waitFor(^BOOL { return held != nil; }));
    expect(@[@"fail 8", @"start 9", @"commit 0", @"finish 9"], ^{ [view loadURL:page number:9]; });
    [host->loads removeAllObjects];
    if (held) held(EHPolicyAllow);
    [held release];
    letPass(0.1);
    CHECK([host->loads count] == 0, @"%@", host->loads);
    __block NSInteger after = -1;
    host->onFinish = [^(id<EHEngineView> from) {
        if (after >= 0) return;
        [from loadURL:page number:11];
        after = [from eventLoadNumber];
    } copy];
    expect(@[@"start 10", @"commit 0", @"finish 10", @"start 11", @"commit 0", @"finish 11"], ^{ [view loadURL:page number:10]; });
    CHECK(after == 10, @"%ld", (long)after);
    [view close];
    close(listening);
}

// Of the events in loads, those that end the load with this number
static NSArray *endsOf(NSInteger number, NSArray *loads) {
    return [eventsOf(number, loads) filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"NOT SELF BEGINSWITH 'start'"]];
}

// spec: EHEngine.h loadURL:number: -- its start, if it has one, comes first; a page that finishes was committed since; its end
//       comes once, and is the last that is told of it
static void checkOrder(NSInteger number, NSArray *loads) {
    NSArray *its = eventsOf(number, loads), *ends = endsOf(number, loads);
    NSString *start = [NSString stringWithFormat:@"start %ld", (long)number];
    CHECK([ends count] == 1 && ([its isEqual:ends] || [its isEqual:@[start, ends[0]]]), @"load %ld: %@", (long)number, loads);
    if (![[ends lastObject] hasPrefix:@"finish"]) return;
    NSUInteger from = [loads indexOfObject:start], to = [loads indexOfObject:[ends lastObject]];
    CHECK(from < to && [commitsIn([loads subarrayWithRange:NSMakeRange(from, to - from)]) count] > 0, @"load %ld: %@",
          (long)number, loads);
}

// spec: EHEngine.h loadURL:number: -- one event ends each load with a number, on whatever way it ends, and never inside the
//       call that began it
void load_ends_once(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    __block NSInteger number = 0;
    // The load of this address, then what follows it, ends with one event, of this kind unless nil. "cancel": it fails as given up
    void (^ends)(NSString *, NSString *, void (^)(void)) = ^(NSString *kind, NSString *url, void (^then)(void)) {
        NSInteger its = ++number;
        BOOL givenUp = [kind isEqual:@"cancel"];
        if (givenUp) kind = @"fail";
        [host->loads removeAllObjects];
        [view loadURL:url number:its];
        CHECK([endsOf(its, host->loads) count] == 0, @"%@: inside the call: %@", url, host->loads);
        if (then) then();
        CHECK(waitFor(^BOOL { return [endsOf(its, host->loads) count] > 0; }), @"%@: %@", url, host->loads);
        letPass(0.1);
        NSArray *all = endsOf(its, host->loads);
        for (NSString *commit in commitsIn(host->loads)) CHECK([commit isEqual:@"commit 0"], @"%@: %@", url, host->loads);
        CHECK([all count] == 1 && (!kind || [all[0] hasPrefix:kind]), @"%@: %@, not one %@", url, host->loads, kind);
        checkOrder(its, host->loads);
        if (givenUp) CHECK([[host->failure domain] isEqual:NSURLErrorDomain] && [host->failure code] == NSURLErrorCancelled, @"%@: %@",
                           url, host->failure);
        CHECK([view eventLoadNumber] == 0, @"%ld outside an event", (long)[view eventLoadNumber]);
    };
    __block void (^held)(EHPolicy) = nil;
    void (^hold)(void) = ^{
        [host->onNavigate release];
        host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {
            if (held) decision(EHPolicyAllow); else held = [decision copy];
        } copy];
    };
    // The answer that was held, and then the usual ones again
    void (^answer)(EHPolicy) = ^(EHPolicy policy) {
        if (held) held(policy);
        [held release]; held = nil;
        [host->onNavigate release]; host->onNavigate = nil;
    };
    int listening;
    NSString *silent = silentURL(&listening), *page = served(@"page");

    ends(@"finish", page, nil);
    // a place in the page that is shown; the same again, which WebKit1 loads; and back at its top
    ends(@"inPage", [page stringByAppendingString:@"#there"], nil);
    ends(nil, [page stringByAppendingString:@"#there"], nil);
    ends(@"inPage", [page stringByAppendingString:@"#"], nil);
    // written otherwise than the engine's WebKit writes it
    NSString *root = [gServer substringToIndex:[gServer length] - 1];
    ends(@"finish", root, nil);
    ends(@"inPage", [root stringByAppendingString:@"#/there"], nil);
    ends(@"inPage", [[root stringByReplacingOccurrencesOfString:@"http:" withString:@"HTTP:"] stringByAppendingString:@"/#here"], nil);
    // the page's own steps in itself have no number
    expectLoads(host, view, @[@"inPage 0"], ^{ value(view, @"location.hash = '#moved'; ''"); });
    ends(@"finish", [page stringByAppendingString:@"?next"], nil);
    ends(@"finish", @"about:blank", nil);
    ends(nil, @"", nil);
    ends(@"fail", @"http://a b/", nil);
    CHECK([host->failedURL isEqual:@"http://a b/"] && [host->failure code] != NSURLErrorCancelled, @"%@ %@", host->failedURL, host->failure);
    ends(@"cancel", @"javascript:void(0)", nil);
    ends(@"fail", nobodysURL(), nil);
    CHECK([host->failure code] != NSURLErrorCancelled, @"%@", host->failure);
    host->forResponse = EHPolicyCancel;
    ends(@"fail", page, nil);
    host->forResponse = EHPolicyAllow;

    host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) { decision(EHPolicyCancel); } copy];
    ends(@"cancel", page, nil);
    CHECK([host->failedURL isEqual:page], @"%@", host->failedURL);
    for (int policy = EHPolicyCancel; policy <= EHPolicyAllow; policy++) {
        hold();
        ends(policy ? @"finish" : @"cancel", page, ^{
            CHECK(waitFor(^BOOL { return held != nil; }));
            answer(policy);
        });
    }
    // stopped, and replaced, before it started; what the host answers then changes nothing
    Owner *owner = [[Owner new] autorelease];
    owner->fetcher = fetcherTo(@"given-up.html");
    [gEngine setDelegate:owner];
    for (int policy = EHPolicyAllow; policy <= EHPolicyDownload; policy++) {
        hold();
        ends(@"cancel", page, ^{ CHECK(waitFor(^BOOL { return held != nil; })); [view stop]; });
        [host->loads removeAllObjects];
        answer(policy);
        letPass(0.1);
        CHECK([host->loads count] == 0 && !owner->started, @"%@, %d downloads", host->loads, owner->started);
    }
    [gEngine setDelegate:nil];
    for (NSString *next in @[[page stringByAppendingString:@"?plain"], @"javascript:void(0)"]) {
        hold();
        ends(@"cancel", page, ^{ CHECK(waitFor(^BOOL { return held != nil; })); [view loadURL:next]; });
        letPass(0.2);
        [host->loads removeAllObjects];
        answer(EHPolicyAllow);
        letPass(0.1);
        CHECK([host->loads count] == 0, @"%@", host->loads);
    }
    hold();   // and by the page, which doesn't wait for that answer
    ends(@"cancel", page, ^{
        CHECK(waitFor(^BOOL { return held != nil; }));
        value(view, [NSString stringWithFormat:@"location.href = '%@?bypage'; ''", page]);
    });
    answer(EHPolicyAllow);
    ends(@"cancel", page, ^{ [view stop]; });   // in the same turn
    ends(@"cancel", page, ^{ [view loadURL:[page stringByAppendingString:@"?other"] number:++number]; });
    CHECK(waitFor(^BOOL { return [endsOf(number, host->loads) count] > 0; }), @"%@", host->loads);
    checkOrder(number, host->loads);
    ends(nil, @"about:blank", ^{ [view loadURL:page]; });
    letPass(0.2);
    // stopped when the host hears of its start
    host->onStart = [^(id<EHEngineView> from) { [from stop]; } copy];
    ends(@"cancel", page, nil);
    [host->onStart release]; host->onStart = nil;
    // shown, but not finished: replaced by the app, by the page, and by one that fails; and stopped
    NSString *unfinished = [NSString stringWithFormat:@"data:text/html,%%3Cimg%%20src='%@'%%3E", silent];
    NSUInteger (^commits)(void) = ^NSUInteger { return [host count:@"commit"]; };
    for (int way = 0; way < 4; way++) {
        NSUInteger before = commits();
        ends(way == 2 ? nil : @"cancel", unfinished, ^{
            CHECK(waitFor(^BOOL { return commits() > before; }));
            if (way == 0) [view loadURL:page];
            else if (way == 1) value(view, [NSString stringWithFormat:@"location.href = '%@?bypage'; ''", page]);
            else if (way == 2) [view loadURL:nobodysURL()];
            else [view stop];
        });
        letPass(0.2);
    }

    // closed: nothing more is told
    ends(@"finish", page, nil);
    [host->loads removeAllObjects];
    [view loadURL:@"http://a b/" number:++number];
    [view loadURL:silent number:++number];
    [view close];
    CHECK([endsOf(number - 1, host->loads) count] == 0, @"%@", host->loads);
    [host->loads removeAllObjects];
    letPass(0.2);
    CHECK([host->loads count] == 0, @"%@", host->loads);
    close(listening);
}

// spec: EHEngine.h viewDidStartLoading: -- the host may do anything there, however late it let the load go ahead
void replaced_at_its_start(void) {
    NSString *page = served(@"page");
    __block NSInteger number = 0;
    static const char *const ways[] = {"nothing", "stop", "load", "numbered load", "bad address", "HTML", "reload",
        "fresh page", "back", "in page", "by the page"};
    void (^act)(id<EHEngineView>, int) = ^(id<EHEngineView> view, int way) {
        switch (way) {
            case 1: [view stop]; break;
            case 2: [view loadURL:served(@"page?plain")]; break;
            case 3: [view loadURL:served(@"page?numbered") number:++number]; break;
            case 4: [view loadURL:@"http://a b/" number:++number]; break;
            case 5: [view loadHTML:@"<body>x</body>" baseURL:[NSURL URLWithString:page]]; break;
            case 6: [view reloadIgnoringCache:NO]; break;
            case 7: [view reloadInFreshPage]; break;
            case 8: [view goBack]; break;
            case 9: [view loadURL:[page stringByAppendingString:@"#there"]]; break;
            case 10:
                [view evaluate:@"location.hash = '#moved'; ''" inFrame:nil world:EHWorldPage
                    completion:^(EHIPCPayload *result, NSError *error) {}];
                break;
        }
    };
    for (Class kind in @[[Host class], [PlainHost class]]) for (int late = 0; late < 2; late++) {
        Host *host = [[kind new] autorelease];
        id<EHEngineView> view = viewFor(host, 1, nil);
        show(host, view, served(@"page?before"));
        for (int way = 0; way < (int)(sizeof ways / sizeof ways[0]); way++) {
            show(host, view, page);
            [host->loads removeAllObjects];
            __block void (^held)(EHPolicy) = nil;
            host->onNavigate = [^(id<EHEngineView> from, void (^decision)(EHPolicy)) {
                if (late && !held) held = [decision copy]; else decision(EHPolicyAllow);
            } copy];
            NSInteger its = ++number;
            host->onStart = [^(id<EHEngineView> from) {
                if ([from eventLoadNumber] == its) act(from, way);
            } copy];
            [view loadURL:served(@"page?first") number:its];
            if (late) { CHECK(waitFor(^BOOL { return held != nil; })); if (held) held(EHPolicyAllow); }
            turn(2, ^BOOL { return [endsOf(its, host->loads) count] && [endsOf(number, host->loads) count]; });
            letPass(0.1);
            for (NSInteger each = its; each <= number; each++) {
                CHECK([endsOf(each, host->loads) count] == 1, @"%s, late %d: %@", ways[way], late, host->loads);
                if ([endsOf(each, host->loads) count] == 1) checkOrder(each, host->loads);
            }
            if (way == 0 || way == 4)   // nothing replaced it
                CHECK([[endsOf(its, host->loads) lastObject] hasPrefix:@"finish"], @"%s: %@", ways[way], host->loads);
            [held release];
            [host->onNavigate release]; host->onNavigate = nil;
            [host->onStart release]; host->onStart = nil;
        }
        [view close];
    }
    // The view's first load with a number, begun at the start of one without
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    host->onStart = [^(id<EHEngineView> from) { if (![from eventLoadNumber]) [from loadURL:page number:++number]; } copy];
    [view loadURL:served(@"page?before")];
    CHECK(waitFor(^BOOL { return [endsOf(number, host->loads) count] > 0; }), @"%@", host->loads);
    letPass(0.1);
    checkOrder(number, host->loads);
    CHECK([[endsOf(number, host->loads) lastObject] hasPrefix:@"finish"], @"%@", host->loads);
    [view close];
}

// spec: EHEngine.h -- the messages of a document come in its order, synchronous ones too, also in a view whose loads have numbers
void messages_after_a_number(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = unitView(host, 1, nil);
    [view loadURL:served(@"page") number:1];
    CHECK(waitFor(^BOOL { return [endsOf(1, host->loads) count] > 0; }), @"%@", host->loads);
    value(view, @"unit.send('one'); unit.sendSync('two'); unit.send('three'); ''");
    CHECK(waitFor(^BOOL { return [host->messages count] >= 3; }), @"%@", host->messages);
    CHECK([host->messages isEqual:(@[@"one", @"two", @"three"])], @"%@", host->messages);
    [view close];
}

// spec: EHEngine.h -- while one view's page waits for the host's answer, another view's load goes ahead
void others_load_while_one_waits(void) {
    Host *asks = [[Host new] autorelease], *loads = [[Host new] autorelease];
    id<EHEngineView> asking = unitView(asks, 1, nil), loading = viewFor(loads, 2, nil);
    [asking loadURL:served(@"page?asks") number:1];
    [loading loadURL:served(@"page?first") number:1];
    CHECK(waitFor(^BOOL { return [endsOf(1, asks->loads) count] && [endsOf(1, loads->loads) count]; }), @"%@ %@", asks->loads, loads->loads);
    __block BOOL during = NO;
    asks->onSync = [^(id<EHEngineView> from, NSString *text, void (^reply)(EHIPCPayload *)) {
        [loading loadURL:served(@"page?second") number:2];
        during = turn(3, ^BOOL { return [endsOf(2, loads->loads) count] > 0; });
        reply(nil);
    } copy];
    value(asking, @"unit.sendSync('wait'); ''");
    CHECK([asks count:@"sync"] == 1 && during, @"%@", loads->loads);
    CHECK(waitFor(^BOOL { return [endsOf(2, loads->loads) count] > 0; }), @"%@", loads->loads);
    checkOrder(2, loads->loads);
    [asking close];
    [loading close];
}

#pragma mark - Schemes and the cache

void scheme_request(void) {
    Owner *owner = [[Owner new] autorelease];
    [gEngine setDelegate:owner];
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, @"about:blank");
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    CHECK(store && [gEngine dataStoreForPartition:nil] == store && [gEngine dataStoreForPartition:@""] == store);
    CHECK(![store handlesScheme:@"unit"] && ![store handlesScheme:nil]);
    CHECK([store registerScheme:@"Unit" privileges:[NSSet set]]);
    CHECK([store handlesScheme:@"unit"] && [store handlesScheme:@"UNIT"]);
    NSUInteger (^asked)(void) = ^NSUInteger { @synchronized (owner) { return [owner->schemeRequests count]; } };
    NSUInteger before = [host count:@"finish"];
    [view loadURL:@"unit://host/a?b"];
    CHECK(waitFor(^BOOL { return asked() == 1; }), @"%@", host->events);
    NSDictionary *request = [owner->schemeRequests lastObject];
    CHECK([request[@"url"] isEqual:@"unit://host/a?b"] && [request[@"method"] isEqual:@"GET"] && [request[@"scheme"] isEqual:@"unit"]
          && [request[@"headers"] isKindOfClass:[NSDictionary class]], @"%@", request);
    [gEngine completeSchemeRequest:@-1 with:@{}];   // no such request
    [gEngine completeSchemeRequest:request[@"requestId"] with:@{@"data": @"PGI+aGVsbG88L2I+", @"mimeType": @"text/html"}];
    CHECK(waitFor(^BOOL { return [host count:@"finish"] > before; }), @"%@", host->events);
    CHECK([value(view, @"document.body.innerHTML") isEqual:@"<b>hello</b>"], @"%@", value(view, @"document.body.innerHTML"));
    [store unregisterScheme:@"unit"];
    CHECK(![store handlesScheme:@"unit"]);
    [view loadURL:@"unit://host/again"];
    letPass(0.3);
    CHECK(asked() == 1);
    [view close];
    [gEngine setDelegate:nil];
}

static void useCache(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = viewFor(host, 1, nil);
    show(host, view, served(@"page"));
    NSString *(^times)(void) = ^NSString *{   // how often the server was asked, as the page is told
        return value(view, @"var x = new XMLHttpRequest(); x.open('GET', '/cached/a', false); x.send(); x.responseText");
    };
    CHECK([times() isEqual:@"1"] && [times() isEqual:@"1"], @"it is not kept: %@", times());
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    __block int done = 0;
    [store cacheSizeWithCompletion:^(unsigned long long bytes) { done++; }];
    CHECK(waitFor(^BOOL { return done > 0; }) && done == 1);
    [store clearCacheWithCompletion:^{ done++; }];
    CHECK(waitFor(^BOOL { return done > 1; }) && done == 2);
    CHECK([times() isEqual:@"2"], @"it is still there: %@", times());
    [view close];
}
void cache(void) { gForms->withCache(useCache); }

#pragma mark - Downloads

void download_events(void) {
    Fetcher *fetcher = fetcherTo(@"events.bin");
    fetch(@"whole.bin", fetcher);
    CHECK(waitFor(^BOOL { return [fetcher ended]; }), @"%@", fetcher->events);
    NSArray *events = fetcher->events;
    CHECK([events count] == 5 && [events[0] isEqual:@"begin"] && [events[1] isEqual:@"response"]
          && [[events lastObject] isEqual:@"finish"] && [events containsObject:@"decide"], @"%@ %@", events, fetcher->failure);
    CHECK([(NSHTTPURLResponse *)fetcher->response statusCode] == 200, @"%@", fetcher->response);
    CHECK([fetcher->name isEqual:@"whole.bin"], @"%@", fetcher->name);
    CHECK(fetcher->bytes == [wholeFile() length], @"%llu", fetcher->bytes);
    CHECK([fileAt(fetcher->path) isEqual:wholeFile()]);
}

void download_overwrites_only_if_told(void) {
    for (int overwrite = 0; overwrite < 2; overwrite++) {
        Fetcher *fetcher = fetcherTo(@"there.bin");
        [[NSData dataWithBytes:"old" length:3] writeToFile:fetcher->path atomically:NO];
        fetcher->overwrite = overwrite;
        fetch(@"whole.bin", fetcher);
        CHECK(waitFor(^BOOL { return [fetcher ended]; }), @"%@", fetcher->events);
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
    CHECK(waitFor(^BOOL { return [fetcher->events containsObject:@"decide"]; }), @"%@", fetcher->events);
    Fetcher *other = fetcherTo(@"other.bin");
    fetch(@"whole.bin", other);
    CHECK(waitFor(^BOOL { return [other ended]; }), @"%@", other->events);
    letPass(0.3);
    CHECK(![fetcher ended] && fetcher->bytes == before, @"%@ %llu %llu", fetcher->events, before, fetcher->bytes);
    __block int times = 0;
    [download cancelWithResumeData:^(NSData *data) { times++; }];
    CHECK(waitFor(^BOOL { return times > 0; }) && times == 1);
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
    CHECK(waitFor(^BOOL { return times > 0; }), @"%@", fetcher->events);
    letPass(0.3);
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
    CHECK(waitFor(^BOOL { return times > 0; }), @"%@", fetcher->events);
    letPass(0.3);
    CHECK(times == 1 && ![fetcher ended], @"%d %@", times, fetcher->events);
    CHECK(![[NSFileManager defaultManager] fileExistsAtPath:fetcher->path]);
}

// NSURLDownload offers nothing to resume from when the server names no date; then the host asks for the missing range.
void download_cancel_then_resume(void) {
    Fetcher *fetcher = fetcherTo(@"resumed.bin");
    id<EHEngineDownload> download = fetch(@"slow.bin", fetcher);
    CHECK(waitFor(^BOOL { return [fileAt(fetcher->path) length] > 0; }), @"%@", fetcher->events);
    __block int times = 0;
    __block NSData *offered = nil;
    [download cancelWithResumeData:^(NSData *data) { times++; offered = [data retain]; }];
    CHECK(waitFor(^BOOL { return times > 0; }) && times == 1 && ![fetcher ended], @"%d %@", times, fetcher->events);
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
    CHECK(waitFor(^BOOL { return [rest ended]; }), @"%@", rest->events);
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
        letPass(0.25);   // measured: asked without a pause, the server is all that this thread hears of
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
    CHECK(waitFor(^BOOL { return [fetcher ended]; }), @"%@ %@", host->events, fetcher->events);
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
        CHECK(waitFor(^BOOL { return [fetcher->events containsObject:@"decide"]; }), @"%@ %@", host->events, fetcher->events);
        CHECK([view closed]);
        [owner->from release]; owner->from = nil;
    }
    CHECK(waitFor(^BOOL { return [fetcher ended]; }), @"%@", fetcher->events);
    CHECK([fileAt(fetcher->path) isEqual:wholeFile()], @"%@", fetcher->events);
    [gEngine setDelegate:nil];
}

#pragma mark - Files and cookies

void file_paths_noted(void) {
    Host *host = [[Host new] autorelease];
    id<EHEngineView> view = unitView(host, 1, nil);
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
        CHECK(waitFor(^BOOL { return [value(view, @"document.querySelector('input').files.length") isEqual:@"1"]; })
              && asked == before + 1, @"the input took no file: %@, asked %d", file, asked - before);
        return value(view, @"(function () { try { return unit.pathFor(document.querySelector('input').files[0]); } "
            "catch (e) { return String(e); } })()");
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

    load(host, view, @"b", @"<body></body>");
    CHECK([pathFor(one, nil) isEqual:@""], @"%@", pathFor(one, nil));         // a new document knows of none
    [view close];
    [view noteFilePaths:noted];
    id<EHEngineView> plain = viewFor(host, 2, nil);
    load(host, plain, @"c", @"<body></body>");
    // Without a preload, noting leaves nothing in the page
    NSString *names = @"Object.getOwnPropertyNames(window).sort().join()", *before = value(plain, names);
    [plain noteFilePaths:noted];
    NSString *after = value(plain, names);
    CHECK([before length] && [after isEqual:before], @"%lu, then %lu", (unsigned long)[before length], (unsigned long)[after length]);
    [plain close];
}

void cookies_round_trip(void) { gForms->withCookies(useCookies); }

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
    // The app has made WebKit1's; it is given the tested one instead, as it would have made that
    Ivar its = class_getInstanceVariable([EHApp class], "_engine");
    id<EHEngine> made = object_getIvar(app, its), engine = gEngine;
    [made setDelegate:nil];
    object_setIvar(app, its, [engine retain]);
    [made release];
    [engine setDelegate:app];
    IdleDownload *download = [[IdleDownload new] autorelease];
    [app engine:engine startedDownload:download inView:nil];
    CHECK([engine delegate] == app && [download delegate] == app);
    [app release];
    // Cleared before this can fail: the later cases use the engine too, and must not find a delegate that is gone
    BOOL cleared = [engine delegate] == nil && [download delegate] == nil;
    [engine setDelegate:nil];
    [download setDelegate:nil];
    CHECK(cleared);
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
        [app download:download decideDestinationForName:@"x" decision:^(NSString *given, BOOL overwrite) { decisions++; path = keep(given); }];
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

// spec: EHApp.m pauseDownload: -- the app has its answer at once, but the update comes only when the engine has stopped, and not
//       if the download ended first. A resume waits for that, and then can't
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
            paused = keep(result[@"paused"]);
        }];
        CHECK(replies == 1 && [paused isEqual:@YES] && download->cancelled, @"%d %@", replies, paused);
        __block int resumes = 0;
        __block id resumed = nil;
        if (ends) [app mainProcess:nil didReceiveCommand:@"download.resume" payload:@{@"downloadId": @1} reply:^(id result, NSString *error) {
            resumes++;
            resumed = keep(result[@"resumed"]);
        }];
        NSUInteger told0 = [told->names count];
        CHECK(resumes == 0 && ![told->names containsObject:@"download.done completed"]);
        if (ends) [app downloadDidFinish:download];
        else CHECK([told->names count] == told0);
        if (download->cancelled) download->cancelled(nil);
        CHECK(resumes == ends && (!ends || [resumed isEqual:@NO]), @"%d %@", resumes, resumed);
        CHECK([[told->names lastObject] isEqual:ends ? @"download.done completed" : @"download.updated progressing"], @"%@", told->names);
        [app setMainProcess:nil];
    }
}

@interface LateView : NSObject {
@public
    NSView *view;
    NSArray *noted;
}
@end

@implementation LateView
- (id)init { if ((self = [super init])) view = [[NSView alloc] init]; return self; }
- (void)dealloc { [view release]; [noted release]; [super dealloc]; }
- (NSView *)view { return view; }
- (void)close {}
- (void)setDelegate:(id)delegate {}
- (NSInteger)eventLoadNumber { return 0; }
- (void)noteFilePaths:(NSArray *)paths { [noted release]; noted = [paths copy]; }
- (void)edgeColorWithCompletion:(void (^)(NSColor *color))done { done(nil); }
@end

@interface LateEngine : NSObject { @public LateView *page; }
@end

@implementation LateEngine
- (id)createViewWithConfiguration:(EHViewConfiguration *)configuration { return page; }
- (id)dataStoreForPartition:(NSString *)partition { return @"a store"; }
@end

// spec: EHWindow.m chooseFiles: -- the page's change event may run as soon as the panel is answered, and asks for the
//       paths; so the engine has them first, and sees to it that the page's side does (EHEngine.h noteFilePaths:)
void files_are_noted_before_the_answer(void) {
    LateEngine *engine = [[LateEngine new] autorelease];
    engine->page = [[LateView new] autorelease];
    EHWindow *window = [[[EHWindow alloc] initWithId:1 options:@{@"hostedInWindowId": @99} preferences:@{@"partition": @""} userAgent:nil mainProcess:nil
                                              engine:(id<EHEngine>)engine] autorelease];
    __block int times = 0;
    __block NSArray *answer = nil, *known = nil;
    void (^decision)(NSArray *) = ^(NSArray *paths) { times++; answer = keep(paths); known = keep(engine->page->noted); };
    gPanelURLs = nil;
    [window view:(id<EHEngineView>)engine->page chooseFiles:@{} decision:decision];
    CHECK(times == 1 && !answer && !known, @"cancelled: %d %@", times, answer);
    gPanelURLs = @[];
    [window view:(id<EHEngineView>)engine->page chooseFiles:@{} decision:decision];
    CHECK(times == 2 && [answer isEqual:@[]] && !known, @"no file: %d %@", times, answer);
    gPanelURLs = @[[NSURL fileURLWithPath:@"/etc/hosts"]];
    [window view:(id<EHEngineView>)engine->page chooseFiles:@{} decision:decision];
    CHECK(times == 3 && [answer isEqual:@[@"/etc/hosts"]], @"%d %@", times, answer);
    CHECK([known isEqual:@[@"/etc/hosts"]], @"answered before the engine had the path: %@", known);
}

