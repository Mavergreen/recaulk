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
// A command for which the app waits must be replied to before this returns; only one that it sent with "call" may be replied
// to later.
- (void)mainProcess:(id<EHMainProcess>)process didReceiveCommand:(NSString *)method
            payload:(NSDictionary *)payload reply:(EHReply)reply;
- (void)mainProcess:(id<EHMainProcess>)process deliverMessage:(EHIPCPayload *)message
             toView:(NSInteger)viewId frame:(EHFrameRef *)frame;       // nil: the sender named no document
- (void)mainProcess:(id<EHMainProcess>)process didExitWithStatus:(int)status;   // EHExitStatusUnknown from the child
@end

@protocol EHMainProcess <NSObject>
@property (assign) id<EHMainProcessDelegate> delegate;
// values: what our JavaScript is told of the app and of itself, in JSON's types, by bootstrap.js's names. They are for it alone, and
// never in an environment: what the app starts may be another converted app, and would take them for its own.
- (BOOL)startWithEntry:(NSString *)entry values:(NSDictionary *)values error:(NSError **)error;
// Neither emit: nor sendMessage: runs JavaScript before returning. Both are delivered in order, and not while the app is
// inside a blocking host call. A command that the app posts in answer is executed on a later turn, or inside a later
// callSync:; never before emit: returns, if that was called on the main thread.
- (void)emit:(NSString *)name payload:(NSDictionary *)payload;                      // any thread
// Waits for the app's answer, executing the commands that arrive meanwhile: any of them may close a window, end a load
// or cancel a download the caller was working on.
// - nil on timeout, on exit, and when the app's handler failed. A handler must not give a promise: a child process waits for
//   it, and in the host's own process it gives nil. A caller must be right either way.
// - The timeout holds only where the handler can be left running, as in a child process. In the host's own process the call
//   ends when the handler returns.
// - Every command that the app sent before its answer has been executed by the time this returns, except one that waits for a
//   person, which may still be queued.
// - An engine's completions don't come while this waits, so an answer must not depend on one.
// - It may enter JavaScript that is already running, as when a page load that a command started asks a listener.
- (id)callSync:(NSString *)method payload:(NSDictionary *)payload timeout:(NSTimeInterval)timeout;
- (void)sendMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame;
// The reply may come before this returns, or on a later turn; nil when the message could not be read. Waiting for it can
// execute commands, as in callSync:.
- (void)sendSyncMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame timeout:(NSTimeInterval)timeout
                  reply:(void (^)(EHIPCPayload *reply))reply;
// Asks the process to exit. The delegate is then not told of the exit; the completion is.
- (void)stopWithCompletion:(void (^)(int status))completion;
@end
