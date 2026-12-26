// http://dated.invalid/ANYTHING, answered inside this program: slow_server.py's file, with the ETag and the Last-Modified
// that 10.9's NSURLDownload wants before it offers resume data. The first part comes, and then nothing; a request for a
// range gets all of it.
// spec: this machine may be someone's desktop -- a resumed download makes its own request, which would use the user's
//       cookies; a request that this answers never reaches the code that does
#import <Foundation/Foundation.h>

static int gDatedRequests;

@interface DatedFile : NSURLProtocol
@end
@implementation DatedFile
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return [[[request URL] host] isEqual:@"dated.invalid"]; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    gDatedRequests++;
    NSMutableData *file = [NSMutableData data];
    for (int i = 0; i < 64 * 1024; i++) {
        char line[16];
        [file appendBytes:line length:(NSUInteger)snprintf(line, sizeof line, "%07d\n", i)];
    }
    NSString *range = [[self request] valueForHTTPHeaderField:@"Range"];   // bytes=N-
    NSUInteger from = range ? (NSUInteger)[[range substringFromIndex:[@"bytes=" length]] integerValue] : 0;
    NSMutableDictionary *headers = [NSMutableDictionary dictionaryWithDictionary:@{
        @"Content-Type": @"application/octet-stream", @"Content-Length": [@([file length] - from) stringValue],
        @"Accept-Ranges": @"bytes", @"ETag": @"\"dated\"", @"Last-Modified": @"Wed, 01 Jan 2020 00:00:00 GMT"}];
    if (range) headers[@"Content-Range"] = [NSString stringWithFormat:@"bytes %lu-%lu/%lu", (unsigned long)from,
        (unsigned long)[file length] - 1, (unsigned long)[file length]];
    NSHTTPURLResponse *response = [[[NSHTTPURLResponse alloc] initWithURL:[[self request] URL] statusCode:range ? 206 : 200
        HTTPVersion:@"HTTP/1.1" headerFields:headers] autorelease];
    [[self client] URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [[self client] URLProtocol:self didLoadData:
        [file subdataWithRange:range ? NSMakeRange(from, [file length] - from) : NSMakeRange(0, 65536)]];
    if (range) [[self client] URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {}
@end
