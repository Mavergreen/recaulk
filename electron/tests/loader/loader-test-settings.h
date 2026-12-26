/* spec: electron/runtime/loader/loader.c -- the test build's WebKit is a plist that the test wrote, and so is its system if it
   likes; its Nodes are in a directory of the test's */
#define NODE_PREFIXES getenv("LOADER_TEST_PREFIXES")
#define SYSTEM_PLIST (getenv("LOADER_TEST_SYSTEM") ? getenv("LOADER_TEST_SYSTEM") : EHSystemPlist)
#define WEBKIT_PLIST getenv("LOADER_TEST_WEBKIT")
