/*
 * dlsym, answering a failed lookup from the back-fill tables of the groups a program activated.
 *
 * spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md section 2 -- the system's dlsym first, with the same
 * handle and name, its result returned unchanged when it finds one; otherwise the back-fill an activated group's
 * table holds for exactly that name, after consuming the system's pending error with dlerror(); otherwise NULL, the
 * pending error left as it was. Any handle: a framework's, RTLD_DEFAULT, RTLD_NEXT, RTLD_SELF or RTLD_MAIN_ONLY.
 *
 * spec: 2026-12-09-dlsym-backfills-design.md section 1 -- a group's member (build/dlsym-groups.sh) holds its activator ___recaulk_dlsym_<group> and its
 * table, placed in this image's __DATA,__recaulk_dlsym; its activator refers to ___recaulk_dlsym_member, so naming it
 * links this member. Nothing here refers to a table, so only an activated group's table is in the section.
 *
 * spec: 2026-12-09-dlsym-backfills-design.md section 2 "Reaching the system's dlsym" -- through ___recaulk_system_dlsym (src/dlsym/system_dlsym.c), never
 * an import of _dlsym, which in an image holding this member binds to this function. RTLD_NEXT and RTLD_SELF resolve
 * against the image holding the code that calls the system's dlsym, and this member and that one are both linked into
 * the caller's own image, so they resolve as the caller's own call would.
 *
 * Built outside build/rename-maps.sh and build-tree.sh's _dlsym rename, which would rename its own definition.
 */
#include <dlfcn.h>
#include <mach-o/getsect.h>
#include <mach-o/loader.h>
#include <stddef.h>
#include <string.h>

struct __recaulk_dlsym_entry {
  const char *name;
  void *address;
};

__attribute__((visibility("hidden")))
void *__recaulk_system_dlsym(void *handle, const char *name);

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

void *dlsym(void *handle, const char *name) {
  void *found = __recaulk_system_dlsym(handle, name);
  if (found || !name) return found;
  found = recaulk_dlsym_table_lookup(name);
  if (found) (void)dlerror();
  return found;
}
