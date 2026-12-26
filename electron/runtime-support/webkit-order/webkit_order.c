#include "webkit_order.h"

#include <string.h>

static int is_digit(char c) { return c >= '0' && c <= '9'; }

static size_t digits(const char *s) {
    size_t n = 0;
    while (is_digit(s[n])) n++;
    return n;
}

static int is_version(const char *v) {
    if (!v || v[0] != '9' || digits(v) != 4) return 0;
    v += 4;
    if (*v != '.') return 0;
    while (*v == '.') {
        size_t n = digits(++v);
        if (n == 0 || (n > 1 && v[0] == '0')) return 0;
        v += n;
    }
    return *v == '\0';
}

enum recaulk_webkit_order recaulk_webkit_order(const char *version, const char *floor) {
    if (!is_version(version) || !is_version(floor)) return RECAULK_WEBKIT_UNKNOWN;
    for (;;) {
        size_t a = digits(version), b = digits(floor);
        /* with no leading zeros, the longer number is the larger, so no component can overflow */
        int d = a != b ? (a < b ? -1 : 1) : memcmp(version, floor, a);
        if (d) return d < 0 ? RECAULK_WEBKIT_OLDER : RECAULK_WEBKIT_NEWER;
        version += a;
        floor += b;
        if (!*version || !*floor)
            return *version ? RECAULK_WEBKIT_NEWER : *floor ? RECAULK_WEBKIT_OLDER : RECAULK_WEBKIT_SAME;
        version++;
        floor++;
    }
}
