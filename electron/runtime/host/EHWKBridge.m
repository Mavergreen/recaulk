#import "EHWKBridge.h"

// spec: clone.js MAX_TEXT -- it leaves a much lower limit on a page's messages to the host. 8 MiB of bytes is 11 MiB of text
enum { kLongestMessage = 64 << 20, kLongestClaim = 1024, kDeadTokens = 64 };

static NSString *const kPrefix = @"recaulk:";

static NSString *randomHex(void) {
    unsigned char bytes[16];
    arc4random_buf(bytes, sizeof bytes);
    NSMutableString *hex = [NSMutableString string];
    for (size_t i = 0; i < sizeof bytes; i++) [hex appendFormat:@"%02x", bytes[i]];
    return hex;
}

static NSString *jsonText(id object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
    return data ? [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease] : nil;
}
static id jsonValue(NSString *text) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
}

#pragma mark - Texts

NSString *EHWKPromptText(NSString *prompt) {
    if (![prompt hasPrefix:kPrefix]) return nil;
    return [[prompt substringFromIndex:[kPrefix length]] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
}

// spec: world-common.js ask -- ASCII without a backslash, as encodeURIComponent makes it
NSString *EHWKPromptAnswer(NSDictionary *answer) {
    static NSCharacterSet *kept;
    if (!kept) kept = [[NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"] retain];
    return [jsonText(answer) stringByAddingPercentEncodingWithAllowedCharacters:kept];
}

// spec: clone.js decode -- it takes only what encode would have written: JSON.stringify's strings, String()'s numbers, and
//       nodes numbered in the order in which they are first named
static void writeString(NSString *string, NSMutableString *out) {
    NSUInteger length = [string length], from = 0;
    [out appendString:@"\""];
    for (NSUInteger i = 0; i < length; i++) {
        unichar c = [string characterAtIndex:i];
        NSString *escaped = nil;
        if (c == '"' || c == '\\') escaped = [NSString stringWithFormat:@"\\%C", c];
        else if (c == '\n') escaped = @"\\n";
        else if (c == '\r') escaped = @"\\r";
        else if (c == '\t') escaped = @"\\t";
        else if (c == '\b') escaped = @"\\b";
        else if (c == '\f') escaped = @"\\f";
        else if (c < 0x20) escaped = [NSString stringWithFormat:@"\\u%04x", c];
        else if (CFStringIsSurrogateHighCharacter(c) && i + 1 < length && CFStringIsSurrogateLowCharacter([string characterAtIndex:i + 1])) i++;
        else if (c >= 0xd800 && c <= 0xdfff) escaped = [NSString stringWithFormat:@"\\u%04x", c];
        if (!escaped) continue;
        [out appendString:[string substringWithRange:NSMakeRange(from, i - from)]];
        [out appendString:escaped];
        from = i + 1;
    }
    [out appendString:[string substringFromIndex:from]];
    [out appendString:@"\""];
}

// As String(number) has it: the fewest digits that give the number back
static NSString *numberText(double number) {
    if (number == 0) return @"0";
    char text[32];
    int digits = 1;
    do snprintf(text, sizeof text, "%.*e", digits - 1, fabs(number)); while (strtod(text, NULL) != fabs(number) && ++digits <= 17);
    int exponent = atoi(strchr(text, 'e') + 1), point = exponent + 1;
    NSMutableString *all = [NSMutableString stringWithFormat:@"%c", text[0]];
    if (digits > 1) [all appendFormat:@"%.*s", digits - 1, text + 2];
    if (point > 21 || point <= -6) {
        if (digits > 1) [all insertString:@"." atIndex:1];
        [all appendFormat:@"e%+d", exponent];
    } else if (point <= 0) [all insertString:[@"0." stringByPaddingToLength:2 - point withString:@"0" startingAtIndex:0] atIndex:0];
    else if (point >= digits) [all appendString:[@"" stringByPaddingToLength:point - digits withString:@"0" startingAtIndex:0]];
    else [all insertString:@"." atIndex:point];
    return number < 0 ? [@"-" stringByAppendingString:all] : all;
}

// V of clone.js. waiting: the values that are nodes, in the order of their numbers
static void writeValue(id value, NSMutableArray *waiting, NSMutableString *out) {
    if (!value) [out appendString:@"{\"u\":0}"];
    else if (value == [NSNull null]) [out appendString:@"null"];
    else if (value == (id)kCFBooleanTrue || value == (id)kCFBooleanFalse) [out appendString:value == (id)kCFBooleanTrue ? @"true" : @"false"];
    else if ([value isKindOfClass:[NSNumber class]]) {
        NSNumber *numeric = value;
        double number = [numeric doubleValue];
        if (isnan(number)) [out appendString:@"{\"n\":\"NaN\"}"];
        else if (isinf(number)) [out appendString:number > 0 ? @"{\"n\":\"Infinity\"}" : @"{\"n\":\"-Infinity\"}"];
        else if (number == 0 && signbit(number)) [out appendString:@"{\"n\":\"-0\"}"];
        else [out appendString:numberText(number)];
    } else if ([value isKindOfClass:[NSString class]]) writeString(value, out);
    else {
        [out appendFormat:@"{\"r\":%lu}", (unsigned long)[waiting count]];
        [waiting addObject:value];
    }
}

NSString *EHWKCloneText(id value) {
    NSMutableString *out = [NSMutableString stringWithString:@"{\"v\":1,\"root\":"];
    NSMutableArray *nodes = [NSMutableArray array];
    writeValue(value, nodes, out);
    [out appendString:@",\"nodes\":["];
    for (NSUInteger i = 0; i < [nodes count]; i++) {   // it grows meanwhile
        id node = nodes[i];
        if (i) [out appendString:@","];
        if ([node isKindOfClass:[NSArray class]]) {
            NSArray *items = node;
            [out appendFormat:@"[\"array\",%lu", (unsigned long)[items count]];
            for (NSUInteger at = 0; at < [items count]; at++) {
                [out appendFormat:@",%lu,", (unsigned long)at];
                writeValue(items[at], nodes, out);
            }
        } else if ([node isKindOfClass:[NSDate class]]) {
            NSDate *date = node;
            [out appendString:@"[\"date\","];
            writeValue(@(floor([date timeIntervalSince1970] * 1000)), nodes, out);
        } else {
            [out appendString:@"[\"object\""];
            NSDictionary *entries = [node isKindOfClass:[NSDictionary class]] ? node : nil;
            for (id key in entries) {
                [out appendString:@","];
                writeString([key description], out);
                [out appendString:@","];
                writeValue(entries[key], nodes, out);
            }
        }
        [out appendString:@"]"];
    }
    [out appendString:@"]}"];
    return out;
}

static id at(NSArray *list, NSUInteger i) { return i < [list count] ? list[i] : nil; }

static id cloneRead(id value, NSArray *nodes, int depth) {
    if (![value isKindOfClass:[NSDictionary class]]) return value;
    NSDictionary *reference = value;
    if (reference[@"u"]) return nil;
    NSNumber *index = reference[@"r"];
    if (![index isKindOfClass:[NSNumber class]] || depth > 32) return [NSNull null];
    NSArray *node = at(nodes, [index unsignedIntegerValue]);
    if (![node isKindOfClass:[NSArray class]]) return [NSNull null];
    NSString *kind = at(node, 0);
    if ([kind isEqual:@"error"]) return [NSString stringWithFormat:@"%@: %@", at(node, 1), cloneRead(at(node, 2), nodes, depth + 1)];
    if ([kind isEqual:@"array"]) {
        NSMutableArray *array = [NSMutableArray array];
        for (NSUInteger i = 2; i + 1 < [node count]; i += 2)
            if ([node[i] isKindOfClass:[NSNumber class]]) [array addObject:cloneRead(node[i + 1], nodes, depth + 1) ?: [NSNull null]];
        return array;
    }
    if ([kind isEqual:@"object"]) {
        NSMutableDictionary *object = [NSMutableDictionary dictionary];
        for (NSUInteger i = 1; i + 1 < [node count]; i += 2)
            if ([node[i] isKindOfClass:[NSString class]]) object[node[i]] = cloneRead(node[i + 1], nodes, depth + 1) ?: [NSNull null];
        return object;
    }
    return [NSNull null];
}

id EHWKCloneValue(NSString *text) {
    NSDictionary *whole = [text isKindOfClass:[NSString class]] ? jsonValue(text) : nil;
    if (![whole isKindOfClass:[NSDictionary class]]) return nil;
    NSArray *nodes = whole[@"nodes"];
    return cloneRead(whole[@"root"], [nodes isKindOfClass:[NSArray class]] ? nodes : nil, 0);
}

#pragma mark - Setup

@implementation EHWKSetup {
    NSDictionary *_texts, *_surfaces;
    NSMutableSet *_noted;
}
@synthesize versions = _versions, argv = _argv, environment = _environment, systemVersion = _systemVersion, observe = _observe;

- (id)initWithDirectory:(NSString *)directory error:(NSError **)error {
    if (!(self = [super init])) return nil;
    NSMutableDictionary *texts = [NSMutableDictionary dictionary];
    for (NSString *name in @[@"clone.js", @"world-common.js", @"world-page.js", @"world-preload.js", @"world-private.js", @"sandbox-surface.json"]) {
        NSString *text = [NSString stringWithContentsOfFile:[directory stringByAppendingPathComponent:name] encoding:NSUTF8StringEncoding error:error];
        if (!text) { [self release]; return nil; }
        texts[name] = text;
    }
    _texts = [texts copy];
    _surfaces = [[jsonValue(texts[@"sandbox-surface.json"]) objectForKey:@"rows"] copy];
    _noted = [[NSMutableSet alloc] init];
    return self;
}

- (void)dealloc {
    [_texts release]; [_surfaces release]; [_noted release];
    [_versions release]; [_argv release]; [_environment release]; [_systemVersion release]; [_observe release];
    [super dealloc];
}

- (NSString *)cloneText { return _texts[@"clone.js"]; }
- (NSDictionary *)surface { return _surfaces[_versions[@"electron"] ?: @""]; }

// spec: electron/tests/js/worlds-env.js scriptText -- the same text, but for how the argument's JSON is spelt
- (NSString *)textForWorld:(NSString *)world argument:(NSDictionary *)argument {
    return [NSString stringWithFormat:@"(function (module) {\n%@\n%@\nreturn (\n%@\n)(%@);\n})()", _texts[@"clone.js"], _texts[@"world-common.js"],
            _texts[[NSString stringWithFormat:@"world-%@.js", world]], jsonText(argument)];
}

- (void)noteEntry:(NSString *)entry {
    if ([_noted containsObject:entry]) return;
    [_noted addObject:entry];
    if (_observe) _observe(@"entry-used", @{@"entry": entry});
}
@end

#pragma mark - Documents

@interface EHWKDocument : NSObject {
@public
    NSString *identity;
    NSString *committed;           // EHWKTextOfURL's, which NSURL may not parse: what it was shown at. "": not known
    NSString *url;                 // and where the view heard that it has gone since. Read it by addressOf() only
    NSNumber *began;               // its performance.timeOrigin, as the claims gave it
    NSMutableDictionary *tokens;   // world -> token
    NSMutableDictionary *origins;  // token -> what the claim's frame said its origin was
    NSMutableSet *asked;           // the ids of the sync messages that came by prompt
}
@end
@implementation EHWKDocument
- (id)init {
    if (!(self = [super init])) return nil;
    identity = [[[NSUUID UUID] UUIDString] retain];
    tokens = [[NSMutableDictionary alloc] init];
    origins = [[NSMutableDictionary alloc] init];
    asked = [[NSMutableSet alloc] init];
    return self;
}
- (void)dealloc { [identity release]; [url release]; [committed release]; [began release]; [tokens release]; [origins release]; [asked release]; [super dealloc]; }
@end

NSString *EHWKTextOfURL(NSURL *url) {
    CFURLRef whole = (CFURLRef)[url absoluteURL];
    CFIndex length = whole ? CFURLGetBytes(whole, NULL, 0) : 0;
    NSMutableData *bytes = length > 0 ? [NSMutableData dataWithLength:(NSUInteger)length] : nil;
    if (bytes) CFURLGetBytes(whole, [bytes mutableBytes], length);
    return (bytes ? [[[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding] autorelease] : nil) ?: [url absoluteString];
}

NSString *EHWKSiteOf(NSString *address) {
    NSUInteger colon = [address rangeOfString:@":"].location;
    if (!address || colon == NSNotFound || ![[address substringFromIndex:colon] hasPrefix:@"://"]) return address;
    NSRange rest = [address rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/?#"] options:0
                                              range:NSMakeRange(colon + 3, [address length] - colon - 3)];
    return rest.location == NSNotFound ? address : [address substringToIndex:rest.location];
}

// about:blank may take its opener's address. No other document can leave its site, and one that has none (data:, blob:) goes to a fragment only
BOOL EHWKMayMove(NSString *from, NSString *to) {
    if (![from length] || [from hasPrefix:@"about:"]) return YES;
    NSString *(^bare)(NSString *) = ^(NSString *address) { return [[EHWKSiteOf(address ?: @"") componentsSeparatedByString:@"#"] firstObject]; };
    return [bare(from) isEqual:bare(to)];
}

static NSInteger usualPort(NSString *scheme) {
    static NSDictionary *ports;
    if (!ports) ports = [@{@"http": @80, @"ws": @80, @"https": @443, @"wss": @443, @"ftp": @21} retain];
    return [ports[scheme] integerValue];
}

static NSString *originText(NSString *scheme, NSString *host, NSInteger port) {
    scheme = [scheme lowercaseString];
    if (![scheme length]) return @"null";   // an opaque origin
    if ([scheme isEqual:@"file"]) return @"file://";
    host = [[host lowercaseString] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"[]"]];
    return port && port != usualPort(scheme) ? [NSString stringWithFormat:@"%@://%@:%ld", scheme, host ?: @"", (long)port]
                                             : [NSString stringWithFormat:@"%@://%@", scheme, host ?: @""];
}

NSString *EHWKOriginOfFrame(WKFrameInfo *frame) {
    WKSecurityOrigin *origin = [frame securityOrigin];
    return originText([origin protocol], [origin host], [origin port]);
}

// Whether a document at this address may have this origin. fileBlobs: see EHWKBridge.h
static BOOL mayBe(NSString *origin, NSString *address, NSArray *fileBlobs) {
    if ([origin isEqual:@"null"]) return YES;   // as in a sandboxed page
    NSURL *url = address ? [NSURL URLWithString:EHWKSiteOf(address)] : nil;
    NSString *scheme = [[url scheme] lowercaseString];
    if (![address length] || [scheme isEqual:@"about"]) return YES;   // it has its opener's
    if ([scheme isEqual:@"blob"]) {
        if ([origin isEqual:@"file://"]) return [fileBlobs containsObject:[[address componentsSeparatedByString:@"#"] firstObject]];
        NSString *inside = [address substringFromIndex:[@"blob:" length]];
        return [[[NSURL URLWithString:inside] scheme] length] && mayBe(origin, inside, nil);
    }
    return [origin isEqual:originText(scheme, [url host], [[url port] integerValue])];
}

// spec: the observation schema's origin -- a class, and never the address
static NSString *originClass(NSString *origin) {
    if ([origin isEqual:@"file://"]) return @"file";
    NSURL *url = [NSURL URLWithString:origin];
    if (![@[@"http", @"https"] containsObject:[url scheme] ?: @""]) return @"app";
    NSString *host = [url host] ?: @"";
    return [host isEqual:@"localhost"] || [host isEqual:@"::1"] || [host hasPrefix:@"127."] ? @"loopback" : @"remote";
}

static BOOL isAbout(NSString *address) { return [address hasPrefix:@"about:"]; }

// platform: Aqua WebKit 9625.2.8.11.9.3 -- the address of the document that speaks, as it is when it speaks: read in WebFrame::info, and the
//           same as location.href in each of 1141 messages. But an about:blank that its opener has written in stays about:blank here
static NSString *saidBy(WKFrameInfo *frame) { return EHWKTextOfURL([[frame request] URL]) ?: @""; }

// The one place where the address that the app hears of is read. The document's own word comes first. Whatever the view took for its
// address is never told if this document can't have it
static NSString *addressOf(EHWKDocument *document, WKFrameInfo *frame, NSString *origin, NSArray *fileBlobs) {
    NSString *said = saidBy(frame), *heard = document->url ?: @"";
    for (NSString *url in isAbout(said) ? @[heard, said] : @[said, heard, document->committed ?: @""]) {
        if (![url length] || !EHWKMayMove(document->committed, url) || !mayBe(origin, url, fileBlobs)) continue;
        if (isAbout(document->committed) && !isAbout(url) && [origin isEqual:@"null"]) continue;   // it has no opener whose address it could take
        return url;
    }
    return [origin isEqual:@"null"] ? @"" : origin;
}

static NSString *const kPreload = @"preload", *const kPrivate = @"private";

// How each kind may come. late: also from the document that was ended last
static NSDictionary *rulesOf(NSString *kind) {
    static NSDictionary *rules;
    if (!rules) rules = [@{
        @"send": @{@"world": kPreload, @"by": @"post", @"late": @YES}, @"sync-unanswered": @{@"world": kPreload, @"by": @"post", @"late": @YES},
        @"invoke": @{@"world": kPreload, @"by": @"post"}, @"to-host": @{@"world": kPreload, @"by": @"post"},
        @"preload-error": @{@"world": kPreload, @"by": @"post"}, @"unavailable": @{@"world": kPreload, @"by": @"post"},
        @"zoom": @{@"world": kPreload, @"by": @"either"}, @"sync": @{@"world": kPreload, @"by": @"prompt"},
        @"beat": @{@"world": kPrivate, @"by": @"post"}, @"audio": @{@"world": kPrivate, @"by": @"post"},
        @"webview-unavailable": @{@"world": kPrivate, @"by": @"post"},
        @"parsed": @{@"world": kPrivate, @"by": @"post"}} retain];
    return [kind isKindOfClass:[NSString class]] ? rules[kind] : nil;
}

@implementation EHWKBridge {
    EHWKSetup *_setup;
    NSInteger _viewId;
    NSString *_nonce;
    NSDictionary *_secrets;          // world -> secret
    EHWKDocument *_current, *_ended; // _ended: the one before, whose last messages may still come
    NSMutableArray *_dead;           // @[token, origin], of the documents before those
    NSMutableArray *_held;
}
@synthesize webviewTag = _webviewTag, moreArguments = _moreArguments, fileBlobs = _fileBlobs, preloadWorld = _preloadWorld, privateWorld = _privateWorld, message = _message;

- (id)initWithSetup:(EHWKSetup *)setup viewId:(NSInteger)viewId {
    if (!(self = [super init])) return nil;
    _setup = [setup retain];
    _viewId = viewId;
    _nonce = [randomHex() retain];
    _secrets = [@{kPreload: randomHex(), kPrivate: randomHex()} retain];
    _preloadWorld = [[WKContentWorld worldWithName:@"recaulk-preload"] retain];
    _privateWorld = [[WKContentWorld worldWithName:@"recaulk-private"] retain];
    _dead = [[NSMutableArray alloc] init];
    _held = [[NSMutableArray alloc] init];
    return self;
}

- (void)dealloc {
    [self expire];
    [_setup release]; [_nonce release]; [_secrets release]; [_preloadWorld release]; [_privateWorld release]; [_dead release];
    [_held release]; [_message release]; [_moreArguments release]; [_fileBlobs release];
    [super dealloc];
}

- (WKUserScript *)script:(NSString *)source world:(WKContentWorld *)world {
    return [[[WKUserScript alloc] initWithSource:source injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES
                                  inContentWorld:world] autorelease];
}

- (NSArray *)userScriptsForPreloads:(NSArray *)preloads {
    NSMutableArray *scripts = [NSMutableArray array], *sources = [NSMutableArray array];
    for (EHPreloadScript *preload in preloads) {
        if (![[preload source] length]) continue;
        if ([preload world] == EHWorldPage) { [scripts addObject:[self script:[preload source] world:[WKContentWorld pageWorld]]]; continue; }
        // EHPreloadScript has no path, so an error is reported under this name
        [sources addObject:@{@"path": [NSString stringWithFormat:@"preload-%lu", (unsigned long)[sources count] + 1], @"source": [preload source]}];
    }
    if ([sources count] && [_setup surface]) {
        [scripts addObject:[self script:[_setup textForWorld:@"page" argument:@{@"nonce": _nonce}] world:[WKContentWorld pageWorld]]];
        NSMutableDictionary *argument = [NSMutableDictionary dictionaryWithDictionary:@{
            @"secret": _secrets[kPreload], @"nonce": _nonce, @"viewId": @(_viewId), @"surface": [_setup surface],
            @"versions": [_setup versions] ?: @{}, @"argv": [[_setup argv] ?: @[] arrayByAddingObjectsFromArray:_moreArguments ?: @[]], @"env": [_setup environment] ?: @{}, @"preloads": sources}];
        if ([_setup systemVersion]) argument[@"systemVersion"] = [_setup systemVersion];
        [scripts addObject:[self script:[_setup textForWorld:kPreload argument:argument] world:_preloadWorld]];
    }
    [scripts addObject:[self script:[_setup textForWorld:kPrivate argument:@{@"secret": _secrets[kPrivate], @"viewId": @(_viewId), @"webviewTag": @(_webviewTag)}] world:_privateWorld]];
    return scripts;
}

- (NSString *)documentId { return _current ? _current->identity : nil; }
- (NSNumber *)timeOrigin { return _current ? _current->began : nil; }
- (NSString *)url { return _current ? _current->url : nil; }
- (BOOL)hears { return _current && _current->tokens[kPrivate]; }
- (BOOL)hasPreload { return _current && _current->tokens[kPreload]; }

- (void)bury:(EHWKDocument *)document {
    for (NSString *token in document ? document->origins : nil) { [_dead addObject:@[token, document->origins[token]]]; }
    while ([_dead count] > kDeadTokens) [_dead removeObjectAtIndex:0];
}

- (void)completeHeld {
    NSArray *held = [[_held copy] autorelease];
    for (void (^once)(id) in held) {
        once(nil);
    }
}

- (void)didCommitURL:(NSString *)url {
    [self bury:_ended];
    [_ended release];
    _ended = _current;
    _current = [[EHWKDocument alloc] init];
    _current->committed = [url copy];
    _current->url = [url copy];
    [self completeHeld];
}

- (void)didMoveToURL:(NSString *)url {
    if (!_current) return;
    [_current->url autorelease];
    _current->url = [url copy];
}

- (void)expire {
    [self bury:_ended];
    [self bury:_current];
    [_ended release]; _ended = nil;
    [_current release]; _current = nil;
    [self completeHeld];
}

- (void (^)(id))hold:(void (^)(id answer))completion {
    __block BOOL answered = NO;
    __block void (^mine)(id) = nil;   // not retained: _held has it for as long as it can be answered
    NSMutableArray *held = _held;
    void (^once)(id) = [[^(id answer) {
        if (answered) return;
        answered = YES;
        [[mine retain] autorelease];
        [held removeObjectIdenticalTo:mine];
        completion(answer);
    } copy] autorelease];
    mine = once;
    [_held addObject:once];
    return once;
}

#pragma mark - Claims and messages

- (NSString *)answerPrompt:(NSString *)prompt frame:(WKFrameInfo *)frame {
    if ([prompt length] > kLongestClaim) return nil;
    NSString *text = EHWKPromptText(prompt);
    NSDictionary *claim = text ? jsonValue(text) : nil;
    if (![claim isKindOfClass:[NSDictionary class]] || ![claim[@"k"] isEqual:@"claim"]) return nil;
    NSString *world = [claim[@"s"] isKindOfClass:[NSString class]] ? [[_secrets allKeysForObject:claim[@"s"]] firstObject] : nil;
    NSString *origin = EHWKOriginOfFrame(frame);
    NSString *said = saidBy(frame);
    BOOL fitsFrame = ![said length] || mayBe(origin, said, _fileBlobs);
    BOOL fits = _current && mayBe(origin, _current->committed, _fileBlobs) && fitsFrame;
    for (NSString *token in _current ? _current->origins : nil) { fits &= [_current->origins[token] isEqual:origin]; }   // the other world's
    if (!world || ![frame isMainFrame] || !_current || _current->tokens[world] || !fits) {
        NSLog(@"[host] view %ld: a claim was refused%@", (long)_viewId, !fitsFrame && [origin isEqual:@"file://"] && [said hasPrefix:@"blob:"] ? @": no file: page led to this blob: address" : @"");
        return nil;
    }
    // What its load told of its address is only an inference
    if ([said length] && ![said isEqual:_current->url] && !(isAbout(said) && isAbout(_current->committed))) {
        if ([_current->committed length]) NSLog(@"[host] view %ld: the page isn't at the address that its load had", (long)_viewId);
        [self didMoveToURL:said];
        [_current->committed release];
        _current->committed = [said copy];
    }
    if (!_current->began && [claim[@"o"] isKindOfClass:[NSNumber class]]) _current->began = [claim[@"o"] retain];
    NSString *token = randomHex();
    _current->tokens[world] = token;
    _current->origins[token] = origin;
    return EHWKPromptAnswer(@{@"t": token, @"d": _current->identity});
}

- (EHFrameRef *)refOfFrame:(WKFrameInfo *)frame {
    BOOL isMain = [frame isMainFrame];
    return [EHFrameRef frameWithViewId:_viewId documentId:isMain ? [self documentId] : nil frameId:isMain ? @"main" : nil isMainFrame:isMain
                                   url:(isMain && _current ? addressOf(_current, frame, EHWKOriginOfFrame(frame), _fileBlobs) : EHWKTextOfURL([[frame request] URL])) ?: @""
                                origin:EHWKOriginOfFrame(frame) world:EHWorldPage attributed:YES];
}

- (EHFrameRef *)refuse:(NSString *)kind token:(NSString *)token {
    NSString *origin = nil;
    for (NSArray *dead in _dead) {
        if ([dead[0] isEqual:token]) origin = dead[1];
    }
    if (!origin && _ended) origin = _ended->origins[token];
    NSDictionary *rules = rulesOf(kind);
    NSLog(@"[host] view %ld: a message was refused: %@", (long)_viewId, rules ? kind : @"of no known kind");
    // Only what is known to be a page's that was here: a made-up token is no late message.
    if (origin && rules) {
        void (^observe)(NSString *, NSDictionary *) = [_setup observe];
        if (observe) {
            NSArray *words = @[@"invoke", @"send", @"sync", @"sync-unanswered", @"to-host"];
            observe(@"late-message-refused", @{@"count": @1, @"message": [words containsObject:kind] ? kind : @"private", @"origin": originClass(origin)});
        }
    }
    return nil;
}

- (EHFrameRef *)frameForText:(NSString *)text frame:(WKFrameInfo *)frame world:(WKContentWorld *)world kind:(NSString **)kind {
    [_message release]; _message = nil;
    if (kind) *kind = nil;
    if (![text isKindOfClass:[NSString class]] || [text length] > kLongestMessage) return [self refuse:nil token:nil];
    NSDictionary *message = jsonValue(text);
    if (![message isKindOfClass:[NSDictionary class]]) return [self refuse:nil token:nil];
    NSString *token = message[@"t"], *said = message[@"k"];
    NSDictionary *rules = rulesOf(said);
    if (![token isKindOfClass:[NSString class]] || !rules) return [self refuse:nil token:nil];
    for (NSString *key in @[@"c", @"a"]) {
        if (message[key] && ![message[key] isKindOfClass:[NSString class]]) return [self refuse:said token:nil];
    }
    if (message[@"id"] && ![message[@"id"] isKindOfClass:[NSNumber class]]) return [self refuse:said token:nil];

    BOOL late = !(_current && _current->origins[token]);
    EHWKDocument *document = late ? _ended : _current;
    NSString *origin = document ? document->origins[token] : nil;
    if (!origin || (late && !rules[@"late"])) return [self refuse:said token:token];
    NSString *its = [[document->tokens allKeysForObject:token] firstObject];
    WKContentWorld *handler = [its isEqual:kPreload] ? _preloadWorld : _privateWorld;
    BOOL allowedWay = [rules[@"by"] isEqual:@"either"] || [rules[@"by"] isEqual:world ? @"post" : @"prompt"];
    if (![its isEqual:rules[@"world"]] || !allowedWay || (world && ![world isEqual:handler]) || ![frame isMainFrame]
        || ![EHWKOriginOfFrame(frame) isEqual:origin]) return [self refuse:said token:nil];

    if ([said isEqual:@"sync"] && message[@"id"]) [document->asked addObject:message[@"id"]];
    if ([said isEqual:@"sync-unanswered"]) {
        // The prompt did reach the app after all
        if (message[@"id"] && [document->asked containsObject:message[@"id"]]) return nil;
        if (message[@"id"]) [document->asked addObject:message[@"id"]];
        void (^observe)(NSString *, NSDictionary *) = [_setup observe];
        if (observe) observe(@"sync-unanswered", @{@"count": @1, @"origin": originClass(origin)});
    }
    _message = [message retain];
    if (kind) *kind = said;
    return [EHFrameRef frameWithViewId:_viewId documentId:document->identity frameId:@"main" isMainFrame:YES url:addressOf(document, frame, origin, _fileBlobs)
                                origin:origin world:[its isEqual:kPreload] ? EHWorldPreload : EHWorldPage attributed:YES];
}
@end
