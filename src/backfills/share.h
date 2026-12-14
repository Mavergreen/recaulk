/*
 * share.h -- one block of data per piece of cross-image state, shared by every Recaulk copy in a process.
 *
 * Every ___recaulk_ name is a private extern, so the copies of librecaulk.a in one process (the main program, a
 * dylib, each bundle loaded with dlopen(RTLD_LOCAL), as Python loads extension modules) and libRecaulkSystem.dylib's
 * never bind to each other. State one copy creates and another uses (a lock waiters and wakers meet on, a table of
 * recorded actions) lives instead in a block that all copies share.
 *
 * RECAULK_SHARE_DEFINE(id, version, type, name) defines the copy's own block, a statically initialised `type name`
 * (an initialiser may follow the macro), and a record of it in the image's __DATA,__recaulk_share section, written
 * at link time: no constructor runs. name_shared() returns the block every copy uses. Its first call in each copy
 * asks __recaulk_share_block once (pthread_once) and keeps the answer.
 *
 * __recaulk_share_block(id, version, size, own) returns the block of the anchor, the first image in dyld order
 * whose section holds a record of (id, version, size), or own if none does. The anchor is pinned (dlopen
 * RTLD_NOLOAD | RTLD_NODELETE; the main executable needs none) before its block is used. dyld never puts an image
 * ahead of one already loaded; it removes images on dlclose and closes the gap, but never a pinned one, and a scan
 * that sees the list move starts again. So every copy that asks, at any time and on any thread, finds the same
 * anchor, with no election state and no race. An image that cannot be pinned is passed over. Every copy passes it
 * over alike while that holds, but whether it holds can change (an image being unloaded pins at first and then
 * not), so copies that ask at different times may then use different blocks: what every copy did before blocks
 * were shared.
 *
 * A block is data only: every copy carries the code that works on it, so it does not matter which copy's block is
 * used, only that all use one. A block is statically initialised (zeroes, PTHREAD_MUTEX_INITIALIZER), so the
 * anchor's is valid from load. A shipped (id, version) is frozen with its layout forever; new state, or a new layout,
 * takes a new id or version, and copies of different versions keep their own blocks, which is what every copy did
 * before blocks were shared.
 *
 * A record is self-describing (magic, ABI, record size, id, version, size, block): several members define blocks,
 * and the linker gives their contributions to the section no order, so there is no table header. Every record, of
 * any ABI, begins with three uint32_t: magic, abi and record_size, the record's whole length in bytes. A reader
 * steps from record to record by record_size and passes over a record whose magic or ABI it does not know, so a
 * later ABI's records may share the section with ABI 1's, in any order (tests/share-anchor-test.sh foreign_abi). A
 * record_size that is not a multiple of 8, is less than 16 (or, at ABI 1, less than an ABI 1 record), or runs past
 * the section's end is not a record: the reader stops reading that image's section there. Every record, of any
 * ABI, is aligned to exactly 8 bytes, no more, so the linker never pads between contributions and a reader never
 * meets a record_size of 0 between records. This rule is frozen with ABI 1.
 *
 * platform: 10.9's pthread_once holds the once-control's spin lock while the lookup runs (it scans the images and
 *           may call dladdr and dlopen), so the copy's other threads' first calls wait for it, which is the point. A
 *           fork in another thread while a lookup runs leaves the child's once-control locked: the child's first
 *           ulock or spawn-chdir call in that copy then spins forever. Only a child that does not exec at once is
 *           exposed, as it is to every lock its parent held at the fork.
 */
#ifndef RECAULK_SHARE_H
#define RECAULK_SHARE_H

#include <pthread.h>
#include <stddef.h>
#include <stdint.h>

/* Block ids, ABI 1. An id is never reused, and each (id, version) layout is frozen once shipped. */
enum {
    RECAULK_SHARE_ULOCK = 1,
    RECAULK_SHARE_SPAWN_CHDIR = 2,
    RECAULK_SHARE_KQUEUE_CLOSE = 3,
    RECAULK_SHARE_CONTINUOUS_TIME = 4,
};

#define RECAULK_SHARE_MAGIC 0x52435348u /* 'RCSH' */
#define RECAULK_SHARE_ABI 1u

/* One record, ABI 1: frozen. record_size is sizeof(struct __recaulk_share_record); reserved is 0. */
struct __recaulk_share_record {
    uint32_t magic;
    uint32_t abi;
    uint32_t record_size;
    uint32_t id;
    uint32_t version;
    uint32_t reserved;
    uint64_t size;
    void *block;
};

void *__recaulk_share_block(uint32_t id, uint32_t version, size_t size, void *own);

/* __recaulk_pin_self() pins the image holding this copy (dlopen RTLD_LOCAL | RTLD_NOLOAD | RTLD_NODELETE), so a
 * dlclose never unloads it. A copy calls it when it first starts something that runs its own code later:
 * socket_close.c's helper thread, pselect.c's per-thread kqueue key destructor and fork handler, dispatch_modern.c's
 * block state, whose deallocator is the creating copy's. It takes dyld's lock, so it is called never under a lock
 * or once of this copy. It runs on every macOS. A program's own copy needs no pin and makes no dyld call; any other
 * tries once, whether or not the pin takes. errno is kept; a failed pin may leave dlerror() set. */
void __recaulk_pin_self(void);

/* platform: `used` keeps the record through -dead_strip and LTO (clang marks it no_dead_strip on Mach-O), and the
 *           record keeps the block it points at */
#define RECAULK_SHARE_DEFINE(id, version, type, name)                                                       \
    static type name;                                                                                       \
    static struct __recaulk_share_record name##_share_record                                                \
        __attribute__((used, section("__DATA,__recaulk_share"), aligned(8))) = {                            \
            RECAULK_SHARE_MAGIC, RECAULK_SHARE_ABI, sizeof(struct __recaulk_share_record), (id), (version), \
            0, sizeof(type), &name };                                                                       \
    static pthread_once_t name##_share_once = PTHREAD_ONCE_INIT;                                            \
    static type *name##_share_found;                                                                        \
    static void name##_share_find(void) {                                                                   \
        name##_share_found = (type *)__recaulk_share_block((id), (version), sizeof(type), &name);           \
    }                                                                                                       \
    static __attribute__((unused)) type *name##_shared(void) {                                              \
        pthread_once(&name##_share_once, name##_share_find);                                                \
        return name##_share_found;                                                                          \
    }                                                                                                       \
    static type name

#endif
