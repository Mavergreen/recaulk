/* Loads two Recaulk copies as bundles with dlopen(RTLD_LOCAL), as Python loads extension modules, and checks that
 * a chdir action recorded in one is carried out by a posix_spawn in the other. Links no Recaulk itself.
 *   share_spawn_chdir_host cross_chdir A B
 *   share_spawn_chdir_host self_chdir A B
 *   share_spawn_chdir_host destroy_across A B
 *   share_spawn_chdir_host destroy_forgets A B
 *   share_spawn_chdir_host no_actions_no_lookup A B C   (C: a third copy, for the control) */
#include <dlfcn.h>
#include <limits.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct copy {
    int (*init)(posix_spawn_file_actions_t *);
    int (*destroy)(posix_spawn_file_actions_t *);
    int (*addchdir)(posix_spawn_file_actions_t *, const char *);
    int (*pwd)(posix_spawn_file_actions_t *, int);
    int (*addinherit)(posix_spawn_file_actions_t *, int);
    int (*true_no_actions)(void);
    void *handle;
};

static int failures;
#define CHECK(cond) do { if (!(cond)) { printf("FAIL line %d: %s\n", __LINE__, #cond); failures++; } } while (0)

static struct copy load(const char *path) {
    struct copy c;
    void *h = dlopen(path, RTLD_LOCAL | RTLD_NOW);
    if (!h) { printf("FAIL: dlopen %s: %s\n", path, dlerror()); exit(1); }
    c.init = (int (*)(posix_spawn_file_actions_t *))dlsym(h, "sp_init");
    c.destroy = (int (*)(posix_spawn_file_actions_t *))dlsym(h, "sp_destroy");
    c.addchdir = (int (*)(posix_spawn_file_actions_t *, const char *))dlsym(h, "sp_addchdir");
    c.pwd = (int (*)(posix_spawn_file_actions_t *, int))dlsym(h, "sp_pwd");
    c.addinherit = (int (*)(posix_spawn_file_actions_t *, int))dlsym(h, "sp_addinherit");
    c.true_no_actions = (int (*)(void))dlsym(h, "sp_true_no_actions");
    c.handle = h;
    if (!c.addinherit || !c.init || !c.destroy || !c.addchdir || !c.pwd || !c.true_no_actions) {
        printf("FAIL: %s lacks sp_*\n", path);
        exit(1);
    }
    return c;
}

static int still_loaded(const char *path) {
    return dlopen(path, RTLD_LOCAL | RTLD_NOLOAD) != NULL;
}

/* the mkdtemp directory, removed however the host exits: every exit(1) path included */
static char dir[PATH_MAX];
static void remove_dir(void) {
    if (dir[0]) rmdir(dir);
}

/* The directory /bin/pwd prints when spawned by copy `by` with fa. */
static void pwd_of(struct copy by, posix_spawn_file_actions_t *fa, char *out, size_t n) {
    int p[2];
    ssize_t got;
    if (pipe(p)) { puts("FAIL: pipe"); exit(1); }
    CHECK(by.pwd(fa, p[1]) == 0);
    close(p[1]);
    got = read(p[0], out, n - 1);
    close(p[0]);
    out[got > 0 ? got : 0] = '\0';
    out[strcspn(out, "\n")] = '\0';
}

int main(int argc, char **argv) {
    char tmpl[] = "/tmp/share-spawn-chdir.XXXXXX", out[PATH_MAX], start[PATH_MAX];
    posix_spawn_file_actions_t fa;
    if (argc < 4) { puts("usage: share_spawn_chdir_host CASE A B"); return 2; }
    const char *c = argv[1];
    alarm(30);
    struct copy a = load(argv[2]), b = load(argv[3]);
    if (!mkdtemp(tmpl)) { puts("FAIL: mkdtemp"); return 1; }
    if (!realpath(tmpl, dir)) { rmdir(tmpl); puts("FAIL: realpath of the mkdtemp directory"); return 1; }
    atexit(remove_dir);
    if (chdir("/") || !getcwd(start, sizeof start)) { puts("FAIL: chdir /"); return 1; }

    if (!strcmp(c, "cross_chdir") || !strcmp(c, "self_chdir")) {
        struct copy spawner = !strcmp(c, "cross_chdir") ? b : a;
        CHECK(a.init(&fa) == 0);
        CHECK(a.addchdir(&fa, dir) == 0);
        /* the spawner's builders grow the object, which libSystem reallocs; the chdir action must follow it.
         * Whether a given growth moves it is malloc's choice (it may grow in place when the next block is free), so
         * grow until it has moved away from where the chdir action was recorded, bounded generously: crossing
         * malloc's size classes forces a move well before the bound. An inherit action for stderr changes nothing
         * the child sees, and repeats freely. A case whose object never moved checked nothing, and fails. */
        void *before = *(void **)&fa;
        for (int i = 0; i < 4096 && *(void **)&fa == before; i++) CHECK(spawner.addinherit(&fa, 2) == 0);
        if (*(void **)&fa == before) puts("FAIL: the actions object never moved in 4096 additions, so nothing was checked");
        CHECK(*(void **)&fa != before);
        pwd_of(spawner, &fa, out, sizeof out);
        if (strcmp(out, dir)) printf("FAIL: the child started in %s, not %s\n", out, dir);
        CHECK(!strcmp(out, dir));
        CHECK(a.destroy(&fa) == 0);
    } else if (!strcmp(c, "destroy_across")) {
        /* A destroyed object may not be used again, whoever holds its address (POSIX: undefined), so what
         * "B holds a reference" can mean is: B holds the address, and what a later object at it, or a later
         * object anywhere, must not inherit. A records a chdir action and destroys the object; then B and
         * A init new objects (the allocator may hand back the freed address; destroy_forgets makes sure of a
         * reuse) and spawn: none sees the old action. The same when B, not A, destroys what A built. */
        for (int round = 0; round < 2; round++) {
            struct copy owner = a, destroyer = round ? b : a;
            CHECK(owner.init(&fa) == 0);
            CHECK(owner.addchdir(&fa, dir) == 0);
            CHECK(destroyer.destroy(&fa) == 0);
            for (int i = 0; i < 2; i++) {
                struct copy user = i ? a : b;
                posix_spawn_file_actions_t fresh;
                CHECK(user.init(&fresh) == 0);
                pwd_of(user, &fresh, out, sizeof out);
                if (strcmp(out, start)) printf("FAIL: round %d: the child started in %s, not %s\n", round, out, start);
                CHECK(!strcmp(out, start));
                CHECK(user.destroy(&fresh) == 0);
            }
        }
    } else if (!strcmp(c, "destroy_forgets")) {
        /* B destroys what A recorded a chdir on; the host, which has no Recaulk, then makes new objects with the
         * system's init, which forgets nothing, until one lands where the old one was (the allocator hands back the
         * freed address of the same size; the others are held, so each init gets another). A's spawn with it must
         * start in the host's directory: only the destroy can have forgotten the record. How soon the allocator hands
         * the address back is its choice (10.9's malloc keeps freed blocks per CPU, so a thread moved to another CPU
         * since the destroy, as on a loaded machine, is handed other blocks first), so make objects until one lands
         * there, bounded generously. A round that never reuses the address checked nothing, and fails: the
         * case is only worth its ok if both rounds ran. */
        int (*sys_init)(posix_spawn_file_actions_t *) = (int (*)(posix_spawn_file_actions_t *))dlsym(RTLD_DEFAULT, "posix_spawn_file_actions_init");
        int (*sys_destroy)(posix_spawn_file_actions_t *) = (int (*)(posix_spawn_file_actions_t *))dlsym(RTLD_DEFAULT, "posix_spawn_file_actions_destroy");
        if (!sys_init || !sys_destroy) { puts("FAIL: no system init/destroy"); return 1; }
        for (int round = 0; round < 2; round++) {
            struct copy owner = a, destroyer = round ? a : b;
            enum { MAX_TRIES = 4096 };
            posix_spawn_file_actions_t *tries = malloc(MAX_TRIES * sizeof *tries);
            int n = 0, reused = -1;
            if (!tries) { puts("FAIL: malloc"); return 1; }
            void *old;
            CHECK(owner.init(&fa) == 0);
            CHECK(owner.addchdir(&fa, dir) == 0);
            old = *(void **)&fa;
            CHECK(destroyer.destroy(&fa) == 0);
            while (n < MAX_TRIES && reused < 0) {
                if (sys_init(&tries[n]) != 0) { puts("FAIL: the system's init"); return 1; }
                if (*(void **)&tries[n] == old) reused = n;
                n++;
            }
            if (reused < 0) {
                printf("FAIL: round %d: none of %d new objects is at the destroyed one's address, so nothing was checked\n", round, n);
                failures++;
            } else {
                pwd_of(a, &tries[reused], out, sizeof out);
                if (strcmp(out, start)) printf("FAIL: round %d: the child started in %s, not %s\n", round, out, start);
                CHECK(!strcmp(out, start));
            }
            for (int i = 0; i < n; i++) CHECK(sys_destroy(&tries[i]) == 0);
            free(tries);
        }
    } else if (!strcmp(c, "no_actions_no_lookup")) {
        /* spec: src/backfills/posix_spawn_chdir.c -- a spawn with no actions object has no chdir actions to find, so
         * it never looks up the shared block: B's spawn leaves A, the first carrier, unpinned, and dlclose unloads it.
         * (A lookup pins the anchor it finds.) */
        if (argc < 5) { puts("no_actions_no_lookup needs A B C"); return 2; }
        CHECK(b.true_no_actions() == 0);
        CHECK(dlclose(a.handle) == 0);
        if (still_loaded(argv[2])) puts("FAIL: a spawn with no actions object pinned the first carrier");
        CHECK(!still_loaded(argv[2]));
        /* control: an init does look the block up, and pins B, now the first carrier */
        struct copy c3 = load(argv[4]);
        CHECK(c3.init(&fa) == 0);
        CHECK(c3.destroy(&fa) == 0);
        CHECK(dlclose(b.handle) == 0);
        CHECK(still_loaded(argv[3]));
    } else {
        printf("unknown case %s\n", c);
        return 2;
    }
    if (!failures) printf("ok %s\n", c);
    return failures != 0;
}
