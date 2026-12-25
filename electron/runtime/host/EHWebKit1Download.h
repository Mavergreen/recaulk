// The engine's downloads, each an NSURLDownload. They belong to no view, and go on when the one that began them closes.
#import "EHEngine.h"

// Makes them, and hears what becomes of them: the delegate of every NSURLDownload, those that WebKit makes included.
@interface EHWebKit1Downloads : NSObject <NSURLDownloadDelegate>
- (id)initWithEngine:(id<EHEngine>)engine;   // which owns this object, and so is not retained
@property (assign) id<EHEngine> engine;
- (id<EHEngineDownload>)downloadRequest:(NSURLRequest *)request;
- (id<EHEngineDownload>)resumeDownload:(NSData *)resumeData path:(NSString *)path;
// One the host didn't ask for: its delegate is told
- (void)startRequest:(NSURLRequest *)request inView:(id<EHEngineView>)view;
@end
