// spec: verify.py "THE LOG FORMAT", n8 -- one item made and read, by the addon in Node and by the host as safeStorage does.
//       An answer is "read", or the OSStatus as text. Every process turns interaction off first: a dialog could hold the run
#ifndef NODE_PROBES_KEYCHAIN_H
#define NODE_PROBES_KEYCHAIN_H
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <stdio.h>
#include <string.h>

#define KEYCHAIN_ACCOUNT "node-probes"
#define KEYCHAIN_SECRET "what only its maker may read"

static inline int keychain_quiet(void) {
    Boolean allowed = true;
    return SecKeychainSetUserInteractionAllowed(false) == errSecSuccess
        && SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess && !allowed;
}

static inline void keychain_say(OSStatus status, char answer[32]) { snprintf(answer, 32, "%d", (int)status); }

static inline void keychain_make(const char *service, char answer[32]) {
    OSStatus status = SecKeychainAddGenericPassword(NULL, (UInt32)strlen(service), service, (UInt32)strlen(KEYCHAIN_ACCOUNT),
                                                    KEYCHAIN_ACCOUNT, (UInt32)strlen(KEYCHAIN_SECRET), KEYCHAIN_SECRET, NULL);
    if (status == errSecSuccess) strcpy(answer, "made");
    else keychain_say(status, answer);
}

static inline void keychain_read(const char *service, char answer[32]) {
    UInt32 length = 0;
    void *secret = NULL;
    OSStatus status = SecKeychainFindGenericPassword(NULL, (UInt32)strlen(service), service, (UInt32)strlen(KEYCHAIN_ACCOUNT),
                                                     KEYCHAIN_ACCOUNT, &length, &secret, NULL);
    if (status != errSecSuccess) {
        keychain_say(status, answer);
        return;
    }
    strcpy(answer, length == strlen(KEYCHAIN_SECRET) && memcmp(secret, KEYCHAIN_SECRET, length) == 0 ? "read" : "not the secret");
    SecKeychainItemFreeContent(NULL, secret);
}
#endif
