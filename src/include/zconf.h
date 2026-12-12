#include_next <zconf.h>
#ifndef RECAULK_ZCONF_H
#define RECAULK_ZCONF_H
/* spec: README.md "Declarations" -- zlib 1.2.5.1's zconf.h added z_const, and 1.2.7's added z_crc_t; the 10.9
   SDK's zlib is 1.2.5 and has neither. Every zconf.h that defines z_const defines it unconditionally, so a z_const
   left undefined here means the 1.2.5 zconf.h, and only then are both supplied, as zlib 1.2.7 defines them. */
#ifndef z_const
#  ifdef ZLIB_CONST
#    define z_const const
#  else
#    define z_const
#  endif
typedef unsigned long z_crc_t;
#endif
#endif
