#include_next <zlib.h>
#ifndef RECAULK_ZLIB_H
#define RECAULK_ZLIB_H
/* spec: README.md "Declarations" -- the SDK's zlib.h includes "zconf.h" from its own directory, which never reaches
   Recaulk's <zconf.h>; this does, so a program that includes only <zlib.h> gets zlib 1.2.7's z_const and z_crc_t. */
#include <zconf.h>
#endif
