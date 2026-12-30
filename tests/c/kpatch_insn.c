/* spec: tests/kpatch-insn-test.sh -- each site's bytes before and after its write, laid out as code for a disassembler. Never
   run. The last two are what a restorable plan must not hold. */
#include <stdint.h>
#include "../kext/kpatch-user/plans.h"

#pragma clang diagnostic ignored "-Winitializer-overrides"
#define PAIR(name, old, off, ...) \
	__attribute__((used, section("__TEXT,__text"), aligned(1))) const uint8_t old_##name[] = { old }; \
	__attribute__((used, section("__TEXT,__text"), aligned(1))) const uint8_t new_##name[] = { old, [off] = __VA_ARGS__ }
#define _ ,
PAIR(attach, ATTACH_OLD, ATTACH_OFF, ATTACH_NEW);
PAIR(call, CALL_OLD, CALL_OFF, CALL_NEW);
PAIR(result, RESULT_OLD, RESULT_OFF, RESULT_NEW);
/* mov rdx, [rbx+0x2f0] (7 bytes) becomes call +0, then a 2-byte NOP: a thread in that call returns to +5 */
PAIR(bad_reverse, 0x48 _ 0x8b _ 0x93 _ 0xf0 _ 0x02 _ 0 _ 0 _ 0xc3, 0, 0xe8, 0, 0, 0, 0, 0x66, 0x90);
/* push rbp; mov rbp, rsp; ret become one instruction, mov eax, imm32: two old starts are gone */
PAIR(bad_forward, 0x55 _ 0x48 _ 0x89 _ 0xe5 _ 0xc3 _ 0xc3, 0, 0xb8, 0, 0, 0, 0);
