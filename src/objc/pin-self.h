/* The image this copy of librecaulk-objc.a lives in stays loaded once a group's constructor has run.
 *
 * platform: measured on 10.9.5 (tests/objc-dlclose-test.sh): dyld unloads a bundle or a dylib that carries
 *           Objective-C on its last dlclose, so the methods a group added to a process-wide class (NSTimer, NSColor,
 *           NSView...) are left with IMPs in unmapped memory, and the next send of one crashes. Each group's
 *           load-time constructor therefore calls __recaulk_objc_pin_self after its root, which pins the image
 *           (dlopen RTLD_NOLOAD | RTLD_NODELETE, as src/backfills/share.c's __recaulk_pin_self does for librecaulk.a;
 *           librecaulk-objc.a links without librecaulk.a, so it carries its own, in pin-self.m), so a later dlclose
 *           leaves it loaded. The roots are unchanged, so Drydock's verifier sees the shape it follows. A program
 *           needs no pin and makes no dyld call after dladdr. It pins whether or not the group added anything (on a
 *           macOS that has the methods it adds none), which costs only the unload. errno is kept. */
#ifndef RECAULK_OBJC_PIN_SELF_H
#define RECAULK_OBJC_PIN_SELF_H
__attribute__((visibility("hidden"))) void __recaulk_objc_pin_self(void);
#endif
