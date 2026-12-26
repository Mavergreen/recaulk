#import "EHWebKit1Download.h"
#import "EHWebKit1Engine.h"
#import <objc/runtime.h>

// It and its NSURLDownload hold each other until the download ends.
@interface EHWebKit1Download : NSObject <EHEngineDownload>
- (id)initWithNative:(NSURLDownload *)native url:(NSString *)url;
- (void)drop;                     // it has ended
- (BOOL)ended;
@end

@implementation EHWebKit1Download {
    NSURLDownload *_native;       // nil once it has ended
}

@synthesize delegate = _delegate, url = _url;

- (id)initWithNative:(NSURLDownload *)native url:(NSString *)url {
    if (!(self = [super init])) return nil;
    _native = [native retain];
    _url = [url copy];
    [native setDeletesFileUponFailure:NO];
    objc_setAssociatedObject(native, [EHWebKit1Download class], self, OBJC_ASSOCIATION_RETAIN);
    return self;
}

- (void)dealloc { [_native release]; [_url release]; [super dealloc]; }

- (void)drop {
    [_native autorelease];
    _native = nil;
}

- (BOOL)ended { return !_native; }

- (void)cancelWithResumeData:(void (^)(NSData *resumeData))completion {
    NSURLDownload *native = _native;
    [self drop];
    [native cancel];
    NSData *resumeData = [native resumeData];
    EHLater(nil, ^(id owner) { completion(resumeData); }, nil);
}

- (void)goTo:(NSString *)path overwrite:(BOOL)overwrite {
    if (path) [_native setDestination:path allowOverwrite:overwrite];
    else [self cancelWithResumeData:^(NSData *resumeData) {}];
}

@end

@implementation EHWebKit1Downloads

@synthesize engine = _engine;

- (id)initWithEngine:(id<EHEngine>)engine {
    if ((self = [super init])) _engine = engine;
    return self;
}

- (EHWebKit1Download *)adopt:(NSURLDownload *)native url:(NSString *)url {
    if (!native) return nil;
    return [[[EHWebKit1Download alloc] initWithNative:native url:url] autorelease];
}

- (id<EHEngineDownload>)downloadRequest:(NSURLRequest *)request {
    NSURLDownload *native = [[[NSURLDownload alloc] initWithRequest:request delegate:self] autorelease];
    return [self adopt:native url:[[request URL] absoluteString] ?: @""];
}

- (id<EHEngineDownload>)resumeDownload:(NSData *)resumeData path:(NSString *)path {
    NSURLDownload *native = [[[NSURLDownload alloc] initWithResumeData:resumeData delegate:self path:path] autorelease];
    return [self adopt:native url:[[[native request] URL] absoluteString] ?: @""];
}

- (void)startRequest:(NSURLRequest *)request inView:(id<EHEngineView>)view {
    id<EHEngineDownload> download = [self downloadRequest:request];
    if (download) [[_engine delegate] engine:_engine startedDownload:download inView:view];
}

// The one that wraps this, held with it until the caller's autorelease pool drains: a delegate may cancel it, or let go
// of it, inside any event. WebKit begins some itself, and says neither for which view nor from where.
- (EHWebKit1Download *)downloadFor:(NSURLDownload *)native {
    [[native retain] autorelease];
    EHWebKit1Download *download = objc_getAssociatedObject(native, [EHWebKit1Download class]);
    if (!download) {
        download = [self adopt:native url:@""];
        [[_engine delegate] engine:_engine startedDownload:download inView:nil];
    }
    return [[download retain] autorelease];
}

#pragma mark - NSURLDownloadDelegate

- (void)downloadDidBegin:(NSURLDownload *)native {
    EHWebKit1Download *download = [self downloadFor:native];
    [[download delegate] downloadDidBegin:download];
}

- (void)download:(NSURLDownload *)native didReceiveResponse:(NSURLResponse *)response {
    EHWebKit1Download *download = [self downloadFor:native];
    [[download delegate] download:download didReceiveResponse:response];
}

- (void)download:(NSURLDownload *)native didReceiveDataOfLength:(NSUInteger)length {
    EHWebKit1Download *download = [self downloadFor:native];
    [[download delegate] download:download didReceiveBytes:length];
}

- (void)download:(NSURLDownload *)native decideDestinationWithSuggestedFilename:(NSString *)filename {
    EHWebKit1Download *download = [self downloadFor:native];
    id<EHEngineDownloadDelegate> delegate = [download delegate];
    if (!delegate) { [download goTo:nil overwrite:NO]; return; }
    __block BOOL decided = NO;
    [delegate download:download decideDestinationForName:filename decision:^(NSString *path, BOOL overwrite) {
        if (decided) return;
        decided = YES;
        [download goTo:path overwrite:overwrite];
    }];
    if (decided || [download ended]) return;   // answered, or cancelled inside the event
    // platform: 10.9's NSURLDownload puts a download that has no destination when this returns in the user's temporary
    //       directory, and then says that it finished. measured: engine.m download_decided_too_late, without the lines
    //       below, left whole files there, under the server's name or, once that was taken, a random one
    decided = YES;
    [download goTo:nil overwrite:NO];
    [[download delegate] download:download didFailWithError:
        [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCannotCreateFile userInfo:nil]];
}

- (void)downloadDidFinish:(NSURLDownload *)native {
    EHWebKit1Download *download = [self downloadFor:native];
    [download drop];
    [[download delegate] downloadDidFinish:download];
}

- (void)download:(NSURLDownload *)native didFailWithError:(NSError *)error {
    EHWebKit1Download *download = [self downloadFor:native];
    [download drop];
    [[download delegate] download:download didFailWithError:error];
}

@end
