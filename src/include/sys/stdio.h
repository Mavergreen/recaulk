#include <sys/_recaulk_macports_stdio.h>
#ifndef RECAULK_SYS_STDIO_H
#define RECAULK_SYS_STDIO_H
#ifndef __ASSEMBLER__
#include <sys/cdefs.h>
/* spec: the 11.3 SDK's sys/stdio.h declares renamex_np, renameatx_np and the RENAME_ flags under exactly this condition (inside __DARWIN_C_LEVEL >= 200809L, which it implies). */
#if __DARWIN_C_LEVEL >= __DARWIN_C_FULL
#ifndef RENAME_SECLUDE
#define RENAME_SECLUDE 0x00000001
#endif
#ifndef RENAME_SWAP
#define RENAME_SWAP 0x00000002
#endif
#ifndef RENAME_EXCL
#define RENAME_EXCL 0x00000004
#endif
__BEGIN_DECLS
int renamex_np(const char *, const char *, unsigned int);
int renameatx_np(int, const char *, int, const char *, unsigned int);
__END_DECLS
#endif
#endif
#endif
