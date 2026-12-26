#include "EHRefusal.h"
#include "EHJSON.h"

#include <errno.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>
#include <sysexits.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>

enum { MaxLine = 2048, StderrSeconds = 5, SyslogTries = 200, SyslogMicroseconds = 10000 };

// platform: a pipe that poll says can be written takes at least PIPE_BUF bytes, which is 512 on 10.9, without waiting
static void say(const char *line, size_t left) {
    time_t end = time(NULL) + StderrSeconds;
    while (left) {
        struct pollfd p = {.fd = STDERR_FILENO, .events = POLLOUT};
        int ready = poll(&p, 1, 200);
        if (time(NULL) > end || (ready < 0 && errno != EINTR)) return;
        if (ready <= 0) continue;
        ssize_t n = p.revents & POLLOUT ? write(STDERR_FILENO, line, left < 512 ? left : 512) : -1;
        if (n <= 0) return;
        line += n;
        left -= (size_t)n;
    }
}

static char logged[MaxLine];
static atomic_int isLogged;

static void *log_(void *unused) {
    syslog(LOG_USER | LOG_ERR, "%s", logged);
    isLogged = 1;
    return unused;
}

int EHRefuse(const char *subject, const char *why, int dialog) {
    static atomic_flag begun = ATOMIC_FLAG_INIT;
    char line[MaxLine];
    EHRefused(line, sizeof line - 1, "recaulk-electron: %s: %s", subject, why && *why ? why : "unknown error");
    int first = !atomic_flag_test_and_set(&begun);
    pthread_t thread;
    // platform: syslog(3) can wait on a stuck syslogd for ever, so it gets a thread that may be left behind
    if (first) {
        memcpy(logged, line, sizeof line);
        first = !pthread_create(&thread, NULL, log_, NULL);
        if (first) pthread_detach(thread);
    }
    size_t n = strlen(line);
    line[n] = '\n';
    signal(SIGPIPE, SIG_IGN);
    say(line, n + 1);
    line[n] = 0;
    static atomic_flag shown = ATOMIC_FLAG_INIT;
    if (dialog && !atomic_flag_test_and_set(&shown)) EHDialog(line + strlen("recaulk-electron: "));
    for (int i = 0; first && !isLogged && i < SyslogTries; i++) usleep(SyslogMicroseconds);
    return EX_CONFIG;
}
