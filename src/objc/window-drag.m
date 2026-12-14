/* -[NSWindow performWindowDragWithEvent:] (10.11, MacOSX11.3.sdk NSWindow.h), as one schema-2 group behind its own
 * root, ___recaulk_objc_activate_window_drag. 10.9 has no call that hands a drag to the window server, so the window
 * drags itself as 10.9's own title bar does: while the left button stays down, each drag event moves the window by the
 * mouse's travel since the drag began (in screen coordinates, +[NSEvent mouseLocation]), and the button's release ends
 * it. A left button already up (the event is stale, or no button was pressed) starts no drag. The root registers with the runtime's C API only, in the one shape Drydock's verifier follows (README.md
 * "Objective-C methods"): literal names, every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

void __recaulk_objc_window_perform_drag(NSWindow *self, SEL _cmd, NSEvent *event) {
    (void)_cmd;
    if (!event || !([NSEvent pressedMouseButtons] & 1)) return;
    NSPoint start = [NSEvent mouseLocation];
    NSPoint origin = [self frame].origin;
    for (;;) {
        NSEvent *next = [self nextEventMatchingMask:NSLeftMouseDraggedMask | NSLeftMouseUpMask];
        if (!next || [next type] == NSLeftMouseUp) break;
        NSPoint now = [NSEvent mouseLocation];
        [self setFrameOrigin:NSMakePoint(origin.x + now.x - start.x, origin.y + now.y - start.y)];
    }
}

__attribute__((noinline)) void __recaulk_objc_activate_window_drag(void) {
    Class cls = objc_getClass(RECAULK_WINDOW_PERFORM_DRAG_CLASS);
    if (!cls) return;
    SEL s0 = sel_registerName(RECAULK_WINDOW_PERFORM_DRAG_SELECTOR);
    if (class_getInstanceMethod(cls, s0)) return;
    if (class_addMethod(cls, s0, (IMP)__recaulk_objc_window_perform_drag, RECAULK_WINDOW_PERFORM_DRAG_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_window_drag();
    __recaulk_objc_pin_if_added();
}
