#include "rename_excl.h"

/* spec: README.md "Renaming without replacing" */
int renameatx_np(int fromfd, const char *from, int tofd, const char *to, unsigned int flags) {
    return recaulk_renameatx(fromfd, from, tofd, to, flags);
}
