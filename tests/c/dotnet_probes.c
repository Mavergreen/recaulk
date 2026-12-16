/* Exercise the public entry point a binary imports, without header redirects. */
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/types.h>
#include <sys/sysctl.h>

typedef long (*sysconf_fn)(int);

static sysconf_fn lookup(const char *path) {
    void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    sysconf_fn fn = handle ? (sysconf_fn)dlsym(handle, "sysconf") : NULL;
    if (!fn) fprintf(stderr, "%s: %s\n", path, dlerror());
    return fn;
}

int main(int argc, char **argv) {
    uint64_t memory = 0;
    int page_size = 0;
    size_t m = sizeof memory, p = sizeof page_size;
    sysconf_fn system_query, recaulk_query;
    long native, actual, expected;
    if (argc != 2) return 2;
    if (sysctlbyname("hw.memsize", &memory, &m, NULL, 0) || m != sizeof memory ||
        sysctlbyname("hw.pagesize", &page_size, &p, NULL, 0) || p != sizeof page_size ||
        page_size <= 0 || memory < (uint64_t)page_size) {
        fprintf(stderr, "cannot determine hw.memsize and hw.pagesize\n");
        return 1;
    }
    expected = (long)(memory / page_size);
    system_query = lookup("/usr/lib/libSystem.B.dylib");
    recaulk_query = lookup(argv[1]);
    if (!system_query || !recaulk_query) return 1;
    /* _SC_PHYS_PAGES has ABI value 200, absent from the stock 10.9 SDK. */
    native = system_query(200);
    actual = recaulk_query(200);
    printf("sysconf(200): libSystem %ld, Recaulk %ld, expected %ld pages\n",
           native, actual, expected);
    return native == -1 && actual == expected ? 0 : 1;
}
