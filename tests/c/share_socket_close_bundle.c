/* spec: tests/share-socket-close-test.sh -- a Recaulk copy built as a bundle linking librecaulk.a: it exports read,
 * close and dup2 as this copy calls them, so the host can read a socket in one copy and close it in another.
 * platform: close and dup2 are 10.9 exports, so src/backfills/socket_close.c's are weak and hidden: they bind only in
 * the image that links librecaulk.a, this bundle, and read is the system's in every copy. */
#include <stddef.h>
#include <sys/types.h>
#include <unistd.h>

__attribute__((visibility("default"))) ssize_t sc_read(int fd, void *buf, size_t n) { return read(fd, buf, n); }
__attribute__((visibility("default"))) int sc_close(int fd) { return close(fd); }
__attribute__((visibility("default"))) int sc_dup2(int from, int to) { return dup2(from, to); }
