/*
 * ___recaulk_system_dlsym, the system's dlsym as librecaulk.a's own members reach it.
 *
 * spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md section 2 "Recaulk's own lookups bypass the fallback" --
 * build/build-tree.sh renames _dlsym to ___recaulk_system_dlsym in every other member of librecaulk.a (its own
 * back-fills, MacPorts' members and the trampolines' fwd-resolve.o), so their dlsym(RTLD_NEXT, ...) lookups never meet
 * the dlsym override's fallback. This member alone is not renamed, so it calls libSystem's dlsym. It is weak, so the
 * dlsym override's strong definition wins in a link that opts in; in one that does not, this is all that changes. It
 * is hidden, so no consumer exports it; libRecaulkSystem.dylib does not carry it.
 *
 * spec: RTLD_NEXT searches the images after the one that calls dlsym. That caller is now this member, which is linked
 * into the same image as every member calling it, so a lookup finds what it found before.
 */
#include <dlfcn.h>

__attribute__((weak, visibility("hidden")))
void *__recaulk_system_dlsym(void *handle, const char *name);

void *__recaulk_system_dlsym(void *handle, const char *name) {
  return dlsym(handle, name);
}
