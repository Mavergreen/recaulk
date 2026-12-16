/* spec: PROVENANCE.md "Dispatch class imports" -- a class reference in a
   prebuilt client must name the class registered for actual dispatch objects. */
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <stdio.h>

#ifdef IMPORTS
/* platform: weak imports let both clients run even without a provider. */
extern char queueClass __asm("_OBJC_CLASS_$_OS_dispatch_queue") __attribute__((weak_import));
extern char sourceClass __asm("_OBJC_CLASS_$_OS_dispatch_source") __attribute__((weak_import));

Class imported(int index) {
    return (Class)(index ? &sourceClass : &queueClass);
}
#endif

#ifndef SECOND
static int inspect(id object, const char *name, Class binding) {
    Class registered = objc_getClass(name);
    if (!registered || ![object isKindOfClass:registered] || (binding && registered != binding)) {
        fprintf(stderr, "FAIL: %s registered %p, imported %p, object %s\n",
                name, registered, binding, object_getClassName(object));
        return 1;
    }
    printf("%s", name);
    for (Class c = object_getClass(object); c; c = class_getSuperclass(c)) {
        if (objc_getClass(class_getName(c)) != c) return 1;
        printf(" %s", class_getName(c));
    }
    puts("");
    return 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        Class bindings[2] = {Nil, Nil};
        const char *names[] = {"OS_dispatch_queue", "OS_dispatch_source"};
#ifdef IMPORTS
        if (argc != 3) return 1;
        void *provider = dlopen(argv[1], RTLD_LOCAL | RTLD_NOW | RTLD_NOLOAD);
        if (!provider) { fprintf(stderr, "FAIL: provider not loaded at startup: %s\n", argv[1]); return 1; }
        for (int i = 0; i < 2; ++i) {
            char symbol[64];
            snprintf(symbol, sizeof symbol, "OBJC_CLASS_$_%s", names[i]);
            bindings[i] = imported(i);
            if (bindings[i] != dlsym(provider, symbol)) {
                fprintf(stderr, "FAIL: binding differs from provider for %s\n", names[i]);
                return 1;
            }
            fprintf(stderr, "%s %s\n", symbol, bindings[i] ? "bound" : "unavailable");
        }
#endif
        dispatch_queue_t queue = dispatch_queue_create("imports", NULL);
        if (!queue) return 1;
        dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD, 0, 0, queue);
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        if (!source || !done) return 1;
        id objects[] = {(id)queue, (id)source};
        for (int i = 0; i < 2; ++i)
            if (inspect(objects[i], names[i], bindings[i])) return 1;
#ifdef IMPORTS
        void *second = dlopen(argv[2], RTLD_NOW | RTLD_LOCAL);
        if (!second) { fprintf(stderr, "%s\n", dlerror()); return 1; }
        Class (*lookup)(int) = dlsym(second, "imported");
        if (!lookup) { fprintf(stderr, "%s\n", dlerror()); return 1; }
        for (int i = 0; i < 2; ++i)
            if (lookup(i) != bindings[i] || inspect(objects[i], names[i], lookup(i))) return 1;
#endif
        dispatch_source_set_event_handler(source, ^{ dispatch_semaphore_signal(done); });
        dispatch_resume(source);
        dispatch_async(queue, ^{ dispatch_source_merge_data(source, 1); });
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5*NSEC_PER_SEC))) return 1;
        dispatch_source_cancel(source);
        dispatch_sync(queue, ^{});
        dispatch_release(source);
        dispatch_release(done);
        dispatch_release(queue);
    }
    return 0;
}
#endif
