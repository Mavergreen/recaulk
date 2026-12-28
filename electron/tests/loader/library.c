// spec: tests/electron/loader.sh -- a library that is there for its name and its load commands. HAS and NEEDS are for one that
//       defines, and one that calls, what a libnode would have
#ifdef REWRITES
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
// for a C++ library whose release is another once it is loaded: its plist is then the one that the test left beside it
__attribute__((constructor)) static void rewrite(void) {
    const char *plist = getenv("LOADER_TEST_REWRITE");
    char next[1024];
    if (plist && snprintf(next, sizeof next, "%s.next", plist) < (int)sizeof next) rename(next, plist);
}
#endif
int EHTestLibrary(void);
__attribute__((visibility("default"))) int EHTestNode(void);
#ifdef HAS
int EHTestNode(void) { return 1; }
#endif
#ifdef NEEDS
int EHTestLibrary(void) { return EHTestNode(); }
#else
int EHTestLibrary(void) { return 1; }
#endif
