// platform: 10.9 x86_64 with Aqua WebKit -- nonpersistent WKWebViews, windowless except in the guest paste children
// spec: electron/runtime/host/EHWKBridge.h -- who may speak for a page, and in which document
//
//   usage: wk_bridge PORT DIR [CASE...]
//     PORT  slow_server.py's; DIR  a scratch directory, which is also this program's home
//     RECAULK_DISPOSABLE_GUEST=1 lets a case kill a page's process, and Run C check file paste.
//   Prints "CASE wk NAME PASS", FAIL or NOTRUN and why. Exit 0: none failed.
#import <errno.h>
#import <pwd.h>
#import <spawn.h>
#import <sys/wait.h>
#import "EHApp.h"
#import "outside.h"
#import <float.h>
#import <libproc.h>
#import <signal.h>
#import "engine_host.h"
#import "../probes/report.h"
#import "faults.h"
#import "stand_in.h"
#import "wk_scripts.h"

#pragma mark - Helpers

static EHWKEngine *gWK;                  // gEngine
static NSMutableArray *gObserved;        // @[kind, fields], of this case

// A frame as WebKit describes one to its delegate
@interface FakeOrigin : NSObject
@property (copy) NSString *protocol, *host;
@property NSInteger port;
@end
@implementation FakeOrigin
@synthesize protocol = _protocol, host = _host, port = _port;
- (void)dealloc { [_protocol release]; [_host release]; [super dealloc]; }
@end
@interface FakeFrame : NSObject
@property BOOL isMainFrame;
@property (retain) FakeOrigin *securityOrigin;
@property (retain) NSURLRequest *request;   // nil: a real one always has it
@end
@implementation FakeFrame
@synthesize isMainFrame = _isMainFrame, securityOrigin = _securityOrigin, request = _request;
- (void)dealloc { [_securityOrigin release]; [_request release]; [super dealloc]; }
@end
static WKFrameInfo *frameOf(NSString *protocol, NSString *host, NSInteger port, BOOL isMain) {
    FakeOrigin *origin = [[FakeOrigin new] autorelease];
    [origin setProtocol:protocol];
    [origin setHost:host];
    [origin setPort:port];
    FakeFrame *frame = [[FakeFrame new] autorelease];
    [frame setSecurityOrigin:origin];
    [frame setIsMainFrame:isMain];
    return (WKFrameInfo *)frame;
}
// protocol "": an origin of its own
static WKFrameInfo *frameAt(NSString *protocol, NSString *host, NSString *url) {
    WKFrameInfo *frame = frameOf(protocol, host, 0, YES);
    [(FakeFrame *)frame setRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:url]]];
    return frame;
}
static WKFrameInfo *appFrame(void) { return frameOf(@"http", @"app.invalid", 0, YES); }
static NSString *at(NSString *url) { return url; }

static NSString *json(id object) {
    return [[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:object options:0 error:NULL] encoding:NSUTF8StringEncoding] autorelease];
}
static id parsed(NSString *text) {
    return text ? [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL] : nil;
}
static NSString *promptOf(NSDictionary *message) {
    return [@"recaulk:" stringByAppendingString:[json(message) stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet alphanumericCharacterSet]]];
}

// The argument that this bridge's script for a world is given: its secret, the nonce. Read as a page never can.
static NSDictionary *argumentIn(NSArray *userScripts, WKContentWorld *world) {
    for (WKUserScript *script in userScripts) {
        NSString *source = [script valueForKey:@"source"];
        NSUInteger start = [source rangeOfString:@"\n)(" options:NSBackwardsSearch].location, end = [source rangeOfString:@");\n})()" options:NSBackwardsSearch].location;
        if (start == NSNotFound || end == NSNotFound) continue;
        NSDictionary *argument = parsed([source substringWithRange:NSMakeRange(start + 3, end - start - 3)]);
        if (world == [WKContentWorld pageWorld] ? [argument count] == 1 : argument[@"secret"] && (argument[@"preloads"] != nil) == [[world valueForKey:@"name"] isEqual:@"recaulk-preload"])
            return argument;
    }
    return nil;
}
static NSString *secretOf(EHWKBridge *bridge, WKContentWorld *world) {
    return argumentIn([bridge userScriptsForPreloads:preloads(@[@"1"])], world)[@"secret"];
}
static NSDictionary *claimWith(EHWKBridge *bridge, NSString *secret, WKFrameInfo *frame) {   // {t, d}, or nil
    return parsed([[bridge answerPrompt:promptOf(@{@"k": @"claim", @"s": secret}) frame:frame] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding]);
}
static NSString *claim(EHWKBridge *bridge, WKContentWorld *world, WKFrameInfo *frame) {   // the token
    return claimWith(bridge, secretOf(bridge, world), frame)[@"t"];
}
static EHWKBridge *bridgeAt(NSString *url) {
    EHWKBridge *bridge = [[[EHWKBridge alloc] initWithSetup:[gWK setup] viewId:7] autorelease];
    if (url) [bridge didCommitURL:at(url)];
    return bridge;
}
// world nil: by prompt. Gives the kind that was accepted.
static NSString *say(EHWKBridge *bridge, NSString *token, NSString *kind, WKContentWorld *world, WKFrameInfo *frame) {
    NSString *accepted = nil;
    EHFrameRef *from = [bridge frameForText:json(@{@"t": token ?: @"", @"k": kind, @"c": @"channel", @"id": @1, @"a": @"x"}) frame:frame world:world kind:&accepted];
    CHECK(!from == !accepted, @"%@ %@", from, accepted);
    return accepted;
}
static NSArray *observed(NSString *kind) {   // the fields
    NSMutableArray *found = [NSMutableArray array];
    for (NSArray *each in gObserved) if ([each[0] isEqual:kind]) [found addObject:each[1]];
    return found;
}

// Hears all that a page's preload says, and answers with clone.js's text as `answers` gives it. nil: not yet, or never.
@interface Ears : Host {
@public
    NSMutableArray *heard;   // of Said
    NSMutableArray *runtime; // the same, of the runtime's own channels
    NSString *(^answers)(NSString *channel, NSString *args);
    void (^reply)(EHIPCPayload *);   // of the last question that got no answer
}
- (NSArray *)on:(NSString *)channel;   // the first arguments
@end
@interface Said : NSObject {
@public
    NSString *channel, *mode, *args;
    NSNumber *requestId;
    EHFrameRef *frame;
}
// Methods, since a message to nil gives nil where a field of nil is a crash: a check before may have failed
- (EHFrameRef *)frame;
- (NSNumber *)requestId;
@end
@implementation Said
- (EHFrameRef *)frame { return frame; }
- (NSNumber *)requestId { return requestId; }
- (void)dealloc { [channel release]; [mode release]; [args release]; [requestId release]; [frame release]; [super dealloc]; }
- (id)first { return [EHWKCloneValue(args) firstObject]; }
- (NSString *)description { return [NSString stringWithFormat:@"%@ %@ %@", mode, channel, [args length] > 200 ? @"(long)" : args]; }
@end
@implementation Ears
- (id)init {
    if (!(self = [super init])) return nil;
    heard = [[NSMutableArray alloc] init];
    runtime = [[NSMutableArray alloc] init];
    return self;
}
- (void)dealloc { [heard release]; [runtime release]; [answers release]; [reply release]; [super dealloc]; }
- (Said *)take:(EHIPCPayload *)message from:(EHFrameRef *)from {
    NSDictionary *wire = wireOf(message);
    Said *said = [[Said new] autorelease];
    said->channel = [wire[@"channel"] copy];
    said->mode = [wire[@"mode"] copy];
    said->args = [wire[@"args"] copy];
    said->requestId = [wire[@"requestId"] retain];
    said->frame = [from retain];
    [[said->channel hasPrefix:@"__electron_"] ? runtime : heard addObject:said];
    return said;
}
- (NSArray *)on:(NSString *)channel {
    NSMutableArray *found = [NSMutableArray array];
    for (Said *said in heard) if ([said->channel isEqual:channel]) [found addObject:[said first] ?: [NSNull null]];
    return found;
}
- (void)view:(id<EHEngineView>)view didReceiveMessage:(EHIPCPayload *)message from:(EHFrameRef *)from {
    Said *said = [self take:message from:from];
    NSString *text = [said->mode isEqual:@"invoke"] && answers ? answers(said->channel, said->args) : nil;
    if (text) [view pushMessage:wkInvokeReplyText(said->requestId, text) toFrame:from];
}
- (void)view:(id<EHEngineView>)view answerSyncMessage:(EHIPCPayload *)message from:(EHFrameRef *)from reply:(void (^)(EHIPCPayload *))given {
    Said *said = [self take:message from:from];
    NSString *text = answers ? answers(said->channel, said->args) : nil;
    if (text) { given(wkAnswerText(text)); return; }
    [reply release];
    reply = [given copy];
}
- (void)view:(id<EHEngineView>)view preloadFailed:(NSString *)message { [events addObject:[@"preloadFailed " stringByAppendingString:message]]; }
@end

static EHFrameRef *lastFrame(Ears *host) {
    return [(Said *)[host->heard lastObject] frame];
}

static NSString *fileFor(NSString *name, NSString *text) {
    NSString *path = [gDirectory stringByAppendingPathComponent:name];
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];
    CHECK([text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL], @"%@", path);
    return path;
}
static NSString *const kNames = @"const { ipcRenderer, contextBridge } = require('electron');\n";
static Ears *ears(void) {   // gives back the first argument, or the list of them for "all"
    Ears *host = [[Ears new] autorelease];
    host->answers = [^NSString *(NSString *channel, NSString *args) {
        if ([channel isEqual:@"never"]) return nil;
        return [channel isEqual:@"all"] ? args : EHWKCloneText([EHWKCloneValue(args) firstObject]);
    } copy];
    return host;
}
static id<EHEngineView> viewOf(Ears *host, NSInteger viewId, NSString *preload) { return viewFor(host, viewId, [kNames stringByAppendingString:preload]); }
static WKWebView *pageOf(id<EHEngineView> view) { return [[[view view] subviews] firstObject]; }
static NSArray *scriptsOf(id<EHEngineView> view) { return [pageOf(view) valueForKeyPath:@"configuration.userContentController.userScripts"]; }
static NSString *otherSite(NSString *path) { return [served(path) stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"localhost"]; }

// Whether the preload that is shown can send, ask, and be answered and pushed to. It needs kEcho.
static NSString *const kEcho =
    @"ipcRenderer.on('pushed', (event, text) => ipcRenderer.send('got', text));\n"
    "ipcRenderer.on('try', (event, text) => {\n"
    "  let answer; try { answer = ipcRenderer.sendSync('sync', text); } catch (e) { answer = String(e); }\n"
    "  ipcRenderer.send('answer', answer);\n"
    "  ipcRenderer.invoke('invoke', text).then((v) => ipcRenderer.send('reply', v), (e) => ipcRenderer.send('reply', String(e)));\n"
    "});\n";
static void checkWorks(Ears *host, id<EHEngineView> view, NSString *what) {
    [host->heard removeAllObjects];
    NSString *text = [@"for " stringByAppendingString:what];
    [view pushMessage:wkEvent(@"pushed", @[text]) toFrame:nil];
    [view pushMessage:wkEvent(@"try", @[text]) toFrame:nil];
    CHECK(waitFor(^BOOL { return [[host on:@"reply"] count] > 0; }), @"%@: %@", what, host->heard);
    for (NSString *channel in @[@"got", @"answer", @"reply"]) CHECK([[host on:channel] isEqual:@[text]], @"%@, %@: %@", what, channel, host->heard);
}

#pragma mark - The bridge by itself

static void claims(void) {
    for (int first = 0; first < 2; first++) {
        EHWKBridge *bridge = bridgeAt(nil);
        WKContentWorld *preload = [bridge preloadWorld], *private = [bridge privateWorld];
        CHECK(!claim(bridge, preload, appFrame()) && ![bridge documentId], @"a claim before any document");
        [bridge didCommitURL:at(@"http://app.invalid/a")];
        CHECK(!claimWith(bridge, @"guessed", appFrame()) && !claimWith(bridge, @"", appFrame()));
        CHECK(!claimWith(bridge, argumentIn([bridge userScriptsForPreloads:preloads(@[@"1"])], [WKContentWorld pageWorld])[@"nonce"], appFrame()), @"the nonce is a secret");
        CHECK(!claim(bridge, preload, frameOf(@"http", @"app.invalid", 0, NO)), @"a subframe");
        CHECK(!claim(bridge, preload, frameOf(@"http", @"other.invalid", 0, YES)), @"another site");
        CHECK(![bridge hasPreload]);
        NSDictionary *one = claimWith(bridge, secretOf(bridge, first ? preload : private), appFrame());
        NSDictionary *two = claimWith(bridge, secretOf(bridge, first ? private : preload), appFrame());
        CHECK([one[@"t"] length] == 32 && [two[@"t"] length] == 32 && ![one[@"t"] isEqual:two[@"t"]], @"%@ %@", one, two);
        CHECK([one[@"d"] isEqual:two[@"d"]] && [one[@"d"] isEqual:[bridge documentId]] && [bridge hasPreload], @"%@ %@", one, two);
        CHECK(!claim(bridge, preload, appFrame()) && !claim(bridge, private, appFrame()), @"a second claim");
        NSString *before = [bridge documentId];
        [bridge didCommitURL:at(@"http://app.invalid/b")];
        CHECK(![[bridge documentId] isEqual:before] && ![bridge hasPreload]);
        CHECK(claim(bridge, preload, appFrame()) && claim(bridge, private, appFrame()), @"in the next document");
        [bridge expire];
        CHECK(!claim(bridge, preload, appFrame()) && ![bridge documentId], @"a claim after the end");
        CHECK(![bridge answerPrompt:promptOf(@{@"k": @"claim", @"s": [@"" stringByPaddingToLength:4096 withString:@"x" startingAtIndex:0]}) frame:appFrame()]);
    }
}

static void tokens_and_worlds(void) {
    EHWKBridge *bridge = bridgeAt(@"http://app.invalid/a"), *other = bridgeAt(@"http://app.invalid/a");
    WKContentWorld *preload = [bridge preloadWorld], *private = [bridge privateWorld], *page = [WKContentWorld pageWorld];
    NSString *itsPreload = claim(bridge, preload, appFrame()), *itsPrivate = claim(bridge, private, appFrame());
    NSString *others = claim(other, preload, appFrame());
    NSArray *posted = @[@"send", @"sync-unanswered", @"invoke", @"to-host", @"preload-error", @"unavailable", @"zoom"], *asked = @[@"sync", @"zoom"];
    for (NSString *kind in [posted arrayByAddingObjectsFromArray:@[@"sync", @"claim", @"beat", @"audio", @"webview-unavailable", @"made-up", @""]]) {
        BOOL mayPost = [posted containsObject:kind], mayAsk = [asked containsObject:kind], mine = [@[@"beat", @"audio", @"webview-unavailable"] containsObject:kind];
        CHECK(!!say(bridge, itsPreload, kind, preload, appFrame()) == mayPost, @"%@, posted", kind);
        CHECK(!!say(bridge, itsPreload, kind, nil, appFrame()) == mayAsk, @"%@, asked", kind);
        CHECK(!!say(bridge, itsPrivate, kind, private, appFrame()) == mine, @"%@, posted by the private world", kind);
        CHECK(!say(bridge, itsPrivate, kind, nil, appFrame()), @"%@, asked by the private world", kind);
        CHECK(!say(bridge, itsPrivate, kind, preload, appFrame()) && !say(bridge, itsPreload, kind, private, appFrame())
              && !say(bridge, itsPreload, kind, page, appFrame()), @"%@, through another world's handler", kind);
        for (NSString *token in @[others, @"guessed", @"", secretOf(bridge, preload)])
            CHECK(!say(bridge, token, kind, preload, appFrame()) && !say(bridge, token, kind, nil, appFrame()), @"%@ with %@", kind, token);
        CHECK(!say(bridge, itsPreload, kind, preload, frameOf(@"http", @"app.invalid", 0, NO)) && !say(bridge, itsPreload, kind, nil, frameOf(@"http", @"app.invalid", 0, NO)),
              @"%@ from a subframe", kind);
        CHECK(!say(bridge, itsPreload, kind, preload, frameOf(@"https", @"app.invalid", 0, YES)), @"%@ from another origin", kind);
    }
    EHFrameRef *from = [bridge frameForText:json(@{@"t": itsPreload, @"k": @"send", @"c": @"c", @"a": @"text"}) frame:appFrame() world:preload kind:NULL];
    CHECK([from viewId] == 7 && [[from documentId] isEqual:[bridge documentId]] && [from isMainFrame] && [from attributed]
          && [[from url] isEqual:@"http://app.invalid/a"] && [[from origin] isEqual:@"http://app.invalid"] && [from world] == EHWorldPreload, @"%@ %@", [from url], [from origin]);
    CHECK([[bridge message][@"a"] isEqual:@"text"]);
    // What is no message at all
    NSString *kind = nil;
    for (id text in @[@"", @"x", @"[]", @"null", @"3", @"{}", @5, @[], json(@{@"t": @5, @"k": @"send"}), json(@{@"t": itsPreload, @"k": @5}), json(@{@"t": itsPreload}),
                      json(@{@"t": itsPreload, @"k": @"send", @"c": @5}), json(@{@"t": itsPreload, @"k": @"send", @"a": @[]}), json(@{@"t": itsPreload, @"k": @"send", @"id": @"1"})])
        CHECK(![bridge frameForText:text frame:appFrame() world:preload kind:&kind] && !kind && ![bridge message], @"%@", text);
    CHECK([observed(@"late-message-refused") count] == 0, @"none of these was late: %@", gObserved);
}

static void origins(void) {
    struct { NSString *url, *protocol, *host; NSInteger port; BOOL allowed; } cases[] = {
        {@"http://app.invalid/a", @"http", @"app.invalid", 0, YES}, {@"http://app.invalid:80/a", @"http", @"app.invalid", 0, YES},
        {@"http://app.invalid/a", @"http", @"app.invalid", 80, YES}, {@"https://app.invalid:443/", @"https", @"app.invalid", 0, YES},
        {@"HTTP://App.Invalid/a", @"http", @"app.invalid", 0, YES}, {@"http://[::1]:8080/", @"http", @"::1", 8080, YES},
        {@"http://[::1]:8080/", @"http", @"[::1]", 8080, YES}, {@"blob:http://app.invalid/1-2", @"http", @"app.invalid", 0, YES},
        {@"about:blank", @"http", @"app.invalid", 0, YES}, {@"about:blank", @"", @"", 0, YES}, {@"about:srcdoc", @"http", @"app.invalid", 0, YES},
        {@"file:///a/b.html", @"file", @"", 0, YES}, {@"app://bundle/index.html", @"app", @"bundle", 0, YES}, {@"app://bundle/x", @"app", @"other", 0, NO},
        {@"http://app.invalid/a", @"", @"", 0, YES},   // sandboxed
        {@"http://app.invalid/a", @"http", @"evil.invalid", 0, NO}, {@"http://app.invalid/a", @"https", @"app.invalid", 0, NO},
        {@"http://app.invalid/a", @"http", @"app.invalid", 81, NO}, {@"http://app.invalid:81/a", @"http", @"app.invalid", 0, NO},
        {@"blob:http://app.invalid/1-2", @"http", @"evil.invalid", 0, NO}, {@"file:///a/b.html", @"http", @"evil.invalid", 0, NO},
        {@"http://app.invalid/a", @"file", @"", 0, NO}, {@"app://bundle/x", @"http", @"bundle", 0, NO},
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        EHWKBridge *bridge = bridgeAt(cases[i].url);
        WKFrameInfo *frame = frameOf(cases[i].protocol, cases[i].host, cases[i].port, YES);
        NSString *token = claim(bridge, [bridge preloadWorld], frame);
        CHECK(!!token == cases[i].allowed, @"%@ as %@://%@:%ld", cases[i].url, cases[i].protocol, cases[i].host, (long)cases[i].port);
        if (token) CHECK(say(bridge, token, @"send", [bridge preloadWorld], frame) && say(bridge, token, @"sync", nil, frame), @"%@", cases[i].url);
    }
}

// Whatever the view tells the bridge, no message has an address that its document can't have
static void addresses_of_its_own(void) {
    WKFrameInfo *frame = frameOf(@"http", @"old.invalid", 0, YES);
    const struct { __unsafe_unretained NSString *moved, *told; } cases[] = {
        {@"http://old.invalid/b#c", @"http://old.invalid/b#c"}, {@"http://trusted.invalid/", @"http://old.invalid/a"}, {@"https://old.invalid/a", @"http://old.invalid/a"},
        {@"http://old.invalid:81/a", @"http://old.invalid/a"}, {@"file:///a", @"http://old.invalid/a"}, {@"", @"http://old.invalid/a"},
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        EHWKBridge *bridge = bridgeAt(@"http://old.invalid/a");
        NSString *token = claim(bridge, [bridge preloadWorld], frame);
        [bridge didMoveToURL:at(cases[i].moved)];
        for (NSString *kind in @[@"send", @"invoke", @"sync"]) {
            BOOL sync = [kind isEqual:@"sync"];
            EHFrameRef *from = [bridge frameForText:json(@{@"t": token, @"k": kind, @"id": @1}) frame:frame world:sync ? nil : [bridge preloadWorld] kind:NULL];
            CHECK([[from url] isEqual:cases[i].told] && [[from origin] isEqual:@"http://old.invalid"], @"%@ after %@: %@", kind, cases[i].moved, [from url]);
        }
        CHECK([[[bridge refOfFrame:frame] url] isEqual:cases[i].told], @"%@: %@", cases[i].moved, [[bridge refOfFrame:frame] url]);
        [bridge didCommitURL:at(@"http://trusted.invalid/")];
        CHECK([[[bridge frameForText:json(@{@"t": token, @"k": @"send"}) frame:frame world:[bridge preloadWorld] kind:NULL] url] isEqual:cases[i].told], @"late, %@", cases[i].moved);
    }
    const struct { __unsafe_unretained NSString *from, *to; BOOL may; } moves[] = {
        {@"about:blank", @"http://opener.invalid/", YES}, {@"about:blank", @"about:blank#x", YES}, {@"data:text/html,x", @"data:text/html,x#y", YES},
        {@"data:text/html,x", @"data:text/html,z", NO}, {@"blob:http://a.invalid/1", @"blob:http://a.invalid/1#y", YES}, {@"blob:http://a.invalid/1", @"http://a.invalid/", NO},
        {@"file:///a", @"file:///b?c", YES}, {@"file:///a", @"http://a.invalid/", NO}, {@"http://a.invalid", @"http://a.invalid/#x", YES},
        {@"http://a.invalid/", @"about:blank", NO}, {@"http://a.invalid/?q=a|b", @"http://a.invalid/?q=é", YES}, {@"app://host/a", @"app://other/a", NO},
    };
    for (size_t i = 0; i < sizeof moves / sizeof moves[0]; i++) CHECK(EHWKMayMove(moves[i].from, moves[i].to) == moves[i].may, @"%@ to %@", moves[i].from, moves[i].to);
    // A sandboxed page has no origin that could tell
    EHWKBridge *bridge = bridgeAt(@"http://old.invalid/a");
    WKFrameInfo *none = frameOf(@"", @"", 0, YES);
    NSString *token = claim(bridge, [bridge preloadWorld], none);
    [bridge didMoveToURL:at(@"http://trusted.invalid/")];
    EHFrameRef *from = [bridge frameForText:json(@{@"t": token ?: @"", @"k": @"send"}) frame:none world:[bridge preloadWorld] kind:NULL];
    CHECK([[from origin] isEqual:@"null"] && [[from url] isEqual:@"http://old.invalid/a"], @"%@ %@", [from origin], [from url]);
}

// Each message carries its document's own address. What the load told is only taken where there is none
static void own_word(void) {
    const struct { __unsafe_unretained NSString *shown, *protocol, *host, *says, *told; } cases[] = {   // told nil: the claim is refused
        {@"http://trusted.invalid/", @"", @"", @"about:blank", @"about:blank"}, {@"file:///app.html", @"", @"", @"about:blank", @"about:blank"},
        {@"http://trusted.invalid/", @"", @"", @"http://evil.invalid/box", @"http://evil.invalid/box"}, {@"http://trusted.invalid/", @"file", @"", @"file:///app.html", nil},
        {@"http://trusted.invalid/", @"http", @"evil.invalid", @"http://evil.invalid/box", nil},
        {@"http://app.invalid/a", @"http", @"app.invalid", @"http://app.invalid/b", @"http://app.invalid/b"}, {@"", @"http", @"app.invalid", @"http://app.invalid/b", @"http://app.invalid/b"},
        {@"", @"", @"", @"about:blank", @"about:blank"}, {@"about:blank", @"http", @"app.invalid", @"http://app.invalid/b", @"http://app.invalid/b"},
        {@"http://app.invalid/a", @"http", @"evil.invalid", @"http://app.invalid/a", nil}, {@"http://app.invalid/a", @"http", @"app.invalid", @"http://evil.invalid/", nil},
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        EHWKBridge *bridge = bridgeAt(cases[i].shown);
        WKFrameInfo *frame = frameAt(cases[i].protocol, cases[i].host, cases[i].says);
        NSString *token = claim(bridge, [bridge preloadWorld], frame);
        CHECK(!token == !cases[i].told, @"%zu", i);
        if (!token) continue;
        CHECK([[bridge url] isEqual:cases[i].told] && claim(bridge, [bridge privateWorld], frame), @"%zu: %@", i, [bridge url]);
        // Whatever the view hears next
        for (NSString *moved in @[@"http://trusted.invalid/", @"http://app.invalid/x"]) {
            [bridge didMoveToURL:moved];
            EHFrameRef *from = [bridge frameForText:json(@{@"t": token, @"k": @"send"}) frame:frame world:[bridge preloadWorld] kind:NULL];
            CHECK([[from url] isEqual:cases[i].told], @"%zu: %@", i, [from url]);
        }
    }
    // A step that the view hasn't heard of yet; and about:blank, in which its opener has written, and which has the opener's address since
    EHWKBridge *bridge = bridgeAt(@"http://app.invalid/a");
    NSString *token = claim(bridge, [bridge preloadWorld], frameAt(@"http", @"app.invalid", @"http://app.invalid/a"));
    EHFrameRef *from = [bridge frameForText:json(@{@"t": token, @"k": @"send"}) frame:frameAt(@"http", @"app.invalid", @"http://app.invalid/a#x") world:[bridge preloadWorld] kind:NULL];
    CHECK([[from url] isEqual:@"http://app.invalid/a#x"], @"%@", [from url]);
    bridge = bridgeAt(@"about:blank");
    WKFrameInfo *blank = frameAt(@"http", @"app.invalid", @"about:blank");
    token = claim(bridge, [bridge preloadWorld], blank);
    [bridge didMoveToURL:@"http://app.invalid/opener"];
    CHECK([[[bridge refOfFrame:blank] url] isEqual:@"http://app.invalid/opener"], @"%@", [[bridge refOfFrame:blank] url]);
    // A file: page's blob: address doesn't say whose it is
    for (int known = 0; known < 2; known++) {
        bridge = bridgeAt(@"blob:null/1-2");
        [bridge setFileBlobs:@[known ? @"blob:null/1-2" : @"blob:null/3-4"]];
        CHECK(!!claim(bridge, [bridge preloadWorld], frameAt(@"file", @"", @"blob:null/1-2#x")) == known, @"%d", known);
        CHECK(!claim(bridge, [bridge privateWorld], frameAt(@"http", @"evil.invalid", @"blob:null/1-2")));
    }
    // The two worlds of one document have one origin
    bridge = bridgeAt(@"about:blank");
    claim(bridge, [bridge preloadWorld], blank);
    CHECK(!claim(bridge, [bridge privateWorld], frameAt(@"http", @"evil.invalid", @"about:blank")));
}

static void late_messages(void) {
    NSArray *kinds = @[@"send", @"sync-unanswered", @"invoke", @"to-host", @"sync", @"zoom", @"preload-error", @"unavailable"];
    WKFrameInfo *old = frameOf(@"http", @"old.invalid", 0, YES), *new = frameOf(@"http", @"127.0.0.1", 0, YES);
    EHWKBridge *bridge = bridgeAt(@"http://old.invalid/a");
    WKContentWorld *world = [bridge preloadWorld];
    NSString *token = claim(bridge, world, old), *document = [bridge documentId], *beats = claim(bridge, [bridge privateWorld], old);
    [bridge didMoveToURL:at(@"http://old.invalid/a#later")];
    [bridge didCommitURL:at(@"http://127.0.0.1/b")];
    claim(bridge, world, new);
    EHFrameRef *from = [bridge frameForText:json(@{@"t": token, @"k": @"send"}) frame:old world:world kind:NULL];
    CHECK([[from url] isEqual:@"http://old.invalid/a#later"] && [[from documentId] isEqual:document] && [[from origin] isEqual:@"http://old.invalid"], @"%@", [from url]);
    for (NSString *kind in kinds) {
        [gObserved removeAllObjects];
        BOOL taken = [@[@"send", @"sync-unanswered"] containsObject:kind];
        CHECK(!!say(bridge, token, kind, [kind isEqual:@"sync"] ? nil : world, old) == taken, @"%@", kind);
        NSString *word = [@[@"invoke", @"send", @"sync", @"sync-unanswered", @"to-host"] containsObject:kind] ? kind : @"private";
        NSArray *wanted = taken ? @[] : @[@{@"count": @1, @"message": word, @"origin": @"remote"}];
        CHECK([observed(@"late-message-refused") isEqual:wanted], @"%@: %@", kind, gObserved);
        CHECK(!say(bridge, token, kind, world, new) && !say(bridge, token, kind, [bridge privateWorld], old), @"%@ with the new document's origin", kind);
    }
    CHECK([observed(@"sync-unanswered") count] == 0);
    CHECK(!say(bridge, beats, @"beat", [bridge privateWorld], old), @"a late heartbeat");
    for (int how = 0; how < 3; how++) {   // a second commit, the end, and more documents than are remembered
        [gObserved removeAllObjects];
        if (how == 0) [bridge didCommitURL:at(@"file:///b")];
        else if (how == 1) [bridge expire];
        else for (int i = 0; i < 80; i++) { [bridge didCommitURL:at(@"file:///c")]; claim(bridge, world, frameOf(@"file", @"", 0, YES)); }
        for (NSString *kind in @[@"send", @"sync-unanswered"]) CHECK(!say(bridge, token, kind, world, old), @"%@ %d", kind, how);
        CHECK([observed(@"late-message-refused") count] == (how < 2 ? 2 : 0), @"%d: %@", how, gObserved);
    }
}

static void unanswered_sync_counts_once(void) {
    EHWKBridge *bridge = bridgeAt(@"file:///a");
    WKFrameInfo *frame = frameOf(@"file", @"", 0, YES);
    NSString *token = claim(bridge, [bridge preloadWorld], frame);
    CHECK(say(bridge, token, @"sync-unanswered", [bridge preloadWorld], frame), @"the prompt never came");
    CHECK([observed(@"sync-unanswered") isEqual:(@[@{@"count": @1, @"origin": @"file"}])], @"%@", gObserved);
    CHECK(!say(bridge, token, @"sync-unanswered", [bridge preloadWorld], frame), @"the same again");
    [bridge didCommitURL:at(@"file:///b")];
    token = claim(bridge, [bridge preloadWorld], frame);
    CHECK(say(bridge, token, @"sync", nil, frame) && !say(bridge, token, @"sync-unanswered", [bridge preloadWorld], frame), @"the prompt had come");
    CHECK([observed(@"sync-unanswered") count] == 1 && [observed(@"late-message-refused") count] == 0, @"%@", gObserved);
}

static void held_blocks(void) {
    EHWKBridge *bridge = bridgeAt(@"file:///a");
    NSMutableArray *given = [NSMutableArray array];
    void (^take)(id) = ^(id answer) { [given addObject:answer ?: @"nil"]; };
    void (^one)(id) = [bridge hold:take], (^two)(id) = [bridge hold:take];
    [[one retain] autorelease]; [[two retain] autorelease];
    one(@"1"); one(@"again");
    CHECK([given isEqual:@[@"1"]], @"%@", given);
    [bridge didCommitURL:at(@"file:///b")];
    two(@"late");
    CHECK([given isEqual:(@[@"1", @"nil"])], @"%@", given);
    [bridge hold:^(id answer) { take(answer); [bridge hold:take]; [bridge expire]; }];   // one held, and an end, inside an end
    [bridge expire];
    CHECK([given count] == 4, @"%@", given);
}

#pragma mark - Real pages

// clone.js itself reads what EHWKCloneText writes, and it takes only what it would have written
static void clone_text(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, @"ipcRenderer.on('value', (event, value, text) => ipcRenderer.send('read', JSON.stringify(value) === text ? 'same' : JSON.stringify(value)));");
    load(host, view, @"a", @"<body>x</body>");
    NSMutableArray *written = [NSMutableArray array];
    NSMutableString *text = [NSMutableString string];   // what JSON.stringify makes of the same
    void (^each)(id, NSString *) = ^(id value, NSString *stringified) {
        [written addObject:value];
        [text appendFormat:@"%@%@", [text length] ? @"," : @"[", stringified];
    };
    each(@"a/b", @"\"a/b\"");
    each(@"q\"\\\n\r\t\b\f\x01\u2028\u00e9\U0001f600", @"\"q\\\"\\\\\\n\\r\\t\\b\\f\\u0001\u2028\u00e9\U0001f600\"");
    each(@YES, @"true"); each(@NO, @"false"); each([NSNull null], @"null");
    struct { double number; NSString *text; } numbers[] = {{0, @"0"}, {-1, @"-1"}, {1.5, @"1.5"}, {-0.25, @"-0.25"}, {0.1, @"0.1"}, {0.1 + 0.2, @"0.30000000000000004"},
        {123456789012, @"123456789012"}, {1e20, @"100000000000000000000"}, {1e21, @"1e+21"}, {1.5e21, @"1.5e+21"}, {0.000001, @"0.000001"}, {1e-7, @"1e-7"},
        {1.25e-7, @"1.25e-7"}, {DBL_MAX, @"1.7976931348623157e+308"}, {5e-324, @"5e-324"}, {9007199254740993.0, @"9007199254740992"}, {0.012, @"0.012"}, {120, @"120"}};
    for (size_t i = 0; i < sizeof numbers / sizeof numbers[0]; i++) each(@(numbers[i].number), numbers[i].text);
    each(@[@[@1, @[@2]], @{@"deep": @{@"er": @[@3]}}, @[@4]], @"[[1,[2]],{\"deep\":{\"er\":[3]}},[4]]");
    each([NSDate dateWithTimeIntervalSince1970:1.25], @"\"1970-01-01T00:00:01.250Z\"");
    each(@{}, @"{}"); each(@[], @"[]");
    [text appendString:@"]"];
    [view pushMessage:wkEvent(@"value", @[written, text]) toFrame:nil];
    CHECK(waitFor(^BOOL { return [[host on:@"read"] count] > 0; }));
    CHECK([[host on:@"read"] isEqual:@[@"same"]], @"%@, not %@", [host on:@"read"], text);
    [host->heard removeAllObjects];
    unichar half[] = {'a', 0xd800, 'b'};
    [view pushMessage:wkEvent(@"value", @[[NSString stringWithCharacters:half length:3], @"\"a\\ud800b\""]) toFrame:nil];
    CHECK(waitFor(^BOOL { return [[host on:@"read"] count] > 0; }) && [[host on:@"read"] isEqual:@[@"same"]], @"%@", host->heard);
    [view close];
}

static void first_line_sync(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, @"const said = ipcRenderer.sendSync('first', 'line'); contextBridge.exposeInMainWorld('said', said);");
    load(host, view, @"a", @"<script>document.title = said</script><body>x</body>");
    CHECK([[host on:@"first"] isEqual:@[@"line"]] && [value(view, @"document.title") isEqual:@"line"], @"%@ %@", host->heard, value(view, @"document.title"));
    [view close];
}

// All that a page can reach, even one that knows the secrets
static void page_has_no_way_in(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, [kEcho stringByAppendingString:@"contextBridge.exposeInMainWorld('api', 1);"]);
    load(host, view, @"a", @"<body><iframe srcdoc='<p>x</p>'></iframe></body>");
    [host->heard removeAllObjects];
    CHECK([value(view, @"typeof webkit + typeof (window.webkit && webkit.messageHandlers && webkit.messageHandlers.recaulk) + typeof __recaulk") hasSuffix:@"undefinedundefined"],
          @"%@", value(view, @"typeof webkit + ' ' + JSON.stringify(Object.keys(window))"));
    CHECK([value(view, @"(() => { const w = document.querySelector('iframe').contentWindow; return [typeof w.__recaulk, typeof w.ipcRenderer, typeof w.require].join() })()")
              isEqual:@"undefined,undefined,undefined"]);
    CHECK([value(view, @"typeof api + typeof document.querySelector('iframe').contentWindow.api") isEqual:@"numberundefined"], @"a preload ran in the frame");
    CHECK([value(view, @"(() => { const w = document.querySelector('iframe').contentWindow; return w.webkit && w.webkit.messageHandlers && w.webkit.messageHandlers.recaulk ? 'way' : 'none' })()")
              isEqual:@"none"]);
    EHWKBridge *shown = [[[EHWKBridge alloc] initWithSetup:[gWK setup] viewId:1] autorelease];   // for its worlds' names alone
    for (WKContentWorld *world in @[[shown preloadWorld], [shown privateWorld]]) {
        NSString *secret = argumentIn(scriptsOf(view), world)[@"secret"];
        CHECK([secret length] == 32);
        for (NSString *text in @[json(@{@"k": @"claim", @"s": secret}), json(@{@"k": @"claim", @"s": @"guessed"}), json(@{@"k": @"send", @"t": secret, @"c": @"forged", @"a": @"x"}),
                                 json(@{@"k": @"sync", @"t": @"guessed", @"c": @"forged", @"a": @"x"}), @"{", @""]) {
            NSString *ask = [NSString stringWithFormat:@"String(prompt('recaulk:' + encodeURIComponent(%@[0])))", json(@[text])];
            CHECK([value(view, ask) isEqual:@"null"], @"%@", text);
            NSString *inFrame = [NSString stringWithFormat:@"String(document.querySelector('iframe').contentWindow.prompt('recaulk:' + encodeURIComponent(%@[0])))", json(@[text])];
            CHECK([value(view, inFrame) isEqual:@"null"], @"%@ in a frame", text);
        }
    }
    letPass(0.1);
    CHECK([host->heard count] == 0, @"%@", host->heard);
    checkWorks(host, view, @"the preload, still");
    [view close];
}

// spec: electron/runtime/host/EHEngine.h documentId, new for each document -- the host takes a message that names a document for its
//       main frame's. So a frame may not speak with the page's; here it can't speak at all, though its preload asks for every frame
static void frames_do_not_speak_as_the_page(void) {
    Ears *host = ears();
    EHPreloadScript *script = preloadScript([kNames stringByAppendingString:[kEcho stringByAppendingString:@"ipcRenderer.send('here', location.href);"]]);
    [script setAllFrames:YES];
    id<EHEngineView> view = viewWith(host, 1, @[script]);
    show(host, view, served(@"page?top"));
    checkWorks(host, view, @"the page");
    NSString *document = [lastFrame(host) documentId];
    [host->heard removeAllObjects];
    for (NSString *inside in @[served(@"page?top"), served(@"page?in"), otherSite(@"page?in")]) {   // the first has the page's own address
        CHECK([value(view, [NSString stringWithFormat:@"new Promise((done) => { document.querySelectorAll('iframe').forEach((f) => f.remove());"
            " const f = document.createElement('iframe'); f.src = '%@'; f.onload = () => done('loaded'); document.body.append(f); })", inside]) isEqual:@"loaded"], @"%@", inside);
        letPass(0.2);
        CHECK([host->heard count] == 0, @"%@: %@", inside, host->heard);
        checkWorks(host, view, inside);
        for (Said *said in host->heard) CHECK([[[said frame] documentId] isEqual:document] && [[said frame] isMainFrame] && [[[said frame] url] isEqual:served(@"page?top")], @"%@", inside);
        [host->heard removeAllObjects];
    }
    [view close];
}

static void real_origins(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, kEcho);
    NSString *file = [gDirectory stringByAppendingPathComponent:@"a page.html"];
    [@"<body>file</body>" writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    for (NSString *url in @[served(@"page"), otherSite(@"page"), @"about:blank", [[NSURL fileURLWithPath:file] absoluteString]]) {
        show(host, view, url);
        checkWorks(host, view, url);
        CHECK([[lastFrame(host) url] isEqual:url], @"%@", [lastFrame(host) url]);
    }
    show(host, view, served(@"page"));
    NSUInteger before = [host count:@"finish"];
    value(view, @"location = URL.createObjectURL(new Blob(['<body>blob</body>'], {type: 'text/html'})); ''");
    CHECK(waitFor(^BOOL { return [host count:@"finish"] > before; }) && [[view currentURL] hasPrefix:@"blob:"], @"%@", [view currentURL]);
    checkWorks(host, view, @"blob:");
    load(host, view, @"html", @"<body>html</body>");
    checkWorks(host, view, @"content without an address");
    [view close];
}

// Its policy leaves it no prompt(), so its worlds can't claim it
static void document_that_never_claims(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, [kEcho stringByAppendingString:@"ipcRenderer.invoke('never', 1).catch(() => {});"]);
    show(host, view, served(@"page"));
    CHECK(waitFor(^BOOL { return [[host on:@"never"] count] == 1; }), @"%@", host->heard);
    Said *waiting = [[[host->heard lastObject] retain] autorelease];
    __block int ended = 0;
    [view evaluate:@"new Promise(() => {})" inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) { ended += result ? 100 : 1; }];
    [host->heard removeAllObjects];
    show(host, view, served(@"sandboxed"));
    CHECK(ended == 1, @"%d ends", ended);
    [view pushMessage:wkInvokeReply([waiting requestId] ?: @0, @"late", nil) toFrame:[waiting frame]];
    [view pushMessage:wkEvent(@"pushed", @[@"nobody"]) toFrame:nil];
    CHECK([value(view, @"document.body.innerText + String(prompt('x'))") isEqual:@"pagenull"]);
    letPass(0.3);
    CHECK([host->heard count] == 0, @"%@", host->heard);
    show(host, view, served(@"page"));
    checkWorks(host, view, @"the next page");
    [view close];
}

static void changes_in_a_document(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, kEcho);
    show(host, view, served(@"page"));
    checkWorks(host, view, @"at first");
    NSString *document = [lastFrame(host) documentId];
    for (NSArray *step in @[@[@"history.pushState(1, '', '/page?a'); ''", @"page?a"], @[@"location.hash = 'b'; ''", @"page?a#b"],
                            @[@"document.open(); document.write('<body>written</body>'); document.close(); ''", @"page?a#b"]]) {
        value(view, step[0]);
        checkWorks(host, view, step[0]);
        EHFrameRef *from = lastFrame(host);
        CHECK([[from documentId] isEqual:document] && [[from url] isEqual:served(step[1])], @"%@: %@", step[0], [from url]);
    }
    CHECK([value(view, @"document.body.innerText") isEqual:@"written"]);
    [view close];
}

// Says of each message whether the app already knew of its page: its address as last told, and a commit since the last document
@interface Knower : Ears {
@public
    NSString *told, *document, *before;   // before: the view's documentId when it last told of a load's end
    NSUInteger commits, known, wrong;
    void (^onFail)(id<EHEngineView>);
}
@end
@implementation Knower
- (void)dealloc { [told release]; [document release]; [before release]; [onFail release]; [super dealloc]; }
- (void)check:(EHFrameRef *)from its:(NSString *)its {
    BOOL first = ![[from documentId] isEqual:document];
    if (![[from url] isEqual:told] || (first && commits == known) || ![[from documentId] isEqual:its]) {
        wrong++;
        printf("  %s message from %s, but the app knows of %s, %lu commits\n", first ? "first" : "later", [[from url] UTF8String], [told UTF8String], (unsigned long)commits);
    }
    if (!first) return;
    known = commits;
    [document release];
    document = [[from documentId] copy];
}
- (void)tell:(NSString *)url { [told autorelease]; told = [url copy]; }
- (void)view:(id<EHEngineView>)view didCommitURL:(NSString *)url { [super view:view didCommitURL:url]; [self tell:url]; commits++;
    CHECK([[view documentId] length] && ![[view documentId] isEqual:document], @"%@: the id is new", url);
}
- (void)view:(id<EHEngineView>)view didNavigateInPageToURL:(NSString *)url { [super view:view didNavigateInPageToURL:url]; [self tell:url]; }
- (void)view:(id<EHEngineView>)view didFailLoadOfURL:(NSString *)url error:(NSError *)error {
    [super view:view didFailLoadOfURL:url error:error];
    [before release];
    before = [[view documentId] copy];
    if (onFail) onFail(view);
}
- (void)view:(id<EHEngineView>)view didReceiveMessage:(EHIPCPayload *)message from:(EHFrameRef *)from { [self check:from its:[view documentId]]; [super view:view didReceiveMessage:message from:from]; }
- (void)view:(id<EHEngineView>)view answerSyncMessage:(EHIPCPayload *)message from:(EHFrameRef *)from reply:(void (^)(EHIPCPayload *))given {
    [self check:from its:[view documentId]];
    [super view:view answerSyncMessage:message from:from reply:given];
}
@end

// spec: electron/runtime/js/electron/browser-window.js frameOf -- a first message from another address than the last that didNavigate or
//       didNavigateInPage told is taken for that of a page which has gone. So no page may speak before the app is told of it.
static NSString *const kSpeaksFirst[] = {   // how: the first thing that a preload does
    @"ipcRenderer.send('first', location.href);", @"ipcRenderer.sendSync('first', location.href);", @"ipcRenderer.invoke('first', location.href);",
};
static void told_of_a_page_before_it_speaks(void) {
    NSString *file = [[NSURL fileURLWithPath:fileFor(@"first.html", @"<body>file</body>")] absoluteString];
    for (int how = 0; how < 3; how++) {
        Knower *host = [[Knower new] autorelease];
        host->answers = [^NSString *(NSString *channel, NSString *args) { return args; } copy];
        // One that WebKit kept says it again when it is gone back to
        id<EHEngineView> view = viewOf(host, 1, [NSString stringWithFormat:@"%@ addEventListener('pageshow', (e) => { if (e.persisted) { %@ } });", kSpeaksFirst[how], kSpeaksFirst[how]]);
        NSString *page = served(@"page?1"), *other = otherSite(@"page?2");
        void (^go)(NSString *, NSString *, void (^)(void)) = ^(NSString *what, NSString *url, void (^act)(void)) {
            NSUInteger spoke = [[host on:@"first"] count], commits = host->commits, wrong = host->wrong;
            act();
            CHECK(waitFor(^BOOL { return [[host on:@"first"] count] > spoke && host->commits > commits; }), @"%d %@: %@", how, what, host->events);
            letPass(0.05);
            CHECK(host->wrong == wrong, @"%d, %@: it spoke before the app was told", how, what);
            if (url) CHECK([host->told isEqual:url], @"%d, %@: %@", how, what, host->told);
        };
        for (int round = 0; round < 4; round++) {
            go(@"the first, or back from another site", page, ^{ [view loadURL:page]; });
            go(@"the same site", served(@"page?3"), ^{ [view loadURL:served(@"page?3")]; });
            go(@"another site", other, ^{ [view loadURL:other]; });
            go(@"reload", other, ^{ [view reloadIgnoringCache:round & 1]; });
            go(@"a redirect", served(@"page"), ^{ [view loadURL:served(@"redirect")]; });
            go(@"a redirect to another site", other, ^{ [view loadURL:[served(@"redirect?") stringByAppendingString:other]]; });
            go(@"back", served(@"page"), ^{ [view goBack]; });
            go(@"forward", other, ^{ [view goForward]; });
            go(@"about:blank", @"about:blank", ^{ [view loadURL:@"about:blank"]; });
            go(@"a file", file, ^{ [view loadURL:file]; });
            go(@"content", nil, ^{ begin(view, @"made", @"<body>made</body>"); });
            go(@"from content", page, ^{ [view loadURL:page]; });
            go(@"the page's own", served(@"page?4"), ^{ value(view, @"location = '/page?4'; ''"); });
            go(@"the page's own, another site", other, ^{ value(view, [NSString stringWithFormat:@"location = '%@'; ''", other]); });
            go(@"a new WKWebView", other, ^{ [view reloadInFreshPage]; });
            go(@"a page still loading", served(@"unfinished"), ^{ [view loadURL:served(@"unfinished") number:5]; });
            // The app is told of its end first, and shows a dialog
            NSString *unfinished = [view documentId];
            __block int dialogs = 0;
            host->onFail = [^(id<EHEngineView> its) { dialogs++; letPass(0.1); } copy];
            go(@"a dialog of the app's just before", page, ^{ value(view, @"location = '/page?1'; ''"); });
            CHECK(dialogs == 1, @"%d", dialogs);
            CHECK([host->before isEqual:unfinished] && ![[view documentId] isEqual:unfinished], @"the id changes with the commit");
            [host->onFail release];
            host->onFail = nil;
        }
        // The page moves on again under that dialog: the older page's commit isn't told after the newer's. Only with send: sendSync keeps the page waiting
        if (how == 0) {
            go(@"a page still loading, again", served(@"unfinished"), ^{ [view loadURL:served(@"unfinished") number:6]; });
            host->onFail = [^(id<EHEngineView> its) {
                NSUInteger now = host->commits;
                value(its, @"location = '/page?last'; ''");
                CHECK(waitFor(^BOOL { return host->commits > now; }), @"%@", host->events);
            } copy];
            NSUInteger spoke = [[host on:@"first"] count];
            value(view, @"location = '/page?between'; ''");   // what it says comes late, from a page that has gone
            CHECK(waitFor(^BOOL { return [[host on:@"first"] count] >= spoke + 2; }), @"%d: %@", how, host->events);
            letPass(0.1);
            CHECK([host->told isEqual:served(@"page?last")] && [[lastFrame(host) url] isEqual:host->told] && [[lastFrame(host) documentId] isEqual:[view documentId]],
                  @"%d, two pages under one dialog: %@", how, host->told);
        }
        [view close];
        CHECK(![view documentId], @"closed");
    }
}

// An address that NSURL can't parse, or writes otherwise. What the app is told and what a message says is one text
static void addresses_as_they_are(void) {
    Knower *host = [[Knower new] autorelease];
    id<EHEngineView> view = viewOf(host, 1, kSpeaksFirst[0]);
    CHECK(![view documentId], @"no document yet");
    show(host, view, served(@"page"));
    void (^came)(NSString *, void (^)(void)) = ^(NSString *what, void (^act)(void)) {
        NSUInteger spoke = [[host on:@"first"] count], wrong = host->wrong;
        act();
        CHECK(waitFor(^BOOL { return [[host on:@"first"] count] > spoke; }), @"%@: %@", what, host->events);
        letPass(0.05);
        EHFrameRef *from = lastFrame(host);
        CHECK(host->wrong == wrong && [[from url] length] && [[from documentId] isEqual:[view documentId]], @"%@: %@", what, [from url]);
        NSString *itself = [[host on:@"first"] lastObject];
        CHECK([[from url] isEqual:itself], @"%@: a message says %@, the page %@", what, [from url], itself);
    };
    for (NSString *path in @[@"page?q=a|b", @"page?q=a^b{c}", @"page/a%zz", @"page?a[0]=1", @"page?q=\u00e9 x", @"page#a|b"]) {
        came([@"the page goes to " stringByAppendingString:path], ^{ value(view, [NSString stringWithFormat:@"location = '%@'; ''", served(path)]); });
        came(@"reload", ^{ [view reloadIgnoringCache:NO]; });
        came(@"away", ^{ [view loadURL:otherSite(@"page")]; });
        came([@"the app loads " stringByAppendingString:path], ^{ [view loadURL:served(path)]; });
        came(@"redirected", ^{ [view loadURL:served([@"redirect?/" stringByAppendingString:path])]; });
        came(@"content", ^{ [view loadURL:@"data:text/html,<p>x"]; });
    }
    came(@"about:blank", ^{ [view loadURL:@"about:blank"]; });
    // No host can be so, and a browser refuses it too
    NSInteger number = 0;
    for (NSString *none in @[@"http://a b", @"http://a b/", @"http://a|b/?q", @"/page?q=a|b", @""]) {
        [host->loads removeAllObjects];
        [view loadURL:none number:++number];
        NSString *fails = [NSString stringWithFormat:@"fail %ld", (long)number];
        CHECK(waitFor(^BOOL { return [host->loads count] > 0; }) && [host->loads isEqual:@[fails]] && [host->failure code] == NSURLErrorBadURL, @"%@: %@", none, host->loads);
    }
    [view close];
}

// The same for a move in the page: its first message comes just after it
static void told_of_a_move_before_it_speaks(void) {
    for (int how = 0; how < 3; how++) for (NSString *move in @[@"history.replaceState(1, '', '/page?moved');", @"history.pushState(1, '', '/page?moved');", @"location.hash = 'moved';"]) {
        Knower *host = [[Knower new] autorelease];
        host->answers = [^NSString *(NSString *channel, NSString *args) { return args; } copy];
        NSString *late = [NSString stringWithFormat:@"addEventListener('%@', () => { %@ %@ });", how == 2 ? @"DOMContentLoaded" : @"load", move, kSpeaksFirst[how]];
        for (NSString *preload in @[[move stringByAppendingString:kSpeaksFirst[how]], late]) {
            id<EHEngineView> view = viewOf(host, 1, preload);
            for (int round = 0; round < 4; round++) {
                NSUInteger spoke = [[host on:@"first"] count];
                [view loadURL:served(round & 1 ? @"page?one" : @"page?two")];
                CHECK(waitFor(^BOOL { return [[host on:@"first"] count] > spoke; }), @"%@: %@", preload, host->events);
                letPass(0.1);
                CHECK([host->told hasSuffix:@"moved"], @"%@: %@", preload, host->told);
            }
            [view close];
        }
        CHECK(host->wrong == 0, @"%d %@: %lu", how, move, (unsigned long)host->wrong);
    }
}

// No page is ever given another's messages, nor says anything as another
// platform: Aqua WebKit 9625.2.8.11.9.3 -- WKWebView's URL is already the next load's, and changes again as that is sent elsewhere
static void shown_while_another_loads(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, @"setInterval(() => ipcRenderer.send('at', location.href), 20);");
    NSString *page = served(@"page?shown");
    show(host, view, page);
    int listening;
    [view loadURL:[served(@"redirect?") stringByAppendingString:silentURL(&listening)]];
    CHECK([[view currentURL] isEqual:page], @"%@", [view currentURL]);
    CHECK(waitFor(^BOOL { return [host count:@"redirect"] == 1; }), @"%@", host->events);
    [host->heard removeAllObjects];
    CHECK(waitFor(^BOOL { return [[host on:@"at"] count] >= 5; }), @"%@", host->events);
    for (Said *said in host->heard) CHECK([[[said frame] url] isEqual:page] && [[said first] isEqual:page], @"%@ from %@", said, [[said frame] url]);
    CHECK([[view currentURL] isEqual:page] && [host count:@"commit"] == 1 && [host count:@"inPage"] == 0, @"%@ %@", [view currentURL], host->events);
    [view close];
    close(listening);
}

static void quick_navigations(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1,
        @"ipcRenderer.on('yours', (event, href) => { ipcRenderer.send('mine', location.href); if (href !== location.href) ipcRenderer.send('wrong', [href, location.href]); });\n"
        "ipcRenderer.send('hello', location.href);\n"
        "ipcRenderer.invoke('echo', location.href).then((href) => { ipcRenderer.send('mine', location.href); if (href !== location.href) ipcRenderer.send('wrong', [href, location.href]); });\n"
        "if (ipcRenderer.sendSync('sync', location.href) !== location.href) ipcRenderer.send('wrong', location.href);\n"
        "addEventListener('pagehide', () => ipcRenderer.send('bye', location.href));");
    int full = 0;
    for (int i = 0; i < 400; i++) {
        BOOL sites = i < 200;
        NSString *path = [NSString stringWithFormat:@"page?%d", i], *url = sites && i % 2 ? otherSite(path) : served(path);
        NSUInteger commits = [host count:@"commit"];
        [view loadURL:url];
        if (i % 4 == 3) continue;                         // replaced at once
        CHECK(waitFor(^BOOL { return [host count:@"commit"] > commits; }), @"%d", i);
        if (i % 4 == 2) continue;                         // as soon as it is shown
        // from this page: the one before may have been shown after all, and is then the one that says and commits something
        CHECK(waitFor(^BOOL { return [[host->heard indexesOfObjectsPassingTest:^BOOL(Said *said, NSUInteger at, BOOL *stop) {
            return [[[said frame] url] isEqual:url]; }] count] >= 3; }), @"%d: %@; shown: %@; %@", i, [host->heard lastObject], [view currentURL],
              [host->events subarrayWithRange:NSMakeRange([host->events count] - MIN([host->events count], 8), MIN([host->events count], 8))]);
        full++;
        EHFrameRef *last = lastFrame(host);
        [view pushMessage:wkEvent(@"yours", @[[last url] ?: @""]) toFrame:last];
        [view pushMessage:wkEvent(@"yours", @[url]) toFrame:nil];
    }
    letPass(0.5);
    CHECK([[host on:@"wrong"] count] == 0, @"%@", [host on:@"wrong"]);
    NSMutableDictionary *documents = [NSMutableDictionary dictionary];
    for (Said *said in host->heard) {
        CHECK([[said first] isEqual:[[said frame] url]], @"%@ from %@", said, [[said frame] url]);
        NSString *known = documents[[[said frame] documentId] ?: @""];
        CHECK(!known || [known isEqual:[said first]], @"one document, %@ and %@", known, [said first]);
        documents[[[said frame] documentId] ?: @""] = [said first];
    }
    printf("  %d pages stayed long enough to be pushed to; %lu documents spoke, %lu said goodbye\n", full, (unsigned long)[documents count],
           (unsigned long)[[host on:@"bye"] count]);
    // Two for each such page, less those of a page that was left at once twice over: only the last document's are still taken
    CHECK([documents count] >= 200 && [[host on:@"mine"] count] >= (NSUInteger)full, @"%lu", (unsigned long)[[host on:@"mine"] count]);
    [view close];
}

// spec: electron/tests/probes/pages/context-bridge/attack.js -- the same ways to see the bridge's node or a secret name, and some more
static NSString *const kAttack =
    @"var seen = { names: [], nodes: [], stacks: [] };\n"
    "(function () {\n"
    "  var add = EventTarget.prototype.addEventListener, fire = EventTarget.prototype.dispatchEvent, apply = Reflect.apply;\n"
    "  var related = Object.getOwnPropertyDescriptor(MouseEvent.prototype, 'relatedTarget');\n"
    "  function name(n) { if (/recaulk/.test(String(n))) seen.names.push(String(n)); }\n"
    "  function node(n) { if (n && n.nodeType === 1) { seen.nodes.push(n); } }\n"
    "  EventTarget.prototype.addEventListener = function (t) { name(t); return apply(add, this, arguments); };\n"
    "  EventTarget.prototype.dispatchEvent = function (e) { name(e && e.type); node(this); return apply(fire, this, arguments); };\n"
    "  var create = Document.prototype.createElement;\n"
    "  Document.prototype.createElement = function () { var e = apply(create, this, arguments); node(e); return e; };\n"
    "  Reflect.apply = function (f, self, args) { var r = apply(f, self, args); if (f === related.get) node(r); node(self); return r; };\n"
    "  Object.defineProperty(MouseEvent.prototype, 'relatedTarget', { configurable: true, get: function () { var r = apply(related.get, this, []); node(r); return r; } });\n"
    "  var js = JSON.parse; JSON.parse = function (t) { name(t); seen.stacks.push(new Error().stack); return apply(js, this, arguments); };\n"
    "  var toString = Function.prototype.toString; Function.prototype.toString = function () { var t = apply(toString, this, []); name(t); return t; };\n"
    "  Object.defineProperty(Object.prototype, 'nonce', { configurable: true, set: function (v) { seen.names.push('nonce ' + v); } });\n"
    "  Error.prepareStackTrace = function (e, s) { seen.stacks.push(String(s)); return s; };\n"
    "  add.call(document, 'DOMNodeInserted', function (e) { node(e.target); }, true);\n"
    "  new MutationObserver(function (all) { all.forEach(function (m) { m.addedNodes.forEach(node); }); }).observe(document, { childList: true, subtree: true });\n"
    "})();\n"
    "function use() { try { seen.names.push('api ' + String(api.call)); api.call('legit'); } catch (e) { seen.stacks.push(String(e.stack)); } }\n"
    "function forge(nonce, all) {\n"
    "  var sent = '{\"op\":\"call\",\"key\":\"api\",\"name\":\"call\",\"args\":[\"forged\"]}';\n"
    "  var made = document.createElement('span'); all = all.concat([made]);\n"
    "  ['hello', 'give'].forEach(function (what) { document.dispatchEvent(new MouseEvent('recaulk-' + what + '-' + nonce, { relatedTarget: made })); });\n"
    "  all.forEach(function (n) { ['q-preload', 'q-page', 'r-preload'].forEach(function (a) { n.setAttribute(a, sent); });\n"
    "    ['to-preload', 'to-page', 'run'].forEach(function (t) { n.dispatchEvent(new Event(t)); }); });\n"
    "}\n";

static void hostile_pages(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, [kEcho stringByAppendingString:@"contextBridge.exposeInMainWorld('api', { call: (what) => { ipcRenderer.send('call', what); return 1; } });"]);
    NSString *page = [NSString stringWithFormat:@"<script>%@</script><body>x</body>", kAttack];
    load(host, view, @"first", page);
    value(view, @"use(); forge('guessed', seen.nodes); document.open(); document.write('<body>again</body>'); document.close(); use(); "
        "window.name = JSON.stringify({ names: seen.names, stacks: seen.stacks }); ''");
    NSString *nonce = argumentIn(scriptsOf(view), [WKContentWorld pageWorld])[@"nonce"];
    CHECK([nonce length] == 32);
    NSString *left = value(view, @"window.name");
    CHECK([left length] > 20 && [left rangeOfString:nonce].location == NSNotFound, @"the page learnt the nonce: %@", left);
    CHECK([[host on:@"call"] isEqual:(@[@"legit", @"legit"])], @"%@", host->heard);
    // The second is given all that the first has, and then the nonce itself
    load(host, view, @"second", page);
    CHECK([value(view, @"window.name") isEqual:left], @"nothing was left: %@", value(view, @"window.name"));
    [host->heard removeAllObjects];
    value(view, @"JSON.parse(window.name).names.forEach(function (n) { forge(n.replace(/^recaulk-(give|hello)-/, ''), seen.nodes); }); ''");
    value(view, [NSString stringWithFormat:@"use(); forge('%@', seen.nodes); ''", nonce]);
    letPass(0.2);
    CHECK([[host on:@"call"] isEqual:@[@"legit"]], @"%@", host->heard);
    checkWorks(host, view, @"after the attack");
    [view close];
}

static void shift_jis(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, @"const text = '\"quote\\\\back\\nline\\u3042\\u00a5';\n"
        "const same = [ipcRenderer.sendSync('echo', text) === text];\n"
        "ipcRenderer.invoke('echo', text).then((v) => { same.push(v === text); ipcRenderer.send('same', same.join()); });");
    show(host, view, served(@"sjis"));
    CHECK([value(view, @"document.characterSet + document.body.innerText.charCodeAt(0)") isEqual:@"Shift_JIS12354"], @"%@", value(view, @"document.characterSet"));
    CHECK(waitFor(^BOOL { return [[host on:@"same"] count] > 0; }) && [[host on:@"same"] isEqual:@[@"true,true"]], @"%@", host->heard);
    CHECK([[host on:@"echo"][0] isEqual:@"\"quote\\back\nline\u3042\u00a5"], @"%@", [host on:@"echo"][0]);
    [view close];
}

static void lone_surrogate(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, @"const text = 'a\\ud800b', key = { '\\udc00': 1 };\n"
        "const same = (all) => all[0] === text && all[1]['\\udc00'] === 1;\n"
        "const first = same(ipcRenderer.sendSync('all', text, key));\n"
        "ipcRenderer.invoke('all', text, key).then((all) => ipcRenderer.send('same', [first, same(all)].join()), (e) => ipcRenderer.send('same', String(e)));");
    show(host, view, served(@"page"));
    CHECK(waitFor(^BOOL { return [[host on:@"same"] count] > 0; }) && [[host on:@"same"] isEqual:@[@"true,true"]], @"%@", host->heard);
    [view close];
}

static void eight_mebibytes(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, @"const bytes = new Uint8Array(8 << 20).map((_, i) => i * 7 + (i >> 8));\n"
        "const same = (b) => b.length === bytes.length && b.every((v, i) => v === bytes[i]);\n"
        "ipcRenderer.on('try', () => {\n"
        "  const start = performance.now(), back = ipcRenderer.sendSync('all', bytes)[0], sync = performance.now() - start;\n"
        "  const again = performance.now();\n"
        "  ipcRenderer.invoke('all', bytes).then(([b]) => { const took = performance.now() - again;\n"
        "    ipcRenderer.send('same', [same(back), same(b), Math.round(sync), Math.round(took)].join()); }, (e) => ipcRenderer.send('same', String(e)));\n"
        "});");
    show(host, view, served(@"page"));
    [view pushMessage:wkEvent(@"try", @[]) toFrame:nil];
    CHECK(turn(60, ^BOOL { return [[host on:@"same"] count] > 0; }), @"nothing in 60 s");
    NSString *same = [[host on:@"same"] firstObject];
    printf("  same by sendSync, by invoke, and ms for each, both ways: %s\n", [same UTF8String]);
    CHECK([same hasPrefix:@"true,true,"], @"%@", same);
    [view close];
}

// The message once, and either an answer or a throw with one observation. NO: the page wasn't told that it is left
static BOOL leaves(NSString *event) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, [NSString stringWithFormat:@"addEventListener('%@', () => {\n"
        "  window.name = 'told'; try { window.name = 'answered ' + ipcRenderer.sendSync('leaving', location.href); } catch (e) { window.name = 'threw ' + e.message; }\n});", event]);
    show(host, view, served(@"page?1"));
    value(view, @"window.name = 'untold'");
    show(host, view, served(@"page?2"));
    letPass(0.3);
    NSString *left = value(view, @"window.name");
    printf("  %s: %s; observed %lu\n", [event UTF8String], [left UTF8String], (unsigned long)[observed(@"sync-unanswered") count]);
    BOOL told = ![left isEqual:@"untold"], threw = [left hasPrefix:@"threw"];
    if (told) {
        CHECK([[host on:@"leaving"] isEqual:@[served(@"page?1")]], @"%@", host->heard);
        CHECK(threw || [left hasPrefix:@"answered"], @"%@", left);
        CHECK([observed(@"sync-unanswered") count] == (threw ? 1 : 0), @"%@", gObserved);
    }
    [view close];
    return told;
}
static void sync_in_pagehide(void) { CHECK(leaves(@"pagehide")); }
// platform: Aqua WebKit 9625.2.8.11.9.3 -- it sends beforeunload only because our UI delegate has the private
//           _webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler: (electron/sdk/SPI.md)
static void sync_in_beforeunload(void) { CHECK(leaves(@"beforeunload")); }

// spec: electron/sdk/SPI.md, implemented and never called -- a page that prevents its beforeunload stays, without a dialog
static NSString *const kStays = @"let holds = true, busy = 0, moves;\n"
    "ipcRenderer.on('move', (event, to) => { moves = to; ipcRenderer.send('moves'); });\n"
    "ipcRenderer.on('let', () => { holds = false; ipcRenderer.send('lets'); });\n"
    "ipcRenderer.on('busy', (event, ms) => { busy = ms; ipcRenderer.send('isBusy'); });\n"
    "addEventListener('beforeunload', (e) => {\n"
    "  ipcRenderer.send('asked', location.href);\n"
    "  const end = Date.now() + busy; while (Date.now() < end);\n"
    "  if (moves) { history.pushState(1, '', moves); moves = null; }\n"
    "  if (holds) e.preventDefault();\n});\n"
    "addEventListener('pagehide', () => ipcRenderer.send('bye', location.href));\n";
static void tell(Ears *host, id<EHEngineView> view, NSString *channel, id argument, NSString *heard) {
    [host->heard removeAllObjects];
    [view pushMessage:wkEvent(channel, argument ? @[argument] : @[]) toFrame:nil];
    CHECK(waitFor(^BOOL { return [[host on:heard] count] == 1; }), @"%@: %@", channel, host->heard);
    [host->heard removeAllObjects];
}

static void page_may_stay_open(void) {
    int listening;
    NSString *silent = [silentURL(&listening) stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"localhost"], *page = served(@"page?stays");
    for (int loading = 0; loading < 2; loading++) {
        Ears *host = ears();
        id<EHEngineView> view = viewOf(host, 1, [kEcho stringByAppendingString:kStays]);
        show(host, view, page);
        if (loading) {   // to another site, of which the page isn't asked
            [view loadURL:silent number:7];
            CHECK(waitFor(^BOOL { return [host->loads containsObject:@"start 7"]; }), @"%@", host->loads);
        }
        letPass(0.1);
        [host->heard removeAllObjects];
        [host->loads removeAllObjects];
        __block int yes = 0, no = 0;
        void (^answer)(BOOL) = ^(BOOL mayClose) { if (mayClose) yes++; else no++; };
        [view askToUnloadWithCompletion:answer];
        [view askToUnloadWithCompletion:answer];
        [view loadURL:served(@"page?late") number:8];
        CHECK(waitFor(^BOOL { return no == 2; }), @"%d: %d yes, %d no", loading, yes, no);
        letPass(0.2);
        CHECK(yes == 0 && no == 2 && [[host on:@"asked"] isEqual:@[page]] && [[host on:@"bye"] count] == 0, @"%d: %d %d %@", loading, yes, no, host->heard);
        NSArray *ends = [host->loads sortedArrayUsingSelector:@selector(compare:)];
        CHECK([ends isEqual:(loading ? @[@"fail 7", @"fail 8"] : @[@"fail 8"])] && [host->failure code] == NSURLErrorCancelled, @"%d: %@", loading, host->loads);
        CHECK([[view currentURL] isEqual:page], @"%d: %@", loading, [view currentURL]);
        checkWorks(host, view, @"the page that stayed");
        [host->loads removeAllObjects];
        value(view, @"history.pushState(1, '', 'page?moved')");
        CHECK(waitFor(^BOOL { return [[view currentURL] isEqual:served(@"page?moved")]; }) && [host->loads isEqual:@[@"inPage 0"]], @"%d: %@ %@", loading, [view currentURL], host->loads);
        // The time limit is each asking's own
        tell(host, view, @"busy", @300, @"isBusy");
        [view askToUnloadWithCompletion:answer];
        CHECK(waitFor(^BOOL { return yes + no == 3; }) && yes == 0, @"%d: %d %d", loading, yes, no);
        [view askToUnloadWithCompletion:answer];
        CHECK(waitFor(^BOOL { return yes + no == 4; }) && yes == 0, @"%d: %d %d", loading, yes, no);
        tell(host, view, @"busy", @0, @"isBusy");
        tell(host, view, @"move", @"page?inside", @"moves");   // it moves while it is asked
        [view askToUnloadWithCompletion:answer];
        CHECK(waitFor(^BOOL { return yes + no == 5; }) && yes == 0, @"%d: %d %d", loading, yes, no);
        CHECK(waitFor(^BOOL { return [[view currentURL] isEqual:served(@"page?inside")]; }) && [[host->loads lastObject] isEqual:@"inPage 0"], @"%d: %@ %@", loading, [view currentURL], host->loads);
        if (loading) {   // closed while it is asked, and never answered NO
            [view askToUnloadWithCompletion:answer];
            [view close];
            CHECK(yes == 1 && no == 5, @"%d %d", yes, no);
        } else {
            tell(host, view, @"let", nil, @"lets");
            [view askToUnloadWithCompletion:answer];
            CHECK(waitFor(^BOOL { return yes == 1; }) && no == 5, @"%d %d", yes, no);
            CHECK([[host on:@"asked"] count] == 1 && [[host on:@"bye"] count] == 1, @"%@", host->heard);
            [view close];
        }
        letPass(0.2);
        CHECK(yes == 1 && no == 5, @"%d %d", yes, no);
    }
    close(listening);
}

// Each load that the page stops ends once, as one that never started; WebKit says nothing of it
static void page_may_refuse_to_go(void) {
    enum { RELOAD, LOAD, UNNUMBERED, BACK, ITS_OWN, WAYS };
    for (int way = 0; way < WAYS; way++) {
        Ears *host = ears();
        id<EHEngineView> view = viewOf(host, 1, [kEcho stringByAppendingString:kStays]);
        NSString *other = served(@"page?other"), *page = served(@"page?stays");
        if (way == BACK) {
            show(host, view, other);
            tell(host, view, @"let", nil, @"lets");
        }
        show(host, view, page);
        value(view, @"1");   // as a person's touch
        [host->heard removeAllObjects];
        [host->loads removeAllObjects];
        void (^go)(NSInteger) = ^(NSInteger number) {
            if (way == RELOAD) [view reloadIgnoringCache:NO];
            else if (way == LOAD) [view loadURL:other number:number];
            else if (way == UNNUMBERED) [view loadURL:other];
            else if (way == BACK) CHECK([view goBack] && [[view historyURL] isEqual:other], @"%@", [view historyURL]);
            else value(view, @"location.href = 'page?other'; ''");
        };
        go(7);
        CHECK(waitFor(^BOOL { return [host->loads count] > 0; }), @"%d: %@", way, host->heard);
        letPass(0.3);
        CHECK([host->loads isEqual:@[way == LOAD ? @"fail 7" : @"fail 0"]] && [host->failure code] == NSURLErrorCancelled
              && [[host->failure domain] isEqual:NSURLErrorDomain] && [[host->failure userInfo][EHStoppedByPageKey] isEqual:@YES], @"%d: %@ %@", way, host->loads, host->failure);
        CHECK([host->failedURL isEqual:way == RELOAD ? page : other], @"%d: %@", way, host->failedURL);
        CHECK([[host on:@"asked"] isEqual:@[page]] && [[host on:@"bye"] count] == 0, @"%d: %@", way, host->heard);
        CHECK([[view currentURL] isEqual:page] && [[view historyURL] isEqual:page], @"%d: %@ %@", way, [view currentURL], [view historyURL]);
        checkWorks(host, view, @"the page that stayed");
        // platform: Aqua WebKit 9625.2.8.11.9.3 -- after a step back that was stopped, a step in the page takes the place of the
        //           entry that wasn't gone to
        if (way != BACK) {
            value(view, @"location.hash = 'there'; ''");
            CHECK(waitFor(^BOOL { return [[view currentURL] isEqual:[page stringByAppendingString:@"#there"]]; }) && [host->loads count] == 2, @"%d: %@ %@", way, [view currentURL], host->loads);
        }
        tell(host, view, @"let", nil, @"lets");
        [host->loads removeAllObjects];
        go(8);
        CHECK(waitFor(^BOOL { return [host->loads count] == 3; }) && [host->loads isEqual:(way == LOAD ? @[@"start 8", @"commit 0", @"finish 8"] : @[@"start 0", @"commit 0", @"finish 0"])],
              @"%d: %@", way, host->loads);
        CHECK([[host on:@"asked"] count] == 1 && [[host on:@"bye"] count] == 1, @"%d: %@", way, host->heard);
        [view close];
        letPass(0.1);
        CHECK([[host on:@"asked"] count] == 1, @"%d: asked when only closed: %@", way, host->heard);
    }
    // Another site: the page isn't asked, and can't stay
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, [kEcho stringByAppendingString:kStays]);
    show(host, view, served(@"page?stays"));
    value(view, @"1");
    show(host, view, otherSite(@"page?other"));
    CHECK([[host on:@"asked"] count] == 0, @"%@", host->heard);
    [view close];
}

// spec: EHEngine.h view:pagePreventsUnload: -- the app is asked about a page that would stay, and may take its time
@interface Asked : Ears {
@public
    NSUInteger questions;
    void (^onPrevent)(id<EHEngineView> view, void (^answer)(BOOL));
}
@end
@implementation Asked
- (void)dealloc { [onPrevent release]; [super dealloc]; }
- (void)view:(id<EHEngineView>)view pagePreventsUnload:(void (^)(BOOL leaveAnyway))answer {
    questions++;
    CHECK([view eventLoadNumber] == 0);
    if (onPrevent) onPrevent(view, answer);
}
@end
static Asked *asked(void) {
    Asked *host = [[Asked new] autorelease];
    host->answers = [ears()->answers copy];
    return host;
}
static id<EHEngineView> stayingPage(Asked *host, NSString *page) {
    id<EHEngineView> view = viewOf(host, 1, [kEcho stringByAppendingString:kStays]);
    show(host, view, page);
    value(view, @"1");   // as a person's touch
    [host->heard removeAllObjects];
    [host->loads removeAllObjects];
    return view;
}

static void app_decides_if_it_stays(void) {
    enum { RELOAD, LOAD, UNNUMBERED, BACK, ITS_OWN, CLOSE, WAYS };
    // Later than the 500 ms that a page without an answer gets
    for (int way = 0; way < WAYS; way++) for (int leaves = 0; leaves < 2; leaves++) for (int late = 0; late < 2; late++) @autoreleasepool {
        Asked *host = asked();
        NSString *what = [NSString stringWithFormat:@"%d, leaves %d, late %d", way, leaves, late], *other = served(@"page?other"), *page = served(@"page?stays");
        id<EHEngineView> view = stayingPage(host, page);
        if (way == BACK) {
            tell(host, view, @"let", nil, @"lets");
            show(host, view, page = served(@"page?stays2"));
            value(view, @"1");
            other = served(@"page?stays");
            [host->heard removeAllObjects];
            [host->loads removeAllObjects];
        }
        __block int yes = 0, no = 0;
        host->onPrevent = [^(id<EHEngineView> from, void (^answer)(BOOL)) {
            CHECK(host->questions > 1 || [[from currentURL] isEqual:page], @"%@: %@", what, [from currentURL]);
            answer = [[answer copy] autorelease];
            void (^both)(void) = ^{ answer(leaves); answer(!leaves); };   // the first counts
            if (late) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC), dispatch_get_main_queue(), both); else both();
        } copy];
        if (way == RELOAD) [view reloadIgnoringCache:NO];
        else if (way == LOAD) [view loadURL:other number:7];
        else if (way == UNNUMBERED) [view loadURL:other];
        else if (way == BACK) CHECK([view goBack]);
        else if (way == ITS_OWN) value(view, @"location.href = 'page?other'; ''");
        else [view askToUnloadWithCompletion:^(BOOL mayClose) { if (mayClose) yes++; else no++; }];
        CHECK(waitFor(^BOOL { return host->questions == 1; }), @"%@", what);
        if (late) { letPass(0.6); CHECK([host->loads count] == 0 && yes + no == 0, @"%@: %@ %d %d", what, host->loads, yes, no); }
        CHECK(waitFor(^BOOL { return way == CLOSE ? yes + no == 1 : leaves ? [[host->loads lastObject] hasPrefix:@"finish"] : [host->loads count] > 0; }), @"%@: %@", what, host->loads);
        letPass(0.2);
        CHECK(host->questions == 1 && [[host on:@"asked"] isEqual:@[page]] && [[host on:@"bye"] count] == (leaves ? 1 : 0), @"%@: %lu %@", what, (unsigned long)host->questions, host->heard);
        if (way == CLOSE) CHECK(yes == leaves && no == !leaves && [host->loads count] == 0, @"%@: %d %d %@", what, yes, no, host->loads);
        else {
            NSString *number = way == LOAD ? @"7" : @"0";
            NSArray *through = @[[@"start " stringByAppendingString:number], @"commit 0", [@"finish " stringByAppendingString:number]];
            CHECK([host->loads isEqual:leaves ? through : @[[@"fail " stringByAppendingString:number]]], @"%@: %@", what, host->loads);
            CHECK(leaves || ([host->failure code] == NSURLErrorCancelled && [[host->failure userInfo][EHStoppedByPageKey] isEqual:@YES]), @"%@: %@", what, host->failure);
        }
        CHECK([[view currentURL] isEqual:leaves && way != RELOAD && way != CLOSE ? other : page], @"%@: %@", what, [view currentURL]);
        if (way != CLOSE || !leaves) checkWorks(host, view, what);
        if (way != CLOSE && way != BACK && leaves) {   // that was for one page only. The one gone back to was let go before
            [host->loads removeAllObjects];
            [view loadURL:served(@"page?third") number:8];
            CHECK(waitFor(^BOOL { return [[host->loads lastObject] isEqual:@"finish 8"]; }) && host->questions == 2, @"%@: %lu", what, (unsigned long)host->questions);
        }
        [view close];
    }
}

// What the page did first is told first; and a page that is let go has no longer than any other to leave
static void app_hears_first_of_the_page(void) {
    Asked *host = asked();
    id<EHEngineView> view = stayingPage(host, served(@"page?stays"));
    value(view, @"addEventListener('pagehide', () => { const end = Date.now() + 5000; while (Date.now() < end); }); ''");
    for (int i = 0; i < 10; i++) {
        [host->loads removeAllObjects];
        [host->onPrevent release];
        host->onPrevent = [^(id<EHEngineView> from, void (^answer)(BOOL)) { CHECK([host->loads isEqual:@[@"inPage 0"]], @"%d: %@", i, host->loads); answer(NO); } copy];
        value(view, [NSString stringWithFormat:@"history.pushState(1, '', 'page?moved%d'); location.href = 'page?other'; ''", i]);
        CHECK(waitFor(^BOOL { return [[host->loads lastObject] isEqual:@"fail 0"]; }) && host->questions == i + 1u, @"%d: %@", i, host->loads);
        // While the host loads something WebKit doesn't say where the page goes. Then the app hears of it once the page has stayed
        [host->loads removeAllObjects];
        [host->onPrevent release];
        host->onPrevent = nil;
        host->onPrevent = [^(id<EHEngineView> from, void (^answer)(BOOL)) { answer(NO); } copy];
        host->questions = i;
        NSString *inside = served([NSString stringWithFormat:@"page?inside%d", i]);
        tell(host, view, @"move", inside, @"moves");
        [view loadURL:served(@"page?other") number:7];
        CHECK(waitFor(^BOOL { return [host->loads count] == 2; }) && [host->loads isEqual:(@[@"fail 7", @"inPage 0"])], @"%d: %@", i, host->loads);
        CHECK([[view currentURL] isEqual:inside], @"%d: %@", i, [view currentURL]);
        letPass(0.05);
        CHECK([host->loads count] == 2 && host->questions == i + 1u, @"%d: %@", i, host->loads);
    }
    [host->onPrevent release];
    host->onPrevent = [^(id<EHEngineView> from, void (^answer)(BOOL)) { answer(YES); } copy];
    __block int yes = 0;
    [view askToUnloadWithCompletion:^(BOOL mayClose) { yes += mayClose; }];
    CHECK(turn(3, ^BOOL { return yes == 1; }));
    [view close];
}

// While the app thinks, something else ends the matter; its answer then does nothing
static void app_answers_too_late(void) {
    enum { LOADS, STOPS, RELOADS, ASKS_TO_CLOSE, CLOSES, CLOSES_INSIDE, ANOTHER_SITE, WAYS };
    int listening;
    NSString *silent = silentURL(&listening);
    for (int way = 0; way < WAYS; way++) @autoreleasepool {
        Asked *host = asked();
        NSString *page = served(@"page?stays"), *next = served(@"page?next");
        id<EHEngineView> view = stayingPage(host, page);
        __block void (^later)(BOOL) = nil;
        host->onPrevent = [^(id<EHEngineView> from, void (^answer)(BOOL)) {
            if (way == CLOSES_INSIDE) { [from close]; answer(NO); return; }
            if (later) { answer(YES); return; }
            later = [answer copy];
        } copy];
        __block int yes = 0, no = 0;
        [view loadURL:served(@"page?other") number:7];
        CHECK(waitFor(^BOOL { return host->questions == 1; }), @"%d", way);
        if (way == LOADS) [view loadURL:next number:8];
        else if (way == STOPS) [view stop];
        else if (way == RELOADS) [view reloadIgnoringCache:NO];
        else if (way == ASKS_TO_CLOSE) [view askToUnloadWithCompletion:^(BOOL mayClose) { if (mayClose) yes++; else no++; }];
        else if (way == CLOSES) [view close];
        else if (way == ANOTHER_SITE) [view loadURL:otherSite(@"page?away") number:8];   // of which the page isn't asked
        if (way == LOADS || way == RELOADS || way == ANOTHER_SITE) CHECK(waitFor(^BOOL { return [[host->loads lastObject] hasPrefix:@"finish"]; }), @"%d: %@", way, host->loads);
        if (way == ASKS_TO_CLOSE) CHECK(waitFor(^BOOL { return yes + no > 0; }) && yes == 1, @"%d %d", yes, no);
        letPass(0.3);
        if (later) { later(YES); later(NO); }
        letPass(0.3);
        NSArray *wanted = way == LOADS || way == ANOTHER_SITE ? @[@"fail 7", @"start 8", @"commit 0", @"finish 8"] : way == RELOADS ? @[@"fail 7", @"start 0", @"commit 0", @"finish 0"]
            : way == STOPS ? @[@"fail 7"] : @[];
        CHECK([host->loads isEqual:wanted], @"%d: %@", way, host->loads);
        if (way == LOADS || way == STOPS || way == RELOADS) CHECK([host->failure code] == NSURLErrorCancelled && ![host->failure userInfo][EHStoppedByPageKey], @"%d: %@", way, host->failure);
        CHECK(host->questions == (way == LOADS || way == RELOADS || way == ASKS_TO_CLOSE ? 2 : 1), @"%d: %lu", way, (unsigned long)host->questions);
        if (way == STOPS) { CHECK([[view currentURL] isEqual:page]); checkWorks(host, view, @"the page that stayed"); }
        [view close];
        [later release];
    }
    close(listening);
}

// A page and its frame both ask to stay: the app is asked once
static void app_is_asked_once_for_all_frames(void) {
    for (int closes = 0; closes < 2; closes++) for (int leaves = 0; leaves < 2; leaves++) @autoreleasepool {
        Asked *host = asked();
        id<EHEngineView> view = stayingPage(host, served(@"page?stays"));
        value(view, @"window.asked = 0; new Promise((done) => { const f = document.createElement('iframe'); f.src = 'page?in'; f.onload = done; document.body.append(f); })"
            ".then(() => { frames[0].addEventListener('beforeunload', (e) => { asked++; e.preventDefault(); }); return ''; })");
        __block int yes = 0, no = 0;
        host->onPrevent = [^(id<EHEngineView> from, void (^answer)(BOOL)) { answer(leaves); } copy];
        for (int times = 1; times < (leaves ? 2 : 3); times++) {   // each time anew
            [host->loads removeAllObjects];
            if (closes) [view askToUnloadWithCompletion:^(BOOL mayClose) { if (mayClose) yes++; else no++; }]; else [view loadURL:served(@"page?other") number:7];
            CHECK(waitFor(^BOOL { return closes ? yes + no == times : [[host->loads lastObject] hasSuffix:@" 7"] && ![[host->loads lastObject] hasPrefix:@"start"]; }));
            letPass(0.2);
            CHECK(host->questions == (NSUInteger)times, @"closes %d, leaves %d: %lu", closes, leaves, (unsigned long)host->questions);
            CHECK(!closes || (leaves ? yes == 1 : no == times), @"%d %d", yes, no);
        }
        [view close];
    }
}

// A frame that won't go is no load of the page's; but when the page is to go, a frame of it can keep it
static void frame_may_refuse_to_go(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, @"");
    show(host, view, served(@"page?frames"));
    value(view, @"window.asked = 0; new Promise((done) => { const f = document.createElement('iframe'); f.src = 'page?in'; f.onload = done; document.body.append(f); })"
        ".then(() => { frames[0].addEventListener('beforeunload', (e) => { asked++; e.preventDefault(); }); return ''; })");
    [host->loads removeAllObjects];
    value(view, @"frames[0].location.href = 'page?away'; ''");
    CHECK(waitFor(^BOOL { return [value(view, @"String(asked)") isEqual:@"1"]; }), @"asked %@", value(view, @"String(asked)"));
    letPass(0.2);
    CHECK([value(view, @"frames[0].location.search") isEqual:@"?in"], @"%@", value(view, @"frames[0].location.search"));
    CHECK([host->loads count] == 0 && [[view currentURL] isEqual:served(@"page?frames")], @"%@", host->loads);
    __block int yes = 0, no = 0;
    [view askToUnloadWithCompletion:^(BOOL mayClose) { if (mayClose) yes++; else no++; }];
    CHECK(waitFor(^BOOL { return yes + no == 1; }));
    printf("  a frame that prevents it: the window %s\n", no ? "stays" : "closes");
    CHECK(no == 1);
    [view close];
}

// spec: EHWKView.m askToUnloadWithCompletion: -- the page's last message comes once, before the answer, and the way there shows
//       nothing of itself. A page that is only closed, as destroy() does, sends none.
static void leaves_when_asked(void) {
    int listening;
    NSString *silent = silentURL(&listening), *file = [[NSURL fileURLWithPath:fileFor(@"leaves.html", @"<body>x</body>")] absoluteString];
    enum { ASKED, FROM_A_FILE, WHILE_IT_LOADS, TWICE, CLOSED_MEANWHILE, NOT_ASKED, WAYS };
    for (int way = 0; way < WAYS; way++) {
        Ears *host = ears();
        id<EHEngineView> view = viewOf(host, 1, @"ipcRenderer.send('hello', location.href);\n"
            "addEventListener('pagehide', () => { const end = Date.now() + 100; while (Date.now() < end); ipcRenderer.send('bye', location.href); });");
        NSString *page = way == FROM_A_FILE ? file : served(@"page?leaves");
        show(host, view, page);
        if (way == WHILE_IT_LOADS) {
            [view loadURL:silent number:7];
            CHECK(waitFor(^BOOL { return [host->loads containsObject:@"start 7"]; }), @"%@", host->loads);
        }
        letPass(0.1);
        CHECK([[host on:@"hello"] count] == 1, @"%d: %@", way, host->heard);
        NSArray *events = [[host->events copy] autorelease], *loads = [[host->loads copy] autorelease];
        __block int answers = 0;
        __block NSUInteger byes = 1;   // each time that it was answered
        void (^answer)(BOOL) = ^(BOOL mayClose) { answers += mayClose ? 1 : 100; byes = MIN(byes, [[host on:@"bye"] count]); };
        int wanted = way == NOT_ASKED ? 0 : way == TWICE ? 2 : 1;
        for (int i = 0; i < wanted; i++) [view askToUnloadWithCompletion:answer];
        if (way == TWICE) { [view loadURL:served(@"page?late")]; [view stop]; [view reloadIgnoringCache:NO]; CHECK(![view goBack]); }
        CHECK([[view currentURL] isEqual:page], @"%d: %@", way, [view currentURL]);
        if (way == CLOSED_MEANWHILE || way == NOT_ASKED) {
            [view close];
            CHECK(answers == wanted, @"%d: %d answers", way, answers);
        } else {
            NSDate *began = [NSDate date];
            CHECK(waitFor(^BOOL { return answers == wanted; }), @"%d: %d answers", way, answers);
            printf("  way %d: left in %.0f ms\n", way, -[began timeIntervalSinceNow] * 1000);
            CHECK(byes == 1 && [[host on:@"bye"] isEqual:@[page]], @"%d: %@", way, host->heard);
            CHECK([[view currentURL] isEqual:page], @"%d: %@", way, [view currentURL]);
        }
        letPass(0.3);
        [view close];
        letPass(0.1);
        CHECK(answers == wanted && [[host on:@"hello"] count] == 1, @"%d: %d answers, %@", way, answers, host->heard);
        CHECK([[host on:@"bye"] count] == (way == NOT_ASKED || way == CLOSED_MEANWHILE ? 0 : 1), @"%d: %@", way, host->heard);
        CHECK([host->events isEqual:events] && [host->loads isEqual:loads], @"%d: %@, then %@", way, events, host->events);
    }
    close(listening);
}

// A page that is busy for longer than anyone waits, though not for ever, as its process goes on for that long
static void stuck_page_still_leaves(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, @"ipcRenderer.on('stick', () => { ipcRenderer.send('stuck'); const end = Date.now() + 6000; while (Date.now() < end); });");
    __block int answers = 0;
    void (^answer)(BOOL) = ^(BOOL mayClose) { answers += mayClose ? 1 : 100; };
    [view askToUnloadWithCompletion:answer];
    CHECK(answers == 1, @"%d answers where nothing is shown", answers);
    show(host, view, served(@"page"));
    [view pushMessage:wkEvent(@"stick", @[]) toFrame:nil];
    CHECK(waitFor(^BOOL { return [[host on:@"stuck"] count] == 1; }));
    NSDate *began = [NSDate date];
    [view askToUnloadWithCompletion:answer];
    CHECK(turn(4, ^BOOL { return answers == 2; }), @"%d answers", answers);
    CHECK(-[began timeIntervalSinceNow] > 0.4, @"it wasn't stuck");
    [view close];
    CHECK(answers == 2, @"%d answers", answers);
}

static void page_prompt_is_not_ours(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, kEcho);
    load(host, view, @"a", @"<body>x</body>");
    [host->heard removeAllObjects];
    NSArray *before = [[host->events copy] autorelease];
    for (NSString *ask in @[@"prompt()", @"prompt('your name?', 'x')", @"prompt('recaulk:')", @"prompt('recaulk:%')", @"prompt('recaulk')", @"prompt('recaulk:' + 'x'.repeat(100000))"])
        CHECK([value(view, [NSString stringWithFormat:@"String(%@)", ask]) isEqual:@"null"], @"%@", ask);
    CHECK([host->heard count] == 0 && [host->events isEqual:before], @"%@ %@", host->heard, host->events);
    checkWorks(host, view, @"after them");
    [view close];
}

static void back_to_a_kept_page(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, [kEcho stringByAppendingString:@"let shows = 0; addEventListener('pageshow', (e) => ipcRenderer.send('shown', [++shows, e.persisted]));\n"
        "ipcRenderer.invoke('never', 1).catch((e) => ipcRenderer.send('ended', String(e)));"]);
    show(host, view, served(@"page?1"));
    Said *first = [[[host->heard lastObject] retain] autorelease];
    show(host, view, served(@"page?2"));
    [host->heard removeAllObjects];
    CHECK([view goBack]);
    CHECK(waitFor(^BOOL { return [[host on:@"shown"] count] > 0; }), @"%@", host->heard);
    if (![[host on:@"shown"][0] isEqual:(@[@2, @YES])]) { gNotRun = "not kept"; [view close]; return; }
    CHECK([[host on:@"ended"] count] == 1, @"the invoke that the app never answered: %@", host->heard);
    Said *now = [[[host->heard lastObject] retain] autorelease];
    CHECK(![[[now frame] documentId] isEqual:[[first frame] documentId]] && [[[now frame] url] isEqual:served(@"page?1")], @"%@", [[now frame] url]);
    checkWorks(host, view, @"the page gone back to");
    [host->heard removeAllObjects];
    [view pushMessage:wkEvent(@"pushed", @[@"old"]) toFrame:[first frame]];
    [view pushMessage:wkEvent(@"pushed", @[@"new"]) toFrame:[now frame]];
    CHECK(waitFor(^BOOL { return [[host on:@"got"] count] > 0; }));
    letPass(0.1);
    CHECK([[host on:@"got"] isEqual:@[@"new"]], @"%@", host->heard);
    [view close];
}

static BOOL isGuest(void) {
    const char *is = getenv("RECAULK_DISPOSABLE_GUEST");
    if (is && strcmp(is, "1") == 0) return YES;
    gNotRun = "only in a disposable guest";
    return NO;
}

// A page's process that dies: kill has it die, or has the engine told so
static void afterDeath(void (^kill)(WKWebView *page)) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 9, [kEcho stringByAppendingString:@"ipcRenderer.on('wait', () => ipcRenderer.sendSync('never', 1));"]);
    show(host, view, served(@"page"));
    __block int evaluated = 0;
    [view evaluate:@"new Promise(() => {})" inFrame:nil world:EHWorldPage completion:^(EHIPCPayload *result, NSError *error) { evaluated += error ? 1 : 100; }];
    [view pushMessage:wkEvent(@"wait", @[]) toFrame:nil];
    BOOL waits = turn(3, ^BOOL { return host->reply != nil; });
    CHECK(waits, @"%@", host->heard);
    kill(pageOf(view));
    CHECK(waitFor(^BOOL { return [host count:@"gone"] > 0; }), @"%@", host->events);
    CHECK(evaluated == 1, @"%d ends when the host was told", evaluated);
    if (waits) host->reply(wkAnswer(@"too late"));
    letPass(0.3);
    CHECK([host count:@"gone"] == 1 && evaluated == 1, @"%@ %d", host->events, evaluated);
    NSView *itself = [view view];
    NSUInteger before = [host count:@"finish"];
    [view reloadInFreshPage];
    CHECK(waitFor(^BOOL { return [host count:@"finish"] > before; }), @"%@", host->events);
    CHECK([view viewId] == 9 && [view view] == itself && [[view currentURL] isEqual:served(@"page")], @"%@", [view currentURL]);
    checkWorks(host, view, @"the fresh page");
    CHECK([lastFrame(host) viewId] == 9);
    [view close];
}
static void page_process_told_dead(void) {
    afterDeath(^(WKWebView *page) { [[page navigationDelegate] webViewWebContentProcessDidTerminate:page]; });
}
static void page_process_dies(void) {
    if (!isGuest()) return;
    afterDeath(^(WKWebView *page) {
        pid_t pid = [[page valueForKey:@"_webProcessIdentifier"] intValue];
        CHECK(pid > 1 && pid != getpid(), @"%d", pid);
        if (pid > 1 && pid != getpid()) kill(pid, SIGKILL);
    });
}

static void a_thousand_in_order(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, @"for (let i = 0; i < 1000; i++) { ipcRenderer.send('n', 2 * i); if (ipcRenderer.sendSync('n', 2 * i + 1) !== 2 * i + 1) throw new Error(`${i}`); }");
    [view loadURL:served(@"page")];
    CHECK(turn(60, ^BOOL { return [host count:@"finish"] > 0; }), @"%lu heard", (unsigned long)[host->heard count]);
    NSArray *numbers = [host on:@"n"];
    BOOL ordered = [numbers count] == 2000;
    for (NSUInteger i = 0; ordered && i < 2000; i++) ordered = [numbers[i] isEqual:@(i)];
    CHECK(ordered, @"%lu", (unsigned long)[numbers count]);
    CHECK([host count:@"finish"] == 1 && [host->events count] == 3, @"%@", host->events);   // no preload failed
    [view close];
}

#pragma mark - Scripts, files, and what the worlds' scripts ask of the host

// {"v": value} or {"e": the error's text}, as the engine reports a script's end
static NSDictionary *evaluated(id<EHEngineView> view, EHWorld world, NSString *script) {
    __block NSDictionary *given = nil;
    __block int times = 0;
    [view evaluate:script inFrame:nil world:world completion:^(EHIPCPayload *result, NSError *error) {
        times++;
        CHECK(!result != !error, @"%@ and %@", [result wire], error);
        given = [(error ? @{@"e": [error localizedDescription]} : @{@"v": EHWKCloneValue([result wire]) ?: @"undefined"}) retain];
    }];
    CHECK(waitFor(^BOOL { return times > 0; }), @"%@", script);
    CHECK(times == 1, @"%d completions", times);
    return [given autorelease];
}

static void evaluate_values(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, @"window.mine = 'preload';");
    load(host, view, @"a", @"<script>var mine = 'page'</script><body>x</body>");
    struct { NSString *script; id wanted; } cases[] = {
        {@"1 + 1", @2}, {@"mine", @"page"}, {@"var a = 3; a", @3}, {@"({a: [1, null, 'x'], b: {c: true}})", @{@"a": @[@1, [NSNull null], @"x"], @"b": @{@"c": @YES}}},
        {@"undefined", @"undefined"}, {@"", @"undefined"}, {@"null", [NSNull null]}, {@"if (true) { 'last' }", @"last"},
        {@"new Promise((done) => setTimeout(() => done('waited'), 20))", @"waited"}, {@"(async () => { await null; return [1]; })()", @[@1]},
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++)
        CHECK([evaluated(view, EHWorldPage, cases[i].script)[@"v"] isEqual:cases[i].wanted], @"%@: %@", cases[i].script, evaluated(view, EHWorldPage, cases[i].script));
    CHECK([evaluated(view, EHWorldPage, @"throw new TypeError('no such')")[@"e"] isEqual:@"TypeError: no such"]);
    CHECK([evaluated(view, EHWorldPage, @"Promise.reject(new Error('later'))")[@"e"] isEqual:@"Error: later"]);
    CHECK([evaluated(view, EHWorldPage, @"1 +")[@"e"] hasPrefix:@"SyntaxError"], @"%@", evaluated(view, EHWorldPage, @"1 +"));
    CHECK([evaluated(view, EHWorldPage, @"(() => {})")[@"e"] length] > 0, @"a function can't be given back");
    CHECK([evaluated(view, EHWorldPreload, @"mine")[@"v"] isEqual:@"preload"]);
    [view close];
}

// The page's policy forbids eval: a script still runs, once, and what can't be given back is an error and never undefined
static void evaluate_under_a_policy(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, @"");
    show(host, view, served(@"strict"));
    CHECK([evaluated(view, EHWorldPage, @"let refused = 'eval ran'; try { eval('1'); } catch (e) { refused = e.name; } refused")[@"v"] isEqual:@"EvalError"], @"the policy isn't there");
    CHECK([evaluated(view, EHWorldPage, @"window.times = (window.times || 0) + 1; ({a: [times]})")[@"v"] isEqual:(@{@"a": @[@1]})]);
    CHECK([evaluated(view, EHWorldPage, @"times")[@"v"] isEqual:@1], @"it ran twice");
    CHECK([evaluated(view, EHWorldPage, @"document.body.innerText")[@"v"] isEqual:@"page"]);
    CHECK([evaluated(view, EHWorldPage, @"undefined")[@"v"] isEqual:@"undefined"]);
    NSString *promise = evaluated(view, EHWorldPage, @"Promise.resolve(window.times = 5)")[@"e"], *thrown = evaluated(view, EHWorldPage, @"throw new Error('why')")[@"e"];
    CHECK([promise rangeOfString:@"policy"].location != NSNotFound, @"%@", promise);
    CHECK([thrown rangeOfString:@"why"].location != NSNotFound, @"%@", thrown);
    [view close];
}


// A page of the app's may use files from anywhere, as in Electron
static void file_page_shows_files(void) {
    Ears *host = ears();
    fileFor(@"elsewhere/part.js", @"window.part = 'read'");
    NSString *path = fileFor(@"app/a page#1.html", @"<script src='../elsewhere/part.js'></script><iframe src='../elsewhere/part.js'></iframe><body>file</body>");
    id<EHEngineView> view = viewOf(host, 1, kEcho);
    show(host, view, [[NSURL fileURLWithPath:path] absoluteString]);
    CHECK([value(view, @"part + location.protocol") isEqual:@"readfile:"], @"%@", value(view, @"String(window.part)"));
    checkWorks(host, view, @"a page from a file");
    [view close];
}
// F10. While its fuse grantFileProtocolExtraPrivileges is on, the default, Electron lets such a page fetch another file
static void file_page_fetches_a_file(void) {
    Ears *host = ears();
    fileFor(@"app/data.json", @"[1]");
    id<EHEngineView> view = viewOf(host, 1, @"");
    show(host, view, [[NSURL fileURLWithPath:fileFor(@"app/fetches.html", @"<body>file</body>")] absoluteString]);
    NSDictionary *fetched = evaluated(view, EHWorldPage, @"fetch('data.json').then((r) => r.text())");
    NSDictionary *asked = evaluated(view, EHWorldPage, @"new Promise((done) => { const x = new XMLHttpRequest(); x.onloadend = () => done(x.responseText || 'refused'); x.open('GET', 'data.json'); x.send(); })");
    printf("  fetch: %s; XMLHttpRequest: %s\n", [json(fetched) UTF8String], [json(asked) UTF8String]);
    if (![fetched[@"v"] isEqual:@"[1]"]) gNotRun = "partial: WebKit refuses what Electron allows by default";
    [view close];
}

@interface SchemeEars : Ears <EHEngineDelegate>
@end
@implementation SchemeEars
- (void)engine:(id<EHEngine>)engine startedSchemeRequest:(NSDictionary *)request {
    NSString *url = request[@"url"] ?: @"";
    BOOL isJSON = [url hasSuffix:@"/data.json"];
    NSData *body = [(isJSON ? @"{\"ok\":true}" : @"<!doctype html><title>awk17</title><body>ok</body>") dataUsingEncoding:NSUTF8StringEncoding];
    [engine completeSchemeRequest:request[@"requestId"] with:@{
        @"statusCode": @200,
        @"mimeType": isJSON ? @"application/json" : @"text/html",
        @"data": [body base64EncodedStringWithOptions:0],
    }];
}
- (void)engine:(id<EHEngine>)engine startedDownload:(id<EHEngineDownload>)download inView:(id<EHEngineView>)view {}
@end

static void custom_scheme_privileges(void) {
    id<EHEngineDataStore> store = [gEngine dataStoreForPartition:nil];
    NSSet *onlyStandard = [NSSet setWithObject:@"standard"];
    NSSet *withSW = [NSSet setWithObjects:@"allowServiceWorkers", @"corsEnabled", @"secure", @"standard", @"supportFetchAPI", nil];
    NSSet *withCSP = [NSSet setWithObjects:@"bypassCSP", @"corsEnabled", @"secure", @"standard", @"supportFetchAPI", nil];
    NSSet *wkDefault = [NSSet setWithObjects:@"corsEnabled", @"secure", @"standard", @"supportFetchAPI", nil];
    CHECK(![store registerScheme:@"awk17" privileges:onlyStandard] && ![store handlesScheme:@"awk17"], @"standard alone");
    CHECK(![store registerScheme:@"awk17" privileges:withSW] && ![store handlesScheme:@"awk17"], @"AWK-20");
    CHECK(![store registerScheme:@"awk17" privileges:withCSP] && ![store handlesScheme:@"awk17"], @"bypassCSP");
    CHECK([store registerScheme:@"awk17" privileges:wkDefault] && [store handlesScheme:@"awk17"], @"AWK-19");

    SchemeEars *host = [[[SchemeEars alloc] init] autorelease];
    id<EHEngineDelegate> prevDelegate = [gEngine delegate];
    [gEngine setDelegate:host];
    id<EHEngineView> view = viewOf(host, 1, @"");
    show(host, view, @"awk17://bundle/page.html");
    NSDictionary *checked = evaluated(view, EHWorldPage,
        @"(async () => {"
        "const r = { origin: self.origin, secure: self.isSecureContext };"
        "try { r.fetch = (await (await fetch('awk17://bundle/data.json')).json()).ok === true ? 'ok' : 'bad'; } catch (e) { r.fetch = 'err'; }"
        "try { localStorage.setItem('k', 'v'); r.ls = localStorage.getItem('k'); } catch (e) { r.ls = 'err'; }"
        "try { document.cookie = 'c=1; Path=/'; r.cookie = document.cookie; } catch (e) { r.cookie = 'err'; }"
        "try { await navigator.serviceWorker.register('/sw.js'); r.sw = 'ok'; } catch (e) { r.sw = e.name; }"
        "return JSON.stringify(r);"
        "})()");
    NSDictionary *got = parsed(checked[@"v"]);
    CHECK([got[@"origin"] isEqual:@"awk17://bundle"], @"%@", checked);
    CHECK([got[@"secure"] isEqual:@YES], @"%@", checked);
    CHECK([got[@"fetch"] isEqual:@"ok"], @"%@", checked);
    CHECK([got[@"ls"] isEqual:@"v"], @"%@", checked);
    CHECK([got[@"cookie"] isEqual:@""], @"AWK-01: %@", checked);
    CHECK([got[@"sw"] isEqual:@"TypeError"], @"AWK-20: %@", checked);
    [view close];
    [gEngine setDelegate:prevDelegate];
    [store unregisterScheme:@"awk17"];
    CHECK(![store handlesScheme:@"awk17"]);
}

// spec: electron/tests/js/worlds-env.js scriptText -- run here, for the very arguments that the engine gave
static void joined_text(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, @"1;");
    load(host, view, @"a", @"<body>x</body>");
    NSString *env = carried(@"__env");
    NSUInteger from = [env rangeOfString:@"function scriptText("].location, to = [env rangeOfString:@"\n}\n" options:0 range:NSMakeRange(from, [env length] - from)].location;
    CHECK(from != NSNotFound && to != NSNotFound);
    NSDictionary *files = @{@"clone.js": carried(@"__clone"), @"world-common.js": carried(@"__common"), @"world-page.js": carried(@"__page"),
                            @"world-preload.js": carried(@"__preload"), @"world-private.js": carried(@"__private")};
    NSMutableSet *worlds = [NSMutableSet set];
    for (WKUserScript *script in scriptsOf(view)) {
        NSString *ours = [script valueForKey:@"source"];
        if (![[script valueForKey:@"forMainFrameOnly"] boolValue]) {   // EHWKView.m kTellsOfDrops, the only one with no arguments
            [worlds addObject:[ours hasPrefix:@"addEventListener('drop',"] ? @"drops" : @"not drops"];
            continue;
        }
        NSString *same = value(view, [NSString stringWithFormat:@"(() => { const files = %@, ours = %@[0]; const read = (name) => files[name]; %@\n}\n"
            "const start = ours.lastIndexOf('\\n)(') + 3, end = ours.lastIndexOf(');\\n})()'), argument = JSON.parse(ours.slice(start, end));\n"
            "const world = argument.nonce === undefined ? 'private' : argument.secret === undefined ? 'page' : 'preload';\n"
            "return scriptText(world, argument) === ours.slice(0, start) + JSON.stringify(argument) + ours.slice(end) ? world : 'not ' + world; })()",
            json(files), json(@[ours]), [env substringWithRange:NSMakeRange(from, to - from)]]);
        [worlds addObject:same ?: @"none"];
    }
    CHECK([worlds isEqual:([NSSet setWithObjects:@"page", @"preload", @"private", @"drops", nil])], @"%@", worlds);
    [view close];
}

static void what_a_preload_is_told(void) {
    EHWKSetup *setup = [gWK setup];
    [setup setArgv:@[@"/app", @"--flag"]];
    [setup setEnvironment:@{@"UNIT": @"a/b \"c\""}];
    Ears *host = ears();
    id<EHEngineView> view = viewFor(host, 1, @"const { ipcRenderer } = require('electron'); ipcRenderer.send('told', [process.getSystemVersion(), process.versions.electron, process.versions.node, process.argv.join(), process.env.UNIT]);");
    load(host, view, @"a", @"<body>x</body>");
    CHECK([[host on:@"told"] isEqual:(@[@[@"10.9.5", @"44.12.2", @"24.6.0", @"/app,--flag", @"a/b \"c\""]])], @"%@ %@", host->heard, host->events);
    [setup setArgv:nil];
    [setup setEnvironment:nil];
    [view close];
    // An Electron that we know no sandbox of
    NSDictionary *versions = [[[setup versions] retain] autorelease];
    [setup setVersions:@{@"electron": @"0.0.1"}];
    view = viewOf(host, 2, @"ipcRenderer.send('ran');");
    [setup setVersions:versions];
    load(host, view, @"b", @"<body>x</body>");
    CHECK([[host on:@"ran"] count] == 0 && [host->events containsObject:@"preloadFailed no sandbox surface for Electron 0.0.1, so no preload runs"], @"%@", host->events);
    [view close];
}

static void failing_preload(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewFor(host, 1, nil);
    [view setPreloadScripts:preloads(@[@"throw new Error('mine/yours')", @"require('electron').ipcRenderer.send('second')"])];
    load(host, view, @"a", @"<body>x</body>");
    CHECK([[host on:@"second"] count] == 1, @"%@", host->heard);
    NSArray *failed = [host->events filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'preloadFailed'"]];
    CHECK([failed isEqual:@[@"preloadFailed preload-1: Error: mine/yours"]], @"%@", failed);
    [view close];
}

static void zoom_messages(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, @"const { webFrame } = require('electron');\n"
        "ipcRenderer.on('set', (event, factor) => { webFrame.setZoomFactor(factor); ipcRenderer.send('now', webFrame.getZoomFactor()); });\n"
        "ipcRenderer.on('get', () => ipcRenderer.send('now', webFrame.getZoomFactor()));");
    load(host, view, @"a", @"<body>x</body>");
    [view pushMessage:wkEvent(@"set", @[@1.5]) toFrame:nil];
    CHECK(waitFor(^BOOL { return [[host on:@"now"] count] == 1; }) && [view zoomFactor] == 1.5, @"%f", [view zoomFactor]);
    CHECK(waitFor(^BOOL { return [value(view, @"innerWidth") isEqual:@"200"]; }), @"%@", value(view, @"innerWidth"));
    [view setZoomFactor:2];
    [view pushMessage:wkEvent(@"get", @[]) toFrame:nil];
    CHECK(waitFor(^BOOL { return [[host on:@"now"] count] == 2; }) && [[host on:@"now"] isEqual:(@[@1.5, @2])], @"%@", host->heard);
    [view close];
}

static void unavailable_is_noted_once(void) {
    NSString *source = @"const { webFrame, crashReporter } = require('electron'); webFrame.setName('private/name'); webFrame.setName('x'); crashReporter.addExtraParameter('k', 'v'); ipcRenderer.send('on');";
    Ears *host = ears();
    for (int i = 1; i <= 2; i++) {
        id<EHEngineView> view = viewOf(host, i, source);
        show(host, view, served(@"page?1"));
        show(host, view, served(@"page?2"));
        [view close];
    }
    CHECK([[host on:@"on"] count] == 4, @"%@ %@", host->heard, host->events);
    CHECK([observed(@"entry-used") isEqual:(@[@{@"entry": @"api:webFrame.setName@preload"}, @{@"entry": @"api:crashReporter.addExtraParameter@preload"}])], @"%@", gObserved);
}

static void webview_attach_refused(void) {
    Ears *host = ears();
    for (int i = 0; i < 2; i++) {
        EHViewConfiguration *config = [[[EHViewConfiguration alloc] init] autorelease];
        [config setViewId:i + 1];
        [config setFrame:NSMakeRect(0, 0, 300, 200)];
        [config setDelegate:host];
        [config setWebPreferences:@{@"webviewTag": (i ? @YES : @NO)}];
        id<EHEngineView> view = [gEngine createViewWithConfiguration:config];
        CHECK(view);
        if (!view) continue;
        load(host, view, @"embedder", @"<body><script>window.errors=0;document.addEventListener('error',e=>{if(e.target.localName==='webview')errors++},true)</script>"
             @"<webview></webview><script>const form=document.createElement('form');"
             @"form.innerHTML='<input name=nodeType><input name=querySelectorAll><webview></webview>';document.body.appendChild(form)</script></body>");
        if (i) {
            CHECK(waitFor(^BOOL { return [observed(@"entry-used") count] == 1; }), @"%@", gObserved);
            CHECK([observed(@"entry-used") isEqual:(@[@{@"entry": @"api:WebviewTag@renderer"}])], @"%@", gObserved);
        } else CHECK(![observed(@"entry-used") count]);
        CHECK([value(view, @"typeof document.querySelector('webview').loadURL") isEqual:@"undefined"]);
        NSString *expected = i ? @"2" : @"0";
        CHECK(waitFor(^BOOL { return [value(view, @"String(window.errors)") isEqual:expected]; }));
        [view close];
    }
}

static void private_world_beats(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewFor(host, 1, nil);   // without a preload too
    load(host, view, @"a", @"<body>x</body>");
    CHECK(waitFor(^BOOL { return [host->runtime count] > 0; }));
    Said *beat = [host->runtime firstObject];
    CHECK(beat && [beat->channel isEqual:@"__electron_heartbeat"] && [beat->mode isEqual:@"send"] && [[beat frame] viewId] == 1, @"%@", beat);
    [view close];
}

// L1 of the scripts' review: a style that waits for the document's element, where a doctype comes first
static void css_before_a_doctype(void) {
    Ears *host = ears();
    id<EHEngineView> view = viewOf(host, 1, @"require('electron').webFrame.insertCSS('body { color: rgb(1, 2, 3); width: 77px }');");
    load(host, view, @"a", @"<!DOCTYPE html><style>body { width: 88px }</style><body>x</body>");
    CHECK([value(view, @"document.compatMode + getComputedStyle(document.body).color + getComputedStyle(document.body).width") isEqual:@"CSS1Compatrgb(1, 2, 3)88px"], @"%@",
          value(view, @"document.compatMode + document.documentElement.outerHTML"));
    [view close];
}

// wkMain installs stand-ins for activation, windows and the pasteboard. Only the
// disposable guest's fresh account runs the two real actions, each in a new process.
static char *programPath;
static BOOL pasteGuest(void) {
    const char *asked = getenv("RECAULK_ELECTRON_PROBES"), *guest = getenv("RECAULK_DISPOSABLE_GUEST");
    if (!guest || strcmp(guest, "1") || !asked || strcmp(asked, "true") ||
        access("/usr/local/sbin/guest-macosx-shutdown", X_OK)) return NO;
    struct passwd *user = getpwuid(getuid());
    return user && !strcmp(user->pw_name, "freshprobe");
}

static void guestPaste(BOOL menu) {
    if (!isGuest()) return;
    if (!pasteGuest()) { gNotRun = "requires the disposable guest and freshprobe"; return; }
    extern char **environ;
    char *args[] = {programPath, "--guest-paste", menu ? "menu" : "command", NULL};
    pid_t child;
    fflush(stdout);
    int error = posix_spawn(&child, programPath, NULL, NULL, args, environ);
    CHECK(!error, @"paste child: %s", strerror(error));
    if (error) return;
    int status = 0;
    pid_t result;
    do { result = waitpid(child, &status, 0); } while (result < 0 && errno == EINTR);
    CHECK(result == child && WIFEXITED(status) && WEXITSTATUS(status) == 0, @"paste child status %d", status);
}

static void pasted_files_are_noted(void) { guestPaste(NO); }
static void menu_pasted_files_are_noted(void) { guestPaste(YES); }

// spec: EHApp.m buildMenuFromTemplate: and applyRole:toItem: -- nil target, down the responder chain.
@interface EHApp (PasteTest)
- (NSMenu *)buildMenuFromTemplate:(NSArray *)items;
@end

// As in stage2/host.m, dispatch AppKit events while waiting for activation and input.
static BOOL pasteUntil(double seconds, BOOL (^done)(void)) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!done() && [end timeIntervalSinceNow] > 0) {
        @autoreleasepool {
            NSEvent *event = [NSApp nextEventMatchingMask:NSAnyEventMask untilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]
                                                   inMode:NSDefaultRunLoopMode dequeue:YES];
            if (event) [NSApp sendEvent:event];
        }
    }
    return done();
}

static void pasteInWindow(BOOL menu) {
    Ears *host = ears();
    NSString *path = fileFor(menu ? @"menu-paste.txt" : @"command-paste.txt", @"text");
    id<EHEngineView> view = viewOf(host, 1,
        @"const { webUtils } = require('electron'); addEventListener('paste', (e) => {"
         "const files = e.clipboardData.files; ipcRenderer.send('pasted', files.length === 1 ? "
         "webUtils.getPathForFile(files[0]) : 'unexpected file count: ' + files.length); });");
    CHECK(view && pageOf(view));
    if (!view || !pageOf(view)) return;
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, 300, 200)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO] autorelease];
    [window setReleasedWhenClosed:NO];
    [window setContentView:[view view]];
    @try {
        EHApp *app = [[[EHApp alloc] initWithEngine:gEngine] autorelease];
        NSMenu *main = [app buildMenuFromTemplate:@[@{@"label": @"Test", @"submenu": @[]},
            @{@"label": @"Edit", @"submenu": @[@{@"label": @"Paste", @"role": @"paste"}]}]];
        [NSApp setMainMenu:main];
        [NSApp activateIgnoringOtherApps:YES];
        [window makeKeyAndOrderFront:nil];
        load(host, view, @"a", @"<body contenteditable>x</body>");
        CHECK([window makeFirstResponder:pageOf(view)]);
        BOOL (^nativeFocus)(void) = ^BOOL {
            id responder = [window firstResponder];
            return [NSApp isActive] && [window isKeyWindow] && [responder isKindOfClass:[NSView class]] &&
                   (responder == pageOf(view) || [responder isDescendantOf:pageOf(view)]);
        };
        BOOL focused = pasteUntil(5, nativeFocus);
        CHECK(focused, @"first responder %@", [window firstResponder]);
        if (!focused) return;
        value(view, @"document.body.focus(); ''");
        __block BOOL ready = NO;
        BOOL documentFocused = pasteUntil(3, ^BOOL {
            if (ready || gFailures) return YES;
            NSString *state = value(view, @"[document.hasFocus(), document.activeElement === document.body].join(',')");
            ready = [state isEqual:@"true,true"];
            return ready;
        });
        CHECK(documentFocused && ready && nativeFocus(),
              @"paste focus (document, body) %@, responder %@",
              value(view, @"[document.hasFocus(), document.activeElement === document.body].join(',')"), [window firstResponder]);
        if (gFailures || gNotRun) return;
        NSPasteboard *board = [NSPasteboard generalPasteboard];
        [board declareTypes:@[NSFilenamesPboardType] owner:nil];
        CHECK([board setPropertyList:@[path] forType:NSFilenamesPboardType]);
        CHECK([[board propertyListForType:NSFilenamesPboardType] isEqual:@[path]]);
        if (gFailures) return;
        if (menu) {
            NSMenu *edit = [[main itemAtIndex:1] submenu];
            NSMenuItem *item = [edit itemAtIndex:0];
            CHECK([item action] == @selector(paste:) && ![item target] && [item isEnabled]);
            if (gFailures) return;
            [edit performActionForItemAtIndex:0];
        } else {
            [view performEditingCommand:@"paste"];
        }
        CHECK(pasteUntil(10, ^BOOL { return [[host on:@"pasted"] count] > 0; }));
        CHECK([[host on:@"pasted"] isEqual:@[path]], @"%@", host->heard);
    } @finally {
        [view close];
        [window close];
    }
}

#pragma mark -

// Run C repeats the process count of stage2/facts.m through the engine. A shared machine
// has other WebKit clients, so the comparison only makes sense in the disposable guest.
static int webProcesses(void) {
    static pid_t pids[8192];
    int bytes = proc_listpids(PROC_ALL_PIDS, 0, pids, sizeof pids);
    if (bytes <= 0 || bytes >= (int)sizeof pids) return -1;
    int found = 0;
    char path[PROC_PIDPATHINFO_MAXSIZE];
    for (int i = 0; i < bytes / (int)sizeof pids[0]; i++)
        if (pids[i] && proc_pidpath(pids[i], path, sizeof path) > 0 && strstr(path, "/com.apple.WebKit.WebContent.xpc/")) found++;
    return found;
}

static int stableCount(void) {
    int previous = -1, same = 0;
    for (int i = 0; i < 80; i++) {
        int now = webProcesses();
        if (now < 0) return -1;
        if (now != previous) { previous = now; same = 0; }
        else if (++same == 12) return now;
        letPass(0.25);
    }
    return -1;
}

static void closed_views(void) {
    if (!isGuest()) return;
    int made = 0, loaded = 0, start = stableCount(), most = start;
    for (int n = 0; n < 100; n++) @autoreleasepool {
        Ears *host = ears();
        id<EHEngineView> view = viewOf(host, 1000 + n, @"");
        show(host, view, served(@"page"));
        int current = webProcesses();
        if (current > most) most = current;
        [view close];
        if ([host count:@"finish"] == 1 && [view closed]) made++;
        else break;
    }
    int end = stableCount();
    if (end > start) {
        for (int i = 0; i < 80 && webProcesses() > start; i++) letPass(0.25);
        end = stableCount();
    }
    NSMutableArray *held = [NSMutableArray array];
    for (int n = 0; n < 10; n++) {
        Ears *host = ears();
        id<EHEngineView> view = viewOf(host, 2000 + n, @"");
        if (!view) break;
        [held addObject:view];
        show(host, view, served(@"page"));
        if ([host count:@"finish"] == 1 && ![view closed]) loaded++;
    }
    int during = stableCount();
    for (id<EHEngineView> view in held) [view close];
    printf("BRIDGE-CLOSED {\"made\":%d,\"start\":%d,\"most\":%d,\"end\":%d,\"during\":%d,\"loaded\":%d}\n",
           made, start, most, end, during, loaded);
    CHECK(made == 100 && loaded == 10);
}

static const EHForms kForms = {.resultOf = wkResultOf, .attributed = YES};

#define CASE(name) {#name, name, 0, NULL}
static const EHCase kCases[] = {
    CASE(claims), CASE(tokens_and_worlds), CASE(origins), CASE(addresses_of_its_own), CASE(own_word), CASE(late_messages), CASE(unanswered_sync_counts_once), CASE(held_blocks), CASE(clone_text),
    CASE(first_line_sync), CASE(page_has_no_way_in), CASE(frames_do_not_speak_as_the_page), CASE(real_origins), CASE(document_that_never_claims), CASE(changes_in_a_document),
    CASE(told_of_a_page_before_it_speaks), CASE(told_of_a_move_before_it_speaks), CASE(addresses_as_they_are),
    CASE(shown_while_another_loads), CASE(quick_navigations), CASE(hostile_pages), CASE(shift_jis), CASE(lone_surrogate), CASE(eight_mebibytes), CASE(app_decides_if_it_stays), CASE(app_hears_first_of_the_page), CASE(app_answers_too_late), CASE(app_is_asked_once_for_all_frames), CASE(sync_in_pagehide), CASE(sync_in_beforeunload),
    CASE(page_may_stay_open), CASE(page_may_refuse_to_go), CASE(frame_may_refuse_to_go), CASE(leaves_when_asked), CASE(stuck_page_still_leaves), CASE(page_prompt_is_not_ours), CASE(back_to_a_kept_page), CASE(page_process_told_dead), CASE(page_process_dies), CASE(a_thousand_in_order),
    CASE(evaluate_values), CASE(evaluate_under_a_policy), CASE(file_page_shows_files), CASE(file_page_fetches_a_file), CASE(joined_text), CASE(what_a_preload_is_told),
    CASE(failing_preload), CASE(zoom_messages), CASE(unavailable_is_noted_once), CASE(webview_attach_refused), CASE(private_world_beats), CASE(css_before_a_doctype), CASE(pasted_files_are_noted), CASE(menu_pasted_files_are_noted), CASE(closed_views), CASE(custom_scheme_privileges),
};
id<EHEngine> makeTestEngine(void) { return wkTestEngine(); }

int main(int argc, char **argv) {
    leaveNoCrashReport();
    programPath = argv[0];
    if (argc >= 2 && !strcmp(argv[1], "--guest-paste")) {
        if (argc != 3 || !pasteGuest() || (strcmp(argv[2], "command") && strcmp(argv[2], "menu"))) return 2;
        alarm(90);
        @autoreleasepool {
            const char *scratch = getenv("CFFIXED_USER_HOME");
            if (!scratch || !*scratch || !hasScratchHome()) return 2;
            char directory[PATH_MAX];
            if (![NSHomeDirectory() getFileSystemRepresentation:directory maxLength:sizeof directory]) return 2;
            if (strlcat(directory, "/paste.XXXXXX", sizeof directory) >= sizeof directory || !mkdtemp(directory)) return 2;
            gDirectory = [@(directory) retain];
            gCase = argv[2];
            gForms = &kForms;
            if (![[NSApplication sharedApplication] setActivationPolicy:NSApplicationActivationPolicyAccessory]) return 2;
            [NSApp finishLaunching];
            gEngine = [wkTestEngine() retain];
            pasteInWindow(!strcmp(argv[2], "menu"));
            return (gFailures || gNotRun) ? 1 : 0;
        }
    }
    @autoreleasepool {
        NSData *data = [NSJSONSerialization dataWithJSONObject:loadedWebKit() options:0 error:NULL];
        if (data) printf("BRIDGE-WEBKIT %.*s\n", (int)[data length], (const char *)[data bytes]);
    }
    gObserved = [[NSMutableArray alloc] init];
    return wkMain(argc, argv, kCases, sizeof kCases / sizeof kCases[0], &kForms, getenv("RECAULK_DISPOSABLE_GUEST") ? 570 : 240, ^{
        if (!gWK) {
            gWK = (EHWKEngine *)gEngine;
            [[gWK setup] setObserve:^(NSString *kind, NSDictionary *fields) { [gObserved addObject:@[kind, fields]]; }];
        }
        [gObserved removeAllObjects];
    });
}
