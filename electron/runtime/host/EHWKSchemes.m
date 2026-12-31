#import "EHWKSchemes.h"
#import "EHWKEngine.h"
#import "EHWKStore.h"
#import <CoreServices/CoreServices.h>

static const NSInteger kMostHops = 20;   // from a scheme of the app's to another, for one request
static NSInteger gLastRequest;           // the host knows a request by its number alone, whichever store it is of

// One request of a page. All of it happens on the main thread, and nothing after WebKit has stopped it: a task raises then.
@interface EHWKSchemeTask : NSObject {
@public
    id<WKURLSchemeTask> task;
    NSInteger hops;
    NSURLSession *session;               // while it fetches an address in the app's place
}
@end
@implementation EHWKSchemeTask
- (void)dealloc { [task release]; [session invalidateAndCancel]; [session release]; [super dealloc]; }
@end

@implementation EHWKSchemes {
    NSMutableSet *_names;
    NSMutableDictionary *_waiting;       // requestId -> EHWKSchemeTask, that the app is to answer
    NSMutableArray *_open;               // EHWKSchemeTasks that WebKit still waits for
    BOOL _warnedAboutCookies;
}
@synthesize store = _store;

- (id)init {
    if (!(self = [super init])) return nil;
    _names = [[NSMutableSet alloc] init];
    _waiting = [[NSMutableDictionary alloc] init];
    _open = [[NSMutableArray alloc] init];
    return self;
}
- (void)dealloc { [_names release]; [_waiting release]; [_open release]; [super dealloc]; }

- (NSSet *)names { return [[_names copy] autorelease]; }

- (BOOL)add:(NSString *)scheme {
    // spec: RFC 3986 3.1. platform: Aqua WebKit 9625.2.8.11.9.3 -- it raises for any other, for one of its own, and for a second
    //       handler, whatever the letters' case
    if (![scheme isKindOfClass:[NSString class]]
        || ![[NSPredicate predicateWithFormat:@"SELF MATCHES '[A-Za-z][A-Za-z0-9+.-]*'"] evaluateWithObject:scheme]) return NO;
    NSString *name = [scheme lowercaseString];
    if ([_names containsObject:name] || [WKWebView handlesURLScheme:name]) return NO;
    [_names addObject:name];
    if (!_warnedAboutCookies) {
        _warnedAboutCookies = YES;
        // AWK-01 in tests/electron/aqua-webkit-needs.md: WebKit keeps document.cookie and Set-Cookie empty on custom schemes.
        NSLog(@"[host] custom scheme %@: document.cookie and Set-Cookie are partial (AWK-01).", name);
    }
    return YES;
}
- (void)remove:(NSString *)scheme { if (scheme) [_names removeObject:[scheme lowercaseString]]; }
- (BOOL)has:(NSString *)scheme { return scheme && [_names containsObject:[scheme lowercaseString]]; }

- (NSSet *)addTo:(WKWebViewConfiguration *)configuration {
    for (NSString *name in _names) {
        if (![configuration urlSchemeHandlerForURLScheme:name]) [configuration setURLSchemeHandler:self forURLScheme:name];   // a child's has its opener's
    }
    return [self names];
}

#pragma mark - What a page asks

- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)native {
    EHWKSchemeTask *task = [[[EHWKSchemeTask alloc] init] autorelease];
    task->task = [native retain];
    [_open addObject:task];
    [self ask:task url:[[native request] URL]];
}

- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)native {
    for (EHWKSchemeTask *task in [[_open copy] autorelease]) {
        if (task->task == native) [self forget:task];
    }
}

- (void)forget:(EHWKSchemeTask *)task {
    [[task retain] autorelease];
    [_waiting removeObjectsForKeys:[_waiting allKeysForObject:task]];
    [_open removeObjectIdenticalTo:task];
    [task->session invalidateAndCancel];
}

- (void)ask:(EHWKSchemeTask *)task url:(NSURL *)url {
    id<EHEngine> engine = [_store engine];
    id<EHEngineDelegate> delegate = [engine delegate];
    if (!delegate || ![self has:[url scheme]]) { [self fail:task code:NSURLErrorUnsupportedURL why:@"nothing answers for this scheme"]; return; }
    NSURLRequest *request = [task->task request];
    // As for HTTP destinations, fetch the replacement resource without forwarding the original upload or headers.
    if (task->hops) {
        NSMutableURLRequest *replacement = [NSMutableURLRequest requestWithURL:url];
        if ([[request HTTPMethod] isEqual:@"HEAD"]) [replacement setHTTPMethod:@"HEAD"];
        request = replacement;
    }
    NSData *body = [request HTTPBody];
    if (!body && ([request HTTPBodyStream] || [[request valueForHTTPHeaderField:@"Content-Length"] longLongValue] > 0)) {
        NSLog(@"[host] refusing custom scheme upload without a readable body");
        [self fail:task code:NSURLErrorRequestBodyStreamExhausted why:@"custom scheme upload unavailable"];
        return;
    }
    NSNumber *requestId = @(++gLastRequest);
    _waiting[requestId] = task;
    NSMutableDictionary *details = [@{@"requestId": requestId, @"url": EHWKTextOfURL(url) ?: @"",
        @"method": [request HTTPMethod] ?: @"GET", @"headers": [request allHTTPHeaderFields] ?: @{}, @"scheme": [[url scheme] lowercaseString],
        @"partition": [_store name]} mutableCopy];
    if (body) details[@"bodyBase64"] = [body base64EncodedStringWithOptions:0];
    else if ([[request HTTPMethod] isEqual:@"POST"])
        NSLog(@"[host] custom scheme request has no readable body. Upload data may be missing.");
    [delegate engine:engine startedSchemeRequest:details];
    [details release];
}

#pragma mark - What the app answers

static NSString *textIn(NSDictionary *response, NSString *key) {
    id value = response[key];
    return [value isKindOfClass:[NSString class]] && [value length] ? value : nil;
}

- (void)complete:(NSNumber *)requestId with:(NSDictionary *)response {
    EHWKSchemeTask *task = requestId ? [[_waiting[requestId] retain] autorelease] : nil;
    if (!task) return;
    [_waiting removeObjectForKey:requestId];
    NSString *error = textIn(response, @"error"), *address = textIn(response, @"redirect"), *path = textIn(response, @"path");
    if (error) { [self fail:task code:NSURLErrorResourceUnavailable why:error]; return; }
    if (address) { [self fetch:address for:task]; return; }
    NSString *data = textIn(response, @"data"), *type = textIn(response, @"mimeType");
    NSData *body = path ? [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL]
        : data ? [[[NSData alloc] initWithBase64EncodedString:data options:0] autorelease] : [NSData data];
    if (!body) {
        [self fail:task code:path ? NSURLErrorFileDoesNotExist : NSURLErrorCannotDecodeContentData why:@"the app's answer can't be read"];
        return;
    }
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- it doesn't guess the type, and downloads what has none
    if (!type) type = path ? [self typeOfFile:path] : @"text/html";
    NSInteger status = [response[@"statusCode"] respondsToSelector:@selector(integerValue)] ? [response[@"statusCode"] integerValue] : 0;
    [self give:task status:status ?: 200 headers:response[@"headers"] type:type body:body];
}

- (NSString *)typeOfFile:(NSString *)path {
    // Give stylesheets a stable type across system file associations. See tests/electron/stage2.md.
    if ([[[path pathExtension] lowercaseString] isEqual:@"css"]) return @"text/css";
    CFStringRef kind = UTTypeCreatePreferredIdentifierForTag(kUTTagClassFilenameExtension, (CFStringRef)[path pathExtension], NULL);
    NSString *type = kind ? [(NSString *)UTTypeCopyPreferredTagWithClass(kind, kUTTagClassMIMEType) autorelease] : nil;
    if (kind) CFRelease(kind);
    return type ?: @"application/octet-stream";
}

// The app names another address, whose content is shown as this one's. As Electron: registerHttpProtocol fetches in the app's place
// and the page keeps its address. UNVERIFIED: which https servers Foundation can still talk to on 10.9.
- (void)fetch:(NSString *)address for:(EHWKSchemeTask *)task {
    NSURL *url = [NSURL URLWithString:address];
    if ([self has:[url scheme]]) {
        if (++task->hops > kMostHops) [self fail:task code:NSURLErrorHTTPTooManyRedirects why:@"too many redirects"];
        else [self ask:task url:url];
        return;
    }
    if (![@[@"http", @"https"] containsObject:[[url scheme] lowercaseString] ?: @""]) {
        [self fail:task code:NSURLErrorUnsupportedURL why:@"the app's answer names an address that can't be fetched"];
        return;
    }
    // Neither the user's cookies nor their cache: those of the page's own store can't be had here
    NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    task->session = [[NSURLSession sessionWithConfiguration:configuration delegate:nil delegateQueue:[NSOperationQueue mainQueue]] retain];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    NSString *method = [[task->task request] HTTPMethod];
    if ([method isEqual:@"HEAD"]) [request setHTTPMethod:method];
    [[task->session dataTaskWithRequest:request completionHandler:^(NSData *body, NSURLResponse *answer, NSError *error) {
        if (error) { [self fail:task code:[error code] why:[error localizedDescription]]; return; }
        NSHTTPURLResponse *http = (NSHTTPURLResponse *)answer;
        NSMutableDictionary *headers = [NSMutableDictionary dictionaryWithDictionary:[http allHeaderFields]];
        for (NSString *name in [headers allKeys])   // of the connection, or of a body that has been unpacked
            if ([@[@"content-encoding", @"transfer-encoding", @"connection", @"set-cookie"] containsObject:[name lowercaseString]]) [headers removeObjectForKey:name];
        [self give:task status:[http statusCode] headers:headers type:[answer MIMEType] ?: @"application/octet-stream" body:body ?: [NSData data]];
    }] resume];
}

- (void)give:(EHWKSchemeTask *)task status:(NSInteger)status headers:(id)given type:(NSString *)type body:(NSData *)body {
    NSMutableDictionary *headers = [NSMutableDictionary dictionary];
    BOOL typed = NO;
    if ([given isKindOfClass:[NSDictionary class]]) for (id name in given) {
        id value = given[name];
        if ([value isKindOfClass:[NSArray class]]) value = [value componentsJoinedByString:@", "];
        if ([name caseInsensitiveCompare:@"Content-Length"] == NSOrderedSame) continue;
        typed |= [name caseInsensitiveCompare:@"Content-Type"] == NSOrderedSame;
        headers[name] = [value description];
    }
    if (!typed) headers[@"Content-Type"] = type;
    headers[@"Content-Length"] = [@([body length]) stringValue];
    NSHTTPURLResponse *response = [[[NSHTTPURLResponse alloc] initWithURL:[[task->task request] URL] statusCode:status
        HTTPVersion:@"HTTP/1.1" headerFields:headers] autorelease];
    [self end:task by:^(id<WKURLSchemeTask> native) {
        [native didReceiveResponse:response];
        if ([body length] && [_open containsObject:task]) [native didReceiveData:body];
        if ([_open containsObject:task]) [native didFinish];
    }];
}

- (void)fail:(EHWKSchemeTask *)task code:(NSInteger)code why:(NSString *)why {
    NSError *error = [NSError errorWithDomain:NSURLErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: why ?: @""}];
    [self end:task by:^(id<WKURLSchemeTask> native) { [native didFailWithError:error]; }];
}

- (void)end:(EHWKSchemeTask *)task by:(void (^)(id<WKURLSchemeTask> native))act {
    if (![_open containsObject:task]) return;
    @try { act(task->task); }
    @catch (NSException *e) { NSLog(@"[host] a request of the app's scheme: %@", e); }   // WebKit has ended it without a word
    [self forget:task];
}
@end
