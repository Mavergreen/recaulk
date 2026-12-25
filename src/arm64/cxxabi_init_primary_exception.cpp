/*
 * __cxa_init_primary_exception (libc++abi, LLVM 18) for arm64 macOS 11 through 14 -- custom
 * polyfill (not from macports-legacy-support).
 *
 * std::make_exception_ptr calls it on memory from __cxa_allocate_exception, before it constructs
 * the object, to make an exception that is never thrown but can be rethrown. macOS 11's arm64
 * libc++abi lacks it (the 11.0 and 11.3 SDKs' libc++abi.tbd agree), and libc++'s own availability
 * table (__configuration/availability.h, LLVM 18) first expects it on macOS 15.0; every macOS that
 * has it is used instead, through the forwarding layer, so this body runs only where it is missing.
 *
 * The x86_64 back-fill writes the header itself (src/backfills/cxxabi_init_primary_exception.c).
 * This one does not: the running libc++abi decides whether the header's function pointers are
 * signed (arm64e's signs them, with a scheme no header of 11.0 documents; a plain arm64 process's,
 * measured on macOS 27 by tests/arm64-cxxabi.sh, does not), and a hand-written header would have
 * to guess that for every release. So the system writes it: __cxa_throw fills (and, where it signs,
 * signs) every field of the header the object already has, catch(...) takes it back, and only
 * referenceCount and the scratch fields, which are never signed, are written here. __cxa_throw and a catch(...) read and write the header alone, never the object,
 * which make_exception_ptr has not constructed yet.
 *
 * The reference count, step by step (tests/arm64-cxxabi.sh asserts each):
 *   __cxa_throw                        1
 *   __cxa_current_primary_exception    2, a reference this function owns
 *   __cxa_end_catch, leaving catch     1, the throw's, released by the handler's end
 *   referenceCount = 0                 0, this function's reference dropped without a release,
 *                                         which would destroy an object not yet constructed
 * Afterwards the header is as __cxa_allocate_exception plus __cxa_init_primary_exception leave
 * it: the throw's and the catch's scratch fields are cleared, and uncaught_exceptions() and the
 * caught-exception stack are as they were before the call, inside an active handler too.
 *
 * What the throw costs, that the system's own function does not (README.md "arm64"):
 * - A __cxa_throw hook (a crash reporter, a tracer) sees an object not yet constructed: one that
 *   reads it, as by calling what() on a std::exception-derived type, crashes (SIGSEGV, shown with
 *   a what()-calling hook and an object filled with 0xA5).
 * - About 11.6 KB of stack and 17 us per call on macOS 27 on an M1 (the system's own: 232 bytes
 *   and 27 ns): a 16 KB thread stack, or a small fiber or coroutine stack, can overflow. Neither
 *   figure was measured on macOS 11 to 14.
 * - __cxa_throw's first-use __cxa_get_globals allocation can abort. If the search phase failed to
 *   find this function's handler (unwind information stripped, an unwinder failure), the throw
 *   would reach std::terminate, whose default handler calls what() on the unconstructed object:
 *   SIGSEGV, not a clean abort. Neither could be triggered; the LSDA and personality survive a
 *   -dead_strip dylib link with -reexport-lc++abi.
 * - A same-thread signal handler inside the call sees uncaught_exceptions() one higher and
 *   current_exception() returning the unconstructed object.
 *
 * UNVERIFIED: no macOS 11, 12, 13 or 14 arm64 host has run this; the tests run it on a later
 * macOS, whose own function the forwarding layer would otherwise pick. Revisit the first time the
 * family has an arm64 host or VM on macOS 11 to 14.
 */

#include <stddef.h>
#include <stdint.h>
#include <typeinfo>

extern "C" {
void __cxa_throw(void *, std::type_info *, void (*)(void *)) __attribute__((noreturn));
void *__cxa_current_primary_exception(void) throw();
void *__cxa_init_primary_exception(void *, std::type_info *, void (*)(void *)) throw();
}

namespace {
/* macOS 11's arm64 __cxa_exception, counted back from the object: LLVM pads the header to 16
   bytes at the front (reserve), so these offsets are x86_64's (tests/arm64-cxxabi.sh compares
   them with the running system's own function). */
struct header {
  void *reserve;
  size_t referenceCount;
  std::type_info *exceptionType;
  void (*exceptionDestructor)(void *);
  void (*unexpectedHandler)(void);
  void (*terminateHandler)(void);
  void *nextException;
  int handlerCount, handlerSwitchValue;
  const unsigned char *actionRecord, *languageSpecificData;
  void *catchTemp, *adjustedPtr;
  uint64_t exception_class;
  void (*exception_cleanup)(int, void *);
  uintptr_t private_1, private_2;
};
static_assert(sizeof(header) == 128, "the arm64 __cxa_exception header");
static_assert(offsetof(header, referenceCount) == 8, "referenceCount is the object's -120");
}

void *__cxa_init_primary_exception(void *object, std::type_info *tinfo, void (*dest)(void *)) throw() {
  header *h = reinterpret_cast<header *>(static_cast<char *>(object) - sizeof(header));
  try {
    __cxa_throw(object, tinfo, dest);
  } catch (...) {
    (void)__cxa_current_primary_exception();
  }
  h->referenceCount = 0;
  h->nextException = 0;
  h->handlerCount = 0;
  h->handlerSwitchValue = 0;
  h->actionRecord = 0;
  h->languageSpecificData = 0;
  h->catchTemp = 0;
  h->adjustedPtr = 0;
  h->private_1 = 0;
  h->private_2 = 0;
  return h;
}
