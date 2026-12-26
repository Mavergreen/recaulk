#include "EHNames.h"

#include <stdlib.h>
#include <string.h>

// The first member of an item is its unit.
static const void *find(const void *table, size_t count, size_t size, uint16_t unit) {
    const char *at = table;
    for (size_t low = 0, high = count; low < high;) {
        size_t middle = (low + high) / 2;
        uint16_t u = *(const uint16_t *)(const void *)(at + middle * size);
        if (u == unit) return at + middle * size;
        if (u < unit) low = middle + 1;
        else high = middle;
    }
    return NULL;
}

static unsigned classOf(uint16_t unit) {
    const EHNameUnit *u = find(EHNameClasses, EHNameClassCount, sizeof *EHNameClasses, unit);
    return u ? u->to : 0;
}

static int isCombining(uint32_t c) {
    size_t low = 0, high = EHNameCombiningCount;
    while (low < high) {
        size_t middle = (low + high) / 2;
        if (EHNameCombining[middle].to < c) low = middle + 1;
        else high = middle;
    }
    return low < EHNameCombiningCount && EHNameCombining[low].unit <= c;
}

// spec: hfsnames.py _sort -- the last COUNT of the units before END
static void sort(uint16_t *end, size_t count) {
    uint16_t *first = end - count;
    for (int changed = count > 1; changed;) {
        changed = 0;
        for (uint16_t *u = first; u + 1 < end; u++) {
            unsigned a = classOf(u[0]), b = classOf(u[1]);
            if (a <= b || !b) continue;
            uint16_t was = u[0];
            u[0] = u[1];
            u[1] = was;
            changed = 1;
        }
    }
}

// A byte that is no part of a character is a lone surrogate, which no character is.
static uint32_t next(const unsigned char **at, const unsigned char *end) {
    static const uint32_t least[] = {0, 0x80, 0x800, 0x10000};
    const unsigned char *p = *at;
    int more = *p >= 0xf0 ? 3 : *p >= 0xe0 ? 2 : *p >= 0xc0, i = 1;
    uint32_t c = more ? *p & (0x3fu >> more) : *p;
    while (i <= more && p + i < end && (p[i] & 0xc0) == 0x80) c = c << 6 | (p[i++] & 0x3f);
    if (i <= more || c < least[more] || (!more && c >= 0x80) || c > 0x10ffff || (c >= 0xd800 && c < 0xe000)) {
        *at = p + 1;
        return 0xdc00 | *p;
    }
    *at = p + more + 1;
    return c;
}

// spec: hfsnames.py, stored -- the units that a disk has for TEXT. With NFC, it also takes apart what a disk leaves whole, and
//       puts every run of marks in order, so that a name and what the disk makes of it give the same
static size_t stored(const char *text, size_t length, int nfc, uint16_t *out) {
    const unsigned char *at = (const unsigned char *)text, *end = at + length;
    uint16_t *to = out;
    size_t run = 0;
    while (at < end) {
        uint32_t c = next(&at, end);
        if (c > 0xffff) {
            // platform: 10.9.5's kernel goes on without ending the run of combining characters, and so leaves it unsorted
            if (nfc) { sort(to, run); run = 0; }
            c -= 0x10000;
            *to++ = (uint16_t)(0xd800 + (c >> 10));
            *to++ = (uint16_t)(0xdc00 + (c & 0x3ff));
            continue;
        }
        const EHNameParts *parts = find(EHNameDecomposed, EHNameDecomposedCount, sizeof *EHNameDecomposed, (uint16_t)c);
        if (nfc && !parts) parts = find(EHNameLeftWhole, EHNameLeftWholeCount, sizeof *EHNameLeftWhole, (uint16_t)c);
        if (c < 0xfffe && !parts && !(c >= 0xac00 && c < 0xd7a4) && isCombining(c)) { run++; *to++ = (uint16_t)c; continue; }
        // platform: the kernel starts another run at a mark that comes apart, as U+0344, though its parts are marks too
        int joins = nfc && parts && isCombining(parts->to[0]);
        if (!joins) { sort(to, run); run = 0; }
        if (c >= 0xfffe) for (const char *s = c == 0xfffe ? "%EF%BF%BE" : "%EF%BF%BF"; *s; s++) *to++ = (uint16_t)*s;
        else if (parts) {
            for (int i = 0; i < 4 && parts->to[i]; i++, run++) *to++ = parts->to[i];
            if (!joins) run--;
        } else if (c >= 0xac00 && c < 0xd7a4) {
            uint32_t n = c - 0xac00;
            *to++ = (uint16_t)(0x1100 + n / 588);
            *to++ = (uint16_t)(0x1161 + n % 588 / 28);
            if (n % 28) *to++ = (uint16_t)(0x11a7 + n % 28);
            run = n % 28 ? 2 : 1;
        } else *to++ = (uint16_t)c;
    }
    sort(to, run);
    return (size_t)(to - out);
}

size_t EHNameFold(const char *text, size_t length, uint16_t *out) {
    const uint16_t *end = out + stored(text, length, 0, out);
    uint16_t *kept = out;
    for (const uint16_t *u = out; u < end; u++) {
        const EHNameUnit *f = find(EHNameFolds, EHNameFoldCount, sizeof *EHNameFolds, *u);
        if (!f) *kept++ = *u;
        else if (f->to) *kept++ = f->to;
    }
    return (size_t)(kept - out);
}

size_t EHNameKey(const char *text, size_t length, uint16_t *out) { return stored(text, length, 1, out); }

int EHNameSame(const char *a, const char *b) {
    if (!a || !b) return 0;
    if (!strcmp(a, b)) return 1;
    size_t m = strlen(a), n = strlen(b);
    uint16_t *units = malloc(3 * (m + n) * sizeof *units);
    if (!units) return 0;
    size_t length = EHNameKey(a, m, units);
    int same = EHNameKey(b, n, units + 3 * m) == length && !memcmp(units, units + 3 * m, length * sizeof *units);
    free(units);
    return same;
}
