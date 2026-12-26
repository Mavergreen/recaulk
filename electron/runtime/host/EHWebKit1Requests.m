#import "EHWebKit1Requests.h"
#import "EHWebKit1Engine.h"
#import "EHWebKit1View.h"
#import "WebKitLegacy.h"

@implementation EHWebKit1Requests

// A cancelled request is pointed at an empty document rather than dropped.
// Returning nil does stop the load, but the frame goes on waiting for a
// resource that never reports back, so the page never finishes loading.
- (NSURLRequest *)cancelledRequest {
    return [NSURLRequest requestWithURL:[NSURL URLWithString:@"data:text/plain,"]];
}

// A request's kind, named the way webRequest names it.
- (NSString *)resourceTypeForRequest:(NSURLRequest *)request dataSource:(WebDataSource *)source {
    if (source && [[source request] isEqual:request]) return @"mainFrame";
    NSString *accept = [request valueForHTTPHeaderField:@"Accept"] ?: @"";
    if ([accept rangeOfString:@"text/css"].location != NSNotFound) return @"stylesheet";
    if ([accept rangeOfString:@"image/"].location != NSNotFound) return @"image";
    NSString *path = [[[request URL] path] pathExtension];
    if ([path isEqualToString:@"js"]) return @"script";
    if ([path isEqualToString:@"css"]) return @"stylesheet";
    if ([@[@"png", @"jpg", @"jpeg", @"gif", @"svg", @"webp", @"ico"] containsObject:path])
        return @"image";
    if ([@[@"woff", @"woff2", @"ttf", @"otf"] containsObject:path]) return @"font";
    return @"xhr";
}

- (NSString *)nameOfRequest:(id)identifier {
    return [NSString stringWithFormat:@"%lu", (unsigned long)[identifier hash]];
}

- (NSDictionary *)describeRequest:(NSURLRequest *)request
                       dataSource:(WebDataSource *)source
                       identifier:(id)identifier {
    return @{
        @"requestId": [self nameOfRequest:identifier],
        @"url": [[request URL] absoluteString] ?: @"",
        @"method": [request HTTPMethod] ?: @"GET",
        @"resourceType": [self resourceTypeForRequest:request dataSource:source],
        @"requestHeaders": [request allHTTPHeaderFields] ?: @{},
    };
}

// The delegate can close the view, or stop or replace the page's load, before it answers. WebKit still goes on with the
// request it is given, for a page that has gone; so the answer must then be nil.
- (BOOL)hasLost:(WebDataSource *)source wasProvisional:(BOOL)provisional {
    return !_owner || [_owner closed] || (provisional && [[source webFrame] provisionalDataSource] != source);
}

- (void)report:(NSString *)stage details:(NSDictionary *)details {
    [_owner tell:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view) {
        if ([delegate respondsToSelector:@selector(view:request:details:)]) [delegate view:view request:stage details:details];
    }];
}

- (NSURLRequest *)webView:(WebView *)sender
                 resource:(id)identifier
          willSendRequest:(NSURLRequest *)request
         redirectResponse:(NSURLResponse *)redirectResponse
           fromDataSource:(WebDataSource *)source {
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- once the delegate has ended a redirected load, the delegate and identifier
    //           were seen freed here
    [[self retain] autorelease];
    [[_owner retain] autorelease];
    [[identifier retain] autorelease];
    [[source retain] autorelease];
    BOOL provisional = [[source webFrame] provisionalDataSource] == source;
    NSDictionary *details = [self describeRequest:request dataSource:source identifier:identifier];
    if ([[_owner delegate] respondsToSelector:@selector(view:decideRequest:stage:details:decision:)]) {
        for (NSString *stage in @[@"beforeRequest", @"beforeSendHeaders"]) {
            // WebKit1 wants the answer when this returns, so none by then is a cancel.
            __block NSURLRequest *decided = nil;
            __block BOOL answered = NO;
            EHAskNow(_owner, ^{
                if ([self hasLost:source wasProvisional:provisional]) return;   // by what was delivered first
                [[_owner heldDelegate] view:_owner decideRequest:request stage:stage
                                  details:details
                                 decision:^(NSURLRequest *given) {
                    if (!answered) decided = [given retain];
                    answered = YES;
                }];
            });
            answered = YES;
            [decided autorelease];
            if ([self hasLost:source wasProvisional:provisional]) return nil;
            if (!decided) return [self cancelledRequest];
            if (decided == request) continue;
            request = decided;
            details = [self describeRequest:request dataSource:source identifier:identifier];
        }
    }
    [self report:@"sendHeaders" details:details];
    return request;
}

- (void)webView:(WebView *)sender
       resource:(id)identifier
didReceiveResponse:(NSURLResponse *)response
 fromDataSource:(WebDataSource *)source {
    NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ?
        (NSHTTPURLResponse *)response : nil;
    NSDictionary *details = @{
        @"requestId": [self nameOfRequest:identifier],
        @"url": [[response URL] absoluteString] ?: @"",
        @"statusCode": @(http ? [http statusCode] : 200),
        @"responseHeaders": http ? ([http allHeaderFields] ?: @{}) : @{},
        @"resourceType": [self resourceTypeForRequest:[source request] dataSource:source],
    };
    [self report:@"headersReceived" details:details];
    [self report:@"responseStarted" details:details];
}

- (void)webView:(WebView *)sender
       resource:(id)identifier
didFinishLoadingFromDataSource:(WebDataSource *)source {
    [self report:@"completed" details:@{
        @"requestId": [self nameOfRequest:identifier],
        @"url": [[[source request] URL] absoluteString] ?: @"",
    }];
}

- (void)webView:(WebView *)sender
       resource:(id)identifier
didFailLoadingWithError:(NSError *)error
 fromDataSource:(WebDataSource *)source {
    [self report:@"errorOccurred" details:@{
        @"requestId": [self nameOfRequest:identifier],
        @"url": [[[source request] URL] absoluteString] ?: @"",
        @"error": [error localizedDescription] ?: @"net::ERR_FAILED",
    }];
}

@end
