#include <NSSystemDirectories.h>
#include <sysdir.h>

/* spec: README.md "System directories" -- 10.12 renamed 10.9's enumeration, keeping every value */
sysdir_search_path_enumeration_state sysdir_get_next_search_path_enumeration(sysdir_search_path_enumeration_state state,
                                                                             char *path) {
    return NSGetNextSearchPathEnumeration(state, path);
}
