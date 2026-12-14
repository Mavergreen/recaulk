/* dlopens an image, dlcloses it, and says whether it is still loaded:
 *   objc_dlclose_host IMAGE           prints "loaded" or "unloaded"
 *   objc_dlclose_host IMAGE timer     then calls +[NSTimer timerWithTimeInterval:repeats:block:], whose IMP the
 *                                     image added, and prints "timer ok"
 *   objc_dlclose_host IMAGE preset    first gives NSTimer both timer-group methods itself, as a macOS that has them
 *                                     does, so the image's group adds nothing */
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

/* the image dyld lists at path, by its real path */
static int listed(const char *path) {
    char want[PATH_MAX];
    if (!realpath(path, want)) return 0;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        char got[PATH_MAX];
        const char *n = _dyld_get_image_name(i);
        if (n && realpath(n, got) && !strcmp(got, want)) return 1;
    }
    return 0;
}

static id host_timer(id self, SEL _cmd, double interval, BOOL repeats, id block) {
    (void)self; (void)_cmd; (void)interval; (void)repeats; (void)block;
    return nil;
}

int main(int argc, char **argv) {
    if (argc < 2) { puts("usage: objc_dlclose_host IMAGE [timer]"); return 2; }
    alarm(30);
    if (argc > 2 && !strcmp(argv[2], "preset")) {
        Class meta = object_getClass(objc_getClass("NSTimer"));
        if (!class_addMethod(meta, sel_registerName("timerWithTimeInterval:repeats:block:"), (IMP)host_timer, "@36@0:8d16c24@28")
            || !class_addMethod(meta, sel_registerName("scheduledTimerWithTimeInterval:repeats:block:"), (IMP)host_timer,
                                "@36@0:8d16c24@28")) {
            puts("FAIL: the host could not give NSTimer the timer methods");
            return 1;
        }
    }
    void *h = dlopen(argv[1], RTLD_LOCAL | RTLD_NOW);
    if (!h) { printf("FAIL: dlopen %s: %s\n", argv[1], dlerror()); return 1; }
    int (*marker)(void) = (int (*)(void))dlsym(h, "image_marker");
    if (!marker || marker() != 42 || !listed(argv[1])) { puts("FAIL: the image is not as built"); return 1; }
    if (dlclose(h)) { printf("FAIL: dlclose: %s\n", dlerror()); return 1; }
    int noload = dlopen(argv[1], RTLD_LOCAL | RTLD_NOLOAD) != NULL;
    Dl_info info;
    int mapped = dladdr((const void *)marker, &info) != 0;
    int still = listed(argv[1]);
    if (noload != still || mapped != still) {
        printf("FAIL: RTLD_NOLOAD %d, dladdr %d and dyld's list %d disagree\n", noload, mapped, still);
        return 1;
    }
    puts(still ? "loaded" : "unloaded");
    fflush(stdout);
    if (argc > 2 && !strcmp(argv[2], "timer")) {
        @autoreleasepool {
            __block int ran = 0;
            void (^block)(NSTimer *) = ^(NSTimer *timer) { (void)timer; ran = 1; };
            /* sent by name: 10.9's SDK does not declare it */
            NSTimer *t = ((NSTimer *(*)(id, SEL, NSTimeInterval, BOOL, id))(void (*)(void))objc_msgSend)(
                [NSTimer class], sel_registerName("timerWithTimeInterval:repeats:block:"), 0.001, NO, block);
            [[NSRunLoop currentRunLoop] addTimer:t forMode:NSDefaultRunLoopMode];
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
            if (!ran) { puts("FAIL: the timer did not fire"); return 1; }
        }
        puts("timer ok");
    }
    return 0;
}
