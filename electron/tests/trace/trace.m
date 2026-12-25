// spec: electron/tests/trace/trace_compare.py -- inserted with DYLD_INSERT_LIBRARIES into an Electron host it did not
//       build, this writes to $RECAULK_TRACE_DIR, which exists and holds no trace yet:
//         fd3.out, fd3.in   the bytes the host wrote to and read from its socket to Node
//         bridge.jsonl      {"seq","dir","kind","view","text"}: what pages said to EHBridge, what it answered, and
//                           every script run in a page. "view" numbers the bridges, and apart from them the web
//                           views, by first use. A text that is no string is null, with its class in "class"
//         crash.txt         the faulting thread's backtrace, on SIGSEGV, SIGBUS, SIGILL or SIGABRT. The process then
//                           dies of that signal; of SIGALRM instead, with its first line alone in crash.txt, when
//                           naming the frames hangs for 10 seconds
//         error.txt         whatever kept it from recording all of that; the comparer passes no trace that has one
//       Without the variable, or in a program that defines no class EHBridge, it does nothing: Node inherits both
//       variables from the host (electron/upstream/runtime/host/main.m), and so do Node's children.
#include <CoreFoundation/CoreFoundation.h>
#include <crt_externs.h>
#include <dlfcn.h>
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/param.h>
#include <sys/socket.h>
#include <sys/ucontext.h>
#include <unistd.h>

typedef struct {
    const char *name;
    int fd;
    pthread_mutex_t lock;
} Stream;

static Stream streamOut = {"fd3.out", -1, PTHREAD_MUTEX_INITIALIZER};
static Stream streamIn = {"fd3.in", -1, PTHREAD_MUTEX_INITIALIZER};
static Stream streamBridge = {"bridge.jsonl", -1, PTHREAD_MUTEX_INITIALIZER};
static char directory[MAXPATHLEN];
static char crashPath[MAXPATHLEN];
static volatile int recording;
static volatile int paired;
static volatile int traced = -1;

// platform: dyld leaves an inserted library's own calls alone, so every read, write and close in this file is libSystem's

static void trouble(const char *what, const char *detail) {
    int saved = errno;
    char path[MAXPATHLEN + 16], line[1024];
    int length = snprintf(line, sizeof line, "%s%s%s\n", what, detail ? ": " : "", detail ? detail : "");
    if (length >= (int)sizeof line) length = sizeof line - 1;
    fprintf(stderr, "electron-trace: %s", line);
    snprintf(path, sizeof path, "%s/error.txt", directory);
    int fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
    if (fd < 0 || write(fd, line, (size_t)length) != length) fprintf(stderr, "electron-trace: cannot write %s\n", path);
    if (fd >= 0) close(fd);
    errno = saved;
}

// Appends to STREAM, whose lock the caller holds.
static void append(Stream *stream, const void *bytes, size_t length) {
    const char *at = bytes;
    while (length > 0) {
        ssize_t n = write(stream->fd, at, length);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            trouble(stream->name, strerror(errno));
            return;
        }
        at += n;
        length -= (size_t)n;
    }
}

#pragma mark - The socket to Node

static int inHost(const void *address) {
    Dl_info info;
    return dladdr(address, &info) && info.dli_fbase == (void *)_NSGetMachExecuteHeader();
}

// spec: electron/upstream/runtime/host/main.m -- the host's first socketpair is Node's, and it keeps the first end. A
//       pair some framework makes for itself is not the host's
static int traceSocketpair(int domain, int type, int protocol, int sockets[2]) {
    const void *caller = __builtin_return_address(0);
    int result = socketpair(domain, type, protocol, sockets);
    int saved = errno;
    if (recording && result == 0 && inHost(caller) && __sync_bool_compare_and_swap(&paired, 0, 1)) traced = sockets[0];
    errno = saved;
    return result;
}

// The lock is held across the call, so that a stream's file is in the order the bytes went by.
static ssize_t traceWrite(int fd, const void *bytes, size_t length) {
    if (fd < 0 || fd != traced) return write(fd, bytes, length);
    pthread_mutex_lock(&streamOut.lock);
    ssize_t n = write(fd, bytes, length);
    int saved = errno;
    if (n > 0) append(&streamOut, bytes, (size_t)n);
    pthread_mutex_unlock(&streamOut.lock);
    errno = saved;
    return n;
}

static ssize_t traceRead(int fd, void *bytes, size_t length) {
    if (fd < 0 || fd != traced) return read(fd, bytes, length);
    pthread_mutex_lock(&streamIn.lock);
    ssize_t n = read(fd, bytes, length);
    int saved = errno;
    if (n > 0) append(&streamIn, bytes, (size_t)n);
    pthread_mutex_unlock(&streamIn.lock);
    errno = saved;
    return n;
}

static int traceClose(int fd) {
    // the number may be another file's from here on
    if (fd >= 0) __sync_bool_compare_and_swap(&traced, fd, -1);
    return close(fd);
}

typedef struct {
    const void *replacement, *replacee;
} Interpose;
__attribute__((used, section("__DATA,__interpose"))) static const Interpose interposed[] = {
    {(const void *)traceSocketpair, (const void *)socketpair},
    {(const void *)traceWrite, (const void *)write},
    {(const void *)traceRead, (const void *)read},
    {(const void *)traceClose, (const void *)close},
};

#pragma mark - The page

static unsigned long sequence, bridgesSeen, viewsSeen;

// OBJECT's number, kept on it, so that another at the same address later has its own.
static unsigned long numberOf(id object, unsigned long *seen) {
    static char key;
    pthread_mutex_lock(&streamBridge.lock);
    CFNumberRef number = (CFNumberRef)objc_getAssociatedObject(object, &key);
    long value;
    if (number) {
        CFNumberGetValue(number, kCFNumberLongType, &value);
    } else {
        value = (long)++*seen;
        number = CFNumberCreate(NULL, kCFNumberLongType, &value);
        objc_setAssociatedObject(object, &key, (id)number, OBJC_ASSOCIATION_RETAIN);
        CFRelease(number);
    }
    pthread_mutex_unlock(&streamBridge.lock);
    return (unsigned long)value;
}

static void record(const char *dir, const char *kind, unsigned long view, id text) {
    BOOL (*isKind)(id, SEL, Class) = (void *)objc_msgSend;
    BOOL isString = text && isKind(text, sel_registerName("isKindOfClass:"), objc_getClass("NSString"));
    CFIndex length = isString ? CFStringGetLength((CFStringRef)text) : 0;
    UniChar *characters = malloc((size_t)length * sizeof *characters + 1);
    // \uXXXX is the longest a UTF-16 unit gets; the rest is the record around it
    size_t room = (size_t)length * 6 + 512, used = 0;
    char *line = malloc(room);
    pthread_mutex_lock(&streamBridge.lock);
    if (!characters || !line) {
        trouble(streamBridge.name, "out of memory");
        goto done;
    }
    used += (size_t)snprintf(line, room, "{\"seq\":%lu,\"dir\":\"%s\",\"kind\":\"%s\",\"view\":%lu,\"text\":", ++sequence,
                             dir, kind, view);
    if (isString) {
        CFStringGetCharacters((CFStringRef)text, CFRangeMake(0, length), characters);
        line[used++] = '"';
        for (CFIndex i = 0; i < length; i++) {
            UniChar c = characters[i];
            if (c >= 0x20 && c < 0x7f && c != '"' && c != '\\') line[used++] = (char)c;
            else used += (size_t)snprintf(line + used, 7, "\\u%04x", c);
        }
        line[used++] = '"';
    } else {
        used += (size_t)snprintf(line + used, 5, "null");
        if (text) used += (size_t)snprintf(line + used, 200, ",\"class\":\"%.180s\"", object_getClassName(text));
    }
    line[used++] = '}';
    line[used++] = '\n';
    append(&streamBridge, line, used);
done:
    pthread_mutex_unlock(&streamBridge.lock);
    free(characters);
    free(line);
}

static void (*realSend)(id, SEL, id), (*realLog)(id, SEL, id), (*realPreloadFailed)(id, SEL, id);
static id (*realSendSync)(id, SEL, id), (*realEvaluate)(id, SEL, id);

static void traceSend(id self, SEL command, id text) {
    record("in", "send", numberOf(self, &bridgesSeen), text);
    realSend(self, command, text);
}

static id traceSendSync(id self, SEL command, id text) {
    // spec: electron/tests/trace/trace_hooks.m -- the call may free the bridge, so nothing asks it anything afterwards
    unsigned long view = numberOf(self, &bridgesSeen);
    record("in", "sendSync", view, text);
    id reply = realSendSync(self, command, text);
    record("out", "reply", view, reply);
    return reply;
}

static void traceLog(id self, SEL command, id text) {
    record("in", "log", numberOf(self, &bridgesSeen), text);
    realLog(self, command, text);
}

static void tracePreloadFailed(id self, SEL command, id text) {
    record("in", "preloadFailed", numberOf(self, &bridgesSeen), text);
    realPreloadFailed(self, command, text);
}

static id traceEvaluate(id self, SEL command, id text) {
    record("out", "script", numberOf(self, &viewsSeen), text);
    return realEvaluate(self, command, text);
}

// spec: trace_compare.py -- a class or method the host no longer has, or has with another shape, is trouble, never a
//       kind of record that quietly stops
static void hook(const char *className, const char *selectorName, char returns, void *hooked, void *real) {
    char name[160], returned[8] = "", argument[8] = "";
    snprintf(name, sizeof name, "%s has no usable -%s", className, selectorName);
    Class class = objc_getClass(className);
    SEL selector = sel_registerName(selectorName);
    Method method = class ? class_getInstanceMethod(class, selector) : NULL;
    if (!method || method == class_getInstanceMethod(class_getSuperclass(class), selector) ||
        method_getNumberOfArguments(method) != 3) {
        trouble(name, NULL);
        return;
    }
    method_getReturnType(method, returned, sizeof returned);
    method_getArgumentType(method, 2, argument, sizeof argument);
    if (returned[0] != returns || argument[0] != '@') {
        trouble(name, method_getTypeEncoding(method));
        return;
    }
    *(IMP *)real = method_getImplementation(method);
    method_setImplementation(method, (IMP)hooked);
}

static void willFinishLaunching(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object,
                                CFDictionaryRef info) {
    (void)center, (void)observer, (void)name, (void)object, (void)info;
    static int hooked;
    if (!__sync_bool_compare_and_swap(&hooked, 0, 1)) return;
    hook("EHBridge", "send:", 'v', (void *)traceSend, &realSend);
    hook("EHBridge", "sendSync:", '@', (void *)traceSendSync, &realSendSync);
    hook("EHBridge", "log:", 'v', (void *)traceLog, &realLog);
    hook("EHBridge", "preloadFailed:", 'v', (void *)tracePreloadFailed, &realPreloadFailed);
    hook("WebView", "stringByEvaluatingJavaScriptFromString:", '@', (void *)traceEvaluate, &realEvaluate);
}

#pragma mark - A crash

// platform: on 10.9.5 (measured 2026-12-25) backtrace() inside a handler prints "???" where the function that faulted
//           should be, so the frames come from the interrupted registers; and pthread_get_stacksize_np() says 524288
//           for a main thread whose limit is 8388608, so only the stack's top bounds the walk
static int framesOf(const ucontext_t *context, void **frames, int most) {
    uintptr_t pc = context->uc_mcontext->__ss.__rip, sp = context->uc_mcontext->__ss.__rsp;
    uintptr_t frame = context->uc_mcontext->__ss.__rbp;
    uintptr_t top = (uintptr_t)pthread_get_stackaddr_np(pthread_self());
    Dl_info info;
    int count = 0;
    frames[count++] = (void *)pc;
    // a call through a bad pointer faults at that address, with its caller on top of the stack
    if (!dladdr((void *)pc, &info) && sp <= top - sizeof(void *)) frames[count++] = *(void **)sp;
    while (count < most && frame >= sp && frame <= top - 2 * sizeof(void *) && frame % sizeof(void *) == 0) {
        void **link = (void **)frame;
        if (!link[1]) break;
        frames[count++] = link[1];
        if ((uintptr_t)link[0] <= frame) break;
        frame = (uintptr_t)link[0];
    }
    return count;
}

static void crashed(int number, siginfo_t *info, void *context) {
    static volatile int busy;
    // another thread's crash waits here for the first one's to end the process
    while (!__sync_bool_compare_and_swap(&busy, 0, 1)) pause();
    // naming the frames takes dyld's lock, which the crash may have left held; the process then ends as SIGALRM, not as
    // the signal it crashed on, which crash.txt's first line still says
    signal(SIGALRM, SIG_DFL);
    alarm(10);
    void *frames[128];
    char line[160];
    int fd = open(crashPath, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd >= 0) {
        int length = snprintf(line, sizeof line, "signal %d code %d address %p on %s\n", number, info->si_code,
                              info->si_addr, pthread_main_np() ? "the main thread" : "a secondary thread");
        // written first, for a stack too broken to walk
        if (write(fd, line, (size_t)length) == length) backtrace_symbols_fd(frames, framesOf(context, frames, 128), fd);
        close(fd);
    }
    // it stays blocked, so it is delivered to this thread, in the state it crashed in, once this returns
    signal(number, SIG_DFL);
    pthread_kill(pthread_self(), number);
}

static void catchCrashes(void) {
    static char alternate[64 * 1024];
    stack_t stack = {.ss_sp = alternate, .ss_size = sizeof alternate, .ss_flags = 0};
    int numbers[] = {SIGSEGV, SIGBUS, SIGILL, SIGABRT};
    struct sigaction action;
    memset(&action, 0, sizeof action);
    action.sa_sigaction = crashed;
    action.sa_flags = SA_SIGINFO | SA_ONSTACK;
    for (size_t i = 0; i < sizeof numbers / sizeof *numbers; i++) sigaddset(&action.sa_mask, numbers[i]);
    // only the main thread gets a stack of its own to report an overflow of its first from
    if (sigaltstack(&stack, NULL) != 0) trouble("sigaltstack", strerror(errno));
    for (size_t i = 0; i < sizeof numbers / sizeof *numbers; i++)
        if (sigaction(numbers[i], &action, NULL) != 0) trouble("sigaction", strerror(errno));
}

#pragma mark - Starting

static BOOL openStream(Stream *stream) {
    char path[MAXPATHLEN + 16];
    snprintf(path, sizeof path, "%s/%s", directory, stream->name);
    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_APPEND | O_CLOEXEC, 0644);
    if (fd < 0) {
        trouble(stream->name, strerror(errno));
        return NO;
    }
    // out of the way of the low numbers the host's own descriptors get
    int high = fcntl(fd, F_DUPFD_CLOEXEC, 200);
    stream->fd = high < 0 ? fd : high;
    if (high >= 0) close(fd);
    return YES;
}

__attribute__((constructor)) static void start(void) {
    const char *where = getenv("RECAULK_TRACE_DIR");
    Class bridge = objc_getClass("EHBridge");
    if (!where || !*where || !bridge || !inHost(bridge)) return;
    if (!realpath(where, directory)) {
        fprintf(stderr, "electron-trace: %s: %s\n", where, strerror(errno));
        return;
    }
    snprintf(crashPath, sizeof crashPath, "%.*s/crash.txt", (int)(sizeof crashPath - 16), directory);
    catchCrashes();
    if (!openStream(&streamOut) || !openStream(&streamIn) || !openStream(&streamBridge)) return;
    CFNotificationCenterAddObserver(CFNotificationCenterGetLocalCenter(), directory, willFinishLaunching,
                                    CFSTR("NSApplicationWillFinishLaunchingNotification"), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    recording = 1;
}
