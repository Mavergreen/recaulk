// spec: electron/runtime/host/EHEngine.h, EHMainProcess.h -- an engine and a main process that do nothing but write down
//       what the host asks of them, for a test to drive the host with. No WebKit, nothing shown.
//
// "calls" holds one string for each call, in order; give them all one array to see the order between them. What a call
// answers is in the properties beside it. A test sends an event by calling the view's delegate itself, as the engine would.
// late: a completion comes on the main run loop's next turn, not before the call returns. close gives the ones that wait
// their empty answer, once.
#import "EHEngine.h"
#import "EHMainProcess.h"

NSString *standInText(id value);   // one line, a dictionary's keys sorted, a boolean and a number told apart

@interface StandInDownload : NSObject <EHEngineDownload>
- (id)initWithURL:(NSString *)url calls:(NSMutableArray *)calls;
@end

@interface StandInStore : NSObject <EHEngineDataStore>
@property (retain) NSMutableArray *calls;
@property BOOL late;
@property (copy) NSArray *cookies;
@property unsigned long long cacheSize;
@end

@interface StandInView : NSObject <EHEngineView>
@property (retain) NSMutableArray *calls;
@property BOOL late;
@property (copy) NSArray *entries;                   // the history's URLs; at: which one is shown
@property NSInteger at;
@property (retain) EHIPCPayload *result;             // evaluate:'s
@property BOOL found, printed, dragsWindow;
@property (retain) NSBitmapImageRep *image;
@property (retain) NSData *pdf;
@property (retain) NSColor *edgeColor;               // as it is when edgeColorWithCompletion: is called
@property NSInteger eventLoadNumber;                 // for a test to set round an event
@end

@interface StandInEngine : NSObject <EHEngine>
- (id)initWithCalls:(NSMutableArray *)calls;
@property (readonly) NSMutableArray *calls;
@property (nonatomic) BOOL late;                     // also of the store, and of each view it makes from now on
@property (readonly) StandInStore *store;            // for every partition
@property (readonly) StandInView *lastView;
@end

@interface StandInMainProcess : NSObject <EHMainProcess>
@property (retain) NSMutableArray *calls;
@property BOOL late;                                 // sendSyncMessage:'s reply and stopWithCompletion:'s completion
@property (copy) id (^answer)(NSString *method, NSDictionary *payload);   // callSync:'s; nil gives nil
@property (retain) EHIPCPayload *syncReply;
@end
