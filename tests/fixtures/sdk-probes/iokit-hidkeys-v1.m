#import <IOKit/hid/IOHIDKeys.h>
static const char *const probe[] = {
    kIOHIDTransportUSBValue, kIOHIDTransportBluetoothValue, kIOHIDTransportI2CValue, kIOHIDTransportSPIValue
};
const char *probeTransport(unsigned i) { return i < 4 ? probe[i] : kIOHIDTransportKey; }
