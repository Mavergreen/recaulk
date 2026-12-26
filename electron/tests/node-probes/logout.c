// platform: macOS-only
// spec: verify.py "THE LOG FORMAT", n3 logout -- the quit event that loginwindow sends an app as the user logs out, with
//       its reason. That loginwindow's is the same is UNVERIFIED; a real logout would end the session the other probes need
//   usage: logout PID
#include "guest.h"

#include <ApplicationServices/ApplicationServices.h>
#include <Carbon/Carbon.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    AEAddressDesc target;
    AppleEvent event, reply;
    OSType reason = kAEReallyLogOut;
    pid_t pid;
    OSStatus failed;
    if (argc != 2) return 2;
    only_in_the_guest();
    pid = atoi(argv[1]);
    failed = AECreateDesc(typeKernelProcessID, &pid, sizeof pid, &target);
    if (!failed) failed = AECreateAppleEvent(kCoreEventClass, kAEQuitApplication, &target, kAutoGenerateReturnID,
                                             kAnyTransactionID, &event);
    // AERegistry.h calls it a parameter; apps read it as an attribute. Which loginwindow writes is UNVERIFIED, so both
    if (!failed) failed = AEPutAttributePtr(&event, kAEQuitReason, typeType, &reason, sizeof reason);
    if (!failed) failed = AEPutParamPtr(&event, kAEQuitReason, typeType, &reason, sizeof reason);
    if (!failed) failed = AESendMessage(&event, &reply, kAENoReply, kAEDefaultTimeout);
    if (failed) fprintf(stderr, "logout: %d\n", (int)failed);
    return failed != 0;
}
