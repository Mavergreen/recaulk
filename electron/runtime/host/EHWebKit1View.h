// One page, in a WebKit1 WebView.
#import "EHWebKit1Download.h"

@interface EHWebKit1View : NSObject <EHEngineView>
- (id)initWithConfiguration:(EHViewConfiguration *)configuration downloads:(EHWebKit1Downloads *)downloads;
// For this file and EHWebKit1Bridge.m: the delegate to send one event to, which may close this view and drop the last
// reference to it. Holds the view until the caller's autorelease pool drains; nil once it is closed.
- (id<EHEngineViewDelegate>)heldDelegate;
// The page's main document now, as the sender of a message: WebKit1 doesn't say which frame called.
- (EHFrameRef *)sender;
@end

// What the host still does itself, through "view", until Task 8 of the stage-1 plan
#define EH_NOT_YET() [NSException raise:NSInternalInconsistencyException format:@"%s: not behind EHEngine yet", __func__]; \
    __builtin_unreachable()
