#import "EHEnvironment.h"
#import "EHApp.h"
#import "EHWindow.h"
#include "EHDisk.h"
#include <limits.h>
#import <CoreServices/CoreServices.h>
#import <objc/runtime.h>
#import <objc/message.h>

// Window server calls for the blur behind a window. They have no public header
// on this OS, so they are declared here.
typedef int CGSConnectionID;
extern CGSConnectionID CGSMainConnectionID(void);
extern CGError CGSSetWindowBackgroundBlurRadius(CGSConnectionID connection,
                                                NSInteger window, int radius);
#import <Carbon/Carbon.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <Security/Security.h>
#import <ApplicationServices/ApplicationServices.h>
#import <SecurityInterface/SFCertificateTrustPanel.h>
#import <CommonCrypto/CommonCryptor.h>

// Marks a menu item whose title is the wording its role supplied, so the item
// can be renamed as the thing it acts on changes.
static const NSInteger EHRoleLabelledItemTag = 0x45485200;

static BOOL EHPayloadBool(NSDictionary *payload, NSString *key) {
    id value = payload[key];
    return [value isKindOfClass:[NSNumber class]] ? [(NSNumber *)value boolValue] : NO;
}
static NSInteger EHPayloadInteger(NSDictionary *payload, NSString *key) {
    id value = payload[key];
    return [value isKindOfClass:[NSNumber class]] ? [(NSNumber *)value integerValue] : 0;
}
static double EHPayloadDouble(NSDictionary *payload, NSString *key) {
    id value = payload[key];
    return [value isKindOfClass:[NSNumber class]] ? [(NSNumber *)value doubleValue] : 0.0;
}
static BOOL EHPayloadHasNumber(NSDictionary *payload, NSString *key) {
    return [payload[key] isKindOfClass:[NSNumber class]];
}

@implementation EHApp {
    id<EHEngine> _engine;            // makes every window's page
    NSMutableDictionary *_windows;   // windowId -> EHWindow
    NSMutableArray *_pendingURLs;    // URLs that arrived before Node was ready
    NSMutableDictionary *_powerBlockers;     // blockerId -> IOPMAssertionID
    NSInteger _nextBlockerId;
    NSMutableDictionary *_trays;             // trayId -> NSStatusItem
    NSMutableDictionary *_webRequestFilters;  // partition -> stage -> URL patterns
    NSMutableDictionary *_downloadResumeData; // downloadId -> engine resume blob
    NSMutableDictionary *_downloadPartitions; // downloadId -> its session's partition
    NSMutableArray *_cookieStores;           // of [store, [partition]]: whose changes the app hears of, and for which sessions
    NSMutableDictionary *_pausing;           // downloadId -> the replies of the resumes that wait for the engine to stop
    NSMenu *_popupMenu;                       // the menu a popup is showing
    BOOL _popupCancelled;
    NSMutableDictionary *_hotKeys;           // shortcutId -> hot key record
    NSMutableDictionary *_downloads;         // downloadId -> id<EHEngineDownload>
    NSMutableDictionary *_downloadInfo;      // downloadId -> mutable state
    NSInteger _nextDownloadId;
    NSMutableDictionary *_processes;         // processId -> id<EHAccepted>, until the app has started that process, or couldn't
    NSMutableDictionary *_sessionPreloads;   // partition -> its preload scripts, in order: {path, type}
    NSString *_refusal;                      // of a switch or argument, which ends the app: from then on nothing is accepted
    BOOL _quitting;                          // the app has ended its part: nobody is asked any more
    BOOL _systemWaits;                       // to hear whether the app quits
    BOOL _nodeReady;
    BOOL _saidNoWindowName;                  // windowNameIsUnknown, once for a run
}

- (id)initWithEngine:(id<EHEngine>)engine {
    if (!(self = [super init])) return nil;
    _engine = [engine retain];
    [_engine setDelegate:self];
    _windows = [[NSMutableDictionary alloc] init];
    _pendingURLs = [[NSMutableArray alloc] init];
    _powerBlockers = [[NSMutableDictionary alloc] init];
    _nextBlockerId = 1;
    _trays = [[NSMutableDictionary alloc] init];
    _hotKeys = [[NSMutableDictionary alloc] init];
    _downloads = [[NSMutableDictionary alloc] init];
    _downloadInfo = [[NSMutableDictionary alloc] init];
    _nextDownloadId = 1;
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self stopCookieMonitor];
    [_engine setDelegate:nil];
    for (id<EHEngineDownload> download in [_downloads allValues]) { [download setDelegate:nil]; }
    [_powerBlockers release];
    [_trays release]; [_hotKeys release];
    [_downloads release]; [_downloadInfo release]; [_pausing release]; [_downloadPartitions release];
    [_windows release]; [_engine release]; [_pendingURLs release]; [_mainProcess release]; [_resourcePath release]; [_acceptor release]; [_processes release]; [_sessionPreloads release]; [_refusal release];
    [_rendererRuntimeSource release]; [_preloadForm release]; [_willStart release]; [_userAgent release];
    [super dealloc];
}

// Registered before launch completes so a URL that started the app is not missed.
- (void)applicationWillFinishLaunching:(NSNotification *)notification {
    [[NSAppleEventManager sharedAppleEventManager]
        setEventHandler:self
            andSelector:@selector(handleGetURLEvent:withReplyEvent:)
          forEventClass:kInternetEventClass
             andEventID:kAEGetURL];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    _nodeReady = YES;
    [self startCookieMonitor];
    [self startPowerMonitor];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(screensChanged:)
        name:NSApplicationDidChangeScreenParametersNotification object:nil];
    for (NSString *name in @[NSWindowDidEnterFullScreenNotification,
                             NSWindowDidExitFullScreenNotification,
                             NSWindowDidBecomeKeyNotification])
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(fullScreenStateChanged:) name:name object:nil];
    [_mainProcess emit:@"app.ready" payload:@{}];
    for (NSString *url in _pendingURLs) { [_mainProcess emit:@"app.openUrl" payload:@{@"url": url}]; }
    [_pendingURLs removeAllObjects];
}

// Custom URL schemes (slack://, etc.) arrive as an Apple Event; Electron
// surfaces them as the app's "open-url" event.
- (void)handleGetURLEvent:(NSAppleEventDescriptor *)event
           withReplyEvent:(NSAppleEventDescriptor *)reply {
    NSString *url = [[event paramDescriptorForKeyword:keyDirectObject] stringValue];
    if (![url length]) return;
    NSLog(@"[host] open-url %@", url);
    if (_nodeReady) [_mainProcess emit:@"app.openUrl" payload:@{@"url": url}];
    else [_pendingURLs addObject:url];
}

// Returned to the system when the user right-clicks the dock icon.
- (NSMenu *)applicationDockMenu:(NSApplication *)sender { return self.dockMenu; }

// The menu's Quit, the Dock's, and a logout. The app is asked (app.js quit), and app.quit or app.stays says what became of it, however
// late. One that never answers stays. Of a cancellation the system is told: a logout would be called off, so it waits instead.
// platform: 10.9 -- measured: during a quit event currentAppleEvent is that event, and while AppKit waits the main queue and
//           performSelectorOnMainThread: still run, in NSModalPanelRunLoopMode
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    if (_quitting || _refusal || !_nodeReady) return NSTerminateNow;
    [_mainProcess emit:@"app.beforeQuit" payload:@{}];
    NSAppleEventDescriptor *event = [[NSAppleEventManager sharedAppleEventManager] currentAppleEvent];
    _systemWaits = [event eventClass] == kCoreEventClass && [event eventID] == kAEQuitApplication;
    return _systemWaits ? NSTerminateLater : NSTerminateCancel;
}
- (void)quits:(BOOL)quits {
    BOOL waits = _systemWaits;
    _systemWaits = NO;
    if (quits) _quitting = YES;
    if (waits) [EHCurrentApplication() replyToApplicationShouldTerminate:quits];
    else if (quits) [EHCurrentApplication() terminate:nil];
}

// However the app ends: the acceptance writes its lines on a queue of its own.
- (void)applicationWillTerminate:(NSNotification *)notification { [_acceptor finishObservations]; }

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender { return NO; }

- (void)mainProcess:(id<EHMainProcess>)process didExitWithStatus:(int)status {
    if (_refusal) return;            // as in app.quit
    if (_willStart) { [self endBecause:@"Its Node ended before the app began."]; return; }
    NSLog(@"[host] node process disconnected; terminating");
    [self quits:YES];
}

#pragma mark - Command dispatch

- (EHWindow *)windowForPayload:(NSDictionary *)payload {
    return _windows[@(EHPayloadInteger(payload, @"windowId"))];
}

- (void)closeWindow:(EHWindow *)window {
    NSNumber *windowId = @([window windowId]);
    if (!window || _windows[windowId] != window) return;
    [[window retain] autorelease];
    [_windows removeObjectForKey:windowId];   // first: a page that was leaving gives its answer inside teardown, and closes again
    [[window window] close];
    [window teardown];
}

- (EHWindow *)windowWithId:(NSInteger)windowId {
    return _windows[@(windowId)];
}

- (id<EHEngineView>)pageInView:(NSView *)view {
    for (EHWindow *window in [_windows allValues]) {
        if ([[window page] view] == view) return [window page];
    }
    return nil;
}

// The partition that a command names; @"" for the default session, which it needn't name.
static NSString *partitionOf(NSDictionary *payload) {
    return [payload[@"partition"] isKindOfClass:[NSString class]] ? payload[@"partition"] : @"";
}
- (id<EHEngineDataStore>)storeOf:(NSString *)partition { return [_engine dataStoreForPartition:[partition length] ? partition : nil]; }
static NSString *refusal(NSString *partition) {
    return [NSString stringWithFormat:@"the session \"%@\" can't be kept apart from the others here", partition];
}

- (void)mainProcess:(id<EHMainProcess>)process didReceiveCommand:(NSString *)method
            payload:(NSDictionary *)payload reply:(EHReply)reply {
    NSString *partition = partitionOf(payload);
    // A command can arrive without an earlier session.fromPartition. Check before opening any named store.
    if ([partition hasPrefix:@"persist:"]) {
        NSError *error = nil;
        if (![_acceptor acceptPartition:partition error:&error]) {
            reply(nil, [error localizedDescription] ?: refusal(partition));
            return;
        }
    }
    // Never another session's store in its place
    if ([partition length] && ![self storeOf:partition]) {
        reply(nil, refusal(partition));
        return;
    }
    if ([self askEngine:method payload:payload reply:reply]) return;
    NSString *error = nil;
    id result = [self resultForCommand:method payload:payload error:&error];
    reply(result, error);
}

// The commands that the engine answers, which it may do on a later turn. NO: this is not one of them.
- (BOOL)askEngine:(NSString *)method payload:(NSDictionary *)payload reply:(EHReply)reply {
    id<EHEngineView> page = [[self windowForPayload:payload] page];   // nil once its window is destroyed
    if ([method isEqualToString:@"window.executeJavaScript"]) {
        if (!page) { reply([NSNull null], EHPayloadBool(payload, @"reports") ? @"Object has been destroyed" : nil); return YES; }
        // reports: the value is as the engine wrote it, and the app is told what went wrong. Without it our own script has
        // said so in the value (browser-window.js executeJavaScript).
        BOOL reports = EHPayloadBool(payload, @"reports");
        NSString *document = payload[@"documentId"];
        EHFrameRef *frame = ![document isKindOfClass:[NSString class]] || ![document length] ? nil
            : [EHFrameRef frameWithViewId:EHPayloadInteger(payload, @"windowId") documentId:document frameId:nil isMainFrame:YES
                                      url:nil origin:nil world:EHWorldPage attributed:YES];
        [page evaluate:payload[@"script"] inFrame:frame world:EHWorldPage completion:^(EHIPCPayload *value, NSError *failure) {
            reply(value ?: [NSNull null], reports ? [failure localizedDescription] : nil);
        }];
        return YES;
    }
    if ([method isEqualToString:@"window.findInPage"]) {
        if (!page) { reply(@{@"found": @NO}, nil); return YES; }
        [page find:payload[@"text"] ?: @""
           options:@{@"backward": @(EHPayloadBool(payload, @"backward")), @"matchCase": @(EHPayloadBool(payload, @"matchCase"))}
        completion:^(BOOL found) { reply(@{@"found": @(found)}, nil); }];
        return YES;
    }
    if ([method isEqualToString:@"window.capturePage"]) {
        if (!page) { reply(@{@"png": @""}, nil); return YES; }
        NSRect wanted = NSZeroRect;
        if (EHPayloadDouble(payload, @"width") > 0)
            wanted = NSMakeRect(EHPayloadDouble(payload, @"x"), EHPayloadDouble(payload, @"y"),
                                EHPayloadDouble(payload, @"width"), EHPayloadDouble(payload, @"height"));
        NSSize size = (NSEqualRects(wanted, NSZeroRect) ? [[page view] bounds] : wanted).size;
        [page captureRect:wanted completion:^(NSBitmapImageRep *image) {
            if (!image) { reply(@{@"png": @""}, nil); return; }
            NSData *png = [image representationUsingType:NSPNGFileType properties:@{}];
            reply(@{@"png": png ? [png base64EncodedStringWithOptions:0] : @"",
                    @"width": @(size.width), @"height": @(size.height)}, nil);
        }];
        return YES;
    }
    if ([method isEqualToString:@"window.printToPDF"]) {
        if (!page) { reply(@{@"pdf": @""}, nil); return YES; }
        [page PDFWithOptions:@{} completion:^(NSData *pdf, NSError *failure) {
            reply(@{@"pdf": pdf ? [pdf base64EncodedStringWithOptions:0] : @""}, nil);
        }];
        return YES;
    }
    if ([method isEqualToString:@"window.print"]) {
        if (!page) { reply([NSNull null], nil); return YES; }
        [page printShowingPanel:!EHPayloadBool(payload, @"silent") completion:^(BOOL printed) { reply([NSNull null], nil); }];
        return YES;
    }
    if ([method isEqualToString:@"session.clearCache"]) {
        [[self storeOf:partitionOf(payload)] clearCacheWithCompletion:^{ reply([NSNull null], nil); }];
        return YES;
    }
    if ([method isEqualToString:@"session.getCacheSize"]) {
        [[self storeOf:partitionOf(payload)] cacheSizeWithCompletion:^(unsigned long long bytes) { reply(@(bytes), nil); }];
        return YES;
    }
    if ([method isEqualToString:@"session.clearAuthCache"]) {
        [[self storeOf:partitionOf(payload)] clearCredentialsWithCompletion:^{ reply([NSNull null], nil); }];
        return YES;
    }
    if ([method isEqualToString:@"session.clearStorageData"]) {
        NSArray *types = payload[@"storages"];
        [[self storeOf:partitionOf(payload)] clearData:[types isKindOfClass:[NSArray class]] ? types : nil origin:payload[@"origin"]
                         completion:^{ reply([NSNull null], nil); }];
        return YES;
    }
    if ([method isEqualToString:@"cookies.get"]) {
        [[self storeOf:partitionOf(payload)] cookiesMatching:payload completion:^(NSArray *cookies) { reply(cookies, nil); }];
        return YES;
    }
    if ([method isEqualToString:@"cookies.set"]) {
        [[self storeOf:partitionOf(payload)] setCookie:payload completion:^(NSString *failure) { reply(failure ? nil : [NSNull null], failure); }];
        return YES;
    }
    if ([method isEqualToString:@"cookies.remove"]) {
        [[self storeOf:partitionOf(payload)] removeCookieNamed:payload[@"name"] url:payload[@"url"]
                                 completion:^{ reply([NSNull null], nil); }];
        return YES;
    }
    if ([method isEqualToString:@"download.resume"]) {
        [self resumeDownload:@(EHPayloadInteger(payload, @"downloadId")) reply:reply];
        return YES;
    }
    return NO;
}

- (void)mainProcess:(id<EHMainProcess>)process deliverMessage:(EHIPCPayload *)message
             toView:(NSInteger)viewId frame:(EHFrameRef *)frame {
    [[[self windowWithId:viewId] page] pushMessage:message toFrame:frame];
}

#pragma mark - What may be created

// spec: electron/runtime/content/EHAccept.h -- a creation's `preload`, from the path that the app gave
- (id)payloadPathOf:(id)value {
    if (![value isKindOfClass:[NSString class]]) return [NSNull null];
    NSString *path = value;
    if (![path hasPrefix:@"/"]) return @"";
    char inPayload[PATH_MAX];
    const char *resources = [_resourcePath UTF8String];
    if (resources && EHPayloadPath(resources, [path UTF8String], inPayload, sizeof inPayload)) return @(inPayload) ?: @NO;
    return [_acceptor respondsToSelector:@selector(preloadOutsidePayload:)] ? [_acceptor preloadOutsidePayload:path] : @NO;
}

// What the app gave to a use and JSON can't hold (carry.js), by name, each with what it is. The acceptor takes no such thing, so
// the host refuses it here; a creation's goes to the acceptor. nil: there is nothing, or the acceptor goes on without it.
- (NSString *)refusalOf:(NSDictionary *)uncarried in:(NSString *)kind {
    if (![uncarried count] || ([_acceptor respondsToSelector:@selector(goesOnWithout:)] && [_acceptor goesOnWithout:uncarried])) return nil;
    NSMutableArray *each = [NSMutableArray array];
    for (NSString *name in [[uncarried allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        [each addObject:[NSString stringWithFormat:@"%@, which is %@", name, uncarried[name]]];
    }
    return [NSString stringWithFormat:@"This %@ isn't available in this converted app because of: %@", kind, [each componentsJoinedByString:@"; "]];
}

// The explicit, store, preload and uncarried of a creation, or of a hook's part in one, from what our JavaScript says of it (creation.js).
// nil, with *why set: the host refuses it by itself.
- (NSMutableDictionary *)given:(NSDictionary *)said to:(NSString *)kind why:(NSString **)why {
    if (![said isKindOfClass:[NSDictionary class]] || ![said[@"explicit"] isKindOfClass:[NSDictionary class]]) {
        *why = [NSString stringWithFormat:@"This %@ can't be read", kind];
        return nil;
    }
    NSMutableDictionary *given = [NSMutableDictionary dictionaryWithDictionary:@{@"explicit": said[@"explicit"],
        @"store": said[@"store"] ?: [NSNull null], @"preload": [self payloadPathOf:said[@"preload"]]}];
    if (said[@"uncarried"] && ![said[@"uncarried"] isEqual:@{}]) given[@"uncarried"] = said[@"uncarried"];
    return given;
}

- (id<EHAccepted>)accept:(NSDictionary *)creation why:(NSString **)why {
    if (_refusal) { *why = _refusal; return nil; }
    NSError *error = nil;
    id<EHAccepted> accepted = [_acceptor acceptCreation:creation error:&error];
    if (!accepted) *why = [error localizedDescription] ?: @"Nothing can be created now";
    return accepted;
}

static NSDictionary *refusedBecause(NSString *why) { return @{@"refused": why}; }

// The whole creation, of what our JavaScript says; nil, with *why set, if it is of no kind that is made here.
- (NSMutableDictionary *)creation:(NSDictionary *)said ofKinds:(NSArray *)kinds why:(NSString **)why {
    NSString *kind = [said isKindOfClass:[NSDictionary class]] ? said[@"kind"] : nil;
    if (![kinds containsObject:kind ?: @""]) {
        *why = @"What the app is about to make can't be read";
        return nil;
    }
    NSMutableDictionary *creation = [self given:said to:kind why:why];
    [creation addEntriesFromDictionary:@{@"kind": kind, @"handlers": said[@"handlers"] ?: @{}, @"decided": @[], @"opener": [NSNull null]}];
    return creation;
}

// Nothing is made before the acceptance, and what is made has the preferences that this gives, never those that the app gave.
- (NSDictionary *)createWindow:(NSDictionary *)payload {
    NSNumber *windowId = @(EHPayloadInteger(payload, @"windowId"));
    NSString *why = nil;
    NSMutableDictionary *creation = [self creation:payload[@"creation"] ofKinds:@[@"browser-window", @"browser-view", @"web-contents-view"] why:&why];
    id<EHAccepted> accepted = creation ? [self accept:creation why:&why] : nil;
    if (!accepted) return refusedBecause(why);
    NSString *kind = creation[@"kind"];
    NSDictionary *preferences = [accepted preferences];
    NSString *partition = preferences[@"partition"];
    if (![partition isKindOfClass:[NSString class]]) return refusedBecause([NSString stringWithFormat:@"This %@'s session can't be read", kind]);

    id rawOptions = payload[@"options"];
    NSDictionary *options = [rawOptions isKindOfClass:[NSDictionary class]] ? rawOptions : @{};
    EHWindow *window = [[[EHWindow alloc] initWithId:[windowId integerValue] options:options preferences:preferences
                                           userAgent:_userAgent mainProcess:_mainProcess engine:_engine] autorelease];
    if (!window) return refusedBecause([self storeOf:partition] ? [NSString stringWithFormat:@"This %@ can't be made", kind] : refusal(partition));
    [window setAccepted:accepted];
    [self givePreloadsTo:window];
    _windows[windowId] = window;
    [_acceptor creationWasMade:accepted];
    return @{@"windowId": windowId, @"partition": partition, @"state": [window lifecycleState]};
}

// The app forks a process of its own once it has this answer, and says so, or that it couldn't.
- (NSDictionary *)acceptProcess:(NSDictionary *)payload {
    NSString *why = nil;
    NSMutableDictionary *creation = [self creation:payload[@"creation"] ofKinds:@[@"utility-process"] why:&why];
    id<EHAccepted> accepted = creation ? [self accept:creation why:&why] : nil;
    if (!accepted) return refusedBecause(why);
    if (!_processes) _processes = [[NSMutableDictionary alloc] init];
    _processes[@(EHPayloadInteger(payload, @"processId"))] = accepted;
    return @{};
}

// What the app is about to use, before it does (ask-host.js askUse): {} or {refused: why}.
- (NSDictionary *)answerToUse:(NSDictionary *)payload {
    if (_refusal) return refusedBecause(_refusal);
    NSError *error = nil;
    NSString *what = payload[@"what"], *why = [self refusalOf:payload[@"uncarried"] in:what];
    BOOL accepted = NO, endsTheApp = [what isEqual:@"switch"] || [what isEqual:@"argument"];
    if (why) accepted = NO;
    else if ([what isEqual:@"partition"]) {
        NSString *name = payload[@"name"];
        accepted = [_acceptor acceptPartition:name error:&error];
        // The app caches a session on success. Open it now, before its first fire-and-forget command.
        if (accepted && [name isKindOfClass:[NSString class]] && [name hasPrefix:@"persist:"] && ![self storeOf:name])
            return refusedBecause(refusal(name));
    }
    else if ([what isEqual:@"path"]) accepted = [_acceptor acceptSessionPathWithError:&error];
    else if ([what isEqual:@"use"]) accepted = [_acceptor acceptUse:payload[@"name"] item:payload[@"item"] error:&error];
    else if ([what isEqual:@"sessionPreload"]) accepted = [_acceptor acceptSessionPreload:payload[@"path"] type:payload[@"type"] error:&error];
    else if ([what isEqual:@"switch"]) accepted = [_acceptor acceptSwitch:payload[@"name"] value:payload[@"value"] error:&error];
    else if ([what isEqual:@"argument"]) accepted = [_acceptor acceptArgument:payload[@"value"] error:&error];
    if (accepted) return @{};
    why = why ?: [error localizedDescription] ?: @"Nothing can be used now";
    NSLog(@"[host] refused: %@", why);
    if (endsTheApp) [self endBecause:why];
    return refusedBecause(why);
}

// Whatever the app does then: its own process.exit is only the polite way (app.js endUnlessAccepted). On a later turn, so that it
// gets the answer first.
- (void)endBecause:(NSString *)why {
    _refusal = [why copy];
    [_acceptor finishObservations];
    [self performSelector:@selector(endRefused) withObject:nil afterDelay:0 inModes:@[NSRunLoopCommonModes]];
}
- (void)endRefused {
    [_mainProcess stopWithCompletion:^(int status) {}];
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];
    [alert setAlertStyle:NSCriticalAlertStyle];
    [alert setMessageText:@"This app can’t go on."];
    [alert setInformativeText:_refusal];
    [alert runModal];
    [self quits:YES];
}

static BOOL sameChildPartition(id wanted, NSString *partition) {
    if ([wanted isEqual:partition] || ([wanted isEqual:@"persist:"] && ![partition length])) return YES;
    NSLog(@"[host] window-open refused: partition differs from the opener's");
    return NO;
}

// Its preferences are worked out from its opener's and from what each hook of the app's gave (EHAccept.h `opener`). No answer
// allows nothing.
- (id<EHEngineView>)window:(EHWindow *)window open:(EHOpenRequest *)request answer:(id)reply {
    static NSString *const kind = @"window-open";
    if (![reply isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *answer = reply;
    if (![answer[@"action"] isEqual:@"allow"]) return nil;
    NSString *why = nil;
    NSDictionary *said = [answer[@"hooks"] isKindOfClass:[NSDictionary class]] ? answer[@"hooks"] : @{};
    NSMutableDictionary *hooks = [NSMutableDictionary dictionary];
    for (NSString *name in said) {
        NSDictionary *given = [self given:said[name] to:kind why:&why];
        if (!given) break;
        hooks[name] = given;
    }
    if (!why && ![window accepted]) why = @"its opener wasn't accepted";
    id<EHAccepted> accepted = why ? nil : [self accept:@{@"kind": kind, @"handlers": answer[@"handlers"] ?: @{}, @"explicit": @{},
        @"store": [NSNull null], @"preload": [NSNull null], @"decided": @[], @"opener": @{@"creation": [window accepted],
        @"features": [request features] ?: @{}, @"hooks": hooks, @"link": [request viaLink] ? @YES : @NO}} why:&why];
    if (!accepted) {
        NSLog(@"[host] window %ld: its page opens no window: %@", (long)[window windowId], why);
        return nil;
    }
    if (!_createsChildren) {
        // Preserve the external-browser behavior of the legacy test host.
        [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:[request url]]];
        return nil;
    }

    // A hook's partition can disappear when the opener's preferences are inherited.
    // Check both the request and its effective store before sharing a configuration.
    NSString *partition = [window partition];
    for (NSDictionary *given in [hooks allValues]) {
        NSDictionary *explicitPrefs = given[@"explicit"];
        for (id wanted in @[given[@"store"], explicitPrefs[@"partition"] ?: [NSNull null]]) {
            if (wanted == [NSNull null]) continue;
            if (!sameChildPartition(wanted, partition)) return nil;
        }
    }
    NSDictionary *preferences = [accepted preferences];
    if (!sameChildPartition(preferences[@"partition"], partition)) return nil;
    NSNumber *number = answer[@"childId"];
    if (![number isKindOfClass:[NSNumber class]] || CFGetTypeID((CFTypeRef)number) == CFBooleanGetTypeID() ||
        [number integerValue] <= 0 || ![number isEqual:@([number integerValue])] || _windows[number]) return nil;
    NSDictionary *options = answer[@"options"];
    if (![options isKindOfClass:[NSDictionary class]]) return nil;
    for (NSString *key in options) {
        if ([key isEqual:@"title"]) {
            if (![options[key] isKindOfClass:[NSString class]]) return nil;
        } else if ([@[@"width", @"height", @"show"] containsObject:key]) {
            if (![options[key] isKindOfClass:[NSNumber class]]) return nil;
        } else return nil;
    }
    NSString *own = nil;
    NSArray *scripts = [self preloadsFor:partition accepted:accepted own:&own];
    EHWindow *child = [[[EHWindow alloc] initWithId:[number integerValue] options:options preferences:preferences
        userAgent:_userAgent mainProcess:_mainProcess engine:_engine openRequest:request preloads:scripts] autorelease];
    if (!child) return nil;
    [child setAccepted:accepted];
    [child setOwnPreload:own];
    _windows[number] = child;
    [_acceptor creationWasMade:accepted];
    [_mainProcess emit:@"window.childCreated" payload:@{@"windowId": number, @"openerId": @([window windowId]),
        @"partition": partition, @"preferences": preferences, @"options": options, @"url": [request url], @"frameName": [request frameName] ?: @"",
        @"viaLink": @([request viaLink]), @"features": [request features] ?: @{}, @"state": [child lifecycleState]}];
    return [child page];
}

- (void)windowNameIsUnknown {
    if (_saidNoWindowName) return;
    _saidNoWindowName = YES;
    NSLog(@"[host] a page opens a window. If it gave the window a name, that isn't known here: setWindowOpenHandler gets an empty frameName");
    if ([_acceptor respondsToSelector:@selector(note:fields:)])
        [_acceptor note:@"entry-used" fields:@{@"entry": @"api:WebContents#setWindowOpenHandler"}];
}

// A JSON-encodable result or an EHIPCPayload, or nil with *error set.
- (id)resultForCommand:(NSString *)method payload:(NSDictionary *)payload error:(NSString **)error {

    // --- app ---
    if ([method isEqualToString:@"app.quit"]) {
        if (_refusal) return [NSNull null];         // endRefused, which has something to say first
        [self quits:YES];
        return [NSNull null];
    }
    if ([method isEqualToString:@"app.stays"]) {
        [self quits:NO];
        return [NSNull null];
    }
    if ([method isEqualToString:@"app.start"]) {
        NSString *(^willStart)(BOOL) = [[_willStart retain] autorelease];
        [self setWillStart:nil];
        NSString *why = _refusal ?: willStart ? willStart([payload[@"snapshot"] isEqual:@YES]) : @"The host didn't expect the app to start.";
        if (why && !_refusal) [self endBecause:why];
        return why ? refusedBecause(why) : @{};
    }
    if ([method isEqualToString:@"app.accept"]) return [self answerToUse:payload];
    if ([method isEqualToString:@"session.setPreloads"]) {
        if (!_sessionPreloads) _sessionPreloads = [[NSMutableDictionary alloc] init];
        _sessionPreloads[partitionOf(payload)] = payload[@"scripts"] ?: @[];
        for (EHWindow *window in [_windows allValues]) {
            if ([[window partition] isEqual:partitionOf(payload)]) [self givePreloadsTo:window];
        }
        return [NSNull null];
    }
    if ([method isEqualToString:@"process.accept"]) return [self acceptProcess:payload];
    if ([method isEqualToString:@"process.made"] || [method isEqualToString:@"process.notMade"]) {
        NSNumber *processId = @(EHPayloadInteger(payload, @"processId"));
        if (_processes[processId] && [method isEqualToString:@"process.made"]) [_acceptor creationWasMade:_processes[processId]];
        [_processes removeObjectForKey:processId];
        return [NSNull null];
    }
    if ([method isEqualToString:@"app.setName"]) {
        return [NSNull null];
    }
    if ([method isEqualToString:@"app.getPath"]) {
        return [self standardPathFor:payload[@"name"]];
    }
    if ([method isEqualToString:@"app.setBadge"]) {
        NSString *text = payload[@"text"];
        [[EHCurrentApplication() dockTile] setBadgeLabel:([text length] ? text : nil)];
        return [NSNull null];
    }
    if ([method isEqualToString:@"app.setAsDefaultProtocolClient"]) {
        NSString *scheme = payload[@"scheme"];
        NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
        if ([scheme length] && [bundleId length]) {
            OSStatus status = LSSetDefaultHandlerForURLScheme(
                (CFStringRef)scheme, (CFStringRef)bundleId);
            return @(status == noErr);
        }
        return @NO;
    }
    if ([method isEqualToString:@"app.focus"]) {
        [EHCurrentApplication() activateIgnoringOtherApps:YES];
        return [NSNull null];
    }

    // --- window ---
    if ([method isEqualToString:@"window.create"]) {
        if (EHSwitch("EH_DEBUG")) {
            id rawOptions = payload[@"options"];
            NSDictionary *o = @{};
            if ([rawOptions isKindOfClass:[NSDictionary class]]) o = rawOptions;
            NSLog(@"[host] window %@ options: frame=%@ titleBarStyle=%@ transparent=%@ "
                   "size=%@x%@ alwaysOnTop=%@", payload[@"windowId"],
                  o[@"frame"] ?: @"(unset)", o[@"titleBarStyle"] ?: @"(unset)",
                  o[@"transparent"] ?: @"(unset)", o[@"width"] ?: @"?", o[@"height"] ?: @"?",
                  o[@"alwaysOnTop"] ?: @"(unset)");
        }
        return [self createWindow:payload];
    }
    if ([method isEqualToString:@"window.loadURL"]) {
        NSString *url = payload[@"url"];
        // Debug override for the app's first window, to test a page directly.
        const char *override = EHSwitch("EH_START_URL");
        if (override && EHPayloadInteger(payload, @"windowId") == 1) {
            url = [NSString stringWithUTF8String:override];
            NSLog(@"[host] EH_START_URL overriding first window -> %@", url);
        }
        [[[self windowForPayload:payload] page] loadURL:url number:EHPayloadInteger(payload, @"loadId")];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.show"]) {
        EHWindow *window = [self windowForPayload:payload];
        if (window) [window bringForward];
        else [EHCurrentApplication() activateIgnoringOtherApps:YES];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.hide"]) {
        [[self windowForPayload:payload] hideWindow];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.close"]) {
        [[self windowForPayload:payload] closeAfterPage];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.answerUnload"]) {
        [[self windowForPayload:payload] answer:payload[@"requestId"] with:EHPayloadBool(payload, @"leaves")];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.answerPermission"]) {
        [[self windowForPayload:payload] answer:payload[@"requestId"] with:EHPayloadBool(payload, @"allow")];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.destroy"]) {   // as in Electron, the page isn't asked and isn't told
        [self closeWindow:[self windowForPayload:payload]];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.setBounds"]) {
        EHWindow *window = [self windowForPayload:payload];
        NSWindow *native = [window window];
        if (native) {
            // Bounds are the window's own rectangle, title bar included; the
            // content rectangle is asked for separately.
            BOOL contentRelative = EHPayloadBool(payload, @"content");
            NSRect updated = [native frame];
            if (contentRelative) {
                NSRect content = [native contentRectForFrameRect:updated];
                if (EHPayloadHasNumber(payload, @"width")) content.size.width = EHPayloadDouble(payload, @"width");
                if (EHPayloadHasNumber(payload, @"height")) content.size.height = EHPayloadDouble(payload, @"height");
                updated = [native frameRectForContentRect:content];
            } else {
                if (EHPayloadHasNumber(payload, @"width")) updated.size.width = EHPayloadDouble(payload, @"width");
                if (EHPayloadHasNumber(payload, @"height")) updated.size.height = EHPayloadDouble(payload, @"height");
            }
            // Cocoa's origin is bottom-left; Electron's bounds are top-left.
            if (EHPayloadHasNumber(payload, @"x")) updated.origin.x = EHPayloadDouble(payload, @"x");
            if (EHPayloadHasNumber(payload, @"y")) {
                CGFloat screenHeight = [[NSScreen mainScreen] frame].size.height;
                CGFloat top = EHPayloadDouble(payload, @"y");
                if (contentRelative)
                    top -= NSHeight(updated) - NSHeight([native contentRectForFrameRect:updated]);
                updated.origin.y = screenHeight - top - updated.size.height;
            }
            [native setFrame:updated display:YES];
        }
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.setAlwaysOnTop"]) {
        NSWindow *native = [[self windowForPayload:payload] window];
        [native setLevel:EHPayloadBool(payload, @"flag") ? NSFloatingWindowLevel : NSNormalWindowLevel];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.maximize"]) {
        [[[self windowForPayload:payload] window] zoom:nil];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.minimize"]) {
        [[[self windowForPayload:payload] window] miniaturize:nil];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.reload"]) {
        [[[self windowForPayload:payload] page] reloadIgnoringCache:NO];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.reloadIgnoringCache"]) {
        [[[self windowForPayload:payload] page] reloadIgnoringCache:YES];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.setUserAgent"]) {
        NSString *userAgent = payload[@"userAgent"];
        if ([userAgent length]) [[[self windowForPayload:payload] page] setUserAgent:userAgent];
        if (EHSwitch("EH_DEBUG")) NSLog(@"[host] user agent -> %@", userAgent);
        return [NSNull null];
    }
    // --- window state ---
    if ([method isEqualToString:@"window.state"]) {
        EHWindow *window = [self windowForPayload:payload];
        NSWindow *native = [window window];
        NSString *what = payload[@"what"];
        if (!native) return @NO;
        // Geometry, in the top-left origin the app side counts in.
        if ([what isEqualToString:@"getBounds"] || [what isEqualToString:@"getContentBounds"]) {
            NSRect frame = [native frame];
            // With the page covering the title bar there is no strip to
            // subtract: the content is the whole window.
            BOOL contentIsWholeWindow = [window hidesTitleBar];
            NSRect rect = ([what isEqualToString:@"getContentBounds"] && !contentIsWholeWindow)
                ? [native contentRectForFrameRect:frame] : frame;
            CGFloat screenHeight = [[NSScreen mainScreen] frame].size.height;
            return @{@"x": @(rect.origin.x),
                     @"y": @(screenHeight - NSMaxY(rect)),
                     @"width": @(rect.size.width), @"height": @(rect.size.height)};
        }
        if ([what isEqualToString:@"getMinimumSize"]) {
            NSSize size = [native contentMinSize];
            return @{@"width": @(size.width), @"height": @(size.height)};
        }
        if ([what isEqualToString:@"getMaximumSize"]) {
            NSSize size = [native contentMaxSize];
            return @{@"width": @(size.width >= FLT_MAX ? 0 : size.width),
                     @"height": @(size.height >= FLT_MAX ? 0 : size.height)};
        }
        if ([what isEqualToString:@"isVisible"]) return @([native isVisible]);
        if ([what isEqualToString:@"isFocused"]) return @([native isKeyWindow]);
        if ([what isEqualToString:@"isMinimized"]) return @([native isMiniaturized]);
        if ([what isEqualToString:@"isMaximized"]) return @([native isZoomed]);
        if ([what isEqualToString:@"isFullScreen"])
            return @(([native styleMask] & NSFullScreenWindowMask) != 0);
        if ([what isEqualToString:@"isFullScreenable"]) return @([window isFullScreenable]);
        if ([what isEqualToString:@"isResizable"])
            return @(([native styleMask] & NSResizableWindowMask) != 0);
        if ([what isEqualToString:@"isMovable"]) return @([native isMovable]);
        if ([what isEqualToString:@"isDocumentEdited"]) return @([native isDocumentEdited]);
        if ([what isEqualToString:@"isAlwaysOnTop"]) return @([native level] > NSNormalWindowLevel);
        if ([what isEqualToString:@"getOpacity"]) return @([native alphaValue]);
        if ([what isEqualToString:@"getTitle"]) return [native title] ?: @"";
        return @NO;
    }
    if ([method isEqualToString:@"window.command"]) {
        EHWindow *window = [self windowForPayload:payload];
        NSWindow *native = [window window];
        NSString *what = payload[@"what"];
        if (!native) return [NSNull null];
        if ([what isEqualToString:@"blur"]) [native resignKeyWindow];
        else if ([what isEqualToString:@"restore"]) [native deminiaturize:nil];
        else if ([what isEqualToString:@"unmaximize"]) [native zoom:nil];
        else if ([what isEqualToString:@"center"]) [native center];
        else if ([what isEqualToString:@"moveTop"]) [native orderFrontRegardless];
        else if ([what isEqualToString:@"flashFrame"]) [EHCurrentApplication() requestUserAttention:NSInformationalRequest];
        else if ([what isEqualToString:@"setFullScreen"]) {
            BOOL wanted = EHPayloadBool(payload, @"flag");
            BOOL current = ([native styleMask] & NSFullScreenWindowMask) != 0;
            if (wanted != current) [native toggleFullScreen:nil];
        }
        else if ([what isEqualToString:@"setFullScreenable"])
            [window setFullScreenable:EHPayloadBool(payload, @"flag")];
        else if ([what isEqualToString:@"setResizable"]) {
            NSUInteger mask = [native styleMask];
            if (EHPayloadBool(payload, @"flag")) mask |= NSResizableWindowMask;
            else mask &= ~NSResizableWindowMask;
            [native setStyleMask:mask];
        }
        else if ([what isEqualToString:@"setMovable"]) [native setMovable:EHPayloadBool(payload, @"flag")];
        else if ([what isEqualToString:@"setOpacity"]) [native setAlphaValue:EHPayloadDouble(payload, @"value")];
        else if ([what isEqualToString:@"setDocumentEdited"])
            [native setDocumentEdited:EHPayloadBool(payload, @"flag")];
        else if ([what isEqualToString:@"setRepresentedFilename"])
            [native setRepresentedFilename:payload[@"value"] ?: @""];
        else if ([what isEqualToString:@"setAspectRatio"]) {
            double ratio = EHPayloadDouble(payload, @"value");
            if (ratio > 0) [native setContentAspectRatio:NSMakeSize(ratio, 1)];
            else [native setContentResizeIncrements:NSMakeSize(1, 1)];
        }
        else if ([what isEqualToString:@"setMaximumSize"])
            [native setContentMaxSize:NSMakeSize(EHPayloadDouble(payload, @"width") ?: FLT_MAX,
                                                 EHPayloadDouble(payload, @"height") ?: FLT_MAX)];
        else if ([what isEqualToString:@"setMinimumSize"])
            [native setContentMinSize:NSMakeSize(EHPayloadDouble(payload, @"width"),
                                                 EHPayloadDouble(payload, @"height"))];
        else if ([what isEqualToString:@"setSkipTaskbar"]) { /* no taskbar on this platform */ }
        else if ([what isEqualToString:@"setVisibleOnAllWorkspaces"]) {
            NSUInteger behavior =
                [native collectionBehavior] & ~NSWindowCollectionBehaviorCanJoinAllSpaces;
            if (EHPayloadBool(payload, @"flag")) behavior |= NSWindowCollectionBehaviorCanJoinAllSpaces;
            [native setCollectionBehavior:behavior];
        }
        return [NSNull null];
    }

    // --- app ---
    if ([method isEqualToString:@"app.dock"]) {
        NSString *what = payload[@"what"];
        if ([what isEqualToString:@"bounce"]) {
            return @([EHCurrentApplication() requestUserAttention:EHPayloadBool(payload, @"critical")
                ? NSCriticalRequest : NSInformationalRequest]);
        }
        if ([what isEqualToString:@"cancelBounce"]) {
            [EHCurrentApplication() cancelUserAttentionRequest:EHPayloadInteger(payload, @"requestId")];
            return [NSNull null];
        }
        if ([what isEqualToString:@"setIcon"]) {
            NSImage *image = [[[NSImage alloc] initWithContentsOfFile:payload[@"path"] ?: @""] autorelease];
            if (image) [EHCurrentApplication() setApplicationIconImage:image];
            return [NSNull null];
        }
        if ([what isEqualToString:@"setMenu"]) {
            self.dockMenu = [self buildMenuFromTemplate:payload[@"template"]];
            return [NSNull null];
        }
        if ([what isEqualToString:@"hide"]) { [EHCurrentApplication() setActivationPolicy:NSApplicationActivationPolicyAccessory]; return [NSNull null]; }
        if ([what isEqualToString:@"show"]) { [EHCurrentApplication() setActivationPolicy:NSApplicationActivationPolicyRegular]; return [NSNull null]; }
        if ([what isEqualToString:@"isVisible"])
            return @([EHCurrentApplication() activationPolicy] == NSApplicationActivationPolicyRegular);
        return [NSNull null];
    }
    if ([method isEqualToString:@"app.isDefaultProtocolClient"]) {
        NSString *scheme = payload[@"scheme"] ?: @"";
        CFStringRef handler = LSCopyDefaultHandlerForURLScheme((CFStringRef)scheme);
        BOOL isDefault = handler && [(NSString *)handler
            caseInsensitiveCompare:[[NSBundle mainBundle] bundleIdentifier] ?: @""] == NSOrderedSame;
        if (handler) CFRelease(handler);
        return @(isDefault);
    }
    if ([method isEqualToString:@"app.getApplicationNameForProtocol"]) {
        NSURL *url = [NSURL URLWithString:payload[@"url"] ?: @""];
        if (!url) return @"";
        CFURLRef appURL = NULL;
        OSStatus status = LSGetApplicationForURL((CFURLRef)url, kLSRolesAll, NULL, &appURL);
        if (status != noErr || !appURL) return @"";
        NSString *name = [[NSFileManager defaultManager]
            displayNameAtPath:[(NSURL *)appURL path]];
        CFRelease(appURL);
        return name ?: @"";
    }
    if ([method isEqualToString:@"app.getLoginItemSettings"]) {
        return @{@"openAtLogin": @([self isLoginItemPresent]),
                 @"openAsHidden": @NO, @"wasOpenedAtLogin": @NO,
                 @"wasOpenedAsHidden": @NO, @"restoreState": @NO,
                 @"executableWillLaunchAtLogin": @([self isLoginItemPresent]),
                 @"launchItems": @[]};
    }
    if ([method isEqualToString:@"app.setLoginItemSettings"]) {
        [self setLoginItemPresent:EHPayloadBool(payload, @"openAtLogin")];
        return [NSNull null];
    }
    if ([method isEqualToString:@"shell.bounceDownload"]) {
        // Animates the file into the Dock's downloads stack.
        [[NSDistributedNotificationCenter defaultCenter]
            postNotificationName:@"com.apple.DownloadFileFinished"
                          object:payload[@"path"] ?: @""];
        return [NSNull null];
    }
    if ([method isEqualToString:@"app.recentDocuments"]) {
        NSString *what = payload[@"what"];
        if ([what isEqualToString:@"add"]) {
            NSURL *url = [NSURL fileURLWithPath:payload[@"path"] ?: @""];
            if (url) {
                NSDocumentController *documents = [NSDocumentController sharedDocumentController];
                [documents noteNewRecentDocumentURL:url];
            }
        } else if ([what isEqualToString:@"clear"]) {
            NSDocumentController *documents = [NSDocumentController sharedDocumentController];
            [documents clearRecentDocuments:nil];
        }
        return [NSNull null];
    }
    if ([method isEqualToString:@"app.hide"]) { [EHCurrentApplication() hide:nil]; return [NSNull null]; }
    if ([method isEqualToString:@"app.show"]) { [EHCurrentApplication() unhide:nil]; return [NSNull null]; }
    if ([method isEqualToString:@"app.isHidden"]) { return @([EHCurrentApplication() isHidden]); }
    if ([method isEqualToString:@"app.showAboutPanel"]) {
        [EHCurrentApplication() orderFrontStandardAboutPanel:nil];
        return [NSNull null];
    }
    if ([method isEqualToString:@"app.getFileIcon"]) {
        NSImage *icon = [[NSWorkspace sharedWorkspace] iconForFile:payload[@"path"] ?: @""];
        if (!icon) return @{@"png": @""};
        NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:[icon TIFFRepresentation]];
        NSData *png = [rep representationUsingType:NSPNGFileType properties:@{}];
        return @{@"png": png ? [png base64EncodedStringWithOptions:0] : @""};
    }
    if ([method isEqualToString:@"app.setActivationPolicy"]) {
        NSString *policy = payload[@"policy"];
        if ([policy isEqualToString:@"accessory"])
            [EHCurrentApplication() setActivationPolicy:NSApplicationActivationPolicyAccessory];
        else if ([policy isEqualToString:@"prohibited"])
            [EHCurrentApplication() setActivationPolicy:NSApplicationActivationPolicyProhibited];
        else
            [EHCurrentApplication() setActivationPolicy:NSApplicationActivationPolicyRegular];
        return [NSNull null];
    }

    // --- web contents operations ---
    if ([method isEqualToString:@"window.setZoomFactor"]) {
        [[[self windowForPayload:payload] page] setZoomFactor:[payload[@"factor"] floatValue] ?: 1.0];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.getZoomFactor"]) {
        // A float, which is how the app has always been sent it: 1.1 reads differently as a double.
        return @((float)[[[self windowForPayload:payload] page] zoomFactor]);
    }
    if ([method isEqualToString:@"window.stopFindInPage"]) {
        [[[self windowForPayload:payload] page] stopFind];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.editingCommand"]) {
        [[[self windowForPayload:payload] page] performEditingCommand:payload[@"command"]];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.getURL"]) {
        return @{@"url": [[[self windowForPayload:payload] page] currentURL] ?: @""};
    }
    if ([method isEqualToString:@"window.navigation"]) {
        id<EHEngineView> page = [[self windowForPayload:payload] page];
        NSString *what = payload[@"what"];
        // Stepping through history can restore a page without loading it
        // again, and then no navigation callback arrives. The back/forward
        // list knows where it moved to, so the answer carries the URL.
        if ([what isEqualToString:@"goBack"] || [what isEqualToString:@"goForward"]) {
            BOOL moved = [what isEqualToString:@"goBack"] ? [page goBack] : [page goForward];
            return @{@"ok": @(moved), @"url": [page historyURL] ?: @""};
        }
        if ([what isEqualToString:@"canGoBack"]) return @([page canGoBack]);
        if ([what isEqualToString:@"canGoForward"]) return @([page canGoForward]);
        if ([what isEqualToString:@"stop"]) {
            [page stop];
            return [NSNull null];
        }
        if ([what isEqualToString:@"clearHistory"]) {
            [page clearHistory];
            return [NSNull null];
        }
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.setBackgroundColor"]) {
        NSColor *color = [EHWindow colorFromCSS:payload[@"color"]];
        [[self windowForPayload:payload] setDeclaredBackgroundColor:color];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.setTitle"]) {
        [[[self windowForPayload:payload] window] setTitle:payload[@"title"] ?: @""];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.openDevTools"]) {
        return [NSNull null];   // Web Inspector is opened by the user via the context menu
    }

    // --- dialog ---
    if ([method isEqualToString:@"dialog.showMessageBox"]) {
        NSAlert *alert = [[[NSAlert alloc] init] autorelease];
        [alert setMessageText:payload[@"message"] ?: @""];
        if (payload[@"detail"]) [alert setInformativeText:payload[@"detail"]];
        NSString *type = payload[@"type"];
        if ([type isEqualToString:@"warning"]) [alert setAlertStyle:NSWarningAlertStyle];
        else if ([type isEqualToString:@"error"]) [alert setAlertStyle:NSCriticalAlertStyle];
        else [alert setAlertStyle:NSInformationalAlertStyle];
        if (payload[@"icon"]) {
            NSImage *icon = [self imageFromPayload:payload[@"icon"]];
            if (icon) [alert setIcon:icon];
        }
        NSArray *buttons = payload[@"buttons"];
        if ([buttons count] == 0) buttons = @[@"OK"];
        // Cocoa always makes the first button the default one, so the buttons
        // are added starting from the app's chosen default and the click is
        // mapped back to the app's own ordering afterwards.
        NSInteger defaultId = EHPayloadHasNumber(payload, @"defaultId") ? EHPayloadInteger(payload, @"defaultId") : 0;
        if (defaultId < 0 || defaultId >= (NSInteger)[buttons count]) defaultId = 0;
        NSMutableArray *order = [NSMutableArray array];
        [order addObject:@(defaultId)];
        for (NSUInteger i = 0; i < [buttons count]; i++)
            if ((NSInteger)i != defaultId) [order addObject:@(i)];
        for (NSNumber *index in order) {
            [alert addButtonWithTitle:buttons[[index unsignedIntegerValue]]];
        }
        NSInteger cancelId = EHPayloadHasNumber(payload, @"cancelId") ? EHPayloadInteger(payload, @"cancelId") : -1;
        if (cancelId >= 0 && cancelId < (NSInteger)[buttons count]) {
            NSUInteger slot = [order indexOfObject:@(cancelId)];
            if (slot != NSNotFound) [[[alert buttons] objectAtIndex:slot] setKeyEquivalent:@"\033"];
        }
        if (payload[@"checkboxLabel"]) {
            [alert setShowsSuppressionButton:YES];
            [[alert suppressionButton] setTitle:payload[@"checkboxLabel"]];
            [[alert suppressionButton] setState:
                EHPayloadBool(payload, @"checkboxChecked") ? NSOnState : NSOffState];
        }
        NSWindow *parent = [[self windowForPayload:payload] window];
        NSInteger clicked;
        if (parent) {
            [alert beginSheetModalForWindow:parent modalDelegate:self
                             didEndSelector:@selector(sheetDidEnd:returnCode:contextInfo:)
                                contextInfo:NULL];
            clicked = [EHCurrentApplication() runModalForWindow:[alert window]];
        } else {
            clicked = [alert runModal];
        }
        NSInteger slot = clicked - NSAlertFirstButtonReturn;
        NSInteger response = (slot >= 0 && slot < (NSInteger)[order count]) ?
            [order[slot] integerValue] : 0;
        return @{@"response": @(response),
                 @"checkboxChecked": @([alert showsSuppressionButton] &&
                                       [[alert suppressionButton] state] == NSOnState)};
    }
    if ([method isEqualToString:@"dialog.showOpenDialog"]) {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        NSArray *properties = payload[@"properties"] ?: @[];
        BOOL wantsDirectories = [properties containsObject:@"openDirectory"];
        [panel setCanChooseFiles:!wantsDirectories || [properties containsObject:@"openFile"]];
        [panel setCanChooseDirectories:wantsDirectories];
        [panel setAllowsMultipleSelection:[properties containsObject:@"multiSelections"]];
        [panel setShowsHiddenFiles:[properties containsObject:@"showHiddenFiles"]];
        [panel setCanCreateDirectories:[properties containsObject:@"createDirectory"]];
        [panel setTreatsFilePackagesAsDirectories:
            [properties containsObject:@"treatPackageAsDirectory"]];
        [panel setResolvesAliases:![properties containsObject:@"noResolveAliases"]];
        [self applyDialogOptions:payload toPanel:panel];
        NSMutableArray *paths = [NSMutableArray array];
        BOOL ok = [self runPanel:panel forPayload:payload] == NSFileHandlingPanelOKButton;
        if (ok) for (NSURL *url in [panel URLs]) {
            [paths addObject:[url path]];
        }
        return @{@"canceled": @(!ok), @"filePaths": paths};
    }
    if ([method isEqualToString:@"dialog.showSaveDialog"]) {
        NSSavePanel *panel = [NSSavePanel savePanel];
        NSString *defaultPath = payload[@"defaultPath"];
        if ([defaultPath length]) {
            BOOL isDirectory = NO;
            [[NSFileManager defaultManager] fileExistsAtPath:defaultPath isDirectory:&isDirectory];
            if (isDirectory) {
                [panel setDirectoryURL:[NSURL fileURLWithPath:defaultPath]];
            } else {
                [panel setNameFieldStringValue:[defaultPath lastPathComponent]];
                NSString *parent = [defaultPath stringByDeletingLastPathComponent];
                if ([parent length] > 1)
                    [panel setDirectoryURL:[NSURL fileURLWithPath:parent]];
            }
        }
        if (payload[@"nameFieldLabel"]) [panel setNameFieldLabel:payload[@"nameFieldLabel"]];
        if (EHPayloadHasNumber(payload, @"showsTagField")) [panel setShowsTagField:EHPayloadBool(payload, @"showsTagField")];
        NSArray *properties = payload[@"properties"] ?: @[];
        [panel setCanCreateDirectories:![properties containsObject:@"dontAddToRecent"]];
        [panel setShowsHiddenFiles:[properties containsObject:@"showHiddenFiles"]];
        [panel setTreatsFilePackagesAsDirectories:
            [properties containsObject:@"treatPackageAsDirectory"]];
        [panel setAllowsOtherFileTypes:YES];
        [self applyDialogOptions:payload toPanel:panel];
        BOOL ok = [self runPanel:panel forPayload:payload] == NSFileHandlingPanelOKButton;
        return @{@"canceled": @(!ok), @"filePath": ok ? [[panel URL] path] : @""};
    }
    if ([method isEqualToString:@"dialog.showCertificateTrustDialog"]) {
        SecTrustRef trust = [self trustForCertificatePEM:payload[@"certificate"]];
        if (!trust) return @{};
        // The framework is not linked, so it is brought in on first use.
        if (!NSClassFromString(@"SFCertificateTrustPanel"))
            [[NSBundle bundleWithPath:@"/System/Library/Frameworks/SecurityInterface.framework"] load];
        Class panelClass = NSClassFromString(@"SFCertificateTrustPanel");
        if (!panelClass) { CFRelease(trust); return @{}; }
        SFCertificateTrustPanel *panel = [panelClass sharedCertificateTrustPanel];
        NSWindow *parent = [[self windowForPayload:payload] window];
        NSString *message = payload[@"message"] ?: @"";
        if (parent) {
            [panel beginSheetForWindow:parent modalDelegate:self
                        didEndSelector:@selector(sheetDidEnd:returnCode:contextInfo:)
                           contextInfo:NULL trust:trust message:message];
            [EHCurrentApplication() runModalForWindow:panel];
        } else {
            [panel runModalForTrust:trust message:message];
        }
        CFRelease(trust);
        return @{};
    }

    if ([method isEqualToString:@"app.getAccessibility"]) {
        // A screen reader running is what Electron reports as accessibility
        // support being enabled.
        CFPropertyListRef voiceOver = CFPreferencesCopyAppValue(
            CFSTR("voiceOverOnOffKey"), CFSTR("com.apple.universalaccess"));
        BOOL enabled = voiceOver && CFGetTypeID(voiceOver) == CFBooleanGetTypeID() &&
            CFBooleanGetValue((CFBooleanRef)voiceOver);
        if (voiceOver) CFRelease(voiceOver);
        return @{@"enabled": @(enabled || AXIsProcessTrusted())};
    }
    if ([method isEqualToString:@"app.getLocale"]) {
        NSLocale *locale = [NSLocale currentLocale];
        NSString *language = [[NSLocale preferredLanguages] firstObject] ?: @"en";
        return @{
            @"locale": language,
            @"countryCode": [locale objectForKey:NSLocaleCountryCode] ?: @"US",
            @"systemVersion": [[NSProcessInfo processInfo] operatingSystemVersionString] ?: @"",
        };
    }

    // --- window effects ---
    if ([method isEqualToString:@"window.setVibrancy"]) {
        NSWindow *window = [[self windowForPayload:payload] window];
        if (!window) return [NSNull null];
        NSString *kind = payload[@"type"];
        // This OS has no visual effect view; the blur behind a window is set
        // through the window server directly, which is how it was done before
        // one existed.
        CGSConnectionID connection = CGSMainConnectionID();
        if (![kind isKindOfClass:[NSString class]] || ![kind length]) {
            CGSSetWindowBackgroundBlurRadius(connection, [window windowNumber], 0);
            [window setOpaque:YES];
            [window setBackgroundColor:[NSColor windowBackgroundColor]];
            return [NSNull null];
        }
        [window setOpaque:NO];
        [window setBackgroundColor:[[NSColor windowBackgroundColor] colorWithAlphaComponent:0.85]];
        CGSSetWindowBackgroundBlurRadius(connection, [window windowNumber],
                                         [kind hasPrefix:@"dark"] ? 30 : 20);
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.setSpellChecking"]) {
        [[[self windowForPayload:payload] page] setSpellChecking:EHPayloadBool(payload, @"enabled")];
        return [NSNull null];
    }
    if ([method isEqualToString:@"window.goToIndex"]) {
        id<EHEngineView> page = [[self windowForPayload:payload] page];
        [page goToIndex:EHPayloadInteger(payload, @"index")];
        return @{@"url": [page historyURL] ?: @""};
    }
    if ([method isEqualToString:@"window.reloadRenderer"]) {
        [[[self windowForPayload:payload] page] reloadInFreshPage];
        return [NSNull null];
    }
    if ([method isEqualToString:@"menu.popup"]) {
        NSMenu *menu = [self buildMenuFromTemplate:payload[@"template"]];
        EHWindow *window = [self windowForPayload:payload];
        NSView *view = [[window window] contentView];
        NSPoint where;
        if (payload[@"x"] && view) {
            where = NSMakePoint(EHPayloadDouble(payload, @"x"),
                                NSHeight([view bounds]) - EHPayloadDouble(payload, @"y"));
        } else if (view) {
            NSPoint mouse = [[window window] mouseLocationOutsideOfEventStream];
            where = [view convertPoint:mouse fromView:nil];
        } else {
            where = NSZeroPoint;
        }

        [_popupMenu release];
        _popupMenu = [menu retain];
        _popupCancelled = NO;
        NSView *anchorView = [view retain];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!_popupCancelled) {
                if (anchorView) [menu popUpMenuPositioningItem:nil atLocation:where inView:anchorView];
                else [menu popUpMenuPositioningItem:nil
                                         atLocation:[NSEvent mouseLocation] inView:nil];
            }
            [anchorView release];
        });
        return [NSNull null];
    }
    if ([method isEqualToString:@"menu.closePopup"]) {
        _popupCancelled = YES;
        [_popupMenu cancelTracking];
        return [NSNull null];
    }
    if ([method isEqualToString:@"app.relaunch"]) {
        // The replacement waits for this process to go away before starting the
        // bundle again, so the two never overlap.
        NSString *bundlePath = [[NSBundle mainBundle] bundlePath];
        NSString *script = [NSString stringWithFormat:
            @"while kill -0 %d 2>/dev/null; do sleep 0.2; done; /usr/bin/open %@",
            getpid(), [self shellQuoted:bundlePath]];
        [NSTask launchedTaskWithLaunchPath:@"/bin/sh" arguments:@[@"-c", script]];
        return [NSNull null];
    }

    // --- StoreKit ---
    if ([method isEqualToString:@"storeKit.canMakePayments"]) {
        // A bundle distributed outside the Mac App Store has no store account
        // behind it, which is what the receipt says.
        Class queueClass = NSClassFromString(@"SKPaymentQueue");
        if (!queueClass)
            [[NSBundle bundleWithPath:@"/System/Library/Frameworks/StoreKit.framework"] load];
        queueClass = NSClassFromString(@"SKPaymentQueue");
        if (!queueClass) return @NO;
        BOOL (*canMakePayments)(id, SEL) = (BOOL (*)(id, SEL))objc_msgSend;
        BOOL canPay = canMakePayments(queueClass, @selector(canMakePayments));
        NSURL *receipt = [[NSBundle mainBundle] appStoreReceiptURL];
        return @(canPay && receipt &&
                 [[NSFileManager defaultManager] fileExistsAtPath:[receipt path]]);
    }
    if ([method isEqualToString:@"storeKit.getReceiptURL"]) {
        return [[[NSBundle mainBundle] appStoreReceiptURL] absoluteString] ?: @"";
    }

    // Fetches a stylesheet the page is not allowed to read itself, so its
    // drag-region declarations can still be translated. Runs off the main
    // thread, so a slow server cannot stall the interface.
    if ([method isEqualToString:@"css.fetch"]) {
        NSURL *url = [NSURL URLWithString:payload[@"url"] ?: @""];
        if (!url) return @{@"text": @""};
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
            cachePolicy:NSURLRequestReturnCacheDataElseLoad timeoutInterval:15];
        NSData *data = [NSURLConnection sendSynchronousRequest:request
                                            returningResponse:NULL error:NULL];
        if (!data) return @{@"text": @""};
        NSString *text = [[[NSString alloc] initWithData:data
                                                encoding:NSUTF8StringEncoding] autorelease];
        return @{@"text": text ?: @""};
    }

    // --- share menu ---
    if ([method isEqualToString:@"share.showPicker"]) {
        NSMutableArray *items = [NSMutableArray array];
        id rawTexts = payload[@"texts"];
        if ([rawTexts isKindOfClass:[NSArray class]]) {
            NSArray *texts = rawTexts;
            for (NSString *text in texts) {
                if ([text isKindOfClass:[NSString class]]) [items addObject:text];
            }
        }
        id rawURLs = payload[@"urls"];
        if ([rawURLs isKindOfClass:[NSArray class]]) {
            NSArray *urls = rawURLs;
            for (NSString *url in urls) {
                if (![url isKindOfClass:[NSString class]]) continue;
                NSURL *parsed = [NSURL URLWithString:url];
                if (parsed) [items addObject:parsed];
            }
        }
        id rawFilePaths = payload[@"filePaths"];
        if ([rawFilePaths isKindOfClass:[NSArray class]]) {
            NSArray *filePaths = rawFilePaths;
            for (NSString *file in filePaths) {
                if (![file isKindOfClass:[NSString class]]) continue;
                [items addObject:[NSURL fileURLWithPath:file]];
            }
        }
        if (![items count]) return [NSNull null];

        NSSharingServicePicker *picker =
            [[[NSSharingServicePicker alloc] initWithItems:items] autorelease];
        NSWindow *window = [[self windowForPayload:payload] window];
        NSView *anchorView = [window contentView];
        if (!anchorView) return [NSNull null];
        NSRect box = payload[@"x"] ?
            NSMakeRect(EHPayloadDouble(payload, @"x"),
                       NSHeight([anchorView bounds]) - EHPayloadDouble(payload, @"y"), 1, 1) :
            NSMakeRect(NSMidX([anchorView bounds]), NSMidY([anchorView bounds]), 1, 1);
        [picker showRelativeToRect:box ofView:anchorView preferredEdge:NSMinYEdge];
        return [NSNull null];
    }

    // --- views hosted inside a window ---
    if ([method isEqualToString:@"view.setBounds"]) {
        EHWindow *view = [self windowForPayload:payload];
        NSView *webView = [[view page] view];
        NSView *parent = [webView superview];
        if (!parent) return [NSNull null];
        // Bounds arrive in the top-left origin the app side works in.
        CGFloat height = EHPayloadDouble(payload, @"height");
        NSRect frame = NSMakeRect(EHPayloadDouble(payload, @"x"),
                                  NSHeight([parent bounds]) - EHPayloadDouble(payload, @"y") - height,
                                  EHPayloadDouble(payload, @"width"), height);
        [webView setFrame:frame];
        return [NSNull null];
    }
    if ([method isEqualToString:@"view.getBounds"]) {
        NSView *webView = [[[self windowForPayload:payload] page] view];
        NSView *parent = [webView superview];
        NSRect frame = [webView frame];
        return @{@"x": @(frame.origin.x),
                 @"y": @(parent ? NSHeight([parent bounds]) - NSMaxY(frame) : frame.origin.y),
                 @"width": @(frame.size.width), @"height": @(frame.size.height)};
    }
    if ([method isEqualToString:@"view.setAutoResize"]) {
        NSView *webView = [[[self windowForPayload:payload] page] view];
        NSUInteger mask = NSViewNotSizable;
        if (EHPayloadBool(payload, @"width")) mask |= NSViewWidthSizable;
        if (EHPayloadBool(payload, @"height")) mask |= NSViewHeightSizable;
        if (EHPayloadBool(payload, @"horizontal")) mask |= NSViewMinXMargin | NSViewMaxXMargin;
        if (EHPayloadBool(payload, @"vertical")) mask |= NSViewMinYMargin | NSViewMaxYMargin;
        [webView setAutoresizingMask:mask];
        return [NSNull null];
    }
    if ([method isEqualToString:@"view.removeFromWindow"]) {
        [[[[self windowForPayload:payload] page] view] removeFromSuperview];
        return [NSNull null];
    }
    if ([method isEqualToString:@"view.addToWindow"]) {
        EHWindow *view = [self windowWithId:EHPayloadInteger(payload, @"viewId")];
        EHWindow *host = [self windowForPayload:payload];
        if (view && host) {
            NSView *content = [[host window] contentView];
            [content addSubview:[[view page] view]];
        }
        return [NSNull null];
    }

    // --- desktopCapturer ---
    if ([method isEqualToString:@"desktop.getSources"]) {
        NSArray *types = payload[@"types"] ?: @[@"screen"];
        NSSize thumbnail = NSMakeSize(
            EHPayloadDouble(payload, @"thumbnailWidth") ?: 150,
            EHPayloadDouble(payload, @"thumbnailHeight") ?: 150);
        NSMutableArray *sources = [NSMutableArray array];

        if ([types containsObject:@"screen"]) {
            CGDirectDisplayID displays[16];
            uint32_t count = 0;
            CGGetActiveDisplayList(16, displays, &count);
            for (uint32_t i = 0; i < count; i++) {
                CGImageRef shot = CGDisplayCreateImage(displays[i]);
                [sources addObject:@{
                    @"id": [NSString stringWithFormat:@"screen:%u:0", displays[i]],
                    @"name": count == 1 ? @"Entire Screen"
                                        : [NSString stringWithFormat:@"Screen %u", i + 1],
                    @"display_id": [NSString stringWithFormat:@"%u", displays[i]],
                    @"thumbnail": [self encodeImage:shot fitting:thumbnail] ?: @"",
                    @"appIcon": @"",
                }];
                if (shot) CGImageRelease(shot);
            }
        }

        if ([types containsObject:@"window"]) {
            CFArrayRef listing = CGWindowListCopyWindowInfo(
                kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
            for (NSDictionary *entry in (NSArray *)listing) {
                // Menu bars, the dock and other chrome sit in the layers above
                // ordinary windows and are not capture sources.
                if ([entry[(NSString *)kCGWindowLayer] integerValue] != 0) continue;
                NSNumber *number = entry[(NSString *)kCGWindowNumber];
                NSString *title = entry[(NSString *)kCGWindowName];
                NSString *owner = entry[(NSString *)kCGWindowOwnerName] ?: @"";
                CGImageRef shot = CGWindowListCreateImage(CGRectNull,
                    kCGWindowListOptionIncludingWindow, [number unsignedIntValue],
                    kCGWindowImageBoundsIgnoreFraming);
                [sources addObject:@{
                    @"id": [NSString stringWithFormat:@"window:%@:0", number],
                    @"name": [title length] ? title : owner,
                    @"display_id": @"",
                    @"thumbnail": [self encodeImage:shot fitting:thumbnail] ?: @"",
                    @"appIcon": [self encodeApplicationIconFor:
                        entry[(NSString *)kCGWindowOwnerPID]] ?: @"",
                }];
                if (shot) CGImageRelease(shot);
            }
            if (listing) CFRelease(listing);
        }
        return @{@"sources": sources};
    }
    if ([method isEqualToString:@"desktop.capture"]) {
        NSString *sourceId = payload[@"sourceId"] ?: @"";
        NSArray *parts = [sourceId componentsSeparatedByString:@":"];
        if ([parts count] < 2) return @{@"png": @""};
        CGImageRef shot = NULL;
        if ([parts[0] isEqualToString:@"screen"])
            shot = CGDisplayCreateImage((CGDirectDisplayID)[parts[1] intValue]);
        else
            shot = CGWindowListCreateImage(CGRectNull, kCGWindowListOptionIncludingWindow,
                (CGWindowID)[parts[1] intValue], kCGWindowImageBoundsIgnoreFraming);
        NSString *encoded = [self encodeImage:shot fitting:NSZeroSize];
        if (shot) CGImageRelease(shot);
        return @{@"png": encoded ?: @""};
    }

    // --- webRequest ---
    if ([method isEqualToString:@"webRequest.setFilters"]) {
        if (!_webRequestFilters) _webRequestFilters = [[NSMutableDictionary alloc] init];
        NSString *stage = payload[@"stage"] ?: @"";
        NSArray *patterns = payload[@"patterns"];
        NSMutableDictionary *its = _webRequestFilters[partitionOf(payload)] ?: [NSMutableDictionary dictionary];
        _webRequestFilters[partitionOf(payload)] = its;
        if ([patterns isKindOfClass:[NSArray class]]) its[stage] = patterns;
        else [its removeObjectForKey:stage];
        return @{};
    }

    // --- menu ---
    if ([method isEqualToString:@"menu.setApplicationMenu"]) {
        NSArray *template = payload[@"template"];
        NSMenu *menu = [self buildMenuFromTemplate:template];
        if (EHSwitch("EH_DEBUG")) {
            NSMutableArray *shape = [NSMutableArray array];
            for (NSDictionary *entry in template) {
                [shape addObject:[NSString stringWithFormat:@"%@(sub=%@)", entry[@"label"],
                    [entry[@"submenu"] isKindOfClass:[NSArray class]] ?
                        @([entry[@"submenu"] count]) : @"none"]];
            }
            NSLog(@"[host] menu template: %@ -> NSMenu with %ld items",
                  [shape componentsJoinedByString:@", "], (long)[menu numberOfItems]);
        }
        [EHCurrentApplication() setMainMenu:menu];
        [self fullScreenStateChanged:nil];
        return [NSNull null];
    }

    // --- shell / clipboard ---
    if ([method isEqualToString:@"shell.openExternal"]) {
        NSURL *url = [NSURL URLWithString:payload[@"url"]];
        if (url) [[NSWorkspace sharedWorkspace] openURL:url];
        return [NSNull null];
    }
    if ([method isEqualToString:@"shell.showItemInFolder"]) {
        [[NSWorkspace sharedWorkspace] selectFile:payload[@"path"] inFileViewerRootedAtPath:@""];
        return [NSNull null];
    }
    if ([method isEqualToString:@"shell.beep"]) { NSBeep(); return [NSNull null]; }
    if ([method isEqualToString:@"clipboard.read"]) {
        NSPasteboard *board = [self pasteboardNamed:payload[@"pasteboard"]];
        NSString *what = payload[@"what"];
        if ([what isEqualToString:@"text"])
            return [board stringForType:NSPasteboardTypeString] ?: @"";
        if ([what isEqualToString:@"html"])
            return [board stringForType:NSPasteboardTypeHTML] ?: @"";
        if ([what isEqualToString:@"rtf"]) {
            NSData *rtf = [board dataForType:NSPasteboardTypeRTF];
            return rtf ? [rtf base64EncodedStringWithOptions:0] : @"";
        }
        if ([what isEqualToString:@"image"]) {
            NSData *data = [board dataForType:NSPasteboardTypePNG];
            if (!data) {
                NSData *tiff = [board dataForType:NSPasteboardTypeTIFF];
                if (tiff) {
                    NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
                    data = [rep representationUsingType:NSPNGFileType properties:@{}];
                }
            }
            return data ? [data base64EncodedStringWithOptions:0] : @"";
        }
        if ([what isEqualToString:@"bookmark"]) {
            NSString *url = [board stringForType:@"public.url"] ?: @"";
            return @{@"title": [board stringForType:@"public.url-name"] ?: @"", @"url": url};
        }
        if ([what isEqualToString:@"formats"]) {
            NSMutableArray *formats = [NSMutableArray array];
            for (NSString *type in [board types]) { [formats addObject:type]; }
            return formats;
        }
        if ([what isEqualToString:@"custom"])
            return [board stringForType:payload[@"format"] ?: @""] ?: @"";
        return @"";
    }
    if ([method isEqualToString:@"clipboard.write"]) {
        NSPasteboard *board = [self pasteboardNamed:payload[@"pasteboard"]];
        if (!EHPayloadBool(payload, @"append")) [board clearContents];
        NSDictionary *data = payload[@"data"];
        if ([data[@"text"] isKindOfClass:[NSString class]])
            [board setString:data[@"text"] forType:NSPasteboardTypeString];
        if ([data[@"html"] isKindOfClass:[NSString class]])
            [board setString:data[@"html"] forType:NSPasteboardTypeHTML];
        if ([data[@"rtf"] isKindOfClass:[NSString class]]) {
            NSData *rtf = [[[NSData alloc] initWithBase64EncodedString:data[@"rtf"]
                                                               options:0] autorelease];
            if (rtf) [board setData:rtf forType:NSPasteboardTypeRTF];
        }
        if ([data[@"image"] isKindOfClass:[NSString class]]) {
            NSData *png = [[[NSData alloc] initWithBase64EncodedString:data[@"image"]
                                                              options:0] autorelease];
            if (png) [board setData:png forType:NSPasteboardTypePNG];
        }
        if ([data[@"bookmark"] isKindOfClass:[NSString class]])
            [board setString:data[@"bookmark"] forType:@"public.url"];
        NSDictionary *custom = data[@"custom"];
        if ([custom isKindOfClass:[NSDictionary class]]) {
            for (NSString *format in custom) { [board setString:custom[format] forType:format]; }
        }
        return [NSNull null];
    }
    if ([method isEqualToString:@"clipboard.clear"]) {
        [[self pasteboardNamed:payload[@"pasteboard"]] clearContents];
        return [NSNull null];
    }
    if ([method isEqualToString:@"clipboard.has"]) {
        NSPasteboard *board = [self pasteboardNamed:payload[@"pasteboard"]];
        return @([[board types] containsObject:payload[@"format"] ?: @""]);
    }

    // --- safe storage ---
    if ([method isEqualToString:@"safeStorage.isAvailable"]) {
        return @([self safeStorageKey] != nil);
    }
    if ([method isEqualToString:@"safeStorage.encrypt"]) {
        NSData *encrypted = [self encryptString:payload[@"text"] ?: @""];
        return encrypted ? [encrypted base64EncodedStringWithOptions:0] : @"";
    }
    if ([method isEqualToString:@"safeStorage.decrypt"]) {
        NSData *blob = [[[NSData alloc] initWithBase64EncodedString:payload[@"data"] ?: @""
                                                            options:0] autorelease];
        return [self decryptData:blob] ?: @"";
    }

    // --- power ---
    if ([method isEqualToString:@"power.getSystemIdleTime"]) {
        CFTimeInterval idle = CGEventSourceSecondsSinceLastEventType(
            kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType);
        return @((NSInteger)idle);
    }
    if ([method isEqualToString:@"power.isOnBatteryPower"]) {
        CFTypeRef info = IOPSCopyPowerSourcesInfo();
        BOOL onBattery = NO;
        if (info) {
            CFStringRef source = IOPSGetProvidingPowerSourceType(info);
            // IOPSGetProvidingPowerSourceType reports "Battery Power" or "AC Power".
            onBattery = source && CFEqual(source, CFSTR("Battery Power"));
            CFRelease(info);
        }
        return @(onBattery);
    }
    if ([method isEqualToString:@"power.getThermalState"]) {
        // This OS predates NSProcessInfo's thermal state, but the power manager
        // reports how far the CPU is being throttled, which is the same signal.
        CFDictionaryRef status = NULL;
        NSInteger speedLimit = 100;
        if (IOPMCopyCPUPowerStatus(&status) == kIOReturnSuccess && status) {
            NSNumber *limit = (NSNumber *)CFDictionaryGetValue(status, CFSTR("CPU_Speed_Limit"));
            if (limit) speedLimit = [limit integerValue];
            CFRelease(status);
        }
        if (speedLimit >= 100) return @"nominal";
        if (speedLimit >= 75) return @"fair";
        if (speedLimit >= 50) return @"serious";
        return @"critical";
    }
    if ([method isEqualToString:@"power.startBlocker"]) {
        BOOL preventDisplaySleep = [payload[@"type"] isEqualToString:@"prevent-display-sleep"];
        IOPMAssertionID assertion = kIOPMNullAssertionID;
        CFStringRef assertionType = preventDisplaySleep
            ? kIOPMAssertionTypeNoDisplaySleep : kIOPMAssertionTypeNoIdleSleep;
        IOReturn result = IOPMAssertionCreateWithName(assertionType, kIOPMAssertionLevelOn,
            CFSTR("Electron app requested that sleep be prevented"), &assertion);
        if (result != kIOReturnSuccess) return @(-1);
        NSNumber *blockerId = @(_nextBlockerId++);
        _powerBlockers[blockerId] = @(assertion);
        return blockerId;
    }
    if ([method isEqualToString:@"power.stopBlocker"]) {
        NSNumber *blockerId = @(EHPayloadInteger(payload, @"blockerId"));
        NSNumber *assertion = _powerBlockers[blockerId];
        if (assertion) {
            IOPMAssertionRelease((IOPMAssertionID)[assertion unsignedIntValue]);
            [_powerBlockers removeObjectForKey:blockerId];
        }
        return [NSNull null];
    }

    // --- system preferences ---
    if ([method isEqualToString:@"systemPreferences.getUserDefault"]) {
        id value = [[NSUserDefaults standardUserDefaults] objectForKey:payload[@"key"] ?: @""];
        NSString *type = payload[@"type"];
        if ([type isEqualToString:@"boolean"]) return @([value boolValue]);
        if ([type isEqualToString:@"integer"]) return @([value integerValue]);
        if ([type isEqualToString:@"float"] || [type isEqualToString:@"double"])
            return @([value doubleValue]);
        if ([value isKindOfClass:[NSString class]] || [value isKindOfClass:[NSNumber class]] ||
            [value isKindOfClass:[NSArray class]] || [value isKindOfClass:[NSDictionary class]])
            return value;
        return value ? [value description] : @"";
    }
    if ([method isEqualToString:@"systemPreferences.setUserDefault"]) {
        [[NSUserDefaults standardUserDefaults] setObject:payload[@"value"]
                                                  forKey:payload[@"key"] ?: @""];
        return [NSNull null];
    }
    if ([method isEqualToString:@"systemPreferences.removeUserDefault"]) {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:payload[@"key"] ?: @""];
        return [NSNull null];
    }
    if ([method isEqualToString:@"systemPreferences.getAccentColor"]) {
        NSColor *accent = [[NSColor selectedControlColor]
            colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
        if (!accent) return @"007affff";
        return [NSString stringWithFormat:@"%02x%02x%02x%02x",
                (unsigned)([accent redComponent] * 255), (unsigned)([accent greenComponent] * 255),
                (unsigned)([accent blueComponent] * 255), (unsigned)([accent alphaComponent] * 255)];
    }
    if ([method isEqualToString:@"systemPreferences.getColor"]) {
        NSDictionary *colors = @{
            @"control-background": [NSColor controlBackgroundColor],
            @"control": [NSColor controlColor], @"control-text": [NSColor controlTextColor],
            @"disabled-control-text": [NSColor disabledControlTextColor],
            @"highlight": [NSColor highlightColor], @"selected-text": [NSColor selectedTextColor],
            @"selected-text-background": [NSColor selectedTextBackgroundColor],
            @"text": [NSColor textColor], @"window-background": [NSColor windowBackgroundColor],
            @"window-text": [NSColor windowFrameTextColor],
            @"link": [NSColor blueColor], @"header": [NSColor headerColor],
            @"grid": [NSColor gridColor], @"shadow": [NSColor shadowColor]};
        NSColor *color = [colors[payload[@"name"] ?: @""]
            colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
        if (!color) return @"#000000";
        return [NSString stringWithFormat:@"#%02x%02x%02x",
                (unsigned)([color redComponent] * 255), (unsigned)([color greenComponent] * 255),
                (unsigned)([color blueComponent] * 255)];
    }
    if ([method isEqualToString:@"systemPreferences.subscribeNotification"]) {
        NSString *name = payload[@"name"];
        if ([name length]) {
            [[NSDistributedNotificationCenter defaultCenter]
                addObserver:self selector:@selector(distributedNotification:)
                       name:name object:nil];
        }
        return @(EHPayloadInteger(payload, @"subscriptionId"));
    }

    // --- shell ---
    if ([method isEqualToString:@"shell.trashItem"]) {
        NSString *path = payload[@"path"] ?: @"";
        NSInteger tag = 0;
        BOOL ok = [[NSWorkspace sharedWorkspace]
            performFileOperation:NSWorkspaceRecycleOperation
                          source:[path stringByDeletingLastPathComponent]
                     destination:@""
                           files:@[[path lastPathComponent]]
                             tag:&tag];
        return @(ok && tag == 0);
    }
    if ([method isEqualToString:@"shell.openPath"]) {
        BOOL ok = [[NSWorkspace sharedWorkspace] openFile:payload[@"path"] ?: @""];
        return ok ? @"" : @"the file could not be opened";
    }

    // --- images ---
    if ([method isEqualToString:@"image.transform"]) {
        NSData *source = [[[NSData alloc] initWithBase64EncodedString:payload[@"png"] ?: @""
                                                              options:0] autorelease];
        NSImage *image = source ? [[[NSImage alloc] initWithData:source] autorelease] : nil;
        if (!image) return @{@"png": @"", @"width": @0, @"height": @0};

        NSSize size = [image size];
        NSString *operation = payload[@"operation"];
        if ([operation isEqualToString:@"resize"]) {
            CGFloat width = EHPayloadDouble(payload, @"width") ?: size.width;
            CGFloat height = EHPayloadDouble(payload, @"height") ?: size.height;
            NSImage *resized = [[[NSImage alloc] initWithSize:NSMakeSize(width, height)] autorelease];
            [resized lockFocus];
            [image drawInRect:NSMakeRect(0, 0, width, height)
                     fromRect:NSZeroRect operation:NSCompositeCopy fraction:1.0];
            [resized unlockFocus];
            image = resized;
        } else if ([operation isEqualToString:@"crop"]) {
            NSRect box = NSMakeRect(EHPayloadDouble(payload, @"x"), EHPayloadDouble(payload, @"y"),
                                    EHPayloadDouble(payload, @"width"), EHPayloadDouble(payload, @"height"));
            NSImage *cropped = [[[NSImage alloc] initWithSize:box.size] autorelease];
            [cropped lockFocus];
            [image drawInRect:NSMakeRect(0, 0, box.size.width, box.size.height)
                     fromRect:box operation:NSCompositeCopy fraction:1.0];
            [cropped unlockFocus];
            image = cropped;
        }

        NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:[image TIFFRepresentation]];
        BOOL jpeg = [payload[@"format"] isEqualToString:@"jpeg"];
        NSDictionary *properties = jpeg
            ? @{NSImageCompressionFactor: @(EHPayloadDouble(payload, @"quality") ?: 0.9)}
            : @{};
        NSData *out = [rep representationUsingType:(jpeg ? NSJPEGFileType : NSPNGFileType)
                                        properties:properties];
        return @{@"png": out ? [out base64EncodedStringWithOptions:0] : @"",
                 @"width": @([image size].width), @"height": @([image size].height)};
    }

    // --- global shortcuts ---
    if ([method isEqualToString:@"globalShortcut.register"]) {
        return @([self registerHotKey:payload[@"accelerator"]
                          shortcutId:EHPayloadInteger(payload, @"shortcutId")]);
    }
    if ([method isEqualToString:@"globalShortcut.unregister"]) {
        [self unregisterHotKeyWithId:EHPayloadInteger(payload, @"shortcutId")];
        return [NSNull null];
    }
    if ([method isEqualToString:@"globalShortcut.unregisterAll"]) {
        for (NSNumber *key in [_hotKeys allKeys]) { [self unregisterHotKeyWithId:[key integerValue]]; }
        return [NSNull null];
    }

    // --- notifications ---
    if ([method isEqualToString:@"notification.show"]) {
        NSUserNotification *note = [[[NSUserNotification alloc] init] autorelease];
        [note setTitle:payload[@"title"] ?: @""];
        if ([payload[@"subtitle"] length]) [note setSubtitle:payload[@"subtitle"]];
        [note setInformativeText:payload[@"body"] ?: @""];
        [note setUserInfo:@{@"notificationId": payload[@"notificationId"] ?: @0}];
        if (EHPayloadBool(payload, @"silent") == NO)
            [note setSoundName:NSUserNotificationDefaultSoundName];
        if (EHPayloadBool(payload, @"hasReply")) {
            [note setHasReplyButton:YES];
            if ([payload[@"replyPlaceholder"] length])
                [note setResponsePlaceholder:payload[@"replyPlaceholder"]];
        }
        NSArray *actions = payload[@"actions"];
        if ([actions isKindOfClass:[NSArray class]] && [actions count] > 0) {
            id rawFirst = actions[0];
            NSString *title = nil;
            if ([rawFirst isKindOfClass:[NSDictionary class]]) {
                NSDictionary *first = rawFirst;
                id rawTitle = first[@"text"];
                if ([rawTitle isKindOfClass:[NSString class]]) title = rawTitle;
            }
            [note setHasActionButton:YES];
            [note setActionButtonTitle:title ?: @"Show"];
        }
        NSUserNotificationCenter *center = [NSUserNotificationCenter defaultUserNotificationCenter];
        [center setDelegate:self];
        [center deliverNotification:note];
        return [NSNull null];
    }
    if ([method isEqualToString:@"notification.close"]) {
        NSUserNotificationCenter *center = [NSUserNotificationCenter defaultUserNotificationCenter];
        for (NSUserNotification *note in [center deliveredNotifications]) {
            if ([[note userInfo][@"notificationId"] isEqual:payload[@"notificationId"]])
                [center removeDeliveredNotification:note];
        }
        return [NSNull null];
    }
    if ([method isEqualToString:@"notification.isSupported"]) {
        return @([NSUserNotificationCenter defaultUserNotificationCenter] != nil);
    }

    // --- tray ---
    if ([method isEqualToString:@"tray.create"]) {
        NSStatusItem *item = [[[NSStatusBar systemStatusBar]
            statusItemWithLength:NSVariableStatusItemLength] retain];
        NSNumber *trayId = @(EHPayloadInteger(payload, @"trayId"));
        [item setHighlightMode:YES];
        [item setTarget:self];
        [item setAction:@selector(trayClicked:)];
        if ([item respondsToSelector:@selector(button)])
            [[item performSelector:@selector(button)] setTag:[trayId integerValue]];
        _trays[trayId] = item;
        [item release];
        [self applyTrayImage:payload[@"image"] toItem:item];
        if ([payload[@"tooltip"] length]) [item setToolTip:payload[@"tooltip"]];
        return [NSNull null];
    }
    if ([method isEqualToString:@"tray.setImage"]) {
        [self applyTrayImage:payload[@"image"]
                      toItem:_trays[@(EHPayloadInteger(payload, @"trayId"))]];
        return [NSNull null];
    }
    if ([method isEqualToString:@"tray.setToolTip"]) {
        NSStatusItem *item = _trays[@(EHPayloadInteger(payload, @"trayId"))];
        [item setToolTip:payload[@"tooltip"] ?: @""];
        return [NSNull null];
    }
    if ([method isEqualToString:@"tray.setTitle"]) {
        NSStatusItem *item = _trays[@(EHPayloadInteger(payload, @"trayId"))];
        [item setTitle:payload[@"title"] ?: @""];
        return [NSNull null];
    }
    if ([method isEqualToString:@"tray.setContextMenu"]) {
        NSStatusItem *item = _trays[@(EHPayloadInteger(payload, @"trayId"))];
        [item setMenu:[self buildMenuFromTemplate:payload[@"template"]]];
        return [NSNull null];
    }
    if ([method isEqualToString:@"tray.destroy"]) {
        NSNumber *trayId = @(EHPayloadInteger(payload, @"trayId"));
        NSStatusItem *item = _trays[trayId];
        if (item) [[NSStatusBar systemStatusBar] removeStatusItem:item];
        [_trays removeObjectForKey:trayId];
        return [NSNull null];
    }

    // --- downloads ---
    if ([method isEqualToString:@"download.start"]) {
        NSURL *url = [NSURL URLWithString:payload[@"url"] ?: @""];
        if (!url) { *error = @"invalid download URL"; return nil; }
        id<EHEngineDownload> download = [[self storeOf:partitionOf(payload)] downloadRequest:[NSURLRequest requestWithURL:url]];
        if (!download) { *error = [NSString stringWithFormat:@"\"%@\" can't be downloaded here", payload[@"url"]]; return nil; }
        [self registerDownload:download of:partitionOf(payload)];
        return [NSNull null];
    }
    if ([method isEqualToString:@"download.pause"]) {
        return @{@"paused": [self pauseDownload:@(EHPayloadInteger(payload, @"downloadId"))] ? @YES : @NO};
    }
    if ([method isEqualToString:@"download.canResume"]) {
        NSNumber *key = @(EHPayloadInteger(payload, @"downloadId"));
        NSMutableDictionary *info = _downloadInfo[key];
        return @(_pausing[key] != nil || ([info[@"paused"] boolValue] &&
                 (_downloadResumeData[key] != nil || info[@"resumeFrom"] != nil)));
    }
    if ([method isEqualToString:@"download.cancel"]) {
        NSNumber *key = @(EHPayloadInteger(payload, @"downloadId"));
        id<EHEngineDownload> download = [[_downloads[key] retain] autorelease];
        [_downloads removeObjectForKey:key];   // first: the engine may report the end inside the cancel
        [download cancelWithResumeData:^(NSData *resumeData) {}];
        [self updateDownload:key with:@{@"state": @"cancelled"}];
        [_mainProcess emit:@"download.done" payload:_downloadInfo[key]];
        return [NSNull null];
    }
    if ([method isEqualToString:@"download.setSavePath"]) {
        NSNumber *key = @(EHPayloadInteger(payload, @"downloadId"));
        NSMutableDictionary *info = _downloadInfo[key];
        if (info && payload[@"path"]) info[@"savePath"] = payload[@"path"];
        return [NSNull null];
    }

    if ([method isEqualToString:@"cookies.observe"]) {
        [self tellOfCookiesIn:partitionOf(payload)];
        return [NSNull null];
    }

    // --- custom URL schemes ---
    if ([method isEqualToString:@"protocol.register"]) {
        id rawPrivileges = payload[@"privileges"];
        NSSet *privileges = nil;
        if (rawPrivileges) {
            if (![rawPrivileges isKindOfClass:[NSString class]]) return @NO;
            NSString *item = rawPrivileges;
            if (![item length]) return @NO;
            if ([item isEqualToString:@"none"]) {
                privileges = [NSSet set];
            } else {
                NSArray *parts = [item componentsSeparatedByString:@"+"];
                NSString *previous = nil;
                NSMutableSet *parsed = [NSMutableSet setWithCapacity:[parts count]];
                NSCharacterSet *nonLetters = [[NSCharacterSet characterSetWithCharactersInString:
                    @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"] invertedSet];
                for (NSString *part in parts) {
                    if (![part length] || [part isEqualToString:@"none"]) return @NO;
                    if ([part rangeOfCharacterFromSet:nonLetters].location != NSNotFound) return @NO;
                    if (previous && [previous compare:part options:NSLiteralSearch] != NSOrderedAscending) return @NO;
                    [parsed addObject:part];
                    previous = part;
                }
                privileges = parsed;
            }
        } else {
            privileges = EHPayloadBool(payload, @"privileged") ? [NSSet setWithObject:@"standard"] : [NSSet set];
        }
        return @([[self storeOf:partitionOf(payload)] registerScheme:payload[@"scheme"] privileges:privileges]);
    }
    if ([method isEqualToString:@"protocol.unregister"]) {
        [[self storeOf:partitionOf(payload)] unregisterScheme:payload[@"scheme"]];
        return @YES;
    }
    if ([method isEqualToString:@"protocol.isRegistered"]) {
        return @([[self storeOf:partitionOf(payload)] handlesScheme:payload[@"scheme"]]);
    }
    if ([method isEqualToString:@"protocol.respond"]) {
        [_engine completeSchemeRequest:payload[@"requestId"] with:payload];
        return [NSNull null];
    }

    // --- session ---
    if ([method isEqualToString:@"session.resolveProxy"]) {
        NSDictionary *settings = (NSDictionary *)CFBridgingRelease(CFNetworkCopySystemProxySettings());
        NSURL *url = [NSURL URLWithString:payload[@"url"] ?: @""];
        if (!settings || !url) return @"DIRECT";
        NSArray *proxies = (NSArray *)CFBridgingRelease(CFNetworkCopyProxiesForURL(
            (__bridge CFURLRef)url, (__bridge CFDictionaryRef)settings));
        for (NSDictionary *proxy in proxies) {
            NSString *type = proxy[(NSString *)kCFProxyTypeKey];
            if ([type isEqualToString:(NSString *)kCFProxyTypeNone]) return @"DIRECT";
            NSString *host = proxy[(NSString *)kCFProxyHostNameKey];
            NSNumber *port = proxy[(NSString *)kCFProxyPortNumberKey];
            if (host) return [NSString stringWithFormat:@"PROXY %@:%@", host, port ?: @80];
        }
        return @"DIRECT";
    }

    if ([method isEqualToString:@"cookies.flushStore"]) {
        // Shared storage persists on its own; nothing to force.
        return [NSNull null];
    }

    // --- screen ---
    if ([method isEqualToString:@"screen.getDisplays"]) {
        NSMutableArray *displays = [NSMutableArray array];
        for (NSScreen *screen in [NSScreen screens]) {
            [displays addObject:[self describeDisplay:screen]];
        }
        return @{@"displays": displays,
                 @"primaryId": [[self describeDisplay:[[NSScreen screens] firstObject]] objectForKey:@"id"],
                 @"cursor": [self cursorPoint]};
    }
    if ([method isEqualToString:@"screen.getCursorScreenPoint"]) {
        return [self cursorPoint];
    }

    *error = [NSString stringWithFormat:@"unimplemented host command: %@", method];
    return nil;
}

#pragma mark - Helpers

#pragma mark - Login items

// Login items live in the session's shared file list on this OS.
- (LSSharedFileListRef)loginItemsList {
    return LSSharedFileListCreate(NULL, kLSSharedFileListSessionLoginItems, NULL);
}

- (BOOL)isLoginItemPresent {
    LSSharedFileListRef list = [self loginItemsList];
    if (!list) return NO;
    NSURL *bundleURL = [[NSBundle mainBundle] bundleURL];
    UInt32 seed = 0;
    NSArray *items = (NSArray *)LSSharedFileListCopySnapshot(list, &seed);
    BOOL found = NO;
    for (id item in items) {
        CFURLRef itemURL = NULL;
        if (LSSharedFileListItemResolve((LSSharedFileListItemRef)item, 0, &itemURL, NULL) == noErr
            && itemURL) {
            if ([[(NSURL *)itemURL path] isEqualToString:[bundleURL path]]) found = YES;
            CFRelease(itemURL);
        }
        if (found) break;
    }
    [items release];
    CFRelease(list);
    return found;
}

- (void)setLoginItemPresent:(BOOL)present {
    LSSharedFileListRef list = [self loginItemsList];
    if (!list) return;
    NSURL *bundleURL = [[NSBundle mainBundle] bundleURL];
    if (present) {
        LSSharedFileListItemRef added = LSSharedFileListInsertItemURL(list,
            kLSSharedFileListItemLast, NULL, NULL, (CFURLRef)bundleURL, NULL, NULL);
        if (added) CFRelease(added);
    } else {
        UInt32 seed = 0;
        NSArray *items = (NSArray *)LSSharedFileListCopySnapshot(list, &seed);
        for (id item in items) {
            CFURLRef itemURL = NULL;
            if (LSSharedFileListItemResolve((LSSharedFileListItemRef)item, 0, &itemURL, NULL) == noErr
                && itemURL) {
                if ([[(NSURL *)itemURL path] isEqualToString:[bundleURL path]])
                    LSSharedFileListItemRemove(list, (LSSharedFileListItemRef)item);
                CFRelease(itemURL);
            }
        }
        [items release];
    }
    CFRelease(list);
}

#pragma mark - Safe storage

// A 256-bit key kept in the login keychain, created once per application. This
// is what makes safeStorage actually safe rather than obfuscated.
- (NSData *)safeStorageKey {
    static NSData *cached = nil;
    if (cached) return cached;

    NSString *service = [NSString stringWithFormat:@"%@.safeStorage",
        [[NSBundle mainBundle] bundleIdentifier] ?: @"electron-webkit"];
    const char *serviceName = [service UTF8String];
    const char *account = "encryption-key";

    UInt32 length = 0;
    void *bytes = NULL;
    OSStatus status = SecKeychainFindGenericPassword(NULL,
        (UInt32)strlen(serviceName), serviceName,
        (UInt32)strlen(account), account, &length, &bytes, NULL);
    if (status == errSecSuccess && bytes) {
        cached = [[NSData alloc] initWithBytes:bytes length:length];
        SecKeychainItemFreeContent(NULL, bytes);
        return cached;
    }

    NSMutableData *fresh = [NSMutableData dataWithLength:kCCKeySizeAES256];
    if (SecRandomCopyBytes(kSecRandomDefault, kCCKeySizeAES256, [fresh mutableBytes]) != 0)
        return nil;
    status = SecKeychainAddGenericPassword(NULL,
        (UInt32)strlen(serviceName), serviceName,
        (UInt32)strlen(account), account,
        (UInt32)[fresh length], [fresh bytes], NULL);
    if (status != errSecSuccess) return nil;
    cached = [fresh copy];
    return cached;
}

- (NSData *)encryptString:(NSString *)text {
    NSData *key = [self safeStorageKey];
    NSData *plain = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!key || !plain) return nil;

    NSMutableData *iv = [NSMutableData dataWithLength:kCCBlockSizeAES128];
    if (SecRandomCopyBytes(kSecRandomDefault, kCCBlockSizeAES128, [iv mutableBytes]) != 0) return nil;

    size_t capacity = [plain length] + kCCBlockSizeAES128;
    NSMutableData *cipher = [NSMutableData dataWithLength:capacity];
    size_t written = 0;
    CCCryptorStatus status = CCCrypt(kCCEncrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding,
        [key bytes], kCCKeySizeAES256, [iv bytes],
        [plain bytes], [plain length], [cipher mutableBytes], capacity, &written);
    if (status != kCCSuccess) return nil;
    [cipher setLength:written];

    NSMutableData *out = [NSMutableData dataWithData:iv];   // iv is prefixed
    [out appendData:cipher];
    return out;
}

- (NSString *)decryptData:(NSData *)blob {
    NSData *key = [self safeStorageKey];
    if (!key || [blob length] <= kCCBlockSizeAES128) return nil;

    NSData *iv = [blob subdataWithRange:NSMakeRange(0, kCCBlockSizeAES128)];
    NSData *cipher = [blob subdataWithRange:
        NSMakeRange(kCCBlockSizeAES128, [blob length] - kCCBlockSizeAES128)];
    NSMutableData *plain = [NSMutableData dataWithLength:[cipher length] + kCCBlockSizeAES128];
    size_t written = 0;
    CCCryptorStatus status = CCCrypt(kCCDecrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding,
        [key bytes], kCCKeySizeAES256, [iv bytes],
        [cipher bytes], [cipher length], [plain mutableBytes], [plain length], &written);
    if (status != kCCSuccess) return nil;
    [plain setLength:written];
    return [[[NSString alloc] initWithData:plain encoding:NSUTF8StringEncoding] autorelease];
}

#pragma mark - Power and system notifications

- (void)startPowerMonitor {
    NSNotificationCenter *workspace = [[NSWorkspace sharedWorkspace] notificationCenter];
    [workspace addObserver:self selector:@selector(powerNotification:)
                      name:NSWorkspaceWillSleepNotification object:nil];
    [workspace addObserver:self selector:@selector(powerNotification:)
                      name:NSWorkspaceDidWakeNotification object:nil];
    [workspace addObserver:self selector:@selector(powerNotification:)
                      name:NSWorkspaceScreensDidSleepNotification object:nil];
    [workspace addObserver:self selector:@selector(powerNotification:)
                      name:NSWorkspaceScreensDidWakeNotification object:nil];
    // Screen lock and unlock are only published on the distributed centre.
    NSDistributedNotificationCenter *distributed = [NSDistributedNotificationCenter defaultCenter];
    [distributed addObserver:self selector:@selector(powerNotification:)
                        name:@"com.apple.screenIsLocked" object:nil];
    [distributed addObserver:self selector:@selector(powerNotification:)
                        name:@"com.apple.screenIsUnlocked" object:nil];
}

- (void)powerNotification:(NSNotification *)notification {
    NSDictionary *names = @{
        NSWorkspaceWillSleepNotification: @"suspend",
        NSWorkspaceDidWakeNotification: @"resume",
        NSWorkspaceScreensDidSleepNotification: @"lock-screen",
        NSWorkspaceScreensDidWakeNotification: @"unlock-screen",
        @"com.apple.screenIsLocked": @"lock-screen",
        @"com.apple.screenIsUnlocked": @"unlock-screen"};
    NSString *event = names[[notification name]];
    if (event) [_mainProcess emit:@"power.event" payload:@{@"event": event}];
}

- (void)distributedNotification:(NSNotification *)notification {
    [_mainProcess emit:@"systemPreferences.notification" payload:@{
        @"name": [notification name] ?: @"",
        @"object": [[notification object] description] ?: @""}];
}

#pragma mark - Clipboard and screen

- (NSPasteboard *)pasteboardNamed:(NSString *)name {
    if ([name isEqualToString:@"find"]) return [NSPasteboard pasteboardWithName:NSFindPboard];
    if ([name isEqualToString:@"selection"]) return [NSPasteboard generalPasteboard];
    return [NSPasteboard generalPasteboard];
}

// Electron reports display geometry with a top-left origin; Cocoa's is
// bottom-left, so y is flipped against the primary screen.
- (NSDictionary *)describeDisplay:(NSScreen *)screen {
    if (!screen) return @{};
    NSScreen *primary = [[NSScreen screens] firstObject];
    CGFloat primaryHeight = primary ? NSHeight([primary frame]) : 0;
    NSRect frame = [screen frame], visible = [screen visibleFrame];
    NSNumber *displayId = [[screen deviceDescription] objectForKey:@"NSScreenNumber"];
    CGFloat scale = [screen respondsToSelector:@selector(backingScaleFactor)]
        ? [screen backingScaleFactor] : 1.0;
    CGDirectDisplayID cgId = (CGDirectDisplayID)[displayId unsignedIntValue];
    return @{
        @"id": displayId ?: @0,
        @"label": [NSString stringWithFormat:@"Display %@", displayId ?: @0],
        @"bounds": @{@"x": @(NSMinX(frame)),
                     @"y": @(primaryHeight - NSMaxY(frame)),
                     @"width": @(NSWidth(frame)), @"height": @(NSHeight(frame))},
        @"workArea": @{@"x": @(NSMinX(visible)),
                       @"y": @(primaryHeight - NSMaxY(visible)),
                       @"width": @(NSWidth(visible)), @"height": @(NSHeight(visible))},
        @"size": @{@"width": @(NSWidth(frame)), @"height": @(NSHeight(frame))},
        @"workAreaSize": @{@"width": @(NSWidth(visible)), @"height": @(NSHeight(visible))},
        @"scaleFactor": @(scale),
        @"rotation": @(CGDisplayRotation(cgId)),
        @"internal": @(CGDisplayIsBuiltin(cgId) != 0),
        @"colorDepth": @24,
        @"depthPerComponent": @8,
        @"colorSpace": @"srgb",
        @"monochrome": @NO,
        @"accelerometerSupport": @"unknown",
        @"touchSupport": @"unavailable",
        @"detected": @YES,
        @"displayFrequency": @(CGDisplayModeGetRefreshRate(
            CGDisplayCopyDisplayMode(cgId)) ?: 60),
        @"nativeOrigin": @{@"x": @(NSMinX(frame)), @"y": @(NSMinY(frame))},
        @"maximumCursorSize": @{@"width": @0, @"height": @0}};
}

- (NSDictionary *)cursorPoint {
    // CoreGraphics already reports the cursor with a top-left origin, which is
    // the way the app side counts, and asking it works from any thread.
    CGEventRef probe = CGEventCreate(NULL);
    CGPoint location = probe ? CGEventGetLocation(probe) : CGPointZero;
    if (probe) CFRelease(probe);
    return @{@"x": @(location.x), @"y": @(location.y)};
}

- (void)screensChanged:(NSNotification *)notification {
    NSMutableArray *displays = [NSMutableArray array];
    for (NSScreen *screen in [NSScreen screens]) {
        [displays addObject:[self describeDisplay:screen]];
    }
    [_mainProcess emit:@"screen.changed" payload:@{@"displays": displays}];
}

#pragma mark - Global shortcuts

// Carbon hot keys are the only way to observe a key combination while another
// application is frontmost.
static OSStatus EHHotKeyHandler(EventHandlerCallRef caller, EventRef event, void *context) {
    EventHotKeyID hotKeyID;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL,
                          sizeof(hotKeyID), NULL, &hotKeyID) != noErr) return noErr;
    EHApp *app = (EHApp *)context;
    [app hotKeyPressed:hotKeyID.id];
    return noErr;
}

- (void)hotKeyPressed:(UInt32)shortcutId {
    [_mainProcess emit:@"globalShortcut.pressed" payload:@{@"shortcutId": @(shortcutId)}];
}

- (void)installHotKeyHandlerOnce {
    static BOOL installed = NO;
    if (installed) return;
    installed = YES;
    EventTypeSpec eventType = {kEventClassKeyboard, kEventHotKeyPressed};
    InstallApplicationEventHandler(&EHHotKeyHandler, 1, &eventType, self, NULL);
}

// Maps the key names Electron accelerators use onto virtual key codes.
+ (NSDictionary *)virtualKeyCodes {
    static NSDictionary *codes = nil;
    if (codes) return codes;
    codes = [@{
        @"a": @(kVK_ANSI_A), @"b": @(kVK_ANSI_B), @"c": @(kVK_ANSI_C), @"d": @(kVK_ANSI_D),
        @"e": @(kVK_ANSI_E), @"f": @(kVK_ANSI_F), @"g": @(kVK_ANSI_G), @"h": @(kVK_ANSI_H),
        @"i": @(kVK_ANSI_I), @"j": @(kVK_ANSI_J), @"k": @(kVK_ANSI_K), @"l": @(kVK_ANSI_L),
        @"m": @(kVK_ANSI_M), @"n": @(kVK_ANSI_N), @"o": @(kVK_ANSI_O), @"p": @(kVK_ANSI_P),
        @"q": @(kVK_ANSI_Q), @"r": @(kVK_ANSI_R), @"s": @(kVK_ANSI_S), @"t": @(kVK_ANSI_T),
        @"u": @(kVK_ANSI_U), @"v": @(kVK_ANSI_V), @"w": @(kVK_ANSI_W), @"x": @(kVK_ANSI_X),
        @"y": @(kVK_ANSI_Y), @"z": @(kVK_ANSI_Z),
        @"0": @(kVK_ANSI_0), @"1": @(kVK_ANSI_1), @"2": @(kVK_ANSI_2), @"3": @(kVK_ANSI_3),
        @"4": @(kVK_ANSI_4), @"5": @(kVK_ANSI_5), @"6": @(kVK_ANSI_6), @"7": @(kVK_ANSI_7),
        @"8": @(kVK_ANSI_8), @"9": @(kVK_ANSI_9),
        @"f1": @(kVK_F1), @"f2": @(kVK_F2), @"f3": @(kVK_F3), @"f4": @(kVK_F4),
        @"f5": @(kVK_F5), @"f6": @(kVK_F6), @"f7": @(kVK_F7), @"f8": @(kVK_F8),
        @"f9": @(kVK_F9), @"f10": @(kVK_F10), @"f11": @(kVK_F11), @"f12": @(kVK_F12),
        @"f13": @(kVK_F13), @"f14": @(kVK_F14), @"f15": @(kVK_F15), @"f16": @(kVK_F16),
        @"f17": @(kVK_F17), @"f18": @(kVK_F18), @"f19": @(kVK_F19), @"f20": @(kVK_F20),
        @"num0": @(kVK_ANSI_Keypad0), @"num1": @(kVK_ANSI_Keypad1),
        @"num2": @(kVK_ANSI_Keypad2), @"num3": @(kVK_ANSI_Keypad3),
        @"num4": @(kVK_ANSI_Keypad4), @"num5": @(kVK_ANSI_Keypad5),
        @"num6": @(kVK_ANSI_Keypad6), @"num7": @(kVK_ANSI_Keypad7),
        @"num8": @(kVK_ANSI_Keypad8), @"num9": @(kVK_ANSI_Keypad9),
        @"numdec": @(kVK_ANSI_KeypadDecimal), @"numadd": @(kVK_ANSI_KeypadPlus),
        @"numsub": @(kVK_ANSI_KeypadMinus), @"nummult": @(kVK_ANSI_KeypadMultiply),
        @"numdiv": @(kVK_ANSI_KeypadDivide), @"numlock": @(kVK_ANSI_KeypadClear),
        @"clear": @(kVK_ANSI_KeypadClear), @"help": @(kVK_Help),
        @"capslock": @(kVK_CapsLock), @"volumeup": @(kVK_VolumeUp),
        @"volumedown": @(kVK_VolumeDown), @"volumemute": @(kVK_Mute),
        @"space": @(kVK_Space), @"tab": @(kVK_Tab), @"escape": @(kVK_Escape),
        @"esc": @(kVK_Escape), @"return": @(kVK_Return), @"enter": @(kVK_Return),
        @"backspace": @(kVK_Delete), @"delete": @(kVK_ForwardDelete),
        @"up": @(kVK_UpArrow), @"down": @(kVK_DownArrow),
        @"left": @(kVK_LeftArrow), @"right": @(kVK_RightArrow),
        @"home": @(kVK_Home), @"end": @(kVK_End),
        @"pageup": @(kVK_PageUp), @"pagedown": @(kVK_PageDown),
        @"plus": @(kVK_ANSI_Equal), @"=": @(kVK_ANSI_Equal), @"-": @(kVK_ANSI_Minus),
        @"[": @(kVK_ANSI_LeftBracket), @"]": @(kVK_ANSI_RightBracket),
        @"\\": @(kVK_ANSI_Backslash), @";": @(kVK_ANSI_Semicolon),
        @"'": @(kVK_ANSI_Quote), @",": @(kVK_ANSI_Comma), @".": @(kVK_ANSI_Period),
        @"/": @(kVK_ANSI_Slash), @"`": @(kVK_ANSI_Grave)} retain];
    return codes;
}

- (BOOL)registerHotKey:(NSString *)accelerator shortcutId:(NSInteger)shortcutId {
    if (![accelerator isKindOfClass:[NSString class]] || ![accelerator length]) return NO;
    [self installHotKeyHandlerOnce];

    UInt32 modifiers = 0;
    NSString *keyName = nil;
    for (NSString *rawPart in [accelerator componentsSeparatedByString:@"+"]) {
        NSString *part = [rawPart lowercaseString];
        if ([part isEqualToString:@"cmd"] || [part isEqualToString:@"command"] ||
            [part isEqualToString:@"cmdorctrl"] || [part isEqualToString:@"commandorcontrol"] ||
            [part isEqualToString:@"super"] || [part isEqualToString:@"meta"]) modifiers |= cmdKey;
        else if ([part isEqualToString:@"ctrl"] || [part isEqualToString:@"control"]) modifiers |= controlKey;
        else if ([part isEqualToString:@"alt"] || [part isEqualToString:@"option"]) modifiers |= optionKey;
        else if ([part isEqualToString:@"shift"]) modifiers |= shiftKey;
        else keyName = part;
    }
    NSNumber *code = [[self class] virtualKeyCodes][keyName];
    if (!code) return NO;

    EventHotKeyID hotKeyID = {'EHKY', (UInt32)shortcutId};
    EventHotKeyRef ref = NULL;
    OSStatus status = RegisterEventHotKey([code unsignedIntValue], modifiers, hotKeyID,
                                          GetApplicationEventTarget(), 0, &ref);
    if (status != noErr || !ref) return NO;
    _hotKeys[@(shortcutId)] = [NSValue valueWithPointer:ref];
    return YES;
}

- (void)unregisterHotKeyWithId:(NSInteger)shortcutId {
    NSValue *stored = _hotKeys[@(shortcutId)];
    if (!stored) return;
    UnregisterEventHotKey((EventHotKeyRef)[stored pointerValue]);
    [_hotKeys removeObjectForKey:@(shortcutId)];
}

#pragma mark - Notifications and tray

- (void)userNotificationCenter:(NSUserNotificationCenter *)center
       didActivateNotification:(NSUserNotification *)notification {
    NSNumber *notificationId = [notification userInfo][@"notificationId"];
    NSString *name = @"notification.click";
    if ([notification activationType] == NSUserNotificationActivationTypeReplied) {
        [_mainProcess emit:@"notification.reply" payload:@{
            @"notificationId": notificationId ?: @0,
            @"reply": [[notification response] string] ?: @""}];
        return;
    }
    if ([notification activationType] == NSUserNotificationActivationTypeActionButtonClicked)
        name = @"notification.action";
    [_mainProcess emit:name payload:@{@"notificationId": notificationId ?: @0}];
}

// Always present the banner: the app decides when to notify, and this process
// is usually frontmost when it does.
- (BOOL)userNotificationCenter:(NSUserNotificationCenter *)center
     shouldPresentNotification:(NSUserNotification *)notification {
    return YES;
}

// An image sent from the app side, given either as a file path or as base64 PNG
// bytes the way nativeImage carries them.
- (NSImage *)imageFromPayload:(id)payload {
    if ([payload isKindOfClass:[NSString class]])
        return [[[NSImage alloc] initWithContentsOfFile:payload] autorelease];
    if (![payload isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *entry = payload;
    if ([entry[@"path"] length])
        return [[[NSImage alloc] initWithContentsOfFile:entry[@"path"]] autorelease];
    NSString *encoded = entry[@"png"] ?: entry[@"data"];
    if (![encoded length]) return nil;
    NSData *bytes = [[[NSData alloc] initWithBase64EncodedString:encoded options:0] autorelease];
    return bytes ? [[[NSImage alloc] initWithData:bytes] autorelease] : nil;
}

// Ends the nested run loop that keeps a sheet modal to its caller.
- (void)sheetDidEnd:(id)sheet returnCode:(NSInteger)code contextInfo:(void *)info {
    [EHCurrentApplication() stopModalWithCode:code];
}

- (void)applyDialogOptions:(NSDictionary *)payload toPanel:(NSSavePanel *)panel {
    if ([payload[@"title"] length]) [panel setTitle:payload[@"title"]];
    if ([payload[@"message"] length]) [panel setMessage:payload[@"message"]];
    if ([payload[@"buttonLabel"] length]) [panel setPrompt:payload[@"buttonLabel"]];
    if ([payload[@"defaultPath"] length] && [panel isKindOfClass:[NSOpenPanel class]])
        [panel setDirectoryURL:[NSURL fileURLWithPath:payload[@"defaultPath"]]];

    // Filters name their extensions per group; the panel takes one flat list,
    // and a "*" group means the app accepts anything.
    NSMutableArray *extensions = [NSMutableArray array];
    id rawFilters = payload[@"filters"];
    if ([rawFilters isKindOfClass:[NSArray class]]) {
        NSArray *filters = rawFilters;
        for (NSDictionary *filter in filters) {
            if (![filter isKindOfClass:[NSDictionary class]]) continue;
            id rawExtensions = filter[@"extensions"];
            if (![rawExtensions isKindOfClass:[NSArray class]]) continue;
            NSArray *filterExtensions = rawExtensions;
            for (NSString *extension in filterExtensions) {
                if (![extension isKindOfClass:[NSString class]]) continue;
                if ([extension isEqualToString:@"*"]) return;
                if (![extensions containsObject:extension]) [extensions addObject:extension];
            }
        }
    }
    if ([extensions count]) [panel setAllowedFileTypes:extensions];
}

- (NSInteger)runPanel:(NSSavePanel *)panel forPayload:(NSDictionary *)payload {
    NSWindow *parent = [[self windowForPayload:payload] window];
    if (!parent) return [panel runModal];
    [panel beginSheetModalForWindow:parent completionHandler:^(NSInteger result) {
        [EHCurrentApplication() stopModalWithCode:result];
    }];
    return [EHCurrentApplication() runModalForWindow:panel];
}

// Rebuilds a trust object from the PEM text carried by a certificate object.
- (SecTrustRef)trustForCertificatePEM:(NSString *)pem {
    if (![pem length]) return NULL;
    NSMutableString *body = [NSMutableString string];
    for (NSString *line in [pem componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
        if ([trimmed hasPrefix:@"-----"] || ![trimmed length]) continue;
        [body appendString:trimmed];
    }
    NSData *der = [[[NSData alloc] initWithBase64EncodedString:body options:0] autorelease];
    if (![der length]) return NULL;
    SecCertificateRef certificate = SecCertificateCreateWithData(NULL, (CFDataRef)der);
    if (!certificate) return NULL;
    SecPolicyRef policy = SecPolicyCreateBasicX509();
    SecTrustRef trust = NULL;
    SecTrustCreateWithCertificates(certificate, policy, &trust);
    CFRelease(policy);
    CFRelease(certificate);
    return trust;
}

// A CoreGraphics image as base64 PNG, scaled to fit the given box when one is
// asked for.
- (NSString *)encodeImage:(CGImageRef)image fitting:(NSSize)box {
    if (!image) return nil;
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithCGImage:image] autorelease];
    if (box.width > 0 && box.height > 0) {
        CGFloat scale = MIN(box.width / (CGFloat)CGImageGetWidth(image),
                            box.height / (CGFloat)CGImageGetHeight(image));
        if (scale < 1) {
            NSSize target = NSMakeSize(round(CGImageGetWidth(image) * scale),
                                       round(CGImageGetHeight(image) * scale));
            NSImage *scaled = [[[NSImage alloc] initWithSize:target] autorelease];
            [scaled lockFocus];
            [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationHigh];
            [rep drawInRect:NSMakeRect(0, 0, target.width, target.height)];
            [scaled unlockFocus];
            NSData *tiff = [scaled TIFFRepresentation];
            rep = [NSBitmapImageRep imageRepWithData:tiff];
        }
    }
    NSData *png = [rep representationUsingType:NSPNGFileType properties:@{}];
    return png ? [png base64EncodedStringWithOptions:0] : nil;
}

- (NSString *)encodeApplicationIconFor:(NSNumber *)pid {
    if (!pid) return nil;
    NSRunningApplication *owner =
        [NSRunningApplication runningApplicationWithProcessIdentifier:[pid intValue]];
    NSImage *icon = [owner icon];
    if (!icon) return nil;
    [icon setSize:NSMakeSize(32, 32)];
    NSData *tiff = [icon TIFFRepresentation];
    NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
    NSData *png = [rep representationUsingType:NSPNGFileType properties:@{}];
    return png ? [png base64EncodedStringWithOptions:0] : nil;
}

- (NSString *)shellQuoted:(NSString *)text {
    return [NSString stringWithFormat:@"'%@'",
        [text stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

#pragma mark - webRequest

// A webRequest URL pattern, in the Chrome extension form the app side uses:
// scheme://host/path, where "*" stands for any run of characters.
- (BOOL)pattern:(NSString *)pattern matchesURL:(NSString *)url {
    if ([pattern isEqualToString:@"*"] || [pattern isEqualToString:@"<all_urls>"]) return YES;
    NSArray *parts = [pattern componentsSeparatedByString:@"*"];
    NSUInteger cursor = 0;
    for (NSUInteger i = 0; i < [parts count]; i++) {
        NSString *piece = parts[i];
        if (![piece length]) continue;
        NSRange found = [url rangeOfString:piece
                                   options:(i == 0 ? NSAnchoredSearch : 0)
                                     range:NSMakeRange(cursor, [url length] - cursor)];
        if (found.location == NSNotFound) return NO;
        cursor = found.location + found.length;
    }
    NSString *last = [parts lastObject];
    if ([parts count] > 1 && [last length] && ![pattern hasSuffix:@"*"])
        return [url hasSuffix:last];
    return YES;
}

- (BOOL)hasWebRequestListenerFor:(NSString *)stage url:(NSString *)url partition:(NSString *)partition {
    NSDictionary *stageFilters = _webRequestFilters[partition ?: @""];
    NSArray *patterns = stageFilters[stage];
    if (!patterns) return NO;
    if (![patterns count]) return YES;          // no filter means every URL
    for (NSString *pattern in patterns) {
        if ([self pattern:pattern matchesURL:url]) return YES;
    }
    return NO;
}

- (NSDictionary *)askWebRequest:(NSString *)stage details:(NSDictionary *)details {
    NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithDictionary:details];
    payload[@"stage"] = stage;
    id reply = [_mainProcess callSync:@"webRequest.dispatch" payload:payload timeout:5.0];
    return [reply isKindOfClass:[NSDictionary class]] ? reply : @{};
}

- (void)noteWebRequest:(NSString *)stage details:(NSDictionary *)details {
    if (![self hasWebRequestListenerFor:stage url:details[@"url"] ?: @"" partition:partitionOf(details)]) return;
    NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithDictionary:details];
    payload[@"stage"] = stage;
    [_mainProcess emit:@"webRequest.event" payload:payload];
}

- (void)applyTrayImage:(NSString *)path toItem:(NSStatusItem *)item {
    if (![path length] || !item) return;
    NSImage *image = [[[NSImage alloc] initWithContentsOfFile:path] autorelease];
    if (!image) return;
    [image setSize:NSMakeSize(18, 18)];
    // A name ending in Template is macOS's convention for menu-bar artwork that
    // should invert with the menu bar.
    if ([[path lastPathComponent] rangeOfString:@"Template"].location != NSNotFound)
        [image setTemplate:YES];
    [item setImage:image];
}

- (void)trayClicked:(id)sender {
    for (NSNumber *trayId in _trays) {
        if (_trays[trayId] != sender) continue;
        [_mainProcess emit:@"tray.click" payload:@{@"trayId": trayId}];
        return;
    }
}

#pragma mark - What the engine reports

- (void)engine:(id<EHEngine>)engine startedSchemeRequest:(NSDictionary *)request {
    [_mainProcess emit:@"protocol.request" payload:request];
}

- (void)engine:(id<EHEngine>)engine startedDownload:(id<EHEngineDownload>)download inView:(id<EHEngineView>)view {
    NSString *partition = nil;   // that of the window whose page began it
    for (EHWindow *window in [_windows allValues]) {
        if (view && [window page] == view) partition = [window partition];
    }
    if (download) [self registerDownload:download of:partition];
}

#pragma mark - Downloads

- (void)registerDownload:(id<EHEngineDownload>)download of:(NSString *)partition {
    NSNumber *key = @(_nextDownloadId++);
    if (!_downloadPartitions) _downloadPartitions = [[NSMutableDictionary alloc] init];
    _downloadPartitions[key] = partition ?: @"";
    _downloadInfo[key] = [NSMutableDictionary dictionaryWithDictionary:@{
        @"downloadId": key, @"url": [download url] ?: @"", @"receivedBytes": @0,
        @"totalBytes": @0, @"state": @"progressing", @"filename": @""}];
    [self followDownload:download as:key];
}

- (void)followDownload:(id<EHEngineDownload>)download as:(NSNumber *)key {
    _downloads[key] = download;   // which holds it for the duration
    objc_setAssociatedObject(download, @selector(followDownload:as:), key, OBJC_ASSOCIATION_RETAIN);
    [download setDelegate:self];
}

// nil for one that is no longer followed: it was cancelled, or paused, and may still have more to say.
- (NSNumber *)keyForDownload:(id<EHEngineDownload>)download {
    NSNumber *key = objc_getAssociatedObject(download, @selector(followDownload:as:));
    return key && _downloads[key] == download ? key : nil;
}

// Pausing keeps the bytes already fetched so the transfer can pick up where it left off. The engine's own resume data is
// used when it offers any; otherwise the rest is asked for with a range request and joined onto what is already on disk.
// NO: it can't be paused. YES may come before the engine has stopped: until then the download is in _pausing, its bytes may
// still come, and it may even end.
- (BOOL)pauseDownload:(NSNumber *)key {
    NSMutableDictionary *info = _downloadInfo[key];
    NSMutableArray *pending = _pausing[key];
    if (pending) {   // whatever was to resume it after that won't now
        NSArray *resumes = [[pending copy] autorelease];
        [pending removeAllObjects];
        for (EHReply resumed in resumes) {
            resumed(@{@"resumed": @NO}, nil);
        }
        return YES;
    }
    id<EHEngineDownload> download = _downloads[key];
    if (!download || ![info[@"resumable"] boolValue]) return [info[@"paused"] boolValue];
    if (!_pausing) _pausing = [[NSMutableDictionary alloc] init];
    _pausing[key] = [NSMutableArray array];
    [download cancelWithResumeData:^(NSData *resumeData) {
        NSArray *resumes = [[_pausing[key] retain] autorelease];
        [_pausing removeObjectForKey:key];
        if (_downloads[key] == download) {   // otherwise it ended or was cancelled meanwhile
            if (resumeData) {
                if (!_downloadResumeData) _downloadResumeData = [[NSMutableDictionary alloc] init];
                _downloadResumeData[key] = resumeData;
            }
            info[@"paused"] = @YES;
            [_downloads removeObjectForKey:key];

            // Whatever reached disk is what the rest will be added to.
            NSString *savePath = info[@"savePath"] ?: @"";
            NSDictionary *attributes = [[NSFileManager defaultManager]
                attributesOfItemAtPath:savePath error:NULL];
            info[@"resumeFrom"] = attributes[NSFileSize] ?: @0;
            [self updateDownload:key with:@{@"state": @"progressing", @"paused": @YES}];
        }
        for (EHReply resumed in resumes) { [self resumeDownload:key reply:resumed]; }
    }];
    return YES;
}

- (void)resumeDownload:(NSNumber *)key reply:(EHReply)reply {
    if (_pausing[key]) { [_pausing[key] addObject:[[reply copy] autorelease]]; return; }
    NSMutableDictionary *info = _downloadInfo[key];
    if (!info || ![info[@"paused"] boolValue]) { reply(@{@"resumed": @NO}, nil); return; }

    id<EHEngineDownload> download = nil;
    NSData *resumeData = _downloadResumeData[key];
    if (resumeData) {
        download = [[self storeOf:_downloadPartitions[key]] resumeDownload:resumeData path:info[@"savePath"] ?: @""];
    }
    if (!download) {
        // Ask for the part that is missing and add it to the file that is
        // already there. One that was paused before it had a file begins again,
        // and the app is asked where it goes.
        NSString *savePath = [info[@"savePath"] length] ? info[@"savePath"] : nil;
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
            [NSURL URLWithString:info[@"url"] ?: @""]];
        if (savePath) [request setValue:[NSString stringWithFormat:@"bytes=%lld-", [info[@"resumeFrom"] longLongValue]]
       forHTTPHeaderField:@"Range"];
        download = [[self storeOf:_downloadPartitions[key]] downloadRequest:request];
        if (download && savePath) {
            info[@"appendTo"] = savePath;
            info[@"partPath"] = [savePath stringByAppendingPathExtension:@"part"];
        }
    }
    if (!download) { reply(@{@"resumed": @NO}, nil); return; }

    [self followDownload:download as:key];
    [_downloadResumeData removeObjectForKey:key];
    info[@"paused"] = @NO;
    [self updateDownload:key with:@{@"state": @"progressing", @"paused": @NO}];
    reply(@{@"resumed": @YES}, nil);
}

- (void)updateDownload:(NSNumber *)key with:(NSDictionary *)changes {
    NSMutableDictionary *info = _downloadInfo[key];
    if (!info) return;
    [info addEntriesFromDictionary:changes];
    [_mainProcess emit:@"download.updated" payload:info];
}

- (void)downloadDidBegin:(id<EHEngineDownload>)download {
    NSNumber *key = [self keyForDownload:download];
    if (!key) return;
    [_mainProcess emit:@"download.started" payload:_downloadInfo[key]];
}

- (void)download:(id<EHEngineDownload>)download didReceiveResponse:(NSURLResponse *)response {
    NSNumber *key = [self keyForDownload:download];
    if (!key) return;
    NSMutableDictionary *info = _downloadInfo[key];
    NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ?
        (NSHTTPURLResponse *)response : nil;
    NSDictionary *headers = [http allHeaderFields] ?: @{};

    // A transfer can only be picked up again if the server will serve a range
    // of it and can say the file has not changed underneath.
    BOOL ranges = [[headers[@"Accept-Ranges"] lowercaseString] isEqualToString:@"bytes"];
    BOOL validator = headers[@"ETag"] != nil || headers[@"Last-Modified"] != nil;

    // A response to a range request describes the remainder, not the file, so
    // it must not overwrite what is known about the download as a whole.
    if ([info[@"appendTo"] length]) {
        info[@"resumable"] = @(ranges && validator);
        return;
    }

    long long expected = [response expectedContentLength];
    info[@"resumable"] = @(ranges && validator);
    [self updateDownload:key with:@{
        @"totalBytes": @(expected > 0 ? expected : 0),
        @"mimeType": [response MIMEType] ?: @"",
        @"receivedBytes": @0}];
}

- (void)download:(id<EHEngineDownload>)download didReceiveBytes:(NSUInteger)length {
    NSNumber *key = [self keyForDownload:download];
    if (!key) return;
    NSMutableDictionary *info = _downloadInfo[key];
    long long received = [info[@"receivedBytes"] longLongValue] + (long long)length;
    [self updateDownload:key with:@{@"receivedBytes": @(received)}];
}

// Downloads land in ~/Downloads under a non-colliding name, matching what a
// browser does; an app that set a save path gets that instead.
- (void)download:(id<EHEngineDownload>)download decideDestinationForName:(NSString *)filename
        decision:(void (^)(NSString *path, BOOL overwrite))decision {
    NSNumber *key = [self keyForDownload:download];
    if (!key) { decision(nil, NO); return; }
    // A continuation writes the remainder beside the file it belongs to, and
    // the app is not asked about it again.
    NSMutableDictionary *continuation = _downloadInfo[key];
    if ([continuation[@"partPath"] length]) {
        decision(continuation[@"partPath"], YES);
        return;
    }

    NSString *chosen = nil;
    // A command that callSync: runs below can drop the last reference to it.
    [[download retain] autorelease];

    // Electron guarantees will-download runs before the destination is fixed,
    // so the app gets a synchronous say in where this lands (or whether it
    // happens at all).
    NSMutableDictionary *info = _downloadInfo[key];
    info[@"filename"] = filename ?: @"";
    NSMutableDictionary *asked = [NSMutableDictionary dictionaryWithDictionary:info];
    if ([_downloadPartitions[key] length]) asked[@"partition"] = _downloadPartitions[key];
    id reply = [_mainProcess callSync:@"download.willDownload" payload:asked timeout:10.0];
    if (_downloads[key] != download || _pausing[key]) { decision(nil, NO); return; }   // cancelled or paused meanwhile
    if ([reply isKindOfClass:[NSDictionary class]]) {
        NSDictionary *answer = reply;
        if ([answer[@"cancelled"] boolValue]) {
            decision(nil, NO);
            [self updateDownload:key with:@{@"state": @"cancelled"}];
            [_downloads removeObjectForKey:key];
            return;
        }
        if ([answer[@"savePath"] isKindOfClass:[NSString class]])
            chosen = answer[@"savePath"];
    }

    if (![chosen length]) {
        NSString *directory = [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"];
        NSString *base = [filename length] ? filename : @"download";
        chosen = [directory stringByAppendingPathComponent:base];
        NSFileManager *manager = [NSFileManager defaultManager];
        NSUInteger counter = 1;
        while ([manager fileExistsAtPath:chosen]) {
            chosen = [directory stringByAppendingPathComponent:
                [NSString stringWithFormat:@"%@-%lu.%@", [base stringByDeletingPathExtension],
                 (unsigned long)counter++, [base pathExtension]]];
        }
    }
    [self updateDownload:key with:@{
        @"filename": [chosen lastPathComponent], @"savePath": chosen}];
    decision(chosen, NO);
}

- (void)downloadDidFinish:(id<EHEngineDownload>)download {
    NSNumber *key = [self keyForDownload:download];
    if (!key) return;
    NSMutableDictionary *info = _downloadInfo[key];

    // A range request wrote the remainder beside the file; joining them makes
    // the whole download.
    NSString *appendTo = info[@"appendTo"];
    NSString *partPath = info[@"partPath"];
    if ([appendTo length] && [partPath length]) {
        NSFileHandle *whole = [NSFileHandle fileHandleForWritingAtPath:appendTo];
        NSData *rest = [NSData dataWithContentsOfFile:partPath];
        if (whole && rest) {
            [whole seekToEndOfFile];
            [whole writeData:rest];
            [whole closeFile];
        }
        [[NSFileManager defaultManager] removeItemAtPath:partPath error:NULL];
        [info removeObjectForKey:@"appendTo"];
        [info removeObjectForKey:@"partPath"];
        NSDictionary *attributes = [[NSFileManager defaultManager]
            attributesOfItemAtPath:appendTo error:NULL];
        if (attributes[NSFileSize]) info[@"receivedBytes"] = attributes[NSFileSize];
    }

    [self updateDownload:key with:@{@"state": @"completed"}];
    [_mainProcess emit:@"download.done" payload:_downloadInfo[key]];
    [_downloads removeObjectForKey:key];
}

- (void)download:(id<EHEngineDownload>)download didFailWithError:(NSError *)error {
    NSNumber *key = [self keyForDownload:download];
    if (!key) return;
    [self updateDownload:key with:@{
        @"state": @"interrupted", @"error": [error localizedDescription] ?: @""}];
    [_mainProcess emit:@"download.done" payload:_downloadInfo[key]];
    [_downloads removeObjectForKey:key];
}

- (void)startCookieMonitor { [self tellOfCookiesIn:@""]; }

// Each change goes to the app once for every session that its store serves and that the app listens to. WebKit1 has one store.
- (void)tellOfCookiesIn:(NSString *)partition {
    id<EHEngineDataStore> store = [self storeOf:partition];
    if (!store) return;
    for (NSArray *each in _cookieStores) {
        if (each[0] == store) {
            if (![each[1] containsObject:partition]) [each[1] addObject:partition];
            return;
        }
    }
    if (!_cookieStores) _cookieStores = [[NSMutableArray alloc] init];
    NSMutableArray *partitions = [NSMutableArray arrayWithObject:partition];
    [_cookieStores addObject:@[store, partitions]];
    __block EHApp *app = self;   // which clears this before it goes
    [store setCookieObserver:^(NSDictionary *change) {
        for (NSString *each in [[partitions copy] autorelease]) {
            NSMutableDictionary *named = [NSMutableDictionary dictionaryWithDictionary:change];
            named[@"partition"] = each;
            [app->_mainProcess emit:@"cookies.changed" payload:[each length] ? named : change];
        }
    }];
}
- (void)stopCookieMonitor {
    for (NSArray *each in _cookieStores) { [each[0] setCookieObserver:nil]; }
    [_cookieStores release]; _cookieStores = nil;
}

- (NSString *)standardPathFor:(NSString *)name {
    NSString *home = NSHomeDirectory();
    if ([name isEqualToString:@"home"]) return home;
    if ([name isEqualToString:@"temp"]) return NSTemporaryDirectory();
    if ([name isEqualToString:@"desktop"]) return [home stringByAppendingPathComponent:@"Desktop"];
    if ([name isEqualToString:@"documents"]) return [home stringByAppendingPathComponent:@"Documents"];
    if ([name isEqualToString:@"downloads"]) return [home stringByAppendingPathComponent:@"Downloads"];
    if ([name isEqualToString:@"music"]) return [home stringByAppendingPathComponent:@"Music"];
    if ([name isEqualToString:@"pictures"]) return [home stringByAppendingPathComponent:@"Pictures"];
    if ([name isEqualToString:@"videos"]) return [home stringByAppendingPathComponent:@"Movies"];
    if ([name isEqualToString:@"exe"]) return [[NSBundle mainBundle] executablePath];
    if ([name isEqualToString:@"module"]) return [[NSBundle mainBundle] bundlePath];
    return [home stringByAppendingPathComponent:@"Library/Application Support"];
}

// Our own script, its session's preloads, and the one that it was accepted with. As that has it, the path is relative; an absolute
// one is only EHTestAcceptor's.
- (NSArray *)preloadsFor:(NSString *)partition accepted:(id<EHAccepted>)accepted own:(NSString **)text {
    NSMutableArray *sources = [NSMutableArray array], *scripts = [NSMutableArray array];
    if (_rendererRuntimeSource) [sources addObject:_rendererRuntimeSource];
    for (NSDictionary *script in _sessionPreloads[partition]) {
        // Asked again before each read: what is at the path may be another file than when the app gave it
        NSError *error = nil;
        if ([_acceptor acceptSessionPreload:script[@"path"] type:script[@"type"] error:&error])
            [sources addObject:[self preloadSourceAt:script[@"path"]]];
        else NSLog(@"[host] a session's preload script isn't run: %@", [error localizedDescription]);
    }
    NSString *own = [accepted preferences][@"preload"];
    if ([own isKindOfClass:[NSString class]] && [own length]) {
        NSString *path = [own hasPrefix:@"/"] ? own : [_resourcePath stringByAppendingPathComponent:own];
        // The first time it has just been accepted. By the next, the path may lead to another file, or to none
        if (!*text || [[self payloadPathOf:path] isEqual:own]) *text = [self preloadSourceAt:path];
        else {
            NSLog(@"[host] the preload script changed and cannot be read again");
            [_acceptor preloadHasChanged:path];
        }
        [sources addObject:*text];
    }
    for (NSString *source in sources) {
        if (![source length]) continue;
        EHPreloadScript *preload = [[[EHPreloadScript alloc] init] autorelease];
        [preload setSource:source];
        [preload setWorld:EHWorldPreload];
        [scripts addObject:preload];
    }
    return scripts;
}

- (void)givePreloadsTo:(EHWindow *)window {
    NSString *own = [window ownPreload];
    NSArray *scripts = [self preloadsFor:[window partition] accepted:[window accepted] own:&own];
    [window setOwnPreload:own];
    [[window page] setPreloadScripts:scripts];
}

// The script at a path of the disk's as the engine takes it; "" if it can't be read, which the app is told.
- (NSString *)preloadSourceAt:(NSString *)preloadPath {
    if (![preloadPath hasPrefix:@"/"]) return @"";
    NSString *preload = [NSString stringWithContentsOfFile:preloadPath encoding:NSUTF8StringEncoding error:NULL];
    if (preload) return _preloadForm ? _preloadForm(preload) : preload;
    [_mainProcess emit:@"window.preloadError" payload:@{@"preloadPath": preloadPath, @"error": @"the preload script could not be read"}];
    return @"";
}

- (NSMenu *)buildMenuFromTemplate:(NSArray *)items {
    NSMenu *menu = [[[NSMenu alloc] init] autorelease];
    [menu setAutoenablesItems:NO];
    if (![items isKindOfClass:[NSArray class]]) return menu;
    for (NSDictionary *item in items) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        if ([item[@"type"] isEqualToString:@"separator"]) {
            [menu addItem:[NSMenuItem separatorItem]];
            continue;
        }
        NSString *label = [self stripMnemonics:item[@"label"]];
        NSMenuItem *menuItem = [[[NSMenuItem alloc] initWithTitle:label
                                                           action:NULL keyEquivalent:@""] autorelease];
        [self applyAccelerator:item[@"accelerator"] toItem:menuItem];

        NSArray *submenu = item[@"submenu"];
        if ([submenu isKindOfClass:[NSArray class]]) {
            NSMenu *child = [self buildMenuFromTemplate:submenu];
            [child setTitle:label];
            [menuItem setSubmenu:child];
            // The Services menu is filled in by the system rather than by the
            // app, so it is handed over rather than built from the template.
            if ([[item[@"role"] lowercaseString] isEqualToString:@"services"])
                [EHCurrentApplication() setServicesMenu:child];
        } else if ([item[@"role"] isKindOfClass:[NSString class]]) {
            // An item showing the wording the role brought with it can be
            // renamed as its state changes; one the app titled itself cannot.
            if ([item[@"roleLabel"] boolValue]) [menuItem setTag:EHRoleLabelledItemTag];
            [self applyRole:item[@"role"] toItem:menuItem];
        } else if (item[@"wireId"]) {
            // Routed back to the app's own click handler.
            [menuItem setTarget:self];
            [menuItem setAction:@selector(menuItemSelected:)];
            [menuItem setRepresentedObject:item[@"wireId"]];
        }

        [menuItem setEnabled:item[@"enabled"] ? [item[@"enabled"] boolValue] : YES];
        if ([item[@"type"] isEqualToString:@"checkbox"] || [item[@"type"] isEqualToString:@"radio"])
            [menuItem setState:[item[@"checked"] boolValue] ? NSOnState : NSOffState];
        [menu addItem:menuItem];
    }
    return menu;
}

// Roles are dispatched through the responder chain, so the standard editing and
// window commands work without involving the main process.
// "&File" is a Windows mnemonic marker; macOS shows the label without it, and
// "&&" is a literal ampersand.
- (NSString *)stripMnemonics:(id)value {
    if (![value isKindOfClass:[NSString class]]) return @"";
    NSString *label = value;
    NSMutableString *out = [NSMutableString stringWithCapacity:[label length]];
    NSUInteger length = [label length];
    for (NSUInteger i = 0; i < length; i++) {
        unichar c = [label characterAtIndex:i];
        if (c != '&') { [out appendFormat:@"%C", c]; continue; }
        if (i + 1 < length && [label characterAtIndex:i + 1] == '&') { [out appendString:@"&"]; i++; }
    }
    return out;
}

- (void)applyRole:(NSString *)role toItem:(NSMenuItem *)item {
    if (![role isKindOfClass:[NSString class]]) return;
    // Each action is spelled out as a selector, so that drydock-objc can read it.
    const struct { NSString *role; SEL action; NSString *key; } roles[] = {
        {@"quit", @selector(terminate:), @"q"},
        {@"close", @selector(performClose:), @"w"},
        {@"minimize", @selector(performMiniaturize:), @"m"},
        {@"zoom", @selector(zoom:), @""},
        {@"front", @selector(arrangeInFront:), @""},
        {@"hide", @selector(hide:), @"h"},
        {@"hideothers", @selector(hideOtherApplications:), @"h"},
        {@"unhide", @selector(unhideAllApplications:), @""},
        {@"copy", @selector(copy:), @"c"},
        {@"cut", @selector(cut:), @"x"},
        {@"paste", @selector(paste:), @"v"},
        {@"pasteandmatchstyle", @selector(pasteAsPlainText:), @"V"},
        {@"delete", @selector(delete:), @""},
        {@"undo", @selector(undo:), @"z"},
        {@"redo", @selector(redo:), @"Z"},
        {@"selectall", @selector(selectAll:), @"a"},
        // Page zoom is the engine's own, dispatched down the responder chain to
        // whichever web view is first responder.
        {@"zoomin", @selector(zoomPageIn:), @"+"},
        {@"zoomout", @selector(zoomPageOut:), @"-"},
        {@"resetzoom", @selector(resetPageZoom:), @"0"},
        {@"startspeaking", @selector(startSpeaking:), @""},
        {@"stopspeaking", @selector(stopSpeaking:), @""},
        {@"about", @selector(orderFrontStandardAboutPanel:), @""},
    };
    NSString *lowered = [role lowercaseString];
    // Full screen is aimed at the key window rather than sent down the responder
    // chain, so the item is retitled against that window's state. Ctrl+Cmd+F is
    // the key equivalent every Mac app uses for it.
    if ([lowered isEqualToString:@"togglefullscreen"]) {
        [item setTarget:self];
        [item setAction:@selector(toggleFullScreenOfKeyWindow:)];
        if ([[item keyEquivalent] length] == 0) {
            [item setKeyEquivalent:@"f"];
            [item setKeyEquivalentModifierMask:NSCommandKeyMask | NSControlKeyMask];
        }
        return;
    }
    // Reload has no responder-chain equivalent, so it is dispatched here.
    if ([lowered isEqualToString:@"reload"] || [lowered isEqualToString:@"forcereload"]) {
        [item setTarget:self];
        [item setAction:[lowered isEqualToString:@"reload"]
            ? @selector(reloadKeyWindow:) : @selector(reloadKeyWindowIgnoringCache:)];
        if ([[item keyEquivalent] length] == 0) {
            [item setKeyEquivalent:@"r"];
            [item setKeyEquivalentModifierMask:[lowered isEqualToString:@"reload"]
                ? NSCommandKeyMask : (NSCommandKeyMask | NSShiftKeyMask)];
        }
        return;
    }
    for (size_t i = 0; i < sizeof roles / sizeof *roles; i++) {
        if (![lowered isEqualToString:roles[i].role]) continue;
        [item setAction:roles[i].action];
        if ([[item keyEquivalent] length] == 0 && [roles[i].key length] > 0) {
            [item setKeyEquivalent:roles[i].key];
            [item setKeyEquivalentModifierMask:NSCommandKeyMask];
        }
        return;
    }
}

- (EHWindow *)keyEHWindow {
    for (EHWindow *window in [_windows allValues]) {
        if ([[window window] isKeyWindow]) return window;
    }
    return [[_windows allValues] firstObject];
}

- (void)toggleFullScreenOfKeyWindow:(id)sender {
    [[self keyNativeWindow] toggleFullScreen:sender];
}

- (NSWindow *)keyNativeWindow {
    NSWindow *native = [EHCurrentApplication() keyWindow] ?: [EHCurrentApplication() mainWindow];
    return native ?: [[self keyEHWindow] window];
}

// A full screen item wearing the wording its role supplied is named for the
// direction it would move the window: "Enter Full Screen" while the window is a
// window, "Exit Full Screen" while it fills the screen. Menus here do not
// autoenable, so nothing validates the item on the way to the screen and the
// title is written when the state it names changes instead.
- (void)fullScreenStateChanged:(NSNotification *)notification {
    BOOL fullScreen = ([[self keyNativeWindow] styleMask] & NSFullScreenWindowMask) != 0;
    [self retitleFullScreenItemsIn:[EHCurrentApplication() mainMenu] toFullScreen:fullScreen];
}

- (void)retitleFullScreenItemsIn:(NSMenu *)menu toFullScreen:(BOOL)fullScreen {
    for (NSMenuItem *item in [menu itemArray]) {
        if ([item submenu]) [self retitleFullScreenItemsIn:[item submenu] toFullScreen:fullScreen];
        if ([item action] != @selector(toggleFullScreenOfKeyWindow:)) continue;
        if ([item tag] != EHRoleLabelledItemTag) continue;
        [item setTitle:fullScreen ? @"Exit Full Screen" : @"Enter Full Screen"];
    }
}

- (void)reloadKeyWindow:(id)sender {
    [[[self keyEHWindow] page] reloadIgnoringCache:NO];
}

- (void)reloadKeyWindowIgnoringCache:(id)sender {
    [[[self keyEHWindow] page] reloadIgnoringCache:YES];
}

- (void)menuItemSelected:(NSMenuItem *)sender {
    id wireId = [sender representedObject];
    if (wireId) [_mainProcess emit:@"menu.click" payload:@{@"wireId": wireId}];
}

// Translates an Electron accelerator ("CmdOrCtrl+Shift+K") into a key
// equivalent plus modifier mask.
- (void)applyAccelerator:(NSString *)accelerator toItem:(NSMenuItem *)item {
    if (![accelerator isKindOfClass:[NSString class]] || [accelerator length] == 0) return;
    NSArray *parts = [accelerator componentsSeparatedByString:@"+"];
    NSUInteger modifiers = 0;
    NSString *key = nil;
    for (NSString *rawPart in parts) {
        NSString *part = [rawPart lowercaseString];
        if ([part isEqualToString:@"cmd"] || [part isEqualToString:@"command"] ||
            [part isEqualToString:@"cmdorctrl"] || [part isEqualToString:@"commandorcontrol"])
            modifiers |= NSCommandKeyMask;
        else if ([part isEqualToString:@"ctrl"] || [part isEqualToString:@"control"])
            modifiers |= NSControlKeyMask;
        else if ([part isEqualToString:@"alt"] || [part isEqualToString:@"option"])
            modifiers |= NSAlternateKeyMask;
        else if ([part isEqualToString:@"shift"]) modifiers |= NSShiftKeyMask;
        else if ([part isEqualToString:@"super"] || [part isEqualToString:@"meta"])
            modifiers |= NSCommandKeyMask;
        else key = rawPart;
    }
    if (!key) return;

    NSDictionary *named = @{
        @"plus": @"+", @"space": @" ", @"tab": @"\t", @"backspace": @"\b",
        @"delete": @"\177", @"escape": @"\033", @"esc": @"\033",
        @"return": @"\r", @"enter": @"\r",
        @"up": @"\uf700", @"down": @"\uf701", @"left": @"\uf702", @"right": @"\uf703",
        @"home": @"\uf729", @"end": @"\uf72b", @"pageup": @"\uf72c", @"pagedown": @"\uf72d"};
    NSString *lowered = [key lowercaseString];
    NSString *equivalent = named[lowered];
    if (!equivalent && [lowered hasPrefix:@"f"] && [lowered length] <= 3) {
        int number = [[lowered substringFromIndex:1] intValue];
        if (number >= 1 && number <= 12)
            equivalent = [NSString stringWithFormat:@"%C", (unichar)(0xF704 + number - 1)];
    }
    if (!equivalent) equivalent = lowered;
    [item setKeyEquivalent:equivalent];
    [item setKeyEquivalentModifierMask:modifiers];
}

@end
