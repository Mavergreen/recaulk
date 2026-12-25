// A value on its way between a page and the app. The host carries it and never looks inside: how it is written down is
// for the engine and the main process alone, in EHIPCPayload+Wire.h.
#import <Foundation/Foundation.h>

@interface EHIPCPayload : NSObject
@end
