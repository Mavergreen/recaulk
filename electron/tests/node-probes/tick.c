// platform: macOS-only -- CoreFoundation
// spec: verify.py "THE LOG FORMAT", CONTROL and jitter -- a 50 ms run-loop timer in a process of its own, with no window, no
//       Node and nothing else to do
//   usage: tick OUT    until SIGTERM, or 20 minutes; then writes the time of each fire to OUT, a line each, in ms
#include <CoreFoundation/CoreFoundation.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include "clock.h"

enum { MOST = 20 * 60 * 20 };
static double fires[MOST];
static int count;
static volatile sig_atomic_t ended;

static void end(int signal) { (void)signal; ended = 1; }
static void fire(CFRunLoopTimerRef timer, void *info) {
    (void)timer, (void)info;
    if (count < MOST) fires[count++] = probe_now();
    if (ended || count == MOST) CFRunLoopStop(CFRunLoopGetCurrent());
}

int main(int argc, char **argv) {
    char part[4096];
    FILE *out;
    int i;
    if (argc != 2) return 2;
    signal(SIGTERM, end);
    CFRunLoopAddTimer(CFRunLoopGetCurrent(),
                      CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent(), 0.05, 0, 0, fire, NULL), kCFRunLoopDefaultMode);
    CFRunLoopRun();
    snprintf(part, sizeof part, "%s.part", argv[1]);
    if (!(out = fopen(part, "w"))) return 1;
    for (i = 0; i < count; i++) fprintf(out, "%.3f\n", fires[i]);
    return fclose(out) != 0 || rename(part, argv[1]) != 0;
}
