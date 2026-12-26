// The app's main process as a Node child on fd 3. The child's exit status is always unknown: the host never
// waits for it. A synchronous message is always answered before it returns.
#import "EHMainProcess.h"

@interface EHChildMainProcess : NSObject <EHMainProcess>
// The libraries are loaded into Node ahead of its addons.
- (id)initWithNodePath:(NSString *)nodePath insertLibraries:(NSArray *)paths;
// For tests: Node is whoever holds the other end. startWithEntry:environment:error: spawns nothing, and starts reading.
- (id)initWithFileDescriptor:(int)fd;
// Of a page's message, in characters: 2^28. A longer one is dropped, or answered with an error if the page waits. Our own
// JavaScript in the page refuses it before that (renderer.js encodeEnvelope). A test sets a shorter one.
@property NSUInteger messageLimit;
@end
