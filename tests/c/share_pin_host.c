/* spec: tests/share-pin-test.sh -- loads two Recaulk copies as bundles with dlopen(RTLD_LOCAL), as Python loads
 * extension modules, starts something in copy A that runs A's code later (CASE), and dlcloses both: A must stay
 * loaded, pinned when it started that, and B, which started nothing, must unload. Links no Recaulk itself.
 * C is loaded first, so it is the first carrier of every shared block (src/backfills/share.h): a close in any copy
 * looks up the kqueue-close block and pins that anchor, which must be C, not A or B, or A's pin would prove nothing.
 *   share_pin_host close|pselect|block A B C
 * block also runs and releases A's block after the dlclose, which calls A's code. */
#include <Block.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int failures;
#define CHECK(cond) do { if (!(cond)) { printf("FAIL line %d: %s\n", __LINE__, #cond); failures++; } } while (0)

static void *load(const char *path) {
    void *h = dlopen(path, RTLD_LOCAL | RTLD_NOW);
    if (!h) { printf("FAIL: dlopen %s: %s\n", path, dlerror()); exit(1); }
    return h;
}
static void *fn(void *h, const char *name) {
    void *f = dlsym(h, name);
    if (!f) { printf("FAIL: no %s\n", name); exit(1); }
    return f;
}
static int still_loaded(const char *path) {
    return dlopen(path, RTLD_LOCAL | RTLD_NOLOAD) != NULL;
}

int main(int argc, char **argv) {
    if (argc != 5) { puts("usage: share_pin_host close|pselect|block A B C"); return 2; }
    const char *c = argv[1];
    void (^block)(void) = NULL;
    alarm(30);
    void *anchor = load(argv[4]);
    void *a = load(argv[2]), *b = load(argv[3]);
    (void)anchor;
    if (!strcmp(c, "close")) {
        CHECK(((int (*)(void))fn(a, "pin_close_socket"))() == 0);
        CHECK(((int (*)(void))fn(b, "pin_close_file"))() == 0);
    } else if (!strcmp(c, "pselect")) {
        CHECK(((int (*)(void))fn(a, "pin_pselect"))() == 0);
        CHECK(((int (*)(void))fn(b, "pin_nothing"))() == 0);
    } else if (!strcmp(c, "block")) {
        block = (void (^)(void))((void *(*)(void))fn(a, "pin_block"))();
        CHECK(block != NULL);
        CHECK(((int (*)(void))fn(b, "pin_nothing"))() == 0);
    } else {
        printf("unknown case %s\n", c);
        return 2;
    }
    CHECK(dlclose(a) == 0);
    CHECK(dlclose(b) == 0);
    int a_loaded = still_loaded(argv[2]), b_loaded = still_loaded(argv[3]);
    if (!a_loaded) printf("FAIL: %s: the copy that started it unloaded on dlclose\n", c);
    if (b_loaded) printf("FAIL: %s: the copy that started nothing stayed loaded\n", c);
    CHECK(a_loaded);
    CHECK(!b_loaded);
    /* the block's code and its state's deallocator are A's: they run only if A stayed loaded */
    if (block && a_loaded) {
        block();
        Block_release(block);
    }
    if (!failures) printf("ok %s\n", c);
    return failures != 0;
}
