// platform: macOS-only
// spec: verify.py "THE LOG FORMAT", n7 control_denials -- a program that asks for the window server, run under the sandbox
//       profile that denies it, so that the log is seen to hold a denial
//   usage: ask lookup NAME    asks launchd for the service only, and connects to nothing
//          ask draw           asks as a program that draws does, through CoreGraphics
#include <dlfcn.h>
#include <servers/bootstrap.h>
#include <mach/mach.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    mach_port_t port = MACH_PORT_NULL;
    if (argc == 3 && strcmp(argv[1], "lookup") == 0) {
        kern_return_t got = bootstrap_look_up(bootstrap_port, argv[2], &port);
        printf("%s: %d\n", argv[2], got);
        return 0;
    }
    if (argc == 2 && strcmp(argv[1], "draw") == 0) {
        void *graphics = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_NOW);
        uint32_t (*display)(void) = NULL;
        if (graphics) *(void **)&display = dlsym(graphics, "CGMainDisplayID");
        printf("display: %u\n", display ? display() : 0);
        return 0;
    }
    return 2;
}
