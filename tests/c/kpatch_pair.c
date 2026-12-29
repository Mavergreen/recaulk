/* spec: tests/kpatch-runtime-test.sh -- a process that calls socketpair(2), which kpatch-user hooks. With no word, 200 times,
   counting failures. With one (return, hold, leave), it first writes that and its own number to the sysctl named by
   PAIR_SYSCTL, so as root, calls once, and prints the call's errno; it runs THREADS threads. */
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int
pair(void)
{
	int s[2];
	if (socketpair(AF_UNIX, SOCK_STREAM, 0, s) != 0)
		return errno;
	int ok = write(s[0], "x", 1) == 1;
	char c = 0;
	ok = ok && read(s[1], &c, 1) == 1 && c == 'x';
	close(s[0]);
	close(s[1]);
	return ok ? 0 : -1;
}

/* the others: half run, half sleep in the kernel */
static void *
other(void *arg)
{
	for (;;) {
		if (((uintptr_t)arg & 1) != 0)
			pause();
		else
			getppid();
	}
	return NULL;
}

int
main(int argc, char **argv)
{
	if (argc < 2) {
		int bad = 0;
		for (int i = 0; i < 200; i++)
			bad += pair() != 0;
		return bad != 0;
	}
	const char *name = getenv("PAIR_SYSCTL");
	char word[64];
	int threads = argc > 2 ? atoi(argv[2]) : 1;
	for (int i = 1; i < threads; i++) {
		pthread_t t;
		if (pthread_create(&t, NULL, other, (void *)(uintptr_t)i) != 0)
			return 3;
	}
	usleep(100000);
	snprintf(word, sizeof word, "%s%d", argv[1], getpid());
	if (name == NULL || sysctlbyname(name, NULL, NULL, word, strlen(word)) != 0)
		return 4;
	printf("%d\n", pair());
	return 0;
}
