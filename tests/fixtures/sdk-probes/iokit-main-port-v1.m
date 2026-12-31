#import <IOKit/IOKitLib.h>
kern_return_t probe(mach_port_t *port) { return IOMainPort(MACH_PORT_NULL, port); }
