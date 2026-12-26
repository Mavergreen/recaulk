// platform: macOS-only -- kevent64
// spec: verify.py "THE LOG FORMAT", n4 kevent64 and n5 -- crash() crashes the process on purpose. events(callback) starts a
//       thread that waits in kevent64 on a pipe for each of LANES; send(lane, number, length) writes a message there, and
//       callback(lane, number, right) comes once the event was delivered, with whether its lane, length and bytes were right
#include <node_api.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/event.h>
#include <sys/types.h>
#include "crash.h"

enum { LANES = 4, MOST = 4096 };
static const uint64_t COOKIE = 0x5ca1ab1e00000000ull;
static int queue = -1, pipes[LANES][2];
static uint32_t lengths[LANES];     // written before the pipe, read after it
static napi_threadsafe_function deliver;
struct arrival { int lane, right; uint32_t number; };

static uint8_t byte_of(uint32_t number, uint32_t at) { return (uint8_t)(number * 31 + at * 7); }

static void *wait_for_events(void *unused) {
    (void)unused;
    for (;;) {
        struct kevent64_s events[LANES];
        int count = kevent64(queue, NULL, 0, events, LANES, 0, NULL), i;
        for (i = 0; i < count; i++) {
            static uint8_t bytes[MOST];
            struct arrival *arrival = malloc(sizeof *arrival);
            uint32_t at;
            ssize_t got;
            arrival->lane = (int)(events[i].udata - COOKIE);
            if (arrival->lane < 0 || arrival->lane >= LANES) {   // the event's own word for whose it is was lost
                arrival->lane = -1;
                arrival->right = 0;
                arrival->number = 0;
                napi_call_threadsafe_function(deliver, arrival, napi_tsfn_blocking);
                continue;
            }
            got = read(pipes[arrival->lane][0], bytes, sizeof bytes);
            memcpy(&arrival->number, bytes, sizeof arrival->number);
            arrival->right = events[i].ident == (uint64_t)pipes[arrival->lane][0] && events[i].filter == EVFILT_READ &&
                             events[i].data == (int64_t)lengths[arrival->lane] && got == (ssize_t)lengths[arrival->lane];
            for (at = sizeof arrival->number; arrival->right && at < (uint32_t)got; at++)
                arrival->right = bytes[at] == byte_of(arrival->number, at);
            napi_call_threadsafe_function(deliver, arrival, napi_tsfn_blocking);
        }
    }
    return NULL;
}

static void Deliver(napi_env env, napi_value callback, void *context, void *data) {
    struct arrival *arrival = data;
    napi_value nothing, arguments[3];
    (void)context;
    if (env) {
        napi_get_undefined(env, &nothing);
        napi_create_int32(env, arrival->lane, &arguments[0]);
        napi_create_uint32(env, arrival->number, &arguments[1]);
        napi_get_boolean(env, arrival->right, &arguments[2]);
        napi_call_function(env, nothing, callback, 3, arguments, NULL);
    }
    free(arrival);
}

static napi_value Events(napi_env env, napi_callback_info info) {
    napi_value callback, name;
    size_t count = 1;
    pthread_t thread;
    int i;
    napi_get_cb_info(env, info, &count, &callback, NULL, NULL);
    napi_create_string_utf8(env, "node-probes events", NAPI_AUTO_LENGTH, &name);
    if (queue >= 0 || (queue = kqueue()) < 0 ||
        napi_create_threadsafe_function(env, callback, NULL, name, 0, 1, NULL, NULL, NULL, Deliver, &deliver) != napi_ok) {
        napi_throw_error(env, NULL, "no kqueue");
        return NULL;
    }
    for (i = 0; i < LANES; i++) {
        struct kevent64_s add;
        if (pipe(pipes[i]) != 0) {
            napi_throw_error(env, NULL, "no pipe");
            return NULL;
        }
        EV_SET64(&add, (uint64_t)pipes[i][0], EVFILT_READ, EV_ADD, 0, 0, COOKIE + (uint64_t)i, 0, 0);
        if (kevent64(queue, &add, 1, NULL, 0, 0, NULL) != 0) {
            napi_throw_error(env, NULL, "kevent64 took no pipe");
            return NULL;
        }
    }
    if (pthread_create(&thread, NULL, wait_for_events, NULL) != 0) napi_throw_error(env, NULL, "no thread");
    else pthread_detach(thread);
    napi_create_int32(env, LANES, &name);
    return name;
}

static napi_value Send(napi_env env, napi_callback_info info) {
    napi_value given[3], result;
    uint32_t number = 0, length = 0, at;
    uint8_t bytes[MOST];
    size_t count = 3;
    int32_t lane = -1;
    int sent = 0;
    napi_get_cb_info(env, info, &count, given, NULL, NULL);
    if (count == 3) {
        napi_get_value_int32(env, given[0], &lane);
        napi_get_value_uint32(env, given[1], &number);
        napi_get_value_uint32(env, given[2], &length);
    }
    if (lane >= 0 && lane < LANES && length >= sizeof number && length <= MOST && queue >= 0) {
        memcpy(bytes, &number, sizeof number);
        for (at = sizeof number; at < length; at++) bytes[at] = byte_of(number, at);
        lengths[lane] = length;
        sent = write(pipes[lane][1], bytes, length) == (ssize_t)length;
    }
    napi_get_boolean(env, sent, &result);
    return result;
}

static napi_value Crash(napi_env env, napi_callback_info info) {
    (void)env, (void)info;
    crash_now();
    return NULL;
}

NAPI_MODULE_INIT() {
    static const napi_property_descriptor all[] = {
        {"events", NULL, Events, NULL, NULL, NULL, napi_enumerable, NULL},
        {"send", NULL, Send, NULL, NULL, NULL, napi_enumerable, NULL},
        {"crash", NULL, Crash, NULL, NULL, NULL, napi_enumerable, NULL},
    };
    napi_define_properties(env, exports, sizeof all / sizeof *all, all);
    return exports;
}
