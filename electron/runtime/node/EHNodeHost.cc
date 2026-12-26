// libuv as a guest of the main thread's CFRunLoop, and the crossing between the host's values and JavaScript's. This file
// keeps no queue: what waits for the stack to unwind waits with the caller, which asks EHNodeDepth.
//
// The loop: a CFFileDescriptor on uv_backend_fd and a timer set from uv_backend_timeout, both in the common modes, each
// give libuv a turn. A turn never starts inside another, nor under any JavaScript.
#include "EHNodeHost.h"

#include <mach/mach.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include <memory>
#include <string>
#include <vector>

#include "node.h"
#include "uv.h"

using v8::Context;
using v8::Function;
using v8::FunctionCallbackInfo;
using v8::Global;
using v8::HandleScope;
using v8::Isolate;
using v8::Local;
using v8::MaybeLocal;
using v8::Object;
using v8::String;
using v8::Value;

struct EHNodeHost {
    EHNodeCallbacks callbacks;
    const EHNodeKept *kept;
    std::unique_ptr<node::CommonEnvironmentSetup> setup;
    node::MultiIsolatePlatform *platform;
    Isolate *isolate;
    node::Environment *env;
    Global<Context> context;
    Global<Object> process, receiver;
    uv_loop_t *loop;
    uv_async_t wake;            // referenced for the app's whole life, so that libuv always has something to wait for
    CFFileDescriptorRef backend;
    CFRunLoopTimerRef timer;
    int depth;                  // turns, and entries into JavaScript, on the stack
    bool running, idling, loaded, exited, ending;
    int code;
    EHNodeCounts counts;
};

#ifdef EH_NODE_PROBE_DEFAULT_MODE_ONLY
// For a guest probe that must be seen to fail: Node stops under a panel. A symbol, so that an object can be asked for it.
extern "C" __attribute__((visibility("default"), used)) const char EHNodeProbeDefaultModeOnly = 1;
#define EH_PUMP_MODES kCFRunLoopDefaultMode
#else
#define EH_PUMP_MODES kCFRunLoopCommonModes
#endif

namespace {

const double kTurnBudget = 0.004;       // one uv_run per wakeup is slow for setImmediate chains
const char kNoText[] = "host call failed";
const double kNever = 1e9;
const unsigned kEndingSeconds = 2;

double Now() {
    static mach_timebase_info_data_t base;
    if (!base.denom) mach_timebase_info(&base);
    return mach_absolute_time() * 1e-9 * base.numer / base.denom;
}

// platform: 10.9 has no clock_gettime, so no CLOCK_THREAD_CPUTIME_ID
double CPUTime() {
    thread_basic_info_data_t info;
    mach_msg_type_number_t count = THREAD_BASIC_INFO_COUNT;
    if (thread_info(pthread_mach_thread_np(pthread_self()), THREAD_BASIC_INFO, (thread_info_t)&info, &count) != KERN_SUCCESS)
        return 0;
    return info.user_time.seconds + info.system_time.seconds
        + (info.user_time.microseconds + info.system_time.microseconds) * 1e-6;
}

// What every use of V8 from the host needs. The isolate stays locked and entered from EHNodeHostCreate on.
struct Scope {
    HandleScope handles;
    Context::Scope context;
    explicit Scope(EHNodeHost *h) : handles(h->isolate), context(h->context.Get(h->isolate)) {}
};
struct Depth {
    EHNodeHost *h;
    explicit Depth(EHNodeHost *host) : h(host) { h->depth++; }
    ~Depth() { h->depth--; }
};
struct Flag {   // true as long as this lives, also when an exception passes
    bool &flag;
    explicit Flag(bool &f) : flag(f) { flag = true; }
    ~Flag() { flag = false; }
};

Local<String> Text(Isolate *isolate, const char *text) {
    Local<String> string;
    if (String::NewFromUtf8(isolate, text).ToLocal(&string)) return string;
    return String::Empty(isolate);
}
std::string Utf8(Isolate *isolate, Local<Value> value) {
    String::Utf8Value text(isolate, value);
    return *text ? std::string(*text, text.length()) : std::string("(no text)");
}

// message of an Error, String() of anything else. Nothing in it may throw.
std::string ErrorText(Isolate *isolate, Local<Value> thrown) {
    v8::TryCatch caught(isolate);
    Local<Context> context = isolate->GetCurrentContext();
    Local<Value> text = thrown, constructor;
    if (thrown->IsObject()) {
        bool error = thrown->IsNativeError();   // of any context; the constructor also knows DOMException
        if (!error && context->Global()->Get(context, Text(isolate, "Error")).ToLocal(&constructor) && constructor->IsObject())
            error = thrown->InstanceOf(context, constructor.As<Object>()).FromMaybe(false);
        if (error && !thrown.As<Object>()->Get(context, Text(isolate, "message")).ToLocal(&text)) return kNoText;
    }
    Local<String> string;
    if (!(text->IsSymbol() ? text->ToDetailString(context) : text->ToString(context)).ToLocal(&string)) return kNoText;
    std::string made = Utf8(isolate, string);
    return made.empty() ? kNoText : made;
}

#pragma mark - Values

// The value JSON.parse made, and nothing else: no getters, no toJSON, no cycles.
CFTypeRef CopyParsed(Local<Context> context, Local<Value> value);

CFStringRef CopyString(Isolate *isolate, Local<String> string) {
    uint32_t length = string->Length();
    if (string->ContainsOnlyOneByte()) {
        std::vector<uint8_t> bytes(length + 1);
        string->WriteOneByteV2(isolate, 0, length, bytes.data());
        return CFStringCreateWithBytes(nullptr, bytes.data(), length, kCFStringEncodingISOLatin1, false);
    }
    std::vector<uint16_t> units(length + 1);
    string->WriteV2(isolate, 0, length, units.data());
    return CFStringCreateWithCharacters(nullptr, units.data(), length);   // a lone surrogate stays one
}
CFTypeRef CopyNumber(double number) {
    if (number != number || number - number != 0) return CFRetain(kCFNull);
    if (number >= -9223372036854775808.0 && number < 9223372036854775808.0 && number == (double)(int64_t)number) {
        int64_t whole = (int64_t)number;   // -0 too, which JSON writes as 0
        return CFNumberCreate(nullptr, kCFNumberSInt64Type, &whole);
    }
    return CFNumberCreate(nullptr, kCFNumberDoubleType, &number);
}
CFTypeRef CopyScalar(Isolate *isolate, Local<Value> value) {   // NULL: not one
    if (value->IsNull()) return CFRetain(kCFNull);
    if (value->IsBoolean()) return CFRetain(value->IsTrue() ? kCFBooleanTrue : kCFBooleanFalse);
    if (value->IsNumber()) return CopyNumber(value.As<v8::Number>()->Value());
    if (value->IsString()) return CopyString(isolate, value.As<String>());
    return nullptr;
}
CFTypeRef CopyParsed(Local<Context> context, Local<Value> value) {
    Isolate *isolate = Isolate::GetCurrent();
    if (CFTypeRef scalar = CopyScalar(isolate, value)) return scalar;
    if (value->IsArray()) {
        Local<v8::Array> array = value.As<v8::Array>();
        CFMutableArrayRef copy = CFArrayCreateMutable(nullptr, 0, &kCFTypeArrayCallBacks);
        for (uint32_t i = 0; i < array->Length(); i++) {
            HandleScope handles(isolate);
            CFTypeRef item = CopyParsed(context, array->Get(context, i).ToLocalChecked());
            CFArrayAppendValue(copy, item);
            CFRelease(item);
        }
        return copy;
    }
    Local<Object> object = value.As<Object>();
    Local<v8::Array> names = object->GetOwnPropertyNames(context, v8::ONLY_ENUMERABLE,
        v8::KeyConversionMode::kConvertToString).ToLocalChecked();
    CFMutableDictionaryRef copy = CFDictionaryCreateMutable(nullptr, 0, &kCFTypeDictionaryKeyCallBacks,
                                                            &kCFTypeDictionaryValueCallBacks);
    for (uint32_t i = 0; i < names->Length(); i++) {
        HandleScope handles(isolate);
        Local<Value> name = names->Get(context, i).ToLocalChecked();
        CFStringRef key = CopyString(isolate, name.As<String>());
        CFTypeRef item = CopyParsed(context, object->Get(context, name).ToLocalChecked());
        CFDictionarySetValue(copy, key, item);
        CFRelease(item);
        CFRelease(key);
    }
    return copy;
}

// *copy is what JSON.parse(JSON.stringify(value)) is, or NULL for undefined. false: it threw, V8's own TypeError or what a
// getter or toJSON of the value threw.
bool CopyValue(EHNodeHost *h, Local<Value> value, CFTypeRef *copy) {
    Isolate *isolate = h->isolate;
    if ((*copy = CopyScalar(isolate, value))) return true;
    Local<Context> context = isolate->GetCurrentContext();
    Local<String> json;
    Local<Value> parsed;
    if (!v8::JSON::Stringify(context, value).ToLocal(&json)) return false;
    // V8 gives the text "undefined" for what JSON.stringify gives undefined for. No JSON text is that.
    if (json->StringEquals(String::NewFromUtf8Literal(isolate, "undefined"))) return true;
    if (!v8::JSON::Parse(context, json).ToLocal(&parsed)) return false;
    *copy = CopyParsed(context, parsed);
    return true;
}

Local<Value> StringValue(Isolate *isolate, CFStringRef string) {
    CFIndex length = CFStringGetLength(string);
    Local<String> made;
    if (const char *ascii = CFStringGetCStringPtr(string, kCFStringEncodingASCII)) {
        if (String::NewFromOneByte(isolate, (const uint8_t *)ascii, v8::NewStringType::kNormal, (int)length).ToLocal(&made))
            return made;
    } else if (length <= String::kMaxLength) {
        std::vector<UniChar> units(length + 1);
        CFStringGetCharacters(string, CFRangeMake(0, length), units.data());
        if (String::NewFromTwoByte(isolate, units.data(), v8::NewStringType::kNormal, (int)length).ToLocal(&made))
            return made;
    }
    fprintf(stderr, "electron: a string of %ld characters is too long for JavaScript, and became null\n", (long)length);
    return v8::Null(isolate);
}
Local<Value> MakeValue(EHNodeHost *h, CFTypeRef value) {
    Isolate *isolate = h->isolate;
    v8::EscapableHandleScope handles(isolate);
    Local<Context> context = isolate->GetCurrentContext();
    CFTypeID type = CFGetTypeID(value);
    if (type == CFStringGetTypeID()) return handles.Escape(StringValue(isolate, (CFStringRef)value));
    if (type == CFBooleanGetTypeID())
        return handles.Escape(v8::Boolean::New(isolate, CFBooleanGetValue((CFBooleanRef)value)).As<Value>());
    if (type == CFNumberGetTypeID()) {
        double number = 0;
        CFNumberGetValue((CFNumberRef)value, kCFNumberDoubleType, &number);
        if (number - number != 0) return handles.Escape(v8::Null(isolate).As<Value>());   // NaN and the infinities
        return handles.Escape(v8::Number::New(isolate, number + 0.0).As<Value>());        // -0 + 0 is 0
    }
    if (type == CFArrayGetTypeID()) {
        CFIndex count = CFArrayGetCount((CFArrayRef)value);
        Local<v8::Array> array = v8::Array::New(isolate, (int)count);
        for (CFIndex i = 0; i < count; i++) {
            HandleScope inner(isolate);
            array->CreateDataProperty(context, (uint32_t)i, MakeValue(h, CFArrayGetValueAtIndex((CFArrayRef)value, i))).Check();
        }
        return handles.Escape(array.As<Value>());
    }
    if (type == CFDictionaryGetTypeID()) {
        CFIndex count = CFDictionaryGetCount((CFDictionaryRef)value);
        std::vector<const void *> keys(count + 1), items(count + 1);
        CFDictionaryGetKeysAndValues((CFDictionaryRef)value, keys.data(), items.data());
        Local<Object> object = Object::New(isolate);
        for (CFIndex i = 0; i < count; i++) {
            HandleScope inner(isolate);
            Local<Value> key;
            if (CFGetTypeID(keys[i]) == CFStringGetTypeID()) key = StringValue(isolate, (CFStringRef)keys[i]);
            if (key.IsEmpty() || !key->IsString()) {
                fprintf(stderr, "electron: a key that is no string can't cross to JavaScript\n");
                continue;
            }
            object->CreateDataProperty(context, key.As<String>(), MakeValue(h, items[i])).Check();
        }
        return handles.Escape(object.As<Value>());
    }
    if (type != CFNullGetTypeID()) {
        CFStringRef name = CFCopyTypeIDDescription(type);
        char text[64] = "?";
        if (name) CFStringGetCString(name, text, sizeof text, kCFStringEncodingUTF8);
        if (name) CFRelease(name);
        fprintf(stderr, "electron: a %s can't cross to JavaScript, and became null\n", text);
    }
    return handles.Escape(v8::Null(isolate).As<Value>());
}
Local<Value> MakeValueOr(EHNodeHost *h, CFTypeRef value, Local<Value> missing) { return value ? MakeValue(h, value) : missing; }

#pragma mark - The two loops

bool Over(EHNodeHost *h) { return h->exited || h->ending; }

// Whether libuv has anything to do but wait for EHNodeWake
bool Alive(EHNodeHost *h) {
    uv_unref((uv_handle_t *)&h->wake);
    bool alive = uv_loop_alive(h->loop);
    uv_ref((uv_handle_t *)&h->wake);
    return alive;
}

void Turn(EHNodeHost *h) {
    if (Over(h)) return;
    if (h->depth) { h->counts.refused++; return; }
    double start = Now(), startCPU = CPUTime(), spent;
    {
        Depth depth(h);
        Scope scope(h);
        v8::SealHandleScope seal(h->isolate);
        do {
            if (h->running) h->counts.nested++;   // the guard above is what keeps this 0
            bool outer = h->running;
            h->running = true;
            uv_run(h->loop, UV_RUN_NOWAIT);
            h->running = outer;
            spent = Now() - start;
        } while (!Over(h) && uv_backend_timeout(h->loop) == 0 && spent < kTurnBudget);
    }
    h->counts.turns++;
    if (spent > h->counts.longest) h->counts.longest = spent;
    double worked = CPUTime() - startCPU;
    if (worked > h->counts.longestCPU) h->counts.longestCPU = worked;
}
void OnTimer(CFRunLoopTimerRef, void *h);
CFRunLoopTimerRef MakeTimer(EHNodeHost *h, double wait) {
    CFRunLoopTimerContext context = {0, h, nullptr, nullptr, nullptr};
    CFRunLoopTimerRef timer = CFRunLoopTimerCreate(nullptr, CFAbsoluteTimeGetCurrent() + wait, 0, 0, 0, OnTimer, &context);
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, EH_PUMP_MODES);
    return timer;
}
void Arm(EHNodeHost *h) {
    if (Over(h)) return;
    uv_update_time(h->loop);   // libuv's clock stood still while JavaScript ran
    int timeout = uv_backend_timeout(h->loop);
    CFFileDescriptorEnableCallBacks(h->backend, kCFFileDescriptorReadCallBack);
    // platform: a CFRunLoopTimer doesn't fire while its own callout is on the stack, where idle may run a dialog. So each
    //           wait has a timer of its own.
    CFRunLoopTimerInvalidate(h->timer);
    CFRelease(h->timer);
    h->timer = MakeTimer(h, timeout < 0 ? kNever : timeout / 1000.0);
}
int Idle(EHNodeHost *h) {
    if (Over(h) || h->idling || EHNodeDepth(h) > 0) return 0;
    Flag idling(h->idling);
    return h->callbacks.idle(h->callbacks.context);
}
// After any JavaScript, or a wakeup. Armed before idle is called, since that may run a dialog, during which Node goes on.
void Settle(EHNodeHost *h) {
    if (h->depth) { h->counts.refused++; return; }   // whoever is on the stack settles when it ends
    Turn(h);
    Arm(h);
    Idle(h);
}
void OnBackend(CFFileDescriptorRef, CFOptionFlags, void *h) { Settle(static_cast<EHNodeHost *>(h)); }
void OnTimer(CFRunLoopTimerRef, void *h) { Settle(static_cast<EHNodeHost *>(h)); }
void OnWake(uv_async_t *) {}

#pragma mark - host

EHNodeHost *HostOf(const FunctionCallbackInfo<Value> &args) {
    return static_cast<EHNodeHost *>(args.Data().As<v8::External>()->Value());
}
bool ExitBegun(EHNodeHost *h) {
    if (Over(h)) return true;
    Local<Value> exiting;
    return h->process.Get(h->isolate)->Get(h->isolate->GetCurrentContext(), Text(h->isolate, "_exiting")).ToLocal(&exiting)
        && exiting->IsTrue();
}
void ThrowTypeError(EHNodeHost *h, const char *text) {
    h->isolate->ThrowException(v8::Exception::TypeError(Text(h->isolate, text)));
}
void ThrowCoded(EHNodeHost *h, const char *code, const std::string &text) {
    Local<Value> error = v8::Exception::Error(Text(h->isolate, text.c_str()));
    (void)error.As<Object>()->Set(h->isolate->GetCurrentContext(), Text(h->isolate, "code"), Text(h->isolate, code));
    h->isolate->ThrowException(error);
}

void Command(const FunctionCallbackInfo<Value> &args, int kind) {
    EHNodeHost *h = HostOf(args);
    if (kind == EHNodeSyncCall) args.GetReturnValue().SetNull();
    if (ExitBegun(h)) return;
    if (!args[0]->IsString()) return ThrowTypeError(h, "the method must be a string");
    std::string method = Utf8(h->isolate, args[0]);
    int64_t id = 0;
    if (kind == EHNodeAsyncCall) {
        double number = args[2]->IsNumber() ? args[2].As<v8::Number>()->Value() : 0;
        if (!(number >= 1 && number <= 9007199254740991.0) || number != (double)(int64_t)number)
            return ThrowTypeError(h, "the id must be a whole number from 1 to 2^53 - 1");
        id = (int64_t)number;
    }
    CFTypeRef payload = nullptr, result = nullptr;
    if (!CopyValue(h, args[1], &payload)) return;
    if (ExitBegun(h)) {   // a toJSON may have called process.exit, and that an exit listener
        if (payload) CFRelease(payload);
        return;
    }
    char *error = nullptr;
    int status = h->callbacks.command(h->callbacks.context, kind, id, method.c_str(), payload, &result, &error);
    if (payload) CFRelease(payload);
    if (kind == EHNodeSyncCall) {
        if (status == EHNodeLate) ThrowCoded(h, "EH_LATE_REPLY", method + ": the host has not replied yet");
        else if (status == EHNodeDone) args.GetReturnValue().Set(MakeValueOr(h, result, v8::Null(h->isolate)));
        else ThrowCoded(h, "EH_HOST_ERROR", error && *error ? error : kNoText);
    }
    if (result) CFRelease(result);
    free(error);
}
void Post(const FunctionCallbackInfo<Value> &args) { Command(args, EHNodePost); }
void Call(const FunctionCallbackInfo<Value> &args) { Command(args, EHNodeAsyncCall); }
void CallSync(const FunctionCallbackInfo<Value> &args) { Command(args, EHNodeSyncCall); }
void Receive(const FunctionCallbackInfo<Value> &args) {
    EHNodeHost *h = HostOf(args);
    if (!args[0]->IsObject()) return ThrowTypeError(h, "the receiver must be an object");
    if (!h->receiver.IsEmpty()) return ThrowTypeError(h, "there is a receiver already");
    h->receiver.Reset(h->isolate, args[0].As<Object>());
}
void Loaded(const FunctionCallbackInfo<Value> &args) { HostOf(args)->loaded = true; }

Local<Object> MakeHost(EHNodeHost *h) {
    static const struct { const char *name; v8::FunctionCallback function; } functions[] = {
        {"post", Post}, {"call", Call}, {"callSync", CallSync}, {"receive", Receive}, {"loaded", Loaded}};
    Local<Context> context = h->isolate->GetCurrentContext();
    Local<Object> host = Object::New(h->isolate);
    Local<v8::External> self = v8::External::New(h->isolate, h);
    for (auto &f : functions)
        host->CreateDataProperty(context, Text(h->isolate, f.name),
                                 Function::New(context, f.function, self).ToLocalChecked()).Check();
    Local<Object> kept = Object::New(h->isolate);
    for (auto &variable : h->kept->variables)
        if (variable.value) kept->CreateDataProperty(context, Text(h->isolate, variable.name),
                                                     Text(h->isolate, variable.value)).Check();
    host->CreateDataProperty(context, Text(h->isolate, "kept"), kept).Check();
    return host;
}

#pragma mark - The receiver

// Calls receiver[name]. Nothing: it threw, or there is no such function.
MaybeLocal<Value> CallReceiver(EHNodeHost *h, const char *name, int count, Local<Value> *arguments) {
    Local<Context> context = h->isolate->GetCurrentContext();
    Local<Object> receiver = h->receiver.Get(h->isolate);
    Local<Value> function;
    if (!receiver->Get(context, Text(h->isolate, name)).ToLocal(&function)) return {};
    if (!function->IsFunction()) {
        h->isolate->ThrowException(v8::Exception::TypeError(Text(h->isolate, (std::string("no receiver.") + name).c_str())));
        return {};
    }
    return function.As<Function>()->Call(context, receiver, count, arguments);
}

// spec: a throw here reaches uncaughtException, through CallbackScope's verbose TryCatch
void Deliver(EHNodeHost *h, const char *name, const char *what, int64_t id, const char *error, CFTypeRef value) {
    if (Over(h)) return;
    if (EHNodeDepth(h) > 0) {
        fprintf(stderr, "electron: %s %s came %s, and was dropped\n", name, what,
                h->depth ? "with JavaScript on the stack" : "before there was a receiver");
        return;
    }
    {
        Depth depth(h);
        Scope scope(h);
        Isolate *isolate = h->isolate;
        Local<Value> nothing = v8::Undefined(isolate);
        node::CallbackScope callback(isolate, Object::New(isolate), {0, 0});
        if (id) {
            Local<Value> arguments[] = {v8::Number::New(isolate, (double)id),
                                        error ? Text(isolate, *error ? error : kNoText).As<Value>() : v8::Null(isolate).As<Value>(),
                                        error ? nothing : MakeValueOr(h, value, v8::Null(isolate))};
            (void)CallReceiver(h, name, 3, arguments);
        } else {
            Local<Value> arguments[] = {Text(isolate, what), MakeValueOr(h, value, nothing)};
            (void)CallReceiver(h, name, 2, arguments);
        }
    }
    Settle(h);
}

#pragma mark - Starting

const uint32_t kSnapshotMagic = 0x143da19;   // Node's src/env.h, SnapshotData::kMagic

// NULL: start without one. Node ends the process on a file that doesn't start with its magic number.
node::EmbedderSnapshotData::Pointer ReadSnapshot(const char *path) {
    FILE *file = *path ? fopen(path, "r") : nullptr;
    if (!file) return nullptr;
    std::vector<char> blob;
    char buffer[65536];
    for (size_t n; (n = fread(buffer, 1, sizeof buffer, file)) > 0; ) {
        blob.insert(blob.end(), buffer, buffer + n);
        if (blob.size() >= sizeof kSnapshotMagic && memcmp(blob.data(), &kSnapshotMagic, sizeof kSnapshotMagic) != 0) break;
    }
    bool whole = !ferror(file) && feof(file) && blob.size() > sizeof kSnapshotMagic
        && memcmp(blob.data(), &kSnapshotMagic, sizeof kSnapshotMagic) == 0;
    fclose(file);
    return whole ? node::EmbedderSnapshotData::FromBlob(blob) : nullptr;
}

EHNodeHost *Refuse(char **error, const std::vector<std::string> &reasons) {
    std::string all;
    for (const std::string &reason : reasons) all += (all.empty() ? "" : "; ") + reason;
    if (error) *error = strdup(all.empty() ? "Node would not start" : all.c_str());
    return nullptr;
}

void Run(EHNodeHost *h, const char *bootstrap, void *settings, bool *threw) {
    Depth depth(h);
    Scope scope(h);
    // Through Node's own CommonJS compiler, which gives the bootstrap a working import().
    std::string source = std::string("return function (host, settings, require) {") + bootstrap + "\n};";
    bool ran = false;
    (void)node::LoadEnvironment(h->env, [&](const node::StartExecutionCallbackInfo &info) -> MaybeLocal<Value> {
        ran = true;
        Isolate *isolate = h->isolate;
        Local<Context> context = isolate->GetCurrentContext();
        h->process.Reset(isolate, info.process_object);
        v8::TryCatch caught(isolate);
        Local<Value> text = Text(isolate, source.c_str()), function;
        if (info.run_cjs->Call(context, v8::Null(isolate), 1, &text).ToLocal(&function)) {
            Local<Value> arguments[] = {MakeHost(h), MakeValueOr(h, (CFTypeRef)settings, Object::New(isolate)),
                                        info.native_require};
            Local<Value> result;
            if (function.As<Function>()->Call(context, v8::Undefined(isolate), 3, arguments).ToLocal(&result)) return result;
        }
        *threw = true;
        Local<Value> stack;
        if (caught.HasCaught() && caught.StackTrace(context).ToLocal(&stack))
            fprintf(stderr, "electron: the bootstrap threw: %s\n", Utf8(isolate, stack).c_str());
        else if (caught.HasCaught())
            fprintf(stderr, "electron: the bootstrap threw: %s\n", Utf8(isolate, caught.Exception()).c_str());
        return v8::Undefined(isolate);
    });
    if (ran) return;
    fprintf(stderr, "electron: Node could not run the bootstrap\n");
    *threw = true;
}

void *EndLater(void *code) {
    sigset_t all;
    sigfillset(&all);
    pthread_sigmask(SIG_BLOCK, &all, nullptr);
    for (unsigned left = kEndingSeconds; left; ) left = sleep(left);
    _exit((int)(intptr_t)code);
}

}  // namespace

EHNodeHost *EHNodeHostCreate(const EHNodeFacts *facts, int argc, char **argv, const EHNodeKept *kept, EHNodeCallbacks callbacks,
                             char **error) {
    if (!kept || kept->mode != EHNodeFilterApp) return Refuse(error, {"the environment was not filtered for an app"});
    const unsigned flags = kept->flags;
    std::vector<char *> allowed(argc + 1);
    int count = EHNodeFilterArguments(argc, argv, flags, allowed.data());
    std::vector<std::string> arguments(allowed.begin(), allowed.begin() + count), own;
    if (arguments.empty()) arguments.push_back("node");
    // Electron's rule: a rejection nobody handles warns. In process.execArgv a fork would inherit it, so that stays empty.
    arguments.insert(arguments.begin() + 1, "--unhandled-rejections=warn-with-error-code");
    for (int i = 0; i < argc; i++) if (i == 0 || strncmp(argv[i], "-psn_", 5) != 0) own.push_back(argv[i]);
    if (own.empty()) own.push_back("node");

    namespace Process = node::ProcessInitializationFlags;
    uint32_t process = Process::kNoStdioInitialization | Process::kNoDefaultSignalHandling | Process::kNoAdjustResourceLimits
        | Process::kNoUseLargePages | Process::kNoParseGlobalDebugVariables;
    if (!(flags & EHFuseNodeOptions)) process |= Process::kDisableNodeOptionsEnv;
    std::shared_ptr<node::InitializationResult> started =
        node::InitializeOncePerProcess(arguments, (Process::Flags)process);
    if (started->early_return()) return Refuse(error, started->errors());
    for (const std::string &warning : started->errors()) fprintf(stderr, "electron: %s\n", warning.c_str());

    uint64_t environment = node::EnvironmentFlags::kDefaultFlags | node::EnvironmentFlags::kNoGlobalSearchPaths;
    if (!(flags & EHFuseInspect)) environment |= node::EnvironmentFlags::kNoStartDebugSignalHandler;
    auto env_flags = (node::EnvironmentFlags::Flags)environment;
    std::vector<std::string> errors, none;
    node::EmbedderSnapshotData::Pointer snapshot = ReadSnapshot(facts->snapshot);
    std::unique_ptr<node::CommonEnvironmentSetup> setup = snapshot
        ? node::CommonEnvironmentSetup::CreateFromSnapshot(started->platform(), &errors, snapshot.get(), own, none, env_flags)
        : node::CommonEnvironmentSetup::Create(started->platform(), &errors, own, none, env_flags);
    if (!setup) return Refuse(error, errors);

    EHNodeHost *h = new EHNodeHost();
    h->callbacks = callbacks;
    h->kept = kept;
    h->platform = started->platform();
    h->isolate = setup->isolate();
    h->env = setup->env();
    h->loop = setup->event_loop();
    new v8::Locker(h->isolate);   // never unlocked: only this thread runs this isolate
    h->isolate->Enter();
    {
        HandleScope handles(h->isolate);
        h->context.Reset(h->isolate, setup->context());
    }
    h->setup = std::move(setup);
    if (snapshot) snapshot.release();   // the isolate reads from it as long as it lives
    node::SetProcessExitHandler(h->env, [h](node::Environment *, int code) { EHNodeHostEnd(h, code); });

    uv_async_init(h->loop, &h->wake, OnWake);
    CFFileDescriptorContext backend = {0, h, nullptr, nullptr, nullptr};
    h->backend = CFFileDescriptorCreate(nullptr, uv_backend_fd(h->loop), false, OnBackend, &backend);
    CFRunLoopSourceRef source = CFFileDescriptorCreateRunLoopSource(nullptr, h->backend, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), source, EH_PUMP_MODES);
    CFRelease(source);
    h->timer = MakeTimer(h, kNever);
    return h;
}

int EHNodeHostRun(EHNodeHost *h, const char *bootstrap, void *settings) {
    bool threw = false;
    Run(h, bootstrap, settings, &threw);
    if (threw) return -1;
    Settle(h);
    for (int quiet = 0; !h->loaded; ) {
        int owed = Idle(h);
        if (!Alive(h) && !Over(h)) {   // V8 may still be compiling something for a promise
            {
                Depth depth(h);
                Scope scope(h);
                h->platform->DrainTasks(h->isolate);
            }
            Settle(h);   // that ran JavaScript, under which a wakeup may have been refused
        }
        if (h->loaded) break;
        quiet = owed == 0 && !Alive(h) ? quiet + 1 : 0;
        if (quiet == 2) return 1;
        // A pass with nothing to wait for still serves what is ready. Otherwise it lasts until Node's next timer, since a timer
        // doesn't end a run of the run loop, and CFRunLoopStop might end a dialog's instead. 0.25 s bounds how late idle is
        // asked again.
        uv_update_time(h->loop);
        const int timeout = uv_backend_timeout(h->loop);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, quiet ? 0 : timeout < 0 || timeout > 250 ? 0.25 : timeout / 1000.0, true);
    }
    return 0;
}

void EHNodeEvent(EHNodeHost *h, const char *name, CFTypeRef payload) { Deliver(h, "event", name, 0, nullptr, payload); }

void EHNodeReply(EHNodeHost *h, int64_t id, const char *error, CFTypeRef value) {
    char what[32];
    snprintf(what, sizeof what, "%lld", (long long)id);
    // callSync has no id: this is the reply it threw EH_LATE_REPLY for the want of.
    if (id < 1) fprintf(stderr, "electron: a reply came after callSync had returned, and was dropped\n");
    else Deliver(h, "reply", what, id, error, value);
}

int EHNodeRequest(EHNodeHost *h, const char *method, CFTypeRef payload, CFTypeRef *result, char **error) {
    if (result) *result = nullptr;
    if (error) *error = nullptr;
    if (Over(h) || h->receiver.IsEmpty()) {
        if (error) *error = strdup(Over(h) ? "the app is ending" : "the app has not started");
        return EHNodeFailed;
    }
    int status = EHNodeFailed;
    {
        Depth depth(h);
        Scope scope(h);
        Isolate *isolate = h->isolate;
        node::CallbackScope callback(isolate, Object::New(isolate), {0, 0});
        v8::TryCatch caught(isolate);
        Local<Value> arguments[] = {Text(isolate, method), MakeValueOr(h, payload, v8::Undefined(isolate))}, answer;
        CFTypeRef copy = nullptr;
        if (CallReceiver(h, "request", 2, arguments).ToLocal(&answer)) {
            if (answer->IsPromise()) {
                fprintf(stderr, "electron: %s was answered with a promise, which can't wait; the host got nothing\n", method);
                // Not MarkAsHandled: Node has noted a rejection that is there already, and takes it back for a handler only.
                Local<Function> nothing;
                if (Function::New(isolate->GetCurrentContext(), [](const FunctionCallbackInfo<Value> &) {}).ToLocal(&nothing))
                    (void)answer.As<v8::Promise>()->Catch(isolate->GetCurrentContext(), nothing);
                status = EHNodeDone;
            } else if (CopyValue(h, answer, &copy)) {
                status = EHNodeDone;
                if (result) *result = copy;
                else if (copy) CFRelease(copy);
            }
        }
        if (status == EHNodeFailed && error) {
            Local<Value> thrown = caught.Exception();
            caught.Reset();
            *error = strdup(thrown.IsEmpty() ? kNoText : ErrorText(isolate, thrown).c_str());
        }
    }
    if (!h->depth) Settle(h);
    return status;
}

int EHNodeDepth(EHNodeHost *h) { return h->depth ? h->depth : h->receiver.IsEmpty(); }

void EHNodeWake(EHNodeHost *h) { uv_async_send(&h->wake); }

int EHNodeHostStop(EHNodeHost *h) {
    if (Over(h)) return h->code;
    Depth depth(h);
    Scope scope(h);
    h->code = node::EmitProcessExit(h->env).FromMaybe(1);
    h->exited = true;
    return h->code;
}

void EHNodeHostEnd(EHNodeHost *h, int code) {
    // Node's teardown waits for its thread pool, which may be stuck in a read; nothing on this thread could end that.
    pthread_t thread;
    if (pthread_create(&thread, nullptr, EndLater, (void *)(intptr_t)code) != 0) _exit(code);
    pthread_detach(thread);
    if (!h->ending) {
        h->ending = true;
        h->callbacks.exiting(h->callbacks.context, code);
    }
    // Not exit(): this one stops workers, the thread pool and V8's threads before static destructors run under them.
    node::DefaultProcessExitHandler(h->env, code);
    _exit(code);
}

EHNodeCounts EHNodeHostCounts(EHNodeHost *h) { return h->counts; }
