/* spec: pin-self.h -- pins the image this copy of librecaulk-objc.a lives in. C only: no messages. The image is found
 * from this function's own address, never __dso_handle, whose GOT load Drydock's provider mapping cannot follow from a
 * group's constructor to an import. */
#include <dlfcn.h>
#include <errno.h>
#include <mach-o/loader.h>
#include "pin-self.h"

__attribute__((visibility("hidden"))) void __recaulk_objc_pin_self(void) {
    int saved = errno;
    Dl_info info;
    if (dladdr((const void *)&__recaulk_objc_pin_self, &info) && info.dli_fbase && info.dli_fname
        && ((const struct mach_header *)info.dli_fbase)->filetype != MH_EXECUTE)
        (void)dlopen(info.dli_fname, RTLD_LAZY | RTLD_LOCAL | RTLD_NOLOAD | RTLD_NODELETE);
    errno = saved;
}
