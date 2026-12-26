// The engine that draws pages with WebKit1's WebView, in this process.
#import "EHEngine.h"

@interface EHWebKit1Engine : NSObject <EHEngine>
+ (id<EHEngine>)engine;
@end

// spec: EHEngine.h, that an answer or event may come on a later turn -- with RECAULK_ENGINE_DEFER=1 every one does, so that
//       the host can be tested against it before there is an engine in another process. Without it, each block given to
//       these runs at once. With it they wait in one queue, and are delivered in order on the main run loop's next turn, in
//       its common modes and in EHMainProcessWaitMode. Exempt: what WebKit wants answered at once, which is EHAskNow's; and a
//       download's events and a scheme's requests, which already come on a turn of their own. Main thread only.
// spec: EHEngine.h loadURL:number: -- a view that has been given a number uses that queue without the switch (EHKeepInOrder).

// owner, which may be nil, is given to the block and is not retained: so the block must name it only by that argument.
void EHLater(id owner, void (^deliver)(id owner), void (^gone)(void));
// The same, for telling WebKit of a decision. It waits for as long as WebKit itself waits for an answer: by then the page's
// script or a load can be on the stack, and WebKit1 has never had to begin or end a load there.
void EHAnswerLater(id owner, void (^deliver)(id owner), void (^gone)(void));
// From now on what is given for this owner waits in the queue, until EHForget: so it comes in order, and never inside a call of
// WebKit's, but for what EHAskNow delivers first.
void EHKeepInOrder(id owner);
// The owner has closed: whatever still waits for it is dropped, and its "gone" run instead, unless nil.
void EHForget(id owner);
// Asks what must be answered before this returns, once everything queued before it has been delivered.
void EHAskNow(void (^question)(void));
