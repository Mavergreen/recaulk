/* spec: README.md "How to use" -- one program pulling in librecaulk.a members whose object files name a framework or
   library: the dispatch queue members (CoreFoundation, -lobjc), a C++ runtime member (-lc++abi) and an AppKit data
   member (CoreFoundation), beside one that names none (clock_gettime). */
#include <dispatch/dispatch.h>
#include <stdio.h>
#include <time.h>

int __cxa_uncaught_exceptions(void);
extern const void *const NSPasteboardTypeFileURL;

static void ran(void *ctx) { *(int *)ctx = 1; }

int main(void) {
  struct timespec ts;
  int done = 0;
  dispatch_queue_t q = dispatch_queue_create("system-linker", dispatch_queue_attr_make_initially_inactive(DISPATCH_QUEUE_SERIAL));
  dispatch_activate(q);
  dispatch_sync_f(q, &done, ran);
  if (!done || clock_gettime(CLOCK_MONOTONIC, &ts) != 0 || __cxa_uncaught_exceptions() != 0 || !NSPasteboardTypeFileURL) {
    puts("system_linker: FAIL");
    return 1;
  }
  puts("system_linker: ok");
  return 0;
}
