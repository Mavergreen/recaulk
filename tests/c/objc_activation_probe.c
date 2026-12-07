/* tests/objc-workspace-activation.sh -- the provider's private-external names, by direct reference: linked only
   into a program that roots the provider anyway, since a reference loads its member */
#include <string.h>
void __recaulk_objc_activate(void);
void __recaulk_objc_workspace_open_urls(void);
void __recaulk_objc_register_workspace_class(void);
const void *recaulk_test_lookup(const char *name) {
    if (!strcmp(name, "__recaulk_objc_activate")) return (const void *)__recaulk_objc_activate;
    if (!strcmp(name, "__recaulk_objc_workspace_open_urls")) return (const void *)__recaulk_objc_workspace_open_urls;
    if (!strcmp(name, "__recaulk_objc_register_workspace_class")) return (const void *)__recaulk_objc_register_workspace_class;
    return NULL;
}
