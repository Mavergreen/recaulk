// The wire form of a value, for the two ends that write and read it. tests/electron/seams.sh lists who may import this.
#import "EHIPCPayload.h"

@interface EHIPCPayload (Wire)
+ (EHIPCPayload *)payloadWithWire:(id)wire;   // stage 1: an NSString. Stage 2 may use NSData or a plist
- (id)wire;                                   // a message or sync reply: JSON text, spliced as it is
@end                                          // an evaluate: result: any string, sent out as a JSON string
