/*
 * kevent and close/dup2 coordination that never triggers XNU 10.9/10.10's KN_STAYQUEUED | KN_DROPPING
 * spinlock timeout panic (.superpowers/research/2026-12-11-kqueue-stayqueued-drop-panic.md).
 *
 * Character devices (S_ISCHR, notably PTYs from /dev/ptmx) attach via spec_kqfilter -> filt_specattach ->
 * knote_markstayqueued, leaving KN_STAYQUEUED (0x40) set. When a thread closes such a descriptor without
 * first issuing EV_DELETE (as Go's runtime netpoller does), knote_fdclose -> kqlock2knotedrop sets
 * KN_DROPPING (0x08) without clearing KN_STAYQUEUED or setting KN_DISABLED (0x04), then drops kqlock(kq)
 * to run filt_specdetach (which clears KN_STAYQUEUED with an unlocked non-atomic byte write). Any
 * concurrent kevent() -> kqueue_process() -> knote_process() tests only KN_DISABLED, leaves the knote on
 * kq_head while rewriting 0x4a to kn_status, sees KN_DROPPING in kqlock2knoteuse, returns EJUSTRETURN
 * with kqlock(kq) still held, and loops forever on the same knote until knote_drop panics on spinlock
 * timeout. Apple fixed this in OS X 10.11 (xnu-3247.1.106, kern_event.c:428).
 *
 * By contrast, kevent(EV_DELETE) sets KN_DISABLED | KN_DROPPING (0x0c) atomically under kqlock(kq), so
 * knote_process skips the knote via the inprocess queue without touching kn_status, and knote_drop finishes
 * before close(fd) runs. So on kernels older than xnu-3247, this file tracks EV_ADD registrations for
 * EVFILT_READ/EVFILT_WRITE on S_ISCHR descriptors in a process-wide shared block (share.h,
 * RECAULK_SHARE_KQUEUE_CLOSE v1), and socket_close.c calls __recaulk_kqueue_close_before_close(fd) before
 * close, close$NOCANCEL and dup2 to issue EV_DELETE (nevents=0, matching kevent vs kevent64) first.
 *
 * kevent is a 10.9 export, so here it is weak and hidden (build/image-local-shadows.txt): it binds only
 * inside the image that links librecaulk.a, and yields to the public override src/overrides/kqueue_close_export.c
 * gives libRecaulkSystem.dylib. No constructor and no pthread_atfork handler are used: the shared block is
 * zero-initialised with PTHREAD_MUTEX_INITIALIZER (filters == 0 means empty slot; kq_plus1 == 0 means empty
 * kqueue slot), and fork safety uses an atomic pid check + CAS reset so a dlclosed copy leaves no dangling
 * callback and a forked child never blocks on a lock its parent held.
 */
#include <errno.h>
#include <limits.h>
#include <pthread.h>
#include <sched.h>
#include <stdint.h>
#include <string.h>
#include <sys/event.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <unistd.h>

#include "share.h"
#include "../xnu_version.h"

#define KQC_TABLE_CAP    256
#define KQC_BITMAP_WORDS 16 /* lock-free fast path for fds 0..1023 */
#define KQC_BITMAP_MAX   (KQC_BITMAP_WORDS * 64)
#define KQC_MAX_KQS      32

#define KQC_READ_BIT     0x1u
#define KQC_WRITE_BIT    0x2u
#define KQC_IS64_BIT     0x4u

struct kqc_entry {
    int fd;
    int kq;
    uint8_t flags; /* 0 = empty; else (KQC_READ_BIT | KQC_WRITE_BIT) [| KQC_IS64_BIT] */
};

struct kqc_kq_slot {
    int kq_plus1; /* 0 = empty; else kq + 1 */
    uint8_t is64;
};

/* Frozen at (RECAULK_SHARE_KQUEUE_CLOSE, 1): data only, zero-initialised except lock. */
struct kq_close_block {
    pthread_mutex_t lock;
    pid_t pid;
    int high_fd_count;
    int overflow;
    uint64_t fd_bits[KQC_BITMAP_WORDS];
    uint64_t kq_bits[KQC_BITMAP_WORDS];
    struct kqc_entry entries[KQC_TABLE_CAP];
    struct kqc_kq_slot kqs[KQC_MAX_KQS];
};

RECAULK_SHARE_DEFINE(RECAULK_SHARE_KQUEUE_CLOSE, 1, struct kq_close_block, g_kq_close) = {
    .lock = PTHREAD_MUTEX_INITIALIZER,
};

/* platform: xnu-3247 (OS X 10.11) clears KN_STAYQUEUED in kqlock2knotedrop and uses knote_clearstayqueued
 *           under kqlock in filt_specdetach; on 10.11+ every copy passes straight through without looking up
 *           the shared block. */
static int kernel_fixed(void) {
    static int known = -1;
    int k = __atomic_load_n(&known, __ATOMIC_RELAXED);
    if (k < 0) {
        int major = recaulk_xnu_major();
        k = (major >= 3247);
        __atomic_store_n(&known, k, __ATOMIC_RELAXED);
    }
    return k;
}

static struct kq_close_block *kqc_block(void) {
    return g_kq_close_shared();
}

/* platform: 10.9's kevent is a 6-argument syscall stub; this file defines _kevent, so it invokes SYS_kevent directly. */
static int sys_kevent(int kq, const struct kevent *cl, int nc,
                      struct kevent *el, int ne, const struct timespec *to) {
    return syscall(SYS_kevent, kq, cl, nc, el, ne, to);
}

static int is_chr_fd(int fd) {
    struct stat st;
    int saved = errno;
    int chr = (fd >= 0 && fstat(fd, &st) == 0 && S_ISCHR(st.st_mode));
    errno = saved;
    return chr;
}

static void clear_block_contents(struct kq_close_block *b) {
    memset(b->entries, 0, sizeof b->entries);
    memset(b->kqs, 0, sizeof b->kqs);
    for (int i = 0; i < KQC_BITMAP_WORDS; i++) {
        __atomic_store_n(&b->fd_bits[i], 0, __ATOMIC_RELEASE);
        __atomic_store_n(&b->kq_bits[i], 0, __ATOMIC_RELEASE);
    }
    __atomic_store_n(&b->high_fd_count, 0, __ATOMIC_RELEASE);
    __atomic_store_n(&b->overflow, 0, __ATOMIC_RELEASE);
}

static void rebuild_bitmaps_locked(struct kq_close_block *b) {
    uint64_t fb[KQC_BITMAP_WORDS];
    uint64_t kb[KQC_BITMAP_WORDS];
    int high = 0;
    memset(fb, 0, sizeof fb);
    memset(kb, 0, sizeof kb);
    for (int i = 0; i < KQC_TABLE_CAP; i++) {
        if (b->entries[i].flags == 0) continue;
        int fd = b->entries[i].fd;
        int kq = b->entries[i].kq;
        if (fd >= 0 && fd < KQC_BITMAP_MAX) fb[fd >> 6] |= (1ULL << (fd & 63));
        else if (fd >= KQC_BITMAP_MAX) high++;
        if (kq >= 0 && kq < KQC_BITMAP_MAX) kb[kq >> 6] |= (1ULL << (kq & 63));
        else if (kq >= KQC_BITMAP_MAX) high++;
    }
    for (int i = 0; i < KQC_MAX_KQS; i++) {
        if (b->kqs[i].kq_plus1 <= 0) continue;
        int kq = b->kqs[i].kq_plus1 - 1;
        if (kq < KQC_BITMAP_MAX) kb[kq >> 6] |= (1ULL << (kq & 63));
        else high++;
    }
    for (int i = 0; i < KQC_BITMAP_WORDS; i++) {
        __atomic_store_n(&b->fd_bits[i], fb[i], __ATOMIC_RELEASE);
        __atomic_store_n(&b->kq_bits[i], kb[i], __ATOMIC_RELEASE);
    }
    __atomic_store_n(&b->high_fd_count, high, __ATOMIC_RELEASE);
}

/* Ensure b belongs to the current process, resetting without taking a potentially parent-held lock after fork(). */
static void ensure_pid_ready(struct kq_close_block *b, pid_t cur) {
    for (;;) {
        pid_t owner = __atomic_load_n(&b->pid, __ATOMIC_ACQUIRE);
        if (owner == cur) return;
        if (owner < 0) {
            sched_yield();
            continue;
        }
        if (owner == 0) {
            if (__atomic_compare_exchange_n(&b->pid, &owner, -cur, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
                __atomic_store_n(&b->pid, cur, __ATOMIC_RELEASE);
                return;
            }
            continue;
        }
        /* owner > 0 && owner != cur: first caller in a forked child resets the inherited block. */
        if (__atomic_compare_exchange_n(&b->pid, &owner, -cur, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
            pthread_mutex_init(&b->lock, NULL);
            clear_block_contents(b);
            __atomic_store_n(&b->pid, cur, __ATOMIC_RELEASE);
            return;
        }
    }
}

static void record_kq_locked(struct kq_close_block *b, int kq, int is64) {
    int want = kq + 1;
    int free_slot = -1;
    for (int i = 0; i < KQC_MAX_KQS; i++) {
        if (b->kqs[i].kq_plus1 == want) {
            if (is64) b->kqs[i].is64 = 1;
            return;
        }
        if (free_slot < 0 && b->kqs[i].kq_plus1 == 0) free_slot = i;
    }
    if (free_slot >= 0) {
        b->kqs[free_slot].kq_plus1 = want;
        b->kqs[free_slot].is64 = is64 ? 1 : 0;
        if (kq < KQC_BITMAP_MAX)
            __atomic_fetch_or(&b->kq_bits[kq >> 6], (1ULL << (kq & 63)), __ATOMIC_RELEASE);
        else
            __atomic_fetch_add(&b->high_fd_count, 1, __ATOMIC_RELEASE);
    }
}

void __recaulk_kqueue_close_track_add(int kq, int fd, short filter, int is64) {
    if (kernel_fixed() || kq < 0 || fd < 0) return;
    uint8_t bit = (filter == EVFILT_READ) ? KQC_READ_BIT
                : (filter == EVFILT_WRITE) ? KQC_WRITE_BIT : 0;
    if (!bit || !is_chr_fd(fd)) return;

    struct kq_close_block *b = kqc_block();
    pid_t cur = getpid();
    ensure_pid_ready(b, cur);

    pthread_mutex_lock(&b->lock);
    record_kq_locked(b, kq, is64);
    int free_slot = -1;
    for (int i = 0; i < KQC_TABLE_CAP; i++) {
        if (b->entries[i].flags != 0 && b->entries[i].fd == fd && b->entries[i].kq == kq) {
            b->entries[i].flags |= bit | (is64 ? KQC_IS64_BIT : 0);
            pthread_mutex_unlock(&b->lock);
            return;
        }
        if (free_slot < 0 && b->entries[i].flags == 0) free_slot = i;
    }
    if (free_slot >= 0) {
        b->entries[free_slot].fd = fd;
        b->entries[free_slot].kq = kq;
        b->entries[free_slot].flags = (uint8_t)(bit | (is64 ? KQC_IS64_BIT : 0));
        if (fd < KQC_BITMAP_MAX)
            __atomic_fetch_or(&b->fd_bits[fd >> 6], (1ULL << (fd & 63)), __ATOMIC_RELEASE);
        else
            __atomic_fetch_add(&b->high_fd_count, 1, __ATOMIC_RELEASE);
        if (kq < KQC_BITMAP_MAX)
            __atomic_fetch_or(&b->kq_bits[kq >> 6], (1ULL << (kq & 63)), __ATOMIC_RELEASE);
        else
            __atomic_fetch_add(&b->high_fd_count, 1, __ATOMIC_RELEASE);
    } else {
        __atomic_store_n(&b->overflow, 1, __ATOMIC_RELEASE);
    }
    pthread_mutex_unlock(&b->lock);
}

void __recaulk_kqueue_close_track_del(int kq, int fd, short filter) {
    if (kernel_fixed() || kq < 0 || fd < 0) return;
    uint8_t bit = (filter == EVFILT_READ) ? KQC_READ_BIT
                : (filter == EVFILT_WRITE) ? KQC_WRITE_BIT : 0;
    if (!bit) return;

    struct kq_close_block *b = kqc_block();
    pid_t owner = __atomic_load_n(&b->pid, __ATOMIC_ACQUIRE);
    if (owner <= 0) return;
    if (getpid() != owner) return;

    pthread_mutex_lock(&b->lock);
    int changed = 0;
    for (int i = 0; i < KQC_TABLE_CAP; i++) {
        if (b->entries[i].flags != 0 && b->entries[i].fd == fd && b->entries[i].kq == kq) {
            b->entries[i].flags &= (uint8_t)~bit;
            if ((b->entries[i].flags & (KQC_READ_BIT | KQC_WRITE_BIT)) == 0) {
                b->entries[i].flags = 0;
                b->entries[i].fd = 0;
                b->entries[i].kq = 0;
                changed = 1;
            }
            break;
        }
    }
    if (changed) rebuild_bitmaps_locked(b);
    pthread_mutex_unlock(&b->lock);
}

static void delete_one(int kq, int fd, short filter, int is64) {
    if (is64) {
        struct kevent64_s ch64;
        memset(&ch64, 0, sizeof ch64);
        ch64.ident = (uint64_t)(unsigned int)fd;
        ch64.filter = filter;
        ch64.flags = EV_DELETE;
        (void)kevent64(kq, &ch64, 1, NULL, 0, 0, NULL);
    } else {
        struct kevent ch;
        EV_SET(&ch, (uintptr_t)fd, filter, EV_DELETE, 0, 0, NULL);
        (void)sys_kevent(kq, &ch, 1, NULL, 0, NULL);
    }
}

void __recaulk_kqueue_close_before_close(int fd) {
    if (kernel_fixed() || fd < 0) return;

    struct kq_close_block *b = kqc_block();
    pid_t owner = __atomic_load_n(&b->pid, __ATOMIC_ACQUIRE);
    if (owner <= 0) return;

    int maybe_fd = (fd < KQC_BITMAP_MAX)
        ? ((__atomic_load_n(&b->fd_bits[fd >> 6], __ATOMIC_ACQUIRE) & (1ULL << (fd & 63))) != 0)
        : (__atomic_load_n(&b->high_fd_count, __ATOMIC_ACQUIRE) > 0);
    int maybe_kq = (fd < KQC_BITMAP_MAX)
        ? ((__atomic_load_n(&b->kq_bits[fd >> 6], __ATOMIC_ACQUIRE) & (1ULL << (fd & 63))) != 0)
        : (__atomic_load_n(&b->high_fd_count, __ATOMIC_ACQUIRE) > 0);
    int ovf = __atomic_load_n(&b->overflow, __ATOMIC_ACQUIRE);

    if (!maybe_fd && !maybe_kq && !ovf) return;

    int saved = errno;
    if (getpid() != owner) {
        errno = saved;
        return;
    }

    struct { int kq; uint8_t flags; } todo[KQC_MAX_KQS];
    int ntodo = 0;

    pthread_mutex_lock(&b->lock);
    int changed = 0;
    for (int i = 0; i < KQC_TABLE_CAP; i++) {
        if (b->entries[i].flags == 0) continue;
        if (b->entries[i].fd == fd) {
            if (ntodo < KQC_MAX_KQS) {
                todo[ntodo].kq = b->entries[i].kq;
                todo[ntodo].flags = b->entries[i].flags;
                ntodo++;
            }
            b->entries[i].flags = 0;
            b->entries[i].fd = 0;
            b->entries[i].kq = 0;
            changed = 1;
        } else if (b->entries[i].kq == fd) {
            b->entries[i].flags = 0;
            b->entries[i].fd = 0;
            b->entries[i].kq = 0;
            changed = 1;
        }
    }
    if (maybe_kq) {
        int want = fd + 1;
        for (int i = 0; i < KQC_MAX_KQS; i++) {
            if (b->kqs[i].kq_plus1 == want) {
                b->kqs[i].kq_plus1 = 0;
                b->kqs[i].is64 = 0;
                changed = 1;
            }
        }
    }
    if (changed) rebuild_bitmaps_locked(b);
    if (ovf && ntodo == 0 && is_chr_fd(fd)) {
        for (int i = 0; i < KQC_MAX_KQS && ntodo < KQC_MAX_KQS; i++) {
            if (b->kqs[i].kq_plus1 > 0 && b->kqs[i].kq_plus1 - 1 != fd) {
                todo[ntodo].kq = b->kqs[i].kq_plus1 - 1;
                todo[ntodo].flags = (uint8_t)(KQC_READ_BIT | KQC_WRITE_BIT |
                                              (b->kqs[i].is64 ? KQC_IS64_BIT : 0));
                ntodo++;
            }
        }
    }
    pthread_mutex_unlock(&b->lock);

    for (int i = 0; i < ntodo; i++) {
        int is64 = (todo[i].flags & KQC_IS64_BIT) != 0;
        if (todo[i].flags & KQC_READ_BIT)  delete_one(todo[i].kq, fd, EVFILT_READ, is64);
        if (todo[i].flags & KQC_WRITE_BIT) delete_one(todo[i].kq, fd, EVFILT_WRITE, is64);
    }

    errno = saved;
}

int __recaulk_kevent(int kq, const struct kevent *changelist, int nchanges,
                     struct kevent *eventlist, int nevents,
                     const struct timespec *timeout) {
    if (!kernel_fixed() && nchanges > 0 && changelist != NULL) {
        int saved = errno;
        for (int i = 0; i < nchanges; i++) {
            short f = changelist[i].filter;
            if (f != EVFILT_READ && f != EVFILT_WRITE) continue;
            unsigned short fl = changelist[i].flags;
            if ((fl & EV_ADD) && !(fl & EV_DELETE) && changelist[i].ident <= (uintptr_t)INT_MAX) {
                __recaulk_kqueue_close_track_add(kq, (int)changelist[i].ident, f, 0);
            }
        }
        errno = saved;
    }

    int rc = sys_kevent(kq, changelist, nchanges, eventlist, nevents, timeout);

    if (!kernel_fixed() && rc >= 0 && nchanges > 0 && changelist != NULL) {
        int saved = errno;
        for (int i = 0; i < nchanges; i++) {
            short f = changelist[i].filter;
            if (f != EVFILT_READ && f != EVFILT_WRITE) continue;
            if ((changelist[i].flags & EV_DELETE) && changelist[i].ident <= (uintptr_t)INT_MAX) {
                __recaulk_kqueue_close_track_del(kq, (int)changelist[i].ident, f);
            }
        }
        errno = saved;
    }
    return rc;
}

__attribute__((weak, visibility("hidden")))
int recaulk_kevent(int, const struct kevent *, int, struct kevent *, int,
                   const struct timespec *) __asm("_kevent");
int recaulk_kevent(int kq, const struct kevent *changelist, int nchanges,
                   struct kevent *eventlist, int nevents,
                   const struct timespec *timeout) {
    return __recaulk_kevent(kq, changelist, nchanges, eventlist, nevents, timeout);
}
