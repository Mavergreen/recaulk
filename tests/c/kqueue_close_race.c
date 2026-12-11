/*
 * spec: README.md "Closing a socket" -- closing or dup2ing over a kqueue-registered character device
 * (PTY from /dev/ptmx) while another thread polls the same kqueue must not panic 10.9.5's kernel.
 *   usage: kqueue_close_race kevent|kevent64 ITERATIONS
 */
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/wait.h>
#include <unistd.h>

static void die(const char *msg) {
    fprintf(stderr, "FAIL: %s (errno=%d: %s)\n", msg, errno, strerror(errno));
    exit(1);
}

static int stop_poller;
static int stress_kq;
static int use_kevent64;

static void *poller(void *arg) {
    (void)arg;
    struct timespec zero = {0, 0};
    if (use_kevent64) {
        struct kevent64_s evs[8];
        while (!__atomic_load_n(&stop_poller, __ATOMIC_ACQUIRE)) {
            (void)kevent64(stress_kq, NULL, 0, evs, 8, 0, &zero);
        }
    } else {
        struct kevent evs[8];
        while (!__atomic_load_n(&stop_poller, __ATOMIC_ACQUIRE)) {
            (void)kevent(stress_kq, NULL, 0, evs, 8, &zero);
        }
    }
    return NULL;
}

static int reg_rw(int kq, int fd, int is64) {
    if (is64) {
        struct kevent64_s ch[2];
        memset(ch, 0, sizeof ch);
        ch[0].ident = (uint64_t)(unsigned int)fd;
        ch[0].filter = EVFILT_READ;
        ch[0].flags = EV_ADD | EV_CLEAR;
        ch[1].ident = (uint64_t)(unsigned int)fd;
        ch[1].filter = EVFILT_WRITE;
        ch[1].flags = EV_ADD | EV_CLEAR;
        return kevent64(kq, ch, 2, NULL, 0, 0, NULL);
    }
    struct kevent ch[2];
    EV_SET(&ch[0], (uintptr_t)fd, EVFILT_READ, EV_ADD | EV_CLEAR, 0, 0, NULL);
    EV_SET(&ch[1], (uintptr_t)fd, EVFILT_WRITE, EV_ADD | EV_CLEAR, 0, 0, NULL);
    return kevent(kq, ch, 2, NULL, 0, NULL);
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: %s kevent|kevent64 ITERATIONS\n", argv[0]);
        return 2;
    }
    if (strcmp(argv[1], "kevent64") == 0) use_kevent64 = 1;
    else if (strcmp(argv[1], "kevent") == 0) use_kevent64 = 0;
    else {
        fprintf(stderr, "unknown mode: %s\n", argv[1]);
        return 2;
    }
    int iters = atoi(argv[2]);
    if (iters <= 0) return 2;

    /* 1. dup2, fork, and close(kq) hygiene */
    int kq = kqueue();
    if (kq < 0) die("kqueue");

    int pt = posix_openpt(O_RDWR | O_NOCTTY);
    if (pt < 0) die("posix_openpt dup2");
    if (reg_rw(kq, pt, use_kevent64) < 0) die("reg_rw dup2");
    int devnull = open("/dev/null", O_RDONLY);
    if (devnull < 0) die("open /dev/null");
    if (dup2(devnull, pt) != pt) die("dup2 over pt");
    close(devnull);
    close(pt);

    pt = posix_openpt(O_RDWR | O_NOCTTY);
    if (pt < 0) die("posix_openpt fork");
    if (reg_rw(kq, pt, use_kevent64) < 0) die("reg_rw fork");
    pid_t pid = fork();
    if (pid < 0) die("fork");
    if (pid == 0) {
        close(pt);
        _exit(0);
    }
    int st = 0;
    if (waitpid(pid, &st, 0) != pid || !WIFEXITED(st) || WEXITSTATUS(st) != 0)
        die("fork child");
    close(pt);

    pt = posix_openpt(O_RDWR | O_NOCTTY);
    if (pt < 0) die("posix_openpt close(kq)");
    if (reg_rw(kq, pt, use_kevent64) < 0) die("reg_rw close(kq)");
    close(kq);
    close(pt);

    /* 2. Concurrent stress: tight polling vs PTY open + EV_ADD + close without EV_DELETE */
    stress_kq = kqueue();
    if (stress_kq < 0) die("stress kqueue");
    __atomic_store_n(&stop_poller, 0, __ATOMIC_RELEASE);
    pthread_t th;
    if (pthread_create(&th, NULL, poller, NULL) != 0) die("pthread_create");

    for (int i = 0; i < iters; i++) {
        int fd = posix_openpt(O_RDWR | O_NOCTTY);
        if (fd < 0) die("stress posix_openpt");
        if (reg_rw(stress_kq, fd, use_kevent64) < 0) die("stress reg_rw");
        if (close(fd) != 0) die("stress close");
    }
    __atomic_store_n(&stop_poller, 1, __ATOMIC_RELEASE);
    pthread_join(th, NULL);
    close(stress_kq);

    printf("%s %d OK\n", argv[1], iters);
    return 0;
}
