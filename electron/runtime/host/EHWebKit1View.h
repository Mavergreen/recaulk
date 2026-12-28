// One page, in a WebKit1 WebView.
#import "EHWebKit1Download.h"

@interface EHWebKit1View : NSObject <EHEngineView>
- (id)initWithConfiguration:(EHViewConfiguration *)configuration downloads:(EHWebKit1Downloads *)downloads;
// For this file and EHWebKit1Bridge.m: the delegate to send one event to, which may close this view and drop the last
// reference to it. Holds the view until the caller's autorelease pool drains; nil once it is closed.
- (id<EHEngineViewDelegate>)heldDelegate;
// Tells the delegate of an event; none if this is closed by then. The block may name this view only by its argument.
- (void)tell:(void (^)(id<EHEngineViewDelegate> delegate, EHWebKit1View *view))event;
// The page's main document now, as the sender of a message: WebKit1 doesn't say which frame called.
- (EHFrameRef *)sender;
// When the file at a path was last modified, in ms, as a File's lastModified; nil if there is none, or noteFilePaths: never had
// that path: a page may ask only about files that a person gave it.
- (NSNumber *)timeOfNotedPath:(NSString *)path;
@end
