/* Observe the same client on Network.framework and libRecaulkObjC.
 * The reference run reports observations without assuming a particular route. */
#include <dispatch/dispatch.h>
#include <stdio.h>
#ifdef WITH_DYLIB
typedef void *nw_path_monitor_t;
typedef void *nw_path_t;
extern nw_path_monitor_t nw_path_monitor_create(void);
extern void nw_path_monitor_set_queue(nw_path_monitor_t, dispatch_queue_t);
extern void nw_path_monitor_set_update_handler(nw_path_monitor_t, void (^)(nw_path_t));
extern void nw_path_monitor_set_cancel_handler(nw_path_monitor_t, void (^)(void));
extern void nw_path_monitor_start(nw_path_monitor_t);
extern void nw_path_monitor_cancel(nw_path_monitor_t);
extern void nw_release(void *);
#else
#include <Network/Network.h>
#endif

static char key;

static int observe(int suspended) {
    nw_path_monitor_t m = nw_path_monitor_create();
    if (!m) { fprintf(stderr, "monitor creation failed\n"); return 2; }
    dispatch_queue_t q = dispatch_queue_create("recaulk.monitor", NULL);
    dispatch_queue_set_specific(q, &key, &key, NULL);
    dispatch_semaphore_t initial = dispatch_semaphore_create(0);
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block int updates = 0, cancels = 0, wrong_queue = 0, late = 0, missing = 0;
    nw_path_monitor_set_queue(m, q);
    nw_path_monitor_set_update_handler(m, ^(nw_path_t path) {
        if (dispatch_get_specific(&key) != &key) wrong_queue++;
        if (cancels) late++;
        if (!path) missing++;
        updates++;
        dispatch_semaphore_signal(initial);
    });
    nw_path_monitor_set_cancel_handler(m, ^{
        if (dispatch_get_specific(&key) != &key) wrong_queue++;
        cancels++;
        dispatch_semaphore_signal(done);
    });
    if (suspended) dispatch_suspend(q);
    nw_path_monitor_start(m);
    int received = !suspended &&
        !dispatch_semaphore_wait(initial, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    nw_path_monitor_cancel(m);
    if (suspended) {
        nw_path_monitor_cancel(m);
        dispatch_resume(q);
    }
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) {
        fprintf(stderr, "%s cancel timed out\n", suspended ? "suspended" : "waiting");
        return 2;
    }
    dispatch_sync(q, ^{});
    printf("%s initial=%s updates=%d cancels=%d wrong_queue=%d late=%d null_paths=%d\n",
           suspended ? "suspended" : "waiting", suspended ? "n/a" : received ? "yes" : "no",
           updates, cancels, wrong_queue, late, missing);
    nw_release(m);
    dispatch_release(done);
    dispatch_release(initial);
    dispatch_release(q);
#ifdef WITH_DYLIB
    return updates != 1 || (!suspended && !received) || cancels != 1 || wrong_queue || late || missing;
#else
    return 0;
#endif
}

#ifdef WITH_DYLIB
/* A concurrent queue must not let cancellation overtake an update that cancels itself. */
static int cancel_in_update(void) {
    nw_path_monitor_t m = nw_path_monitor_create();
    dispatch_queue_t q = dispatch_queue_create("recaulk.reentrant", DISPATCH_QUEUE_CONCURRENT);
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_semaphore_t updated = dispatch_semaphore_create(0);
    __block int early = 0;
    nw_path_monitor_set_queue(m, q);
    nw_path_monitor_set_update_handler(m, ^(nw_path_t path) {
        (void)path;
        nw_path_monitor_cancel(m);
        early = !dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC));
        if (early) dispatch_semaphore_signal(done);
        dispatch_semaphore_signal(updated);
    });
    nw_path_monitor_set_cancel_handler(m, ^{ dispatch_semaphore_signal(done); });
    nw_path_monitor_start(m);
    if (dispatch_semaphore_wait(updated, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) ||
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) return 2;
    dispatch_release(updated);
    dispatch_barrier_sync(q, ^{});
    nw_release(m);
    dispatch_release(done);
    dispatch_release(q);
    if (early) fprintf(stderr, "cancel handler ran during the update\n");
    return early;
}
#endif

int main(void) {
    int waiting = observe(0);
    int suspended = observe(1);
    int result = waiting > suspended ? waiting : suspended;
#ifdef WITH_DYLIB
    int reentrant = cancel_in_update();
    if (reentrant > result) result = reentrant;
#endif
    return result;
}
