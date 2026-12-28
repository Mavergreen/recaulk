// spec: electron/runtime/host/EHEngine.h, EHMainProcess.h -- an engine and a main process that do nothing but write down
//       what the host asks of them, for a test to drive the host with. No WebKit, nothing shown.
//
// "calls" holds one string for each call, in order; give them all one array to see the order between them. What a call
// answers is in the properties beside it. A test sends an event by calling the view's delegate itself, as the engine would.
// late: a completion comes on the main run loop's next turn, not before the call returns. close gives the ones that wait
// their empty answer, once.
//
// spec: EHEngine.h loadURL:number: -- the view ends each load with a number once. By itself it ends, a turn later, one whose
// address isn't valid, and one that stop or another loadURL: replaces. A test starts and ends the others; closed, it ends none.
#import "EHEngine.h"
#import "EHMainProcess.h"

NSString *standInText(id value);   // one line, a dictionary's keys sorted, a boolean and a number told apart

@interface StandInDownload : NSObject <EHEngineDownload>
- (id)initWithURL:(NSString *)url calls:(NSMutableArray *)calls;
@property BOOL late;                                 // cancelWithResumeData:'s completion
@property (retain) NSData *resumeData;               // and what it gives
@end

@interface StandInStore : NSObject <EHEngineDataStore>
@property (retain) NSMutableArray *calls;
@property BOOL late;
@property (copy) NSArray *cookies;
@property unsigned long long cacheSize;
@property (readonly) StandInDownload *lastDownload;
@property (copy) NSString *name;                     // what its calls are written down as: "store", or "store " and its partition
@property (copy) void (^observer)(NSDictionary *change);
@property BOOL makesNoDownload;
@property (copy) NSString *cookieError;                // setCookie:completion:'s
@end

@interface StandInView : NSObject <EHEngineView>
@property (retain) NSMutableArray *calls;
@property BOOL late;
@property (copy) NSArray *entries;                   // the history's URLs; at: which one is shown
@property NSInteger at;
@property (retain) EHIPCPayload *result;             // evaluate:'s
@property (retain) NSError *failure;                 // evaluate:'s too, if there is one
@property (readonly) StandInStore *dataStore;        // what it was made with
@property (readonly) NSDictionary *webPreferences;   // and these
@property BOOL found, printed, dragsWindow;
@property BOOL stays;                                // its page prevents its beforeunload
@property (retain) NSBitmapImageRep *image;
@property (retain) NSData *pdf;
@property (copy) NSString *shownDocument;            // documentId; nil, as WebKit1's, until a test sets it
@property (retain) NSColor *edgeColor;               // as it is when edgeColorWithCompletion: is called
// Each tells the delegate at once, with this number. Raises for a load that has ended or never began, and for a second start; 0
// is one that the page began. finish: and move: (to a place in the page) name the load's own address, or url for 0.
- (void)start:(NSInteger)number;
- (void)finish:(NSInteger)number url:(NSString *)url;
- (void)move:(NSInteger)number url:(NSString *)url;
- (void)fail:(NSInteger)number url:(NSString *)url code:(NSInteger)code;
@end

@interface StandInEngine : NSObject <EHEngine>
@property BOOL reportsParsing;               // NO at first, as WebKit1's
- (id)initWithCalls:(NSMutableArray *)calls;
@property (readonly) NSMutableArray *calls;
@property (nonatomic) BOOL late;                     // also of the store, and of each view it makes from now on
@property (readonly) StandInStore *store;            // for every partition, as WebKit1's
@property BOOL keepsApart;                           // or for the default session only: each other partition has its own
@property (copy) NSString *refused;                  // the partition that it can't keep apart
@property BOOL makesNone;                            // no view
- (StandInStore *)storeOf:(NSString *)partition;
@property (readonly) StandInView *lastView;
@end

@interface StandInMainProcess : NSObject <EHMainProcess>
@property (retain) NSMutableArray *calls;
@property BOOL late;                                 // sendSyncMessage:'s reply and stopWithCompletion:'s completion
@property (copy) id (^answer)(NSString *method, NSDictionary *payload);   // callSync:'s; nil gives nil
@property (retain) EHIPCPayload *syncReply;
@end
