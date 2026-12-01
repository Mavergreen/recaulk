/* spec: docs/EVFILT_USER.md -- initial EVFILT_USER NOTE_TRIGGER is saved in kn_sfflags by
   kevent_register, then the input fflags is cleared before kn_kevent is copied. 13F1911's unnamed
   filt_userattach reads kn_fflags instead, always zero on attachment. Read the saved field, as current
   XNU does. No delivery, locking, flags, data, receipts or lifecycle code changes. */
#include "kfix.h"

/* platform: 10.9.5 13F1911 (xnu-2422.115.15), UUID KF_UUID_13F1911. The attach function is absent from
   the symbol table. _kevent_register+0x62 loads sysfilt_ops at 0xffffff8000864f80; entry 9 (EVFILT_USER)
   points to user_filtops at 0xffffff80008488b0, whose f_attach is 0xffffff80005c8a20. This is
   _kevent_register+0x2010. Guard the entire 32-byte function, not only the displacement. */
static const uint8_t ua_expect[32] = {
 0x55, 0x48, 0x89, 0xe5,                         /* push rbp; mov rbp, rsp */
 0x48, 0xc7, 0x87, 0x80, 0, 0, 0, 0, 0, 0, 0, /* kn_hook (+0x80) = NULL */
 0x0f, 0xb6, 0x47, 0x5f,                       /* movzx eax, byte [rdi+0x5f]: kn_fflags >> 24 */
 0x83, 0xe0, 0x01,                             /* NOTE_TRIGGER's high-byte bit */
 0x89, 0x87, 0x88, 0, 0, 0,                   /* kn_hookid (+0x88) = that bit */
 0x31, 0xc0, 0x5d, 0xc3,                       /* return 0 */
};
static const uint8_t ua_replace[32] = {
 0x55, 0x48, 0x89, 0xe5,
 0x48, 0xc7, 0x87, 0x80, 0, 0, 0, 0, 0, 0, 0,
 0x0f, 0xb6, 0x47, 0x4f,                       /* kn_sfflags (+0x4c) >> 24 */
 0x83, 0xe0, 0x01,
 0x89, 0x87, 0x88, 0, 0, 0,
 0x31, 0xc0, 0x5d, 0xc3,
};
const struct kf_patch kf_user_attach_trigger = {
 "user_attach_trigger", KF_UUID_13F1911, "_kevent_register", 0x2010,
 ua_expect, ua_replace, sizeof ua_expect, 0,
};
