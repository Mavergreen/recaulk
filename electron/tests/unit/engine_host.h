// What the engine tests share: the host's end of an engine, which records what it is told, and the helpers of the cases.
#import <objc/runtime.h>
#import "EHEngine.h"
#import "EHIPCPayload.h"

// why: for a case of one engine only
typedef struct { const char *name; void (*run)(void); unsigned engines; const char *why; } EHCase;
enum { ON_WEBKIT1 = 1, ON_WK = 2, ON_BOTH = 3, NEEDS_NO_ENGINE = 4 };

extern id<EHEngine> gEngine;             // makeTestEngine's
id<EHEngine> makeTestEngine(void);       // the one that the program was asked for; nil: there is none yet
id<EHEngine> makeWebKit1Engine(void);
id<EHEngine> makeWKEngine(void);

// Where the engines differ in what a test must give a page, or read of what it said. A page made by unitView has kUnit's
// `unit`, on either engine.
typedef struct {
    NSString *(*runtime)(void);                  // what a page needs before kUnit; NULL where the engine gives it that itself
    NSString *(*textOf)(EHIPCPayload *message);  // a message's or question's: what unit.send was given; nil: the runtime's own
    NSString *(*resultOf)(EHIPCPayload *result); // evaluate:'s: a string as it is, a number as JavaScript writes it
    EHIPCPayload *(*push)(NSString *text);       // what unit.got then has
    EHIPCPayload *(*reply)(NSString *text);      // what unit.sendSync then gives
    void (*poke)(id<EHEngineView> closed);       // has the page of a closed view do what the host would hear of; NULL: it can't
    void (*withCookies)(void (*use)(void));      // calls it, if the engine's own cookies may be used here
    void (*traceCookie)(const char *phase);       // WebKit1 only, compare Foundation with the stand-in
    void (*withCache)(void (*use)(void));        // calls it, with a cache that keeps what pages fetch
    NSString *savesSpelling;                     // the setting that setSpellChecking: saves, which a stand-in has here; nil: none
    BOOL attributed;                             // EHFrameRef's
} EHForms;
extern const EHForms kWebKit1Forms, kWKForms;
extern const EHForms *gForms;            // the tested engine's
// Before anything could reach the user's cookies or keychain. drawing: WebKit1's engine is the one under test.
BOOL prepareWebKit1(BOOL drawing);

extern NSString *gServer, *gDirectory;   // slow_server.py's address, and this program's own directory
extern NSMutableArray *gOutside;         // spec: outside.h -- the calls that it noted
extern const char *gCase;
extern int gFailures, gChecks;           // gChecks: how many CHECKs were made
extern char gFirstFailure[];             // of this case
extern const char *gNotRun;              // why the case did nothing
extern const char *gNoPass;              // why no case after this one can run
extern BOOL (*gMacIsFull)(void);         // whether nothing can load here now; NULL: the page needs no process of its own
extern BOOL gDefers;                     // RECAULK_ENGINE_DEFER=1, which only WebKit1 has

void checkFailed(const char *file, int line, const char *what, NSString *details);
#define CHECK(condition, ...) \
    do { gChecks++; if (!(condition)) checkFailed(__FILE__, __LINE__, #condition, [NSString stringWithFormat:@"" __VA_ARGS__]); } while (0)

BOOL turn(NSTimeInterval seconds, BOOL (^done)(void));   // runs the loop until done, or for so long. NO: it never was
BOOL waitFor(BOOL (^done)(void));        // the same for at most 10 s, after which the case has failed. For WKWebView 60 s,
                                         // since a page's process may take over 20 s to start here
id keep(id object);                      // holds what a completion gives until the case ends: the turn that it came in frees its own
void letPass(NSTimeInterval seconds);    // so that what must not come could

// Records what one view reports. A block, where there is one, answers or acts for the host.
@interface Host : NSObject <EHEngineViewDelegate> {
@public
    NSMutableArray *events, *messages, *frames;   // names; gForms->textOf; EHFrameRefs
    NSString *finishedURL, *failedURL;
    NSError *failure;
    NSString *openURL, *openFrameName;
    BOOL openViaLink;
    NSArray *files;
    void (^onMessage)(id<EHEngineView> view, NSString *text);
    void (^onStart)(id<EHEngineView> view);
    void (^onFinish)(id<EHEngineView> view);
    void (^onSync)(id<EHEngineView> view, NSString *text, void (^reply)(EHIPCPayload *));
    void (^onDialog)(id<EHEngineView> view, void (^decision)(BOOL));
    void (^onOpen)(id<EHEngineView> view);
    void (^onMenu)(id<EHEngineView> view);
    void (^onNavigate)(id<EHEngineView> view, void (^decision)(EHPolicy));
    EHPolicy forResponse;                         // what decideResponse: is answered
    void (^onChoose)(id<EHEngineView> view, NSDictionary *options, void (^decision)(NSArray *));
    BOOL intercepts;                              // whether requests below holds what the engine asks and says of them
    NSMutableArray *requests;                     // @[stage, details]
    NSMutableArray *loads;                        // "start 1": an event of a load, and its eventLoadNumber
    void (^onStage)(id<EHEngineView> view, NSString *stage);
    NSURLRequest *(^onRequest)(id<EHEngineView> view, NSURLRequest *request, NSString *stage, NSDictionary *details);
}
- (NSUInteger)count:(NSString *)event;
- (NSArray *)stagesOf:(NSString *)url;
- (NSDictionary *)detailsOf:(NSString *)stage url:(NSString *)url;
@end

// One that leaves out what a delegate may leave out: with WebKit1, nothing is then asked while a page loads
@interface PlainHost : Host
@end

// A drag over the page, with a pasteboard of its own
@interface Drag : NSObject { @public NSPasteboard *pasteboard; }
@end
// What WKWebView also asks of a drag
@interface FullDrag : Drag
@end

// platform: +[NSPrintOperation printOperationWithView:] gives a private subclass with a runOperation of its own, so only
//           replacing the operation itself keeps a print panel off the screen, and a job out of the printer
@interface FakePrint : NSObject
@end

// The engine's delegate
@interface Owner : NSObject <EHEngineDelegate> {
@public
    NSMutableArray *schemeRequests;
    id<EHEngineDownloadDelegate> fetcher;   // given to each download the engine starts
    id<EHEngineDownload> download;          // the last of those, and its view
    id<EHEngineView> from;
    int started;
    BOOL askedOnMain;                       // whether any of schemeRequests came on the main thread
}
@end

// Records what one download reports, and says where it goes
@interface Fetcher : NSObject <EHEngineDownloadDelegate> {
@public
    NSMutableArray *events;    // each once, however often it comes
    NSString *path, *name;
    BOOL overwrite, holds;     // holds: the decision is kept in "later"
    void (^later)(NSString *, BOOL);
    void (^onDecide)(id<EHEngineDownload> download);
    NSURLResponse *response;
    unsigned long long bytes;
    NSError *failure;
}
- (BOOL)ended;
@end

static NSString *const kBase = @"http://unit.invalid/";   // named by the pages, and never fetched
extern NSMutableArray *gPrinted;         // what was asked of the print operation
extern NSArray *gPanelURLs;              // what the open panel gives; nil: it is cancelled

// spec: electron/runtime/js/world-preload.js -- a preload as an app writes one, so that it does the same on either engine. It
//       leaves `unit` in the page:
//         send(TEXT), and sendSync(TEXT), which gives null if there is no answer
//         got()          the texts that gForms->push sent to this document, joined
//         pathFor(FILE)  webUtils.getPathForFile
extern NSString *const kUnit;

EHPreloadScript *preloadScript(NSString *source);
id<EHEngineView> viewWith(Host *host, NSInteger viewId, NSArray *scripts);   // EHPreloadScripts, and nothing of the case's own beside them
id<EHEngineView> viewFor(Host *host, NSInteger viewId, NSString *preload);   // preload: one script, or nil
id<EHEngineView> unitView(Host *host, NSInteger viewId, NSString *more);     // with kUnit, and then more in the same script
NSArray *preloads(NSArray *sources);     // EHPreloadScripts, with what the runtime needs before them
NSString *served(NSString *path);
void begin(id<EHEngineView> view, NSString *name, NSString *html);
void load(Host *host, id<EHEngineView> view, NSString *name, NSString *html);
NSString *value(id<EHEngineView> view, NSString *script);
void quiet(Host *host, id<EHEngineView> view);
void show(Host *host, id<EHEngineView> view, NSString *url);
NSURLRequest *requestFor(NSString *url);
NSString *silentURL(int *listening);
NSString *nobodysURL(void);
Fetcher *fetcherTo(NSString *file);
NSString *datedFile(NSString *place, NSString *text, time_t modified);
NSMutableURLRequest *fetchRequest(NSString *name);
id<EHEngineDownload> fetch(NSString *name, Fetcher *fetcher);
NSData *wholeFile(void);
NSData *fileAt(NSString *path);
void useCookies(void);
NSView *destination(NSView *view);        // the first at or under this one that takes a drag
