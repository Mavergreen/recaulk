#import "EHIPCPayload+Wire.h"

@implementation EHIPCPayload {
    id _wire;
}

+ (EHIPCPayload *)payloadWithWire:(id)wire {
    EHIPCPayload *payload = [[[self alloc] init] autorelease];
    payload->_wire = [wire retain];   // not copy: a page can pass its bridge an object that has none
    return payload;
}

- (void)dealloc { [_wire release]; [super dealloc]; }

- (id)wire { return [[_wire retain] autorelease]; }

@end
