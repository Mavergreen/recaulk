/* A Recaulk copy built as a bundle linking librecaulk.a: it exports its own __ulock_wait and __ulock_wake
 * as ul_wait and ul_wake, so the host can wait in one copy and wake in another. */
#include <stdint.h>

#define UL_COMPARE_AND_WAIT 1

int __ulock_wait(uint32_t op, void *addr, uint64_t value, uint32_t timeout_us);
int __ulock_wake(uint32_t op, void *addr, uint64_t wake_value);

__attribute__((visibility("default"))) int ul_wait(void *addr, uint64_t value, uint32_t timeout_us) {
    return __ulock_wait(UL_COMPARE_AND_WAIT, addr, value, timeout_us);
}

__attribute__((visibility("default"))) int ul_wake(void *addr) {
    return __ulock_wake(UL_COMPARE_AND_WAIT, addr, 0);
}
