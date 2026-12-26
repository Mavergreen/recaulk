#include "EHNames.h"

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

static uint32_t next(const unsigned char **at) {
    const unsigned char *p = *at;
    int more = *p >= 0xf0 ? 3 : *p >= 0xe0 ? 2 : *p >= 0xc0;
    uint32_t c = more ? *p & (0x3fu >> more) : *p;
    for (int i = 1; i <= more; i++) c = c << 6 | (p[i] & 0x3f);
    *at = p + more + 1;
    return c;
}

size_t EHNameFold(const char *text, size_t length, uint16_t *out) {
    const unsigned char *at = (const unsigned char *)text, *end = at + length;
    uint16_t *to = out;
    size_t run = 0;
    while (at < end) {
        uint32_t c = next(&at);
        if (c > 0xffff) {
            // platform: 10.9.5's kernel goes on without ending the run of combining characters
            c -= 0x10000;
            *to++ = (uint16_t)(0xd800 + (c >> 10));
            *to++ = (uint16_t)(0xdc00 + (c & 0x3ff));
            continue;
        }
        const EHNameParts *parts = find(EHNameDecomposed, EHNameDecomposedCount, sizeof *EHNameDecomposed, (uint16_t)c);
        if (c < 0xfffe && !parts && !(c >= 0xac00 && c < 0xd7a4) && isCombining(c)) { run++; *to++ = (uint16_t)c; continue; }
        sort(to, run);
        run = 0;
        if (c >= 0xfffe) for (const char *s = c == 0xfffe ? "%EF%BF%BE" : "%EF%BF%BF"; *s; s++) *to++ = (uint16_t)*s;
        else if (parts) {
            for (int i = 0; i < 4 && parts->to[i]; i++, run++) *to++ = parts->to[i];
            run--;
        } else if (c >= 0xac00 && c < 0xd7a4) {
            uint32_t n = c - 0xac00;
            *to++ = (uint16_t)(0x1100 + n / 588);
            *to++ = (uint16_t)(0x1161 + n % 588 / 28);
            if (n % 28) *to++ = (uint16_t)(0x11a7 + n % 28);
            run = n % 28 ? 2 : 1;
        } else *to++ = (uint16_t)c;
    }
    sort(to, run);
    uint16_t *kept = out;
    for (const uint16_t *u = out; u < to; u++) {
        const EHNameUnit *f = find(EHNameFolds, EHNameFoldCount, sizeof *EHNameFolds, *u);
        if (!f) *kept++ = *u;
        else if (f->to) *kept++ = f->to;
    }
    return (size_t)(kept - out);
}
