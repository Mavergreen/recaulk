// spec: run-probes.sh -- wkprobe --mode NAME --origin-a URL --origin-b URL --out FILE runs one mode in its own
//       process and writes its report to FILE; exit 0 whenever it wrote one, 2 on a usage error or a mode the
//       table below does not list. A mode still running after 40 s is reported incomplete.
#import <Cocoa/Cocoa.h>
#import <stdio.h>
#import "report.h"
#import "wk.h"

// The harness is alive: the process started, reached the main run loop and can report.
static void selftest(NSURL *originA, NSURL *originB) {
    reportCheck(@"alive", @YES, nil);
    reportFinish(@"ok", nil);
}

// Each mode ends in reportFinish. tests/electron/probes-build.sh reads the names between the two markers.
static const struct {
    NSString *name;
    void (*run)(NSURL *originA, NSURL *originB);
} modes[] = {
// modes begin
    {@"selftest", selftest},
// modes end
};

static int usage(void) {
    fprintf(stderr, "usage: wkprobe --mode NAME --origin-a URL --origin-b URL --out FILE\n");
    return 2;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        NSMutableDictionary *args = [NSMutableDictionary dictionary];
        for (int i = 1; i + 1 < argc; i += 2)
            [args setObject:[NSString stringWithUTF8String:argv[i + 1]]
                     forKey:[NSString stringWithUTF8String:argv[i]]];
        NSString *mode = [args objectForKey:@"--mode"], *out = [args objectForKey:@"--out"];
        NSString *a = [args objectForKey:@"--origin-a"], *b = [args objectForKey:@"--origin-b"];
        if (argc != 9 || !mode || !out || !a || !b) return usage();
        size_t m = 0;
        while (m < sizeof modes / sizeof modes[0] && ![modes[m].name isEqualToString:mode]) m++;
        if (m == sizeof modes / sizeof modes[0]) return usage();

        reportBegin(mode, out);
        // Off the main queue, so a mode that blocks the main thread is still reported.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_SEC),
                       dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            reportFinish(@"incomplete", @"timeout");
        });
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        NSURL *originA = [NSURL URLWithString:a], *originB = [NSURL URLWithString:b];
        dispatch_async(dispatch_get_main_queue(), ^{
            modes[m].run(originA, originB);
        });
        [NSApp run];
    }
    // The run loop ended with no mode having reported.
    return 1;
}
