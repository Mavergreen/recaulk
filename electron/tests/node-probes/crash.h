// spec: verify.py "THE LOG FORMAT", n5 -- one deliberate crash, for the addon and for a program without libnode. It says when,
//       on stdout, just before
#ifndef NODE_PROBES_CRASH_H
#define NODE_PROBES_CRASH_H
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include "clock.h"
#include "guest.h"

static void crash_now(void) {
    char line[64];
    only_in_the_guest();
    snprintf(line, sizeof line, "crash %.3f\n", probe_now());
    (void)write(1, line, strlen(line));
    *(volatile int *)16 = 1;
}
#endif
