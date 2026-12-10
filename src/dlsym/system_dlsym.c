/*
 * ___recaulk_system_dlsym, the system's dlsym as librecaulk.a's own members, and its dlsym override, reach it.
 *
 * spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md section 2 "Recaulk's own lookups bypass the fallback" --
 * build/build-tree.sh renames _dlsym to ___recaulk_system_dlsym in every other member of librecaulk.a (its own
 * back-fills, MacPorts' members and the trampolines' fwd-resolve.o), so their dlsym(RTLD_NEXT, ...) lookups never meet
 * the dlsym override's fallback (src/dlsym/dlsym.c). It is hidden, so no consumer exports it; libRecaulkSystem.dylib
 * does not carry it.
 *
 * spec: 2026-12-09-dlsym-backfills-design.md section 2 "Reaching the system's dlsym" -- this member names no _dlsym. librecaulk.a defines _dlsym (the
 * override's member), and a linker resolves an undefined _dlsym from the archive before libSystem, so a member
 * importing it would pull the override into every link that uses any member calling dlsym, activator or not; and
 * where the override is linked, an import of _dlsym binds to it, never to libSystem's. So the system's dlsym is found
 * at run time, in the image that exports NSLookupSymbolInImage (libdyld, from 10.4 through dyld4), by that function,
 * as src/overrides/dlopen_interpose.c finds dlopen: lazily, on the first call; with no allocation; never through the
 * image's own _dlsym. A failed lookup aborts, naming itself, since every caller would otherwise get NULL unexplained.
 *
 * spec: RTLD_NEXT and RTLD_SELF resolve against the image that calls dlsym. That caller is this function, linked into
 * the same image as every member calling it, so a lookup finds what it found before.
 */
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <stdlib.h>
#include <unistd.h>

typedef void *(*recaulk_dlsym_fn)(void *, const char *);

/* platform: written once per racing first caller, each with the same address, so a relaxed atomic suffices */
static recaulk_dlsym_fn recaulk_system_dlsym_address;

static recaulk_dlsym_fn recaulk_find_system_dlsym(void) {
  Dl_info image;
  NSSymbol symbol;
  if (!dladdr((const void *)&NSLookupSymbolInImage, &image) || !image.dli_fbase) return 0;
  symbol = NSLookupSymbolInImage((const struct mach_header *)image.dli_fbase, "_dlsym",
      NSLOOKUPSYMBOLINIMAGE_OPTION_RETURN_ON_ERROR);
  return symbol ? (recaulk_dlsym_fn)NSAddressOfSymbol(symbol) : 0;
}

__attribute__((visibility("hidden")))
void *__recaulk_system_dlsym(void *handle, const char *name);

void *__recaulk_system_dlsym(void *handle, const char *name) {
  recaulk_dlsym_fn real = __atomic_load_n(&recaulk_system_dlsym_address, __ATOMIC_RELAXED);
  if (!real) {
    real = recaulk_find_system_dlsym();
    if (!real) {
      static const char message[] = "librecaulk.a: cannot find the system's dlsym in libdyld\n";
      (void)write(2, message, sizeof message - 1);
      abort();
    }
    __atomic_store_n(&recaulk_system_dlsym_address, real, __ATOMIC_RELAXED);
  }
  return real(handle, name);
}
