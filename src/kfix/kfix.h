/* spec: README.md "The kernel-fixes kext" -- what kmod.c and the fixes share; all of it stays private */
#ifndef RECAULK_KFIX_H
#define RECAULK_KFIX_H
#define KF_LOG "RecaulkKernelFixes: "
#include "engine.h"
/* platform: 10.9.5 13F1911's kernel (xnu-2422.115.15): LC_UUID 8926E512-6714-34FC-B27C-6AE90EB51D5E */
#define KF_UUID_13F1911 { 0x89, 0x26, 0xe5, 0x12, 0x67, 0x14, 0x34, 0xfc, 0xb2, 0x7c, 0x6a, 0xe9, 0x0e, 0xb5, 0x1d, 0x5e }
extern const struct kf_patch kf_kqueue_scan_restart;
extern int kf_kqueue_scan_restart_state;
extern const struct kf_patch kf_wait_result_prepost;
extern int kf_wait_result_prepost_state;
extern const struct kf_patch kf_user_attach_trigger;
extern int kf_user_attach_trigger_state;
extern const struct kf_multipatch kf_kqueue_stayqueued_drop;
extern int kf_kqueue_stayqueued_drop_state;
#include "core.h"
#define KF_STE_NSYMS 7
extern const char *const kf_ste_syms[KF_STE_NSYMS];
extern int kf_signal_target_exit_state;
/* v[i], found[i]: kf_ste_syms[i]'s unslid value from /mach_kernel */
/* claims: the kernel text earlier fixes wrote; the hook's two spans are checked against it before any write, and
   recorded in it once both writes took */
int kf_signal_target_exit_apply(const uint64_t *v, const int *found, uint64_t slide, const struct rk_kernel *k,
    struct kf_claims *claims, const char **why);
void kf_apply_all(void);
/* spec: README.md "Reading and controlling it" -- logs "RecaulkKernelFixes: <fix>: <what>", or the line alone for a
   NULL fix, and makes <what> (or the line) that fix's (or every fix's) debug.recaulk_kfix_why */
#define KF_WHY_LEN 160
void kf_log(const char *fix, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
extern char kf_why_kqueue_scan_restart[KF_WHY_LEN];
extern char kf_why_wait_result_prepost[KF_WHY_LEN];
extern char kf_why_user_attach_trigger[KF_WHY_LEN];
extern char kf_why_signal_target_exit[KF_WHY_LEN];
extern char kf_why_kqueue_stayqueued_drop[KF_WHY_LEN];
int kf_any_applied(void);
struct kf_write_op {
	void *dst;
	const void *src;
	size_t len;
};
/* writes len bytes (or nops spans in one rendezvous) of kernel text with every CPU parked; 0, EINVAL (bad args), or
   EIO: nothing written (CR0.WP would not clear), or the bytes read back differ, and the site(s) may hold part of
   the write */
int kf_write_texts(const struct kf_write_op *ops, size_t nops);
int kf_write_text(void *dst, const void *src, size_t len);
int kf_sysctl_start(void);
void kf_sysctl_stop(void);
#endif
