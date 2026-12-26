// spec: electron/runtime/content/*.h -- the C reader and acceptance, one JSON request a line on standard input and one
//       JSON answer a line on standard output, for test_accept_c.py to compare with the Python reference
#define _DEFAULT_SOURCE        // getline, under -std=c11 on Linux
#include "EHJSON.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>

static void say(const char *key, const char *text) {
    printf("\"%s\":\"", key);
    for (const unsigned char *p = (const unsigned char *)text; *p; p++) {
        if (*p < 0x20 || *p == '"' || *p == '\\') printf("\\u%04x", *p);
        else putchar(*p);
    }
    printf("\"");
}

static void answer(int ok, const char *why) {
    printf("{\"ok\":%s,", ok ? "true" : "false");
    say("why", why);
    printf("}\n");
}

static int digit(char c) { return c >= 'a' ? c - 'a' + 10 : c - '0'; }

// The bytes go in a block of exactly their size, so a sanitizer or a guard page sees a read past them.
static char *block(const char *hex, size_t *length) {
    size_t n = hex ? strlen(hex) / 2 : 0;
    char *out = malloc(n);
    if (n && !out) exit(3);
    for (size_t i = 0; i < n; i++) out[i] = (char)(digit(hex[2 * i]) * 16 + digit(hex[2 * i + 1]));
    *length = n;
    return out;
}

static void json(const EHJSON *request) {
    char why[200] = "unset";
    size_t length = 0;
    char *bytes = block(EHJSONString(EHJSONMember(request, "hex")), &length);
    EHJSON *value = EHJSONParse(bytes, length, EHJSONIs(EHJSONMember(request, "canonical"), 1), why, sizeof why);
    free(bytes);
    if (!value) { answer(0, why); return; }
    char *text = EHJSONText(value);
    printf("{\"ok\":true,");
    say("text", text);
    printf("}\n");
    free(text);
    EHJSONFree(value);
}

int main(void) {
    char *line = NULL, why[200];
    size_t room = 0;
    ssize_t got;
    while ((got = getline(&line, &room, stdin)) > 0) {
        EHJSON *request = EHJSONParse(line, (size_t)got, 0, why, sizeof why);
        const char *op = EHJSONString(EHJSONMember(request, "op"));
        if (!op) { answer(0, why); fprintf(stderr, "accept_cli: a request it cannot read: %s\n", why); return 3; }
        if (!strcmp(op, "json")) json(request);
        else { fprintf(stderr, "accept_cli: no operation %s\n", op); return 3; }
        fflush(stdout);
        EHJSONFree(request);
    }
    free(line);
    return 0;
}
