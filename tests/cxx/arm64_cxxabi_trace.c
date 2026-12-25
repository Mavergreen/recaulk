/* The two libc++abi calls the arm64 back-fill makes between its throw and its return, defined
   in the test program so the back-fill's own calls bind here: each records the traced object's
   reference count before and after the system's own, which it then is. */
#include <dlfcn.h>
#include <stddef.h>

void *recaulk_trace_object;
int recaulk_trace_n;
struct recaulk_trace_step { char what; size_t before, after; } recaulk_trace[8];

static size_t count(void) { return *(size_t *)((char *)recaulk_trace_object - 120); }
static void record(char what, size_t before) {
  if (recaulk_trace_n < 8) {
    recaulk_trace[recaulk_trace_n].what = what;
    recaulk_trace[recaulk_trace_n].before = before;
    recaulk_trace[recaulk_trace_n].after = count();
  }
  recaulk_trace_n++;
}

void *__cxa_current_primary_exception(void) {
  static void *(*real)(void);
  if (!real) real = (void *(*)(void))dlsym(RTLD_NEXT, "__cxa_current_primary_exception");
  size_t before = recaulk_trace_object ? count() : 0;
  void *p = real();
  if (recaulk_trace_object) record('p', before);
  return p;
}

void __cxa_end_catch(void) {
  static void (*real)(void);
  if (!real) real = (void (*)(void))dlsym(RTLD_NEXT, "__cxa_end_catch");
  size_t before = recaulk_trace_object ? count() : 0;
  real();
  if (recaulk_trace_object) record('e', before);
}
