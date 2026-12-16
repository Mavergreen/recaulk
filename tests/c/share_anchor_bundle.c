/* A Recaulk copy with two test-only shared blocks, built as a bundle linking librecaulk.a (or, with
 * RECAULK_SHARE_TEST_MAIN, as a program with one copy). Its ids are far above any block Recaulk ships,
 * so the test never stands in for ulock's or posix_spawn chdir's. RECAULK_SHARE_TEST_V gives the
 * first block's version (default 1), for a copy that carries the same id at another version; RECAULK_SHARE_TEST_WIDE
 * makes the first block larger, for a copy that carries the same id and version at another size; RECAULK_SHARE_TEST_FOREIGN
 * puts a record of a later ABI ahead of the first block's ABI 1 record in the section. */
#include <stdint.h>
#include <stdio.h>
#include "share.h"

#ifndef RECAULK_SHARE_TEST_V
#define RECAULK_SHARE_TEST_V 1
#endif
#define TEST_ID 0x7e570001u

#ifdef RECAULK_SHARE_TEST_WIDE
struct share_test_block { int value; int wider; };
#else
struct share_test_block { int value; };
#endif

#ifdef RECAULK_SHARE_TEST_FOREIGN
/* One object in the section, so the linker cannot reorder its parts: a record of ABI 2, longer than an ABI 1 record,
 * that a v1 reader must step over by its record_size, and then this copy's ABI 1 record of the first block. */
static struct share_test_block test_block = { .value = 0 };
static struct {
    uint32_t magic, abi, record_size, later[9];
    struct __recaulk_share_record v1;
} foreign_then_v1 __attribute__((used, section("__DATA,__recaulk_share"), aligned(8))) = {
    RECAULK_SHARE_MAGIC, 2, 48, { 0xffffffffu, 0xffffffffu, 0xffffffffu, 0xffffffffu, 0xffffffffu, 0xffffffffu,
                                  0xffffffffu, 0xffffffffu, 0xffffffffu },
    { RECAULK_SHARE_MAGIC, RECAULK_SHARE_ABI, sizeof(struct __recaulk_share_record), TEST_ID, RECAULK_SHARE_TEST_V, 0,
      sizeof test_block, &test_block } };
static struct share_test_block *test_block_shared(void) {
    return __recaulk_share_block(TEST_ID, RECAULK_SHARE_TEST_V, sizeof test_block, &test_block);
}
#else
RECAULK_SHARE_DEFINE(TEST_ID, RECAULK_SHARE_TEST_V, struct share_test_block, test_block) = { .value = 0 };
#endif
RECAULK_SHARE_DEFINE(TEST_ID + 1, 1, struct share_test_block, test_block2) = { .value = 0 };

/* probe_block(0, k): this copy's own block k (1 or 2). probe_block(TEST_ID or TEST_ID + 1, version):
 * the block this copy uses, through the cached accessor at the version the copy carries, and through
 * __recaulk_share_block itself at any other. */
__attribute__((visibility("default"))) void *probe_block(int id, int ver) {
    if (id == 0) return ver == 2 ? (void *)&test_block2 : (void *)&test_block;
    if ((uint32_t)id == TEST_ID && ver == RECAULK_SHARE_TEST_V) return test_block_shared();
    if ((uint32_t)id == TEST_ID + 1 && ver == 1) return test_block2_shared();
    if ((uint32_t)id == TEST_ID + 1) return __recaulk_share_block((uint32_t)id, (uint32_t)ver, sizeof test_block2, &test_block2);
    return __recaulk_share_block((uint32_t)id, (uint32_t)ver, sizeof test_block, &test_block);
}

#ifdef RECAULK_SHARE_TEST_RACE
/* The race copy links its own share.c, built with RECAULK_SHARE_TEST_HOOK=share_test_hook, which the lookup calls
 * at each step (share.c's SHARE_STEP_READ 0, DLADDR 1, PIN 2): the host does there what another thread could, or
 * fails the step. */
static int (*hook)(int, const void *);
__attribute__((visibility("default"))) void share_test_set_hook(int (*f)(int, const void *)) { hook = f; }
int share_test_hook(int step, const void *image);
int share_test_hook(int step, const void *image) { return hook ? hook(step, image) : 0; }
#endif

#ifdef RECAULK_SHARE_TEST_MAIN
int main(void) {
    int failures = 0;
    if (probe_block((int)TEST_ID, RECAULK_SHARE_TEST_V) != probe_block(0, 1)) { puts("FAIL: one copy did not get its own block"); failures++; }
    if (probe_block((int)TEST_ID + 1, 1) != probe_block(0, 2)) { puts("FAIL: one copy did not get its own second block"); failures++; }
    if (probe_block((int)TEST_ID, RECAULK_SHARE_TEST_V + 1) != probe_block(0, 1)) { puts("FAIL: a version no image carries did not give the copy's own block"); failures++; }
    if (!failures) puts("ok single_copy: the program's one copy uses its own blocks");
    return failures != 0;
}
#endif
