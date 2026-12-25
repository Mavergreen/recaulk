// The app's main process as a Node child on fd 3. Under it a message for a page names no document, and the child's exit
// status is always unknown: the host never waits for it. A synchronous message is always answered before it returns, and
// a command sent before a callSync:'s answer may still run after callSync: has returned.
#import "EHMainProcess.h"

@interface EHChildMainProcess : NSObject <EHMainProcess>
// The libraries are loaded into Node ahead of its addons.
- (id)initWithNodePath:(NSString *)nodePath insertLibraries:(NSArray *)paths;
// For tests: Node is whoever holds the other end. startWithEntry:environment:error: spawns nothing, and starts reading.
- (id)initWithFileDescriptor:(int)fd;
@end
