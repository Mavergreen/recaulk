/*
 * kevent, public, for libRecaulkSystem.dylib -- Recaulk's own. A program relinked onto the dylib binds
 * _kevent to it, so character-device registrations are tracked for close/dup2's EV_DELETE workaround
 * (src/backfills/kqueue_close.c). In the dylib this replaces the weak hidden copy librecaulk.a keeps for
 * the image that links it.
 */
#include <sys/event.h>
#include <time.h>

int __recaulk_kevent(int kq, const struct kevent *changelist, int nchanges,
                     struct kevent *eventlist, int nevents,
                     const struct timespec *timeout);

int recaulk_export_kevent(int, const struct kevent *, int, struct kevent *, int,
                          const struct timespec *) __asm("_kevent");
int recaulk_export_kevent(int kq, const struct kevent *changelist, int nchanges,
                          struct kevent *eventlist, int nevents,
                          const struct timespec *timeout) {
    return __recaulk_kevent(kq, changelist, nchanges, eventlist, nevents, timeout);
}
