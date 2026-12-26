// spec: launch.c, facts.h, poster.m -- these programs open windows, post clicks and keep data on disk: the disposable guest alone may run
//       them, whatever the environment says
#ifndef STAGE2_GUEST_H
#define STAGE2_GUEST_H
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static inline void only_in_the_guest(void) {
    if (access("/usr/local/sbin/guest-macosx-shutdown", X_OK) == 0) return;
    fprintf(stderr, "stage2: only in a disposable mavericks-vm guest\n");
    exit(71);
}
#endif
