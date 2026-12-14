/*
 * mmap, public, for libRecaulkSystem.dylib. In the dylib this replaces the weak hidden copy librecaulk.a keeps
 * for the image that links it (src/backfills/mmap_hint.c).
 *
 * JIT support shim -- custom polyfill (not from macports-legacy-support), from Wowfunhappy's jit.c: strip the
 * MAP_JIT flag (0x0800, added 10.14). Some runtimes (.NET, etc.) use MAP_JIT for JIT code pages; on 10.9 this flag
 * doesn't exist and causes mmap to fail. Then Recaulk's own __recaulk_mmap: a free address hint is honoured, and
 * everything else is the system's mmap, its argument checks included (__recaulk_mmap drops MAP_JIT before 10.14's
 * kernel too, for a program that links librecaulk.a).
 */

#include <sys/mman.h>
#include <sys/types.h>

#ifndef MAP_JIT
#define MAP_JIT 0x0800
#endif

void *__recaulk_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t offset);

void *mmap(void *addr, size_t len, int prot, int flags, int fd, off_t offset) {
	flags &= ~MAP_JIT;
	return __recaulk_mmap(addr, len, prot, flags, fd, offset);
}
