/* spec: tests/os-log-handles-test.sh -- Recaulk's <os/log.h> agrees with the os_log back-fills and the real API:
 * os_log_create gives a non-NULL handle that is not OS_LOG_DISABLED, os_log_type_enabled says no type is enabled,
 * and OS_LOG_DEFAULT is non-NULL while OS_LOG_DISABLED is NULL. */
#include <os/log.h>
#include <stdio.h>

static int failures;
#define CHECK(cond) do { if (!(cond)) { printf("FAIL line %d: %s\n", __LINE__, #cond); failures++; } } while (0)

int main(void) {
    os_log_t log = os_log_create("a", "b");
    CHECK(log != NULL);
    CHECK(log != OS_LOG_DISABLED);
    CHECK(OS_LOG_DISABLED == NULL);
    CHECK(OS_LOG_DEFAULT != NULL);
    CHECK(!os_log_type_enabled(log, OS_LOG_TYPE_DEBUG));
    CHECK(!os_log_type_enabled(OS_LOG_DEFAULT, OS_LOG_TYPE_FAULT));
    /* the logging macros stay no-ops that type-check their handle */
    os_log(log, "unused %d", 1);
    os_log_error(OS_LOG_DEFAULT, "unused");
    os_log_with_type(log, OS_LOG_TYPE_INFO, "unused");
    if (!failures) puts("ok os_log handles");
    return failures != 0;
}
