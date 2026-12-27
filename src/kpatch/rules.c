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

/* ---- plans ---- */
/* [addr, addr+len) lies in [base, base+size), with nothing that wraps */
static int
kp_within(uint64_t addr, uint64_t len, uint64_t base, uint64_t size)
{
	return addr >= base && len <= size && addr - base <= size - len;
}

/* the most of a string field's room its text may take, its ending 0 included */
static int
kp_text_ok(const char *s, size_t room)
{
	size_t n = 0;
	if (s == NULL || s[0] == '\0')
		return 0;
	while (n < room && s[n] != '\0')
		n++;
	return n < room;
}

static int
kp_is_hook(uint32_t kind)
{
	return kind == KP_HOOK_CALL || kind == KP_HOOK_PTR;
}

/* neither range is empty or wraps */
static int
kp_overlap(uint64_t a, uint64_t alen, uint64_t b, uint64_t blen)
{
	return a < b + blen && b < a + alen;
}

/* NULL when the site is good, else what is wrong with it */
static const char *
kp_site_check(const struct kp_site *s, const struct kp_kernel *k, uint32_t leave)
{
	int in_text = kp_within(s->addr, s->len, k->text, k->text_size);
	int in_data = kp_within(s->addr, s->len, k->data, k->data_size);
	uint64_t at = s->addr + s->write_off;	/* only believed once the write is known to lie inside the checked bytes */

	if (s->kind == KP_BAD || s->kind > KP_HOOK_PTR)
		return "no such kind of site";
	if (!kp_text_ok(s->name, KP_MAX_NAME))
		return "its name is missing or too long";
	if ((s->flags & ~KP_ORIGINAL_NEVER_RETURNS) != 0 || (s->flags != 0 && !kp_is_hook(s->kind)))
		return "flags this kind of site does not have";
	if (s->expect == NULL || s->len == 0 || s->len > KP_MAX_LEN)
		return "it must check 1 to 64 bytes";
	if (!kp_is_hook(s->kind) && (s->handler != NULL || s->original != 0))
		return "a handler or an original, but it is not a hook";
	if (s->kind == KP_CHECK) {
		if (s->replace != NULL || s->write_off != 0 || s->write_len != 0)
			return "a check writes nothing";
		if (s->span != KP_NO_REASON)
			return "a check needs no span";
		return in_text || in_data ? NULL : "outside the kernel's __TEXT and __data";
	}
	if (s->write_len == 0 || s->write_off >= s->len || s->write_len > s->len - s->write_off)
		return "it writes outside the bytes it checks";
	if (kp_is_hook(s->kind)) {
		if (s->handler == NULL)
			return "a hook without a handler";
		if (s->replace != NULL)
			return "a hook's bytes are the library's, so it has no replace";
	} else if (s->replace == NULL) {
		return "nothing to replace the bytes with";
	}

	if (s->kind == KP_DATA_PTR || s->kind == KP_HOOK_PTR) {
		if (!in_data)
			return "a pointer outside the kernel's __data";
		if (s->write_len != 8 || at % 8 != 0)
			return "a pointer is 8 aligned bytes";
		if (s->span != KP_POINTER)
			return "a pointer's span is KP_POINTER";
	} else {
		if (!in_text)
			return "outside the kernel's __TEXT";
		if (s->span != KP_ONE_INSN && s->span != KP_INTRS_OFF && (s->span != KP_UNREACHED || s->kind != KP_TEXT))
			return "no span says why its write is safe";
	}
	/* platform: no x86 instruction is longer than 15 bytes */
	if (s->span == KP_ONE_INSN && s->write_len > 15)
		return "longer than one instruction can be";
	if (s->span == KP_UNREACHED) {
		uint32_t i = s->write_off + s->write_len;
		while (i > 0 && s->expect[i - 1] == 0x90)
			i--;
		if (i == 0 || i > s->write_off || s->expect[i - 1] != 0xc3)
			return "the padding is not a ret and then NOPs only";
		if (leave != KP_NEVER)
			return "padding is only for a plan that never leaves";
	}

	if (s->kind == KP_HOOK_CALL) {
		int32_t disp;
		if (s->write_len != 4 || s->write_off == 0 || s->expect[s->write_off - 1] != 0xe8)
			return "a hooked call is the 4 bytes after an e8";
		memcpy(&disp, s->expect + s->write_off, sizeof disp);
		if (at + 4 + (uint64_t)(int64_t)disp != s->original)
			return "the call does not go to original";
	} else if (s->kind == KP_HOOK_PTR) {
		uint64_t held;
		memcpy(&held, s->expect + s->write_off, sizeof held);
		if (held != s->original)
			return "the pointer is not to original";
	}
	if (kp_is_hook(s->kind) && !kp_within(s->original, 1, k->text, k->text_size))
		return "original is outside the kernel's __TEXT";

	if (leave == KP_LEAVE_KERNEL_ONLY && kp_is_hook(s->kind))
		return "KP_LEAVE_KERNEL_ONLY, but the write is a hook";
	if (leave == KP_LEAVE_KERNEL_ONLY && s->kind == KP_DATA_PTR) {
		uint64_t to;
		memcpy(&to, s->replace, sizeof to);
		if (to != 0 && !kp_within(to, 1, k->text, k->text_size) && !kp_within(to, 1, k->data, k->data_size))
			return "KP_LEAVE_KERNEL_ONLY, but the new pointer goes outside the kernel";
	}
	if (leave == KP_LEAVE_STUBS && !kp_is_hook(s->kind))
		return "KP_LEAVE_STUBS, but the write is not a hook";
	if (leave == KP_LEAVE_INTRS_OFF && s->span != KP_INTRS_OFF)
		return "KP_LEAVE_INTRS_OFF, but it does not run with interrupts off";
	return NULL;
}

static int
kp_refuse(struct kp_result *r, uint32_t site, const char *why)
{
	r->state = KP_REFUSED;
	r->site = site;
	snprintf(r->why, sizeof r->why, "%s", why);
	return EINVAL;
}

int
kp_plan_check(const struct kp_plan *p, const struct kp_kernel *k, struct kp_result *r)
{
	int writes = 0;

	/* first, since nothing after it can be believed of another layout */
	if (p->abi != KP_ABI)
		return kp_refuse(r, KP_NO_SITE, "an abi this library does not know");
	if (p->leave > KP_LEAVE_KERNEL_ONLY)
		return kp_refuse(r, KP_NO_SITE, "no such way to leave");
	if (!kp_text_ok(p->owner, KP_MAX_OWNER))
		return kp_refuse(r, KP_NO_SITE, "the owner is missing or too long");
	if (!kp_text_ok(p->name, KP_MAX_NAME))
		return kp_refuse(r, KP_NO_SITE, "the plan's name is missing or too long");
	if (p->sites == NULL || p->nsites == 0 || p->nsites > KP_MAX_SITES)
		return kp_refuse(r, KP_NO_SITE, "a plan has 1 to 16 sites");
	if (memcmp(p->uuid, k->uuid, sizeof p->uuid) != 0)
		return kp_refuse(r, KP_NO_SITE, "written for another kernel");
	for (uint32_t i = 0; i < p->nsites; i++) {
		const struct kp_site *s = &p->sites[i];
		const char *bad = kp_site_check(s, k, p->leave);
		if (bad != NULL)
			return kp_refuse(r, i, bad);
		/* one site's write under another's checked bytes would make a later comparison, before restoring, fail */
		for (uint32_t j = 0; j < i; j++) {
			const struct kp_site *o = &p->sites[j];
			if ((s->write_len != 0 && kp_overlap(s->addr + s->write_off, s->write_len, o->addr, o->len))
			    || (o->write_len != 0 && kp_overlap(o->addr + o->write_off, o->write_len, s->addr, s->len))) {
				r->state = KP_REFUSED;
				r->site = i;
				snprintf(r->why, sizeof r->why, "it overlaps what site %u checks or writes", j);
				return EINVAL;
			}
		}
		writes += s->write_len != 0;
	}
	if (writes == 0)
		return kp_refuse(r, KP_NO_SITE, "it writes nothing");
	return 0;
}

/* ---- records ---- */
static struct kp_record kp_table[KP_MAX_RECORDS];
static uint64_t kp_last_id;
#define KP_LINE 64ull

static int
kp_sites_clash(const struct kp_site *s, const struct kp_rsite *o)
{
	uint64_t w = s->addr + s->write_off, ow = o->addr + o->write_off;
	if (s->write_len != 0 && kp_overlap(w, s->write_len, o->addr, o->len))
		return 1;
	if (o->write_len != 0 && kp_overlap(ow, o->write_len, s->addr, s->len))
		return 1;
	return s->write_len != 0 && o->write_len != 0 && w / KP_LINE <= (ow + o->write_len - 1) / KP_LINE
	    && ow / KP_LINE <= (w + s->write_len - 1) / KP_LINE;
}

int
kp_records_check(const struct kp_plan *p, struct kp_result *r)
{
	for (uint32_t i = 0; i < p->nsites; i++) {
		for (int t = 0; t < KP_MAX_RECORDS; t++) {
			const struct kp_record *rec = &kp_table[t];
			for (uint32_t j = 0; rec->used && j < rec->nsites; j++) {
				if (!kp_sites_clash(&p->sites[i], &rec->sites[j]))
					continue;
				r->state = KP_CLASH;
				r->site = i;
				snprintf(r->why, sizeof r->why, "clashes with %s/%s", rec->owner, rec->name);
				return EBUSY;
			}
		}
	}
	return 0;
}

struct kp_record *
kp_records_add(const struct kp_plan *p)
{
	struct kp_record *rec = NULL;
	for (int t = 0; t < KP_MAX_RECORDS && rec == NULL; t++)
		if (!kp_table[t].used)
			rec = &kp_table[t];
	if (rec == NULL)
		return NULL;
	memset(rec, 0, sizeof *rec);
	rec->id = ++kp_last_id;
	rec->leave = p->leave;
	rec->nsites = p->nsites;
	snprintf(rec->owner, sizeof rec->owner, "%s", p->owner);
	snprintf(rec->name, sizeof rec->name, "%s", p->name);
	for (uint32_t i = 0; i < p->nsites; i++) {
		const struct kp_site *s = &p->sites[i];
		struct kp_rsite *d = &rec->sites[i];
		d->kind = s->kind;
		d->span = s->span;
		d->flags = s->flags;
		d->len = s->len;
		d->write_off = s->write_off;
		d->write_len = s->write_len;
		d->addr = s->addr;
		d->original = s->original;
		d->handler = s->handler;
		memcpy(d->expect, s->expect, s->len);
		if (s->replace != NULL)
			memcpy(d->replace, s->replace, s->write_len);
		snprintf(d->name, sizeof d->name, "%s", s->name);
	}
	rec->used = 1;
	return rec;
}

void
kp_records_drop(struct kp_record *rec)
{
	memset(rec, 0, sizeof *rec);
}

int
kp_records_held(void)
{
	int n = 0;
	for (int t = 0; t < KP_MAX_RECORDS; t++)
		n += kp_table[t].used != 0;
	return n;
}

struct kp_record *
kp_records_find(uint64_t id)
{
	for (int t = 0; t < KP_MAX_RECORDS; t++)
		if (kp_table[t].used && kp_table[t].id == id)
			return &kp_table[t];
	return NULL;
}
