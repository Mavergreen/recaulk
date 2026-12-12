/* spec: README.md "The kernel-fixes kext" -- each fix in turn, its site found through /mach_kernel's symbols (whose
   UUID matches the running kernel's): on 13F1911 only, unless
   the boot-arg turns it off, and only over the bytes it expects; its replacement already there means another
   kext applied it. Kernel text is written by write.c, every CPU parked. */
#include <sys/types.h>
#include <sys/errno.h>
#include <sys/sysctl.h>
#include <string.h>
#include <mach/mach_types.h>
#include <mach-o/loader.h>
#include <kern/debug.h>
#include <pexpert/pexpert.h>
#include <pexpert/i386/boot.h>
#include "core.h"
#include "kresolve.h"
#include "kfix.h"

extern int printf(const char *, ...);


int kf_kqueue_scan_restart_state = KF_NOT_APPLIED;
int kf_wait_result_prepost_state = KF_NOT_APPLIED;
int kf_user_attach_trigger_state = KF_NOT_APPLIED;
int kf_kqueue_stayqueued_drop_state = KF_NOT_APPLIED;

static const struct {
	const struct kf_patch *patch;
	int *state;
} kf_fixes[] = {
	{ &kf_kqueue_scan_restart, &kf_kqueue_scan_restart_state },
	{ &kf_wait_result_prepost, &kf_wait_result_prepost_state },
	{ &kf_user_attach_trigger, &kf_user_attach_trigger_state },
};

static const struct {
	const struct kf_multipatch *patch;
	int *state;
} kf_multifixes[] = {
	{ &kf_kqueue_stayqueued_drop, &kf_kqueue_stayqueued_drop_state },
};

static void
kf_uuid_hex(char out[33], const uint8_t u[16])
{
	static const char h[] = "0123456789abcdef";
	for (int i = 0; i < 16; i++) {
		out[2 * i] = h[u[i] >> 4];
		out[2 * i + 1] = h[u[i] & 15];
	}
	out[32] = '\0';
}

#ifdef RECAULK_KFIX_UUID_FLIP
#define KF_UUID_FLIP 1	/* tests/kfix-runtime-test.sh's uuid_variant: the table names another kernel */
#else
#define KF_UUID_FLIP 0
#endif

#define KF_NFIX (sizeof kf_fixes / sizeof kf_fixes[0])
#define KF_NMULTIFIX (sizeof kf_multifixes / sizeof kf_multifixes[0])
#define KF_MAX_MULTI_SITES 4
#define KF_NMULTI_SITES (KF_NMULTIFIX * KF_MAX_MULTI_SITES)

static void
kf_apply_multipatch(const struct kf_multipatch *mp, int *state, const struct rk_sym *syms, uint64_t slide,
    const struct rk_kernel *k, const char *cmdline, unsigned *known)
{
	const char *why = NULL;
	enum kf_state st;
	const uint8_t *site_ptrs[KF_MAX_MULTI_SITES];
	struct kf_write_op ops[KF_MAX_MULTI_SITES];

	if (mp == NULL || !kf_uuid_eq(k->uuid, mp->uuid))
		return;
	(*known)++;
	if (kf_bootarg_disabled("recaulk_kfix=-kqueue_stayqueued_drop", mp->name)
	    || kf_bootarg_disabled(cmdline, mp->name)) {
		printf(KF_LOG "%s: disabled (red-proof)\n", mp->name);
		return;
	}
	if (syms == NULL || mp->sites == NULL || mp->nsites == 0 || mp->nsites > KF_MAX_MULTI_SITES) {
		printf(KF_LOG "%s: refused (invalid multipatch site count or anchor)\n", mp->name);
		return;
	}
	for (size_t j = 0; j < mp->nsites; j++) {
		const struct kf_site *s = &mp->sites[j];
		const struct rk_sym *sym = &syms[j];
		uint64_t at = 0;
		if (!sym->found || sym->value > UINT64_MAX - s->offset
		    || (at = sym->value + s->offset) < k->text_vmaddr
		    || s->len == 0 || s->len > k->text_vmsize
		    || at - k->text_vmaddr > k->text_vmsize - s->len) {
			printf(KF_LOG "%s: refused (%s+0x%llx is not in the kernel's __TEXT)\n", mp->name, s->anchor,
			    (unsigned long long)s->offset);
			return;
		}
		if (s->expect == NULL || s->replace == NULL || s->write_len == 0 || s->write_off > s->len
		    || s->write_len > s->len - s->write_off) {
			printf(KF_LOG "%s: refused (invalid multipatch site bounds)\n", mp->name);
			return;
		}
		uint8_t *site = (uint8_t *)(uintptr_t)(at + slide);
		if (!kf_store_ok((uint64_t)(uintptr_t)(site + s->write_off), s->write_len)) {
			printf(KF_LOG "%s: refused (%s+0x%llx write span straddles a cache line)\n", mp->name,
			    s->anchor, (unsigned long long)s->offset);
			return;
		}
		site_ptrs[j] = site;
		ops[j].dst = site + s->write_off;
		ops[j].src = s->replace + s->write_off;
		ops[j].len = s->write_len;
	}
	if (kf_check_multipatch(mp, site_ptrs, &st, &why) != 0) {
		printf(KF_LOG "%s: refused (%s)\n", mp->name, why);
		return;
	}
	if (st == KF_FOREIGN) {
		*state = KF_FOREIGN;
		printf(KF_LOG "%s: already applied (by another kext)\n", mp->name);
		return;
	}
	if (kf_write_texts(ops, mp->nsites) != 0) {
		printf(KF_LOG "%s: refused (the write did not take; the sites may hold part of it)\n", mp->name);
		return;
	}
	*state = KF_APPLIED;
	printf(KF_LOG "%s: applied\n", mp->name);
}

void
kf_apply_all(void)
{
#ifdef RECAULK_KFIX_TEST_BACKSTOP_ONLY
	/* the wait_result_prepost proof kit's backstop-only build (tests/kfix-wait-result-kit.sh): as if booted with the
	   escape hatch, so one boot can test the backstop alone without changing the guest's boot-args */
	const char *cmdline = "recaulk_kfix=-wait_result_prepost";
#else
	const char *cmdline = PE_state.bootArgs ? ((boot_args *)PE_state.bootArgs)->CommandLine : NULL;
#endif
	/* the patches' anchors, the hook's symbols, the multipatches' anchors, then two whose live addresses fix the slide */
	struct rk_sym want[KF_NFIX + KF_STE_NSYMS + KF_NMULTI_SITES + 2];
	uint64_t live[KF_NFIX + KF_STE_NSYMS + KF_NMULTI_SITES + 2];
	unsigned multi_off[KF_NMULTIFIX];
	struct rk_kernel k;
	uint64_t slide;
	const char *why = NULL;
	char hex[33];
	unsigned i, known = 0;
	int err, safeboot = 0;
	size_t sblen = sizeof safeboot;

	/* spec: "Escape hatch" -- a Safe Boot applies nothing, whoever loads the kext */
	if (sysctlbyname("kern.safeboot", &safeboot, &sblen, NULL, 0) == 0 && safeboot != 0) {
		printf(KF_LOG "no fixes: this is a Safe Boot\n");
		return;
	}
	/* final review #4: first only the slide's two symbols, for the UUID; a kernel no fix names is told so, even if
	   it lacks a symbol some fix needs */
	{
		struct rk_sym w2[2] = { { "_printf", 0, 0 }, { "_panic", 0, 0 } };
		uint64_t l2[2] = { (uint64_t)(uintptr_t)&printf, (uint64_t)(uintptr_t)&panic };
		static const uint8_t u13F1911[16] = KF_UUID_13F1911;
		if ((err = rk_resolve_live(w2, l2, 2, &k, &slide, &why)) != 0) {
			printf(KF_LOG "no fixes: cannot read the running kernel's symbols (%s, error %d)\n", why, err);
			return;
		}
		k.uuid[0] ^= KF_UUID_FLIP;
		/* every fix in this kext is 13F1911's */
		if (!kf_uuid_eq(k.uuid, u13F1911)) {
			kf_uuid_hex(hex, k.uuid);
			printf(KF_LOG "no fixes for this kernel (UUID %s)\n", hex);
			return;
		}
	}
	for (i = 0; i < KF_NFIX; i++) {
		want[i] = (struct rk_sym){ kf_fixes[i].patch->anchor, 0, 0 };
		live[i] = 0;
	}
	for (unsigned j = 0; j < KF_STE_NSYMS; j++, i++) {
		want[i] = (struct rk_sym){ kf_ste_syms[j], 0, 0 };
		live[i] = 0;
	}
	for (unsigned m = 0; m < KF_NMULTIFIX; m++) {
		const struct kf_multipatch *mp = kf_multifixes[m].patch;
		int anchors_ok = mp != NULL && mp->sites != NULL && mp->nsites > 0 && mp->nsites <= KF_MAX_MULTI_SITES;
		for (size_t j = 0; anchors_ok && j < mp->nsites; j++)
			if (mp->sites[j].anchor == NULL)
				anchors_ok = 0;
		if (!anchors_ok) {
			multi_off[m] = (unsigned)-1;
			continue;
		}
		multi_off[m] = i;
		for (size_t j = 0; j < mp->nsites; j++, i++) {
			want[i] = (struct rk_sym){ mp->sites[j].anchor, 0, 0 };
			live[i] = 0;
		}
	}
	want[i] = (struct rk_sym){ "_printf", 0, 0 };
	live[i++] = (uint64_t)(uintptr_t)&printf;
	want[i] = (struct rk_sym){ "_panic", 0, 0 };
	live[i++] = (uint64_t)(uintptr_t)&panic;
	if ((err = rk_resolve_live(want, live, i, &k, &slide, &why)) != 0) {
		printf(KF_LOG "no fixes: cannot read the running kernel's symbols (%s, error %d)\n", why, err);
		return;
	}
	k.uuid[0] ^= KF_UUID_FLIP;
	for (i = 0; i < KF_NFIX; i++) {
		const struct kf_patch *p = kf_fixes[i].patch;
		enum kf_state st;
		if (!kf_uuid_eq(k.uuid, p->uuid))
			continue;
		known++;
		if (kf_bootarg_disabled(cmdline, p->name)) {
			printf(KF_LOG "%s: disabled (boot-arg)\n", p->name);
			continue;
		}
		uint64_t at = want[i].value + p->offset;
		if (!want[i].found || at < k.text_vmaddr || at + p->len > k.text_vmaddr + k.text_vmsize) {
			printf(KF_LOG "%s: refused (%s+0x%llx is not in the kernel's __TEXT)\n", p->name, p->anchor,
			    (unsigned long long)p->offset);
			continue;
		}
		uint8_t *site = (uint8_t *)(uintptr_t)(at + slide);
		if (kf_check_patch(p, site, &st, &why) != 0) {
			printf(KF_LOG "%s: refused (%s)\n", p->name, why);
			continue;
		}
		if (st == KF_FOREIGN) {
			*kf_fixes[i].state = KF_FOREIGN;
			printf(KF_LOG "%s: already applied (by another kext)\n", p->name);
			continue;
		}
		if (kf_write_text(site, p->replace, p->len) != 0) {
			printf(KF_LOG "%s: refused (the write did not take; the site may hold part of it)\n", p->name);
			continue;
		}
		*kf_fixes[i].state = KF_APPLIED;
		printf(KF_LOG "%s: applied\n", p->name);
	}
	for (unsigned m = 0; m < KF_NMULTIFIX; m++) {
		const struct rk_sym *syms = multi_off[m] != (unsigned)-1 ? &want[multi_off[m]] : NULL;
		kf_apply_multipatch(kf_multifixes[m].patch, kf_multifixes[m].state, syms, slide, &k, cmdline, &known);
	}
	/* signal_target_exit, a hook, on the same kernel */
	static const uint8_t ste_uuid[16] = KF_UUID_13F1911;
	if (kf_uuid_eq(k.uuid, ste_uuid)) {
		uint64_t v[KF_STE_NSYMS];
		int found[KF_STE_NSYMS];
		known++;
		for (unsigned j = 0; j < KF_STE_NSYMS; j++) {
			v[j] = want[KF_NFIX + j].value;
			found[j] = want[KF_NFIX + j].found;
		}
		if (kf_bootarg_disabled(cmdline, "signal_target_exit"))
			printf(KF_LOG "signal_target_exit: disabled (boot-arg)\n");
		else if ((err = kf_signal_target_exit_apply(v, found, slide, &k, &why)) != 0)
			printf(KF_LOG "signal_target_exit: refused (%s)\n", why);
		else {
			kf_signal_target_exit_state = KF_APPLIED;
			printf(KF_LOG "signal_target_exit: applied\n");
		}
	}
	if (known == 0) {
		kf_uuid_hex(hex, k.uuid);
		printf(KF_LOG "no fixes for this kernel (UUID %s)\n", hex);
	}
}

int
kf_any_applied(void)
{
	for (unsigned i = 0; i < KF_NFIX; i++)
		if (*kf_fixes[i].state == KF_APPLIED)
			return 1;
	for (unsigned i = 0; i < KF_NMULTIFIX; i++)
		if (*kf_multifixes[i].state == KF_APPLIED)
			return 1;
	return kf_signal_target_exit_state == KF_APPLIED;
}
