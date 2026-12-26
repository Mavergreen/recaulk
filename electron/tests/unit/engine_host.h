// What the engine tests share: the host's end of an engine, which records what it is told, and the helpers of the cases.
#import <objc/runtime.h>
#import "EHEngine.h"
#import "EHIPCPayload+Wire.h"

// why: for a case of one engine only
typedef struct { const char *name; void (*run)(void); unsigned engines; const char *why; } EHCase;
enum { ON_WEBKIT1 = 1, ON_WK = 2, ON_BOTH = 3, NEEDS_NO_ENGINE = 4 };

extern id<EHEngine> gEngine;             // makeTestEngine's
id<EHEngine> makeTestEngine(void);       // the one that the program was asked for; nil: there is none yet
id<EHEngine> makeWebKit1Engine(void);
id<EHEngine> makeWKEngine(void);
// Before anything could reach the user's cookies or keychain. drawing: WebKit1's engine is the one under test.
BOOL prepareWebKit1(BOOL drawing);

extern NSString *gServer, *gDirectory;   // slow_server.py's address, and this program's own directory
extern const char *gCase;
extern int gFailures;
extern char gFirstFailure[];             // of this case
extern const char *gNotRun;              // why the case did nothing
extern const char *gNoPass;              // why no case after this one can run
extern BOOL gDefers;                     // RECAULK_ENGINE_DEFER=1

void checkFailed(const char *file, int line, const char *what, NSString *details);
#define CHECK(condition, ...) \
    do { if (!(condition)) checkFailed(__FILE__, __LINE__, #condition, [NSString stringWithFormat:@"" __VA_ARGS__]); } while (0)

BOOL turn(NSTimeInterval seconds, BOOL (^done)(void));   // runs the loop until done, or for so long. NO: it never was
BOOL waitFor(BOOL (^done)(void));        // the same for at most 10 s, after which the case has failed
void settle(void);

// Records what one view reports. A block, where there is one, answers or acts for the host.
@interface Host : NSObject <EHEngineViewDelegate> {
@public
    NSMutableArray *events, *messages, *frames;   // names; wires; EHFrameRefs
    NSString *finishedURL, *failedURL;
    NSError *failure;
    NSString *openURL;
    BOOL openViaLink;
    NSArray *files;
    void (^onMessage)(id<EHEngineView> view, NSString *wire);
    void (^onStart)(id<EHEngineView> view);
    void (^onFinish)(id<EHEngineView> view);
    void (^onSync)(id<EHEngineView> view, NSString *wire, void (^reply)(EHIPCPayload *));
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

// One that leaves out what a delegate may leave out
@interface PlainHost : Host
@end

// A drag over the page, with a pasteboard of its own
@interface Drag : NSObject { @public NSPasteboard *pasteboard; }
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

id<EHEngineView> viewFor(Host *host, NSInteger viewId, NSString *preload);
NSString *served(NSString *path);
void begin(id<EHEngineView> view, NSString *name, NSString *html);
void load(Host *host, id<EHEngineView> view, NSString *name, NSString *html);
NSString *value(id<EHEngineView> view, NSString *script);
NSString *valueInWebView(NSView *webView, NSString *script);
EHIPCPayload *payload(NSString *wire);
void quiet(Host *host, id<EHEngineView> view);
void show(Host *host, id<EHEngineView> view, NSString *url);
NSURLRequest *requestFor(NSString *url);
NSString *silentURL(int *listening);
NSString *nobodysURL(void);
Fetcher *fetcherTo(NSString *file);
NSMutableURLRequest *fetchRequest(NSString *name);
id<EHEngineDownload> fetch(NSString *name, Fetcher *fetcher);
NSData *wholeFile(void);
NSData *fileAt(NSString *path);
void useCookies(void);
