/* Archive entry point for consumers that need only NSControl. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

__attribute__((noinline)) void __recaulk_objc_activate_control(void) {
    __recaulk_objc_register_control_class(objc_getClass(RECAULK_CONTROL_SINGLE_LINE_CLASS));
}

__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_control();
    __recaulk_objc_pin_if_added();
}
