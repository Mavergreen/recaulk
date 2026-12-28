// One download. WebKit makes its own only later, or when a page's load becomes one, so this stands for it from the start.
#import "EHEngine.h"
#import "EHWKImports.h"

typedef void (^EHWKTakeNative)(WKDownload *native);

@interface EHWKDownload : NSObject <EHEngineDownload>
// ask runs on the next turn, unless the download has been cancelled by then: it asks WebKit for one, and gives it to take. had: the bytes
// that are there already
+ (EHWKDownload *)downloadOfURL:(NSString *)url had:(long long)had by:(void (^)(EHWKTakeNative take))ask;
// One that WebKit has made. begin: once whoever sets its delegate has been told of it
+ (EHWKDownload *)downloadWithNative:(WKDownload *)native;
- (void)begin;
@end

// What a cancelled download left to go on from. None of it can be read: @"" and 0
NSString *EHWKResumeURL(NSData *resumeData);
long long EHWKResumeOffset(NSData *resumeData);
// The same as WKWebView takes it, for the file at path
NSData *EHWKResumeData(NSData *resumeData, NSString *path);
