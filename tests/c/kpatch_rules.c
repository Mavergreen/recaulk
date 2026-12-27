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

int
main(void)
{
	names_ok();
	live_data();
	resolve_result();
	if (failures == 0)
		printf("kpatch_rules OK\n");
	return failures != 0;
}
