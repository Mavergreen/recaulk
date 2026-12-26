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
//       Its events always wait there. All else waits only behind something of that view's: WebKit1 loads about:blank inside
//       the call, and an app may write into it at once (engine_webkit1.m blank_page_at_once).

// owner, which may be nil, is given to the block and is not retained: so the block must name it only by that argument.
void EHLater(id owner, void (^deliver)(id owner), void (^gone)(void));
// The same, for an event.
void EHTell(id owner, void (^deliver)(id owner));
// The same, for telling WebKit of a decision. It waits for as long as WebKit itself waits for an answer about this owner: by
// then the page's script or a load can be on the stack, and WebKit1 has never had to begin or end a load there.
void EHAnswerLater(id owner, void (^deliver)(id owner), void (^gone)(void));
// From now on, until EHForget, this owner's events wait in the queue, and all else of its behind them: so each comes in order,
// and no event inside a call of WebKit's, but for those that EHAskNow delivers first.
void EHKeepInOrder(id owner);
// The owner has closed: whatever still waits for it is dropped, and its "gone" run instead, unless nil.
void EHForget(id owner);
// Asks for this owner what must be answered before this returns, once everything queued before it, for any owner, has been
// delivered.
void EHAskNow(id owner, void (^question)(void));
