/* spec: tests/getsegmentdata-test.sh -- getsegmentdata answers as modern libmacho's does, on the main executable's
   header (found as JavaScriptCore's lowestAccessibleAddress finds it) and on a dylib's: __PAGEZERO is NULL with its
   4 GB size, __TEXT is the slid header, __DATA is slid and holds the image's data, a segment name 16 characters long
   is compared over all 16, and a missing segment is NULL with the size left as it was. Built with
   RECAULK_TEST_NOPIE, the program is not a PIE and its __TEXT is the unslid 0x100000000. */
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <mach-o/loader.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

extern int getsegmentdata_lib_data;
int getsegmentdata_lib_fn(void);
int getsegmentdata_main_data = 11;

static int fail;
#define CHECK(c, ...) do { if (!(c)) { printf("FAIL: " __VA_ARGS__); putchar('\n'); fail = 1; } } while (0)

static intptr_t slide_of(const void *mh) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++)
        if (_dyld_get_image_header(i) == mh) return _dyld_get_image_vmaddr_slide(i);
    return -1;
}

/* platform: the 16-character segment test-bin/blob holds "getsegmentdata\n", written by -sectcreate */
static void sixteen(const char *who, const struct mach_header_64 *mh) {
    unsigned long size = 0;
    uint8_t *p = getsegmentdata(mh, "__SIXTEENCHARSEG", &size);
    CHECK(p && size >= 15 && !memcmp(p, "getsegmentdata\n", 15), "%s: __SIXTEENCHARSEG is %p/%#lx, not its section's data", who, (void *)p, size);
    unsigned long longer = 0;
    CHECK(getsegmentdata(mh, "__SIXTEENCHARSEGX", &longer) == p && longer == size,
          "%s: a name longer than 16 characters is not compared over its first 16, as strncmp(sizeof segname) does", who);
    unsigned long shorter = 0x5eed;
    CHECK(!getsegmentdata(mh, "__SIXTEENCHARSE", &shorter) && shorter == 0x5eed,
          "%s: a 15-character prefix of a 16-character segment name matches it", who);
}

/* spec: src/backfills/getsegmentdata.c -- a header whose load commands run past sizeofcmds: the target segment lies
   beyond it, so a walk bounded by sizeofcmds answers NULL and leaves the size as it was */
static void truncated(void) {
    static struct { struct mach_header_64 h; struct segment_command_64 text, beyond; } img;
    img.h.magic = MH_MAGIC_64;
    img.h.ncmds = 2;
    img.h.sizeofcmds = sizeof img.text;
    img.text.cmd = img.beyond.cmd = LC_SEGMENT_64;
    img.text.cmdsize = img.beyond.cmdsize = sizeof img.text;
    memcpy(img.text.segname, "__TEXT", 7);
    img.text.vmaddr = (uintptr_t)&img;
    img.text.vmsize = img.text.filesize = sizeof img;
    memcpy(img.beyond.segname, "__BEYOND", 9);
    img.beyond.vmaddr = (uintptr_t)&img + sizeof img.h;
    img.beyond.vmsize = 1;
    unsigned long size = 0x5eed;
    uint8_t *p = getsegmentdata(&img.h, "__BEYOND", &size);
    CHECK(p == NULL && size == 0x5eed, "a segment past sizeofcmds is %p/%#lx, not NULL with the size left as it was", (void *)p, size);
    /* platform: 10.9's libmacho 845 bases its answer on the first segment with fileoff 0 and sections; this __TEXT
       has none, so 10.9's own answers NULL here, the second of the two failures tests/getsegmentdata-test.sh
       requires of it */
    size = 0;
    p = getsegmentdata(&img.h, "__TEXT", &size);
    CHECK(p == (const uint8_t *)&img && size == sizeof img, "the truncated header's own __TEXT is %p/%#lx", (void *)p, size);
}

int main(void) {
#ifdef RECAULK_TEST_NOPIE
    /* platform: measured on 10.9.5 -- in a -no_pie program dlsym(RTLD_MAIN_ONLY, "_mh_execute_header") answers
       0xffffffff00000000, which faults when read, so this program takes its header as dyld lists it */
    const struct mach_header_64 *mh = (const struct mach_header_64 *)_dyld_get_image_header(0);
    CHECK(mh && mh->magic == MH_MAGIC_64 && !(mh->flags & MH_PIE), "_dyld_get_image_header(0) gave no non-PIE 64-bit header");
    if (!mh) return 1;
    intptr_t slide = slide_of(mh);
    CHECK(slide == 0 && (uintptr_t)mh == 0x100000000ul, "the non-PIE header is at %p, slide %#lx, not the unslid 0x100000000",
          (const void *)mh, (long)slide);
#else
    const struct mach_header_64 *mh = dlsym(RTLD_MAIN_ONLY, "_mh_execute_header");
    CHECK(mh && mh->magic == MH_MAGIC_64, "dlsym(RTLD_MAIN_ONLY, \"_mh_execute_header\") gave no 64-bit header");
    if (!mh) return 1;
    intptr_t slide = slide_of(mh);
    CHECK((mh->flags & MH_PIE) && slide > 0, "the program is not a slid PIE (flags %#x, slide %#lx), so __DATA's slide is not tested", mh->flags, (long)slide);
#endif

    /* platform: JavaScriptCore's WTF lowestAccessibleAddress trusts the size only when the answer is NULL */
    unsigned long size = 0;
    uint8_t *p = getsegmentdata(mh, "__PAGEZERO", &size);
    CHECK(p == NULL && size == 0x100000000ul, "__PAGEZERO is %p/%#lx, not NULL/0x100000000 (10.9 answers with __TEXT's)", (void *)p, size);

    size = 0;
    p = getsegmentdata(mh, "__TEXT", &size);
    CHECK(p == (const uint8_t *)mh && size > 0 && (uintptr_t)&main - (uintptr_t)p < size,
          "__TEXT is %p/%#lx, not the slid header %p holding main", (void *)p, size, (const void *)mh);

    size = 0;
    p = getsegmentdata(mh, "__DATA", &size);
    CHECK(p && (uintptr_t)&getsegmentdata_main_data - (uintptr_t)p < size,
          "__DATA is %p/%#lx, which does not hold the program's data at %p (slide %#lx)", (void *)p, size,
          (void *)&getsegmentdata_main_data, (long)slide);

    size = 0x5eed;
    p = getsegmentdata(mh, "__NOSUCH", &size);
    CHECK(p == NULL && size == 0x5eed, "a missing segment is %p/%#lx, not NULL with the size left as it was", (void *)p, size);
    sixteen("main", mh);

    Dl_info info;
    CHECK(dladdr((const void *)&getsegmentdata_lib_fn, &info) && info.dli_fbase, "dladdr found no dylib for getsegmentdata_lib_fn");
    const struct mach_header_64 *lib = info.dli_fbase;
    CHECK(lib != mh && lib->filetype == MH_DYLIB, "getsegmentdata_lib_fn is not in a dylib");
    size = 0;
    p = getsegmentdata(lib, "__TEXT", &size);
    CHECK(p == (const uint8_t *)lib && (uintptr_t)&getsegmentdata_lib_fn - (uintptr_t)p < size,
          "the dylib's __TEXT is %p/%#lx, not its header %p holding its code", (void *)p, size, (const void *)lib);
    size = 0;
    p = getsegmentdata(lib, "__DATA", &size);
    CHECK(p && (uintptr_t)&getsegmentdata_lib_data - (uintptr_t)p < size,
          "the dylib's __DATA is %p/%#lx, which does not hold its data at %p", (void *)p, size, (void *)&getsegmentdata_lib_data);
    size = 0x5eed;
    p = getsegmentdata(lib, "__PAGEZERO", &size);
    CHECK(p == NULL && size == 0x5eed, "the dylib, which has no __PAGEZERO, gives %p/%#lx for it", (void *)p, size);
    sixteen("dylib", lib);
    truncated();

    if (!fail) puts("ok: getsegmentdata answers as modern libmacho's does");
    return fail;
}
