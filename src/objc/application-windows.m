/* -[NSApplication enumerateWindowsWithOptions:usingBlock:] (10.12, MacOSX11.3.sdk NSApplication.h), as one schema-2
 * group behind its own root, ___recaulk_objc_activate_application_windows. NSWindowListOrderedFrontToBack (1 << 0)
 * walks -orderedWindows, the onscreen windows front to back; no option walks -windows, as 10.12's does ("By default,
 * -[NSApp windows] is used"). The walk is over a copy, so the block may open or close windows, and it stops when the
 * block sets *stop. The root registers with the runtime's C API only, in the one shape Drydock's verifier follows
 * (README.md "Objective-C methods"): literal names, every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

void __recaulk_objc_application_enumerate_windows(NSApplication *self, SEL _cmd, NSInteger options,
                                                  void (^block)(NSWindow *window, BOOL *stop)) {
    (void)_cmd;
    if (!block) return;
    /* two sends, not one with a chosen selector: Drydock's analyzer recovers a send's selector only from a literal */
    NSArray *windows;
    if (options & 1)
        windows = [self orderedWindows];
    else
        windows = [self windows];
    NSUInteger n = [windows count];
    BOOL stop = NO;
    for (NSUInteger i = 0; i < n && !stop; i++) block([windows objectAtIndex:i], &stop);
}

__attribute__((noinline)) void __recaulk_objc_activate_application_windows(void) {
    Class cls = objc_getClass(RECAULK_APPLICATION_ENUMERATE_WINDOWS_CLASS);
    if (!cls) return;
    SEL enumerate = sel_registerName(RECAULK_APPLICATION_ENUMERATE_WINDOWS_SELECTOR);
    if (class_getInstanceMethod(cls, enumerate)) return;
    class_addMethod(cls, enumerate, (IMP)__recaulk_objc_application_enumerate_windows,
                    RECAULK_APPLICATION_ENUMERATE_WINDOWS_ENCODING);
    __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_application_windows();
    __recaulk_objc_pin_if_added();
}
