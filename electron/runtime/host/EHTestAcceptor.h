// It lets the app do all that it asks, for the host that runs electron/upstream's suites, which has no receipt. main.m is the
// only one to name it (tests/electron/seams.sh), and it is no file of the core's.
#import "EHAcceptor.h"

@interface EHTestAcceptor : NSObject <EHAcceptor>
@end
