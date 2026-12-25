/* platform: the 10.12 SDK and later have their own sysdir.h; the 10.9 SDK has none. */
#if __has_include_next(<sysdir.h>)
#include_next <sysdir.h>
#else

#ifndef RECAULK_SYSDIR_H
#define RECAULK_SYSDIR_H

#include <sys/cdefs.h>

/* spec: README.md "System directories" -- the 11.3 SDK's sysdir.h: its names, values and types, with
   os/base.h's OS_ENUM and OS_OPTIONS (which the 10.9 SDK lacks) spelled out under their own condition */
/* platform: os/base.h (11.3 SDK) gives OS_OPTIONS __OS_ENUM_ATTR __OS_OPTIONS_ATTR under __has_attribute;
   the test sits in its own #if because a preprocessor without __has_attribute can't parse the call */
#define RECAULK_SYSDIR_ENUM_ATTR
#define RECAULK_SYSDIR_OPTIONS_ATTR
#ifdef __has_attribute
#if __has_attribute(enum_extensibility)
#undef RECAULK_SYSDIR_ENUM_ATTR
#define RECAULK_SYSDIR_ENUM_ATTR __attribute__((enum_extensibility(open)))
#endif
#if __has_attribute(flag_enum)
#undef RECAULK_SYSDIR_OPTIONS_ATTR
#define RECAULK_SYSDIR_OPTIONS_ATTR __attribute__((flag_enum))
#endif
#endif
#if __has_feature(objc_fixed_enum) || __has_extension(cxx_fixed_enum) || __has_extension(cxx_strong_enums)
#define RECAULK_SYSDIR_ENUM(_name, _type) typedef enum : _type
#define RECAULK_SYSDIR_OPTIONS(_name, _type) typedef enum : _type
#define RECAULK_SYSDIR_ENUM_END(_name) _name##_t;
#define RECAULK_SYSDIR_OPTIONS_END(_name) RECAULK_SYSDIR_ENUM_ATTR RECAULK_SYSDIR_OPTIONS_ATTR _name##_t;
#else
#define RECAULK_SYSDIR_ENUM(_name, _type) typedef _type _name##_t; enum
#define RECAULK_SYSDIR_OPTIONS(_name, _type) typedef _type _name##_t; enum _name
#define RECAULK_SYSDIR_ENUM_END(_name) ;
#define RECAULK_SYSDIR_OPTIONS_END(_name) RECAULK_SYSDIR_ENUM_ATTR RECAULK_SYSDIR_OPTIONS_ATTR;
#endif

RECAULK_SYSDIR_ENUM(sysdir_search_path_directory, unsigned int) {
    SYSDIR_DIRECTORY_APPLICATION            = 1,
    SYSDIR_DIRECTORY_DEMO_APPLICATION       = 2,
    SYSDIR_DIRECTORY_DEVELOPER_APPLICATION  = 3,
    SYSDIR_DIRECTORY_ADMIN_APPLICATION      = 4,
    SYSDIR_DIRECTORY_LIBRARY                = 5,
    SYSDIR_DIRECTORY_DEVELOPER              = 6,
    SYSDIR_DIRECTORY_USER                   = 7,
    SYSDIR_DIRECTORY_DOCUMENTATION          = 8,
    SYSDIR_DIRECTORY_DOCUMENT               = 9,
    SYSDIR_DIRECTORY_CORESERVICE            = 10,
    SYSDIR_DIRECTORY_AUTOSAVED_INFORMATION  = 11,
    SYSDIR_DIRECTORY_DESKTOP                = 12,
    SYSDIR_DIRECTORY_CACHES                 = 13,
    SYSDIR_DIRECTORY_APPLICATION_SUPPORT    = 14,
    SYSDIR_DIRECTORY_DOWNLOADS              = 15,
    SYSDIR_DIRECTORY_INPUT_METHODS          = 16,
    SYSDIR_DIRECTORY_MOVIES                 = 17,
    SYSDIR_DIRECTORY_MUSIC                  = 18,
    SYSDIR_DIRECTORY_PICTURES               = 19,
    SYSDIR_DIRECTORY_PRINTER_DESCRIPTION    = 20,
    SYSDIR_DIRECTORY_SHARED_PUBLIC          = 21,
    SYSDIR_DIRECTORY_PREFERENCE_PANES       = 22,
    SYSDIR_DIRECTORY_ALL_APPLICATIONS       = 100,
    SYSDIR_DIRECTORY_ALL_LIBRARIES          = 101
} RECAULK_SYSDIR_ENUM_END(sysdir_search_path_directory)

RECAULK_SYSDIR_OPTIONS(sysdir_search_path_domain_mask, unsigned int) {
    SYSDIR_DOMAIN_MASK_USER                 = ( 1UL << 0 ),
    SYSDIR_DOMAIN_MASK_LOCAL                = ( 1UL << 1 ),
    SYSDIR_DOMAIN_MASK_NETWORK              = ( 1UL << 2 ),
    SYSDIR_DOMAIN_MASK_SYSTEM               = ( 1UL << 3 ),
    SYSDIR_DOMAIN_MASK_ALL                  = 0x0ffff
} RECAULK_SYSDIR_OPTIONS_END(sysdir_search_path_domain_mask)

#undef RECAULK_SYSDIR_ENUM
#undef RECAULK_SYSDIR_OPTIONS
#undef RECAULK_SYSDIR_OPTIONS_END
#undef RECAULK_SYSDIR_ENUM_ATTR
#undef RECAULK_SYSDIR_OPTIONS_ATTR
#undef RECAULK_SYSDIR_ENUM_END

typedef unsigned int sysdir_search_path_enumeration_state;

__BEGIN_DECLS

extern sysdir_search_path_enumeration_state
sysdir_start_search_path_enumeration(sysdir_search_path_directory_t dir, sysdir_search_path_domain_mask_t domainMask);

extern sysdir_search_path_enumeration_state
sysdir_get_next_search_path_enumeration(sysdir_search_path_enumeration_state state, char *path);

__END_DECLS

#endif
#endif
