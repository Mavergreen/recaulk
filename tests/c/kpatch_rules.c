/* RecaulkPatch.kext's pure parts (src/kpatch/rules.c), in userspace */
#include <errno.h>
#include <mach-o/loader.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "../../src/kpatch/rules.h"

static int failures;
#define CHECK(cond) do { if (!(cond)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #cond); failures++; } } while (0)

/* a header with __TEXT, then __DATA holding __nl_symbol_ptr and __data */
struct image {
	struct mach_header_64 mh;
	struct segment_command_64 text;
	struct segment_command_64 data;
	struct section_64 sect[2];
};

static struct image
good(void)
{
	struct image m;
	memset(&m, 0, sizeof m);
	m.mh.magic = MH_MAGIC_64;
	m.mh.cputype = CPU_TYPE_X86_64;
	m.mh.filetype = MH_EXECUTE;
	m.mh.ncmds = 2;
	m.mh.sizeofcmds = sizeof m - sizeof m.mh;
	m.text.cmd = m.data.cmd = LC_SEGMENT_64;
	m.text.cmdsize = sizeof m.text;
	strcpy(m.text.segname, "__TEXT");
	m.data.cmdsize = sizeof m.data + sizeof m.sect;
	strcpy(m.data.segname, "__DATA");
	m.data.nsects = 2;
	strcpy(m.sect[0].segname, "__DATA");
	strcpy(m.sect[0].sectname, "__const");
	m.sect[0].addr = 0x1000;
	m.sect[0].size = 0x10;
	strcpy(m.sect[1].segname, "__DATA");
	strcpy(m.sect[1].sectname, "__data");
	m.sect[1].addr = 0xffffff8000801000ull;
	m.sect[1].size = 0x59fe1;
	return m;
}

static void
live_data(void)
{
	uint64_t a = 0, s = 0;
	struct image m = good();
	CHECK(kp_live_data(&m, &a, &s) == 0 && a == 0xffffff8000801000ull && s == 0x59fe1);
	m = good(); m.mh.magic = MH_MAGIC;
	CHECK(kp_live_data(&m, &a, &s) == ESRCH);
	m = good(); strcpy(m.sect[1].sectname, "__other");
	CHECK(kp_live_data(&m, &a, &s) == ESRCH);
	/* a section of that name in another segment is not it */
	m = good(); strcpy(m.data.segname, "__KLD");
	CHECK(kp_live_data(&m, &a, &s) == ESRCH);
	/* a command past sizeofcmds; one too short; more sections than the command holds; a count that wraps */
	m = good(); m.mh.sizeofcmds -= 8;
	CHECK(kp_live_data(&m, &a, &s) == ESRCH);
	m = good(); m.text.cmdsize = 0;
	CHECK(kp_live_data(&m, &a, &s) == ESRCH);
	m = good(); m.data.nsects = 3;
	CHECK(kp_live_data(&m, &a, &s) == ESRCH);
	m = good(); m.data.nsects = 0xffffffffu;
	CHECK(kp_live_data(&m, &a, &s) == ESRCH);
	/* the walk ends at sizeofcmds, whatever ncmds says */
	m = good(); strcpy(m.sect[1].sectname, "__other"); m.mh.ncmds = 1000;
	CHECK(kp_live_data(&m, &a, &s) == ESRCH);
	/* an empty section, or one that wraps, bounds nothing */
	m = good(); m.sect[1].size = 0;
	CHECK(kp_live_data(&m, &a, &s) == ESRCH);
	m = good(); m.sect[1].size = 0x8000000000ull;
	CHECK(kp_live_data(&m, &a, &s) == ESRCH);
}

static void
resolve_result(void)
{
	static const char missing[] = "a symbol is missing from the kernel file";	/* src/kext/core.c's words */
	struct rk_sym w[2] = { { "_one", 0x1000, 1 }, { "_two", 0x2000, 1 } };
	uint64_t live[2] = { 7, 7 };
	char why[64] = "";
	CHECK(kp_resolve_result(0, "unknown", w, 2, 0x200000, live, why, sizeof why) == 0);
	CHECK(live[0] == 0x201000 && live[1] == 0x202000);

	/* one name missing: no address for the other either, and the missing one is named */
	live[0] = live[1] = 7;
	w[1].found = 0;
	CHECK(kp_resolve_result(ENOENT, missing, w, 2, 0, live, why, sizeof why) == ESRCH);
	CHECK(live[0] == 0 && live[1] == 0 && strstr(why, "_two") != NULL && strstr(why, "_one") == NULL);

	/* no /mach_kernel is ENOENT too, but no symbol's fault */
	live[0] = live[1] = 7;
	w[0].found = 0;
	CHECK(kp_resolve_result(ENOENT, "cannot open /mach_kernel", w, 2, 0, live, why, sizeof why) == ENOENT);
	CHECK(live[0] == 0 && live[1] == 0 && strcmp(why, "cannot open /mach_kernel") == 0);

	/* one of the library's own two names missing: every name asked for was found */
	w[0].found = w[1].found = 1;
	CHECK(kp_resolve_result(ENOENT, missing, w, 2, 0, live, why, sizeof why) == ESRCH && strcmp(why, missing) == 0);

	/* a short buffer is cut and ended; none at all is allowed */
	memset(why, 'x', sizeof why);
	CHECK(kp_resolve_result(EIO, "a long reason", w, 2, 0, live, why, 5) == EIO);
	CHECK(strcmp(why, "a lo") == 0 && why[5] == 'x');
	CHECK(kp_resolve_result(EIO, "a long reason", w, 2, 0, live, NULL, 0) == EIO);
}

static void
names_ok(void)
{
	const char *const two[] = { "_one", "_two" }, *const hole[] = { "_one", NULL }, *const empty[] = { "", "_two" };
	CHECK(kp_names_ok(two, 2));
	CHECK(!kp_names_ok(hole, 2));
	CHECK(!kp_names_ok(empty, 2));
	/* only the first n are the caller's */
	CHECK(kp_names_ok(hole, 1));
	CHECK(kp_names_ok(NULL, 0));
	CHECK(!kp_names_ok(NULL, 1));
}

/* ---- plans ---- */
#define TEXT 0xffffff8000200000ull
#define DATA 0xffffff8000801000ull
#define FN   (TEXT + 0x1000)		/* a kernel function, what the hooks hook */
static const struct kp_kernel K = { { 1, 2, 3 }, 0, TEXT, 0x500000, DATA, 0x59fe1 };
static void handler(struct kp_call *c) { (void)c; }

/* a plan with one good site of each kind, and room to spoil it */
struct plan {
	struct kp_plan p;
	struct kp_site s[KP_MAX_SITES + 1];
	uint8_t text[8], call[7], ptr[16], hptr[8], look[4];
};
enum { S_TEXT, S_PTR, S_CALL, S_HPTR, S_LOOK, S_N };
static const uint8_t NEW_TEXT[1] = { 0x4f };
static const uint8_t NEW_PTR[8] = { 9, 9, 9, 9, 9, 9, 9, 9 };

static void
init(struct plan *t)
{
	const uint64_t call_at = TEXT + 0x3000, fn = FN;
	int32_t disp = (int32_t)(FN - (call_at + 7));
	memset(t, 0, sizeof *t);
	memcpy(t->text, "\x0f\xb6\x47\x5f\x83\xe0\x01\xc3", 8);
	memcpy(t->call, "\x31\xc0\xe8", 3);
	memcpy(t->call + 3, &disp, 4);
	memcpy(t->hptr, &fn, 8);
	t->s[S_TEXT] = (struct kp_site){ .kind = KP_TEXT, .span = KP_ONE_INSN, .name = "text", .addr = TEXT + 0x2000,
		.expect = t->text, .len = 8, .replace = NEW_TEXT, .write_off = 3, .write_len = 1 };
	t->s[S_PTR] = (struct kp_site){ .kind = KP_DATA_PTR, .span = KP_POINTER, .name = "ptr", .addr = DATA + 0x100,
		.expect = t->ptr, .len = 16, .replace = NEW_PTR, .write_off = 8, .write_len = 8 };
	t->s[S_CALL] = (struct kp_site){ .kind = KP_HOOK_CALL, .span = KP_ONE_INSN, .name = "call", .addr = call_at,
		.expect = t->call, .len = 7, .write_off = 3, .write_len = 4, .handler = handler, .original = FN };
	t->s[S_HPTR] = (struct kp_site){ .kind = KP_HOOK_PTR, .span = KP_POINTER, .name = "hptr", .addr = DATA + 0x200,
		.expect = t->hptr, .len = 8, .write_off = 0, .write_len = 8, .handler = handler, .original = FN };
	t->s[S_LOOK] = (struct kp_site){ .kind = KP_CHECK, .name = "look", .addr = TEXT + 0x4000, .expect = t->look, .len = 4 };
	t->p = (struct kp_plan){ .abi = KP_ABI, .leave = KP_NEVER, .owner = "me", .name = "plan", .sites = t->s, .nsites = S_N };
	memcpy(t->p.uuid, K.uuid, 16);
}

static int
refused(const struct plan *t, uint32_t site, const char *why)
{
	struct kp_result r;
	memset(&r, 0x5a, sizeof r);
	int err = kp_plan_check(&t->p, &K, &r);
	if (err == EINVAL && r.state == KP_REFUSED && r.site == site && memchr(r.why, 0, sizeof r.why) != NULL
	    && strstr(r.why, why) != NULL)
		return 1;
	fprintf(stderr, "  err %d, state %u, site %u, why '%.96s'; wanted site %u, '%s'\n", err, r.state, r.site,
	    err != 0 ? r.why : "", site, why);
	return 0;
}
/* the good plan, spoiled by the statement, is refused for that */
#define SPOIL(site, why, ...) do { struct plan t; init(&t); __VA_ARGS__; CHECK(refused(&t, site, why)); } while (0)
#define GOOD(...) do { struct plan t; struct kp_result r; init(&t); __VA_ARGS__; int e = kp_plan_check(&t.p, &K, &r); \
	if (e != 0) fprintf(stderr, "  site %u: %s\n", r.site, r.why); CHECK(e == 0); } while (0)

static void
plan_check(void)
{
	const uint32_t P = KP_NO_SITE;
	GOOD();
	SPOIL(P, "abi", memset(&t.p, 0, sizeof t.p));
	SPOIL(P, "abi", t.p.abi = 0);
	SPOIL(P, "abi", t.p.abi = 2);
	SPOIL(P, "leave", t.p.leave = KP_LEAVE_KERNEL_ONLY + 1);
	SPOIL(P, "owner", t.p.owner = NULL);
	SPOIL(P, "owner", t.p.owner = "");
	SPOIL(P, "owner", t.p.owner = "0123456789012345678901234567890x");
	SPOIL(P, "name", t.p.name = NULL);
	SPOIL(P, "sites", t.p.sites = NULL);
	SPOIL(P, "sites", t.p.nsites = 0);
	SPOIL(P, "sites", t.p.nsites = KP_MAX_SITES + 1);
	SPOIL(P, "another kernel", t.p.uuid[15] ^= 1);
	SPOIL(P, "writes nothing", t.p.sites = &t.s[S_LOOK]; t.p.nsites = 1);

	SPOIL(1, "kind", memset(&t.s[1], 0, sizeof t.s[1]));
	SPOIL(S_TEXT, "kind", t.s[S_TEXT].kind = KP_BAD);
	SPOIL(S_TEXT, "kind", t.s[S_TEXT].kind = KP_HOOK_PTR + 1);
	SPOIL(S_TEXT, "name", t.s[S_TEXT].name = NULL);
	SPOIL(S_TEXT, "flags", t.s[S_TEXT].flags = 2);
	SPOIL(S_TEXT, "bytes", t.s[S_TEXT].expect = NULL);
	SPOIL(S_TEXT, "bytes", t.s[S_TEXT].len = 0);
	SPOIL(S_TEXT, "bytes", t.s[S_TEXT].len = KP_MAX_LEN + 1);
	SPOIL(S_TEXT, "replace", t.s[S_TEXT].replace = NULL);
	SPOIL(S_TEXT, "the bytes it checks", t.s[S_TEXT].write_len = 0);
	SPOIL(S_TEXT, "the bytes it checks", t.s[S_TEXT].write_len = 6);
	SPOIL(S_TEXT, "the bytes it checks", t.s[S_TEXT].write_off = 8);
	SPOIL(S_TEXT, "the bytes it checks", t.s[S_TEXT].write_off = 0xffffffffu; t.s[S_TEXT].write_len = 4);

	/* where: the last byte that fits, the first that does not, and an end that wraps */
	GOOD(t.s[S_TEXT].addr = TEXT + 0x500000 - 8);
	GOOD(t.s[S_TEXT].addr = TEXT);
	SPOIL(S_TEXT, "__TEXT", t.s[S_TEXT].addr = TEXT + 0x500000 - 7);
	SPOIL(S_TEXT, "__TEXT", t.s[S_TEXT].addr = TEXT - 1);
	SPOIL(S_TEXT, "__TEXT", t.s[S_TEXT].addr = DATA + 0x300);
	SPOIL(S_TEXT, "__TEXT", t.s[S_TEXT].addr = UINT64_MAX - 3);
	SPOIL(S_PTR, "__data", t.s[S_PTR].addr = TEXT + 0x5000);
	SPOIL(S_PTR, "__data", t.s[S_PTR].addr = DATA + 0x59fd8);
	SPOIL(S_HPTR, "__data", t.s[S_HPTR].addr = DATA - 8);
	SPOIL(S_LOOK, "__TEXT", t.s[S_LOOK].addr = DATA + 0x60000);
	GOOD(t.s[S_LOOK].addr = DATA + 0x300);

	SPOIL(S_PTR, "aligned", t.s[S_PTR].write_len = 4);
	SPOIL(S_PTR, "aligned", t.s[S_PTR].write_off = 4);
	SPOIL(S_HPTR, "aligned", t.s[S_HPTR].addr += 4);

	/* spans */
	for (uint32_t i = 0; i < S_LOOK; i++)
		SPOIL(i, "span", t.s[i].span = KP_NO_REASON);
	SPOIL(S_TEXT, "span", t.s[S_TEXT].span = KP_POINTER);
	SPOIL(S_TEXT, "span", t.s[S_TEXT].span = KP_POINTER + 1);
	SPOIL(S_PTR, "span", t.s[S_PTR].span = KP_ONE_INSN);
	SPOIL(S_HPTR, "span", t.s[S_HPTR].span = KP_INTRS_OFF);
	SPOIL(S_CALL, "span", t.s[S_CALL].span = KP_UNREACHED);
	SPOIL(S_CALL, "span", t.s[S_CALL].span = KP_POINTER);
	SPOIL(S_LOOK, "span", t.s[S_LOOK].span = KP_ONE_INSN);
	/* platform: no x86 instruction is longer than 15 bytes */
	uint8_t many[32] = { 0 };
	SPOIL(S_TEXT, "one instruction", t.s[S_TEXT].expect = t.s[S_TEXT].replace = many; t.s[S_TEXT].len = 32;
	    t.s[S_TEXT].write_off = 0; t.s[S_TEXT].write_len = 16);
	GOOD(t.s[S_TEXT].expect = t.s[S_TEXT].replace = many; t.s[S_TEXT].len = 32; t.s[S_TEXT].write_off = 0;
	    t.s[S_TEXT].write_len = 15);
	uint8_t most[KP_MAX_LEN] = { 0 };
	GOOD(t.s[S_TEXT].expect = most; t.s[S_TEXT].len = KP_MAX_LEN);
	GOOD(t.p.nsites = KP_MAX_SITES; for (uint32_t i = S_N; i < KP_MAX_SITES; i++) { t.s[i] = t.s[S_LOOK];
	    t.s[i].addr += 16 * i; });
	GOOD(t.s[S_TEXT].expect = t.s[S_TEXT].replace = many; t.s[S_TEXT].len = 32; t.s[S_TEXT].span = KP_INTRS_OFF;
	    t.s[S_TEXT].write_off = 0; t.s[S_TEXT].write_len = 32);

	/* padding: a ret, then NOPs up to the write's end */
	uint8_t pad[16];
	memset(pad, 0x90, sizeof pad);
	pad[0] = 0xc3;
#define PAD t.s[S_TEXT].expect = pad; t.s[S_TEXT].len = 16; t.s[S_TEXT].span = KP_UNREACHED; t.s[S_TEXT].write_off = 2; \
	t.s[S_TEXT].write_len = 1
	GOOD(PAD);
	SPOIL(S_TEXT, "ret", PAD; pad[2] = 0x55);
	SPOIL(S_TEXT, "ret", PAD; pad[2] = 0xc3);
	pad[2] = 0x90;
	SPOIL(S_TEXT, "ret", PAD; pad[1] = 0x55);
	pad[1] = 0x90;
	SPOIL(S_TEXT, "ret", PAD; pad[0] = 0x90);
	SPOIL(S_TEXT, "ret", PAD; t.s[S_TEXT].write_off = 0);
	pad[0] = 0xc3;
	SPOIL(S_TEXT, "never", PAD; t.p.leave = KP_LEAVE_INTRS_OFF; t.p.nsites = 1);

	/* hooks */
	SPOIL(S_CALL, "e8", t.call[2] = 0xe9);
	SPOIL(S_CALL, "e8", t.s[S_CALL].write_len = 3);
	SPOIL(S_CALL, "e8", t.s[S_CALL].addr += 3; t.s[S_CALL].expect = t.call + 3; t.s[S_CALL].len = 4; t.s[S_CALL].write_off = 0);
	SPOIL(S_CALL, "original", t.s[S_CALL].original = FN + 1);
	SPOIL(S_CALL, "original", t.call[3] ^= 1);
	SPOIL(S_HPTR, "original", t.hptr[0] ^= 1);
	SPOIL(S_HPTR, "original", t.s[S_HPTR].original = 0);
	SPOIL(S_HPTR, "original", uint64_t out = DATA; memcpy(t.hptr, &out, 8); t.s[S_HPTR].original = DATA);
	SPOIL(S_CALL, "handler", t.s[S_CALL].handler = NULL);
	SPOIL(S_CALL, "replace", t.s[S_CALL].replace = NEW_PTR);
	SPOIL(S_TEXT, "handler", t.s[S_TEXT].handler = handler);
	SPOIL(S_PTR, "original", t.s[S_PTR].original = FN);
	SPOIL(S_LOOK, "handler", t.s[S_LOOK].handler = handler);
	SPOIL(S_LOOK, "check", t.s[S_LOOK].replace = NEW_TEXT);
	SPOIL(S_LOOK, "check", t.s[S_LOOK].write_len = 1);
	GOOD(t.s[S_CALL].flags = t.s[S_HPTR].flags = KP_ORIGINAL_NEVER_RETURNS);
	SPOIL(S_TEXT, "flags", t.s[S_TEXT].flags = KP_ORIGINAL_NEVER_RETURNS);
	SPOIL(S_PTR, "flags", t.s[S_PTR].flags = KP_ORIGINAL_NEVER_RETURNS);

	/* leaving */
	SPOIL(S_TEXT, "hook", t.p.leave = KP_LEAVE_STUBS);
	GOOD(t.p.leave = KP_LEAVE_STUBS; t.p.sites = &t.s[S_CALL]; t.p.nsites = 3);
	SPOIL(S_TEXT, "interrupts", t.p.leave = KP_LEAVE_INTRS_OFF);
	SPOIL(1, "interrupts", t.p.leave = KP_LEAVE_INTRS_OFF; t.s[S_TEXT].span = KP_INTRS_OFF);
	GOOD(t.p.leave = KP_LEAVE_INTRS_OFF; t.s[S_TEXT].span = KP_INTRS_OFF; t.s[1] = t.s[S_LOOK]; t.p.nsites = 2);
	/* nothing of the kext's is left behind, so far as the library can see: no hook, and no pointer out of the kernel */
#define PLAIN(value) uint64_t to = (value); t.p.leave = KP_LEAVE_KERNEL_ONLY; t.p.nsites = 2; \
	t.s[S_PTR].replace = (const uint8_t *)&to
	GOOD(PLAIN(FN));
	GOOD(PLAIN(TEXT + 0x500000 - 1));
	GOOD(PLAIN(DATA + 0x59fe0));
	GOOD(PLAIN(0));
	SPOIL(S_PTR, "outside the kernel", PLAIN(TEXT + 0x500000));
	SPOIL(S_PTR, "outside the kernel", PLAIN(DATA + 0x59fe1));
	SPOIL(S_PTR, "outside the kernel", PLAIN(1));
	GOOD(PLAIN(1); t.p.leave = KP_NEVER);
	SPOIL(S_TEXT, "hook", t.p.leave = KP_LEAVE_KERNEL_ONLY; t.p.sites = &t.s[S_CALL]; t.p.nsites = 1);
	SPOIL(S_TEXT, "never", PAD; t.p.leave = KP_LEAVE_KERNEL_ONLY);

	/* sites of one plan: a write over what another checks would make its later comparison false; one line is fine */
	SPOIL(1, "site 0", t.s[1] = t.s[0]);
	SPOIL(1, "site 0", t.s[1] = t.s[S_LOOK]; t.s[1].addr = t.s[0].addr + 3; t.s[1].len = 1);
	SPOIL(1, "site 0", t.s[0] = t.s[S_LOOK]; t.s[0].addr = t.s[1].addr + 15);
	GOOD(t.s[1] = t.s[S_LOOK]; t.s[1].addr = t.s[0].addr + 4);
	GOOD(t.s[1] = t.s[0]; t.s[1].addr += 8);
}

/* ---- records ---- */
/* a plan of one KP_TEXT site: len bytes checked at addr, one written at addr + off; or, with off -1, a KP_CHECK there and a
   write far away */
static struct kp_site CS[2];
static struct kp_plan
one(const char *owner, uint64_t addr, uint32_t len, int off)
{
	static const uint8_t zero[KP_MAX_LEN];
	struct kp_plan p = { .abi = KP_ABI, .owner = owner, .name = "p", .sites = CS, .nsites = 1 };
	memset(CS, 0, sizeof CS);
	CS[0] = (struct kp_site){ .kind = KP_TEXT, .span = KP_ONE_INSN, .name = "s", .addr = addr, .expect = zero, .len = len,
		.replace = NEW_TEXT, .write_off = (uint32_t)off, .write_len = 1 };
	if (off < 0) {
		CS[1] = CS[0];
		CS[1].addr = TEXT + 0x400000;
		CS[1].write_off = 0;
		CS[0] = (struct kp_site){ .kind = KP_CHECK, .name = "s", .addr = addr, .expect = zero, .len = len };
		p.nsites = 2;
	}
	memcpy(p.uuid, K.uuid, 16);
	return p;
}

static int
clash(struct kp_plan a, uint32_t site)
{
	struct kp_result r;
	memset(&r, 0x5a, sizeof r);
	CHECK(kp_plan_check(&a, &K, &r) == 0);
	int err = kp_records_check(&a, &r);
	if (err == 0)
		return 0;
	CHECK(err == EBUSY && r.state == KP_CLASH && r.site == site && strcmp(r.why, "clashes with first/p") == 0);
	return 1;
}

static void
records(void)
{
	const uint64_t A = TEXT + 0x10000;	/* the start of a line */
	struct kp_plan p = one("first", A + 8, 8, 4);
	struct kp_record *rec = kp_records_add(&p), *more[KP_MAX_RECORDS];
	CHECK(rec != NULL && kp_records_held() == 1);
	if (rec == NULL)
		return;
	/* it checked [8, 16) and wrote 12 */
	CHECK(clash(one("second", A + 12, 1, 0), 0));		/* write on write */
	CHECK(clash(one("second", A + 9, 1, 0), 0));		/* write on check */
	CHECK(clash(one("second", A + 12, 1, -1), 0));		/* check on write */
	CHECK(clash(one("second", A + 13, 1, 0), 0));		/* 1 byte apart */
	CHECK(clash(one("second", A + 63, 1, 0), 0));		/* the line's last byte */
	CHECK(!clash(one("second", A + 64, 1, 0), 0));		/* the next line */
	CHECK(!clash(one("second", A - 1, 1, 0), 0));		/* the one before */
	CHECK(!clash(one("second", A + 8, 4, -1), 0));		/* two checks */
	CHECK(!clash(one("second", A + 13, 3, -1), 0));
	/* the second site is the one that clashes */
	p = one("second", A + 0x200, 4, 0);
	CS[1] = CS[0];
	CS[1].addr = A + 32;
	p.nsites = 2;
	CHECK(clash(p, 1));
	/* applied twice: it clashes with itself */
	CHECK(clash(one("first", A + 8, 8, 4), 0));

	/* a whole copy: the kext's memory overwritten changes nothing */
	{
		struct plan t;
		char owner[] = "third", name[] = "name", site[] = "text";
		uint8_t want[8];
		init(&t);
		t.p.owner = owner; t.p.name = name; t.s[S_TEXT].name = site;
		memcpy(want, t.text, 8);
		struct kp_record *c = kp_records_add(&t.p);
		CHECK(c != NULL && c != rec);
		if (c == NULL)
			return;
		memset(&t, 0xff, sizeof t);
		memset(owner, 'x', 5); memset(name, 'x', 4); memset(site, 'x', 4);
		CHECK(strcmp(c->owner, "third") == 0 && strcmp(c->name, "name") == 0 && c->nsites == S_N && c->leave == KP_NEVER);
		const struct kp_rsite *s = c->sites;
		CHECK(strcmp(s[S_TEXT].name, "text") == 0 && s[S_TEXT].addr == TEXT + 0x2000 && s[S_TEXT].kind == KP_TEXT);
		CHECK(memcmp(s[S_TEXT].expect, want, 8) == 0 && s[S_TEXT].replace[0] == NEW_TEXT[0] && s[S_TEXT].len == 8);
		CHECK(s[S_TEXT].write_off == 3 && s[S_TEXT].write_len == 1 && s[S_TEXT].span == KP_ONE_INSN);
		CHECK(memcmp(s[S_PTR].replace, NEW_PTR, 8) == 0);
		CHECK(s[S_CALL].handler == handler && s[S_CALL].original == FN && s[S_CALL].replace[0] == 0);
		kp_records_drop(c);
	}

	/* a kext that goes away without restoring leaves its record, and the next is told whose it is (clash() reads the name);
	   a dropped one frees its bytes, and its slot comes back empty */
	CHECK(kp_records_held() == 1 && clash(one("second", A + 12, 1, 0), 0));
	kp_records_drop(rec);
	CHECK(kp_records_held() == 0 && !clash(one("second", A + 12, 1, 0), 0));

	int n = 0;
	for (; n < KP_MAX_RECORDS; n++) {
		p = one("many", A + 64ull * (unsigned)n, 1, 0);
		if ((more[n] = kp_records_add(&p)) == NULL)
			break;
	}
	CHECK(n == KP_MAX_RECORDS);
	p = one("many", A + 0x8000, 1, 0);
	CHECK(kp_records_add(&p) == NULL);
	while (n-- > 0)
		kp_records_drop(more[n]);
	CHECK(kp_records_held() == 0);
}

/* ---- the sites Ringbuoy writes on 13F1911, with Apple's bytes: its five plans pass, and stand together ---- */
static const struct {
	const char *plan;
	struct kp_site s;
	uint8_t expect[KP_MAX_LEN], replace[KP_MAX_LEN];
} RINGBUOY[] = {
	{ "kqueue_scan_restart", { .kind = KP_TEXT, .span = KP_ONE_INSN, .name = "call", .addr = 0xffffff80005c7a9cull,
		.len = 24, .write_off = 20, .write_len = 4 },
		{ 0x48, 0x8d, 0x3d, 0xbb, 0xf3, 0x19, 0x00, 0x48, 0x8d, 0x35, 0x11, 0xf4, 0x19, 0x00, 0x44, 0x89,
		0xfa, 0x30, 0xc0, 0xe8, 0xbc, 0xb5, 0xc5, 0xff },
		{ 0xbc, 0x86, 0xc6, 0xff } },
	{ "kqueue_scan_restart", { .kind = KP_TEXT, .span = KP_ONE_INSN, .name = "result", .addr = 0xffffff80005c7ab4ull,
		.len = 6, .write_off = 0, .write_len = 3 },
		{ 0x45, 0x31, 0xe4, 0x49, 0x8b, 0xb5 },
		{ 0x41, 0xb4, 0x09 } },
	{ "wait_result_prepost", { .kind = KP_TEXT, .span = KP_INTRS_OFF, .name = "test", .addr = 0xffffff800024eadeull,
		.len = 43, .write_off = 0, .write_len = 43 },
		{ 0x4d, 0x85, 0xf6, 0x75, 0x26, 0x48, 0x8b, 0x03, 0x48, 0x89, 0xc1, 0x48, 0x83, 0xe1, 0x03, 0x48,
		0x83, 0xf9, 0x03, 0x75, 0x16, 0x48, 0x83, 0xe0, 0x08, 0x74, 0x10, 0x48, 0x8d, 0x4b, 0x30, 0x31,
		0xc0, 0x48, 0x3b, 0x4b, 0x30, 0x0f, 0x85, 0xb4, 0x00, 0x00, 0x00 },
		{ 0x4d, 0x85, 0xf6, 0x75, 0x26, 0x48, 0x8b, 0x03, 0x83, 0xe0, 0x0b, 0x83, 0xf8, 0x0b, 0x75, 0x1b,
		0x48, 0x8d, 0x4b, 0x30, 0x48, 0x3b, 0x4b, 0x30, 0x74, 0x11, 0x31, 0xc0, 0x41, 0x89, 0x47, 0x58,
		0xe9, 0xba, 0x00, 0x00, 0x00, 0x90, 0x90, 0x90, 0x90, 0x90, 0x90 } },
	{ "user_attach_trigger", { .kind = KP_TEXT, .span = KP_ONE_INSN, .name = "fflags", .addr = 0xffffff80005c8a20ull,
		.len = 32, .write_off = 18, .write_len = 1 },
		{ 0x55, 0x48, 0x89, 0xe5, 0x48, 0xc7, 0x87, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0f,
		0xb6, 0x47, 0x5f, 0x83, 0xe0, 0x01, 0x89, 0x87, 0x88, 0x00, 0x00, 0x00, 0x31, 0xc0, 0x5d, 0xc3 },
		{ 0x4f } },
	{ "kqueue_stayqueued_drop", { .kind = KP_TEXT, .span = KP_ONE_INSN, .name = "drop", .addr = 0xffffff80005c62caull,
		.len = 15, .write_off = 9, .write_len = 1 },
		{ 0x44, 0x8b, 0x6b, 0x48, 0x44, 0x89, 0xe8, 0x83, 0xe0, 0x42, 0x83, 0xf8, 0x02, 0x75, 0x41 },
		{ 0x02 } },
	{ "kqueue_stayqueued_drop", { .kind = KP_TEXT, .span = KP_ONE_INSN, .name = "process", .addr = 0xffffff80005c7410ull,
		.len = 18, .write_off = 15, .write_len = 1 },
		{ 0x4d, 0x8b, 0x7d, 0x20, 0x49, 0x8d, 0x75, 0x48, 0x41, 0x8b, 0x45, 0x48, 0x31, 0xff, 0xa8, 0x04,
		0x75, 0x7e },
		{ 0x0c } },
	{ "kqueue_stayqueued_drop", { .kind = KP_TEXT, .span = KP_ONE_INSN, .name = "detach", .addr = 0xffffff800041040aull,
		.len = 22, .write_off = 11, .write_len = 4 },
		{ 0x48, 0xc7, 0x83, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x63, 0x48, 0xbf, 0x48,
		0x83, 0xc4, 0x08, 0x5b, 0x5d, 0xc3 },
		{ 0x90, 0x90, 0x90, 0x90 } },
	{ "signal_target_exit", { .kind = KP_TEXT, .span = KP_ONE_INSN, .name = "call", .addr = 0xffffff80002459f7ull,
		.len = 15, .write_off = 11, .write_len = 4 },
		{ 0x48, 0x8b, 0x93, 0xf0, 0x02, 0x00, 0x00, 0x48, 0x89, 0xdf, 0xe8, 0x4a, 0xec, 0x38, 0x00 },
		{ 0xec, 0x5b, 0x00, 0x00 } },
	{ "signal_target_exit", { .kind = KP_TEXT, .span = KP_UNREACHED, .name = "padding", .addr = 0xffffff800024b5f1ull,
		.len = 15, .write_off = 1, .write_len = 14 },
		{ 0xc3, 0x90, 0x90, 0x90, 0x90, 0x90, 0x90, 0x90, 0x90, 0x90, 0x90, 0x90, 0x90, 0x90, 0x90 },
		{ 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55 } },
	{ "signal_target_exit", { .kind = KP_CHECK, .span = KP_NO_REASON, .name = "vfork", .addr = 0xffffff80005d473eull,
		.len = 16, .write_off = 0, .write_len = 0 },
		{ 0xf6, 0x83, 0x23, 0x01, 0x00, 0x00, 0x02, 0x74, 0x18, 0x48, 0x8b, 0xbb, 0xf8, 0x00, 0x00, 0x00 },
		{ 0 } },
};
#define RINGBUOY_N (sizeof RINGBUOY / sizeof RINGBUOY[0])

static void
ringbuoy(void)
{
	/* bounds wide enough for 13F1911's; the real ones come from the running kernel */
	const struct kp_kernel k = { { 0 }, 0, 0xffffff8000200000ull, 0x600000, 0xffffff8000801000ull, 0x59fe1 };
	struct kp_site s[KP_MAX_SITES];
	struct kp_record *rec[RINGBUOY_N];
	struct kp_result r;
	unsigned plans = 0;
	for (size_t i = 0; i < RINGBUOY_N;) {
		struct kp_plan p = { .abi = KP_ABI, .owner = "ringbuoy", .name = RINGBUOY[i].plan, .sites = s };
		for (; i < RINGBUOY_N && strcmp(RINGBUOY[i].plan, p.name) == 0; i++) {
			s[p.nsites] = RINGBUOY[i].s;
			s[p.nsites].expect = RINGBUOY[i].expect;
			s[p.nsites].replace = RINGBUOY[i].s.write_len != 0 ? RINGBUOY[i].replace : NULL;
			p.nsites++;
		}
		memset(&r, 0, sizeof r);
		int err = kp_plan_check(&p, &k, &r);
		if (err == 0)
			err = kp_records_check(&p, &r);
		if (err != 0)
			fprintf(stderr, "  %s site %u: %.96s\n", p.name, r.site, r.why);
		CHECK(err == 0);
		if (err == 0) {
			rec[plans] = kp_records_add(&p);
			CHECK(rec[plans++] != NULL);
		}
	}
	CHECK(plans == 5);
	while (plans-- > 0)
		kp_records_drop(rec[plans]);
}

int
main(void)
{
	names_ok();
	ringbuoy();
	plan_check();
	records();
	live_data();
	resolve_result();
	if (failures == 0)
		printf("kpatch_rules OK\n");
	return failures != 0;
}
