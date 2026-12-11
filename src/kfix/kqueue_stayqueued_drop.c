/* spec: README.md "The kernel-fixes kext" and .superpowers/research/2026-12-11-kqueue-stayqueued-drop-panic.md --
   kqueue_stayqueued_drop: closing or dup2ing a char-device fd (KN_STAYQUEUED) while another thread runs
   kqueue_scan spins forever under kqlock(kq), triggering a 12s spinlock timeout panic: kqlock2knotedrop sets
   KN_DROPPING without clearing KN_STAYQUEUED, knote_process checks only KN_DISABLED (not KN_DROPPING), and
   knote_drop skips dequeuing when KN_STAYQUEUED is still set; meanwhile filt_specdetach clears KN_STAYQUEUED
   via an unlocked RMW that races with kqlock-protected kn_status updates. Checking KN_DISABLED | KN_DROPPING
   in knote_process, dequeuing unconditionally on KN_QUEUED in knote_drop, and dropping the unlocked RMW in
   filt_specdetach close the livelock, the attach/drop UAF, and the unlocked-RMW race atomically across all 3
   sites. */
#include "kfix.h"

/* platform: 10.9.5 13F1911 (xnu-2422.115.15), UUID KF_UUID_13F1911 --
   1. knote_drop (_kqueue_dealloc+0x32a = 0xffffff80005c62ca, write at +9 len 1 = 0xffffff80005c62d3):
      test only KN_QUEUED (0x02) instead of (KN_STAYQUEUED | KN_QUEUED) (0x42) before dequeuing and freeing. */
static const uint8_t kd_expect[15] = {
	0x44, 0x8b, 0x6b, 0x48,                   /* movl 0x48(%rbx), %r13d (kn_status) */
	0x44, 0x89, 0xe8,                         /* movl %r13d, %eax */
	0x83, 0xe0, 0x42,                         /* andl $0x42, %eax (KN_STAYQUEUED | KN_QUEUED) */
	0x83, 0xf8, 0x02,                         /* cmpl $0x2, %eax */
	0x75, 0x41,                               /* jne skip_dequeue */
};
static const uint8_t kd_replace[15] = {
	0x44, 0x8b, 0x6b, 0x48,
	0x44, 0x89, 0xe8,
	0x83, 0xe0, 0x02,                         /* andl $0x02, %eax (KN_QUEUED) */
	0x83, 0xf8, 0x02,
	0x75, 0x41,
};

/* platform: 10.9.5 13F1911 (xnu-2422.115.15) --
   2. knote_process (_kqueue_scan+0x250 = 0xffffff80005c7410, write at +15 len 1 = 0xffffff80005c741f):
      branch to the disabled fast path on KN_DISABLED | KN_DROPPING (0x0c) instead of KN_DISABLED (0x04) alone. */
static const uint8_t kp_expect[18] = {
	0x4d, 0x8b, 0x7d, 0x20,                   /* movq 0x20(%r13), %r15 (kn_fop) */
	0x49, 0x8d, 0x75, 0x48,                   /* leaq 0x48(%r13), %rsi (&kn_status) */
	0x41, 0x8b, 0x45, 0x48,                   /* movl 0x48(%r13), %eax (kn_status) */
	0x31, 0xff,                               /* xorl %edi, %edi */
	0xa8, 0x04,                               /* testb $0x4, %al (KN_DISABLED) */
	0x75, 0x7e,                               /* jne disabled_fastpath */
};
static const uint8_t kp_replace[18] = {
	0x4d, 0x8b, 0x7d, 0x20,
	0x49, 0x8d, 0x75, 0x48,
	0x41, 0x8b, 0x45, 0x48,
	0x31, 0xff,
	0xa8, 0x0c,                               /* testb $0xc, %al (KN_DISABLED | KN_DROPPING) */
	0x75, 0x7e,
};

/* platform: 10.9.5 13F1911 (xnu-2422.115.15) --
   3. filt_specdetach (_spec_kqfilter+0x15da = 0xffffff800041040a, reached via _spec_filtops+0x10 = 0xffffff80004103d0,
      write at +11 len 4 = 0xffffff8000410415): NOP out unlocked `andb $-0x41, 0x48(%rbx)`; every caller of
      f_detach immediately invokes knote_drop under kqlock, which site 1 guarantees dequeues unconditionally. */
static const uint8_t sd_expect[22] = {
	0x48, 0xc7, 0x83, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, /* movq $0, 0x80(%rbx) (kn_hook) */
	0x80, 0x63, 0x48, 0xbf,                   /* andb $-0x41, 0x48(%rbx) (kn_status &= ~KN_STAYQUEUED) */
	0x48, 0x83, 0xc4, 0x08,                   /* addq $8, %rsp */
	0x5b, 0x5d, 0xc3,                         /* popq %rbx; popq %rbp; ret */
};
static const uint8_t sd_replace[22] = {
	0x48, 0xc7, 0x83, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x90, 0x90, 0x90, 0x90,                   /* nop; nop; nop; nop */
	0x48, 0x83, 0xc4, 0x08,
	0x5b, 0x5d, 0xc3,
};

static const struct kf_site ksd_sites[3] = {
	{ "_kqueue_dealloc", 0x32a, kd_expect, kd_replace, sizeof kd_expect, 9, 1 },
	{ "_kqueue_scan", 0x250, kp_expect, kp_replace, sizeof kp_expect, 15, 1 },
	{ "_spec_kqfilter", 0x15da, sd_expect, sd_replace, sizeof sd_expect, 11, 4 },
};

const struct kf_multipatch kf_kqueue_stayqueued_drop = {
	"kqueue_stayqueued_drop", KF_UUID_13F1911, ksd_sites, sizeof ksd_sites / sizeof ksd_sites[0],
};
