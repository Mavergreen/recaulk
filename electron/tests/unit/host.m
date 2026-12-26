// platform: 10.9 x86_64 -- the host's own EHApp and EHWindow, with stand-ins for the engine and the app's main process
// spec: electron/upstream/runtime/host -- each command must reach the engine, and each event the app, as they do there. What
//       is expected of the app's end was taken from that host, by running the same cases against it.
//
//   usage: host DIR       DIR  a scratch directory, which is also this program's home
//   Each case runs twice: with an engine that answers at once, and with one that answers a turn later. HOST_SHOW=1 also
//   prints what each recorded. Exit 0: every case passed, and nothing was shown on the screen.
#import <objc/runtime.h>
#import "EHApp.h"
#import "EHWebKit1Engine.h"
#import "EHWindow.h"
#import "stand_in.h"
#import "stand_in_engine.h"

enum { kWindow = 5 };
static const char *gCase;
static int gFailures;
static BOOL gLate;
#define CHECK(condition, ...) do { if (!(condition)) { \
    gFailures++; \
    printf("host %s%s: line %d: %s: %s\n", gCase, gLate ? ", late" : "", __LINE__, #condition, \
           [[NSString stringWithFormat:@"" __VA_ARGS__] UTF8String]); \
} } while (0)

#pragma mark - Nothing on the screen

static NSMutableArray *gCalls;   // everyone's
static NSInteger gClicked;

// spec: this machine may be someone's desktop -- no dialog, and nothing opens in the user's browser
@interface NSAlert (Host)
- (NSInteger)standIn_runModal;
@end
@implementation NSAlert (Host)
- (NSInteger)standIn_runModal {
    [gCalls addObject:[NSString stringWithFormat:@"alert %@ %@", standInText([self messageText]),
        standInText([[self buttons] valueForKey:@"title"])]];
    return gClicked;
}
@end
@interface NSWorkspace (Host)
- (BOOL)standIn_openURL:(NSURL *)url;
@end
@implementation NSWorkspace (Host)
- (BOOL)standIn_openURL:(NSURL *)url {
    [gCalls addObject:[@"browser " stringByAppendingString:[url absoluteString]]];
    return YES;
}
@end
// true once the object itself would call the stand-in; asking doesn't call either
static BOOL standInFor(id object, SEL real, SEL fake) {
    IMP wanted = [object methodForSelector:fake];
    method_exchangeImplementations(class_getInstanceMethod([object class], real), class_getInstanceMethod([object class], fake));
    return [object methodForSelector:real] == wanted;
}

static StandInEngine *gEngine;
@interface EHWebKit1Engine (Host)
+ (id<EHEngine>)standIn_engine;
@end
@implementation EHWebKit1Engine (Host)
+ (id<EHEngine>)standIn_engine { return gEngine; }
@end

// spec: this machine may be someone's desktop -- a window that is asked to show itself takes no focus
@interface NSApplication (Host)
- (void)standIn_activateIgnoringOtherApps:(BOOL)flag;
@end
@implementation NSApplication (Host)
- (void)standIn_activateIgnoringOtherApps:(BOOL)flag { [gCalls addObject:@"activate"]; }
@end

// What stands in for a window that would show itself. Closed, it tells its EHWindow so, as AppKit does.
@interface Shown : NSObject { @public EHWindow *owner; BOOL visible; }
@end
@implementation Shown
- (void)makeKeyAndOrderFront:(id)sender { visible = YES; [gCalls addObject:@"front"]; }
- (void)orderOut:(id)sender { visible = NO; [gCalls addObject:@"out"]; }
- (BOOL)isVisible { return visible; }
- (NSUInteger)styleMask { return 0; }
- (void)setDelegate:(id)delegate { if (!delegate) owner = nil; }
- (void)close { visible = NO; [gCalls addObject:@"close"]; [owner windowWillClose:nil]; }
@end

#pragma mark - The host, set up for one case

static EHApp *gApp;
static StandInMainProcess *gProcess;

static void command(NSString *method, NSDictionary *payload) {
    @autoreleasepool {
        [gApp mainProcess:gProcess didReceiveCommand:method payload:payload reply:^(id result, NSString *error) {
            [gCalls addObject:[NSString stringWithFormat:@"reply %@%@", standInText(result), error ? [@" error " stringByAppendingString:error] : @""]];
        }];
    }
}
static void turn(void) { @autoreleasepool { CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false); } }
static StandInView *view(void) { return [gEngine lastView]; }

// spec: electron/runtime/host/EHWindow.m initWithId: -- a view hosted in another window makes none; here that other is absent
static NSDictionary *options(void) { return @{@"width": @300, @"height": @200, @"hostedInWindowId": @99}; }

// What was recorded since the last look is this, in this order
static void expect(int line, NSArray *wanted) {
    if (getenv("HOST_SHOW")) for (NSString *each in gCalls) printf("  %s: %s\n", gCase, [each UTF8String]);
    if (![gCalls isEqual:wanted]) {
        gFailures++;
        printf("host %s%s: line %d: got %s\n", gCase, gLate ? ", late" : "", line, [[gCalls description] UTF8String]);
    }
    [gCalls removeAllObjects];
}
#define EXPECT(...) expect(__LINE__, (@[__VA_ARGS__]))

#pragma mark - Commands

static NSMenuItem *itemWithRole(NSString *role) {
    NSMenu *menu = [(id)gApp performSelector:@selector(buildMenuFromTemplate:) withObject:@[@{@"role": role, @"label": @"x"}]];
    return [menu itemAtIndex:0];
}
static void choose(NSMenuItem *item) { [[item target] performSelector:[item action] withObject:item]; }

static void reload_ignoring_cache(void) {
    command(@"window.reloadIgnoringCache", @{@"windowId": @(kWindow)});
    EXPECT(@"view 5 reloadIgnoringCache: 1", @"reply null");
    command(@"window.reload", @{@"windowId": @(kWindow)});
    EXPECT(@"view 5 reloadIgnoringCache: 0", @"reply null");
}

static void force_reload_item(void) {
    choose(itemWithRole(@"forceReload"));
    EXPECT(@"view 5 reloadIgnoringCache: 1");
    choose(itemWithRole(@"reload"));
    EXPECT(@"view 5 reloadIgnoringCache: 0");
}

static void clear_history(void) {
    command(@"window.navigation", @{@"windowId": @(kWindow), @"what": @"clearHistory"});
    EXPECT(@"view 5 clearHistory", @"reply null");
}

static void go_to_index(void) {
    [view() setEntries:@[@"http://unit.invalid/0", @"http://unit.invalid/1", @"http://unit.invalid/2"]];
    [view() setAt:2];
    command(@"window.goToIndex", @{@"windowId": @(kWindow), @"index": @1});
    EXPECT(@"view 5 goToIndex: 1", @"reply {url: \"http://unit.invalid/1\"}");   // where it goes, not where it was
    command(@"window.goToIndex", @{@"windowId": @(kWindow), @"index": @7});
    EXPECT(@"view 5 goToIndex: 7", @"reply {url: \"http://unit.invalid/1\"}");
}

static void reload_renderer(void) {
    command(@"window.reloadRenderer", @{@"windowId": @(kWindow)});
    EXPECT(@"view 5 reloadInFreshPage", @"reply null");
}

static void clear_auth_cache(void) {
    command(@"session.clearAuthCache", @{});
    if (gLate) {
        EXPECT(@"engine dataStoreForPartition: null", @"store clearCredentials");   // and no reply before it is done
        turn();
        EXPECT(@"reply null");
    } else EXPECT(@"engine dataStoreForPartition: null", @"store clearCredentials", @"reply null");
}

// spec: electron/runtime/host/EHApp.m applyRole: -- each role's action, key and modifiers, as they have always been
static void menu_roles(void) {
    NSDictionary *wanted = @{
        @"quit": @"terminate: q", @"close": @"performClose: w", @"minimize": @"performMiniaturize: m", @"zoom": @"zoom: ",
        @"front": @"arrangeInFront: ", @"hide": @"hide: h", @"hideOthers": @"hideOtherApplications: h",
        @"unhide": @"unhideAllApplications: ", @"copy": @"copy: c", @"cut": @"cut: x", @"paste": @"paste: v",
        @"pasteAndMatchStyle": @"pasteAsPlainText: V", @"delete": @"delete: ", @"undo": @"undo: z", @"redo": @"redo: Z",
        @"selectAll": @"selectAll: a", @"zoomIn": @"zoomPageIn: +", @"zoomOut": @"zoomPageOut: -", @"resetZoom": @"resetPageZoom: 0",
        @"startSpeaking": @"startSpeaking: ", @"stopSpeaking": @"stopSpeaking: ", @"about": @"orderFrontStandardAboutPanel: ",
        @"toggleDevTools": @"none ", @"nobodysRole": @"none ",
        @"toggleFullScreen": @"toggleFullScreenOfKeyWindow: f ctrl", @"reload": @"reloadKeyWindow: r",
        @"forceReload": @"reloadKeyWindowIgnoringCache: r shift",
    };
    for (NSString *role in wanted) {
        NSMenuItem *item = itemWithRole(role);
        NSUInteger mask = [item keyEquivalentModifierMask];
        NSString *got = [NSString stringWithFormat:@"%@ %@%@%@", [item action] ? NSStringFromSelector([item action]) : @"none",
            [item keyEquivalent], mask & NSControlKeyMask ? @" ctrl" : @"", mask & NSShiftKeyMask ? @" shift" : @""];
        CHECK([got isEqual:wanted[role]] && (mask & NSCommandKeyMask), @"%@: %@, not %@", role, got, wanted[role]);
    }
}

// What was recorded since the last look, each without its details
static NSString *recorded(void) {
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *each in gCalls) [names addObject:[each hasPrefix:@"app told"] ? [each componentsSeparatedByString:@" {"][0] : each];
    [gCalls removeAllObjects];
    return [names componentsJoinedByString:@"; "];
}
#define RECORDED(...) do { NSString *got = recorded(); CHECK([got isEqual:__VA_ARGS__], @"%@", got); } while (0)

// spec: electron/runtime/host/EHMainProcess.h didReceiveCommand: -- the app waits for the answer to a pause, which so can't wait
//       for the engine; what the app then asks of the download does
static StandInDownload *startedDownload(void) {
    command(@"download.start", @{@"url": @"http://unit.invalid/file"});
    StandInDownload *download = [[gEngine store] lastDownload];
    [download setResumeData:[@"resume" dataUsingEncoding:NSUTF8StringEncoding]];
    [[download delegate] download:download didReceiveResponse:[[[NSHTTPURLResponse alloc] initWithURL:
        [NSURL URLWithString:@"http://unit.invalid/file"] statusCode:200 HTTPVersion:@"HTTP/1.1"
        headerFields:@{@"Accept-Ranges": @"bytes", @"ETag": @"x"}] autorelease]];
    [gCalls removeAllObjects];
    return download;
}
static NSString *const kResumed = @"engine dataStoreForPartition: null; store resumeDownload:path: ; app told download.updated; "
    "reply {resumed: true}";
static void pause_and_resume(void) {
    NSDictionary *which = @{@"downloadId": @1};
    startedDownload();
    command(@"download.pause", which);
    if (!gLate) RECORDED(@"download cancelWithResumeData:; app told download.updated; reply {paused: true}");
    else RECORDED(@"download cancelWithResumeData:; reply {paused: true}");
    command(@"download.canResume", which);
    RECORDED(@"reply 1");
    command(@"download.resume", which);
    if (gLate) {
        RECORDED(@"");
        turn();
        RECORDED([@"app told download.updated; " stringByAppendingString:kResumed]);
    } else RECORDED(kResumed);
    command(@"download.resume", which);
    RECORDED(@"reply {resumed: false}");   // it isn't paused
}
// Paused again before the engine has stopped: it stays paused, and can still be resumed
static void pause_twice(void) {
    NSDictionary *which = @{@"downloadId": @1};
    startedDownload();
    for (NSString *method in @[@"download.pause", @"download.pause", @"download.resume", @"download.pause"]) command(method, which);
    if (gLate) {
        RECORDED(@"download cancelWithResumeData:; reply {paused: true}; reply {paused: true}; reply {resumed: false}; reply {paused: true}");
        turn();
        RECORDED(@"app told download.updated");
        command(@"download.pause", which);
        RECORDED(@"reply {paused: true}");
        command(@"download.resume", which);
        RECORDED(kResumed);
    } else {
        [gCalls removeAllObjects];
    }
}
static void cancelled_while_pausing(void) {
    NSDictionary *which = @{@"downloadId": @1};
    startedDownload();
    for (NSString *method in @[@"download.pause", @"download.resume", @"download.cancel"]) command(method, which);
    turn();
    if (gLate) RECORDED(@"download cancelWithResumeData:; reply {paused: true}; download cancelWithResumeData:; "
        "app told download.updated; app told download.done; reply null; reply {resumed: false}");
    else [gCalls removeAllObjects];
    command(@"download.canResume", which);
    RECORDED(@"reply 0");
}
// spec: EHApp.m download:decideDestinationForName: -- paused in the app's will-download handler: no destination is given
static void paused_in_will_download(void) {
    StandInDownload *download = startedDownload();
    [gProcess setAnswer:^id(NSString *method, NSDictionary *payload) {
        command(@"download.pause", @{@"downloadId": @1});
        return @{@"savePath": @"/there"};
    }];
    __block NSString *path = @"unanswered";
    [[download delegate] download:download decideDestinationForName:@"x" decision:^(NSString *given, BOOL overwrite) { path = [given copy]; }];
    CHECK(!path, @"%@", path);
    turn();
    [gCalls removeAllObjects];
}

// spec: electron/runtime/js/electron/browser-window.js findInPage -- called inside will-download: its answer comes after the
//       handler has returned, and the handler's own waits for nothing
static void found_in_will_download(void) {
    StandInDownload *download = startedDownload();
    [view() setFound:YES];
    [gProcess setAnswer:^id(NSString *method, NSDictionary *payload) {
        command(@"window.findInPage", @{@"windowId": @(kWindow), @"text": @"x"});
        return @{@"savePath": @"/there"};
    }];
    __block NSString *path = nil;
    [[download delegate] download:download decideDestinationForName:@"x" decision:^(NSString *given, BOOL overwrite) { path = [given copy]; }];
    CHECK([path isEqual:@"/there"], @"%@", path);
    BOOL answered = [gCalls containsObject:@"reply {found: true}"];
    CHECK(answered == !gLate, @"%@", gCalls);
    turn();
    CHECK([gCalls containsObject:@"reply {found: true}"], @"%@", gCalls);
    [gCalls removeAllObjects];
}

// spec: electron/runtime/js/electron/browser-window.js executeJavaScript -- "reports", with an engine that says what a script
//       threw; and a script for a document is for no other
static void script_that_fails(void) {
    NSError *why = [NSError errorWithDomain:@"unit" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Error: no"}];
    for (int reports = 0; reports < 2; reports++) {
        [view() setFailure:why];
        command(@"window.executeJavaScript", reports ? @{@"windowId": @(kWindow), @"script": @"x", @"reports": @YES, @"documentId": @"d1"}
                                                     : @{@"windowId": @(kWindow), @"script": @"x"});
        turn();
        EXPECT(reports ? @"view 5 evaluate: x world: 0 in d1" : @"view 5 evaluate: x world: 0",
               reports ? @"reply null error Error: no" : @"reply null");
        [view() setFailure:nil];
    }
    command(@"window.executeJavaScript", @{@"windowId": @99, @"script": @"x", @"reports": @YES});
    EXPECT(@"reply null error Object has been destroyed");
}

#pragma mark - Sessions

static BOOL named(NSString *start) {   // whether something recorded starts so
    for (NSString *each in gCalls) if ([each hasPrefix:start]) return YES;
    return NO;
}
// spec: electron/runtime/host/EHEngine.h dataStoreForPartition: -- each command goes to the store of the session that it names,
//       and to the default one if it names none
static void commands_name_a_session(void) {
    [gEngine setKeepsApart:YES];
    NSDictionary *details = @{@"url": @"http://unit.invalid/", @"name": @"n", @"value": @"v", @"scheme": @"mine"};
    for (NSString *method in @[@"cookies.get", @"cookies.set", @"cookies.remove", @"session.clearCache", @"session.getCacheSize",
                               @"session.clearAuthCache", @"session.clearStorageData", @"protocol.register", @"protocol.unregister",
                               @"protocol.isRegistered", @"download.start"]) {
        for (NSString *partition in @[@"persist:a", @""]) {
            NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithDictionary:details];
            payload[@"partition"] = partition;
            command(method, payload);
            turn();
            CHECK(named(@"store persist:a ") == [partition isEqual:@"persist:a"], @"%@ in \"%@\": %@", method, partition, gCalls);
            CHECK([gCalls containsObject:@"engine dataStoreForPartition: null"] == [partition isEqual:@""], @"%@: %@", method, gCalls);
            [gCalls removeAllObjects];
        }
    }
    command(@"cookies.set", @{@"name": @"n", @"partition": @"persist:a"});
    [gEngine setKeepsApart:NO];
    command(@"cookies.set", @{@"name": @"n", @"partition": @"persist:a"});
    turn();
    CHECK(named(@"store persist:a setCookie:") && named(@"store setCookie:"), @"%@", gCalls);   // an engine with one store
    [gCalls removeAllObjects];
}

static void window_of_a_session(void) {
    [gEngine setKeepsApart:YES];
    CHECK([view() dataStore] == [gEngine store]);
    command(@"window.create", @{@"windowId": @6, @"options": options(), @"partition": @"persist:a"});
    EXPECT(@"engine dataStoreForPartition: \"persist:a\"", @"engine createView: 6", @"reply {windowId: 6}");
    CHECK([view() dataStore] == [gEngine storeOf:@"persist:a"]);

    // A download that its page begins goes on in the same session, which needs its cookies
    StandInDownload *download = [[[StandInDownload alloc] initWithURL:@"http://unit.invalid/file" calls:gCalls] autorelease];
    [download setResumeData:[NSData data]];
    [gApp engine:gEngine startedDownload:download inView:view()];
    [gApp download:download didReceiveResponse:[[[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"http://unit.invalid/file"]
        statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:@{@"Accept-Ranges": @"bytes", @"ETag": @"x"}] autorelease]];
    command(@"download.pause", @{@"downloadId": @1});
    [gCalls removeAllObjects];
    command(@"download.resume", @{@"downloadId": @1});
    CHECK(named(@"store persist:a resumeDownload:path:") && !named(@"store resume"), @"%@", gCalls);
    [gCalls removeAllObjects];
}

// spec: EHEngine.h dataStoreForPartition: -- "nil if it can't be kept apart, and then the window must be refused"
static void session_that_cannot_be_kept_apart(void) {
    [gEngine setKeepsApart:YES];
    [gEngine setRefused:@"persist:no"];
    StandInView *before = view();
    command(@"window.create", @{@"windowId": @6, @"options": options(), @"partition": @"persist:no"});
    CHECK([[gCalls lastObject] hasPrefix:@"reply {refused: "] && [[gCalls lastObject] rangeOfString:@"persist:no"].length, @"%@", gCalls);
    CHECK(view() == before && ![gApp windowWithId:6]);
    for (NSString *method in @[@"cookies.get", @"cookies.set", @"session.clearCache", @"protocol.register", @"download.start"]) {
        [gCalls removeAllObjects];
        command(method, @{@"url": @"http://unit.invalid/", @"partition": @"persist:no"});
        turn();
        CHECK([[gCalls lastObject] hasPrefix:@"reply null error "] && [[gCalls lastObject] rangeOfString:@"persist:no"].length
              && !named(@"store "), @"%@: %@", method, gCalls);
    }
    [gCalls removeAllObjects];
}

static void tellOfChange(StandInStore *store, NSDictionary *change) {
    CHECK([store observer]);
    if ([store observer]) [store observer](change);
}
// Each session hears of its own cookies. An engine with one store tells every session that listens, as it always has.
static void cookie_changes(void) {
    NSDictionary *change = @{@"cause": @"explicit"};
    for (int apart = 1; apart >= 0; apart--) {
        [gEngine setKeepsApart:apart];
        NSString *partition = apart ? @"persist:a" : @"persist:b";
        if (apart) [gApp performSelector:@selector(startCookieMonitor)];
        command(@"cookies.observe", @{@"partition": partition});
        command(@"cookies.observe", @{@"partition": partition});
        [gCalls removeAllObjects];
        tellOfChange([gEngine store], change);
        NSString *plain = @"app told cookies.changed {cause: \"explicit\"}";
        NSString *with = [NSString stringWithFormat:@"app told cookies.changed {cause: \"explicit\", partition: \"%@\"}", partition];
        if (!apart) { EXPECT(plain, with); continue; }
        EXPECT(plain);
        tellOfChange([gEngine storeOf:partition], change);
        EXPECT(with);
    }
    [gEngine setRefused:@"persist:no"];
    command(@"cookies.observe", @{@"partition": @"persist:no"});
    CHECK([[gCalls lastObject] hasPrefix:@"reply null error "], @"%@", gCalls);
    // Gone, the app is no longer told by any store
    StandInStore *a = nil, *one = [gEngine store];
    [gEngine setKeepsApart:YES];
    a = [gEngine storeOf:@"persist:a"];
    [gEngine setKeepsApart:NO];
    [gApp performSelector:@selector(stopCookieMonitor)];
    CHECK(![a observer] && ![one observer]);
    [gCalls removeAllObjects];
}

#pragma mark - Events

static void will_redirect(void) {
    [[view() delegate] view:view() willRedirectToURL:@"http://unit.invalid/next"];
    EXPECT(@"app told window.willRedirect {url: \"http://unit.invalid/next\", windowId: 5}");
}

static void did_navigate_in_page(void) {
    [[view() delegate] view:view() didNavigateInPageToURL:@"http://unit.invalid/#there"];
    EXPECT(@"app told window.didNavigateInPage {url: \"http://unit.invalid/#there\", windowId: 5}");
}

static void will_navigate(void) {
    for (int isMainFrame = 1; isMainFrame >= 0; isMainFrame--) {
        [[view() delegate] view:view() decideNavigationToURL:@"http://unit.invalid/next" isMainFrame:isMainFrame decision:^(EHPolicy policy) {
            [gCalls addObject:[NSString stringWithFormat:@"decided %ld", (long)policy]];
        }];
        if (isMainFrame) EXPECT(@"app told window.willNavigate {url: \"http://unit.invalid/next\", windowId: 5}", @"decided 1");
        else EXPECT(@"decided 1");
    }
}

static void preload_error(void) {
    [[view() delegate] view:view() preloadFailed:@"Error: x"];
    EXPECT(@"app told window.preloadError {error: \"Error: x\", windowId: 5}");
    NSMutableDictionary *with = [NSMutableDictionary dictionaryWithDictionary:options()];
    with[@"webPreferences"] = @{@"preload": @"/nonexistent/preload.js"};
    command(@"window.create", @{@"windowId": @6, @"options": with});
    EXPECT(@"engine dataStoreForPartition: null", @"engine createView: 6",
           @"app told window.preloadError {error: \"the preload script could not be read\", preloadPath: \"/nonexistent/preload.js\"}",
           @"reply {windowId: 6}");
}

static void context_menu(void) {
    NSArray *items = @[[[[NSMenuItem alloc] initWithTitle:@"Copy" action:NULL keyEquivalent:@""] autorelease]];
    NSArray *given = [[view() delegate] view:view() menuItemsForContext:@{@"linkURL": @"http://unit.invalid/link",
        @"srcURL": @"http://unit.invalid/image", @"selectionText": @"word", @"isEditable": @1} defaults:items];
    CHECK([given isEqual:items], @"%@", given);
    EXPECT(@"app told window.contextMenu {isEditable: 1, linkURL: \"http://unit.invalid/link\", selectionText: \"word\", "
            "srcURL: \"http://unit.invalid/image\", windowId: 5}");
}

// The window that the app made, with a stand-in for the native one that its options() leave out
static Shown *shownWindow(void) {
    Shown *shown = [[[Shown alloc] init] autorelease];
    shown->owner = [gApp windowWithId:kWindow];
    [shown->owner setValue:shown forKey:@"window"];
    return shown;
}

// spec: electron/runtime/host/EHWindow.m view:didFinishLoadOfURL: -- a window waits for its page to be shown. One that the
//       person closed or the app hid meanwhile stays away.
static void stays_closed_or_hidden(void) {
    NSString *finished = @"app told window.didFinishLoad {loadId: 0, url: \"http://unit.invalid/\", windowId: 5}";
    for (int way = 0; way < 3; way++) {
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options()});
        shownWindow();
        if (way == 1) [[gApp windowWithId:kWindow] windowWillClose:nil];
        else if (way == 2) command(@"window.hide", @{@"windowId": @(kWindow)});
        [gCalls removeAllObjects];
        [view() finish:0 url:@"http://unit.invalid/"];
        if (way) EXPECT(finished); else EXPECT(finished, @"front", @"activate");
    }
    command(@"window.show", @{@"windowId": @(kWindow)});   // hidden, but not for good
    EXPECT(@"front", @"activate", @"reply null");
}

// spec: electron/runtime/host/EHWindow.m view:didFinishLoadOfURL: -- EH_FORCE_SHOW is for a window that the app never showed
static void forced_to_show(void) {
    setenv("EH_FORCE_SHOW", "1", 1);
    for (int closed = 0; closed < 2; closed++) {
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options()});
        shownWindow();
        if (closed) [[gApp windowWithId:kWindow] windowWillClose:nil];
        else command(@"window.hide", @{@"windowId": @(kWindow)});
        [gCalls removeAllObjects];
        [view() finish:0 url:@"http://unit.invalid/"];
        CHECK([gCalls containsObject:@"front"] == !closed, @"%@", gCalls);
    }
    unsetenv("EH_FORCE_SHOW");
    [gCalls removeAllObjects];
}

// The same place: a window waits for its first page only. Minimized later, or hidden with its app, it isn't visible either.
static void shown_once(void) {
    for (int byApp = 0; byApp < 3; byApp++) {      // 2: by something else, before its first page came
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options()});
        Shown *shown = shownWindow();
        if (byApp == 1) command(@"window.show", @{@"windowId": @(kWindow)});
        if (byApp == 2) shown->visible = YES;
        if (byApp != 1) [view() finish:0 url:@"http://unit.invalid/"];
        if (byApp != 2) CHECK([gCalls containsObject:@"front"] && [gCalls containsObject:@"activate"], @"%@", gCalls);
        shown->visible = NO;
        [gCalls removeAllObjects];
        [view() finish:0 url:@"http://unit.invalid/link"];
        CHECK(![gCalls containsObject:@"front"] && ![gCalls containsObject:@"activate"], @"%d: %@", byApp, gCalls);
    }
    [gCalls removeAllObjects];
}

static void closed_once(void) {
    shownWindow();
    EHWindow *window = [[[gApp windowWithId:kWindow] retain] autorelease];
    for (int i = 0; i < 2; i++) [gApp closeWindow:window];
    EXPECT(@"close", @"app told window.closed {windowId: 5}", @"view 5 close, delegate set");
}

// spec: EHEngine.h viewWantsToClose: -- as the app's own window.close
static void page_wants_to_close(void) {
    NSArray *told = nil;
    for (int byPage = 0; byPage < 2; byPage++) {
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options()});
        shownWindow();
        [gCalls removeAllObjects];
        if (!byPage) {
            command(@"window.close", @{@"windowId": @(kWindow)});
            [gCalls removeObject:@"reply null"];
            turn();
            told = [[gCalls copy] autorelease];
            CHECK([told containsObject:@"close"] && [told containsObject:@"app told window.closed {windowId: 5}"], @"%@", told);
        } else {
            id<EHEngineViewDelegate> delegate = [view() delegate];
            BOOL hears = [delegate respondsToSelector:@selector(viewWantsToClose:)];
            CHECK(hears);
            if (hears) {
                @autoreleasepool { [[[(id)delegate retain] autorelease] viewWantsToClose:[[view() retain] autorelease]]; }
                turn();
                CHECK([gCalls isEqual:told], @"%@, not %@", gCalls, told);
                CHECK(![gApp windowWithId:kWindow]);
            }
        }
        [gCalls removeAllObjects];
    }
}

// spec: EHEngine.h askToUnloadWithCompletion: -- the page is told that it is left before the window closes, and first of all;
//       for destroy(), as in Electron, it isn't. The app hears no more of a window that it destroyed meanwhile.
static void close_lets_the_page_leave(void) {
    enum { COMMAND, PAGE, BUTTON, DESTROY, DESTROYED_MEANWHILE, WAYS };
    for (int way = 0; way < WAYS; way++) {
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options()});
        Shown *shown = shownWindow();
        EHWindow *window = [[shown->owner retain] autorelease];
        [gCalls removeAllObjects];
        BOOL now = YES;
        if (way == COMMAND || way == DESTROYED_MEANWHILE) command(@"window.close", @{@"windowId": @(kWindow)});
        else if (way == PAGE) [window viewWantsToClose:view()];
        else if (way == BUTTON) now = [window windowShouldClose:nil];
        else command(@"window.destroy", @{@"windowId": @(kWindow)});
        BOOL asks = way != DESTROY;
        CHECK([gCalls containsObject:@"view 5 askToUnload"] == asks, @"%d: %@", way, gCalls);
        CHECK(now == !(gLate && way == BUTTON), @"%d", way);
        if (gLate && asks) {
            CHECK([gApp windowWithId:kWindow] == window && ![gCalls containsObject:@"close"], @"%d: %@", way, gCalls);
            if (way == BUTTON) CHECK(![window windowShouldClose:nil], @"pressed again");
        }
        if (way == DESTROYED_MEANWHILE) command(@"window.destroy", @{@"windowId": @(kWindow)});
        turn();
        if (way == BUTTON && !gLate) [window windowWillClose:nil];   // as AppKit then does
        NSUInteger closed = 0, closing = 0;
        for (NSString *each in gCalls) {
            closed += [each isEqual:@"app told window.closed {windowId: 5}"];
            closing += [each isEqual:@"app told window.close {windowId: 5}"];
        }
        CHECK(closed == 1 && closing == (way == BUTTON), @"%d: %@", way, gCalls);
        CHECK(way == BUTTON && !gLate ? YES : ![gApp windowWithId:kWindow], @"%d", way);
        if (asks) CHECK([gCalls indexOfObject:@"view 5 askToUnload"] < [gCalls indexOfObject:@"app told window.closed {windowId: 5}"], @"%d: %@", way, gCalls);
        [gCalls removeAllObjects];
    }
}

// spec: EHEngine.h askToUnloadWithCompletion: -- NO: the window stays open, and can be closed later
static void page_may_keep_its_window(void) {
    enum { COMMAND, PAGE, BUTTON, WAYS };
    for (int way = 0; way < WAYS; way++) {
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options()});
        EHWindow *window = [[shownWindow()->owner retain] autorelease];
        for (int stays = 1; stays >= 0; stays--) {
            [(StandInView *)view() setStays:stays];
            [gCalls removeAllObjects];
            BOOL now = NO;
            if (way == COMMAND) command(@"window.close", @{@"windowId": @(kWindow)});
            else if (way == PAGE) [window viewWantsToClose:view()];
            else now = [window windowShouldClose:nil];
            turn();
            CHECK([gCalls containsObject:@"view 5 askToUnload"], @"%d %d: %@", way, stays, gCalls);
            CHECK(now == (way == BUTTON && !stays && !gLate), @"%d %d", way, stays);
            if (now) continue;   // AppKit closes it
            CHECK(([gApp windowWithId:kWindow] == window) == stays, @"%d %d", way, stays);
            CHECK([gCalls containsObject:@"app told window.closed {windowId: 5}"] == !stays && [gCalls containsObject:@"close"] == !stays, @"%d %d: %@", way, stays, gCalls);
        }
        [gCalls removeAllObjects];
    }
}

// spec: EHEngine.h noteFilePaths: -- before filesEntering: returns, as the drop can come in the same turn
static void files_entering(void) {
    [[view() delegate] view:view() filesEntering:@[@"/etc/hosts", @"/etc/services"]];
    EXPECT(@"view 5 noteFilePaths: [\"/etc/hosts\", \"/etc/services\"]");
}

static void dialog(NSString *kind, NSInteger clicked) {
    gClicked = clicked;
    [[view() delegate] view:view() runDialog:kind text:@"Sure?" decision:^(BOOL accepted) {
        if ([kind isEqual:@"confirm"]) [gCalls addObject:accepted ? @"accepted" : @"refused"];
    }];
}
static void confirm_answer(void) {
    dialog(@"confirm", NSAlertFirstButtonReturn);
    EXPECT(@"alert \"Sure?\" [\"OK\", \"Cancel\"]", @"accepted");
    dialog(@"confirm", NSAlertSecondButtonReturn);
    EXPECT(@"alert \"Sure?\" [\"OK\", \"Cancel\"]", @"refused");
    dialog(@"alert", NSAlertFirstButtonReturn);
    EXPECT(@"alert \"Sure?\" []");
}

static void open_requested(BOOL viaLink) {
    EHFrameRef *opener = [EHFrameRef frameWithViewId:kWindow documentId:@"d" frameId:nil isMainFrame:NO url:@"" origin:@""
                                               world:EHWorldPage attributed:NO];
    id child = [[view() delegate] view:view() openRequested:[EHOpenRequest requestWithURL:@"http://unit.invalid/new" frameName:nil
                                                                                 features:nil viaLink:viaLink opener:opener]];
    CHECK(!child, @"%@", child);
}
static void link_with_a_target(void) {
    open_requested(YES);
    EXPECT(@"browser http://unit.invalid/new");
}
static void window_open(void) {
    NSString *asked = @"app asked window.openRequest {url: \"http://unit.invalid/new\", windowId: 5} within 5 s";
    open_requested(NO);
    EXPECT(asked, @"browser http://unit.invalid/new");
    [gProcess setAnswer:^id(NSString *method, NSDictionary *payload) { return @{@"action": @"deny"}; }];
    open_requested(NO);
    EXPECT(asked);
}

static void response_to_decide(NSString *disposition, BOOL canShow) {
    NSHTTPURLResponse *response = [[[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"http://unit.invalid/file"]
        statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:@{@"Content-Disposition": disposition}] autorelease];
    [[view() delegate] view:view() decideResponse:response canShow:canShow decision:^(EHPolicy policy) {
        [gCalls addObject:policy == EHPolicyDownload ? @"download" : policy == EHPolicyAllow ? @"use" : @"cancel"];
    }];
}
static void attachment(void) {
    response_to_decide(@"Attachment; filename=x", YES);
    EXPECT(@"download");
    response_to_decide(@"inline", YES);
    EXPECT(@"use");
    response_to_decide(@"inline", NO);
    EXPECT(@"download");
}

// The app hears of the response even if it destroyed the window when asked about the headers, once, and as upstream told it
static void response_after_destroy(void) {
    NSDictionary *details = @{@"requestId": @"1", @"url": @"http://unit.invalid/a", @"statusCode": @200, @"responseHeaders": @{},
                              @"resourceType": @"mainFrame"};
    for (NSString *stage in @[@"headersReceived", @"responseStarted"])
        command(@"webRequest.setFilters", @{@"stage": stage, @"patterns": @[]});
    [gCalls removeAllObjects];
    NSString *said = @"{requestId: \"1\", resourceType: \"mainFrame\", responseHeaders: {}, stage: \"%@\", statusCode: 200, "
        "url: \"http://unit.invalid/a\", windowId: 5}";
    NSString *asked = [NSString stringWithFormat:@"app asked webRequest.dispatch %@ within 5 s",
        [NSString stringWithFormat:said, @"headersReceived"]];
    NSString *told = [@"app told webRequest.event " stringByAppendingFormat:said, @"responseStarted"];
    // 0: it does not destroy it. 1: it does. 2: it does, but the engine has said that the response started by then.
    for (int destroys = 0; destroys < 3; destroys++) {
        if (destroys == 2) command(@"window.create", @{@"windowId": @(kWindow), @"options": options()});
        [gCalls removeAllObjects];
        if (destroys) [gProcess setAnswer:^id(NSString *method, NSDictionary *payload) {
            if (destroys == 2) [[view() delegate] view:view() request:@"responseStarted" details:details];
            command(@"window.destroy", @{@"windowId": @(kWindow)});
            return nil;
        }];
        @autoreleasepool {
            // as an engine does: it holds the view and the delegate over each call, and sends a closed view's delegate no more
            StandInView *from = [[view() retain] autorelease];
            for (NSString *stage in @[@"headersReceived", @"responseStarted"])
                if (![from closed]) [[[[from delegate] retain] autorelease] view:from request:stage details:details];
        }
        if (destroys == 2) EXPECT(asked, told, @"view 5 close, delegate set", @"reply null");
        else if (destroys) EXPECT(asked, @"view 5 close, delegate set", @"reply null", told);
        else EXPECT(asked, told);
    }
    CHECK(![gApp windowWithId:kWindow]);
}

// spec: electron/runtime/host/EHWindow.m dealloc -- closing a page can still report a load that ends, and a window that is
//       being freed must not hear of it
static void released_without_teardown(void) {
    @autoreleasepool {
        [[[EHWindow alloc] initWithId:8 options:options() partition:nil mainProcess:gProcess engine:gEngine] release];
    }
    EXPECT(@"engine dataStoreForPartition: null", @"engine createView: 8", @"view 8 close, delegate nil");
}

// Writes down the loads' events with their numbers
@interface Loads : NSObject
@end
@implementation Loads
- (void)note:(NSString *)event of:(id<EHEngineView>)from url:(NSString *)url {
    [gCalls addObject:[NSString stringWithFormat:@"%@ %ld %@", event, (long)[from eventLoadNumber], url]];
}
- (void)viewDidStartLoading:(id<EHEngineView>)from { [self note:@"start" of:from url:@""]; }
- (void)view:(id<EHEngineView>)from didFinishLoadOfURL:(NSString *)url { [self note:@"finish" of:from url:url]; }
- (void)view:(id<EHEngineView>)from didNavigateInPageToURL:(NSString *)url { [self note:@"inPage" of:from url:url]; }
- (void)view:(id<EHEngineView>)from didFailLoadOfURL:(NSString *)url error:(NSError *)error {
    [self note:[NSString stringWithFormat:@"fail %ld", (long)[error code]] of:from url:url];
}
@end

static BOOL raises(void (^act)(void)) {
    @try { act(); } @catch (NSException *e) { return YES; }
    return NO;
}

// spec: EHEngine.h loadURL:number: -- the stand-in keeps what an engine promises of a load with a number
static void stand_in_ends_each_load(void) {
    id<EHEngineViewDelegate> before = [view() delegate];
    [view() setDelegate:(id<EHEngineViewDelegate>)[[[Loads alloc] init] autorelease]];
    [view() loadURL:@"a:1" number:1];
    [view() start:1];
    [view() finish:1 url:nil];
    [view() loadURL:@"a:1#x" number:2];
    [view() move:2 url:nil];
    EXPECT(@"view 5 loadURL: a:1 number: 1", @"start 1 ", @"finish 1 a:1", @"view 5 loadURL: a:1#x number: 2", @"inPage 2 a:1#x");
    [view() start:0];
    [view() finish:0 url:@"a:link"];
    EXPECT(@"start 0 ", @"finish 0 a:link");
    [view() loadURL:@"a:3" number:3];
    [view() fail:3 url:nil code:NSURLErrorCannotConnectToHost];
    EXPECT(@"view 5 loadURL: a:3 number: 3", @"fail -1004 3 a:3");
    // replaced before it starts, replaced after, stopped; and an address that isn't one. None ends inside a call.
    [view() loadURL:@"a:4" number:4];
    [view() loadURL:@"a:5" number:5];
    [view() start:5];
    [view() loadURL:@"a:6"];
    [view() loadURL:@"a:7" number:7];
    [view() stop];
    [view() loadURL:@"http://a b/" number:8];
    EXPECT(@"view 5 loadURL: a:4 number: 4", @"view 5 loadURL: a:5 number: 5", @"start 5 ", @"view 5 loadURL: a:6",
           @"view 5 loadURL: a:7 number: 7", @"view 5 stop", @"view 5 loadURL: http://a b/ number: 8");
    turn();
    EXPECT(@"fail -999 4 a:4", @"fail -999 5 a:5", @"fail -999 7 a:7", @"fail -1000 8 http://a b/");
    CHECK([view() eventLoadNumber] == 0);
    CHECK(raises(^{ [view() finish:4 url:nil]; }) && raises(^{ [view() start:1]; }) && raises(^{ [view() move:9 url:nil]; }));
    [view() loadURL:@"a:9" number:9];
    [view() loadURL:@"http://a b/" number:10];
    [view() close];
    turn();
    CHECK(raises(^{ [view() finish:9 url:nil]; }));
    [gCalls removeAllObjects];
    [view() setDelegate:before];
}

// spec: EHEngine.h eventLoadNumber -- the app's number goes to the engine, and comes back with that load's end; 0 for the page's
//       own loads. Its own moves in the page carry none, as they never have.
static void load_numbers(void) {
    command(@"window.loadURL", @{@"windowId": @(kWindow), @"url": @"a:1", @"loadId": @1});
    command(@"window.loadURL", @{@"windowId": @(kWindow), @"url": @"a:2", @"loadId": @2});
    EXPECT(@"view 5 loadURL: a:1 number: 1", @"reply null", @"view 5 loadURL: a:2 number: 2", @"reply null");
    turn();
    CHECK([gCalls count] == 1 && [gCalls[0] hasPrefix:@"app told window.didFailLoad {errorCode: -999, "]
          && [gCalls[0] hasSuffix:@"loadId: 1, url: \"a:1\", windowId: 5}"], @"%@", gCalls);
    [gCalls removeAllObjects];
    command(@"window.hide", @{@"windowId": @(kWindow)});   // so that the end of a load doesn't show it
    [gCalls removeAllObjects];
    [view() start:2];
    [view() start:0];
    [view() finish:0 url:@"a:link"];
    [view() finish:2 url:nil];
    EXPECT(@"app told window.didStartLoading {loadId: 2, windowId: 5}", @"app told window.didStartLoading {windowId: 5}",
           @"app told window.didFinishLoad {loadId: 0, url: \"a:link\", windowId: 5}",
           @"app told window.didFinishLoad {loadId: 2, url: \"a:2\", windowId: 5}");
    command(@"window.loadURL", @{@"windowId": @(kWindow), @"url": @"a:2#x", @"loadId": @3});
    [view() move:3 url:nil];
    [view() move:0 url:@"a:2#y"];
    EXPECT(@"view 5 loadURL: a:2#x number: 3", @"reply null",
           @"app told window.didNavigateInPage {loadId: 3, url: \"a:2#x\", windowId: 5}",
           @"app told window.didNavigateInPage {url: \"a:2#y\", windowId: 5}");
}

// EHWindow.m's view beside a page that is held still, which writes down each repaint
@interface EHFullFrameView : NSView
- (void)setDeclaredGround:(NSColor *)color;
@end
@interface Ground : EHFullFrameView
@end
@implementation Ground
- (void)setNeedsDisplay:(BOOL)needs { [gCalls addObject:@"repaint"]; [super setNeedsDisplay:needs]; }
@end
// What stands in for a window here, so that none is made
@interface Frame : NSObject
@property (retain) NSView *contentView;
@end
@implementation Frame
@synthesize contentView = _contentView;
- (void)dealloc { [_contentView release]; [super dealloc]; }
@end

static void ground_beside_a_held_page(void) {
    NSColor *declared = [NSColor redColor], *first = [NSColor greenColor], *second = [NSColor blueColor];
    Ground *ground = [[[Ground alloc] initWithFrame:NSMakeRect(0, 0, 300, 200)] autorelease];
    [ground setDeclaredGround:declared];
    [ground addSubview:[view() view]];
    Frame *frame = [[[Frame alloc] init] autorelease];
    [frame setContentView:[[[NSView alloc] initWithFrame:[ground frame]] autorelease]];
    [[frame contentView] addSubview:ground];
    EHWindow *window = [gApp windowWithId:kWindow];
    [window setValue:frame forKey:@"window"];
    [gCalls removeAllObjects];
    // What it paints now
    NSColor *(^painted)(void) = ^NSColor *{
        NSBitmapImageRep *image = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:1 pixelsHigh:1 bitsPerSample:8
            samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0] autorelease];
        [NSGraphicsContext saveGraphicsState];
        [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:image]];
        [ground drawRect:NSMakeRect(0, 0, 1, 1)];
        [NSGraphicsContext restoreGraphicsState];
        NSColor *pixel = [image colorAtX:0 y:0];
        return [pixel redComponent] > 0.9 ? declared : [pixel blueComponent] > 0.9 ? second : first;
    };
    void (^begin)(void) = ^{ [window windowWillStartLiveResize:nil]; }, (^end)(void) = ^{ [window windowDidEndLiveResize:nil]; };
    NSString *asked = @"view 5 edgeColor, frozen: 0";   // while the page still covers what is asked about

    [view() setEdgeColor:first];
    begin();
    CHECK([view() isFrozen]);
    CHECK(painted() == (gLate ? declared : first), @"%@", painted());
    EXPECT(asked);
    turn();
    CHECK(painted() == first, @"%@", painted());
    if (gLate) EXPECT(@"repaint"); else EXPECT();
    end();
    CHECK(![view() isFrozen] && painted() == declared, @"%@", painted());

    begin();
    end();
    turn();   // the answer comes after the resize has ended
    CHECK(painted() == declared, @"%@", painted());
    EXPECT(asked);

    begin();
    end();
    [view() setEdgeColor:second];
    begin();
    CHECK(painted() == (gLate ? declared : second), @"%@", painted());
    turn();   // the first resize's answer and the second's
    CHECK(painted() == second, @"%@", painted());
    if (gLate) EXPECT(asked, asked, @"repaint"); else EXPECT(asked, asked);
    end();

    [view() setEdgeColor:nil];
    begin();
    turn();
    CHECK(painted() == declared, @"%@", painted());
    EXPECT(asked);
    end();
    [window setValue:nil forKey:@"window"];
    [[view() view] removeFromSuperview];
}

#define CASE(name) {#name, name}
static const struct { const char *name; void (*run)(void); } kCases[] = {
    CASE(reload_ignoring_cache), CASE(force_reload_item), CASE(clear_history), CASE(go_to_index), CASE(reload_renderer),
    CASE(clear_auth_cache), CASE(will_redirect), CASE(did_navigate_in_page), CASE(will_navigate), CASE(preload_error),
    CASE(context_menu), CASE(confirm_answer), CASE(link_with_a_target), CASE(window_open), CASE(attachment),
    CASE(response_after_destroy), CASE(released_without_teardown), CASE(ground_beside_a_held_page),
    CASE(stand_in_ends_each_load), CASE(load_numbers), CASE(menu_roles), CASE(stays_closed_or_hidden), CASE(page_wants_to_close), CASE(close_lets_the_page_leave), CASE(page_may_keep_its_window), CASE(files_entering),
    CASE(forced_to_show), CASE(shown_once), CASE(closed_once),
    CASE(pause_and_resume), CASE(pause_twice), CASE(cancelled_while_pausing), CASE(paused_in_will_download), CASE(found_in_will_download),
    CASE(script_that_fails), CASE(commands_name_a_session), CASE(window_of_a_session), CASE(session_that_cannot_be_kept_apart), CASE(cookie_changes),
};

static void runCase(void (*run)(void)) {
    @autoreleasepool {
        gCalls = [NSMutableArray array];
        gEngine = [[[StandInEngine alloc] initWithCalls:gCalls] autorelease];
        [gEngine setLate:gLate];
        gProcess = [[[StandInMainProcess alloc] init] autorelease];
        [gProcess setCalls:gCalls];
        [gProcess setLate:gLate];
        gApp = [[EHApp alloc] init];
        [NSApp setDelegate:gApp];
        [gProcess setDelegate:gApp];
        [gApp setMainProcess:gProcess];
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options()});
        [gCalls removeAllObjects];
        run();
        turn();
        CHECK([gCalls count] == 0, @"afterwards: %@", gCalls);
        [gProcess setAnswer:nil];
        [NSApp setDelegate:nil];
        [gApp release];
        for (NSWindow *window in [NSApp windows]) CHECK(![window isVisible], @"%@", window);
    }
}

int main(int argc, char **argv) {
    if (argc != 2) { fprintf(stderr, "usage: host DIR\n"); return 2; }
    // platform: CFFIXED_USER_HOME moves NSHomeDirectory() on 10.9, and is read early; MallocScribble overwrites freed memory
    if (!getenv("HOST_HOME_SET")) {
        setenv("HOST_HOME_SET", "1", 1);
        setenv("CFFIXED_USER_HOME", argv[1], 1);
        setenv("MallocScribble", "1", 1);
        execv(argv[0], argv);
        perror("host: execv");
        return 2;
    }
    alarm(60);
    @autoreleasepool {
        [[NSApplication sharedApplication] setActivationPolicy:NSApplicationActivationPolicyProhibited];
        if (!standInFor([[[NSAlert alloc] init] autorelease], @selector(runModal), @selector(standIn_runModal))
            || !standInFor([NSWorkspace sharedWorkspace], @selector(openURL:), @selector(standIn_openURL:))
            || !standInFor(NSApp, @selector(activateIgnoringOtherApps:), @selector(standIn_activateIgnoringOtherApps:))
            || !standIn([EHWebKit1Engine class], @selector(engine), @selector(standIn_engine))) {
            fprintf(stderr, "host: a stand-in is not in place\n");
            return 2;
        }
        for (size_t i = 0; i < sizeof kCases / sizeof kCases[0]; i++) {
            gCase = kCases[i].name;
            int before = gFailures;
            for (int late = 0; late < 2; late++) {
                gLate = late;
                @try { runCase(kCases[i].run); }
                @catch (NSException *e) { CHECK(NO, @"%@", e); }
            }
            printf("host %s: %s\n", gCase, gFailures == before ? "ok" : "FAILED");
            fflush(stdout);
        }
    }
    return gFailures ? 1 : 0;
}
