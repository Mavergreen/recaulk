/* RecaulkPatch.kext's kp_apply and kp_restore (src/kpatch/apply.c) in userspace, on a page that stands for the kernel. One
   CPU does; tests/c/kpatch_park.c plays the rest. */
#include <errno.h>
#include <pthread.h>
#include <sched.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "../../src/kpatch/apply.h"
#include "../../src/kpatch/park_cpu.h"
#include "../../src/kpatch/stub.h"

static int failures;
#define CHECK(cond) do { if (!(cond)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #cond); failures++; } } while (0)

unsigned int real_ncpus = 1;
static int stops, armed_before, armed_after;
static int
armed(void)		/* stubs with a handler */
{
	int n = 0;
	for (int i = 0; i < KP_MAX_STUBS; i++)
		n += kp_stubs[i].handler != NULL;
	return n;
}
static unsigned long cr0 = 0x10000;
int cpu_number(void) { return 0; }
boolean_t ml_set_interrupts_enabled(boolean_t on) { return on; }
unsigned long kp_get_cr0(void) { return cr0; }
static int cr0_writes;
void kp_set_cr0(unsigned long v) { cr0 = v; cr0_writes++; }
void kp_pause(void) {}
void kp_serialize(void) {}
void panic(const char *fmt, ...) { fprintf(stderr, "panic: %s\n", fmt); exit(9); }
void
mp_rendezvous(void (*setup)(void *), void (*action)(void *), void (*teardown)(void *), void *arg)
{
	stops++;
	setup(arg);
	armed_before = armed();
	action(arg);
	armed_after = armed();
	teardown(arg);
}

static uint8_t mem[8192] __attribute__((aligned(4096)));
#define TEXT mem
#define DATA (mem + 4096)
static struct kp_kernel k;
static struct kp_result r;
static uint8_t a_old[4] = { 1, 2, 3, 4 }, a_new[1] = { 0x33 }, b_old[8] = { 5, 6, 7, 8, 9, 10, 11, 12 }, b_new[8] = { 0x55 };
static struct kp_site sites[2];

static struct kp_plan
plan(uint32_t leave)
{
	struct kp_plan p = { .abi = KP_ABI, .leave = leave, .owner = "me", .name = "two", .sites = sites, .nsites = 2 };
	memcpy(TEXT + 64, a_old, 4);
	memcpy(DATA + 64, b_old, 8);
	sites[0] = (struct kp_site){ .kind = KP_TEXT, .span = KP_INTRS_OFF, .name = "a", .addr = (uintptr_t)TEXT + 64,
		.expect = a_old, .len = 4, .replace = a_new, .write_off = 2, .write_len = 1 };
	sites[1] = (struct kp_site){ .kind = KP_CHECK, .name = "b", .addr = (uintptr_t)DATA + 64, .expect = b_old, .len = 8 };
	if (leave == KP_NEVER) {
		sites[1].kind = KP_DATA_PTR;
		sites[1].span = KP_POINTER;
		sites[1].replace = b_new;
		sites[1].write_len = 8;
	}
	memcpy(p.uuid, k.uuid, 16);
	stops = 0;
	memset(&r, 0x5a, sizeof r);
	return p;
}
static const uint64_t JUNK = 0x123456789;

/* ---- hooks: a call and a pointer to one original, entered through the bytes the library wrote ---- */
static volatile int entered, hold, handler_runs, original_runs, naps;
static int nap_releases;	/* the nap at which the held handler is let go */
static uint64_t __attribute__((noinline)) original(void) { original_runs++; return 1; }
static void
handler(struct kp_call *c)
{
	handler_runs++;
	entered = 1;
	while (hold)
		sched_yield();
	c->answer = KP_RETURN;
	c->value = 2;
}
void
kp_nap(void)
{
	if (++naps == nap_releases) {
		hold = 0;
		while (kp_stubs[0].count != 0 || kp_stubs[1].count != 0)
			sched_yield();
	}
}
static uint8_t call_old[8] = { 0x90, 0xe8 }, ptr_old[8];
static struct kp_kernel whole;	/* text: all of this program */
static struct kp_plan
hook_plan(void)
{
	struct kp_plan p = { .abi = KP_ABI, .leave = KP_LEAVE_STUBS, .owner = "me", .name = "hooks", .sites = sites, .nsites = 2 };
	uint64_t fn = (uintptr_t)original, at = (uintptr_t)TEXT + 512;
	int32_t d = (int32_t)(fn - (at + 6));
	memcpy(call_old + 2, &d, 4);
	memcpy(ptr_old, &fn, 8);
	memcpy(TEXT + 512, call_old, 8);
	memcpy(DATA + 512, ptr_old, 8);
	whole = k;
	whole.text = (fn < at ? fn : at) & ~0xffffull;
	whole.text_size = (fn < at ? at : fn) + 4096 - whole.text;
	memcpy(p.uuid, k.uuid, 16);
	sites[0] = (struct kp_site){ .kind = KP_HOOK_CALL, .span = KP_ONE_INSN, .name = "call", .addr = at, .expect = call_old,
		.len = 8, .write_off = 2, .write_len = 4, .handler = handler, .original = fn };
	sites[1] = (struct kp_site){ .kind = KP_HOOK_PTR, .span = KP_POINTER, .name = "ptr", .addr = (uintptr_t)DATA + 512,
		.expect = ptr_old, .len = 8, .write_len = 8, .handler = handler, .original = fn };
	stops = naps = handler_runs = original_runs = entered = hold = nap_releases = 0;
	memset(&r, 0x5a, sizeof r);
	return p;
}
static uint64_t
call_goes(void)
{
	int32_t d;
	memcpy(&d, TEXT + 514, 4);
	return (uintptr_t)TEXT + 518 + (uint64_t)(int64_t)d;
}
static uint64_t ptr_goes(void) { uint64_t v; memcpy(&v, DATA + 512, 8); return v; }
static uint64_t through(uint64_t to) { return ((uint64_t (*)(void))(uintptr_t)to)(); }
static int stock(void) { return memcmp(TEXT + 512, call_old, 8) == 0 && memcmp(DATA + 512, ptr_old, 8) == 0; }
static void *a_thread(void *to) { return (void *)(uintptr_t)through((uintptr_t)to); }

static void
hooks(void)
{
	uint64_t h = 0, h2 = 0;
	struct kp_plan p;
	pthread_t t;
	void *got;

	/* refused before anything is written: nothing armed, nothing kept, and the library may still unload */
	p = hook_plan();
	DATA[512] ^= 1;
	CHECK(kp_apply_locked(&p, &whole, &h, &r) == ESRCH && r.state == KP_DIFFERS && r.site == 1);
	CHECK(armed() == 0 && armed_after == 0 && kp_records_held() == 0 && !kp_stubs_reached());
	/* a thread late at a stub's entry finds the original, though a handler was offered and refused */
	CHECK(through(kp_stub_entry(0)) == 1 && handler_runs == 0);
	CHECK(kp_stubs[0].original == (uintptr_t)original && kp_stubs[0].site == (uintptr_t)TEXT + 514 && kp_stubs[1].site == (uintptr_t)DATA + 512 && kp_stubs[2].site == 0);

	/* applied: both live together, inside the stop and not before; restored, and the same stubs again */
	uint64_t was = 0;
	for (int i = 0; i < 3; i++) {
		p = hook_plan();
		CHECK(kp_apply_locked(&p, &whole, &h, &r) == 0 && r.state == KP_APPLIED && stops == 1);
		CHECK(armed_before == 0 && armed_after == 2 && kp_stubs_reached());
		CHECK(call_goes() == kp_stub_entry(0) && ptr_goes() == kp_stub_entry(1) && TEXT[512] == 0x90 && TEXT[518] == 0);
		was = call_goes();
		CHECK(through(call_goes()) == 2 && through(ptr_goes()) == 2 && handler_runs == 2 && original_runs == 0);
		CHECK(kp_restore_locked(h, &r) == 0 && r.state == KP_RESTORED && stops == 2 && naps == 0);
		CHECK(stock() && armed() == 0 && kp_records_held() == 0);
		CHECK(through(was) == 1 && handler_runs == 2);	/* late again */
		CHECK(kp_stubs_reached());
	}

	/* a thread in a handler: the bytes are back at once, but the kext must stay; asked again, only the wait is repeated */
	p = hook_plan();
	CHECK(kp_apply_locked(&p, &whole, &h, &r) == 0);
	hold = 1;
	pthread_create(&t, NULL, a_thread, (void *)(uintptr_t)ptr_goes());
	while (!entered)
		sched_yield();
	CHECK(kp_restore_locked(h, &r) == EBUSY && r.state == KP_DRAINING && r.site == 1 && r.why[0] != '\0');
	CHECK(naps == 500 && stops == 2 && stock() && armed() == 0 && kp_records_held() == 1);
	CHECK(through(was) == 1 && handler_runs == 1);
	CHECK(kp_apply_locked(&p, &whole, &h2, &r) == EBUSY && r.state == KP_CLASH && h2 == 0);
	TEXT[519] ^= 1;			/* whatever the kernel holds there by now is not this plan's business */
	naps = 0;
	CHECK(kp_restore_locked(h, &r) == EBUSY && r.state == KP_DRAINING && naps == 500 && stops == 2);
	naps = 0;
	nap_releases = 7;
	CHECK(kp_restore_locked(h, &r) == 0 && r.state == KP_RESTORED && naps == 7 && stops == 2 && kp_records_held() == 0);
	pthread_join(t, &got);
	CHECK((uintptr_t)got == 2);

	/* a restore refused changes nothing: the hooks go on working */
	p = hook_plan();
	CHECK(kp_apply_locked(&p, &whole, &h, &r) == 0);
	real_ncpus = 2;
	CHECK(kp_restore_locked(h, &r) == EAGAIN && r.state == KP_CPUS && armed() == 2 && through(call_goes()) == 2);
	real_ncpus = 1;
	DATA[512] ^= 1;
	CHECK(kp_restore_locked(h, &r) == ESRCH && r.state == KP_DIFFERS && armed() == 2);
	DATA[512] ^= 1;
	CHECK(kp_restore_locked(h, &r) == 0);

	/* a hook's bytes are never "held already": without a record nobody vouches for what they reach */
	p = hook_plan();
	uint64_t e = kp_stub_entry(1);
	memcpy(DATA + 512, &e, 8);
	p.sites = &sites[1];
	p.nsites = 1;
	CHECK(kp_apply_locked(&p, &whole, &h, &r) == ESRCH && r.state == KP_DIFFERS && armed() == 0 && r.site == 0);

	p = hook_plan();
	int32_t both = (int32_t)(kp_stub_entry(0) - ((uintptr_t)TEXT + 518));
	memcpy(TEXT + 514, &both, 4);
	memcpy(DATA + 512, &e, 8);
	CHECK(kp_apply_locked(&p, &whole, &h, &r) == ESRCH && r.state == KP_DIFFERS && r.site == 0 && kp_records_held() == 0);

	/* a plan without hooks waits for nobody's */
	p = plan(KP_LEAVE_INTRS_OFF);
	kp_stubs[0].count = 1;
	naps = 0;
	CHECK(kp_apply_locked(&p, &k, &h, &r) == 0 && kp_restore_locked(h, &r) == 0 && naps == 0);
	kp_stubs[0].count = 0;

	/* a site whose original never returns needs the library to know thread_exception_return */
	p = hook_plan();
	sites[1].flags = KP_ORIGINAL_NEVER_RETURNS;
	CHECK(kp_apply_locked(&p, &whole, &h, &r) == EINVAL && r.state == KP_REFUSED && r.site == 1 && stops == 0);
	kp_leave_env.exception_return = 1;
	CHECK(kp_apply_locked(&p, &whole, &h, &r) == 0 && kp_stubs[2].flags == KP_ORIGINAL_NEVER_RETURNS);
	CHECK(kp_leave_env.text == whole.text && kp_leave_env.text_size == whole.text_size);
	CHECK(kp_restore_locked(h, &r) == 0);

	/* a stub too far for a call's four bytes */
	p = hook_plan();
	struct kp_kernel far = whole;
	far.text = 0x7f0000000000ull;
	far.text_size = 1 << 20;
	int32_t d = 0x100;
	memcpy(call_old + 2, &d, 4);
	sites[0].addr = far.text + 4096;
	sites[0].original = far.text + 4096 + 6 + 0x100;
	p.nsites = 1;
	CHECK(kp_apply_locked(&p, &far, &h, &r) == EINVAL && r.state == KP_REFUSED && r.site == 0 && stops == 0);
	CHECK(strstr(r.why, "far") != NULL && kp_records_held() == 0);

	/* no stub left */
	unsigned i;
	for (uint64_t s = 1; kp_stub_get(s, 1, 0, &i) == 0; s++)
		;
	p = hook_plan();
	sites[0] = sites[1];
	sites[0].addr = (uintptr_t)DATA + 1024;
	p.nsites = 1;
	CHECK(kp_apply_locked(&p, &whole, &h, &r) == EINVAL && r.state == KP_REFUSED && strstr(r.why, "stub") != NULL);
	CHECK(stops == 0 && kp_records_held() == 0 && armed() == 0);
}

int
main(void)
{
	uint64_t h = 0, h2 = 0;
	struct kp_plan p;

	alarm(60);	/* a thread that never leaves a handler ends the test, not the run */
	k = (struct kp_kernel){ { 1, 2, 3 }, 0, (uintptr_t)TEXT, 4096, (uintptr_t)DATA, 4096 };

	/* applied, then restored, then applied again */
	for (int i = 0; i < 3; i++) {
		p = plan(KP_LEAVE_INTRS_OFF);
		h = 0;
		CHECK(kp_apply_locked(&p, &k, &h, &r) == 0 && r.state == KP_APPLIED && h != 0 && stops == 1);
		CHECK(memcmp(TEXT + 64, "\1\2\x33\4", 4) == 0 && kp_records_held() == 1);
		/* the kext's own copy of the plan does not matter any more */
		uint8_t was[4];
		memcpy(was, a_old, 4);
		memset(a_old, 0xee, 4);
		memset(sites, 0xee, sizeof sites);
		CHECK(kp_restore_locked(h, &r) == 0 && r.state == KP_RESTORED && kp_records_held() == 0);
		memcpy(a_old, was, 4);
		CHECK(memcmp(TEXT + 64, a_old, 4) == 0);
	}

	/* what is refused leaves no handle and no record; a bad plan and a clash do not even stop the CPUs */
	p = plan(KP_NEVER);
	p.abi = 7;
	h = JUNK;
	CHECK(kp_apply_locked(&p, &k, &h, &r) == EINVAL && r.state == KP_REFUSED && h == 0 && stops == 0);
	p = plan(KP_NEVER);
	DATA[70] ^= 1;
	h = JUNK;
	CHECK(kp_apply_locked(&p, &k, &h, &r) == ESRCH && r.state == KP_DIFFERS && r.site == 1 && h == 0);
	CHECK(TEXT[66] == 3 && kp_records_held() == 0);
	p = plan(KP_NEVER);
	real_ncpus = 2;
	CHECK(kp_apply_locked(&p, &k, &h, &r) == EAGAIN && r.state == KP_CPUS && h == 0 && kp_records_held() == 0);
	real_ncpus = 1;
	p = plan(KP_NEVER);
	TEXT[66] = a_new[0];
	memcpy(DATA + 64, b_new, 8);
	CHECK(kp_apply_locked(&p, &k, &h, &r) == EALREADY && r.state == KP_HELD && h == 0 && kp_records_held() == 0);

	/* a plan that never leaves stays, and guards its bytes */
	p = plan(KP_NEVER);
	CHECK(kp_apply_locked(&p, &k, &h, &r) == 0 && memcmp(DATA + 64, b_new, 8) == 0);
	stops = 0;
	CHECK(kp_restore_locked(h, &r) == EINVAL && r.state == KP_REFUSED && stops == 0 && TEXT[66] == a_new[0]);
	CHECK(kp_records_held() == 1);
	p.owner = "you";
	stops = 0;
	h2 = JUNK;
	CHECK(kp_apply_locked(&p, &k, &h2, &r) == EBUSY && r.state == KP_CLASH && strcmp(r.why, "clashes with me/two") == 0);
	CHECK(h2 == 0 && stops == 0);
	kp_records_drop(kp_records_find(h));

	/* restoring: a site someone changed, one they put back, a missing CPU. The plan stands, and a later try can succeed */
	p = plan(KP_LEAVE_INTRS_OFF);
	CHECK(kp_apply_locked(&p, &k, &h, &r) == 0);
	TEXT[67] ^= 1;
	CHECK(kp_restore_locked(h, &r) == ESRCH && r.state == KP_DIFFERS && r.site == 0 && TEXT[66] == a_new[0]);
	TEXT[67] ^= 1;
	TEXT[66] = 3;
	CHECK(kp_restore_locked(h, &r) == ESRCH && r.state == KP_DIFFERS && r.why[0] != '\0' && kp_records_held() == 1);
	TEXT[66] = a_new[0];
	real_ncpus = 2;
	CHECK(kp_restore_locked(h, &r) == EAGAIN && r.state == KP_CPUS && TEXT[66] == a_new[0] && kp_records_held() == 1);
	real_ncpus = 1;
	CHECK(kp_restore_locked(h, &r) == 0 && r.state == KP_RESTORED && TEXT[66] == 3);

	/* the kernel's write protection is touched for its text, and never for its data */
	for (int text = 0; text < 2; text++) {
		static uint8_t to[8];
		const uint64_t fn = (uintptr_t)TEXT;
		memcpy(to, &fn, 8);
		p = plan(KP_NEVER);
		p.leave = KP_LEAVE_KERNEL_ONLY;
		sites[1].replace = to;
		p.sites = &sites[!text];
		p.nsites = 1;
		cr0_writes = 0;
		CHECK(kp_apply_locked(&p, &k, &h, &r) == 0 && cr0_writes == 2 * text);
		CHECK(kp_restore_locked(h, &r) == 0 && cr0_writes == 4 * text);
	}

	/* no such handle: none, one already restored, one never given */
	CHECK(kp_restore_locked(0, &r) == EINVAL && r.state == KP_REFUSED);
	CHECK(kp_restore_locked(h, &r) == EINVAL && r.state == KP_REFUSED && strstr(r.why, "no such plan") != NULL);
	CHECK(kp_restore_locked(JUNK, &r) == EINVAL && r.state == KP_REFUSED);
	CHECK(kp_restore_locked(h + 1, &r) == EINVAL && r.state == KP_REFUSED);

	/* a handle used up never names the plan that got its place, which may be another kext's */
	p = plan(KP_LEAVE_INTRS_OFF);
	h2 = h;
	CHECK(kp_apply_locked(&p, &k, &h, &r) == 0 && h != h2);
	CHECK(kp_restore_locked(h2, &r) == EINVAL && r.state == KP_REFUSED && TEXT[66] == a_new[0] && kp_records_held() == 1);
	CHECK(kp_restore_locked(h, &r) == 0);

	/* no room for a record: refused before anything is written */
	struct kp_record *all[KP_MAX_RECORDS];
	p = plan(KP_NEVER);
	for (int i = 0; i < KP_MAX_RECORDS; i++) {
		all[i] = kp_records_add(&p);
		all[i]->nsites = 0;
	}
	CHECK(kp_apply_locked(&p, &k, &h, &r) == EINVAL && r.state == KP_REFUSED && h == 0 && stops == 0 && TEXT[66] == 3);
	for (int i = 0; i < KP_MAX_RECORDS; i++)
		kp_records_drop(all[i]);

	hooks();

	if (failures == 0)
		printf("kpatch_apply OK\n");
	return failures != 0;
}
