// platform: macOS-only -- Security
// spec: keychain.h -- quiet() turns Keychain interaction off and says whether it did; make(service) and read(service) refuse to
//       run before it has
#include <node_api.h>
#include "keychain.h"

static int quieted;

static napi_value text(napi_env env, const char *s) {
    napi_value value = NULL;
    napi_create_string_utf8(env, s, NAPI_AUTO_LENGTH, &value);
    return value;
}

static napi_value Quiet(napi_env env, napi_callback_info info) {
    napi_value value = NULL;
    (void)info;
    quieted = keychain_quiet();
    napi_get_boolean(env, quieted, &value);
    return value;
}

static napi_value with(napi_env env, napi_callback_info info, void (*act)(const char *, char[32])) {
    char service[256], answer[32] = "";
    napi_value given;
    size_t count = 1;
    if (!quieted) return text(env, "interaction is on");
    if (napi_get_cb_info(env, info, &count, &given, NULL, NULL) != napi_ok || count != 1 ||
        napi_get_value_string_utf8(env, given, service, sizeof service, NULL) != napi_ok)
        return text(env, "no service");
    act(service, answer);
    return text(env, answer);
}
static napi_value Make(napi_env env, napi_callback_info info) { return with(env, info, keychain_make); }
static napi_value Read(napi_env env, napi_callback_info info) { return with(env, info, keychain_read); }

NAPI_MODULE_INIT() {
    static const napi_property_descriptor all[] = {
        {"quiet", NULL, Quiet, NULL, NULL, NULL, napi_enumerable, NULL},
        {"make", NULL, Make, NULL, NULL, NULL, napi_enumerable, NULL},
        {"read", NULL, Read, NULL, NULL, NULL, napi_enumerable, NULL},
    };
    napi_define_properties(env, exports, sizeof all / sizeof *all, all);
    return exports;
}
