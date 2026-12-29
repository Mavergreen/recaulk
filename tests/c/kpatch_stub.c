/* RecaulkPatch.kext's entry stubs (src/kpatch/stub.c) in userspace: the real assembly, entered as a hooked call enters it */
#include <errno.h>
#include <pthread.h>
#include <sched.h>
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <unistd.h>
#include "../../src/kpatch/stub.h"

static int failures;
#define CHECK(cond) do { if (!(cond)) { fprintf(stderr, "FAIL line %d (%s): %s\n", __LINE__, what, #cond); failures++; } } while (0)
static const char *what = "";

/* ---- a call site and an original in assembly, which see every register ---- */
struct regs { uint64_t rax, rdi, rsi, rdx, rcx, r8, r9, r10, r11, rbx, rbp, r12, r13, r14, r15, rsp, ret, stack[3]; };
#define USED __attribute__((used, visibility("hidden")))
USED struct regs in, out, seen;
USED uint64_t target, rsp_before, orig_calls;
void go(void);
void orig(void);
#define EACH_KEPT(OP) OP(rbx, 72) OP(rbp, 80) OP(r12, 88) OP(r13, 96) OP(r14, 104) OP(r15, 112)
#define EACH(OP) OP(rax, 0) OP(rdi, 8) OP(rsi, 16) OP(rdx, 24) OP(rcx, 32) OP(r8, 40) OP(r9, 48) OP(r10, 56) OP(r11, 64) EACH_KEPT(OP)
#define LOAD(r, o) "movq _in+" #o "(%rip), %" #r "\n"
#define STORE_OUT(r, o) "movq %" #r ", _out+" #o "(%rip)\n"
#define STORE_SEEN(r, o) "movq %" #r ", _seen+" #o "(%rip)\n"
__asm__(".text\n.p2align 4\n.private_extern _go\n_go:\n"
    "pushq %rbx\npushq %rbp\npushq %r12\npushq %r13\npushq %r14\npushq %r15\nsubq $16, %rsp\n"
    "pushq _in+152(%rip)\npushq _in+144(%rip)\npushq _in+136(%rip)\n"
    "movq %rsp, _rsp_before(%rip)\n"
    EACH(LOAD)
    "callq *_target(%rip)\n"
    "movq %rsp, _out+120(%rip)\n" "movq %rax, _out(%rip)\n" EACH_KEPT(STORE_OUT)
    "movq _rsp_before(%rip), %rsp\naddq $40, %rsp\npopq %r15\npopq %r14\npopq %r13\npopq %r12\npopq %rbp\npopq %rbx\nretq\n"
    ".p2align 4\n.private_extern _orig\n_orig:\n"
    EACH(STORE_SEEN)
    "movq %rsp, _seen+120(%rip)\n"
    "movq (%rsp), %rax\nmovq %rax, _seen+128(%rip)\n"
    "movq 8(%rsp), %rax\nmovq %rax, _seen+136(%rip)\n"
    "movq 16(%rsp), %rax\nmovq %rax, _seen+144(%rip)\n"
    "movq 24(%rsp), %rax\nmovq %rax, _seen+152(%rip)\n"
    "lock incq _orig_calls(%rip)\n"
    "movq $0x7777, %rax\nretq\n");

/* ---- handlers ---- */
static struct kp_call got;
static uint64_t got_stack[3];
static int handled, aligned;
static uint64_t answer, value, leave_to;
static unsigned stub;

static void
handler(struct kp_call *c)
{
	handled++;
	aligned = (uintptr_t)__builtin_frame_address(0) % 16 == 0;
	CHECK(kp_stubs[stub].count == 1);
	CHECK(c->answer == KP_PASS && c->value == 0 && c->leave_to == 0 && c->leave_arg[0] == 0 && c->leave_arg[1] == 0 && c->leave_arg[2] == 0);
	got = *c;
	memcpy(got_stack, c->stack, sizeof got_stack);
	/* every "in" field spoiled, and every register C lets a function spoil */
	memset(c, 0xab, __builtin_offsetof(struct kp_call, answer));
	c->answer = answer;
	c->value = value;
	c->leave_to = leave_to;
	c->leave_arg[0] = 0x1a;
	c->leave_arg[1] = 0x1b;
	c->leave_arg[2] = 0x1c;
	__asm__ volatile("movq $-1, %%rax\nmovq %%rax, %%rcx\nmovq %%rax, %%rdx\nmovq %%rax, %%rsi\nmovq %%rax, %%rdi\n"
	    "movq %%rax, %%r8\nmovq %%rax, %%r9\nmovq %%rax, %%r10\nmovq %%rax, %%r11\n"
	    : : : "rax", "rcx", "rdx", "rsi", "rdi", "r8", "r9", "r10", "r11", "memory", "cc");
}

static jmp_buf back;
static int left, returned_to_user, leave_aligned;
static uint64_t left_args[3], left_count;
static void
leave_fn(uint64_t a, uint64_t b, uint64_t c)
{
	left++;
	leave_aligned = (uintptr_t)__builtin_frame_address(0) % 16 == 0;
	left_args[0] = a;
	left_args[1] = b;
	left_args[2] = c;
	left_count = kp_stubs[stub].count;
}
static void
exception_return(void)
{
	returned_to_user++;
	leave_aligned &= (uintptr_t)__builtin_frame_address(0) % 16 == 0;
	left_count |= kp_stubs[stub].count;
	longjmp(back, 1);
}
static void comes_back(void) {}
static void stopped(int sig) { (void)sig; _exit(43); }	/* handled, so that no crash report is written */

/* ---- */
static int
enter(void)		/* 1 when the thread came back to its caller, 0 when it left */
{
	uint64_t *p = (uint64_t *)(void *)&in;
	for (size_t i = 0; i < sizeof in / 8; i++)
		p[i] = 0x1111111111111111ull * (i % 15 + 1) + i;
	memset(&out, 0, sizeof out);
	memset(&seen, 0, sizeof seen);
	memset(&got, 0, sizeof got);
	orig_calls = 0;
	handled = left = returned_to_user = aligned = leave_aligned = 0;
	target = kp_stub_entry(stub);
	if (setjmp(back) != 0)
		return 0;
	go();
	return 1;
}
static void
kept(void)		/* the caller's own registers and stack are as they were */
{
	CHECK(memcmp(&out.rbx, &in.rbx, 6 * 8) == 0 && out.rsp == rsp_before);
	CHECK(kp_stubs[stub].count == 0);
}
static void
passed(void)		/* the original got what the caller gave, and its result came back */
{
	CHECK(orig_calls == 1 && out.rax == 0x7777);
	CHECK(memcmp(&seen, &in, 15 * 8) == 0);			/* al, the arguments, r10, r11, the kept six */
	CHECK(memcmp(seen.stack, in.stack, sizeof in.stack) == 0);
	CHECK(seen.rsp == rsp_before - 8 && seen.rsp % 16 == 8 && seen.ret != 0);
	CHECK(left == 0 && returned_to_user == 0);
	kept();
}
static void
handler_saw(void)
{
	CHECK(handled == 1 && aligned);
	CHECK(got.arg[0] == in.rdi && got.arg[1] == in.rsi && got.arg[2] == in.rdx
	    && got.arg[3] == in.rcx && got.arg[4] == in.r8 && got.arg[5] == in.r9);
	CHECK(got.rbx == in.rbx && got.rbp == in.rbp && got.r12 == in.r12 && got.r13 == in.r13 && got.r14 == in.r14
	    && got.r15 == in.r15);
	CHECK(memcmp(got_stack, in.stack, sizeof got_stack) == 0);
}

static void
answers(void)
{
	const uint64_t o = (uintptr_t)orig;
	unsigned plain = 0, flagged = 0;
	kp_leave_env = (struct kp_leave_env){ (uintptr_t)leave_fn, 1, (uintptr_t)exception_return };

	what = "no handler";
	CHECK(kp_stub_get(0x1000, o, 0, &plain) == 0 && kp_stub_get(0x2000, o, KP_ORIGINAL_NEVER_RETURNS, &flagged) == 0);
	CHECK(plain != flagged);
	stub = plain;
	CHECK(enter() && handled == 0);
	passed();

	what = "pass";
	kp_stub_arm(plain, handler);
	answer = KP_PASS;
	value = 5;
	CHECK(enter());
	handler_saw();
	passed();

	what = "return";
	answer = KP_RETURN;
	value = 0xfeedfacecafef00dull;
	CHECK(enter());
	handler_saw();
	CHECK(orig_calls == 0 && out.rax == value);
	kept();

	/* not allowed there, or no answer at all: the original runs */
	what = "leave at a site whose original returns";
	answer = KP_LEAVE;
	leave_to = (uintptr_t)leave_fn;
	CHECK(enter());
	handler_saw();
	passed();
	what = "answer 99";
	answer = 99;
	CHECK(enter());
	passed();
	what = "answer 1 in the high half only";
	answer = 0x100000000ull | KP_RETURN;
	CHECK(enter());
	passed();

	stub = flagged;
	kp_stub_arm(flagged, handler);
	what = "return at a flagged site";
	answer = KP_RETURN;
	CHECK(enter());
	handler_saw();
	passed();
	what = "pass at a flagged site";
	answer = KP_PASS;
	CHECK(enter());
	passed();

	what = "leave";
	answer = KP_LEAVE;
	CHECK(!enter());
	handler_saw();
	CHECK(left == 1 && returned_to_user == 1 && orig_calls == 0 && leave_aligned && left_count == 0);
	CHECK(left_args[0] == 0x1a && left_args[1] == 0x1b && left_args[2] == 0x1c);

	what = "leave straight to thread_exception_return";
	leave_to = (uintptr_t)exception_return;
	kp_leave_env.text = leave_to;
	CHECK(!enter());
	CHECK(left == 0 && returned_to_user == 1 && orig_calls == 0 && left_count == 0);

	/* the kernel's text and nothing else: its first and last byte, and one to each side */
	what = "leave, text bounds";
	leave_to = (uintptr_t)leave_fn;
	kp_leave_env.text = leave_to - 15;
	kp_leave_env.text_size = 16;
	CHECK(!enter());
	kp_leave_env.text_size = 15;
	CHECK(enter());
	passed();
	kp_leave_env.text = leave_to + 1;
	kp_leave_env.text_size = 16;
	CHECK(enter());
	passed();
	leave_to = 0;
	CHECK(enter());
	passed();

	/* if even thread_exception_return came back, the thread must stop there, never run on into other code */
	what = "nothing after the leave";
	leave_to = (uintptr_t)leave_fn;
	kp_leave_env = (struct kp_leave_env){ leave_to, 1, (uintptr_t)comes_back };
	fflush(NULL);
	pid_t p = fork();
	if (p == 0) {
		signal(SIGILL, stopped);
		enter();
		_exit(0);
	}
	int st = 0;
	CHECK(p > 0 && waitpid(p, &st, 0) == p && WIFEXITED(st) && WEXITSTATUS(st) == 43);
	kp_stub_clear(plain);
	kp_stub_clear(flagged);
}

/* a stub is one site's for good; a late thread at its entry must never meet another's handler or original */
static void
pool(void)
{
	unsigned a = 0, b = 0, c = 0;
	what = "pool";
	CHECK(kp_stub_get(0x3000, 0x10, 0, &a) == 0 && kp_stub_get(0x3000, 0x10, 0, &b) == 0 && a == b);
	CHECK(kp_stubs[a].site == 0x3000 && kp_stubs[a].original == 0x10 && kp_stubs[a].flags == 0 && kp_stubs[a].handler == NULL);
	CHECK(kp_stub_get(0x3000, 0x20, 0, &b) == 0 && b != a);
	CHECK(kp_stub_get(0x3001, 0x10, 0, &c) == 0 && c != a && c != b);
	CHECK(kp_stub_get(0x3000, 0x10, KP_ORIGINAL_NEVER_RETURNS, &c) == 0 && c != a && c != b);
	/* armed, or a thread still inside: not handed out again */
	kp_stub_arm(a, handler);
	CHECK(kp_stubs[a].handler == handler);
	CHECK(kp_stub_get(0x3000, 0x10, 0, &c) == 0 && c != a);
	kp_stub_clear(a);
	kp_stubs[a].count = 1;
	CHECK(!kp_stub_quiet(a));
	CHECK(kp_stub_get(0x3000, 0x10, 0, &b) == 0 && b == c);
	kp_stubs[a].count = 0;
	CHECK(kp_stub_quiet(a));
	/* entries are distinct, and a line apart in the table */
	for (unsigned i = 0; i < KP_MAX_STUBS; i++)
		for (unsigned j = 0; j < i; j++)
			CHECK(kp_stub_entry(i) != kp_stub_entry(j));
	CHECK(sizeof(struct kp_stub) == 64 && (uintptr_t)kp_stubs % 64 == 0);
	/* platform: 10.9's fbt patches a function's push %rbp; mov %rsp, %rbp and its closing pop %rbp (or leave); ret. A probe
	   there would run in every hooked call */
	const uint8_t *from = (const uint8_t *)(uintptr_t)kp_stub_entry(0), *at;
	for (at = from; !(at[0] == 0x0f && at[1] == 0x0b); at++)		/* to the ud2 at its end */
		CHECK(memcmp(at, "\x55\x48\x89\xe5", 4) != 0 && memcmp(at, "\x5d\xc3", 2) != 0 && memcmp(at, "\xc9\xc3", 2) != 0);
	CHECK(at - from > 16 * KP_MAX_STUBS);
	/* the last entry reaches the last stub; then there are none, and a site's own still answers */
	unsigned n = 0, last = 0, i;
	while (kp_stub_get(0x4000 + n, (uintptr_t)orig, 0, &i) == 0) {
		last = i;
		n++;
	}
	CHECK(kp_stub_get(0x9000, 0x10, 0, &i) == ENOSPC && n > 0 && last == KP_MAX_STUBS - 1);
	CHECK(kp_stub_get(0x4000 + n - 1, (uintptr_t)orig, 0, &i) == 0 && i == last);
	stub = last;
	answer = KP_RETURN;
	value = 9;
	kp_stub_arm(last, handler);
	CHECK(enter() && handled == 1 && out.rax == 9);
	kp_stub_clear(last);
}

/* ---- the drain: a handler's memory goes away as soon as its stub is quiet. 10,000 rounds or 10 seconds: built with
   KP_TEST_READ_BEFORE_COUNT, it nearly always faults within one ---- */
#define THREADS 8
static volatile uint32_t *page;		/* what the kext would take with it */
static volatile int stop;
static uint64_t drain_entry;
static uint64_t ran, went_by;
static void
page_handler(struct kp_call *c)
{
	uint32_t v = page[0];
	__asm__ volatile("pause");
	v += page[1];			/* and still there at its end */
	c->answer = KP_RETURN;
	c->value = 1000 + v;
}
static uint64_t drain_orig(void) { return 1; }
static void *
through(void *arg)
{
	uint64_t mine[2] = { 0, 0 };
	unsigned n = 0;
	(void)arg;
	while (!stop) {
		uint64_t v = ((uint64_t (*)(void))(uintptr_t)drain_entry)();
		if (v != 1 && v != 1003)
			_exit(3);
		mine[v == 1003]++;
		/* with more threads than CPUs, the one that takes the handler away must get its turn */
		if ((++n & 63) == 0)
			sched_yield();
	}
	__atomic_fetch_add(&went_by, mine[0], __ATOMIC_SEQ_CST);
	__atomic_fetch_add(&ran, mine[1], __ATOMIC_SEQ_CST);
	return NULL;
}
static void fault(int sig) { (void)sig; static const char m[] = "a thread was in the handler after its stub was quiet\n"; write(2, m, sizeof m - 1); _exit(42); }

static void
drain(void)
{
	const size_t size = 16384;	/* platform: an Apple Silicon Mac's page, for Rosetta */
	pthread_t t[THREADS];
	unsigned i, rounds;
	struct timeval t0, t1;
	what = "drain";
	page = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
	page[0] = 1;
	page[1] = 2;
	signal(SIGSEGV, fault);
	signal(SIGBUS, fault);
	CHECK(kp_stub_get(0xd000, (uintptr_t)drain_orig, 0, &i) == 0);
	drain_entry = kp_stub_entry(i);
	for (int n = 0; n < THREADS; n++)
		pthread_create(&t[n], NULL, through, NULL);
	gettimeofday(&t0, NULL);
	for (rounds = 0; rounds < 10000; rounds++) {
		mprotect((void *)(uintptr_t)page, size, PROT_READ);
		kp_stub_arm(i, page_handler);
		if (rounds % 4 != 0)
			sched_yield();
		kp_stub_clear(i);
		while (!kp_stub_quiet(i))
			sched_yield();
		mprotect((void *)(uintptr_t)page, size, PROT_NONE);
		sched_yield();
		gettimeofday(&t1, NULL);
		if (t1.tv_sec - t0.tv_sec >= 10)
			break;
	}
	stop = 1;
	for (int n = 0; n < THREADS; n++)
		pthread_join(t[n], NULL);
	printf("kpatch_stub: %u rounds, %llu through the handler, %llu past it\n", rounds, (unsigned long long)ran,
	    (unsigned long long)went_by);
	CHECK(rounds >= 100 && ran > 0 && went_by > 0 && kp_stubs[i].count == 0);
}

int
main(int argc, char **argv)
{
	if (argc > 1 && strcmp(argv[1], "drain") == 0) {
		drain();
	} else {
		answers();
		pool();
	}
	if (failures == 0)
		printf("kpatch_stub OK\n");
	return failures != 0;
}
