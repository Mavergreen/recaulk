/* RecaulkPatch.kext's kp_apply and kp_restore (src/kpatch/apply.c) in userspace, on a page that stands for the kernel. One
   CPU does; tests/c/kpatch_park.c plays the rest. */
#include <errno.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../../src/kpatch/apply.h"
#include "../../src/kpatch/park_cpu.h"

static int failures;
#define CHECK(cond) do { if (!(cond)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #cond); failures++; } } while (0)

unsigned int real_ncpus = 1;
static int stops;
static unsigned long cr0 = 0x10000;
int cpu_number(void) { return 0; }
boolean_t ml_set_interrupts_enabled(boolean_t on) { return on; }
unsigned long kp_get_cr0(void) { return cr0; }
void kp_set_cr0(unsigned long v) { cr0 = v; }
void kp_pause(void) {}
void kp_serialize(void) {}
void panic(const char *fmt, ...) { fprintf(stderr, "panic: %s\n", fmt); exit(9); }
void
mp_rendezvous(void (*setup)(void *), void (*action)(void *), void (*teardown)(void *), void *arg)
{
	stops++;
	setup(arg);
	action(arg);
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
static struct kp_record *const JUNK = (struct kp_record *)(uintptr_t)1;

int
main(void)
{
	struct kp_record *h, *h2;
	struct kp_plan p;

	k = (struct kp_kernel){ { 1, 2, 3 }, 0, (uintptr_t)TEXT, 4096, (uintptr_t)DATA, 4096 };

	/* applied, then restored, then applied again */
	for (int i = 0; i < 3; i++) {
		p = plan(KP_LEAVE_INTRS_OFF);
		h = NULL;
		CHECK(kp_apply_locked(&p, &k, &h, &r) == 0 && r.state == KP_APPLIED && h != NULL && stops == 1);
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
	CHECK(kp_apply_locked(&p, &k, &h, &r) == EINVAL && r.state == KP_REFUSED && h == NULL && stops == 0);
	p = plan(KP_NEVER);
	DATA[70] ^= 1;
	h = JUNK;
	CHECK(kp_apply_locked(&p, &k, &h, &r) == ESRCH && r.state == KP_DIFFERS && r.site == 1 && h == NULL);
	CHECK(TEXT[66] == 3 && kp_records_held() == 0);
	p = plan(KP_NEVER);
	real_ncpus = 2;
	CHECK(kp_apply_locked(&p, &k, &h, &r) == EAGAIN && r.state == KP_CPUS && h == NULL && kp_records_held() == 0);
	real_ncpus = 1;
	p = plan(KP_NEVER);
	TEXT[66] = a_new[0];
	memcpy(DATA + 64, b_new, 8);
	CHECK(kp_apply_locked(&p, &k, &h, &r) == EALREADY && r.state == KP_HELD && h == NULL && kp_records_held() == 0);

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
	CHECK(h2 == NULL && stops == 0);
	kp_records_drop(h);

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

	/* no such handle: none, one already restored, one outside the table or inside a record */
	CHECK(kp_restore_locked(NULL, &r) == EINVAL && r.state == KP_REFUSED);
	CHECK(kp_restore_locked(h, &r) == EINVAL && r.state == KP_REFUSED);
	CHECK(kp_restore_locked(JUNK, &r) == EINVAL && r.state == KP_REFUSED);
	CHECK(kp_restore_locked((struct kp_record *)(void *)((char *)h + 8), &r) == EINVAL && r.state == KP_REFUSED);

	/* no room for a record: refused before anything is written */
	struct kp_record *all[KP_MAX_RECORDS];
	p = plan(KP_NEVER);
	for (int i = 0; i < KP_MAX_RECORDS; i++) {
		all[i] = kp_records_add(&p);
		all[i]->nsites = 0;
	}
	CHECK(kp_apply_locked(&p, &k, &h, &r) == EINVAL && r.state == KP_REFUSED && h == NULL && stops == 0 && TEXT[66] == 3);
	for (int i = 0; i < KP_MAX_RECORDS; i++)
		kp_records_drop(all[i]);

	/* hooks wait for the library's stubs */
	const uint64_t fn = (uintptr_t)TEXT + 512;
	uint8_t ptr[8];
	memcpy(ptr, &fn, 8);
	p = plan(KP_LEAVE_STUBS);
	memcpy(DATA + 64, ptr, 8);
	sites[0] = (struct kp_site){ .kind = KP_HOOK_PTR, .span = KP_POINTER, .name = "h", .addr = (uintptr_t)DATA + 64,
		.expect = ptr, .len = 8, .write_len = 8, .handler = (kp_handler_t)(uintptr_t)1, .original = fn };
	p.nsites = 1;
	CHECK(kp_apply_locked(&p, &k, &h, &r) == EINVAL && r.state == KP_REFUSED && r.site == 0 && strstr(r.why, "hook") != NULL);
	CHECK(memcmp(DATA + 64, ptr, 8) == 0 && kp_records_held() == 0);

	if (failures == 0)
		printf("kpatch_apply OK\n");
	return failures != 0;
}
