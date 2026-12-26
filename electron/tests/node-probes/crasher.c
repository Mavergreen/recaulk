// platform: macOS-only
// spec: crash.h -- the addon's crash in a process with no libnode, for guest runs only
#include "crash.h"

int main(void) {
    crash_now();
    return 0;
}
