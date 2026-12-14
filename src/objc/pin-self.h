/* The image this copy of librecaulk-objc.a lives in stays loaded once a group's constructor has run.
 *
 * platform: measured on 10.9.5 (tests/objc-dlclose-test.sh): dyld unloads a bundle or a dylib that carries
 *           Objective-C on its last dlclose, so the methods a group added to a process-wide class (NSTimer, NSColor,
 *           NSView...) are left with IMPs in unmapped memory, and the next send of one crashes. Each group's
 *           load-time constructor therefore pins the image after its root runs if a root in the image added a
 *           method (dlopen RTLD_NOLOAD | RTLD_NODELETE, as src/backfills/share.c's __recaulk_pin_self does for
 *           librecaulk.a; librecaulk-objc.a links without librecaulk.a, so it carries its own, in pin-self.m), so a
 *           later dlclose leaves it loaded. A root's one change is the store to __recaulk_objc_added when an add
 *           succeeds, which Drydock's verifier accepts. A program needs no pin and makes no dyld call after dladdr. A
 *           group that added nothing (on a macOS that has its methods, or after another copy's) leaves its image free
 *           to unload. */
#ifndef RECAULK_OBJC_PIN_SELF_H
#define RECAULK_OBJC_PIN_SELF_H
/* set by a group's root, and by __recaulk_objc_add_method, when a class_addMethod succeeds; one per image, as the pin
 * is */
__attribute__((visibility("hidden"))) extern int __recaulk_objc_added;
/* pins the image if a root in it added anything. A root that found its methods there already (the system's on a later
 * macOS, or another copy's) adds nothing and leaves the image free to unload. Not by looking the methods up: Drydock's
 * analyzer reads a lookup before a root as the group's guard and refuses the root's adds after it
 * (provider-guard-violation), and refuses method_getImplementation (runtime-imp-lookup). */
__attribute__((visibility("hidden"))) void __recaulk_objc_pin_if_added(void);
#endif
