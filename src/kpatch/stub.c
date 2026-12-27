/* spec: docs/kernel-patch-library.md -- the entry stubs. A thread counts itself in, then reads the handler, once; whoever
   takes the handler away writes NULL, fences, then reads the count. So either the thread sees NULL, or it is seen. */
#include <stdint.h>
#include <string.h>
#include <sys/errno.h>
#include "stub.h"

struct kp_stub kp_stubs[KP_MAX_STUBS];
struct kp_leave_env kp_leave_env;

_Static_assert(sizeof(struct kp_stub) == 64 && __builtin_offsetof(struct kp_stub, count) == 0
    && __builtin_offsetof(struct kp_stub, handler) == 8 && __builtin_offsetof(struct kp_stub, original) == 16
    && __builtin_offsetof(struct kp_stub, flags) == 32, "the assembly below names these");
_Static_assert(sizeof(struct kp_call) == 152 && __builtin_offsetof(struct kp_call, rbx) == 48
    && __builtin_offsetof(struct kp_call, stack) == 96 && __builtin_offsetof(struct kp_call, answer) == 104
    && __builtin_offsetof(struct kp_call, value) == 112 && __builtin_offsetof(struct kp_call, leave_to) == 120
    && __builtin_offsetof(struct kp_call, leave_arg) == 128, "the assembly below names these");
_Static_assert(KP_PASS == 0 && KP_RETURN == 1 && KP_LEAVE == 2 && KP_ORIGINAL_NEVER_RETURNS == 1, "and these");
_Static_assert(KP_MAX_STUBS <= 128, "pushq's one byte is signed");

/* spec: docs/kernel-patch-library.md -- one entry a stub, 16 bytes apart, and one body.
   platform: no push %rbp; mov %rsp, %rbp anywhere here: 10.9's fbt looks for those bytes, and a probe on them would run
   inside every hooked call. On entry (%rsp) is the return address and %rsp is 8 past a multiple of 16; the push of the
   number and the 224 bytes below make it a multiple at each call.
	  0 struct kp_call	152 rax	160 rdi	168 rsi	176 rdx	184 rcx	192 r8	200 r9	208 r10	216 r11
	224 the stub's number, later the original's address	232 the return address	240 the seventh argument
   rbx, rbp and r12 to r15 stay in their registers, which a C handler gives back as it found them. */
#ifdef KP_TEST_READ_BEFORE_COUNT	/* tests/kpatch-stub-test.sh: the order that loses a thread, to see the test catch it */
#define COUNT_THEN_READ "movq 8(%r11), %rax\n" "lock incq (%r11)\n"
#else
#define COUNT_THEN_READ "lock incq (%r11)\n" "movq 8(%r11), %rax\n"
#endif
/* r11: this thread's stub */
#define FIND_STUB "movq 224(%rsp), %r11\n" "shlq $6, %r11\n" "leaq _kp_stubs(%rip), %r10\n" "addq %r10, %r11\n"

__asm__(
    ".text\n"
    ".p2align 4\n"
    ".private_extern _kp_stub_entries\n"
    "_kp_stub_entries:\n"
    ".set Lkp_n, 0\n"
    ".rept 32\n"
    ".p2align 4, 0xcc\n"
    "pushq $Lkp_n\n"
    "jmp Lkp_body\n"
    ".set Lkp_n, Lkp_n + 1\n"
    ".endr\n"

    ".p2align 4, 0xcc\n"
    "Lkp_body:\n"
    "subq $224, %rsp\n"
    "movq %rax, 152(%rsp)\n"
    "movq %rdi, 160(%rsp)\n"
    "movq %rsi, 168(%rsp)\n"
    "movq %rdx, 176(%rsp)\n"
    "movq %rcx, 184(%rsp)\n"
    "movq %r8, 192(%rsp)\n"
    "movq %r9, 200(%rsp)\n"
    "movq %r10, 208(%rsp)\n"
    "movq %r11, 216(%rsp)\n"
    FIND_STUB
    COUNT_THEN_READ
    "testq %rax, %rax\n"
    "jnz Lkp_handle\n"
    "lock decq (%r11)\n"

    "Lkp_pass:\n"			/* r11: the stub */
    "movq 16(%r11), %rax\n"
    "movq %rax, 224(%rsp)\n"
    "movq 152(%rsp), %rax\n"
    "movq 160(%rsp), %rdi\n"
    "movq 168(%rsp), %rsi\n"
    "movq 176(%rsp), %rdx\n"
    "movq 184(%rsp), %rcx\n"
    "movq 192(%rsp), %r8\n"
    "movq 200(%rsp), %r9\n"
    "movq 208(%rsp), %r10\n"
    "movq 216(%rsp), %r11\n"
    "addq $224, %rsp\n"
    "retq\n"				/* to the original, every register as at the site */

    "Lkp_handle:\n"
    "movq %rdi, 0(%rsp)\n"
    "movq %rsi, 8(%rsp)\n"
    "movq %rdx, 16(%rsp)\n"
    "movq %rcx, 24(%rsp)\n"
    "movq %r8, 32(%rsp)\n"
    "movq %r9, 40(%rsp)\n"
    "movq %rbx, 48(%rsp)\n"
    "movq %rbp, 56(%rsp)\n"
    "movq %r12, 64(%rsp)\n"
    "movq %r13, 72(%rsp)\n"
    "movq %r14, 80(%rsp)\n"
    "movq %r15, 88(%rsp)\n"
    "leaq 240(%rsp), %rcx\n"
    "movq %rcx, 96(%rsp)\n"
    "xorl %ecx, %ecx\n"
    "movq %rcx, 104(%rsp)\n"
    "movq %rcx, 112(%rsp)\n"
    "movq %rcx, 120(%rsp)\n"
    "movq %rcx, 128(%rsp)\n"
    "movq %rcx, 136(%rsp)\n"
    "movq %rcx, 144(%rsp)\n"
    "movq %rsp, %rdi\n"
    "callq *%rax\n"
    FIND_STUB
    "lock decq (%r11)\n"		/* from here on nothing of the kext's is used: its answer is on this stack */
    "movq 104(%rsp), %rax\n"
    "testl $1, 32(%r11)\n"
    "jnz Lkp_flagged\n"
    "cmpq $1, %rax\n"			/* KP_RETURN */
    "jne Lkp_pass\n"
    "movq 112(%rsp), %rax\n"
    "addq $232, %rsp\n"
    "retq\n"

    "Lkp_flagged:\n"
    "cmpq $2, %rax\n"			/* KP_LEAVE */
    "jne Lkp_pass\n"
    "movq 120(%rsp), %rax\n"
    "movq %rax, %rcx\n"
    "subq _kp_leave_env(%rip), %rcx\n"
    "cmpq _kp_leave_env+8(%rip), %rcx\n"
    "jae Lkp_pass\n"			/* outside the kernel's text, below it too: the subtraction wrapped */
    "movq 128(%rsp), %rdi\n"
    "movq 136(%rsp), %rsi\n"
    "movq 144(%rsp), %rdx\n"
    "callq *%rax\n"
    "callq *_kp_leave_env+16(%rip)\n"
    "ud2\n");
_Static_assert(KP_MAX_STUBS == 32, "the .rept above");

extern const uint8_t kp_stub_entries[] __attribute__((visibility("hidden")));

int
kp_stub_get(uint64_t site, uint64_t original, uint32_t flags, unsigned *i)
{
	struct kp_stub *s;
	for (unsigned n = 0; n < KP_MAX_STUBS; n++) {
		s = &kp_stubs[n];
		if (s->site == 0) {	/* never given: they go in order, so the site has no other */
			s->site = site;
			s->original = original;
			s->flags = flags;
			*i = n;
			return 0;
		}
		if (s->site == site && s->original == original && s->flags == flags && s->handler == NULL && kp_stub_quiet(n)) {
			*i = n;
			return 0;
		}
	}
	return ENOSPC;
}

uint64_t
kp_stub_entry(unsigned i)
{
	return (uint64_t)(uintptr_t)kp_stub_entries + 16 * (uint64_t)i;
}

void
kp_stub_arm(unsigned i, kp_handler_t h)
{
	__atomic_store_n(&kp_stubs[i].handler, h, __ATOMIC_SEQ_CST);
}

void
kp_stub_clear(unsigned i)
{
	/* platform: on x86 a sequentially consistent store is an xchg, a full fence before any later read of the count */
	__atomic_store_n(&kp_stubs[i].handler, NULL, __ATOMIC_SEQ_CST);
}

int
kp_stub_quiet(unsigned i)
{
	return __atomic_load_n(&kp_stubs[i].count, __ATOMIC_SEQ_CST) == 0;
}
