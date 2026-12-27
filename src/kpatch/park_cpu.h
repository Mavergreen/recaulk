/* spec: docs/kernel-patch-library.md -- the instructions and kernel calls park.c needs; built with KP_HOST, the program
   supplies them (tests/c/kpatch_park.c) */
#ifndef RECAULK_KPATCH_PARK_CPU_H
#define RECAULK_KPATCH_PARK_CPU_H
#include <mach/boolean.h>

/* platform: com.apple.kpi.unsupported exports these four (xnu-2422.115.4 osfmk/i386/mp.c, mp_desc.c, machine_routines.h) */
extern void mp_rendezvous(void (*setup)(void *), void (*action)(void *), void (*teardown)(void *), void *arg);
extern unsigned int real_ncpus;
extern int cpu_number(void);
extern boolean_t ml_set_interrupts_enabled(boolean_t enable);
extern void panic(const char *fmt, ...) __attribute__((format(printf, 1, 2)));

#ifdef KP_HOST
unsigned long kp_get_cr0(void);
void kp_set_cr0(unsigned long v);
void kp_pause(void);
void kp_serialize(void);
#else
static inline unsigned long
kp_get_cr0(void)
{
	unsigned long v;
	__asm__ volatile("movq %%cr0, %0" : "=r"(v));
	return v;
}
static inline void
kp_set_cr0(unsigned long v)
{
	__asm__ volatile("movq %0, %%cr0" : : "r"(v) : "memory");
}
static inline void
kp_pause(void)
{
	__asm__ volatile("pause");
}
/* platform: after another CPU changes code, a CPU must run a serializing instruction before that code (Intel SDM vol. 3,
   8.1.3) */
static inline void
kp_serialize(void)
{
	unsigned a = 0, c = 0;
	__asm__ volatile("cpuid" : "+a"(a), "+c"(c) : : "rbx", "rdx", "memory");
}
#endif
#endif
