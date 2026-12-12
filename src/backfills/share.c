/*
 * share.c -- __recaulk_share_block: the block of (id, version) that every Recaulk copy in the process uses, found in
 * the first image in dyld order that carries it (share.h says why that is the same answer for every copy).
 *
 * platform: 10.9's dyld has _dyld_image_count and _dyld_get_image_header, dladdr names the image at a header,
 *           getsectiondata (10.7) applies the image's slide, and dlopen(path, RTLD_NOLOAD | RTLD_NODELETE) pins an
 *           image already loaded (10.5): it takes a dlopen reference that is never closed and marks it never to be
 *           unmapped. Only libSystem is used, so a C program loads nothing more.
 */
#include <dlfcn.h>
#include <errno.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <mach-o/loader.h>
#include "share.h"

/* platform: getsectiondata reads the 64-bit header; Recaulk builds x86_64 only (issue #36), and a 32-bit arch would
 *           need struct mach_header and its own getsectiondata */
#ifndef __LP64__
#error "share.c reads 64-bit Mach-O headers only"
#endif

/* A record's least record_size: the three uint32_t every ABI's record begins with, rounded up to 8 (share.h) */
#define RECORD_SIZE_MIN 16u

/* The block IMAGE's section records for (id, version, size), or NULL. The walk steps by each record's record_size,
 * passing over a record of another magic or ABI, and stops at a record_size that is not one (share.h).
 * platform: nothing holds IMAGE while this reads its header and section: 10.9's dyld gives no API to hold an image
 *           across a read, and only a carrier is pinned, after this has found its record. So a dlclose of an image
 *           that no copy has pinned, on another thread while a copy's first use walks the list, can unmap what this
 *           reads (the header getsectiondata parses, or the section itself) and fault. A process that unloads
 *           modules while others make their first ulock or spawn-chdir call is the one exposed. */
static void *carried(const struct mach_header *image, uint32_t id, uint32_t version, size_t size) {
    unsigned long n = 0;
    const uint8_t *p = getsectiondata((const struct mach_header_64 *)image, "__DATA", "__recaulk_share", &n);
    if (!p) return NULL;
    for (unsigned long off = 0; n - off >= RECORD_SIZE_MIN;) {
        const struct __recaulk_share_record *r = (const struct __recaulk_share_record *)(const void *)(p + off);
        uint32_t step = r->record_size;
        if (step < RECORD_SIZE_MIN || step % 8 || step > n - off) return NULL;
        if (r->magic == RECAULK_SHARE_MAGIC && r->abi == RECAULK_SHARE_ABI) {
            if (step < sizeof *r) return NULL;
            if (r->id == id && r->version == version && r->size == size) return r->block;
        }
        off += step;
    }
    return NULL;
}

/* spec: tests/share-anchor-test.sh race_shift, race_unload, stable_dladdr_fail and unpinnable -- a test build names
 * a function the lookup calls at each step: after it reads a carrier and before it pins it (READ, where another
 * thread's dlclose could land), and before it asks dladdr for the carrier's header (DLADDR) or pins it (PIN), where
 * a nonzero answer fails that step. A shipped build has no hook. */
enum { SHARE_STEP_READ, SHARE_STEP_DLADDR, SHARE_STEP_PIN };
#ifdef RECAULK_SHARE_TEST_HOOK
int RECAULK_SHARE_TEST_HOOK(int step, const void *image);
#define HOOK(step, image) RECAULK_SHARE_TEST_HOOK((step), (image))
#else
#define HOOK(step, image) 0
#endif

/* Whether dyld's list moved since IMAGE was read at index I: an image below it unloaded, or it did. */
static int moved(uint32_t i, const struct mach_header *image) {
    return i >= _dyld_image_count() || _dyld_get_image_header(i) != image;
}

/* platform: dyld removes an image on its last dlclose and closes the gap in its list, so a scan that finds the list
 *           moved under it starts again from the first image: walking on from the same index would pass over an
 *           image that moved down into it, perhaps the first carrier. A restart happens only when the list moved (an
 *           image unloaded during the scan, or another was loaded at a carrier's header before its pin); a carrier
 *           that fails a step with the list unchanged is passed over, so a scan of a list that stays put always ends. */
void *__recaulk_share_block(uint32_t id, uint32_t version, size_t size, void *own) {
restart:
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const struct mach_header *image = _dyld_get_image_header(i);
        /* no header at an index below the count is the list moving under the read; on a list that has not moved,
         * pass over the index rather than restart forever */
        if (!image) {
            if (moved(i, image)) goto restart;
            continue;
        }
        void *block = carried(image, id, version, size);
        if (!block) continue;
        if (image->filetype == MH_EXECUTE) return block;
        (void)HOOK(SHARE_STEP_READ, image);
        /* the path pinned is the one dyld gives for this header, not for index i, which may name another image by
         * now. dladdr not knowing the header is the list moving (the image unloaded after it was read), or an
         * image it cannot name (one loaded from memory), which cannot be pinned by path and is passed over. */
        Dl_info info;
        if (HOOK(SHARE_STEP_DLADDR, image) || !dladdr(image, &info) || info.dli_fbase != (const void *)image
            || !info.dli_fname) {
            if (moved(i, image)) goto restart;
            continue;
        }
        /* platform: neither RTLD_LOCAL nor RTLD_GLOBAL, which dlopen takes as RTLD_GLOBAL; on 10.9's dyld that
         *           neither makes an image loaded RTLD_LOCAL global nor one loaded RTLD_GLOBAL local
         *           (tests/share-anchor-test.sh same_block and global_stays_global). A later dyld is not measured;
         *           a lookup runs there only where a copy uses its own back-fill (ulock where the system has none,
         *           spawn chdir actions before 10.15: posix_spawn_chdir.c), not where the system's call is used. */
        if (HOOK(SHARE_STEP_PIN, image) || !dlopen(info.dli_fname, RTLD_LAZY | RTLD_NOLOAD | RTLD_NODELETE)) {
            /* an image that will not pin is passed over (tests/share-anchor-test.sh unpinnable), unless the list
             * moved: then start again */
            if (moved(i, image)) goto restart;
            continue;
        }
        /* pinned: the image at this header cannot unload now, so its records can be read again safely. The block
         * counts only if they still give it: the carrier read before the pin may have unloaded since, and another
         * image been loaded at its header, which is the list moving, so start again. An image pinned on the way to
         * that (or to any other step that passes over it) stays loaded for the life of the process, whether or not
         * it ends up the anchor: harmless, as it is only memory. */
        if (carried(image, id, version, size) != block) goto restart;
        return block;
    }
    return own;
}

/* spec: tests/share-pin-test.sh -- a copy that started something that runs its code later stays loaded after dlclose;
 * one that started nothing still unloads, so this runs only where a copy starts such a thing. __dso_handle is the
 * Mach-O header of the image the linker put this copy in, read without dyld: a program's own copy needs no pin and
 * makes no dyld call (tests/share-pin-test.sh main). Any other copy tries once, pinned or not, since an image that a
 * dlopen of its own path cannot find (one loaded from memory) never becomes findable (unpinnable).
 * platform: unlike the anchor's pin above, this runs on every macOS (socket_close.c's helper and a copy's own
 *           dispatch_block_create are not 10.9-only), so it names RTLD_LOCAL: dlopen takes neither flag as
 *           RTLD_GLOBAL, and a dyld that applied that to an image already loaded would make a local bundle's exports
 *           global. On 10.9 the pin leaves a global copy global and a local one local (global, local); a later dyld
 *           is not measured. */
extern const struct mach_header __dso_handle;
static int self_pin_tried;
void __recaulk_pin_self(void) {
    if (__dso_handle.filetype == MH_EXECUTE) return;
    if (__atomic_load_n(&self_pin_tried, __ATOMIC_ACQUIRE) || __atomic_exchange_n(&self_pin_tried, 1, __ATOMIC_ACQ_REL))
        return;
    int saved = errno;
    Dl_info info;
    if (dladdr(&__dso_handle, &info) && info.dli_fbase == (const void *)&__dso_handle && info.dli_fname)
        (void)dlopen(info.dli_fname, RTLD_LAZY | RTLD_LOCAL | RTLD_NOLOAD | RTLD_NODELETE);
    errno = saved;
}
