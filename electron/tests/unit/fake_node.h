// spec: electron/runtime/js/channel.js -- the Node end of the host's channel, for a unit program to play
#import <Foundation/Foundation.h>

@interface FakeNode : NSObject
// Reads frames from the descriptor on a thread of its own and gives each to the handler there.
+ (FakeNode *)nodeWithFileDescriptor:(int)fd handler:(void (^)(FakeNode *node, NSDictionary *frame))handler;
- (void)command:(NSString *)method payload:(NSDictionary *)payload;   // the host answers it with a "res" whose id is 1
- (void)answer:(id)callId with:(id)result;
@end
