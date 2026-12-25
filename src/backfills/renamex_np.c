#include "rename_excl.h"

/* spec: README.md "Renaming without replacing" */
int renamex_np(const char *from, const char *to, unsigned int flags) {
    return recaulk_renameatx(AT_FDCWD, from, AT_FDCWD, to, flags);
}
