/* spec: electron/runtime-support/webkit-order/check-data.py -- prints, for each "A<tab>B" line it reads, what
         recaulk_webkit_order says of A against B */
#include "webkit_order.h"

#include <stdio.h>
#include <string.h>

int main(void) {
    static char line[4096];
    while (fgets(line, sizeof line, stdin)) {
        char *tab = strchr(line, '\t'), *end = strchr(line, '\n');
        const char *said = NULL;
        if (!tab || !end) return 2;
        *tab = *end = '\0';
        switch (recaulk_webkit_order(line, tab + 1)) {
        case RECAULK_WEBKIT_UNKNOWN: said = "unknown"; break;
        case RECAULK_WEBKIT_OLDER: said = "older"; break;
        case RECAULK_WEBKIT_SAME: said = "same"; break;
        case RECAULK_WEBKIT_NEWER: said = "newer"; break;
        }
        if (!said) return 3;
        puts(said);
    }
    return 0;
}
