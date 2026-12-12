/* spec: tests/share-pin-test.sh -- a Recaulk copy built as a bundle linking librecaulk.a: each pin_* function starts,
 * in this copy, one thing that runs this copy's code later, or (pin_close_file, pin_nothing) starts none.
 * platform: close and pselect are 10.9 exports, so src/backfills/socket_close.c's and pselect.c's are weak and hidden:
 * they bind only in the image that links librecaulk.a, this bundle. */
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <stddef.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>

#define EXPORT __attribute__((visibility("default")))

/* closes a socket: the first socket close starts this copy's helper thread */
EXPORT int pin_close_socket(void) {
    int s = socket(AF_INET, SOCK_STREAM, 0);
    return s < 0 ? -1 : close(s);
}
/* closes a descriptor that is not a socket, which starts no helper */
EXPORT int pin_close_file(void) {
    int f = open("/dev/null", O_RDONLY);
    return f < 0 ? -1 : close(f);
}
/* waits in pselect: the first wait makes this copy's per-thread kqueue key and its fork handler */
EXPORT int pin_pselect(void) {
    struct timespec zero = {0, 0};
    return pselect(0, NULL, NULL, NULL, &zero, NULL);
}
/* makes a dispatch block, whose state this copy's code frees when the block goes */
EXPORT void *pin_block(void) {
    return (void *)dispatch_block_create(0, ^{});
}
EXPORT int pin_nothing(void) { return 0; }
