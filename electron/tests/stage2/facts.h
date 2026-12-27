// spec: rows.py -- what the programs share: a report of one JSON line a check, a WKWebView with a host that records what reaches it, and a
//       table of the runs. They say what they saw; rows.py says what it means.
#import <Cocoa/Cocoa.h>
#import "wk.h"

// Each check goes out at once, so that a run that later hangs or crashes keeps what it saw. factsFinish ends the process.
void factsCheck(NSString *name, id value);
void factsFinish(NSString *status, NSString *reason) __attribute__((noreturn));

// Runs the event loop for SECONDS, or until DONE says so; whether it did.
BOOL factsUntil(double seconds, BOOL (^done)(void));
void factsSpin(double seconds);
double factsNow(void);  // milliseconds, monotonic

extern NSString *factsA, *factsB, *factsHTTPS, *factsState, *factsHelper;  // the origins, the driver's directory, and poster.m's program
NSURL *factsURL(NSString *origin, NSString *path);

// C comparisons produce int. The verifier distinguishes JSON booleans from counts.
static inline NSNumber *factsBool(BOOL value) { return [NSNumber numberWithBool:value]; }

// The numbers a report holds are whole: a JSON true is no number.
int factsWebContents(void);  // how many web processes this machine runs

@interface FactsWindow : NSWindow
@end

// One view and what reaches its host. Set the blocks before -load:.
@interface FactsHost : NSObject {
@public
    id view, configuration, controller;
    Class viewClass;                  // a subclass of WKWebView, or Nil
    NSWindow *window;                 // nil unless -show
    int commits, finishes;
    NSString *failure;                // of the last load that failed
    BOOL ranClean;                    // whether the last script of -in:run: or -in:wait: ended, and threw nothing
    NSMutableString *order;           // what the blocks append to it, and "C" for each commit
    NSString *(^prompted)(NSString *text, id frame);  // nil answers null
    void (^message)(id message);
    void (^committed)(void);
    id (^opened)(id configuration);   // a child's view for window.open, or nil
    NSURLCredential *(^challenged)(NSURLAuthenticationChallenge *challenge);  // nil refuses
}
- (id)initWithStore:(id)store;       // nil for one kept in memory
- (id)initAsChild:(id)configuration; // the one WebKit gave for a child, its scripts and handlers replaced
- (void)preload:(NSString *)source world:(id)world everyFrame:(BOOL)every;
- (void)listen:(NSString *)name world:(id)world;
- (id)make;                          // the view, once all of the above is said
- (void)show;                        // puts it in a window, in front
- (BOOL)load:(NSURL *)url;           // whether it finished within 10 s
- (BOOL)settled:(int)finished;       // whether FINISHED loads have, within 10 s
- (id)in:(id)world run:(NSString *)script __attribute__((nonnull(1))); // its completion value, or nil after 5 s or an error
- (id)in:(id)world wait:(NSString *)body __attribute__((nonnull(1))); // a function's body, whose promise is waited for, 10 s at most
- (void)close;
- (pid_t)process;                    // its web process, or 0 when WebKit does not say
@end

// The host's half of the runtime's own world scripts (electron/runtime/js/world-*.js), for one view: it answers their claims, gives
// each sendSync its own arguments back, and says what arrived. It refuses less than the engine will: a token stays good, so that what
// arrives late is seen. A build without those scripts ends the run as incomplete.
@interface FactsBridge : NSObject {
@public
    FactsHost *host;                  // which holds this
    NSMutableDictionary *tokens;      // {token: [world, the number of commits at its claim]}
    NSMutableSet *claimed;            // the worlds that have, in this document
    int refused;
    NSString *(^asked)(NSString *text);  // for a prompt that is no script's of ours; nil answers null
    void (^heard)(NSString *kind, NSString *channel, NSString *arguments, BOOL late);  // late: a commit came between
}
// PRELOAD is an app's preload. The private world's script is injected before the preload world's if PRIVATEFIRST.
- (id)initWithHost:(FactsHost *)host preload:(NSString *)source privateFirst:(BOOL)first;
// After a load: {world: whether its script had started, or "no answer"}. Then it runs each that had not once more, by a way that puts
// what it throws in the log. That can give the page a bridge it did not have, so ask the page for its own answers first.
- (NSDictionary *)explain;
@end

id factsWorld(NSString *name);       // nil is the page's
id factsOrNull(id value);
id factsParsed(NSString *json);

// spec: poster.m -- the second program, which posts the mouse to the window server; whether it ended by itself with status 0
BOOL factsPost(NSArray *arguments, double seconds);
NSPoint factsOnScreen(FactsHost *host, double x, double y);  // of a point of its page, as the window server counts

struct facts_run {
    const char *name;
    void (*run)(void);
};
extern const struct facts_run factsRuns[], p1Runs[], p5Runs[], p6Runs[];  // each ends in {NULL, NULL}
