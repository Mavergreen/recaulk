/* spec: tests/share-pin-test.sh -- loads two Recaulk copies as bundles with dlopen(RTLD_LOCAL), as Python loads
 * extension modules, starts something in copy A that runs A's code later (CASE), and dlcloses both: A must stay
 * loaded, pinned when it started that, and B, which started nothing, must unload. Links no Recaulk itself.
 * C is loaded first, so it is the first carrier of every shared block (src/backfills/share.h): a close in any copy
 * looks up the kqueue-close block and pins that anchor, which must be C, not A or B, or A's pin would prove nothing.
 *   share_pin_host close|pselect|block A B C
 * block also runs and releases A's block after the dlclose, which calls A's code.
 *   share_pin_host global|local A B C
 * loads A RTLD_GLOBAL or RTLD_LOCAL and makes a block in it, which pins it: A's exports must be found through
 * RTLD_DEFAULT before and after the pin if A is global, and never if it is local (the pin's mode changes neither).
 *   share_pin_host unpinnable U B C
 * U is a copy whose dlopen always fails (tests/c/share_pin_unpinnable_bundle.c): making blocks there tries to pin
 * once, not at every block. */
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
    if (argc != 5) { puts("usage: share_pin_host close|pselect|block|global|local|unpinnable A B C"); return 2; }
    const char *c = argv[1];
    void (^block)(void) = NULL;
    alarm(30);
    void *anchor = load(argv[4]);
    (void)anchor;
    if (!strcmp(c, "global") || !strcmp(c, "local")) {
        int global = !strcmp(c, "global");
        void *m = dlopen(argv[2], (global ? RTLD_GLOBAL : RTLD_LOCAL) | RTLD_NOW);
        if (!m) { printf("FAIL: dlopen %s: %s\n", argv[2], dlerror()); return 1; }
        void *mine = fn(m, "pin_nothing");
        CHECK(dlsym(RTLD_DEFAULT, "pin_nothing") == (global ? mine : NULL));
        void (^made)(void) = (void (^)(void))((void *(*)(void))fn(m, "pin_block"))();
        CHECK(made != NULL);
        CHECK(dlsym(RTLD_DEFAULT, "pin_nothing") == (global ? mine : NULL));
        if (made) Block_release(made);
        if (!failures) printf("ok %s: the pin left a %s copy %s\n", c, c, c);
        return failures != 0;
    }
    if (!strcmp(c, "unpinnable")) {
        void *u = load(argv[2]);
        int tries = ((int (*)(int))fn(u, "unpinnable_blocks"))(5);
        if (tries != 1) printf("FAIL: 5 blocks in a copy that cannot pin tried to pin %d times, not once\n", tries);
        CHECK(tries == 1);
        if (!failures) puts("ok unpinnable: one failed pin, not one per block");
        return failures != 0;
    }
    void *a = load(argv[2]), *b = load(argv[3]);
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
