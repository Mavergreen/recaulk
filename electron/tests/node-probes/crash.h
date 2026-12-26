// spec: verify.py "THE LOG FORMAT", n5 -- one deliberate crash, for the addon and for a program without libnode. It says when,
//       on stdout, just before, and what may decide which thread the crash report blames (it was not this one in run A2):
//       who handles SIGSEGV and SIGBUS, and which thread this is
#ifndef NODE_PROBES_CRASH_H
#define NODE_PROBES_CRASH_H
#include <dlfcn.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include "clock.h"
#include "guest.h"

static void say_handler(const char *name, int signal) {
    char line[512];
    struct sigaction act;
    Dl_info of;
    const void *handler;
    if (sigaction(signal, NULL, &act) != 0) return;
    handler = act.sa_flags & SA_SIGINFO ? (const void *)act.sa_sigaction : (const void *)act.sa_handler;
    if (!handler || !dladdr(handler, &of)) memset(&of, 0, sizeof of);
    snprintf(line, sizeof line, "before the crash: %s goes to %p, %.120s in %.200s, flags 0x%x\n", name, handler,
             of.dli_sname ? of.dli_sname : handler ? "no symbol" : "the default", of.dli_fname ? of.dli_fname : "no image",
             (unsigned)act.sa_flags);
    (void)write(1, line, strlen(line));
}

static void crash_now(void) {
    char line[128];
    uint64_t thread = 0;
    only_in_the_guest();
    say_handler("SIGSEGV", SIGSEGV);
    say_handler("SIGBUS", SIGBUS);
    pthread_threadid_np(NULL, &thread);
    snprintf(line, sizeof line, "before the crash: thread %llu%s\n", (unsigned long long)thread, pthread_main_np() ? ", the main one" : "");
    (void)write(1, line, strlen(line));
    snprintf(line, sizeof line, "crash %.3f\n", probe_now());
    (void)write(1, line, strlen(line));
    *(volatile int *)16 = 1;
}
#endif
