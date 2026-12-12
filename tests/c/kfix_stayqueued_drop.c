/*
 * spec: README.md "The kernel-fixes kext" -- disposable-guest runtime test for kqueue_stayqueued_drop.
 * Links directly against stock libSystem (never Recaulk's close/kevent shim) and exercises PTY
 * knotes without EV_DELETE before close(fd)/close(kq) across concurrent threads on 2+ CPUs.
 *   usage: kfix_stayqueued_drop [ITERATIONS]   (default 2000)
 */
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <time.h>
#include <unistd.h>

static void die(const char *msg) {
	fprintf(stderr, "FAIL: %s (errno=%d: %s)\n", msg, errno, strerror(errno));
	exit(1);
}

static void die_err(const char *msg, int err) {
	fprintf(stderr, "FAIL: %s (err=%d: %s)\n", msg, err, strerror(err));
	exit(1);
}

struct poller_ctx {
	int kq;
	int use64;
	int stop;
};

static void *poller_thread(void *arg) {
	struct poller_ctx *ctx = arg;
	struct timespec zero = { 0, 0 };
	if (ctx->use64) {
		struct kevent64_s evs[8];
		while (!__atomic_load_n(&ctx->stop, __ATOMIC_ACQUIRE))
			(void)kevent64(ctx->kq, NULL, 0, evs, 8, 0, &zero);
	} else {
		struct kevent evs[8];
		while (!__atomic_load_n(&ctx->stop, __ATOMIC_ACQUIRE))
			(void)kevent(ctx->kq, NULL, 0, evs, 8, &zero);
	}
	return NULL;
}

static int reg_pty_rw(int kq, int fd, int use64, uint16_t flags) {
	if (use64) {
		struct kevent64_s ch[2];
		memset(ch, 0, sizeof ch);
		ch[0].ident = (uint64_t)(unsigned int)fd;
		ch[0].filter = EVFILT_READ;
		ch[0].flags = flags;
		ch[1].ident = (uint64_t)(unsigned int)fd;
		ch[1].filter = EVFILT_WRITE;
		ch[1].flags = flags;
		return kevent64(kq, ch, 2, NULL, 0, 0, NULL);
	}
	struct kevent ch[2];
	EV_SET(&ch[0], (uintptr_t)fd, EVFILT_READ, flags, 0, 0, NULL);
	EV_SET(&ch[1], (uintptr_t)fd, EVFILT_WRITE, flags, 0, 0, NULL);
	return kevent(kq, ch, 2, NULL, 0, NULL);
}

static void check_kq_liveness(int kq, int use64, const char *label) {
	int p[2];
	if (pipe(p) != 0)
		die("liveness pipe");
	if (use64) {
		struct kevent64_s ch;
		memset(&ch, 0, sizeof ch);
		ch.ident = (uint64_t)(unsigned int)p[0];
		ch.filter = EVFILT_READ;
		ch.flags = EV_ADD;
		if (kevent64(kq, &ch, 1, NULL, 0, 0, NULL) != 0) {
			fprintf(stderr, "FAIL: %s liveness EV_ADD (errno=%d: %s)\n",
			    label, errno, strerror(errno));
			exit(1);
		}
	} else {
		struct kevent ch;
		EV_SET(&ch, (uintptr_t)p[0], EVFILT_READ, EV_ADD, 0, 0, NULL);
		if (kevent(kq, &ch, 1, NULL, 0, NULL) != 0) {
			fprintf(stderr, "FAIL: %s liveness EV_ADD (errno=%d: %s)\n",
			    label, errno, strerror(errno));
			exit(1);
		}
	}
	char byte = 'k';
	if (write(p[1], &byte, 1) != 1)
		die("liveness write");
	struct timespec to = { 2, 0 };
	if (use64) {
		struct kevent64_s ev;
		memset(&ev, 0, sizeof ev);
		int n = kevent64(kq, NULL, 0, &ev, 1, 0, &to);
		if (n != 1 || ev.ident != (uint64_t)(unsigned int)p[0] || ev.filter != EVFILT_READ ||
		    (ev.flags & EV_ERROR) != 0) {
			fprintf(stderr,
			    "FAIL: %s liveness kevent64=%d ident=%llu want=%d filter=%d flags=0x%x errno=%d\n",
			    label, n, (unsigned long long)ev.ident, p[0], ev.filter, ev.flags, errno);
			exit(1);
		}
	} else {
		struct kevent ev;
		memset(&ev, 0, sizeof ev);
		int n = kevent(kq, NULL, 0, &ev, 1, &to);
		if (n != 1 || ev.ident != (uintptr_t)p[0] || ev.filter != EVFILT_READ ||
		    (ev.flags & EV_ERROR) != 0) {
			fprintf(stderr,
			    "FAIL: %s liveness kevent=%d ident=%lu want=%d filter=%d flags=0x%x errno=%d\n",
			    label, n, (unsigned long)ev.ident, p[0], ev.filter, ev.flags, errno);
			exit(1);
		}
	}
	if (close(p[0]) != 0 || close(p[1]) != 0)
		die("liveness close");
}

static void run_clear_stress(int iters, int use64) {
	struct poller_ctx ctx;
	ctx.kq = kqueue();
	if (ctx.kq < 0)
		die("clear kqueue");
	ctx.use64 = use64;
	ctx.stop = 0;

	pthread_t th;
	int err = pthread_create(&th, NULL, poller_thread, &ctx);
	if (err != 0)
		die_err("clear pthread_create", err);

	for (int i = 0; i < iters; i++) {
		int fd = posix_openpt(O_RDWR | O_NOCTTY);
		if (fd < 0)
			die("clear posix_openpt");
		if (reg_pty_rw(ctx.kq, fd, use64, EV_ADD | EV_CLEAR) != 0)
			die("clear reg_pty_rw");
		if (close(fd) != 0)
			die("clear close");
	}

	__atomic_store_n(&ctx.stop, 1, __ATOMIC_RELEASE);
	err = pthread_join(th, NULL);
	if (err != 0)
		die_err("clear pthread_join", err);

	check_kq_liveness(ctx.kq, use64, use64 ? "clear-kevent64" : "clear-kevent");
	if (close(ctx.kq) != 0)
		die("clear close(kq)");
}

/* state: 0 = idle/done, 1 = fd ready for closer, 2 = closer about to close, -1 = exit */
struct race_ctx {
	int state;
	int fd;
	unsigned iter;
};

static void spin_pause(unsigned n) {
	for (volatile unsigned i = 0; i < n; i++) {}
}

static void *closer_thread(void *arg) {
	struct race_ctx *rc = arg;
	unsigned spins = 0;
	for (;;) {
		int st = __atomic_load_n(&rc->state, __ATOMIC_ACQUIRE);
		if (st == -1)
			break;
		if (st != 1) {
			if (++spins >= 64) {
				spins = 0;
				sched_yield();
			}
			continue;
		}
		spins = 0;
		int fd = __atomic_load_n(&rc->fd, __ATOMIC_RELAXED);
		unsigned it = __atomic_load_n(&rc->iter, __ATOMIC_RELAXED);
		__atomic_store_n(&rc->state, 2, __ATOMIC_RELEASE);
		if ((it & 1u) != 0)
			spin_pause((it & 15u) * 4u);
		if (close(fd) != 0)
			die("race closer close");
		__atomic_store_n(&rc->state, 0, __ATOMIC_RELEASE);
	}
	return NULL;
}

static void run_attach_drop_race(int iters, int use64) {
	struct poller_ctx pctx;
	pctx.kq = kqueue();
	if (pctx.kq < 0)
		die("race kqueue");
	pctx.use64 = use64;
	pctx.stop = 0;

	pthread_t pth;
	int err = pthread_create(&pth, NULL, poller_thread, &pctx);
	if (err != 0)
		die_err("race poller pthread_create", err);

	struct race_ctx rc = { 0, -1, 0 };
	pthread_t cth;
	err = pthread_create(&cth, NULL, closer_thread, &rc);
	if (err != 0)
		die_err("race closer pthread_create", err);

	for (int i = 0; i < iters; i++) {
		int fd = posix_openpt(O_RDWR | O_NOCTTY);
		if (fd < 0)
			die("race posix_openpt");
		__atomic_store_n(&rc.fd, fd, __ATOMIC_RELAXED);
		__atomic_store_n(&rc.iter, (unsigned)i, __ATOMIC_RELAXED);
		__atomic_store_n(&rc.state, 1, __ATOMIC_RELEASE);

		unsigned spins = 0;
		while (__atomic_load_n(&rc.state, __ATOMIC_ACQUIRE) == 1) {
			if (++spins >= 64) {
				spins = 0;
				sched_yield();
			}
		}
		if (((unsigned)i & 1u) == 0)
			spin_pause(((unsigned)i & 15u) * 4u);
		if (reg_pty_rw(pctx.kq, fd, use64, EV_ADD | EV_CLEAR) < 0 &&
		    errno != EBADF && errno != ENOENT)
			die("race reg_pty_rw");

		spins = 0;
		while (__atomic_load_n(&rc.state, __ATOMIC_ACQUIRE) != 0) {
			if (++spins >= 64) {
				spins = 0;
				sched_yield();
			}
		}
	}

	__atomic_store_n(&rc.state, -1, __ATOMIC_RELEASE);
	err = pthread_join(cth, NULL);
	if (err != 0)
		die_err("race closer pthread_join", err);

	__atomic_store_n(&pctx.stop, 1, __ATOMIC_RELEASE);
	err = pthread_join(pth, NULL);
	if (err != 0)
		die_err("race poller pthread_join", err);

	check_kq_liveness(pctx.kq, use64, use64 ? "attach-drop-race-kevent64" : "attach-drop-race-kevent");
	if (close(pctx.kq) != 0)
		die("race close(kq)");
}

static void poll_once(int kq, int use64) {
	struct timespec zero = { 0, 0 };
	if (use64) {
		struct kevent64_s evs[4];
		(void)kevent64(kq, NULL, 0, evs, 4, 0, &zero);
	} else {
		struct kevent evs[4];
		(void)kevent(kq, NULL, 0, evs, 4, &zero);
	}
}

static void run_oneshot_stress(int iters, int use64) {
	struct poller_ctx ctx;
	ctx.kq = kqueue();
	if (ctx.kq < 0)
		die("oneshot kqueue");
	ctx.use64 = use64;
	ctx.stop = 0;

	pthread_t th;
	int err = pthread_create(&th, NULL, poller_thread, &ctx);
	if (err != 0)
		die_err("oneshot pthread_create", err);

	for (int i = 0; i < iters; i++) {
		int fd = posix_openpt(O_RDWR | O_NOCTTY);
		if (fd < 0)
			die("oneshot posix_openpt");
		if (reg_pty_rw(ctx.kq, fd, use64, EV_ADD | EV_ONESHOT) != 0)
			die("oneshot reg_pty_rw");
		if ((i & 3) == 0)
			poll_once(ctx.kq, use64);
		if (close(fd) != 0)
			die("oneshot close");
	}

	__atomic_store_n(&ctx.stop, 1, __ATOMIC_RELEASE);
	err = pthread_join(th, NULL);
	if (err != 0)
		die_err("oneshot pthread_join", err);

	check_kq_liveness(ctx.kq, use64, use64 ? "oneshot-close-fd-kevent64" : "oneshot-close-fd-kevent");
	if (close(ctx.kq) != 0)
		die("oneshot close(kq)");

	int kq_iters = iters >= 4 ? iters / 4 : 1;
	for (int i = 0; i < kq_iters; i++) {
		int kq2 = kqueue();
		if (kq2 < 0)
			die("oneshot kq2");
		int fd = posix_openpt(O_RDWR | O_NOCTTY);
		if (fd < 0)
			die("oneshot kq2 posix_openpt");
		if (reg_pty_rw(kq2, fd, use64, EV_ADD | EV_ONESHOT) != 0)
			die("oneshot kq2 reg_pty_rw");
		if ((i & 1) == 0)
			poll_once(kq2, use64);
		if (close(kq2) != 0)
			die("oneshot close(kq2)");
		if (close(fd) != 0)
			die("oneshot kq2 close(fd)");
	}
}

int main(int argc, char **argv) {
	int iters = 2000;
	if (argc > 2) {
		fprintf(stderr, "usage: %s [ITERATIONS]\n", argv[0]);
		return 2;
	}
	if (argc == 2) {
		char *end = NULL;
		long v = strtol(argv[1], &end, 10);
		if (argv[1][0] == '\0' || *end != '\0' || v <= 0 || v > 1000000L) {
			fprintf(stderr, "invalid iterations: %s\n", argv[1]);
			return 2;
		}
		iters = (int)v;
	}

	int half = iters >= 2 ? iters / 2 : 1;
	run_clear_stress(iters, 0);
	run_clear_stress(iters, 1);
	run_attach_drop_race(half, 0);
	run_attach_drop_race(half, 1);
	run_oneshot_stress(half, 0);
	run_oneshot_stress(half, 1);

	printf("kfix_stayqueued_drop %d OK\n", iters);
	return 0;
}
