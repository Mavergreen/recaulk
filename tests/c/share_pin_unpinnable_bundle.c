/* spec: tests/share-pin-test.sh unpinnable -- a Recaulk copy whose pin always fails: this bundle defines its own
 * hidden dlopen, which librecaulk.a's members in this image bind to, and which answers NULL and counts its calls.
 * dladdr is the system's. unpinnable_blocks makes and releases N dispatch blocks and returns how many dlopen calls
 * that made. */
#include <Block.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <stddef.h>

static int dlopen_calls;
__attribute__((visibility("hidden"))) void *dlopen(const char *path, int mode) {
    (void)path; (void)mode;
    dlopen_calls++;
    return NULL;
}

__attribute__((visibility("default"))) int unpinnable_blocks(int n) {
    for (int i = 0; i < n; i++) {
        dispatch_block_t b = dispatch_block_create(0, ^{});
        if (b) Block_release(b);
    }
    return dlopen_calls;
}
