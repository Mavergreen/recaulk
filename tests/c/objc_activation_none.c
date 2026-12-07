/* tests/objc-workspace-activation.sh -- no reference to the provider, for an unrooted program and one rooted by
   -u alone */
#include <stddef.h>
const void *recaulk_test_lookup(const char *name) { (void)name; return NULL; }
