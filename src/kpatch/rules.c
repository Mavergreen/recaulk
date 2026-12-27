/* spec: docs/kernel-patch-library.md -- the kernel patch library's pure parts */
#include <sys/errno.h>
#include <mach-o/loader.h>
#include <string.h>
#include "rules.h"

extern int snprintf(char *, size_t, const char *, ...);

int
kp_names_ok(const char *const *names, size_t n)
{
	if (n != 0 && names == NULL)
		return 0;
	for (size_t i = 0; i < n; i++)
		if (names[i] == NULL || names[i][0] == '\0')
			return 0;
	return 1;
}

int
kp_live_data(const void *hdr, uint64_t *addr, uint64_t *size)
{
	const struct mach_header_64 *mh = hdr;
	const uint8_t *lc, *end;

	if (mh->magic != MH_MAGIC_64 || mh->sizeofcmds > RK_LIVE_CMDS_CAP)
		return ESRCH;
	lc = (const uint8_t *)(mh + 1);
	end = lc + mh->sizeofcmds;
	for (uint32_t i = 0; i < mh->ncmds; i++) {
		const struct load_command *c = (const struct load_command *)(const void *)lc;
		if ((size_t)(end - lc) < sizeof *c || c->cmdsize < sizeof *c || c->cmdsize > (size_t)(end - lc))
			return ESRCH;
		const struct segment_command_64 *g = (const struct segment_command_64 *)(const void *)c;
		if (c->cmd == LC_SEGMENT_64 && c->cmdsize >= sizeof *g
		    && strncmp(g->segname, "__DATA", sizeof g->segname) == 0) {
			const struct section_64 *s = (const struct section_64 *)(const void *)(g + 1);
			if (g->nsects > (c->cmdsize - sizeof *g) / sizeof *s)
				return ESRCH;
			for (uint32_t j = 0; j < g->nsects; j++) {
				if (strncmp(s[j].sectname, "__data", sizeof s[j].sectname) != 0)
					continue;
				if (s[j].size == 0 || s[j].addr > UINT64_MAX - s[j].size)
					return ESRCH;
				*addr = s[j].addr;
				*size = s[j].size;
				return 0;
			}
		}
		lc += c->cmdsize;
	}
	return ESRCH;
}

int
kp_resolve_result(int err, const char *rwhy, const struct rk_sym *want, size_t n, uint64_t slide, uint64_t *live,
    char *why, size_t whylen)
{
	for (size_t i = 0; i < n; i++)
		live[i] = err == 0 ? want[i].value + slide : 0;
	if (err == 0)
		return 0;
	/* ENOENT is also a kernel file that is not there: only these words, src/kext/core.c's, mean a symbol */
	if (err == ENOENT && strcmp(rwhy, "a symbol is missing from the kernel file") == 0) {
		err = ESRCH;
		for (size_t i = 0; i < n; i++) {
			if (!want[i].found) {
				if (why != NULL)
					snprintf(why, whylen, "%s is not in the kernel file", want[i].name);
				return err;
			}
		}
	}
	if (why != NULL)
		snprintf(why, whylen, "%s", rwhy);
	return err;
}
