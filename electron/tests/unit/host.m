// platform: 10.9 x86_64 -- the host's own EHApp and EHWindow, with stand-ins for the engine and the app's main process
// spec: electron/upstream/runtime/host -- each command must reach the engine, and each event the app, as they do there. What
//       is expected of the app's end was taken from that host, by running the same cases against it.
//
//   usage: host DIR       DIR  a scratch directory, which is also this program's home
//   Each case runs twice: with an engine that answers at once, and with one that answers a turn later. HOST_SHOW=1 also
//   prints what each recorded. Exit 0: every case passed, and nothing was shown on the screen.
#import <dlfcn.h>
#import <objc/runtime.h>
#import "EHEnvironment.h"
#import "EHApp.h"
#import "EHTestAcceptor.h"
#import "EHWindow.h"
#import "faults.h"
#import "outside.h"
#import "stand_in_engine.h"

enum { kWindow = 5 };
static const char *gCase;
static int gFailures;
static BOOL gLate;
static NSString *gHome;
#define CHECK(condition, ...) do { if (!(condition)) { \
    gFailures++; \
    printf("host %s%s: line %d: %s: %s\n", gCase, gLate ? ", late" : "", __LINE__, #condition, \
           [[NSString stringWithFormat:@"" __VA_ARGS__] UTF8String]); \
} } while (0)

#pragma mark - Nothing on the screen

static NSMutableArray *gCalls;   // everyone's
static NSInteger gClicked;

// Beside those of outside.h: what a dialog says, and what would open in the browser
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
static NSMutableArray *gOutside;       // spec: outside.h -- the calls that it noted

// spec: this machine may be someone's desktop -- a window that is asked to show itself takes no focus
// Nor does this program end when the host ends the app
@interface NSApplication (Host)
- (void)standIn_terminate:(id)sender;
- (void)standIn_activateIgnoringOtherApps:(BOOL)flag;
- (void)standIn_replyToApplicationShouldTerminate:(BOOL)quits;
@end
@implementation NSApplication (Host)
- (void)standIn_terminate:(id)sender { [gCalls addObject:@"terminate"]; }
- (void)standIn_activateIgnoringOtherApps:(BOOL)flag { [gCalls addObject:@"activate"]; }
- (void)standIn_replyToApplicationShouldTerminate:(BOOL)quits { [gCalls addObject:quits ? @"it quits" : @"it stays"]; }
@end
static NSAppleEventDescriptor *gEvent;     // that the system has sent, and is being handled
@interface NSAppleEventManager (Host)
- (NSAppleEventDescriptor *)standIn_currentAppleEvent;
@end
@implementation NSAppleEventManager (Host)
- (NSAppleEventDescriptor *)standIn_currentAppleEvent { return gEvent; }
@end

// What stands in for a window that would show itself. Closed, it tells its EHWindow so, as AppKit does.
@interface Shown : NSObject { @public EHWindow *owner; BOOL visible; }
@end
@implementation Shown
- (void)makeKeyAndOrderFront:(id)sender { visible = YES; [gCalls addObject:@"front"]; }
- (void)orderOut:(id)sender { visible = NO; [gCalls addObject:@"out"]; }
- (BOOL)isVisible { return visible; }
- (BOOL)isKeyWindow { return NO; }
- (BOOL)isMiniaturized { return NO; }
- (BOOL)isZoomed { return NO; }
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

#pragma mark - What may be created

// It writes down what it is asked, and gives what the test says. Its own words for a refusal must reach the app. As EHAcceptance
// does, it refuses `uncarried`, and an opener that isn't what it gave.
@interface StandInAccepted : NSObject <EHAccepted>
@property (copy) NSDictionary *preferences;
@end
@implementation StandInAccepted
@synthesize preferences = _preferences;
- (void)dealloc { [_preferences release]; [super dealloc]; }
@end
@interface StandInAcceptor : NSObject <EHAcceptor>
@property BOOL allowPartition;
@property (copy) NSDictionary *effective;            // nil: it refuses
@end
@implementation StandInAcceptor {
    id _last;       // only compared: what it accepted last, but for windows that a page opens
}
@synthesize effective = _effective;
- (void)dealloc { [_effective release]; [super dealloc]; }
- (id<EHAccepted>)acceptCreation:(NSDictionary *)creation error:(NSError **)error {
    NSMutableDictionary *shown = [NSMutableDictionary dictionaryWithDictionary:creation];
    NSMutableDictionary *left = [NSMutableDictionary dictionaryWithDictionary:creation[@"uncarried"] ?: @{}];
    BOOL itsOwn = YES;
    if ([shown[@"opener"] isKindOfClass:[NSDictionary class]]) {
        itsOwn = [creation[@"opener"][@"creation"] isKindOfClass:[StandInAccepted class]];
        for (NSDictionary *hook in [creation[@"opener"][@"hooks"] allValues]) [left addEntriesFromDictionary:hook[@"uncarried"] ?: @{}];
        NSMutableDictionary *opener = shown[@"opener"] = [[shown[@"opener"] mutableCopy] autorelease];
        opener[@"creation"] = opener[@"creation"] == _last ? @"the opener's" : @"not the opener's";
    }
    [gCalls addObject:[@"accept " stringByAppendingString:standInText(shown)]];
    if (!_effective || [left count] || !itsOwn) {
        NSString *why = [left count] ? [@"because of: " stringByAppendingString:standInText(left)] : @"because of: sandbox";
        *error = [NSError errorWithDomain:@"host" code:1 userInfo:@{NSLocalizedDescriptionKey: why}];
        return nil;
    }
    StandInAccepted *accepted = [[[StandInAccepted alloc] init] autorelease];
    [accepted setPreferences:_effective];
    if (![creation[@"kind"] isEqual:@"window-open"]) _last = accepted;
    return accepted;
}
- (void)creationWasMade:(StandInAccepted *)accepted { [gCalls addObject:[@"made " stringByAppendingString:standInText([accepted preferences])]]; }
// Each of the rest: the error is what it was asked, so that the app's words show which method it was.
- (BOOL)asked:(NSString *)what error:(NSError **)error {
    if (!_effective) *error = [NSError errorWithDomain:@"host" code:1 userInfo:@{NSLocalizedDescriptionKey: what}];
    [gCalls addObject:what];
    return _effective != nil;
}
#define ASKED(...) return [self asked:[NSString stringWithFormat:__VA_ARGS__] error:error]
- (BOOL)acceptUse:(NSString *)name item:(id)item error:(NSError **)error { ASKED(@"use %@ %@", name, item); }
- (BOOL)acceptSessionPreload:(NSString *)path type:(NSString *)type error:(NSError **)error { ASKED(@"session preload %@ %@", path, type); }
- (BOOL)acceptPartition:(NSString *)partition error:(NSError **)error { if (self.allowPartition) return YES; ASKED(@"partition %@", partition); }
- (BOOL)acceptSessionPathWithError:(NSError **)error { ASKED(@"path"); }
- (BOOL)acceptSwitch:(NSString *)name value:(NSString *)value error:(NSError **)error { ASKED(@"switch %@ %@", name, value); }
- (BOOL)acceptArgument:(NSString *)argument error:(NSError **)error { ASKED(@"argument %@", argument); }
- (void)preloadHasChanged:(NSString *)path { [gCalls addObject:[@"changed " stringByAppendingString:path]]; }
- (void)finishObservations { [gCalls addObject:@"finish"]; }
@end

// spec: electron/runtime/js/electron/creation.js -- of an app that gave CHANGES, over a window with no preferences
static NSDictionary *creation(NSDictionary *changes) {
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:@{@"kind": @"browser-window", @"explicit": @{},
        @"handlers": @{@"navigation": @NO, @"permission": @NO, @"window_open": @YES}, @"store": [NSNull null],
        @"preload": [NSNull null], @"uncarried": @{}}];
    [all addEntriesFromDictionary:changes];
    return all;
}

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

// As in Electron: nothing for a cookie that is set, and the engine's reason for one that isn't
static void cookie_set(void) {
    command(@"cookies.set", @{@"url": @"http://unit.invalid/", @"name": @"n"});
    turn();
    CHECK([[gCalls lastObject] isEqual:@"reply null"], @"%@", gCalls);
    [[gEngine store] setCookieError:@"no such cookie"];
    command(@"cookies.set", @{@"url": @"http://unit.invalid/", @"name": @"n"});
    turn();
    CHECK([[gCalls lastObject] isEqual:@"reply null error no such cookie"], @"%@", gCalls);
    [gCalls removeAllObjects];
}

// spec: electron/runtime/host/EHApp.m applyRole: -- each role's action, key and modifiers, as they have always been
// Defined in this program, so that calling it reaches nothing else
static BOOL isOurs(const void *function) {
    Dl_info its, ours;
    return dladdr(function, &its) && dladdr(isOurs, &ours) && its.dli_fbase == ours.dli_fbase;
}
static BOOL noted(NSString *what) {
    NSUInteger at = [gOutside indexOfObject:[@"outside " stringByAppendingString:what]];
    if (at != NSNotFound) [gOutside removeObjectAtIndex:at];
    return at != NSNotFound;
}
static NSInteger sheetWith(int buttons) {
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];
    for (int i = 0; i < buttons; i++) [alert addButtonWithTitle:@"x"];
    [alert beginSheetModalForWindow:nil modalDelegate:nil didEndSelector:NULL contextInfo:NULL];
    return [NSApp runModalForWindow:nil];
}
// spec: outside.h -- what stands in answers as the real one does. Each is asked whose it is first: the real one is never called
static void outside_answers(void) {
    BOOL ours = isOurs([NSAlert instanceMethodForSelector:@selector(beginSheetModalForWindow:modalDelegate:didEndSelector:contextInfo:)])
        && isOurs([NSApp methodForSelector:@selector(runModalForWindow:)]);
    CHECK(ours);
    if (ours) CHECK(sheetWith(1) == NSAlertFirstButtonReturn && sheetWith(2) == NSAlertSecondButtonReturn && sheetWith(3) == NSAlertSecondButtonReturn);
    // Not with a panel of the system's: making one makes a Documents in the home directory that can't be deleted
    ours = isOurs([NSApp methodForSelector:@selector(beginSheet:modalForWindow:modalDelegate:didEndSelector:contextInfo:)]);
    CHECK(ours);
    if (ours) {
        sheetWith(2);
        [NSApp beginSheet:nil modalForWindow:nil modalDelegate:nil didEndSelector:NULL contextInfo:NULL];
        CHECK([NSApp runModalForWindow:nil] == NSFileHandlingPanelCancelButton);
    }

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    ours = isOurs([defaults methodForSelector:@selector(setObject:forKey:)]) && isOurs([defaults methodForSelector:@selector(removeObjectForKey:)]);
    CHECK(ours);
    if (ours) {
        [defaults setBool:YES forKey:@"OutsideTest"];
        CHECK([defaults boolForKey:@"OutsideTest"] && noted(@"NSUserDefaults setObject:forKey: OutsideTest"), @"%@", gOutside);
        CHECK(![defaults persistentDomainForName:[[NSProcessInfo processInfo] processName]][@"OutsideTest"]);
        [defaults removeObjectForKey:@"OutsideTest"];
        CHECK(![defaults objectForKey:@"OutsideTest"] && noted(@"NSUserDefaults removeObjectForKey: OutsideTest"), @"%@", gOutside);
    }

    ours = isOurs(SecKeychainAddGenericPassword) && isOurs(SecKeychainFindGenericPassword);
    CHECK(ours);
    if (ours) {
        const char *account = gLate ? "late" : "early";
        UInt32 length = 0;
        void *data = NULL;
        CHECK(SecKeychainAddGenericPassword(NULL, 4, "test", (UInt32)strlen(account), account, 3, "one", NULL) == errSecSuccess);
        CHECK(SecKeychainAddGenericPassword(NULL, 4, "test", (UInt32)strlen(account), account, 3, "two", NULL) == errSecDuplicateItem);
        CHECK(SecKeychainFindGenericPassword(NULL, 4, "test", (UInt32)strlen(account), account, &length, &data, NULL) == errSecSuccess
              && length == 3 && memcmp(data, "one", 3) == 0);
        if (data) SecKeychainItemFreeContent(NULL, data);
    }

    // The host makes itself the default only with a bundle identifier, which no test program has: EHApp.m app.setAsDefaultProtocolClient
    ours = isOurs(LSSetDefaultHandlerForURLScheme);
    CHECK(ours);
    if (ours) CHECK(LSSetDefaultHandlerForURLScheme(CFSTR("recaulk-outside-test"), CFSTR("invalid.recaulk")) == noErr
                    && noted(@"LSSetDefaultHandlerForURLScheme"), @"%@", gOutside);

    for (NSString *name in @[@"NSTextView", @"NSTextField", @"WebView", @"WebHTMLView", @"WKWebView"]) {
        Class class = NSClassFromString(name);     // WKWebView: only where Aqua WebKit is
        CHECK(class || [name isEqual:@"WKWebView"], @"%@", name);
        if (class) CHECK(isOurs([class instanceMethodForSelector:@selector(startSpeaking:)]), @"%@", name);
    }

    // A view's PDF is a print operation too, and one that reaches nobody's printer
    NSView *view = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 9, 9)] autorelease];
    NSPrintOperation *prints = [NSPrintOperation printOperationWithView:view];
    ours = isOurs([prints methodForSelector:@selector(runOperation)]);
    CHECK(ours && ![prints isCopyingOperation]);
    if (ours) CHECK(![prints runOperation] && noted(@"NSConcretePrintOperation runOperation"), @"%@", gOutside);
    CHECK([[view dataWithPDFInsideRect:[view bounds]] length] > 0 && !noted(@"NSConcretePrintOperation runOperation"), @"%@", gOutside);

    ours = isOurs([[NSStatusBar systemStatusBar] methodForSelector:@selector(statusItemWithLength:)])
        && isOurs([[NSStatusBar systemStatusBar] methodForSelector:@selector(removeStatusItem:)]);
    CHECK(ours);
    if (!ours) return;
    [gCalls removeAllObjects];
    command(@"tray.create", @{@"trayId": @1, @"tooltip": @"a"});
    command(@"tray.setTitle", @{@"trayId": @1, @"title": @"b"});
    command(@"tray.setContextMenu", @{@"trayId": @1, @"template": @[@{@"label": @"c"}]});
    NSStatusItem *item = [gApp valueForKey:@"_trays"][@1];
    CHECK([[item toolTip] isEqual:@"a"] && [[item title] isEqual:@"b"] && [[item menu] numberOfItems] == 1, @"%@", item);
    [item retain];
    command(@"tray.destroy", @{@"trayId": @1});
    CHECK(noted(@"NSSystemStatusBar statusItemWithLength:") && noted(@"NSSystemStatusBar removeStatusItem:"), @"%@", gOutside);
    CHECK([[gApp valueForKey:@"_trays"] count] == 0);
    [item release];
    EXPECT(@"reply null", @"reply null", @"reply null", @"reply null");
}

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

// spec: electron/runtime/host/EHEngine.h downloadRequest: -- an engine that makes none, as WKWebView's until it has its downloads, is
//       an error for the app, which goes on
static void no_download(void) {
    StandInStore *store = [gEngine store];
    [store setMakesNoDownload:YES];
    command(@"download.start", @{@"url": @"http://unit.invalid/file"});
    RECORDED(@"engine dataStoreForPartition: null; store downloadRequest: http://unit.invalid/file; "
        "reply null error \"http://unit.invalid/file\" can't be downloaded here");
    [gApp engine:gEngine startedDownload:nil inView:view()];
    RECORDED(@"");

    // One that was paused stays so
    [store setMakesNoDownload:NO];
    startedDownload();
    command(@"download.pause", @{@"downloadId": @1});
    turn();
    [store setMakesNoDownload:YES];
    [gCalls removeAllObjects];
    command(@"download.resume", @{@"downloadId": @1});
    CHECK([[gCalls lastObject] isEqual:@"reply {resumed: false}"], @"%@", gCalls);
    [store setMakesNoDownload:NO];
    [gCalls removeAllObjects];
    command(@"download.resume", @{@"downloadId": @1});
    CHECK([[gCalls lastObject] isEqual:@"reply {resumed: true}"], @"%@", gCalls);

    // One that was paused before it had a file, by an engine that kept nothing of it, begins again: the app says where it goes
    StandInDownload *download = [store lastDownload];
    [download setResumeData:nil];
    command(@"download.pause", @{@"downloadId": @1});
    turn();
    [gCalls removeAllObjects];
    command(@"download.resume", @{@"downloadId": @1});
    CHECK([[gCalls lastObject] isEqual:@"reply {resumed: true}"], @"%@", gCalls);
    [gProcess setAnswer:^id(NSString *method, NSDictionary *payload) { return @{@"savePath": @"/there/new"}; }];
    __block NSString *path = nil;
    download = [store lastDownload];
    [[download delegate] download:download decideDestinationForName:@"new" decision:^(NSString *given, BOOL overwrite) { path = [given copy]; }];
    CHECK([path isEqual:@"/there/new"], @"%@", path);

    // And an engine that knows no address of it
    [gCalls removeAllObjects];
    StandInDownload *nameless = [[[StandInDownload alloc] initWithURL:nil calls:gCalls] autorelease];
    [gApp engine:gEngine startedDownload:nameless inView:view()];
    [[nameless delegate] downloadDidBegin:nameless];
    CHECK([[gCalls lastObject] rangeOfString:@"url: \"\""].length, @"%@", gCalls);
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
    command(@"window.create", @{@"windowId": @6, @"options": options(), @"creation": creation(@{@"store": @"persist:a"})});
    EXPECT(@"engine dataStoreForPartition: \"persist:a\"", @"engine createView: 6",
           @"reply {partition: \"persist:a\", state: {isFocused: false, isFullScreen: false, isMaximized: false, isMinimized: false, isVisible: false}, windowId: 6}");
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

    // Also if the engine kept nothing to resume by, and the rest is asked for
    command(@"download.setSavePath", @{@"downloadId": @1, @"path": @"/there/file"});
    download = [[gEngine storeOf:@"persist:a"] lastDownload];
    [download setResumeData:nil];
    [[download delegate] download:download didReceiveResponse:[[[NSHTTPURLResponse alloc] initWithURL:
        [NSURL URLWithString:@"http://unit.invalid/file"] statusCode:200 HTTPVersion:@"HTTP/1.1"
        headerFields:@{@"Accept-Ranges": @"bytes", @"ETag": @"x"}] autorelease]];
    command(@"download.pause", @{@"downloadId": @1});
    turn();
    [gCalls removeAllObjects];
    command(@"download.resume", @{@"downloadId": @1});
    turn();
    CHECK(named(@"store persist:a downloadRequest:") && !named(@"store download"), @"%@", gCalls);
    [gCalls removeAllObjects];
}

// spec: EHEngine.h dataStoreForPartition: -- "nil if it can't be kept apart, and then the window must be refused"
static void session_that_cannot_be_kept_apart(void) {
    [gEngine setKeepsApart:YES];
    [gEngine setRefused:@"persist:no"];
    command(@"app.accept", @{@"what": @"partition", @"name": @"persist:no"});
    CHECK([[gCalls lastObject] hasPrefix:@"reply {refused: "] && [[gCalls lastObject] rangeOfString:@"persist:no"].length, @"%@", gCalls);
    [gCalls removeAllObjects];
    StandInView *before = view();
    command(@"window.create", @{@"windowId": @6, @"options": options(), @"creation": creation(@{@"store": @"persist:no"})});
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

// spec: EHEngine.h documentId -- the app tells the page that is there from one that has gone by this alone
static void did_navigate(void) {
    [[view() delegate] view:view() didCommitURL:@"http://unit.invalid/?q=a|b"];
    EXPECT(@"app told window.didNavigate {url: \"http://unit.invalid/?q=a|b\", windowId: 5}");
    [view() setShownDocument:@"d1"];
    [[view() delegate] view:view() didCommitURL:@"http://unit.invalid/"];
    [view() setShownDocument:nil];
    EXPECT(@"app told window.didNavigate {documentId: \"d1\", url: \"http://unit.invalid/\", windowId: 5}");
}

static void answers(NSString *url, NSInteger status) {
    NSHTTPURLResponse *response = [[[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:url] statusCode:status HTTPVersion:@"HTTP/1.1"
        headerFields:@{}] autorelease];
    [[view() delegate] view:view() decideResponse:response canShow:YES decision:^(EHPolicy policy) {}];
}
// The page's own answer, which a frame's can come after: only an address tells them apart
static void did_navigate_with_a_status(void) {
    answers(@"http://unit.invalid/gone", 404);
    answers(@"http://unit.invalid/frame", 200);
    [[view() delegate] view:view() didCommitURL:@"http://unit.invalid/gone#part"];
    EXPECT(@"app told window.didNavigate {status: 404, url: \"http://unit.invalid/gone#part\", windowId: 5}");
    [[view() delegate] view:view() didCommitURL:@"http://unit.invalid/gone"];         // from the page cache, say: nobody answered
    EXPECT(@"app told window.didNavigate {url: \"http://unit.invalid/gone\", windowId: 5}");
}

// spec: EHEngine.h viewDOMDidLoad: -- of the document that is shown, so it needs no more
static void dom_ready(void) {
    CHECK([[view() delegate] respondsToSelector:@selector(viewDOMDidLoad:)]);
    [[view() delegate] viewDOMDidLoad:view()];
    EXPECT(@"app told window.domReady {windowId: 5}");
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
    command(@"window.create", @{@"windowId": @6, @"options": options(), @"creation": creation(@{@"preload": @"/nonexistent/preload.js"})});
    EXPECT(@"engine dataStoreForPartition: null", @"engine createView: 6",
           @"app told window.preloadError {error: \"the preload script could not be read\", preloadPath: \"/nonexistent/preload.js\"}",
           @"reply {partition: \"\", state: {isFocused: false, isFullScreen: false, isMaximized: false, isMinimized: false, isVisible: false}, windowId: 6}");
}

// The payload is gHome/app; a file that the app names is written there, and what stands for it in a creation is app/NAME
static NSString *payloadFile(NSString *name, NSString *text) {
    NSString *file = [[gHome stringByAppendingPathComponent:@"app"] stringByAppendingPathComponent:name];
    [[NSFileManager defaultManager] createDirectoryAtPath:[file stringByDeletingLastPathComponent] withIntermediateDirectories:YES
                                               attributes:nil error:NULL];
    CHECK([text writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"%@", file);
    return file;
}
static NSString *preloadOf(StandInView *of) { return [[[of preloadScripts] valueForKey:@"source"] componentsJoinedByString:@"|"]; }
static NSString *const kHandlers = @"handlers: {navigation: false, permission: false, window_open: true}";

// spec: electron/runtime/host/EHAcceptor.h -- the page gets what the acceptance gave, whatever the app did
static void window_as_accepted(void) {
    StandInAcceptor *acceptor = [[[StandInAcceptor alloc] init] autorelease];
    [gApp setAcceptor:acceptor];
    [gApp setResourcePath:gHome];
    [gEngine setKeepsApart:YES];
    payloadFile(@"accepted.js", @"/* the accepted one */");
    NSDictionary *effective = @{@"partition": @"one", @"preload": @"app/accepted.js", @"sandbox": @YES, @"nodeIntegration": [NSNull null]};
    [acceptor setEffective:effective];
    NSMutableDictionary *with = [NSMutableDictionary dictionaryWithDictionary:options()];
    with[@"webPreferences"] = @{@"sandbox": @NO, @"partition": @"two", @"preload": @"/etc/hosts"};
    command(@"window.create", @{@"windowId": @6, @"options": with, @"creation": creation(@{@"kind": @"browser-view", @"store": @"two",
        @"explicit": @{@"sandbox": @NO}, @"preload": payloadFile(@"asked.js", @"/* the one asked for */")})});
    NSString *made = [@"made " stringByAppendingString:standInText(effective)];
    NSString *asked = [NSString stringWithFormat:@"accept {decided: [], explicit: {sandbox: false}, %@, kind: \"browser-view\", "
        "opener: null, preload: \"app/asked.js\", store: \"two\"}", kHandlers];
    EXPECT(asked, @"engine dataStoreForPartition: \"one\"", @"engine createView: 6", made,
           @"reply {partition: \"one\", state: {isFocused: false, isFullScreen: false, isMaximized: false, isMinimized: false, isVisible: false}, windowId: 6}");
    CHECK([[view() webPreferences] isEqual:effective], @"%@", [view() webPreferences]);
    CHECK([view() dataStore] == [gEngine storeOf:@"one"]);
    CHECK([preloadOf(view()) rangeOfString:@"the accepted one"].length && ![preloadOf(view()) rangeOfString:@"asked for"].length, @"%@", preloadOf(view()));
}

// Its error is the app's; and none of it exists: no view, no window, no entry.
static void window_not_accepted(void) {
    StandInAcceptor *acceptor = [[[StandInAcceptor alloc] init] autorelease];
    [gApp setAcceptor:acceptor];
    StandInView *before = view();
    NSDictionary *whole = @{@"windowId": @6, @"options": options(), @"creation": creation(@{})};
    command(@"window.create", whole);
    EXPECT([NSString stringWithFormat:@"accept {decided: [], explicit: {}, %@, kind: \"browser-window\", opener: null, preload: null, store: null}", kHandlers],
           @"reply {refused: \"because of: sandbox\"}");
    [acceptor setEffective:@{@"partition": [NSNull null]}];      // its session could not be read
    command(@"window.create", whole);
    CHECK([[gCalls lastObject] hasPrefix:@"reply {refused: "], @"%@", gCalls);
    // What the host can't read, or has nobody to ask about, it refuses itself
    [acceptor setEffective:@{@"partition": @""}];
    for (id bad in @[[NSNull null], @"x", creation(@{@"kind": @"window-open"}), creation(@{@"kind": @7}), creation(@{@"explicit": @[]})]) {
        [gCalls removeAllObjects];
        command(@"window.create", @{@"windowId": @6, @"options": options(), @"creation": bad});
        CHECK([gCalls count] == 1 && [[gCalls lastObject] hasPrefix:@"reply {refused: "], @"%@: %@", bad, gCalls);
    }
    [gApp setAcceptor:nil];
    [gCalls removeAllObjects];
    command(@"window.create", whole);
    EXPECT(@"reply {refused: \"Nothing can be created now\"}");
    CHECK(view() == before && ![gApp windowWithId:6]);
}

// spec: electron/runtime/host/EHAcceptor.h -- of a switch or argument: "NO: the host ends the app, after finishObservations"
static void uses(void) {
    StandInAcceptor *acceptor = [[[StandInAcceptor alloc] init] autorelease];
    NSArray *each = @[@[@{@"what": @"partition", @"name": @"persist:a"}, @"partition persist:a"], @[@{@"what": @"path"}, @"path"],
        @[@{@"what": @"use", @"name": @"scheme_privileges", @"item": @"none"}, @"use scheme_privileges none"],
        @[@{@"what": @"use", @"name": @"enable_sandbox"}, @"use enable_sandbox (null)"],
        @[@{@"what": @"sessionPreload", @"path": @"/p.js", @"type": @"frame"}, @"session preload /p.js frame"],
        @[@{@"what": @"switch", @"name": @"a", @"value": @""}, @"switch a "], @[@{@"what": @"switch", @"name": @"a"}, @"switch a (null)"],
        @[@{@"what": @"argument", @"value": @"--b"}, @"argument --b"]];
    for (int accepts = 1; accepts >= 0; accepts--) {
        [acceptor setEffective:accepts ? @{} : nil];
        [gApp setAcceptor:acceptor];
        for (NSArray *one in each) {
            if (!accepts && ([one[1] hasPrefix:@"switch"] || [one[1] hasPrefix:@"argument"])) continue;      // refused_for_good
            command(@"app.accept", one[0]);
            if (accepts && [one[0][@"what"] isEqual:@"partition"])
                EXPECT(one[1], @"engine dataStoreForPartition: \"persist:a\"", @"reply {}");
            else EXPECT(one[1], accepts ? @"reply {}" : [NSString stringWithFormat:@"reply {refused: \"%@\"}", one[1]]);
        }
    }
    command(@"app.accept", @{@"what": @"another"});
    EXPECT(@"reply {refused: \"Nothing can be used now\"}");
    [gApp setAcceptor:nil];
    command(@"app.accept", @{@"what": @"partition", @"name": @"a"});
    EXPECT(@"reply {refused: \"Nothing can be used now\"}");
}

// The host ends the app itself, once, and accepts nothing from the refusal on, whatever the app does: its process may have ended by
// then, or it may go on.
static void open_requested(BOOL viaLink);
static void refused_for_good(NSDictionary *use, NSString *asked, NSString *why, BOOL accepts) {
    for (int exits = 0; exits < 2; exits++) {
        EHApp *before = gApp;
        gApp = [[[EHApp alloc] initWithEngine:gEngine] autorelease];
        [NSApp setDelegate:gApp];
        [gProcess setDelegate:gApp];
        [gApp setMainProcess:gProcess];
        StandInAcceptor *acceptor = [[[StandInAcceptor alloc] init] autorelease];
        [acceptor setEffective:@{@"partition": @""}];
        [gApp setAcceptor:acceptor];
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options(), @"creation": creation(@{})});
        [gCalls removeAllObjects];
        if (!accepts) [acceptor setEffective:nil];
        command(@"app.accept", use);
        [acceptor setEffective:@{@"partition": @""}];        // it would accept what comes now
        NSString *reply = [NSString stringWithFormat:@"reply {refused: \"%@\"}", why];
        command(@"window.create", @{@"windowId": @6, @"options": options(), @"creation": creation(@{})});
        command(@"process.accept", @{@"creation": creation(@{@"kind": @"utility-process"})});
        command(@"app.accept", @{@"what": @"partition", @"name": @"a"});
        command(@"app.accept", use);
        if (asked) EXPECT(asked, @"finish", reply, reply, reply, reply, reply);
        else EXPECT(@"finish", reply, reply, reply, reply, reply);
        CHECK(![gApp windowWithId:6]);
        [gProcess setAnswer:^id(NSString *method, NSDictionary *payload) { return @{@"action": @"allow", @"hooks": @{}}; }];
        open_requested(NO);                                  // nor may a page that is there open one
        [gProcess setAnswer:nil];
        EXPECT(@"app asked window.openRequest {features: {}, frameName: \"\", url: \"http://unit.invalid/new\", viaLink: false, windowId: 5} within 5 s");
        if (exits) [gApp mainProcess:gProcess didExitWithStatus:1];
        else command(@"app.quit", @{});
        if (exits) EXPECT(); else EXPECT(@"reply null");
        // spec: electron/runtime/host/EHApp.m endBecause: -- a dialog that is open doesn't hold it up
        if (exits) for (int i = 0; i < 2; i++) CFRunLoopRunInMode((CFStringRef)NSModalPanelRunLoopMode, 0.01, false);
        else { turn(); turn(); }
        EXPECT(@"app stop", @"alert \"This app can’t go on.\" []", @"terminate");
        CHECK([gApp applicationShouldTerminate:NSApp] == NSTerminateNow);
        EXPECT();                                            // no before-quit, as after process.exit
        [gApp applicationWillTerminate:nil];
        EXPECT(@"finish");
        command(@"window.create", @{@"windowId": @6, @"options": options(), @"creation": creation(@{})});
        EXPECT(reply);
        command(@"window.destroy", @{@"windowId": @(kWindow)});
        [gCalls removeAllObjects];
        gApp = before;
        [NSApp setDelegate:gApp];
        [gProcess setDelegate:gApp];
    }
}
static void refused_switch(void) {
    refused_for_good(@{@"what": @"switch", @"name": @"a", @"value": @""}, @"switch a ", @"switch a ", NO);
    refused_for_good(@{@"what": @"argument", @"value": @"--b"}, @"argument --b", @"argument --b", NO);
    // Not as if the app had given no value, by which another switch may be accepted
    refused_for_good(@{@"what": @"switch", @"name": @"a", @"uncarried": @{@"value": @"cut"}}, nil,
                     @"This switch isn't available in this converted app because of: value, which is cut", YES);
}

// spec: electron/runtime/host/EHApp.h willStart -- asked once, before any of the app's code, and told of a snapshot only what Node says
static void may_start(void) {
    for (id said in @[@YES, @NO, [NSNull null], @"true", @7]) {
        __block int asked = 0;
        __block BOOL told = NO;
        [gApp setWillStart:^NSString *(BOOL snapshot) { asked++; told = snapshot; return nil; }];
        command(@"app.start", @{@"snapshot": said});
        EXPECT(@"reply {}");
        CHECK(asked == 1 && told == [said isEqual:@YES], @"%@: %d", said, told);
        CHECK(![gApp willStart]);
    }
    __block BOOL told = YES;
    [gApp setWillStart:^NSString *(BOOL snapshot) { told = snapshot; return nil; }];
    command(@"app.start", @{});
    EXPECT(@"reply {}");
    CHECK(!told);
}

// Each ends the app, and says why: the host refuses, nobody expected it, or the process is gone without having asked
static void may_not_start(void) {
    [gApp setAcceptor:nil];
    for (int way = 0; way < 3; way++) {
        EHApp *before = gApp;
        gApp = [[[EHApp alloc] initWithEngine:gEngine] autorelease];
        [NSApp setDelegate:gApp];
        [gProcess setDelegate:gApp];
        [gApp setMainProcess:gProcess];
        NSString *why = @[@"it's not to", @"The host didn't expect the app to start.", @"Its Node ended before the app began."][way];
        if (way != 1) [gApp setWillStart:^NSString *(BOOL snapshot) { return why; }];
        command(@"window.create", @{@"windowId": @6, @"options": options(), @"creation": creation(@{})});
        EXPECT(@"reply {refused: \"Nothing can be created now\"}");
        if (way == 2) [gApp mainProcess:gProcess didExitWithStatus:0];
        else command(@"app.start", @{@"snapshot": @YES});
        NSString *reply = [NSString stringWithFormat:@"reply {refused: \"%@\"}", why];
        if (way == 2) EXPECT(); else EXPECT(reply);
        if (way < 2) command(@"app.start", @{});
        if (way < 2) EXPECT(reply);
        turn();
        turn();
        EXPECT(@"app stop", @"alert \"This app can’t go on.\" []", @"terminate");
        [NSApp setDelegate:before];
        [gProcess setDelegate:before];
        gApp = before;
    }
}

// spec: electron/runtime/host/EHApp.h preloadForm -- without it, an engine gets each script by itself, as the app wrote it
static void preload_form(void) {
    [gEngine setKeepsApart:YES];
    [gApp setResourcePath:gHome];
    NSString *session = payloadFile(@"form1.js", @"/* one */"), *own = payloadFile(@"form2.js", @"/* two */");
    command(@"session.setPreloads", @{@"partition": @"persist:a", @"scripts": @[@{@"path": session}]});
    NSDictionary *with = creation(@{@"store": @"persist:a", @"preload": own});
    command(@"window.create", @{@"windowId": @6, @"options": options(), @"creation": with});
    CHECK([[[view() preloadScripts] valueForKey:@"source"] isEqual:(@[@"/* one */", @"/* two */"])], @"%@", preloadOf(view()));
    for (EHPreloadScript *each in [view() preloadScripts]) CHECK([each world] == EHWorldPreload);
    [gApp setRendererRuntimeSource:@"/* first */"];
    [gApp setPreloadForm:^(NSString *script) { return [NSString stringWithFormat:@"<%@>", script]; }];
    command(@"window.create", @{@"windowId": @7, @"options": options(), @"creation": with});
    CHECK([preloadOf(view()) isEqual:@"/* first */|</* one */>|</* two */>"], @"%@", preloadOf(view()));
    command(@"window.create", @{@"windowId": @8, @"options": options(), @"creation": creation(@{})});
    CHECK([preloadOf(view()) isEqual:@"/* first */"], @"%@", preloadOf(view()));
    [gCalls removeAllObjects];
}

// spec: Electron's session.setPreloads -- the scripts of a session run in each page of it, before the window's own
static void session_preloads(void) {
    [gEngine setKeepsApart:YES];
    [gApp setResourcePath:gHome];
    [gApp setRendererRuntimeSource:@"/*0*/"];
    NSArray *paths = @[payloadFile(@"s1.js", @"/*1*/"), payloadFile(@"s2.js", @"/*2*/")];
    NSDictionary *with = creation(@{@"store": @"persist:a", @"preload": payloadFile(@"own.js", @"/*3*/")});
    NSString *(^order)(NSInteger) = ^(NSInteger windowId) {
        NSString *source = preloadOf((StandInView *)[[gApp windowWithId:windowId] page]);
        NSMutableString *found = [NSMutableString string];
        [[NSRegularExpression regularExpressionWithPattern:@"/\\*([0-9])\\*/" options:0 error:NULL] enumerateMatchesInString:source ?: @"" options:0
            range:NSMakeRange(0, [source length]) usingBlock:^(NSTextCheckingResult *match, NSMatchingFlags flags, BOOL *stop) {
                [found appendString:[source substringWithRange:[match rangeAtIndex:1]]];
            }];
        return (NSString *)found;
    };
    command(@"window.create", @{@"windowId": @6, @"options": options(), @"creation": with});
    CHECK([order(6) isEqual:@"03"], @"%@", order(6));
    command(@"session.setPreloads", @{@"partition": @"persist:a", @"scripts": @[@{@"path": paths[0]}, @{@"path": paths[1], @"type": @"frame"}]});
    CHECK([order(6) isEqual:@"0123"], @"%@", order(6));
    command(@"window.create", @{@"windowId": @8, @"options": options(), @"creation": with});
    CHECK([order(8) isEqual:@"0123"], @"%@", order(8));
    command(@"window.create", @{@"windowId": @9, @"options": options(), @"creation": creation(@{})});
    CHECK([order(9) isEqual:@"0"], @"%@", order(9));      // of another session
    command(@"session.setPreloads", @{@"partition": @"persist:a", @"scripts": @[@{@"path": paths[1]}]});
    CHECK([order(8) isEqual:@"023"], @"%@", order(8));
    [gCalls removeAllObjects];
    command(@"session.setPreloads", @{@"scripts": @[@{@"path": @"/nonexistent/s.js"}]});
    CHECK(named(@"app told window.preloadError") && [order(9) isEqual:@"0"], @"%@", gCalls);
    // Asked again, as it was given, before each read; one that is refused then isn't read
    StandInAcceptor *acceptor = [[[StandInAcceptor alloc] init] autorelease];
    [gApp setAcceptor:acceptor];
    [gCalls removeAllObjects];
    command(@"cookies.get", @{@"partition": @"persist:a"});
    CHECK(named(@"partition persist:a") && !named(@"engine dataStoreForPartition:") && !named(@"store persist:a "), @"%@", gCalls);
    [gCalls removeAllObjects];
    acceptor.allowPartition = YES;   // refuse only the preload
    command(@"session.setPreloads", @{@"partition": @"persist:a", @"scripts": @[@{@"path": paths[1], @"type": @"frame"}]});
    NSString *again = [NSString stringWithFormat:@"session preload %@ frame", paths[1]];
    CHECK([[NSCountedSet setWithArray:gCalls] countForObject:again] == 2, @"%@", gCalls);
    CHECK([order(6) isEqual:@"03"] && [order(8) isEqual:@"03"], @"%@ %@", order(6), order(8));
    [gCalls removeAllObjects];
    command(@"session.setPreloads", @{@"scripts": @[]});       // nothing to the windows of another session
    EXPECT(@"reply null");
}

// spec: electron/content/grammar.md, the kinds of creation -- the app starts it itself, once it may
static void utility_process(void) {
    StandInAcceptor *acceptor = [[[StandInAcceptor alloc] init] autorelease];
    [gApp setAcceptor:acceptor];
    NSDictionary *payload = @{@"creation": creation(@{@"kind": @"utility-process"})};
    NSString *asked = [NSString stringWithFormat:@"accept {decided: [], explicit: {}, %@, kind: \"utility-process\", opener: null, preload: null, store: null}", kHandlers];
    command(@"process.accept", payload);
    EXPECT(asked, @"reply {refused: \"because of: sandbox\"}");
    for (int number = 1; number <= 3; number++) {
        [acceptor setEffective:@{@"partition": [@(number) stringValue]}];
        command(@"process.accept", @{@"processId": @(number), @"creation": payload[@"creation"]});
        EXPECT(asked, @"reply {}");
    }
    CHECK([[gApp valueForKey:@"processes"] count] == 3);
    for (id number in @[@1, @1, @4]) command(@"process.made", @{@"processId": number});     // one line for each that started
    EXPECT(@"made {partition: \"1\"}", @"reply null", @"reply null", @"reply null");
    command(@"process.notMade", @{@"processId": @2});
    command(@"process.made", @{@"processId": @2});
    EXPECT(@"reply null", @"reply null");
    CHECK([[[gApp valueForKey:@"processes"] allKeys] isEqual:@[@3]], @"%@", [gApp valueForKey:@"processes"]);
    command(@"process.accept", @{@"creation": creation(@{})});
    command(@"window.create", @{@"windowId": @6, @"options": options(), @"creation": payload[@"creation"]});
    for (NSString *call in gCalls) CHECK([call hasPrefix:@"reply {refused: "], @"%@", call);
    [gCalls removeAllObjects];
}

// spec: electron/runtime/js/electron/creation.js uncarried -- left out, it would be as if the app had not given it
static void value_that_cannot_be_carried(void) {
    NSDictionary *payload = @{@"windowId": @6, @"options": options(), @"creation": creation(@{@"uncarried": @{@"sandbox": @"a Date",
        @"b": @"a function"}})};
    StandInAcceptor *acceptor = [[[StandInAcceptor alloc] init] autorelease];
    [acceptor setEffective:@{@"partition": @""}];
    id<EHAcceptor> lenient = [gApp acceptor];
    [gApp setAcceptor:acceptor];
    command(@"window.create", payload);
    NSString *left = @"uncarried: {b: \"a function\", sandbox: \"a Date\"}";
    EXPECT(([NSString stringWithFormat:@"accept {decided: [], explicit: {}, %@, kind: \"browser-window\", opener: null, preload: null, "
               "store: null, %@}", kHandlers, left]),
           @"reply {refused: \"because of: {b: \"a function\", sandbox: \"a Date\"}\"}");
    [gApp setAcceptor:lenient];
    command(@"window.create", payload);
    EXPECT(@"engine dataStoreForPartition: null", @"engine createView: 6",
           @"reply {partition: \"\", state: {isFocused: false, isFullScreen: false, isMaximized: false, isMinimized: false, isVisible: false}, windowId: 6}");
    // Never the default session in place of the one that the app gave
    command(@"window.create", @{@"windowId": @8, @"options": options(), @"creation": creation(@{@"uncarried": @{@"partition": @"a Date"}})});
    EXPECT(@"reply {refused: \"The test host can't leave this out: partition\"}");
}

// spec: electron/runtime/content/EHAccept.h -- what a creation has for each preload that an app can name
static void preload_in_the_payload(void) {
    StandInAcceptor *acceptor = [[[StandInAcceptor alloc] init] autorelease];
    [gApp setAcceptor:acceptor];
    [gApp setResourcePath:gHome];
    NSString *inside = payloadFile(@"sub/p.js", @""), *outside = [gHome stringByAppendingPathComponent:@"outside.js"];
    CHECK([@"" writeToFile:outside atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    NSArray *each = @[@[inside, @"\"app/sub/p.js\""], @[[gHome stringByAppendingPathComponent:@"app/sub/../sub/p.js"], @"\"app/sub/p.js\""],
        @[outside, @"false"], @[[inside stringByAppendingString:@"x"], @"false"], @[@"p.js", @"\"\""], @[@"", @"\"\""], @[[NSNull null], @"null"]];
    for (NSArray *one in each) {
        [gCalls removeAllObjects];
        command(@"window.create", @{@"windowId": @6, @"options": options(), @"creation": creation(@{@"preload": one[0]})});
        NSString *wanted = [NSString stringWithFormat:@"preload: %@, store", one[1]];
        CHECK([gCalls count] == 2 && [gCalls[0] rangeOfString:wanted].length, @"%@: %@", one, gCalls);
    }
    [gCalls removeAllObjects];
}

// spec: electron/runtime/host/EHEngine.h createViewWithConfiguration: -- it can fail to make one
static void view_that_the_engine_does_not_make(void) {
    StandInAcceptor *acceptor = [[[StandInAcceptor alloc] init] autorelease];
    [acceptor setEffective:@{@"partition": @""}];
    [gApp setAcceptor:acceptor];
    [gEngine setMakesNone:YES];
    command(@"window.create", @{@"windowId": @6, @"options": options(), @"creation": creation(@{})});
    CHECK([[gCalls lastObject] hasPrefix:@"reply {refused: "], @"%@", gCalls);
    for (NSString *call in gCalls) CHECK(![call hasPrefix:@"made"], @"%@", gCalls);
    CHECK(![gApp windowWithId:6]);
    [gCalls removeAllObjects];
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
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options(), @"creation": creation(@{})});
        shownWindow();
        if (way == 1) [[gApp windowWithId:kWindow] windowWillClose:nil];
        else if (way == 2) command(@"window.hide", @{@"windowId": @(kWindow)});
        if (way == 2) CHECK([gCalls containsObject:@"app told window.hide {windowId: 5}"], @"%@", gCalls);
        [gCalls removeAllObjects];
        [view() finish:0 url:@"http://unit.invalid/"];
        if (way) EXPECT(finished);
        else EXPECT(finished, @"app told window.show {windowId: 5}", @"front", @"activate");
    }
    command(@"window.show", @{@"windowId": @(kWindow)});   // hidden, but not for good
    EXPECT(@"app told window.show {windowId: 5}", @"front", @"activate", @"reply null");
    NSDictionary *state = [[gApp windowWithId:kWindow] lifecycleState];
    CHECK([state[@"isVisible"] boolValue] && ![state[@"isFocused"] boolValue], @"%@", state);
}

// spec: electron/runtime/host/EHWindow.m view:didFinishLoadOfURL: -- EH_FORCE_SHOW is for a window that the app never showed
static void forced_to_show(void) {
    EHSetSwitches(@{@"EH_FORCE_SHOW": @"1"});
    for (int closed = 0; closed < 2; closed++) {
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options(), @"creation": creation(@{})});
        shownWindow();
        if (closed) [[gApp windowWithId:kWindow] windowWillClose:nil];
        else command(@"window.hide", @{@"windowId": @(kWindow)});
        [gCalls removeAllObjects];
        [view() finish:0 url:@"http://unit.invalid/"];
        CHECK([gCalls containsObject:@"front"] == !closed, @"%@", gCalls);
    }
    EHSetSwitches(nil);
    [gCalls removeAllObjects];
}

// The same place: a window waits for its first page only. Minimized later, or hidden with its app, it isn't visible either.
static void shown_once(void) {
    for (int byApp = 0; byApp < 3; byApp++) {      // 2: by something else, before its first page came
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options(), @"creation": creation(@{})});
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
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options(), @"creation": creation(@{})});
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

// spec: electron/runtime/js/electron/browser-window.js close -- the app may keep its window, so the button only tells it
static void button_only_tells_the_app(void) {
    shownWindow();
    EHWindow *window = [gApp windowWithId:kWindow];
    for (int press = 0; press < 2; press++) {
        CHECK(![window windowShouldClose:nil]);
        turn();
        EXPECT(@"app told window.close {windowId: 5}");
        CHECK([gApp windowWithId:kWindow] == window);
    }
}

// spec: EHEngine.h askToUnloadWithCompletion: -- the page is told that it is left before the window closes, and first of all;
//       for destroy(), as in Electron, it isn't. The app hears no more of a window that it destroyed meanwhile.
static void close_lets_the_page_leave(void) {
    enum { COMMAND, PAGE, DESTROY, DESTROYED_MEANWHILE, WAYS };
    for (int way = 0; way < WAYS; way++) {
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options(), @"creation": creation(@{})});
        Shown *shown = shownWindow();
        EHWindow *window = [[shown->owner retain] autorelease];
        [gCalls removeAllObjects];
        if (way == COMMAND || way == DESTROYED_MEANWHILE) command(@"window.close", @{@"windowId": @(kWindow)});
        else if (way == PAGE) [window viewWantsToClose:view()];
        else command(@"window.destroy", @{@"windowId": @(kWindow)});
        BOOL asks = way != DESTROY;
        CHECK([gCalls containsObject:@"view 5 askToUnload"] == asks, @"%d: %@", way, gCalls);
        if (gLate && asks) CHECK([gApp windowWithId:kWindow] == window && ![gCalls containsObject:@"close"], @"%d: %@", way, gCalls);
        if (way == DESTROYED_MEANWHILE) command(@"window.destroy", @{@"windowId": @(kWindow)});
        turn();
        NSUInteger closed = 0;
        for (NSString *each in gCalls) {
            closed += [each isEqual:@"app told window.closed {windowId: 5}"];
            CHECK(![each hasPrefix:@"app told window.close {"] && ![each hasPrefix:@"app told window.stays"], @"%d: %@", way, gCalls);
        }
        CHECK(closed == 1, @"%d: %@", way, gCalls);
        CHECK(![gApp windowWithId:kWindow], @"%d", way);
        if (asks) CHECK([gCalls indexOfObject:@"view 5 askToUnload"] < [gCalls indexOfObject:@"app told window.closed {windowId: 5}"], @"%d: %@", way, gCalls);
        [gCalls removeAllObjects];
    }
}

// spec: EHEngine.h askToUnloadWithCompletion: -- NO: the window stays open, the app hears that, and it can be closed later
static void page_may_keep_its_window(void) {
    for (int byPage = 0; byPage < 2; byPage++) {
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options(), @"creation": creation(@{})});
        EHWindow *window = [[shownWindow()->owner retain] autorelease];
        for (int stays = 1; stays >= 0; stays--) {
            [(StandInView *)view() setStays:stays];
            [gCalls removeAllObjects];
            if (byPage) [window viewWantsToClose:view()];
            else command(@"window.close", @{@"windowId": @(kWindow)});
            turn();
            CHECK([gCalls containsObject:@"view 5 askToUnload"], @"%d %d: %@", byPage, stays, gCalls);
            CHECK(([gApp windowWithId:kWindow] == window) == stays, @"%d %d", byPage, stays);
            CHECK([gCalls containsObject:@"app told window.stays {windowId: 5}"] == stays, @"%d %d: %@", byPage, stays, gCalls);
            CHECK([gCalls containsObject:@"app told window.closed {windowId: 5}"] == !stays && [gCalls containsObject:@"close"] == !stays, @"%d %d: %@", byPage, stays, gCalls);
        }
        [gCalls removeAllObjects];
    }
}

// spec: EHEngine.h view:pagePreventsUnload: -- answered once, whenever the app does, and at the latest as the window goes
static void page_would_stay(void) {
    StandInView *page = [[view() retain] autorelease];
    id<EHEngineViewDelegate> delegate = [[(id)[page delegate] retain] autorelease];      // it is asked after its window has gone
    CHECK([delegate respondsToSelector:@selector(view:pagePreventsUnload:)]);
    void (^ask)(NSString *) = ^(NSString *name) {
        [delegate view:page pagePreventsUnload:^(BOOL leaves) { [gCalls addObject:[name stringByAppendingString:leaves ? @" leaves" : @" stays"]]; }];
    };
    void (^answer)(int, BOOL) = ^(int requestId, BOOL leaves) {
        command(@"window.answerUnload", @{@"windowId": @(kWindow), @"requestId": @(requestId), @"leaves": @(leaves)});
    };
    ask(@"a"); ask(@"b");
    turn();
    EXPECT(@"app told window.pagePreventsUnload {requestId: 1, windowId: 5}", @"app told window.pagePreventsUnload {requestId: 2, windowId: 5}");
    answer(2, YES);
    EXPECT(@"b leaves", @"reply null");
    answer(2, NO); answer(3, YES);
    EXPECT(@"reply null", @"reply null");
    answer(1, NO);
    EXPECT(@"a stays", @"reply null");
    ask(@"c");
    [gCalls removeAllObjects];
    command(@"window.destroy", @{@"windowId": @(kWindow)});
    turn();
    CHECK([[gCalls filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'c '"]] isEqual:@[@"c stays"]], @"%@", gCalls);
    CHECK(![gCalls containsObject:@"app told window.stays {windowId: 5}"], @"%@", gCalls);
    [gCalls removeAllObjects];
    ask(@"d");                                       // the page can still ask as it goes
    EXPECT(@"d stays");
}

// spec: electron/runtime/js/electron/app.js quit -- the app decides, on its own time. A logout waits to hear it, and must not be
//       told of a cancellation that the app hasn't made
static void quit_asks_the_app(void) {
    NSString *asked = @"app told app.beforeQuit {}";
    CHECK([gApp applicationShouldTerminate:NSApp] == NSTerminateNow, @"the app hasn't begun");
    EXPECT();
    [gApp setValue:@YES forKey:@"nodeReady"];
    NSAppleEventDescriptor *(^event)(AEEventClass, AEEventID) = ^(AEEventClass kind, AEEventID its) {
        return [NSAppleEventDescriptor appleEventWithEventClass:kind eventID:its targetDescriptor:nil returnID:kAutoGenerateReturnID transactionID:kAnyTransactionID];
    };
    for (NSAppleEventDescriptor *other in @[[NSNull null], event(kInternetEventClass, kAEGetURL), event(kCoreEventClass, kAEReopenApplication)]) {
        gEvent = other == (id)[NSNull null] ? nil : other;
        CHECK([gApp applicationShouldTerminate:NSApp] == NSTerminateCancel);
        EXPECT(asked);
        command(@"app.stays", @{});
        EXPECT(@"reply null");
    }
    gEvent = event(kCoreEventClass, kAEQuitApplication);
    for (int time = 0; time < 2; time++) {
        CHECK([gApp applicationShouldTerminate:NSApp] == NSTerminateLater);
        EXPECT(asked);
        command(@"app.stays", @{});
        EXPECT(@"it stays", @"reply null");
        command(@"app.stays", @{});             // of a quit of the app's own: nobody waits
        EXPECT(@"reply null");
    }
    CHECK([gApp applicationShouldTerminate:NSApp] == NSTerminateLater);
    EXPECT(asked);
    command(@"app.quit", @{});
    EXPECT(@"it quits", @"reply null");
    gEvent = nil;
    CHECK([gApp applicationShouldTerminate:NSApp] == NSTerminateNow);
    EXPECT();
}
static void quit_of_the_app(void) {
    [gApp setValue:@YES forKey:@"nodeReady"];
    command(@"app.quit", @{});
    EXPECT(@"terminate", @"reply null");
    CHECK([gApp applicationShouldTerminate:NSApp] == NSTerminateNow);
    EXPECT();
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

static void open_requested_as(BOOL viaLink, NSString *name) {
    EHFrameRef *opener = [EHFrameRef frameWithViewId:kWindow documentId:@"d" frameId:nil isMainFrame:NO url:@"" origin:@""
                                               world:EHWorldPage attributed:NO];
    id child = [[view() delegate] view:view() openRequested:[EHOpenRequest requestWithURL:@"http://unit.invalid/new" frameName:name
                                                                                 features:nil viaLink:viaLink opener:opener]];
    CHECK(!child, @"%@", child);
}
static void open_requested(BOOL viaLink) { open_requested_as(viaLink, nil); }
// spec: electron/runtime/host/EHWindow.m view:openRequested: -- the app decides on both
static void window_or_link(BOOL viaLink) {
    NSString *asked = [NSString stringWithFormat:@"app asked window.openRequest {features: {}, frameName: \"\", url: \"http://unit.invalid/new\", viaLink: %@, windowId: 5} within 5 s", viaLink ? @"true" : @"false"];
    // No answer: the app has allowed nothing
    for (id answer in @[[NSNull null], @{@"action": @"deny"}, @{}, @{@"action": @"allow", @"hooks": @{}}]) {
        [gProcess setAnswer:^id(NSString *method, NSDictionary *payload) { return answer == [NSNull null] ? nil : answer; }];
        open_requested(viaLink);
        if ([answer isKindOfClass:[NSDictionary class]] && answer[@"hooks"]) EXPECT(asked, @"browser http://unit.invalid/new");
        else EXPECT(asked);
    }
}

// What the host can't read, or whose opener nobody accepted, it doesn't let open
static void window_open_refused_by_the_host(void) {
    __block NSDictionary *hooks = @{};
    NSString *asked = @"app asked window.openRequest {features: {}, frameName: \"\", url: \"http://unit.invalid/new\", viaLink: false, windowId: 5} within 5 s";
    [gProcess setAnswer:^id(NSString *method, NSDictionary *payload) { return @{@"action": @"allow", @"hooks": hooks}; }];
    NSDictionary *whole = @{@"explicit": @{}, @"store": [NSNull null], @"preload": [NSNull null], @"uncarried": @{}};
    for (id unread in @[[NSNull null], @"x", @{}, @{@"explicit": @[]}]) {
        hooks = @{@"a": whole, @"setWindowOpenHandler": unread, @"z": whole};
        open_requested(NO);
        EXPECT(asked);
    }
    hooks = @{@"setWindowOpenHandler": whole};
    open_requested(NO);
    EXPECT(asked, @"browser http://unit.invalid/new");
    [[gApp windowWithId:kWindow] setAccepted:nil];
    open_requested(NO);
    EXPECT(asked);
}

static void link_with_a_target(void) {
    window_or_link(YES);
    [gProcess setAnswer:nil];
    open_requested_as(YES, @"mine");
    EXPECT(@"app asked window.openRequest {features: {}, frameName: \"mine\", url: \"http://unit.invalid/new\", viaLink: true, windowId: 5} within 5 s");
}
// A native child is accepted just once and the app learns its id before the engine receives it.
static void child_view(void) {
    StandInAcceptor *acceptor = [[[StandInAcceptor alloc] init] autorelease];
    [gApp setAcceptor:acceptor];
    [acceptor setEffective:@{@"partition": @""}];
    command(@"window.create", @{@"windowId": @7, @"options": options(), @"creation": creation(@{})});
    EHWindow *opener = [gApp windowWithId:7];
    id<EHEngineView> page = [opener page];
    [gApp setCreatesChildren:YES];
    EHOpenRequest *request = [EHOpenRequest requestWithURL:@"http://unit.invalid/child" frameName:@"name"
        features:nil viaLink:NO opener:nil];
    __block NSDictionary *hooks = @{};
    __block NSNumber *childId = @8;
    [gProcess setAnswer:^id(NSString *method, NSDictionary *payload) {
        CHECK([payload[@"child"] isEqual:@YES]);
        return @{@"action": @"allow", @"handlers": creation(@{})[@"handlers"], @"hooks": hooks,
                 @"childId": childId, @"options": @{@"show": @NO}};
    }];
    for (NSDictionary *given in @[@{@"explicit": @{@"partition": @"other"}}, @{@"explicit": @{}, @"store": @"other"}]) {
        hooks = @{@"setWindowOpenHandler": given};
        CHECK(![opener view:page openRequested:request]);
        CHECK(![gApp windowWithId:8]);
    }
    hooks = @{};
    [acceptor setEffective:@{@"partition": @"other"}];
    CHECK(![opener view:page openRequested:request]);
    [acceptor setEffective:@{@"partition": @""}];
    childId = @7;
    CHECK(![opener view:page openRequested:request]);
    CHECK([gApp windowWithId:7] == opener);
    childId = @8;
    [gEngine setMakesNone:YES];
    CHECK(![opener view:page openRequested:request]);
    CHECK(![gApp windowWithId:8]);
    [gEngine setMakesNone:NO];
    [gApp setResourcePath:gHome];
    payloadFile(@"present.js", @"beforeChild()");
    NSString *session = payloadFile(@"shared.js", @"beforeWindow()");
    command(@"session.setPreloads", @{@"scripts": @[@{@"path": session, @"type": @"frame"}]});
    [acceptor setEffective:@{@"partition": @"", @"preload": @"app/present.js"}];
    CHECK([[gCalls description] rangeOfString:@"childCreated"].location == NSNotFound);
    [gCalls removeAllObjects];
    id child = [opener view:page openRequested:request];
    CHECK(child && child == [[gApp windowWithId:8] page]);
    CHECK([[gApp windowWithId:8] accepted] != nil);
    CHECK([gCalls containsObject:@"engine child request"]);
    CHECK([gCalls containsObject:@"engine initial child preload beforeChild()"]);
    CHECK([gCalls indexOfObject:@"engine initial child preload beforeWindow()"] <
          [gCalls indexOfObject:@"engine initial child preload beforeChild()"]);
    CHECK([[[gApp windowWithId:8] ownPreload] isEqual:@"beforeChild()"]);
    CHECK([gCalls containsObject:@"made {partition: \"\", preload: \"app/present.js\"}"]);
    CHECK([[gCalls lastObject] hasPrefix:@"app told window.childCreated "], @"%@", gCalls);
    CHECK([[gCalls lastObject] rangeOfString:@"openerId: 7"].location != NSNotFound);
    CHECK([[gCalls lastObject] rangeOfString:@"preferences: {partition:"].location != NSNotFound);
    CHECK([[gCalls lastObject] rangeOfString:@"windowId: 8"].location != NSNotFound);
    CHECK([[gCalls lastObject] rangeOfString:@"state: {isFocused: false, isFullScreen: false, isMaximized: false, isMinimized: false, isVisible: false}"].location != NSNotFound, @"%@", [gCalls lastObject]);
    CHECK([[gCalls description] rangeOfString:@"browser http"].location == NSNotFound);
    [gCalls removeAllObjects];
    [gProcess setAnswer:^id(NSString *method, NSDictionary *payload) {
        command(@"window.destroy", @{@"windowId": @7});
        return @{@"action": @"allow", @"handlers": creation(@{})[@"handlers"], @"hooks": @{},
                 @"childId": @9, @"options": @{@"show": @NO}};
    }];
    CHECK(![opener view:page openRequested:request]);
    CHECK(![gApp windowWithId:7] && ![gApp windowWithId:9]);
    CHECK([[gCalls description] rangeOfString:@"childCreated"].location == NSNotFound);
    [gCalls removeAllObjects];
}

static void window_open(void) {
    window_or_link(NO);
    [gProcess setAnswer:nil];
    [[view() delegate] view:view() openRequested:[EHOpenRequest requestWithURL:@"http://unit.invalid/new" frameName:nil
        features:@{@"width": @300, @"resizable": @NO} viaLink:NO opener:nil]];
    EXPECT(@"app asked window.openRequest {features: {resizable: false, width: 300}, frameName: \"\", url: \"http://unit.invalid/new\", viaLink: false, windowId: 5} within 5 s");
}

// spec: electron/runtime/host/EHApp.h windowNameIsUnknown -- noted once for a run, before the app is asked; and not for a name that is
//       known, an empty one too, or for a link
@interface NotingAcceptor : StandInAcceptor
@end
@implementation NotingAcceptor
- (void)note:(NSString *)kind fields:(NSDictionary *)fields { [gCalls addObject:[NSString stringWithFormat:@"noted %@ %@", kind, standInText(fields)]]; }
@end
static void window_open_without_a_name(void) {
    [gApp setAcceptor:[[[NotingAcceptor alloc] init] autorelease]];
    int done = 0;
    for (NSArray *each in @[@[@"mine", @NO], @[@"", @NO], @[[NSNull null], @YES], @[[NSNull null], @NO], @[[NSNull null], @NO]]) {
        NSString *name = each[0] == [NSNull null] ? nil : each[0];
        [[view() delegate] view:view() openRequested:[EHOpenRequest requestWithURL:@"http://unit.invalid/new" frameName:name features:nil
                                                                           viaLink:[each[1] boolValue] opener:nil]];
        NSString *asked = [NSString stringWithFormat:@"app asked window.openRequest {features: {}, frameName: \"%@\", url: \"http://unit.invalid/new\", viaLink: %@, windowId: 5} within 5 s",
            name ?: @"", [each[1] boolValue] ? @"true" : @"false"];
        if (done++ == 3) EXPECT(@"noted entry-used {entry: \"api:WebContents#setWindowOpenHandler\"}", asked); else EXPECT(asked);
    }
}

// spec: electron/runtime/host/EHAcceptor.h acceptCreation: `opener` -- and what the opener gave after it was accepted doesn't count
static void window_open_as_accepted(void) {
    StandInAcceptor *acceptor = [[[StandInAcceptor alloc] init] autorelease];
    [gApp setAcceptor:acceptor];
    [gApp setResourcePath:gHome];
    [acceptor setEffective:@{@"partition": @""}];
    command(@"window.create", @{@"windowId": @(kWindow), @"options": options(), @"creation": creation(@{@"explicit": @{@"sandbox": @YES}})});
    __block NSDictionary *uncarried = @{};
    NSString *preload = payloadFile(@"child.js", @"");
    [gProcess setAnswer:^id(NSString *method, NSDictionary *payload) {
        return @{@"action": @"allow", @"handlers": creation(@{})[@"handlers"], @"hooks": @{@"setWindowOpenHandler":
            @{@"explicit": @{@"nodeIntegration": @YES}, @"store": @"persist:a", @"preload": preload, @"uncarried": uncarried}}};
    }];
    NSString *asked = @"app asked window.openRequest {features: {}, frameName: \"\", url: \"http://unit.invalid/new\", viaLink: false, windowId: 5} within 5 s";
    NSString *accept = [NSString stringWithFormat:@"accept {decided: [], explicit: {}, %@, kind: \"window-open\", opener: {creation: "
        "\"the opener's\", features: {}, "
        "hooks: {setWindowOpenHandler: {explicit: {nodeIntegration: true}, preload: \"app/child.js\", store: \"persist:a\"}}, link: false}, "
        "preload: null, store: null}", kHandlers];
    [gCalls removeAllObjects];
    open_requested(NO);
    EXPECT(asked, accept, @"browser http://unit.invalid/new");
    [acceptor setEffective:nil];
    open_requested(NO);
    EXPECT(asked, accept);
    [acceptor setEffective:@{@"partition": @""}];
    open_requested(YES);
    EXPECT([asked stringByReplacingOccurrencesOfString:@"viaLink: false" withString:@"viaLink: true"], [accept stringByReplacingOccurrencesOfString:@"link: false" withString:@"link: true"], @"browser http://unit.invalid/new");
    uncarried = @{@"sandbox": @"a Date"};
    open_requested(NO);
    EXPECT(asked, [accept stringByReplacingOccurrencesOfString:@"store: \"persist:a\"" withString:
        @"store: \"persist:a\", uncarried: {sandbox: \"a Date\"}"]);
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

// spec: EHEngine.h view:decidePermission: -- the app answers once, whenever it does, and a window that goes takes no for its page
static void page_asks_permission(void) {
    StandInView *page = [[view() retain] autorelease];
    id<EHEngineViewDelegate> delegate = [[(id)[page delegate] retain] autorelease];
    EHFrameRef *frame = [EHFrameRef frameWithViewId:kWindow documentId:@"d" frameId:@"f" isMainFrame:YES url:@"https://a.invalid/" origin:@"https://a.invalid"
                                              world:EHWorldPage attributed:YES];
    void (^ask)(NSString *) = ^(NSString *name) {
        [delegate view:page decidePermission:@"media" from:frame decision:^(BOOL allow) { [gCalls addObject:[name stringByAppendingString:allow ? @" may" : @" may not"]]; }];
    };
    void (^answer)(int, BOOL) = ^(int requestId, BOOL allow) {
        command(@"window.answerPermission", @{@"windowId": @(kWindow), @"requestId": @(requestId), @"allow": @(allow)});
    };
    ask(@"a"); ask(@"b");
    turn();
    NSString *said = @"app told window.asksPermission {isMainFrame: true, permission: \"media\", requestId: %d, url: \"https://a.invalid/\", windowId: 5}";
    EXPECT(([NSString stringWithFormat:said, 1]), ([NSString stringWithFormat:said, 2]));
    answer(2, YES);
    EXPECT(@"b may", @"reply null");
    answer(2, NO); answer(3, YES);
    EXPECT(@"reply null", @"reply null");
    command(@"window.destroy", @{@"windowId": @(kWindow)});
    CHECK([gCalls containsObject:@"a may not"], @"%@", gCalls);
    [gCalls removeAllObjects];
    ask(@"c");
    EXPECT(@"c may not");
}

// spec: electron/runtime/js/electron/web-request.js -- each session has its own listeners, and its page's requests go to no other's
static void requests_of_a_session(void) {
    NSDictionary *details = @{@"requestId": @"1", @"url": @"http://unit.invalid/a"};
    void (^started)(int) = ^(int windowId) {
        id page = [[gApp windowWithId:windowId] page];
        [[page delegate] view:page request:@"completed" details:details];
    };
    command(@"window.create", @{@"windowId": @6, @"options": options(), @"creation": creation(@{@"store": @"x"})});
    command(@"webRequest.setFilters", @{@"stage": @"completed", @"patterns": @[], @"partition": @"x"});
    [gCalls removeAllObjects];
    started(kWindow); started(6);
    EXPECT(@"app told webRequest.event {partition: \"x\", requestId: \"1\", stage: \"completed\", url: \"http://unit.invalid/a\", windowId: 6}");
    command(@"webRequest.setFilters", @{@"stage": @"completed", @"patterns": @[]});
    command(@"webRequest.setFilters", @{@"stage": @"completed", @"patterns": [NSNull null], @"partition": @"x"});
    [gCalls removeAllObjects];
    started(kWindow); started(6);
    EXPECT(@"app told webRequest.event {requestId: \"1\", stage: \"completed\", url: \"http://unit.invalid/a\", windowId: 5}");

    // and so is its download
    [gProcess setAnswer:^id(NSString *method, NSDictionary *payload) { return @{@"savePath": @"/there"}; }];
    id page = [[gApp windowWithId:6] page];
    StandInDownload *download = [[[StandInDownload alloc] initWithURL:@"http://unit.invalid/f" calls:gCalls] autorelease];
    [gApp engine:nil startedDownload:(id)download inView:page];
    [[download delegate] download:(id)download decideDestinationForName:@"f" decision:^(NSString *path, BOOL overwrite) { }];
    NSString *asked = nil;
    for (NSString *each in gCalls) if ([each hasPrefix:@"app asked download.willDownload"]) asked = each;
    CHECK([asked rangeOfString:@"partition: \"x\""].length > 0, @"%@", gCalls);
    [gProcess setAnswer:nil];
    command(@"window.destroy", @{@"windowId": @6});
    turn();
    [gCalls removeAllObjects];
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
        if (destroys == 2) command(@"window.create", @{@"windowId": @(kWindow), @"options": options(), @"creation": creation(@{})});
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
        [[[EHWindow alloc] initWithId:8 options:options() preferences:@{@"partition": @""} userAgent:nil mainProcess:gProcess engine:gEngine] release];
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
static void protocol_privileges_forwarded(void) {
    [gCalls removeAllObjects];
    command(@"protocol.register", @{@"scheme": @"paseo", @"privileged": @YES,
                                    @"privileges": @"corsEnabled+secure+standard+supportFetchAPI"});
    CHECK([[gCalls lastObject] isEqual:@"reply true"]
          && [gCalls containsObject:@"store registerScheme: paseo privileges: [\"corsEnabled\", \"secure\", \"standard\", \"supportFetchAPI\"]"],
          @"%@", gCalls);

    [gCalls removeAllObjects];
    command(@"protocol.register", @{@"scheme": @"plain", @"privileged": @YES, @"privileges": @"none"});
    CHECK([[gCalls lastObject] isEqual:@"reply true"]
          && [gCalls containsObject:@"store registerScheme: plain privileges: []"],
          @"%@", gCalls);

    [gCalls removeAllObjects];
    command(@"protocol.register", @{@"scheme": @"legacy", @"privileged": @YES});
    CHECK([[gCalls lastObject] isEqual:@"reply true"]
          && [gCalls containsObject:@"store registerScheme: legacy privileges: [\"standard\"]"],
          @"%@", gCalls);

    [gCalls removeAllObjects];
    command(@"protocol.register", @{@"scheme": @"legacyoff", @"privileged": @NO});
    CHECK([[gCalls lastObject] isEqual:@"reply true"]
          && [gCalls containsObject:@"store registerScheme: legacyoff privileges: []"],
          @"%@", gCalls);

    for (id bad in @[[NSNull null], @123, @"", @"a++b", @"+a", @"a+", @"a+a", @"none+a", @"a+none", @"standard+corsEnabled", @"a1"]) {
        [gCalls removeAllObjects];
        command(@"protocol.register", @{@"scheme": @"bad", @"privileged": @YES, @"privileges": bad});
        CHECK([[gCalls lastObject] isEqual:@"reply false"] && [gCalls count] == 1, @"%@: %@", bad, gCalls);
    }
    [gCalls removeAllObjects];
}

static void malformed_scalar_payloads(void) {
    // Untyped NSNull/NSDictionary/NSArray IPC fields must not raise NSInvalidArgumentException.
    shownWindow();
    command(@"window.executeJavaScript", @{@"windowId": [NSNull null], @"reports": @{}});
    command(@"window.executeJavaScript", @{@"windowId": @(kWindow), @"reports": [NSNull null], @"script": @"1"});
    command(@"window.findInPage", @{@"windowId": @(kWindow), @"text": @"x", @"backward": @[], @"matchCase": [NSNull null]});
    command(@"window.capturePage", @{@"windowId": @(kWindow), @"x": @{}, @"y": [NSNull null], @"width": @{}, @"height": @[]});
    command(@"window.print", @{@"windowId": @(kWindow), @"silent": @{}});
    command(@"download.resume", @{@"downloadId": [NSNull null]});
    if (gLate) turn();
    CHECK([gCalls count] > 0, @"commands replied cleanly");
    [gCalls removeAllObjects];
}

static const struct { const char *name; void (*run)(void); } kCases[] = {
    CASE(reload_ignoring_cache), CASE(force_reload_item), CASE(clear_history), CASE(go_to_index), CASE(reload_renderer),
    CASE(clear_auth_cache), CASE(cookie_set), CASE(will_redirect), CASE(did_navigate), CASE(did_navigate_with_a_status), CASE(dom_ready), CASE(did_navigate_in_page), CASE(will_navigate), CASE(preload_error),
    CASE(window_as_accepted), CASE(window_not_accepted), CASE(uses), CASE(refused_switch), CASE(may_start), CASE(may_not_start), CASE(preload_form), CASE(session_preloads), CASE(utility_process), CASE(value_that_cannot_be_carried), CASE(preload_in_the_payload),
    CASE(view_that_the_engine_does_not_make),
    CASE(context_menu), CASE(confirm_answer), CASE(link_with_a_target), CASE(window_open), CASE(child_view), CASE(window_open_without_a_name), CASE(window_open_refused_by_the_host), CASE(window_open_as_accepted), CASE(attachment),
    CASE(response_after_destroy), CASE(page_asks_permission), CASE(requests_of_a_session), CASE(released_without_teardown), CASE(ground_beside_a_held_page),
    CASE(stand_in_ends_each_load), CASE(load_numbers), CASE(outside_answers), CASE(menu_roles), CASE(stays_closed_or_hidden), CASE(page_wants_to_close), CASE(close_lets_the_page_leave), CASE(page_may_keep_its_window), CASE(page_would_stay), CASE(button_only_tells_the_app), CASE(quit_asks_the_app), CASE(quit_of_the_app), CASE(files_entering),
    CASE(forced_to_show), CASE(shown_once), CASE(closed_once),
    CASE(pause_and_resume), CASE(pause_twice), CASE(cancelled_while_pausing), CASE(no_download), CASE(paused_in_will_download), CASE(found_in_will_download),
    CASE(script_that_fails), CASE(commands_name_a_session), CASE(window_of_a_session), CASE(session_that_cannot_be_kept_apart), CASE(cookie_changes),
    CASE(protocol_privileges_forwarded),
    CASE(malformed_scalar_payloads),
};

static void runCase(void (*run)(void)) {
    @autoreleasepool {
        gCalls = [NSMutableArray array];
        gEngine = [[[StandInEngine alloc] initWithCalls:gCalls] autorelease];
        [gEngine setLate:gLate];
        gProcess = [[[StandInMainProcess alloc] init] autorelease];
        [gProcess setCalls:gCalls];
        [gProcess setLate:gLate];
        gApp = [[EHApp alloc] initWithEngine:gEngine];
        [NSApp setDelegate:gApp];
        [gProcess setDelegate:gApp];
        [gApp setMainProcess:gProcess];
        [gApp setAcceptor:[[[EHTestAcceptor alloc] init] autorelease]];
        command(@"window.create", @{@"windowId": @(kWindow), @"options": options(), @"creation": creation(@{})});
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
    leaveNoCrashReport();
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
        char home[PATH_MAX];
        if (!realpath(argv[1], home)) { perror("host: realpath"); return 2; }
        gHome = [@(home) retain];
        [[NSApplication sharedApplication] setActivationPolicy:NSApplicationActivationPolicyProhibited];
        gOutside = [[NSMutableArray alloc] init];
        if (!standInForOutside(gOutside) || !standInFor([[[NSAlert alloc] init] autorelease], @selector(runModal), @selector(standIn_runModal))
            || !standInFor([NSWorkspace sharedWorkspace], @selector(openURL:), @selector(standIn_openURL:))
            || !standInFor(NSApp, @selector(activateIgnoringOtherApps:), @selector(standIn_activateIgnoringOtherApps:))
            || !standInFor(NSApp, @selector(terminate:), @selector(standIn_terminate:))
            || !standInFor(NSApp, @selector(replyToApplicationShouldTerminate:), @selector(standIn_replyToApplicationShouldTerminate:))
            || !standInFor([NSAppleEventManager sharedAppleEventManager], @selector(currentAppleEvent), @selector(standIn_currentAppleEvent))) {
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
