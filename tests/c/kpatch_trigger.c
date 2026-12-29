/* spec: tests/kpatch-runtime-test.sh -- which attach function the kernel runs: an EVFILT_USER event added already triggered is
   delivered by the patched one (prints 1), and lost by 10.9's own (prints 0). A mix prints both counts. */
#include <sys/event.h>
#include <sys/time.h>
#include <stdio.h>
#include <unistd.h>

int
main(void)
{
	const struct timespec now = { 0, 0 };
	int got = 0, n = 200;
	for (int i = 0; i < n; i++) {
		struct kevent c, e;
		int q = kqueue();
		if (q < 0)
			return 2;
		EV_SET(&c, 1, EVFILT_USER, EV_ADD, NOTE_TRIGGER, 0, NULL);
		if (kevent(q, &c, 1, NULL, 0, NULL) != 0)
			return 2;
		got += kevent(q, NULL, 0, &e, 1, &now) == 1;
		close(q);
	}
	if (got == 0 || got == n)
		printf("%d\n", got == n);
	else
		printf("%d of %d\n", got, n);
	return 0;
}
