// The arm64 __cxa_init_primary_exception back-fill (src/arm64/cxxabi_init_primary_exception.cpp),
// called by its own name, ___recaulk_impl___cxa_init_primary_exception, so a macOS that has the
// function still runs Recaulk's body; and the running system's own, found with dlsym, compared
// with it field by field. A plain arm64 program, as every third-party program is. Prints one
// "PASS name" or "FAIL name: why" per check, and "FACT ..." for what it measured; exits non-zero
// on any FAIL.
//
// UNVERIFIED: macOS 11, 12, 13 and 14 arm64, the only systems where the back-fill runs in earnest,
// have never run this. Revisit the first time the family has an arm64 host or VM on one of them.
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <dlfcn.h>
#include <exception>
#include <typeinfo>

typedef void *(*init_fn)(void *, std::type_info *, void (*)(void *));
extern "C" {
void *recaulk_impl(void *, std::type_info *, void (*)(void *)) throw() __asm__("___recaulk_impl___cxa_init_primary_exception");
void *recaulk_public(void *, std::type_info *, void (*)(void *)) throw() __asm__("___cxa_init_primary_exception");
extern void *recaulk_slot __asm__("___recaulk_slot___cxa_init_primary_exception");
void *__cxa_allocate_exception(size_t) throw();
void __cxa_free_exception(void *) throw();
void __cxa_increment_exception_refcount(void *) throw();
void __cxa_decrement_exception_refcount(void *) throw();
void __cxa_rethrow_primary_exception(void *);
extern void *recaulk_trace_object;
extern int recaulk_trace_n;
struct recaulk_trace_step { char what; size_t before, after; };
extern recaulk_trace_step recaulk_trace[8];
}

static int failed = 0;
static void check(const char *name, bool ok, const char *why) {
  if (ok) std::printf("PASS %s\n", name);
  else { std::printf("FAIL %s: %s\n", name, why); failed = 1; }
}

// XPACI x16: strips a pointer's authentication code, signed or not (ARMv8.3; every Apple Silicon Mac).
static uintptr_t strip(uintptr_t v) {
  __asm__ volatile("mov x16, %0\n\t.inst 0xDAC143F0\n\tmov %0, x16" : "+r"(v) : : "x16");
  return v;
}

static const char *const field_names[16] = {
    "reserve", "referenceCount", "exceptionType", "exceptionDestructor", "unexpectedHandler",
    "terminateHandler", "nextException", "handlerCount+handlerSwitchValue", "actionRecord",
    "languageSpecificData", "catchTemp", "adjustedPtr", "exception_class", "exception_cleanup",
    "private_1", "private_2"};
static uintptr_t field(void *object, int i) { return reinterpret_cast<uintptr_t *>(object)[i - 16]; }
static size_t refcount(void *object) { return field(object, 1); }

static int destroyed = 0;
static void dest(void *) { destroyed++; }
static std::type_info *int_type() { return const_cast<std::type_info *>(&typeid(int)); }

static void *fresh(void) {
  void *o = __cxa_allocate_exception(16);
  std::memset(o, 0xA5, 16);
  return o;
}

// A plain call: header, object, reference count and the C++ runtime's state.
static void plain(const char *who, init_fn init, bool traced) {
  char n[128];
  void *o = fresh();
  int uncaught = std::uncaught_exceptions();
  destroyed = 0;
  if (traced) { recaulk_trace_object = o; recaulk_trace_n = 0; }
  void *r = init(o, int_type(), dest);
  recaulk_trace_object = 0;
  unsigned char want[16];
  std::memset(want, 0xA5, 16);
#define NAME(s) (std::snprintf(n, sizeof n, "%s-%s", who, s), n)
  check(NAME("object-untouched"), !std::memcmp(o, want, 16), "the call wrote the object, which is not constructed yet");
  check(NAME("returns-header"), r == static_cast<char *>(o) - 128, "did not return the header's start, the object less 128");
  check(NAME("refcount-0"), refcount(o) == 0, "the reference count is not 0 after the call");
  check(NAME("type"), field(o, 2) == reinterpret_cast<uintptr_t>(int_type()), "exceptionType is not the type_info given");
  check(NAME("destructor"), strip(field(o, 3)) == reinterpret_cast<uintptr_t>(&dest), "exceptionDestructor is not the destructor given");
  check(NAME("terminate"), strip(field(o, 5)) == reinterpret_cast<uintptr_t>(std::get_terminate()), "terminateHandler is not the current one");
  check(NAME("exception-class"), field(o, 12) == 0x434C4E47432B2B00ULL, "exception_class is not CLNGC++\\0");
  check(NAME("uncaught-unchanged"), std::uncaught_exceptions() == uncaught, "uncaught_exceptions() changed");
  check(NAME("no-current-exception"), !std::current_exception(), "current_exception() is not null outside a handler");
  check(NAME("not-destroyed"), destroyed == 0, "the destructor ran during the call");
  if (traced) {
    // __cxa_throw 1; __cxa_current_primary_exception 1 -> 2; __cxa_end_catch 2 -> 1; then stored 0
    bool steps = recaulk_trace_n == 2 && recaulk_trace[0].what == 'p' && recaulk_trace[0].before == 1 &&
                 recaulk_trace[0].after == 2 && recaulk_trace[1].what == 'e' && recaulk_trace[1].before == 2 &&
                 recaulk_trace[1].after == 1;
    char why[160];
    std::snprintf(why, sizeof why, "want current_primary 1->2, end_catch 2->1; got %d steps, first %c %zu->%zu",
                  recaulk_trace_n, recaulk_trace_n ? recaulk_trace[0].what : '-', recaulk_trace_n ? recaulk_trace[0].before : 0,
                  recaulk_trace_n ? recaulk_trace[0].after : 0);
    check(NAME("refcount-steps"), steps, why);
  }
  // constructed, held by two exception_ptrs, rethrown, released: destroyed once, at the last release
  *static_cast<int *>(o) = 42;
  __cxa_increment_exception_refcount(o);
  __cxa_increment_exception_refcount(o);
  check(NAME("refcount-held"), refcount(o) == 2, "two references did not make the count 2");
  int got = 0;
  try { __cxa_rethrow_primary_exception(o); } catch (int v) { got = v; } catch (...) { got = -1; }
  check(NAME("rethrown"), got == 42, got == -1 ? "rethrown, but not caught as int" : "not rethrown");
  __cxa_decrement_exception_refcount(o);
  check(NAME("held-not-destroyed"), destroyed == 0, "destroyed while a reference was still held");
  __cxa_decrement_exception_refcount(o);
  check(NAME("released-destroyed-once"), destroyed == 1, "the last release did not run the destructor exactly once");
#undef NAME
}

// make_exception_ptr's failure path (initialised, never constructed, freed) has no check of its own: it could
// not fail on its own, since __cxa_free_exception reads neither the reference count nor the destructor, so the
// drop's outcome is the state init leaves. "The destructor never runs on init then drop" is proved by
// *-not-destroyed (init itself ran no destructor) and *-refcount-0 (init leaves no reference whose release
// would run it); a dropped check passed with the "= 0" store deleted, which *-refcount-0 catches.

// Inside a handler, two deep: the caught-exception stack and uncaught_exceptions() are as they were.
static void nested(const char *who, init_fn init) {
  char n[128];
  try {
    throw 1;
  } catch (int) {
    try {
      throw 2L;
    } catch (long) {
      std::exception_ptr inner = std::current_exception();
      int uncaught = std::uncaught_exceptions();
      void *o = fresh();
      init(o, int_type(), dest);
      std::snprintf(n, sizeof n, "%s-nested-current", who);
      check(n, std::current_exception() == inner, "current_exception() inside the handler is no longer the one it caught");
      std::snprintf(n, sizeof n, "%s-nested-uncaught", who);
      check(n, std::uncaught_exceptions() == uncaught, "uncaught_exceptions() changed inside the handler");
      std::snprintf(n, sizeof n, "%s-nested-refcount-0", who);
      check(n, refcount(o) == 0, "the reference count is not 0 after a call inside a handler");
      __cxa_free_exception(o);
      try { throw; } catch (long v) {
        std::snprintf(n, sizeof n, "%s-nested-rethrow-inner", who);
        check(n, v == 2, "a rethrow inside the handler did not rethrow its own exception");
      }
    }
    std::snprintf(n, sizeof n, "%s-nested-outer-restored", who);
    try { throw; } catch (int v) { check(n, v == 1, "the outer handler's exception changed"); } catch (...) { check(n, false, "the outer handler rethrew something else"); }
  }
  std::snprintf(n, sizeof n, "%s-nested-none-after", who);
  check(n, !std::current_exception(), "current_exception() is not null after the handlers");
}

// From a destructor that unwinding runs: one exception is in flight before and after.
static init_fn unwinding_init;
static int unwinding_before, unwinding_after;
static bool unwinding_current;
struct Unwinding {
  ~Unwinding() {
    unwinding_before = std::uncaught_exceptions();
    void *o = fresh();
    unwinding_init(o, int_type(), dest);
    unwinding_after = std::uncaught_exceptions();
    unwinding_current = !std::current_exception();
    __cxa_free_exception(o);
  }
};
static void unwinding(const char *who, init_fn init) {
  char n[128];
  unwinding_init = init;
  try { Unwinding u; throw 3; } catch (int) {}
  std::snprintf(n, sizeof n, "%s-unwinding-uncaught", who);
  check(n, unwinding_before == 1 && unwinding_after == 1, "uncaught_exceptions() was not 1 before and after, while unwinding");
  std::snprintf(n, sizeof n, "%s-unwinding-current", who);
  check(n, unwinding_current, "current_exception() is not null while unwinding, outside a handler");
}

// The header each leaves, field by field; pointers compared with their authentication codes stripped.
static void differential(init_fn sys, bool in_handler) {
  void *a = fresh(), *b = fresh();
  if (in_handler) {
    try { throw 5; } catch (int) { recaulk_impl(a, int_type(), dest); sys(b, int_type(), dest); }
  } else {
    recaulk_impl(a, int_type(), dest);
    sys(b, int_type(), dest);
  }
  char why[512] = "";
  for (int i = 0; i < 16; i++) {
    if (strip(field(a, i)) != strip(field(b, i))) {
      size_t l = std::strlen(why);
      std::snprintf(why + l, sizeof why - l, "%s%s Recaulk %#lx system %#lx", l ? "; " : "", field_names[i],
                    (unsigned long)field(a, i), (unsigned long)field(b, i));
    }
  }
  check(in_handler ? "differential-header-in-handler" : "differential-header", !why[0], why);
  __cxa_free_exception(a);
  __cxa_free_exception(b);
}

int main(void) {
  std::setvbuf(stdout, 0, _IONBF, 0);
  plain("recaulk", recaulk_impl, true);
  nested("recaulk", recaulk_impl);
  unwinding("recaulk", recaulk_impl);

  // The system's own, from libc++abi's handle: RTLD_DEFAULT would find this program's exported trampoline first.
  void *abi = dlopen("/usr/lib/libc++abi.dylib", RTLD_LAZY | RTLD_NOLOAD);
  init_fn sys = abi ? reinterpret_cast<init_fn>(dlsym(abi, "__cxa_init_primary_exception")) : 0;
  Dl_info info;
  if (sys && !(dladdr(reinterpret_cast<void *>(sys), &info) && info.dli_fname && !std::strcmp(info.dli_fname, "/usr/lib/libc++abi.dylib"))) sys = 0;
  if (sys) {
    // What a plain arm64 process's libc++abi writes: the "must crash" test of an unsigned destructor needs a
    // libc++abi that authenticates, and arm64e's signs these three; whether a plain arm64 process's does is measured here.
    void *o = fresh();
    sys(o, int_type(), dest);
    bool signed_any = false;
    for (int i = 3; i <= 5; i++) {
      std::printf("FACT system %s raw %#lx stripped %#lx\n", field_names[i], (unsigned long)field(o, i), (unsigned long)strip(field(o, i)));
      signed_any = signed_any || field(o, i) != strip(field(o, i));
    }
    __cxa_free_exception(o);
    std::printf("FACT a plain arm64 process's libc++abi (%s) %s the header's function pointers\n", info.dli_fname, signed_any ? "signs" : "does not sign");
    check("plain-arm64-unsigned", !signed_any,
          "this macOS signs them for a plain arm64 process: tests/arm64-cxxabi.sh's mutants assume it does not, so revisit them");
    plain("system", sys, false);
    nested("system", sys);
    unwinding("system", sys);
    differential(sys, false);
    differential(sys, true);
  } else {
    std::printf("FACT this macOS's libc++abi has no __cxa_init_primary_exception: no differential\n");
  }

  // The public name, the forwarding trampoline: the system's own where it has one, Recaulk's otherwise.
  void *o = fresh();
  recaulk_public(o, int_type(), dest);
  __cxa_free_exception(o);
  void *want = sys ? reinterpret_cast<void *>(sys) : reinterpret_cast<void *>(&recaulk_impl);
  check("forwarded", recaulk_slot == want, sys ? "the public name did not forward to the system's own" : "the public name did not fall back to Recaulk's");
  return failed;
}
