/* RecaulkPatch.kext's write (src/kpatch/park.c) in userspace: threads play the CPUs, with the kernel's own barriers, and the
   text is a page that can only be written while CR0.WP is clear */
#include <errno.h>
#include <pthread.h>
#include <sched.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>
#include "../../src/kpatch/park.h"
#include "../../src/kpatch/park_cpu.h"

static int failures;
#define CHECK(cond) do { if (!(cond)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #cond); \
	__atomic_fetch_add(&failures, 1, __ATOMIC_SEQ_CST); } } while (0)

#define WP 0x10000ul
#define PAGE 16384	/* platform: an Apple Silicon Mac's, so that mprotect works under Rosetta too */
static uint8_t *text, *data;

/* ---- the machine ---- */
unsigned int real_ncpus;
static unsigned present;		/* how many CPUs answer */
static int rendezvous, cr0_writes, serialized, spins, wp_stuck;
static __thread int me = -1, intrs;
static __thread unsigned long cr0;
static void (*on_serialize)(void);

int cpu_number(void) { CHECK(intrs == 0); return me; }
boolean_t ml_set_interrupts_enabled(boolean_t on) { int was = intrs; intrs = on != 0; return (boolean_t)was; }
unsigned long kp_get_cr0(void) { return cr0; }
void
kp_set_cr0(unsigned long v)
{
	__atomic_fetch_add(&cr0_writes, 1, __ATOMIC_SEQ_CST);
	if (wp_stuck)
		return;
	cr0 = v;
	mprotect(text, PAGE, v & WP ? PROT_READ : PROT_READ | PROT_WRITE);
	usleep(2000);			/* time for a CPU that does not wait to get away */
}
void kp_pause(void) { __atomic_fetch_add(&spins, 1, __ATOMIC_RELAXED); sched_yield(); }
void
kp_serialize(void)
{
	CHECK(intrs == 0);
	if (on_serialize != NULL)
		on_serialize();
	__atomic_fetch_add(&serialized, 1, __ATOMIC_SEQ_CST);
}
void
panic(const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
	fprintf(stderr, "\n");
	_exit(9);
}

static struct { void (*setup)(void *), (*action)(void *), (*teardown)(void *); void *arg; unsigned entry, exit; } rv;
static void
barrier(unsigned *b)
{
	__atomic_fetch_add(b, 1, __ATOMIC_SEQ_CST);
	while (__atomic_load_n(b, __ATOMIC_SEQ_CST) < present)
		sched_yield();
}
static void *
cpu(void *id)
{
	me = (int)(uintptr_t)id;
	intrs = me % 3 != 1;		/* some take the interrupt with interrupts already off */
	cr0 = 0x80000000ul | WP;
	int was = intrs;
	rv.setup(rv.arg);
	CHECK(intrs == 0);
	barrier(&rv.entry);
	rv.action(rv.arg);
	CHECK(intrs == 0 && cr0 == (0x80000000ul | WP));
	barrier(&rv.exit);
	rv.teardown(rv.arg);
	CHECK(intrs == was);
	return NULL;
}
void
mp_rendezvous(void (*setup)(void *), void (*action)(void *), void (*teardown)(void *), void *arg)
{
	pthread_t t[KP_MAX_CPUS];
	rendezvous++;
	rv.setup = setup; rv.action = action; rv.teardown = teardown; rv.arg = arg;
	rv.entry = rv.exit = 0;
	/* the highest numbers, so that a missing CPU is not the last */
	for (unsigned i = 0; i < present; i++)
		pthread_create(&t[i], NULL, cpu, (void *)(uintptr_t)(real_ncpus - 1 - i));
	for (unsigned i = 0; i < present; i++)
		pthread_join(t[i], NULL);
}

/* ---- the tests ---- */
static const uint8_t OLD[8] = { 1, 2, 3, 4, 5, 6, 7, 8 };
static const uint8_t NEW1[1] = { 0x41 }, NEW4[4] = { 0x51, 0x52, 0x53, 0x54 }, NEW3[3] = { 0x61, 0x62, 0x63 };
static const uint8_t NEW8[8] = { 0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78 };
static struct kp_op ops[4];
static struct kp_result r;

static void
reset(unsigned ncpus, unsigned here)
{
	mprotect(text, PAGE, PROT_READ | PROT_WRITE);
	memset(text, 0xaa, PAGE);
	memset(data, 0xaa, PAGE);
	for (int i = 0; i < 4; i++)
		memcpy(text + 64 * i, OLD, 8);
	memcpy(text + 60, OLD, 8);	/* across two lines */
	memcpy(data + 64, OLD, 8);
	mprotect(text, PAGE, PROT_READ);
	real_ncpus = ncpus;
	present = here;
	rendezvous = cr0_writes = serialized = spins = wp_stuck = 0;
	on_serialize = NULL;
	ops[0] = (struct kp_op){ text, OLD, NEW1, 8, 3, 1, 0, NULL, NULL };
	ops[1] = (struct kp_op){ data + 64, OLD, NEW8, 8, 0, 8, 1, NULL, NULL };
	ops[2] = (struct kp_op){ text + 128, OLD, NEW4, 8, 4, 4, 0, NULL, NULL };
	ops[3] = (struct kp_op){ text + 192, OLD, NULL, 8, 0, 0, 0, NULL, NULL };
	memset(&r, 0x5a, sizeof r);
	alarm(10);			/* a CPU left spinning is a hang */
}
static int
untouched(void)
{
	return memcmp(text, OLD, 8) == 0 && memcmp(data + 64, OLD, 8) == 0 && memcmp(text + 128, OLD, 8) == 0
	    && memcmp(text + 192, OLD, 8) == 0 && text[8] == 0xaa;
}
static void
all_written(void)
{
	CHECK(text[3] == 0x41 && memcmp(data + 64, NEW8, 8) == 0 && memcmp(text + 132, NEW4, 4) == 0);
}

static void
writes(void)
{
	static const unsigned n[] = { 1, 2, 4, 8, KP_MAX_CPUS };
	for (unsigned i = 0; i < sizeof n / sizeof n[0]; i++) {
		reset(n[i], n[i]);
		on_serialize = all_written;	/* no CPU gets past the write's end before it */
		CHECK(kp_park_write(ops, 4, &r) == 0 && r.state == KP_APPLIED && r.site == KP_NO_SITE && r.why[0] == '\0');
		CHECK(serialized == (int)n[i] && rendezvous == 1 && cr0_writes == 2);
		CHECK(memcmp(text, "\1\2\3\x41\5\6\7\10\xaa", 9) == 0 && memcmp(text + 128, "\1\2\3\4\x51\x52\x53\x54\xaa", 9) == 0);
		CHECK(memcmp(text + 192, OLD, 8) == 0 && data[63] == 0xaa && data[72] == 0xaa);
	}
	/* neither a power of two nor inside one line */
	reset(4, 4);
	ops[0] = (struct kp_op){ text + 60, OLD, NEW3, 8, 2, 3, 0, NULL, NULL };
	CHECK(kp_park_write(ops, 1, &r) == 0 && memcmp(text + 60, "\1\2\x61\x62\x63\6\7\10", 8) == 0);
	reset(4, 4);
	ops[0] = (struct kp_op){ text + 60, OLD, NEW8, 8, 0, 8, 0, NULL, NULL };
	CHECK(kp_park_write(ops, 1, &r) == 0 && memcmp(text + 60, NEW8, 8) == 0);
	/* a pointer alone leaves CR0 alone, and so does a check of text beside it */
	reset(4, 4);
	ops[0] = ops[3];
	CHECK(kp_park_write(ops, 2, &r) == 0 && cr0_writes == 0 && memcmp(data + 64, NEW8, 8) == 0);
}

static void
refusals(void)
{
	/* one CPU missing, two, and all but one */
	for (unsigned here = 3; here >= 1; here--) {
		reset(4, here);
		CHECK(kp_park_write(ops, 4, &r) == EAGAIN && r.state == KP_CPUS && r.site == KP_NO_SITE);
		CHECK(untouched() && cr0_writes == 0 && serialized == (int)here && strstr(r.why, "of 4 CPUs") != NULL);
	}
	/* the third of four sites differs: nothing written */
	reset(4, 4);
	mprotect(text, PAGE, PROT_READ | PROT_WRITE);
	text[128 + 7] = 0;
	mprotect(text, PAGE, PROT_READ);
	CHECK(kp_park_write(ops, 4, &r) == ESRCH && r.state == KP_DIFFERS && r.site == 2 && r.why[0] != '\0');
	CHECK(memcmp(text, OLD, 8) == 0 && memcmp(data + 64, OLD, 8) == 0 && cr0_writes == 0 && serialized == 4);
	/* a site only checked counts too */
	reset(4, 4);
	mprotect(text, PAGE, PROT_READ | PROT_WRITE);
	text[192] = 0;
	mprotect(text, PAGE, PROT_READ);
	CHECK(kp_park_write(ops, 4, &r) == ESRCH && r.state == KP_DIFFERS && r.site == 3 && text[3] == 4);
	/* all written already; then one put back */
	reset(4, 4);
	CHECK(kp_park_write(ops, 4, &r) == 0);
	cr0_writes = 0;
	CHECK(kp_park_write(ops, 4, &r) == EALREADY && r.state == KP_HELD && r.site == KP_NO_SITE && cr0_writes == 0);
	memcpy(data + 64, OLD, 8);
	CHECK(kp_park_write(ops, 4, &r) == ESRCH && r.state == KP_DIFFERS && r.site == 0 && memcmp(data + 64, OLD, 8) == 0);
	/* more CPUs than there is room for: no CPU is stopped at all */
	reset(4, 4);
	real_ncpus = KP_MAX_CPUS + 1;
	CHECK(kp_park_write(ops, 4, &r) == EINVAL && r.state == KP_REFUSED && rendezvous == 0 && untouched());
	/* CR0.WP that will not clear: nothing written */
	reset(4, 4);
	wp_stuck = 1;
	CHECK(kp_park_write(ops, 4, &r) == EINVAL && r.state == KP_REFUSED && untouched() && serialized == 4);
}

/* bytes that do not read back mean the kernel's text is unknown, and it must not run on; two writes to one byte stand in
   for a store that did not take */
static void
unreadable(void)
{
	int st = 0;
	reset(2, 2);
	ops[1] = ops[0];
	ops[1].src = NEW3;
	fflush(NULL);
	pid_t pid = fork();
	if (pid == 0) {
		freopen("/dev/null", "w", stderr);
		(void)kp_park_write(ops, 2, &r);
		_exit(0);
	}
	CHECK(waitpid(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 9);
}

int
main(void)
{
	text = mmap(NULL, PAGE, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
	data = mmap(NULL, PAGE, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
	for (int i = 0; i < 10; i++) {
		writes();
		refusals();
	}
	unreadable();
	alarm(0);
	if (failures == 0)
		printf("kpatch_park OK\n");
	return failures != 0;
}
