/* platform: 10.9 -- linked against Foundation and AppKit only, never librecaulk-objc.a, so no Recaulk provider
 *   can add a method it looks for */
/* spec: tests/objc-implemented-by-109.sh -- arguments are CLASS KIND SELECTOR triples; prints "missing: CLASS KIND
 *   SELECTOR" for each whose class does not have the method and exits 1 if any */
#include <objc/runtime.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    int i, bad = 0;
    for (i = 1; i + 2 < argc; i += 3) {
        Class c = (Class)objc_getClass(argv[i]);
        SEL s = sel_registerName(argv[i + 2]);
        Method m = !c ? NULL
                   : strcmp(argv[i + 1], "+") == 0 ? class_getClassMethod(c, s) : class_getInstanceMethod(c, s);
        if (!m) {
            printf("missing: %s %s %s\n", argv[i], argv[i + 1], argv[i + 2]);
            bad = 1;
        }
    }
    return bad;
}
