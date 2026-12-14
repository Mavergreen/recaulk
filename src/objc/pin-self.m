/* spec: pin-self.h -- pins the image this copy of librecaulk-objc.a lives in. C only: no messages. The image is found
 * from this function's own address, never __dso_handle, whose GOT load Drydock's provider mapping cannot follow from a
 * group's constructor to an import. errno is not restored: Drydock's provider measurement refuses the store through
 * __error()'s pointer (unknown-store), and a constructor's errno is no caller's. */
#include <dlfcn.h>
#include <mach-o/loader.h>
#include "pin-self.h"

static void pin_self(void) {
    Dl_info info;
    if (dladdr((const void *)&pin_self, &info) && info.dli_fbase && info.dli_fname
        && ((const struct mach_header *)info.dli_fbase)->filetype != MH_EXECUTE)
        (void)dlopen(info.dli_fname, RTLD_LAZY | RTLD_LOCAL | RTLD_NOLOAD | RTLD_NODELETE);
}

__attribute__((visibility("hidden"))) int __recaulk_objc_added = 0; /* initialised, so 10.9's clang emits a definition nmedit can hide, not a common symbol */

__attribute__((visibility("hidden"))) void __recaulk_objc_pin_if_added(void) {
    if (__recaulk_objc_added) pin_self();
}
