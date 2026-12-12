/*
 * dlsym, answering a failed lookup from the back-fill tables of the groups a program activated; librecaulk-dlsym.a's.
 *
 * spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md section 2 -- the system's dlsym first, with the same
 * handle and name, its result returned unchanged when it finds one; otherwise the back-fill an activated group's
 * table holds for exactly that name, after consuming the system's pending error with dlerror(); otherwise NULL, the
 * pending error left as it was. Any handle: a framework's, RTLD_DEFAULT, RTLD_NEXT, RTLD_SELF or RTLD_MAIN_ONLY.
 *
 * spec: 2026-12-09-dlsym-backfills-design.md section 1 (revised 2026-12-09) -- this member and the group members
 * (build/dlsym-groups.sh) are librecaulk-dlsym.a, never librecaulk.a: a linker resolves any undefined _dlsym from an
 * archive that defines it, so only a link naming this archive can take Recaulk's dlsym. A group's activator
 * ___recaulk_dlsym_<group> refers to ___recaulk_dlsym_member, so naming it links this member; its table lies in this
 * image's __DATA,__recaulk_dlsym. Nothing here refers to a table, so only an activated group's table is there.
 *
 * spec: 2026-12-09-dlsym-backfills-design.md section 2 "Reaching the system's dlsym" -- the strong
 * ___recaulk_system_dlsym. librecaulk.a's members call the system's dlsym through that name, and its weak default
 * (src/dlsym/system_dlsym_default.c) imports _dlsym, which in an image holding this member binds to the dlsym below:
 * their RTLD_NEXT lookups would meet the tables, and a forwarder could be answered with itself. This definition
 * overrides the default, and never names _dlsym: it finds libdyld's at run time, in the image that exports
 * NSLookupSymbolInImage, by that function, as src/overrides/dlopen_interpose.c finds dlopen: lazily, on the first
 * call; with no allocation; never through the image's own _dlsym. A failed lookup aborts, naming itself, since every
 * caller would otherwise get NULL unexplained.
 *
 * spec: RTLD_NEXT and RTLD_SELF resolve against the image that calls libdyld's dlsym. That caller is
 * ___recaulk_system_dlsym, linked into the caller's own image, so a lookup resolves as the caller's own call would.
 * That holds because the override is hidden: only code in its own image binds to it.
 *
 * spec: 2026-12-09-dlsym-backfills-design.md section 2 "Scope" -- dlsym is hidden (private external), so a consumer
 * dylib linking this archive answers its own lookups but exports no dlsym: its clients' dlsym stays libSystem's, their
 * RTLD_NEXT and RTLD_SELF their own, and no image is answered from another's tables. A reference in the same link still
 * binds to it ahead of libSystem's export.
 */
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <mach-o/loader.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* platform: weak, so a dyld without them reaches the resolver's message below rather than failing the launch */
extern NSSymbol NSLookupSymbolInImage(const struct mach_header *, const char *, uint32_t) __attribute__((weak_import));
extern void *NSAddressOfSymbol(NSSymbol) __attribute__((weak_import));

typedef void *(*recaulk_dlsym_fn)(void *, const char *);

/* platform: written once per racing first caller, each with the same address, so a relaxed atomic suffices */
static recaulk_dlsym_fn recaulk_system_dlsym_address;

static recaulk_dlsym_fn recaulk_find_system_dlsym(void) {
  Dl_info image;
  NSSymbol symbol;
  if (!NSLookupSymbolInImage || !NSAddressOfSymbol) return 0;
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
      static const char message[] = "librecaulk-dlsym.a: cannot find the system's dlsym in libdyld\n";
      (void)write(2, message, sizeof message - 1);
      abort();
    }
    __atomic_store_n(&recaulk_system_dlsym_address, real, __ATOMIC_RELAXED);
  }
  return real(handle, name);
}

struct __recaulk_dlsym_entry {
  const char *name;
  void *address;
};

/* spec: build/dlsym-groups.sh -- the anchor each group's activator refers to */
__attribute__((visibility("hidden")))
const char __recaulk_dlsym_member = 0;

/* platform: the linker's own name for the image's mach header, in ld64 and ld64.lld alike */
extern const struct mach_header_64 __dso_handle;

static void *recaulk_dlsym_table_lookup(const char *name) {
  unsigned long size = 0;
  const struct __recaulk_dlsym_entry *table =
      (const struct __recaulk_dlsym_entry *)getsectiondata(&__dso_handle, "__DATA", "__recaulk_dlsym", &size);
  size_t i;
  if (!table) return NULL;
  for (i = 0; i < size / sizeof *table; i++) {
    if (strcmp(table[i].name, name) == 0) return table[i].address;
  }
  return NULL;
}

__attribute__((visibility("hidden")))
void *dlsym(void *handle, const char *name);

void *dlsym(void *handle, const char *name) {
  void *found;
  /* spec: 2026-12-09-dlsym-backfills-design.md section 5 -- a NULL name gives NULL, no crash. 10.9's own dlsym
   * dereferences it, so it never reaches the system's; dlerror() is left as it was, reporting nothing new. */
  if (!name) return NULL;
  found = __recaulk_system_dlsym(handle, name);
  if (found) return found;
  found = recaulk_dlsym_table_lookup(name);
  if (found) (void)dlerror();
  return found;
}
