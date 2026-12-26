// spec: run_node_probes.py GUEST -- a program that crashes, or that tells another app to quit, does so in the disposable guest alone
#ifndef NODE_PROBES_GUEST_H
#define NODE_PROBES_GUEST_H
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static inline void only_in_the_guest(void) {
    if (access("/usr/local/sbin/guest-macosx-shutdown", X_OK) == 0) return;
    fprintf(stderr, "node-probes: only in a disposable mavericks-vm guest\n");
    exit(71);
}
#endif
