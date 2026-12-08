/* spec: tests/share-socket-close-test.sh -- loads two Recaulk copies as bundles with dlopen(RTLD_LOCAL), as Python
 * loads extension modules, and races a reader thread entering read on a TCP socket in READER's copy against a close
 * of the socket, or a dup2 of /dev/null over it, in CLOSER's copy, ITERATIONS times. A watchdog exits 3, naming the
 * iteration, if a close or dup2 is still blocked after 2 s, since a stuck one may never return. Links no Recaulk
 * itself.
 * CLOSER "-" closes with libSystem's close and dup2, which the host calls, to show the race this harness makes.
 *   share_socket_close_host close|dup2 READER CLOSER|- ITERATIONS */
#include <arpa/inet.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/types.h>
#include <unistd.h>

typedef ssize_t (*read_fn)(int, void *, size_t);
typedef int (*close_fn)(int);
typedef int (*dup2_fn)(int, int);
struct copy { read_fn read; close_fn close; dup2_fn dup2; };

static struct copy load(const char *path) {
    struct copy c;
    void *h = dlopen(path, RTLD_LOCAL | RTLD_NOW);
    if (!h) { printf("FAIL: dlopen %s: %s\n", path, dlerror()); exit(1); }
    c.read = (read_fn)dlsym(h, "sc_read");
    c.close = (close_fn)dlsym(h, "sc_close");
    c.dup2 = (dup2_fn)dlsym(h, "sc_dup2");
    if (!c.read || !c.close || !c.dup2) { printf("FAIL: %s has no sc_read/sc_close/sc_dup2\n", path); exit(1); }
    return c;
}

static struct copy reader_copy;
static int fd;
static volatile int closing, entering, iteration;

static double now(void) { struct timeval t; gettimeofday(&t, 0); return t.tv_sec + t.tv_usec / 1e6; }

static void *reader(void *unused) {
    char b[16];
    (void)unused;
    entering = 1;
    reader_copy.read(fd, b, sizeof b);
    return 0;
}

static void *watchdog(void *unused) {
    (void)unused;
    for (;;) {
        double s = now();
        while (closing) {
            if (now() - s > 2) { printf("FAIL: blocked >2 s closing at iteration %d\n", iteration); fflush(stdout); _exit(3); }
            usleep(10000);
        }
        usleep(1000);
    }
}

int main(int argc, char **argv) {
    if (argc != 5) { puts("usage: share_socket_close_host close|dup2 READER CLOSER|- ITERATIONS"); return 2; }
    alarm(30);
    int use_close = !strcmp(argv[1], "close"), n = atoi(argv[4]), devnull = open("/dev/null", O_RDONLY);
    struct copy closer;
    reader_copy = load(argv[2]);
    if (strcmp(argv[3], "-")) closer = load(argv[3]);
    else { closer.read = read; closer.close = close; closer.dup2 = dup2; }
    pthread_t w;
    pthread_create(&w, 0, watchdog, 0);
    for (int i = 1; i <= n; i++) {
        struct sockaddr_in sa;
        socklen_t sl = sizeof sa;
        memset(&sa, 0, sizeof sa);
        sa.sin_family = AF_INET;
        sa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        int l = socket(AF_INET, SOCK_STREAM, 0);
        bind(l, (void *)&sa, sizeof sa);
        listen(l, 1);
        getsockname(l, (void *)&sa, &sl);
        int c = socket(AF_INET, SOCK_STREAM, 0);
        if (connect(c, (void *)&sa, sizeof sa) != 0) { perror("connect (test setup)"); return 4; }
        fd = accept(l, 0, 0);
        entering = 0;
        iteration = i;
        pthread_t r;
        pthread_create(&r, 0, reader, 0);
        while (!entering) ;
        closing = 1;
        if (use_close) closer.close(fd);
        else closer.dup2(devnull, fd);
        closing = 0;
        if (!use_close) closer.close(fd);
        pthread_join(r, 0);
        /* platform: an abortive close leaves no TIME_WAIT, so thousands of loopback connections do not run out of
         * ports */
        struct linger lg = {1, 0};
        setsockopt(c, SOL_SOCKET, SO_LINGER, &lg, sizeof lg);
        closer.close(c);
        closer.close(l);
    }
    const char *by = strrchr(argv[3], '/');
    printf("ok %s: read in %s, closed in %s, %d times\n", argv[1], strrchr(argv[2], '/') + 1, by ? by + 1 : "libSystem", n);
    return 0;
}
