/* spec: electron/runtime-support/webkit-order/webkit_order.h -- cases written by hand, so a mistake shared by
         electron/content/webkit-order.json and the function still fails here */
#include "webkit_order.h"

#include <stdio.h>

static int failed;

static void expect(const char *a, const char *b, enum recaulk_webkit_order want) {
    enum recaulk_webkit_order got = recaulk_webkit_order(a, b);
    if (got == want) return;
    printf("FAIL: '%s' against '%s' is %d, want %d\n", a ? a : "(null)", b ? b : "(null)", (int)got, (int)want);
    failed = 1;
}

static void ascending(const char *lower, const char *higher) {
    expect(lower, higher, RECAULK_WEBKIT_OLDER);
    expect(higher, lower, RECAULK_WEBKIT_NEWER);
    expect(lower, lower, RECAULK_WEBKIT_SAME);
    expect(higher, higher, RECAULK_WEBKIT_SAME);
}

static void unknown(const char *v) {
    expect(v, "9625.2.8.11.9.1", RECAULK_WEBKIT_UNKNOWN);
    expect("9625.2.8.11.9.1", v, RECAULK_WEBKIT_UNKNOWN);
    expect(v, v, RECAULK_WEBKIT_UNKNOWN);
}

int main(void) {
    static const char *const bad[] = {
        "", ".", "9625", "9625.", ".9625.2", "9625..2", "9625.2.", "9625.2.8.11.9.1+", "9625.2.8 ", " 9625.2.8",
        "9625.2.8\n", "9625.02", "9625.00", "9625.2.8a", "9625.-2", "9625.+2", "v9625.2", "615.1.1", "615.1.1+",
        "625.2.8", "8536.30.1", "10600.1.25", "19625.2.8", "962.2.8", "96250.2.8", "09625.2.8", "unknown"
    };
    unsigned i;

    ascending("9537.78.2", "9601.7.8");
    ascending("9601.7.8", "9625.2.8.11.9");
    ascending("9537.78.2", "9625.2.8.11.9.1");
    ascending("9625.2.8.11.9", "9625.2.8.11.9.1");
    ascending("9625.2.8.11.9.1", "9625.2.8.11.9.3");
    /* a string comparison gets each of these wrong */
    ascending("9625.2.8.11.9.3", "9625.2.8.11.9.10");
    ascending("9625.2.8.11.9.3", "9625.2.8.11.10");
    ascending("9625.2.8", "9625.2.10");
    ascending("9625.9", "9625.10.1");
    ascending("9625.0", "9625.0.0");
    ascending("9625.0.9", "9625.1");
    /* no component is too long: these differ past 64 bits */
    ascending("9625.18446744073709551615", "9625.18446744073709551616");
    ascending("9625.4294967295", "9625.4294967296");

    for (i = 0; i < sizeof bad / sizeof *bad; i++) unknown(bad[i]);
    unknown(NULL);

    /* a floor check written as >= SAME refuses the unknown */
    if (recaulk_webkit_order("junk", "9625.2.8.11.9.1") >= RECAULK_WEBKIT_SAME) {
        printf("FAIL: an unknown version passes a floor check\n");
        failed = 1;
    }
    if (failed) return 1;
    printf("webkit-order unit OK\n");
    return 0;
}
