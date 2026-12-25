#include <NSSystemDirectories.h>
#include <sysdir.h>

/* spec: README.md "System directories" -- 10.12 renamed 10.9's enumeration, keeping every value */
sysdir_search_path_enumeration_state sysdir_start_search_path_enumeration(sysdir_search_path_directory_t dir,
                                                                          sysdir_search_path_domain_mask_t domainMask) {
    return NSStartSearchPathEnumeration((NSSearchPathDirectory)dir, (NSSearchPathDomainMask)domainMask);
}
