/* spec: tests/share-pin-test.sh main -- a program that links librecaulk.a itself needs no pin, and makes no dyld
 * call to learn that: it defines dladdr and dlopen, which librecaulk.a's members in it bind to, counts their calls,
 * and forwards them to the system's. Closing a socket, waiting in pselect and making a dispatch block must make
 * none. platform: a child forked while another thread holds 10.9's dyld lock inherits it held, so any dyld call in
 * the child (a close between fork and exec, as Python's subprocess makes) would hang. */
#include <Block.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <stdio.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>

static int dladdr_calls, dlopen_calls;
int dladdr(const void *addr, Dl_info *info) {
    dladdr_calls++;
    return ((int (*)(const void *, Dl_info *))dlsym(RTLD_NEXT, "dladdr"))(addr, info);
}
void *dlopen(const char *path, int mode) {
    dlopen_calls++;
    return ((void *(*)(const char *, int))dlsym(RTLD_NEXT, "dlopen"))(path, mode);
}

int main(void) {
    struct timespec zero = {0, 0};
    int s = socket(AF_INET, SOCK_STREAM, 0);
    if (s < 0 || close(s) != 0) { puts("FAIL: socket close (test setup)"); return 1; }
    if (pselect(0, NULL, NULL, NULL, &zero, NULL) != 0) { puts("FAIL: pselect (test setup)"); return 1; }
    dispatch_block_t b = dispatch_block_create(0, ^{});
    if (!b) { puts("FAIL: dispatch_block_create (test setup)"); return 1; }
    Block_release(b);
    if (dladdr_calls || dlopen_calls) {
        printf("FAIL: the program's own copy made %d dladdr and %d dlopen calls; it needs no pin\n", dladdr_calls, dlopen_calls);
        return 1;
    }
    puts("ok main: no dyld call");
    return 0;
}
