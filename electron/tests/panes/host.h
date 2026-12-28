// spec: host.m -- what the probes share: one test window with the app's page and a guest over it, posted input, captures
//       of the window, and one report line a check
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import "pixels.h"
#import "wk.h"

// The report: each call appends one JSON line {"check": NAME, "value": VALUE} at once, so that a probe that later hangs or
// crashes keeps what it measured. finish writes {"status", "reason"} and ends the process.
void paneReportOpen(NSString *path);
void paneCheck(NSString *name, id value);
void paneFinish(NSString *status, NSString *reason) __attribute__((noreturn));
// As paneFinish, from another thread at the time limit: the main thread first has a second to run paneAtEnd, if there is one.
void paneTimeUp(void);
extern void (*paneAtEnd)(void);

double paneNow(void);   // milliseconds, monotonic, from the process's start
double paneWall(void);  // milliseconds since 1970, as a page's Date.now()
NSNumber *paneTenth(double value);  // to one decimal, to keep the report short

// Runs the event loop for MS, or until DONE says so; whether it did.
void paneSpin(double ms);
BOOL paneUntil(double ms, BOOL (^done)(void));

extern NSURL *paneOrigin;

// The window: refuses to make the guest first responder unless the host asked for it, and holds the keys that follow a
// Tab until the page that got it has said where the focus went.
@interface PaneWindow : NSWindow {
@public
    NSView *guarded;       // not retained
    BOOL refuse, allow, holdAfterTab, holding;
    NSInteger refusals, held, holdTimeouts;
    NSInteger keyLosses;   // times the window stopped being key: another program's dialog would take the keys
    NSMutableArray *queue;
    NSInteger holdNumber;
}
- (void)regainKey;            // if it is not key now
- (BOOL)give:(NSView *)view;  // makes VIEW first responder, as the host's own decision
- (void)releaseKeys;
@end

@class PaneStage;

// The view the guest is clipped by. Every press and wheel burst stops here until the embedder's page says whether the point
// is the guest's.
@interface PaneClip : NSView {
@public
    PaneStage *stage;      // not retained
    BOOL gated;
    NSRect hole;           // in this view's points; empty for none
    BOOL asking, pressIsGuests, askingWheel, burstIsGuests;
    double lastWheel;
    NSMutableArray *pressQueue, *burstQueue;
}
@end

@interface PaneStage : NSObject {
@public
    PaneWindow *window;
    NSView *content;
    id embedder, guest, embedderController, guestController, world;
    PaneClip *clip;
    // how the host behaves: what the controls switch off
    BOOL hides, stalls, paused;
    double delay;          // milliseconds each placement is held back
    // what happened
    NSMutableArray *asks, *guestLog, *swallowed, *placements;
    BOOL guestReady, guestAtAll, everPlaced;
    double lastPlacement;
    NSInteger placed, stallHides, alerts, takeFocusCalls, focusRequests;
    double guestShownAt;
    NSRect guestRect;
}
// QUERY is added to the embedder's address; the guest is made only when WITHGUEST.
- (id)initWithGuest:(BOOL)withGuest query:(NSString *)query;
- (void)openGuest:(NSString *)query;
- (void)closeGuest;
- (BOOL)load;              // both pages up and the window key, or paneFinish says why not
- (id)page:(NSString *)script;       // in the embedder's page world; nil when nothing came in 3 s
- (id)host:(NSString *)script;       // in the embedder's isolated world
- (id)inGuest:(NSString *)script;
- (void)ask:(NSPoint)point kind:(NSString *)kind then:(void (^)(BOOL mine))then;
- (void)place:(NSDictionary *)where;
- (NSPoint)pageOf:(NSEvent *)event;
- (id)takeAsks;
- (id)takeGuestLog;
- (id)takeSwallowed;
@end

id paneEvaluate(id view, NSString *script, id world);
id paneConfiguration(void);  // with a data store of its own, kept in memory
NSImage *paneSnapshot(id view, double ms);
// The share of IMAGE's sampled pixels of each class, {"G": 0.93, ...}.
NSDictionary *paneShares(NSImage *image);

// Input, posted to the window server as a mouse and a keyboard would; paneUseEvents(NO) hands NSEvents to the application
// instead. Points are the embedder page's.
extern BOOL paneRealInput;
void paneMouse(PaneStage *stage, CGEventType type, double x, double y);
void paneClick(PaneStage *stage, double x, double y);
void paneWheel(PaneStage *stage, double x, double y, int pixels);
void paneKey(PaneStage *stage, unichar key, CGEventFlags flags);  // a to z, tab, return, escape or space

// Captures of the probe column, on a thread of their own.
void paneSampleStart(PaneStage *stage);
NSString *paneSampleStop(void);
NSDictionary *paneSampleCost(void);
double paneSampleWall(void);  // when the last captures began, as a page's Date.now()
pane_sample paneLook(PaneStage *stage, BOOL *read);  // one capture, now
