// spec: this machine may be someone's desktop -- a class method that would reach the user's printer, panels, cookies or
//       keychain is exchanged for one of the test's own, before anything could call it. The answer compares
//       implementations, so asking whether it worked never calls the real one. A second call exchanges them back.
#import <objc/runtime.h>

static BOOL standIn(Class owner, SEL real, SEL fake) {
    IMP wanted = method_getImplementation(class_getClassMethod(owner, fake));
    method_exchangeImplementations(class_getClassMethod(owner, real), class_getClassMethod(owner, fake));
    return [owner methodForSelector:real] == wanted;
}
