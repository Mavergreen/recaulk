// The app's main process, as the host sees it: something that runs the app's JavaScript, takes events and messages, and
// sends commands. Main thread only, unless marked. A block named "completion" or "reply" is called exactly once.
#import <Foundation/Foundation.h>
#import "EHEngine.h"
#import "EHIPCPayload.h"

@protocol EHMainProcess;
typedef void (^EHReply)(id result, NSString *error);   // copy it to reply after returning; a second call does nothing

enum { EHExitStatusUnknown = -1 };
extern NSString *const EHMainProcessWaitMode;   // a run loop mode serviced by a blocking call

@protocol EHMainProcessDelegate <NSObject>
// An exception raised before this returns becomes the error "Name: reason", in place of any reply already made.
- (void)mainProcess:(id<EHMainProcess>)process didReceiveCommand:(NSString *)method
            payload:(NSDictionary *)payload reply:(EHReply)reply;      // may reply after returning
- (void)mainProcess:(id<EHMainProcess>)process deliverMessage:(EHIPCPayload *)message
             toView:(NSInteger)viewId frame:(EHFrameRef *)frame;       // nil: the sender named no document
- (void)mainProcess:(id<EHMainProcess>)process didExitWithStatus:(int)status;   // EHExitStatusUnknown from the child
@end

@protocol EHMainProcess <NSObject>
@property (assign) id<EHMainProcessDelegate> delegate;
- (BOOL)startWithEntry:(NSString *)entry environment:(NSDictionary *)environment error:(NSError **)error;
// Neither emit: nor sendMessage: runs JavaScript before returning. Both are delivered in order, and not while the app is
// inside a blocking host call.
- (void)emit:(NSString *)name payload:(NSDictionary *)payload;                      // any thread
// Waits for the app's answer, executing the commands that arrive meanwhile: any of them may close a window, end a load
// or cancel a download the caller was working on. nil on timeout or exit. Whether every command sent before the answer
// has been executed by then is up to the implementation.
- (id)callSync:(NSString *)method payload:(NSDictionary *)payload timeout:(NSTimeInterval)timeout;
- (void)sendMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame;
// The reply may come before this returns, or on a later turn; nil when the message could not be read. Waiting for it can
// execute commands, as in callSync:.
- (void)sendSyncMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame timeout:(NSTimeInterval)timeout
                  reply:(void (^)(EHIPCPayload *reply))reply;
// Asks the process to exit. The delegate is then not told of the exit; the completion is.
- (void)stopWithCompletion:(void (^)(int status))completion;
@end
