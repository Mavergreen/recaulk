#import <unistd.h>
#import "EHWKDownload.h"
#import "EHWKBridge.h"

static NSString *const kProgress = @"completedUnitCount";

static NSError *failed(NSInteger code, NSString *text) {
    return [NSError errorWithDomain:NSURLErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: text}];
}

@interface EHWKDownload () <WKDownloadDelegate>
- (void)failWith:(NSError *)error;
@end

// Goes with the block that WebKit is to give the download to.
// platform: Aqua WebKit 9625.2.8.11.9.3 -- it never calls that block for one that can't begin, such as the rest of a file that isn't as it
//           was left: it only lets go of it
@interface EHWKAsked : NSObject { @public EHWKDownload *download; BOOL given; }
@end
@implementation EHWKAsked
- (void)dealloc {
    EHWKDownload *mine = [download autorelease];
    if (!given) dispatch_async(dispatch_get_main_queue(), ^{ [mine failWith:failed(NSURLErrorUnknown, @"the download could not begin")]; });
    [super dealloc];
}
@end

@implementation EHWKDownload {
    WKDownload *_native;                              // nil before WebKit has made it, and once it is over
    void (^_answer)(NSString *path, BOOL overwrite);  // while the delegate is asked where it goes
    NSMutableArray *_cancels;                         // what is told once WebKit has cancelled it; nil: nobody has asked for that
    NSString *_path;                                  // where it goes; nil: not known here
    long long _had, _told;                            // bytes: those of an earlier download, and those the delegate has been told of
    BOOL _over;
}
@synthesize delegate = _delegate, url = _url;

// It holds itself until it is over, since the host may let go of it and still get its file
- (id)initWithURL:(NSString *)url had:(long long)had {
    if (!(self = [super init])) return nil;
    _url = [url copy];
    _had = had;
    return [self retain];
}
- (void)end {
    if (_over) return;
    _over = YES;
    [[_native progress] removeObserver:self forKeyPath:kProgress];
    [_native setDelegate:nil];
    [_native autorelease];
    _native = nil;
    [self autorelease];
}
- (void)dealloc { [_url release]; [_answer release]; [_cancels release]; [_path release]; [super dealloc]; }

+ (EHWKDownload *)downloadOfURL:(NSString *)url had:(long long)had by:(void (^)(EHWKTakeNative take))ask {
    EHWKDownload *download = [[[self alloc] initWithURL:url had:had] autorelease];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (download->_over) return;
        EHWKAsked *asked = [[[EHWKAsked alloc] init] autorelease];
        asked->download = [download retain];
        // platform: the same -- it raises for resume data that it can't read
        @try {
            ask(^(WKDownload *native) {
                asked->given = YES;
                if (download->_over) { [native cancel:nil]; return; }
                [download take:native];
                [download begin];
            });
        } @catch (NSException *e) {
            [download failWith:failed(NSURLErrorCannotDecodeContentData, [e reason])];
        }
    });
    return download;
}

+ (EHWKDownload *)downloadWithNative:(WKDownload *)native {
    EHWKDownload *download = [[[self alloc] initWithURL:EHWKTextOfURL([[native originalRequest] URL]) ?: @"" had:0] autorelease];
    [download take:native];
    return download;
}

// platform: the same -- its delegate is told of no bytes. Its progress changes on the main thread, and when it is told that the download has
//           finished, that has all of them but for a data: address
- (void)take:(WKDownload *)native {
    _native = [native retain];
    [native setDelegate:self];
    [[native progress] addObserver:self forKeyPath:kProgress options:0 context:NULL];
}
- (void)begin { if (!_over && !_cancels) [_delegate downloadDidBegin:self]; }

- (void)tellBytes:(long long)all {
    long long more = all - _had - _told;
    if (more <= 0 || _over || _cancels) return;
    _told += more;
    [_delegate download:self didReceiveBytes:(NSUInteger)more];
}
- (void)observeValueForKeyPath:(NSString *)key ofObject:(id)progress change:(NSDictionary *)change context:(void *)context {
    [[self retain] autorelease];
    [self tellBytes:[(NSProgress *)progress completedUnitCount]];
}

- (void)failWith:(NSError *)error {
    if (_over) return;
    BOOL tells = !_cancels;   // who has cancelled it hears of that alone
    [self end];
    if (tells) [_delegate download:self didFailWithError:error];
}

- (void)cancelWithResumeData:(void (^)(NSData *resumeData))completion {
    completion = [[completion copy] autorelease];
    if (!_native) {   // not begun, or over
        [self end];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
        return;
    }
    if (_cancels) { [_cancels addObject:completion]; return; }
    _cancels = [[NSMutableArray alloc] initWithObjects:completion, nil];
    [_native cancel:^(NSData *resumeData) {
        [self end];
        NSArray *cancels = [[_cancels copy] autorelease];
        [_cancels removeAllObjects];   // they may hold this
        for (void (^each)(NSData *) in cancels) {
            each([resumeData length] ? resumeData : nil);
        }
    }];
    if (_answer) _answer(nil, NO);   // WebKit throws if a handler of its own is never called
}

#pragma mark - What the native download tells

- (void)download:(WKDownload *)native decideDestinationUsingResponse:(NSURLResponse *)response suggestedFilename:(NSString *)name
    completionHandler:(void (^)(NSURL *))handler {
    [[self retain] autorelease];
    [_answer release];
    __block BOOL answered = NO;
    _answer = [^(NSString *path, BOOL overwrite) {
        if (answered) return;
        answered = YES;
        [self goTo:path overwrite:overwrite by:handler];
    } copy];
    void (^answer)(NSString *, BOOL) = [[_answer retain] autorelease];
    if (!_cancels) [_delegate download:self didReceiveResponse:response];
    if (_cancels || !_delegate) answer(nil, NO);
    else [_delegate download:self decideDestinationForName:name decision:answer];
}

- (void)goTo:(NSString *)path overwrite:(BOOL)overwrite by:(void (^)(NSURL *))handler {
    [[self retain] autorelease];
    [_answer autorelease];
    _answer = nil;
    if (_over || !path) {
        if (!_cancels) [self end];   // the delegate has asked for this, and hears no more
        handler(nil);
        return;
    }
    _path = [path copy];
    // platform: the same -- it takes no place where a file is, and says of that, as of a directory that isn't there, only that the
    //           download was cancelled. unlink leaves a directory alone
    if (overwrite) unlink([path fileSystemRepresentation]);
    handler([NSURL fileURLWithPath:path]);
}

- (void)downloadDidFinish:(WKDownload *)native {
    [[self retain] autorelease];
    long long size = (long long)[[[NSFileManager defaultManager] attributesOfItemAtPath:_path ?: @"" error:NULL] fileSize];
    [self tellBytes:MAX(size, [[native progress] completedUnitCount])];
    if (_over) return;   // cancelled inside that
    [self end];
    [_delegate downloadDidFinish:self];   // also to who has just cancelled it: the whole file is there
}

- (void)download:(WKDownload *)native didFailWithError:(NSError *)error resumeData:(NSData *)resumeData {
    BOOL refused = _path && !_told && [error code] == NSURLErrorCancelled && [[error domain] isEqual:NSURLErrorDomain];
    [self failWith:refused ? failed(NSURLErrorCannotCreateFile, @"the file can't be made there") : error];
}
@end

#pragma mark - Resume data

static NSDictionary *listOf(NSData *data) {
    NSDictionary *list = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL] : nil;
    return [list isKindOfClass:[NSDictionary class]] ? list : nil;
}
NSString *EHWKResumeURL(NSData *resumeData) {
    NSDictionary *list = listOf(resumeData);
    NSString *url = list[@"NSURLSessionDownloadURL"];
    return [url isKindOfClass:[NSString class]] ? url : @"";
}
long long EHWKResumeOffset(NSData *resumeData) {
    NSDictionary *list = listOf(resumeData);
    NSNumber *offset = list[@"NSURLSessionResumeBytesReceived"];
    return [offset isKindOfClass:[NSNumber class]] ? [offset longLongValue] : 0;
}

// platform: Aqua WebKit 9625.2.8.11.9.3 -- WKWebView raises "Invalid resume data" for what WKDownload has just given: it looks for the
//           path in a keyed archive, and what fetches reads the rest from a plain property list. An archive is a property list too, so
//           this is both. Data that is an archive already is left as it is
NSData *EHWKResumeData(NSData *resumeData, NSString *path) {
    NSDictionary *list = listOf(resumeData);
    if (!list || list[@"$archiver"]) return resumeData;
    NSMutableData *archive = [NSMutableData data];
    NSKeyedArchiver *archiver = [[[NSKeyedArchiver alloc] initForWritingWithMutableData:archive] autorelease];
    [archiver encodeObject:@{@"NSURLSessionResumeInfoLocalPath": path ?: @""} forKey:@"NSKeyedArchiveRootObjectKey"];
    [archiver finishEncoding];
    NSMutableDictionary *both = [NSMutableDictionary dictionaryWithDictionary:list];
    [both addEntriesFromDictionary:listOf(archive)];
    return [NSPropertyListSerialization dataWithPropertyList:both format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL] ?: resumeData;
}
