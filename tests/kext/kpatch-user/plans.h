/* spec: tests/kpatch-runtime-test.sh -- the first two of the plans kpatch-user applies: fixes the 13F1911 kernel can take and give back at
   any moment, each complete in itself. user.c compiles them in, and tests/c/kpatch_insn.c checks their instructions.
   From Ringbuoy's src/kfix/user_attach_trigger.c and kqueue_scan_restart.c; the second is Wowfunhappy's with krackers' help,
   https://gist.github.com/Wowfunhappy/8212f5bea4c601ac9a6297789f232321, which Wowfunhappy declared CC-0. */
#define UUID_13F1911 0x89, 0x26, 0xe5, 0x12, 0x67, 0x14, 0x34, 0xfc, 0xb2, 0x7c, 0x6a, 0xe9, 0x0e, 0xb5, 0x1d, 0x5e

/* platform: 13F1911 -- EVFILT_USER's attach function, _kevent_register+0x2010, whole: it reads NOTE_TRIGGER from kn_fflags
   (+0x5f), always 0 there, instead of kn_sfflags (+0x4f) */
#define ATTACH_FROM_KEVENT_REGISTER 0x2010
#define ATTACH_OLD 0x55, 0x48, 0x89, 0xe5, 0x48, 0xc7, 0x87, 0x80, 0, 0, 0, 0, 0, 0, 0, 0x0f, 0xb6, 0x47, 0x5f, 0x83, 0xe0, \
	0x01, 0x89, 0x87, 0x88, 0, 0, 0, 0x31, 0xc0, 0x5d, 0xc3
#define ATTACH_OFF 18
#define ATTACH_NEW 0x4f

/* platform: 13F1911 -- kqueue_scan_continue's panic, _kqueue_scan+0x8dc: its arguments and call _panic, which becomes
   call _printf; then xor r12d, r12d, which becomes mov r12b, 9 (EBADF). Only a kevent wait ended by THREAD_RESTART gets
   here, so on a sound Mac nothing runs these bytes */
#define CALL_FROM_KQUEUE_SCAN 0x8dc
#define CALL_OLD 0x48, 0x8d, 0x3d, 0xbb, 0xf3, 0x19, 0, 0x48, 0x8d, 0x35, 0x11, 0xf4, 0x19, 0, 0x44, 0x89, 0xfa, 0x30, 0xc0, \
	0xe8, 0xbc, 0xb5, 0xc5, 0xff
#define CALL_OFF 20
#define CALL_NEW 0xbc, 0x86, 0xc6, 0xff
#define RESULT_FROM_KQUEUE_SCAN 0x8f4
#define RESULT_OLD 0x45, 0x31, 0xe4, 0x49, 0x8b, 0xb5
#define RESULT_OFF 0
#define RESULT_NEW 0x41, 0xb4, 0x09

/* platform: 13F1911 -- _socketpair's first call of _socreate, at +0x44, which every socketpair(2) makes, holding nothing: from
   the lea before it to the mov %eax, %ebx after. user.c fills in the call's displacement */
#define PAIR_FROM_SOCKETPAIR 0x40
#define PAIR_OLD 0x48, 0x8d, 0x75, 0xb8, 0xe8, 0, 0, 0, 0, 0x89, 0xc3
#define PAIR_OFF 5
/* platform: 13F1911 -- _execsw is { function, name } for each kind of program; a script's exec tries [1], fat binaries, then
   [2], interpreter scripts */
#define EXECSW_FAT 16
#define EXECSW_SCRIPT 32
