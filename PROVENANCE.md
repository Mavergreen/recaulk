# Provenance

## Source

Recaulk's own C comes from `schmonz/Mavericks-Porting-Resources`, path `mavericks-legacy-support/`,
commit `e8b35b9641069977f4d5d2d0ea52a6909c4a1f02` (branch `kevent64-receipt-not-stash`, on top of
Wowfunhappy's `6ead179fc7c155c9ce2ce92642e6585ae0d8abb5`). Function bodies are verbatim but for
the behaviour fixes recorded under Behaviour fixes. Beyond those fixes and the moves and splits recorded
below, his files differ in one way: `src/include/os/log.h` and `src/backfills/dispatch_modern.c` include
`MacportsLegacySupport.h` where he included `LegacySupport.h`.

## Imported files

| Mavericks-Porting-Resources path | Recaulk path | License, author |
|---|---|---|
| `mavericks-legacy-support/src/dlopen_interpose.c` | `src/overrides/dlopen_interpose.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/dnssd_process_result.c` | `src/overrides/dnssd_process_result.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/init_offsets.c` | `src/overrides/init_offsets.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/ioctl_winsize.c` | `src/overrides/ioctl_winsize.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/jit.c` | `src/backfills/jit.c`, `src/overrides/mmap_jit.c` (split) | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/kevent64_shim.c` | `src/overrides/kevent64_shim.c` | ISC, Wowfunhappy; EV_RECEIPT fix by Amitai Schleier, e8b35b9 |
| `mavericks-legacy-support/src/objc_read_class_pair.c` | `src/backfills/objc_read_class_pair.c`, `src/backfills/objc_realize_class_from_swift.c` (moved, split) | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/posix_spawn_chdir.c` | `src/backfills/posix_spawn_chdir.c` (moved, rewritten), `src/overrides/posix_spawn_chdir_export.c` (split) | ISC, Wowfunhappy; rewrite by Amitai Schleier (see Child-process chdir actions) |
| `mavericks-legacy-support/src/security.c` | `src/backfills/security.c`, `src/backfills/security_k*.c` (one per constant), `src/overrides/sectrust_evaluate.c` (split) | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/write_underline.c` | `src/overrides/write_underline.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/aligned_alloc.c` | `src/backfills/aligned_alloc.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/ccrandom.c` | `src/backfills/ccrandom.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/chk_fail.c` | `src/backfills/chk_fail.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/chkstk_darwin.c` | `src/backfills/chkstk_darwin.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/dispatch.c` | `src/backfills/dispatch.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/dispatch_modern.c` | `src/backfills/dispatch_modern.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/dnssd_getaddrinfo_ex.c` | `src/backfills/dnssd_getaddrinfo_ex.c`, `src/backfills/dnssd_attr_allow_failover.c` (split) | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/dyld_shim.c` | `src/backfills/dyld_shim.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/fd_set_overflow.c` | `src/backfills/fd_set_overflow.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/half_float.c` | `src/backfills/half_float.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/iokit.c` | `src/backfills/iokit.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/launchservices.c` | `src/backfills/launchservices.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/mkostemp.c` | `src/backfills/mkostemp.c` (rewritten: it calls `mkostemps`) | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/msg_x.c` | `src/backfills/msg_x.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/notify.c` | `src/backfills/notify.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/objc_runtime.c` | `src/backfills/objc_runtime.c`, `src/overrides/objc_alloc.c` (split) | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/os_log.c` | `src/backfills/os_log.c`, `src/backfills/os_log_default.c`, `src/backfills/os_log_type_enabled.c`, `src/backfills/os_log_error_impl.c`, `src/backfills/os_log_impl.c` (split) | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/os_unfair_lock_assert.c` | `src/backfills/os_unfair_lock_assert.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/os_unfair_lock_ext.c` | `src/backfills/os_unfair_lock_ext.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/os_version.c` | `src/backfills/os_version.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/osatomic.c` | `src/backfills/osatomic.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/preadv_pwritev_nocancel.c` | `src/backfills/preadv_pwritev_nocancel.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/pthread_self_is_exiting.c` | `src/backfills/pthread_self_is_exiting.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/qos.c` | `src/backfills/qos.c` (rewritten to answer as Apple's libpthread does without kernel QoS) | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/renameatx_np.c` | `src/backfills/renameatx_np.c` (rewritten; see Renaming without replacing) | ISC, Wowfunhappy; rewrite by Amitai Schleier |
| `mavericks-legacy-support/src/signpost.c` | `src/backfills/signpost.c`, `src/backfills/signpost_enabled.c` (split) | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/syslog_extsn.c` | `src/backfills/syslog_extsn.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/thread_register_values.c` | `src/backfills/thread_register_values.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/ulock.c` | `src/backfills/ulock.c` | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/weak_custom_rr.c` | `src/overrides/weak_custom_rr.c` (moved) | ISC, Wowfunhappy |
| `mavericks-legacy-support/src/mav_shim_debug.h` | `src/mav_shim_debug.h` | ISC, Wowfunhappy |
| `mavericks-legacy-support/include/Security/Authorization.h` | `src/include/Security/Authorization.h` | ISC, Wowfunhappy |
| `mavericks-legacy-support/include/dispatch/dispatch.h` | `src/include/dispatch/dispatch.h` | ISC, Wowfunhappy |
| `mavericks-legacy-support/include/notify.h` | `src/include/notify.h` | ISC, Wowfunhappy |
| `mavericks-legacy-support/include/os/log.h` | `src/include/os/log.h` | ISC, Wowfunhappy |
| `mavericks-legacy-support/include/pthread/qos.h` | `src/include/pthread/qos.h` | ISC, Wowfunhappy |
| `mavericks-legacy-support/include/sys/_types/_mbstate_t.h` | `src/include/sys/_types/_mbstate_t.h` | ISC, Wowfunhappy |

## Moves and splits

Bodies are verbatim; each piece keeps the file's header comment and the includes it uses.

Moved because the rule 1 test named them (a back-fill may only add symbols 10.9 lacks; an override
must replace something 10.9 has):

- `weak_custom_rr.c`: back-fills to overrides. It defines `objc_copyWeak`, `objc_destroyWeak`,
  `objc_initWeak`, `objc_loadWeak`, `objc_loadWeakRetained`, `objc_moveWeak` and `objc_storeWeak`,
  which 10.9's libobjc already exports.
- `objc_read_class_pair.c`: overrides to back-fills. It replaces nothing 10.9 has.
- `objc_alloc`: out of `objc_runtime.c` into `objc_alloc.c` in overrides. 10.9's libobjc already
  exports `objc_alloc`; nothing else in `objc_runtime.c` calls it.

Split so that products linking `librecaulk.a` get the back-fill (the part 10.9 lacks), while the part
that replaces a 10.9 symbol stays an override:

- `security.c`: `SecPolicyCreateRevocation` and `SecTrustEvaluate` go to
  `overrides/sectrust_evaluate.c`. Everything else, including `SecTrustEvaluateWithError`, stays in
  `backfills/security.c`. Its helper `getStringForResultType` and the `SecKeyCreateSignature` stub
  are gone (see Behaviour fixes).
- `jit.c`: `mmap` goes to `overrides/mmap_jit.c`; `pthread_jit_write_protect_np` stays as
  `backfills/jit.c`. Since 2026-12-13 that `mmap` calls Recaulk's `__recaulk_mmap` (see mmap's address hint)
  where it called the bare `__mmap` system call stub, which skipped libsystem_kernel's argument checks.

Split so that a call between two back-fills crosses objects and so reaches the forwarding layer's
trampoline (see Forwarding layer):

- `objc_read_class_pair.c`: `_objc_realizeClassFromSwift` goes to
  `backfills/objc_realize_class_from_swift.c`. It calls `objc_readClassPair`, which arrived in 10.10,
  and is itself 10.14.4. In one object that call would always reach our `objc_readClassPair`, which is
  written for 10.9's class layout, even on 10.10-10.14.3, where the system has its own. The static
  helpers and layout structs are used only by `objc_readClassPair` and stay with it. The 10.9 SDK does
  not declare `objc_readClassPair`, so the new file declares it. Its header's first sentence names the
  new file's function, and the function's comment no longer says "above".

Split so that every back-filled name stands alone in its archive member, and a consumer defining one
of them links without colliding with its neighbours:

- `security.c`: each of its 20 `kSec*` constants goes to its own `backfills/security_<constant>.c`.
  The functions stay; their names are owned by trampolines. The header comment's list of what the file
  covers no longer names constants.
- `os_log.c`: `_os_log_default` and its backing struct go to `backfills/os_log_default.c`. `os_log.c`
  declares `_os_log_default` `extern`.
- `dnssd_getaddrinfo_ex.c`: `kDNSServiceAttrAllowFailover` goes to
  `backfills/dnssd_attr_allow_failover.c`. The header comment's "Export a token" sentence points at
  the new file.

Split so that each function that takes a data symbol of ours, and so is never forwarded (see Forwarding
layer), stands alone under its own name in its archive member:

- `os_log.c`: `os_log_type_enabled`, `_os_log_error_impl` and `_os_log_impl` each go to their own
  `backfills/os_log_type_enabled.c`, `backfills/os_log_error_impl.c` and `backfills/os_log_impl.c`.
  `os_log_create`, which is forwarded, stays. Each piece keeps the header comment.
- `signpost.c`: `os_signpost_enabled` goes to `backfills/signpost_enabled.c`, whose header's first line
  names the new file. `_os_signpost_emit_with_name_impl` stays.

`posix_spawn_chdir.c` moved from overrides to back-fills, so that products linking `librecaulk.a` get
`posix_spawn_file_actions_addchdir_np` and `_addfchdir_np`, which 10.9 lacks. Its `posix_spawn` and
`posix_spawnp`, which 10.9 has, stay in the same object, weak and hidden; their public copies for
`libRecaulkSystem.dylib` go to `overrides/posix_spawn_chdir_export.c` (see Child-process chdir actions).

## Behaviour fixes

`src/backfills/ccrandom.c`: behaviour fix (spec: back-fills match the real API): zero-length request
returns success, as Apple's does. A `NULL` buffer with a non-zero count still returns `kCCParamError`.

`src/backfills/security_k*.c`: behaviour fix (spec: back-fills match the real API). Eleven constants
carried strings that differ from Apple's. Data is never forwarded, so a program gets our constant on
every macOS; on 10.12 and later it hands it to the system's forwarded `SecKey` functions, or to its
`SecItem` functions, which then did not recognise it. Each now holds Apple's string, read from
`apple-oss-distributions/Security` at commit `db15acbe6a7f257a859ad9a3bb86097bfe0679d9`
(`https://github.com/apple-oss-distributions/Security/blob/db15acbe6a7f257a859ad9a3bb86097bfe0679d9/<path>`):

| Constant | Was | Apple's, now ours | Apple source |
|---|---|---|---|
| `kSecKeyAlgorithmECDHKeyExchangeStandard` | `algid:ecdh:standard` | `algid:keyexchange:ECDH` | `OSX/sec/Security/SecKeyAdaptors.m` line 160 |
| `kSecKeyAlgorithmECDSASignatureDigestX962` | `algid:ecdsa:digest-x962` | `algid:sign:ECDSA:digest-X962` | `OSX/sec/Security/SecKeyAdaptors.m` line 110 |
| `kSecKeyAlgorithmRSAEncryptionOAEPSHA1` | `algid:encrypt:RSA:OAEP-SHA1` | `algid:encrypt:RSA:OAEP:SHA1` | `OSX/sec/Security/SecKeyAdaptors.m` line 126 |
| `kSecKeyAlgorithmRSAEncryptionOAEPSHA256` | `algid:encrypt:RSA:OAEP-SHA256` | `algid:encrypt:RSA:OAEP:SHA256` | `OSX/sec/Security/SecKeyAdaptors.m` line 128 |
| `kSecKeyAlgorithmRSAEncryptionOAEPSHA384` | `algid:encrypt:RSA:OAEP-SHA384` | `algid:encrypt:RSA:OAEP:SHA384` | `OSX/sec/Security/SecKeyAdaptors.m` line 129 |
| `kSecKeyAlgorithmRSAEncryptionOAEPSHA512` | `algid:encrypt:RSA:OAEP-SHA512` | `algid:encrypt:RSA:OAEP:SHA512` | `OSX/sec/Security/SecKeyAdaptors.m` line 130 |
| `kSecKeyAlgorithmRSASignatureDigestPSSSHA1` | `algid:sign:RSA:digest-PSS:SHA1` | `algid:sign:RSA:digest-PSS:SHA1:SHA1:20` | `OSX/sec/Security/SecKeyAdaptors.m` line 77 |
| `kSecKeyAlgorithmRSASignatureDigestPSSSHA256` | `algid:sign:RSA:digest-PSS:SHA256` | `algid:sign:RSA:digest-PSS:SHA256:SHA256:32` | `OSX/sec/Security/SecKeyAdaptors.m` line 79 |
| `kSecKeyAlgorithmRSASignatureDigestPSSSHA384` | `algid:sign:RSA:digest-PSS:SHA384` | `algid:sign:RSA:digest-PSS:SHA384:SHA384:48` | `OSX/sec/Security/SecKeyAdaptors.m` line 80 |
| `kSecKeyAlgorithmRSASignatureDigestPSSSHA512` | `algid:sign:RSA:digest-PSS:SHA512` | `algid:sign:RSA:digest-PSS:SHA512:SHA512:64` | `OSX/sec/Security/SecKeyAdaptors.m` line 81 |
| `kSecUseDataProtectionKeychain` | `u-DataProtectionKeychain` | `nleg` | `OSX/sec/Security/SecItemConstants.c` line 174 |

The other nine already held Apple's strings:

- `kSecAttrKeyTypeECSECPrimeRandom` (`OSX/sec/Security/SecItemConstants.c` line 246)
- `kSecGuestAttributeAudit` (`OSX/libsecurity_codesigning/lib/SecCode.cpp` line 157)
- `kSecKeyAlgorithmRSAEncryptionPKCS1` (`OSX/sec/Security/SecKeyAdaptors.m` line 125)
- `kSecKeyAlgorithmRSAEncryptionRaw` (`OSX/sec/Security/SecKeyAdaptors.m` line 123)
- `kSecKeyAlgorithmRSASignatureDigestPKCS1v15SHA1` (`OSX/sec/Security/SecKeyAdaptors.m` line 72)
- `kSecKeyAlgorithmRSASignatureDigestPKCS1v15SHA256` (`OSX/sec/Security/SecKeyAdaptors.m` line 74)
- `kSecKeyAlgorithmRSASignatureDigestPKCS1v15SHA384` (`OSX/sec/Security/SecKeyAdaptors.m` line 75)
- `kSecKeyAlgorithmRSASignatureDigestPKCS1v15SHA512` (`OSX/sec/Security/SecKeyAdaptors.m` line 76)
- `kSecKeyAlgorithmRSASignatureRaw` (`OSX/sec/Security/SecKeyAdaptors.m` line 67)

Six constants are Recaulk's own, added beside `SecKeyCreateSignature` (below), each in its own
`backfills/security_<constant>.c`:

- `kSecKeyAlgorithmRSASignatureDigestPKCS1v15SHA224` (`OSX/sec/Security/SecKeyAdaptors.m` line 73)
- `kSecKeyAlgorithmECDSASignatureDigestX962SHA1` through `...SHA512` (`OSX/sec/Security/SecKeyAdaptors.m`
  lines 111 to 115)

`tests/ksec-values.sh` pins all 26 strings against `tests/fixtures/ksec-values.txt`, and fails when
`librecaulk.a` defines a `kSec` constant the fixture does not pin.

`SecKeyCreateSignature`: replaced (spec: back-fills match the real API). The stub took a `SecPadding`
where Apple's takes a `SecKeyAlgorithm`, a `CFStringRef`, and returned `NULL` without an error.
`src/backfills/security_signature.c`, Recaulk's own, takes Apple's declaration from the 11.3 SDK's
`SecKey.h` (`CFDataRef SecKeyCreateSignature(SecKeyRef key, SecKeyAlgorithm algorithm, CFDataRef
dataToSign, CFErrorRef *error)`, `typedef CFStringRef SecKeyAlgorithm`) and its behaviour from
`OSX/sec/Security/SecKey.m` and `SecKeyAdaptors.m` at the commit above. It matches algorithms by
`CFEqual`, so Apple's own constants, ours and literals all work. It signs with 10.9's `SecKeyRawSign`:

| Algorithm | 10.9 back-fill |
|---|---|
| `kSecKeyAlgorithmRSASignatureDigestPKCS1v15SHA1`, `SHA224`, `SHA256`, `SHA384`, `SHA512` | PKCS#1 v1.5 over DigestInfo(the hash's OID, the input) for input up to the digest's length, shorter included; longer input is refused with `errSecParam` |
| `kSecKeyAlgorithmECDSASignatureDigestX962SHA1`, `SHA224`, `SHA256`, `SHA384`, `SHA512` | X9.62 DER ECDSA over the digest; input of any other length is refused with `errSecParam` |
| `kSecKeyAlgorithmRSASignatureDigestPSS*` | refused: `NULL` and `errSecParam`, "algorithm not supported by the key". 10.9 has no PSS primitive |
| any other algorithm | refused the same way |

A key of the wrong type or a public key gets that same refusal, as Apple's adaptors give it. The input's
length is handled as Apple's is, though `SecKey.h` says the input "must be" the digest:

- RSA: every 10.9 key is a CDSA key, and on later macOS such a key (one `SecKeyGeneratePair` makes
  outside the data protection keychain, say) signs in its own backend, `SecCDSAKeyCopyOperationResult`
  (`OSX/libsecurity_keychain/lib/SecKey.cpp` at db15acbe, lines 615 to 618 and 724 to 727; Security-58286.1.32,
  lines 560 and 667). It refuses input longer than the digest with `errSecParam` and signs shorter input
  under the digest's OID. macOS 26 signs 0- and 20-byte SHA-256 input and refuses 107 bytes. A key in the
  data protection keychain takes the `SecKeyAdaptors` path to corecrypto's `ccrsa_emsa_pkcs1v15_encode`
  instead, which takes longer input; 10.9 has no such key.
- ECDSA: from Security-58286.1.32 (10.13), `SecKeyAdaptors.c` line 182 refuses a digest whose length
  is not the hash's with `errSecParam` "bad digest size". 10.12's Security-57740.1.18 (lines 168 to 172)
  passed any length through; the back-fill follows 10.13 and later.

`tests/security-signatures.sh` asserts both on every macOS, against whichever implementation runs. Every
error is in `kCFErrorDomainOSStatus` and owned by the caller; a failed `SecKeyRawSign` reports its own
`OSStatus`, and a failed allocation `errSecAllocate`. Success leaves `*error` untouched, as Apple's
does. A `NULL` key or data, which Apple's raises on, fails with `errSecParam`. `SecKeyVerifySignature`,
`SecKeyCreateEncryptedData` and `SecKeyCreateDecryptedData` are still stubs with the old `SecPadding`
parameter.

Security Transforms, which Tailscale's certstore overlay signs with, are not used: given an input that
is not exactly the digest's length, a 10.9 sign transform returned an RSA signature that does not verify
as PKCS#1 v1.5 over that input's DigestInfo, where Apple's signs exactly that. The transforms are the test's independent verifier instead.

`SecTrustEvaluateWithError`: behaviour fix (spec: back-fills match the real API). A failure set an
error whose domain was a description string and whose code was 0. As Apple's `SecTrustCopyError` does
(`OSX/sec/Security/SecTrust.c` line 1170), the error is now in `kCFErrorDomainOSStatus`, its code the
evaluation's own `OSStatus` or, when the evaluation ran and did not trust, the trust's CSSM result
mapped to the code later macOS reports (`errSecNotTrusted`, `errSecCertificateExpired`), and its
localized description `SecCopyErrorMessageString`'s. `SecKeychainErrFromOSStatus` is private, so it and the
undeclared `SecKeyRawSign` are weak imports (`tests/security-weak-imports.sh`): a macOS without them
still launches a program linking these back-fills. Without the mapping the code is the raw CSSM one. With no result code it is `errSecInternalError`,
Apple's default.

`src/backfills/objc_read_class_pair.c`: behaviour fix (spec: back-fills match the real API). A newly
realized class inherited its superclass's bit 17 as `RW_HAS_CUSTOM_AWZ`. That is neither 10.8's objc4-532.2
value, where AWZ is bit 16 too and bit 17 is `RW_HAS_CUSTOM_RR`, nor 10.9's.
10.9's objc4-551.1 (`runtime/objc-runtime-new.h` at tag `objc4-551.1`,
`https://github.com/apple-oss-distributions/objc4/blob/objc4-551.1/runtime/objc-runtime-new.h`, lines
133 to 137) makes bit 17 `RW_METHOD_ARRAY` and `RW_HAS_CUSTOM_AWZ` bit 16. A class whose superclass had
categories, `NSObject` among them, was marked as holding an array of method lists while holding none.
The first `class_addMethod` then stored a single list where objc expected the array, and the next lookup
read the list's header as a pointer and crashed in `search_method_list`. The class now inherits bits 15
and 16, the RR and AWZ flags objc4-551.1's `addSubclass` propagates. `tests/objc-read-class-pair.sh`
realizes subclasses of `NSObject` and of a custom retain/release root and checks their methods, their
retain/release and their flags.

Its layout structs now follow objc4-551.1 too. 551.1's `objc_class` holds an inline `cache_t` (a
bucket pointer and two 32-bit counts) where 532.2's held a cache pointer and a vtable pointer. The
realization stored `&_objc_empty_vtable` into those counts; 10.9's libobjc defines that symbol as
absolute 0, so they were already 0, and are now written as 0. `class_rw_t` is 56 bytes, not 48.

The realization also skipped the C++ structor flags. objc4-551.1's `realizeClass` sets
`RW_HAS_CXX_DTOR` (bit 19) from `RO_HAS_CXX_STRUCTORS` and `RW_HAS_CXX_CTOR` (bit 20) unless
`RO_HAS_CXX_DTOR_ONLY` (`runtime/objc-runtime-new.mm` lines 1846 to 1852), and `addSubclass` copies
both from the superclass (lines 1388 to 1394). Without them `object_cxxConstructFromClass` and
`object_cxxDestructFromClass` (`runtime/objc-class.mm` lines 436 and 389) stop at the class, so neither
its `.cxx_construct` and `.cxx_destruct` nor any superclass's ran. The realization now does both.

It also read the superclass's flags without realizing it, so the child of a superclass not yet realized
inherited nothing. `realizeClass` realizes the superclass first (line 1819); the realization now asks
`class_getInstanceMethod` for the superclass's `-retain`, which realizes it, and its metaclass, without
`+initialize`. A metaclass's `rw->version` is 7, as `realizeClass` sets it (line 1810).

`tests/fixtures/trust-root.der`, `trust-leaf.der` and `trust-leaf-expired.der` are Recaulk's own,
made with OpenSSL 3.6.2: a self-signed RSA-2048 root, and two RSA-2048 leaves it signed with
SHA-256, valid 2026 to 2126 and 2000 to 2001. Their keys were not kept.

`tests/c/test_polyfills.c` is verbatim except one test fix: it called `getentropy` with 256 and 257 on
the 64-byte `b1`, an overrun. It now declares `unsigned char big[257]` and uses it for those two calls.
That overrun is why it only survived an optimised build; the test builds without `-Os` now.

`src/include/os/log.h`: behaviour fix (spec: back-fills match the real API). Its `os_log_create` and
`os_log_type_enabled` were `static __inline` stubs, the first returning `NULL`, and its `OS_LOG_DEFAULT` was `NULL`,
where the real API's is `&_os_log_default` and the archive's `os_log_create` returns a non-`NULL` handle. The header
now declares both functions, which `librecaulk.a` defines, and makes `OS_LOG_DEFAULT` the address of the archive's
`_os_log_default`; `OS_LOG_DISABLED` stays `NULL` and the logging macros stay no-ops
(`tests/os-log-handles-test.sh`).

`src/backfills/dispatch_modern.c`: behaviour fix (spec: README.md "Loadable modules and plugins").
`dispatch_block_create` first pins the image holding its copy (`__recaulk_pin_self`, `src/backfills/share.c`): the
block's code and its state's deallocator are that copy's, so a `dlclose` of a module that made a block no longer
leaves a later release of the block calling unmapped code (`tests/share-pin-test.sh`).

`src/objc/pin-self.m` and each group's constructor in `src/objc/`: behaviour fix (spec: README.md "Loadable modules
and plugins"). MEASURED 2026-12-13 on this 10.9.5 Mac: a bundle, a dylib and a dylib linking `librecaulk-objc.a`
hidden, each with the timer group's root, were unloaded by their `dlclose`, and the host's next
`+[NSTimer timerWithTimeInterval:repeats:block:]` crashed (SIGSEGV); a bundle with an Objective-C class of its own and
no Recaulk unloads too, so 10.9's dyld does not keep Objective-C images. Each group's constructor now pins its image
(`dlopen` `RTLD_NOLOAD | RTLD_NODELETE`, as `__recaulk_pin_self` does; `librecaulk-objc.a` links without
`librecaulk.a`, so it carries its own member) after its root runs, if a root in the image added a method: each root,
and the legacy roots' add helper, sets a hidden per-image flag when a `class_addMethod` succeeds. A host that
already has the methods leaves the image free to unload. The flag, not a lookup: Drydock's analyzer reads a
`class_getInstanceMethod` before a root as the group's guard and refuses the adds after it (`provider-guard-violation`),
and refuses `method_getImplementation` (`runtime-imp-lookup`). The pin finds its image from its own address with `dladdr`, since
Drydock's provider mapping, which follows a constructor's calls, refuses a GOT load of `__dso_handle`
(`tests/objc-dlclose-test.sh`, `tests/objc-provider-groups.sh`).

## os_system_version_get_current_version

`src/backfills/os_system_version.c` and `src/include/os/system_version.h` are Recaulk's own. The function
is private SPI in `/usr/lib/system/libxpc.dylib`, re-exported by libSystem (11.3 SDK
`usr/lib/system/libxpc.tbd` line 143). It is first exported in macOS 10.12: the 10.10 and 10.11 SDKs'
`libxpc.tbd` lack it, and the 10.12 SDK's has it. No SDK header declares it, so the declaration is the one
Apple's Swift runtime uses (`swiftlang/swift` `stdlib/public/stubs/Availability.mm` lines 24 to 31):
`int os_system_version_get_current_version(struct os_system_version_s *)`, filling the caller's
`{unsigned int major, minor, patch}`.

On 10.9 the back-fill reads `ProductVersion` from `/System/Library/CoreServices/SystemVersion.plist`,
which is XML there, with `open` and `read` alone: no CoreFoundation. It accepts two or three decimal
components, with a missing patch reported as 0. It caches nothing, so concurrent first calls share no state.
A test seam (the private-external `___recaulk_os_system_version_read`) feeds `tests/os-system-version.sh`
a missing file and malformed plists.

Its failure behaviour is a decision, because Apple publishes none. On success it fills the struct and
returns 0. When the file cannot be read, it returns that `errno`. When `ProductVersion` is missing or is
not `N.N` or `N.N.N` within `unsigned int`, it returns `EINVAL`. In every failure case it leaves the
struct untouched. `errno` is unchanged either way. The value returned is safe for Swift's caller, which
zeroes the struct first and ignores the return. On 10.12 and later the forwarding layer hands every call
to libxpc's.

Revisit trigger: these failure semantics stand by decision until Apple's real implementation confirms or
contradicts them. Until 2026-11-06 `tests/os-system-version.sh` printed lldb's disassembly of Apple's
function and its `.cold.1` path into the CI log, from Rosetta on macOS 26. Runtime tests now run on a
real 10.9 guest, which has no such function, so nothing reads it automatically; that waits on a runtime
newer than 10.9 for CI (queued). Read the disassembly by hand on a macOS that has the function; if it
shows a different success value, failure value or struct handling, or that the function traps instead
of returning, change the back-fill to match it.

## Known MacPorts deviations and 10.9-fallback checks

`test_polyfills` links `librecaulk.a`, so on 10.12 and later its calls to a forwarded function reach the
system's implementation, not MacPorts'. Two fixtures say which of its checks depend on whose
implementation runs. Each line is `<MAJOR.MINOR`, a tab, and the check's condition as
`test_polyfills` prints it; the entry applies on a macOS below that version, where the system lacks the
function and ours runs.

`tests/fixtures/known-macports-deviations.txt` lists conditions that MacPorts' unmodified code fails.
`getentropy(big, 257) == -1 && errno == EIO` (`<10.12`): MacPorts' `getentropy` has no 256-byte limit
and returns 0. The system's refuses more than 256 bytes with -1. Impact: callers must chunk to 256
bytes; on 10.12 and later the call forwards to the system's, which has the limit. It goes upstream to
MacPorts. Where an entry applies, `shim-tests.sh` tolerates its failure and fails once it passes
("MacPorts fixed it"); where it does not, the system's implementation runs and the check must pass,
unless the next fixture lists it too.

`tests/fixtures/fallback-only-checks.txt` lists conditions that assert a 10.9-era expectation the
system's implementation does not meet. Where an entry applies it is an ordinary check; where it does
not, its result is printed but not judged.
- `clonefile(...) == -1 && errno == ENOTSUP` (`<10.12`): MacPorts' `clonefile` has no APFS to clone on,
  while the system's clones the file.
- `getentropy(big, 257) == -1 && errno == EIO` (`<10.12`): Apple's getentropy(2) manual page gives `EIO`
  for too many bytes, but xnu's `getentropy` system call returns `EINVAL` above 256 bytes
  (`bsd/dev/random/randomdev.c` in xnu-3789.1.32, macOS 10.12, and in every later release checked through `main`). macOS 26.6.2
  returned -1 with `EINVAL`. The check asserts the manual page's errno, so the system fails it.

Every other check is expected to pass in every era: header constants, calls 10.9 already makes, and
forwarded functions whose documented result is the same from MacPorts' implementation as from the
system's. Every entry in either fixture must appear in the output, as `ok` or `FAIL`.
`tests/polyfills-verdict.sh` runs the judgment against `tests/fixtures/test-polyfills-10.9.5.out`, the
output of a 10.9.5 run, with `sw_vers` stubbed to report 10.9.5, 10.11.6, 10.12, 14.0, 26.0 and
26.6.2, the last with the getentropy and clonefile failures macOS 26.6.2 printed.

## MacPorts' own tests on 10.9

`tests/macports-own.sh` builds MacPorts' unmodified static test programs (`tests/helpers/macports-own.mk`
names its `$(TESTSPRGS)`), and runs each on a 10.9 guest as MacPorts' run rule does, from its tree with
`tst_data` present. Every failure fails: none is tolerated. Until 2026-11-06 they ran under Rosetta 2 on
Apple silicon, which reports mach time at 1 GHz while the kernel's `SO_TIMESTAMP_MONOTONIC` packet stamp
stays in the hardware's units, so the four `test_packet` programs were allowed that one complaint there.
On real 10.9 there is no such allowance to make. `tests/macports-own-verdict.sh` replays logs.

## Dropped: MacPorts-derived files

The 19 files below are MacPorts legacy-support's own code, and the same names exist in its
`src/` at 1.5.2. Recaulk builds MacPorts itself as the ingredient, so importing them would
define the same symbols twice.

`atcalls.c atcalls.h clonefile.c compiler.h dirfuncs_compat.c dirfuncs_compat.h fdopendir.c
fmemopen.c fsgetpath.c getentropy.c memstream.c os_unfair_lock.c pthread_chdir.c
pthread_get_stacksize_np.c statxx.c sysconf.c time.c util.h utimensat.c`

## Dropped: his headers

`include/LegacySupport.h` is dropped: it redefines MacPorts' `__MPLS_TARGET_OSVER`. His other 20
headers are MacPorts' own, de-gated, and are dropped too. Two of them carried additions of his:
`os_unfair_lock_assert_owner` in `os/lock.h` and `aligned_alloc` in `stdlib.h`. They sit at
MacPorts' paths, so his copies do not ship. Recaulk's own `src/include/stdlib.h` declares
`aligned_alloc` over MacPorts' unmodified `stdlib.h`; `os_unfair_lock_assert_owner` stays undeclared.

## Forwarding layer

The forwarding layer is generated at build time and changes none of his sources. `build/build-tree.sh`,
which `make` runs (the release's `build/build-lib.sh` runs that same `make`), renames, in each built
object, the forwarded functions that object defines (`___recaulk_impl_<name>`):
a first pass compiles every member as it is, `build/rename-maps.sh` reads their symbols into a rename map
per member, and a second pass compiles each member through `build/cc-rename.sh`, which renames the
symbols in the compiler's assembly before assembling it. It generates one assembly trampoline per name that owns the original
name. A reference from one object to a function another object defines keeps the original name, so the
linker binds it to the trampoline and every caller in a process reaches the same implementation: the
system's where it has one, ours where it does not.

The trampoline preserves every integer and xmm register on its way to the implementation it jumps to
(the upper halves of the ymm registers are not saved; no forwarded function takes a 256-bit vector):
the cached path reads its slot from memory, and the first call saves and restores every argument register, `rax` (which
carries `al` for variadic calls), `r10`, `r11` and `xmm0`-`xmm15` around the resolver.

`build/forward-exclude.txt` lists the functions never forwarded, which `build/forward-set.sh` and
`tests/forward-derivation.sh` both read. Each line ends in why: `private` (MacPorts-private, which
`tests/one-backfill-per-member.sh` also skips, since no consumer defines them), `abi`, or `data`. A
function on the list stays defined under its own name.

| Entry | Why it is never forwarded |
|---|---|
| `name ____chkstk_darwin abi` | a stack probe whose callers keep every register but `rax` live; ours behaves the same on every macOS, so no trampoline stands in front of it |
| `prefix ___mpls_ private` | MacPorts' private helpers: no system exports them, and a trampoline would let `RTLD_NEXT` bind another image's private copy |
| `prefix _macports_legacy_ private` | MacPorts' private entry points (`macports_legacy_sysconf`), for the same reason |
| `name __error private` | MacPorts' private `_error` helper in `getentropy.c`, for the same reason |
| `name _DNSServiceGetAddrInfoEx data` | consumes a data symbol of ours: callers pass `&kDNSServiceAttrAllowFailover`, our one-byte placeholder, which the system's would read as its own attribute |
| `name __os_log_impl data` | consumes a data symbol of ours: Apple's headers make `OS_LOG_DEFAULT` the address of `_os_log_default`, which binds to ours, not to the system's log object |
| `name __os_log_error_impl data` | consumes a data symbol of ours, as `__os_log_impl` |
| `name _os_log_type_enabled data` | consumes a data symbol of ours, as `__os_log_impl` |
| `name __os_signpost_emit_with_name_impl data` | consumes a data symbol of ours, as `__os_log_impl` |
| `name _os_signpost_enabled data` | consumes a data symbol of ours, as `__os_log_impl` |

Data symbols are never forwarded, so a program always gets ours. A function that takes one stays ours
too, so the two always match: on 10.12 and later the `os_log` and `os_signpost` entry points stay our
no-ops, where the system would log. `os_log_create` takes no data symbol and is forwarded; our no-ops
ignore the system's log object it then returns.

Private-extern functions are never forwarded either: no other image can reach them.

A reference between two functions defined in the same object is renamed with them, so that call goes
to our implementation even where the system has the callee. `tests/forward-derivation.sh` lists these
against `tests/fixtures/forward-same-object.txt`. It sees only calls the object makes out of line,
through a relocation: a call the compiler inlined leaves no trace and is not listed. The case to watch
is a caller newer than its callee: our caller then runs on a system that has the callee, and calls ours
instead. As far as availability can be judged:

| Object | Caller -> callee | Judgment |
|---|---|---|
| `recaulk-dispatch_assert_queue.o` | `dispatch_assert_queue_barrier` -> `dispatch_assert_queue$V2` | acceptable: both arrived in 10.12 |
| `recaulk-dispatch_modern.o` | `dispatch_block_create_with_qos_class` -> `dispatch_block_create` | acceptable: both arrived in 10.10 |
| `recaulk-ulock.o` | `__ulock_wait` -> `__ulock_wait2` | acceptable: the callee (11.0) is newer than the caller (10.12), so wherever our caller runs the system lacks the callee too |

The trampoline's resolver, `src/forward/resolve.c`, asks `dlsym(RTLD_NEXT, name)` (in `librecaulk.a` the call goes through `___recaulk_system_dlsym`, which librecaulk.a's own `dlsym` calls are renamed to, and has the same effect) and falls back to the
renamed implementation. On 10.9 neither `RTLD_NEXT` nor a `dlopen("/usr/lib/libSystem.B.dylib",
RTLD_NOLOAD)` handle finds any forwarded name, from a program or a dylib, so the second lookup would
add nothing there; it is not used. `tests/forward-runtime.sh` checks `clock_gettime` both ways, from a
program linking `librecaulk.a` and from one linking `libRecaulkSystem.dylib`. On 10.9 it checks that our
implementation ran; on 10.12 and later, which CI's runners provide, that the system's did. Nothing
checks 10.10 or 10.11. `tests/forward-dylib.sh` checks the same from inside an ordinary dylib
linked from the members that define `os_system_version_get_current_version` and `qos_class_self`,
with those names passed to `-Wl,-unexported_symbol` and without, loaded before libSystem, after it
and by `dlopen`. There `RTLD_NEXT` must never find the dylib itself.

### Wrapped MacPorts definitions

`build/macports-wrapped.txt` lists MacPorts definitions that `build/rename-maps.sh` renames, in their member and in
both products' maps, to `___recaulk_mp_<name>` rather than `___recaulk_impl_<name>`; a member of our own then defines
the public name, which the forwarding layer forwards as usual, and calls the renamed one for what it leaves alone.
MacPorts' source stays unmodified. A call inside the member to a wrapped name is renamed with it, so it reaches
MacPorts' own definition, not ours: that is why a wrapped function's callers in the member are wrapped too.

`mp-time.o`'s `mach_continuous_time`, `mach_continuous_approximate_time`, `clock_gettime` and
`clock_gettime_nsec_np` are wrapped (2026-12-13): MacPorts measures the sleep offset continuous time adds once per
copy, so copies loaded at different times disagreed. `src/backfills/continuous_time.c` is our own: it measures the
offset as MacPorts' `get_sleep_offset` does (ISC, Chris Jones and Frederick H. G. Wright II), once per process, into
a share block (`RECAULK_SHARE_CONTINUOUS_TIME` v1), answers `CLOCK_MONOTONIC`, `CLOCK_MONOTONIC_RAW` and
`CLOCK_MONOTONIC_RAW_APPROX` from it, and calls MacPorts' renamed `clock_gettime` and `clock_gettime_nsec_np` for every
other clock. MacPorts' `timespec_get` calls its own renamed `clock_gettime`, for `CLOCK_REALTIME` only, as it called
it before through the same-object rename. Its constructor still measures its per-copy offset, which nothing public
reads (`build/state-inventory.txt`).

The renamed `___recaulk_impl_` functions stay global in `librecaulk.a`, since the rename changes a
symbol's name and never its visibility. `libRecaulkSystem.dylib` is linked with
`-Wl,-unexported_symbol,___recaulk_*`, and a product that links `librecaulk.a` into a dylib of its own
passes the same flag.

## Pointer catch rules, hidden and public

`src/backfills/cxxabi_pointer_catch.c` is our own (2026-10-25), ported from LLVM 22's
`libcxxabi/src/private_typeinfo.cpp` (Apache-2.0 WITH LLVM-exception). It defines the
`__pointer_type_info` and `__pointer_to_member_type_info` vtables, which 10.9's libc++abi exports
too. In `librecaulk.a` they are hidden, so they bind only inside the linking image:
`build/image-local-shadows.txt` declares them, as README's "Fixes to functions 10.9 has" requires. `build/build-tree.sh` (run by `make`) builds
the same source again with `RECAULK_CXXABI_EXPORTS`, public, into `librecaulk-cxxabi-exports.a`,
the one archive that deliberately exports system-named symbols. Its single intended consumer is
libcxx22's `libc++abi.1.dylib`. `tests/cxxabi-exports.sh` checks that `librecaulk.a` defines both
hidden, that the new archive defines exactly the two, public, and that a dylib built the way
`libc++abi.1.dylib` is gives a program linked against it the same catch results.

## Child-process chdir actions, hidden and public

`src/backfills/posix_spawn_chdir.c` is Recaulk's own rewrite (2026-11-04) of Wowfunhappy's override.
His recorded at most one chdir per actions object in a 16-slot table, dropped a request silently when
the table was full, forgot the request after the first spawn, kept a destroyed object's request for the
next object allocated at its address, and moved the whole process's working directory around each spawn,
so every other thread saw the child's directory meanwhile.

The builders now record every chdir action, in order, in a list keyed by the object `*file_actions`
points at. libSystem reallocs that object when it outgrows its first allocation (two actions), so
`posix_spawn_file_actions_addopen`, `_adddup2`, `_addclose` and `_addinherit_np` are wrapped too: on an
object with recorded actions they hold the list's lock through the system's call and move the key to
wherever the object went. Holding it keeps an `init` in another thread, whose fresh object may land on
the freed address, from forgetting the list before the key moves. The builders refuse as Apple's do (`EINVAL` for an uninitialised object, `EBADF` for a descriptor
outside 0 to `OPEN_MAX`, `ENAMETOOLONG` for a path of `PATH_MAX` bytes or more, `ENOMEM`). `posix_spawn`
and `posix_spawnp` take the recorded directories with `pthread_chdir_np` and `pthread_fchdir_np`, which
change the calling thread's directory alone, call the system's, and return the thread to the process's
directory with `pthread_fchdir_np(-1)`. 10.9's kernel starts the child in the spawning thread's
directory, and resolves its program path, a PATH search and relative open actions there; with
`POSIX_SPAWN_SETEXEC` the replacing program starts there too. A directory that cannot be entered fails
the spawn with its `errno`, as on 10.15. `posix_spawn_file_actions_init` and `_destroy` forget an object's
list. With nothing recorded in the process, no wrapper takes the lock. On 10.15 and later the forwarding layer hands the builders to the system's, nothing is recorded,
and the wrappers only call the system's.

Known limits:

- Every chdir action is taken before the system's own actions, not in its place among them. A relative
  open action added before a chdir action therefore resolves in the new directory too, and a dup2 or
  close action does not change what `addfchdir_np`'s descriptor names. Zig, the consumer that needed
  these, adds its chdir action first.
- A thread that had a directory of its own from `pthread_chdir_np` is returned to the process's after
  the spawn.
- An actions object grown by another image, whose calls bind to libSystem's builders rather than these,
  loses its recorded chdir actions once libSystem moves it.

`posix_spawn`, `posix_spawnp` and `posix_spawn_file_actions_init`, `_destroy`, `_addopen`, `_adddup2`,
`_addclose` and `_addinherit_np` are 10.9 exports, so in `librecaulk.a` they are weak and hidden, declared in
`build/image-local-shadows.txt`, as README's "Fixes to functions 10.9 has" requires. A static link binds a program's own calls to
them whenever the archive's member is loaded: when any of them is still undefined as the linker reaches
`librecaulk.a` (clang-22 and Apple's clang both put it before `-lSystem`), or when the program names a
builder, as every program using a chdir action does, even with `librecaulk.a` after `-lSystem`. Both
linkers, ld64 and lld, then prefer the definition in the program's own objects to libSystem's.
`tests/posix-spawn-chdir-test.sh` links both ways and through the dylib. Without a recorded chdir
action the wrappers call the system's unchanged.

`libRecaulkSystem.dylib` must export these names, so a program relinked onto it reaches them;
`src/overrides/posix_spawn_chdir_export.c` defines them there, public. They are weak in `librecaulk.a` so
the public copies win that one link that has both; `build/duplicates.sh` passes a weak hidden definition
for that reason, and `tests/rule-no-duplicates.sh` checks it still reports a strong hidden one.

## preadv and pwritev

`src/backfills/preadv_pwritev.c` is Recaulk's own (2026-11-04); macOS 11 is the first to export both,
and the forwarding layer prefers those. They are positional, leaving the file offset where it was;
refuse an `iovcnt` outside 1 to `IOV_MAX`, or lengths whose sum exceeds `SSIZE_MAX`, with `EINVAL`
before any I/O; and report a short transfer as the bytes moved. One iovec, or several moving at most
1 MiB in all, take a single `pread` or `pwrite` (several through a bounce buffer), and are as atomic as
that call. A larger transfer of several iovecs, or one whose bounce buffer cannot be allocated, takes one
call per iovec and stops at the first short or failed one; a concurrent writer to the same range can
interleave with it. `tests/preadv-pwritev-test.sh` checks the data, the offset, short reads at end of
file, and the errors, on every macOS against whichever implementation runs.

## Parity fixture

`tests/fixtures/libSystemWrapper-exports.txt` is the export list of Mavericks Forever's shipped
`libSystemWrapper.dylib`, sha256 `173e9b89c1941b6a1caa7c79c4dd015ae2e2117de9aed42f5d925ed70a8362d7`,
194 symbols:

    nm -gU libSystemWrapper.dylib | awk '{print $3}' | LC_ALL=C sort -u

## pselect

READ: 10.9's Libc-997.90.3 `gen/FreeBSD/pselect.c` is `__pthread_sigmask(SIG_SETMASK, mask)`, `select`,
then the old mask again; xnu has no `pselect` syscall before xnu-3248 (10.11). OpenSSH's `ppoll` compat
sits on it, and every binary of Mavergreen's OpenSSH 10.6p1-mavericks.3 imported `_pselect$1050`:
mavericks-vm run 42299349324 hung three hours with packer's `scp` a zombie its `sshd-session` never reaped.

READ: xnu-2422 `bsd/kern/kern_sig.c` `psignal_internal` calls `proc_knote(NOTE_SIGNAL)` for a
process-directed signal before its mask and ignore checks (line 1771), then takes `P_LINSIGNAL` (1775) and
only later sets the chosen thread's `uu_siglist`, which `sigpending` reads. A child's exit posts its
parent's SIGCHLD that way (`kern_exit.c`, `psignal(pp, SIGCHLD)`). So a kqueue `EVFILT_SIGNAL` knote sees
every post made after it attaches, and a post already past `proc_knote` when it attaches is seen by
neither it nor `sigpending` until `uu_siglist` is set.

MEASURED 2026-11-06 on a 10.9.5 guest, 2 vCPUs: a program that blocks SIGCHLD, lets a child exit, waits
for it to be pending, then calls `pselect` unblocking it, gets libc's `pselect` sleeping its whole 5 s
timeout with the handler run, on all five symbols. A probe with the child exiting 0-400 us after the
fork, and `pselect` called 0-400 us after that, lost 81-92 of each 3000 waits with libc's. A kqueue
registered at each call lost 5 or 6 of 3000, every one with the handler run at the unmask and no knote
recorded: the post under way at registration. A kqueue registered once per thread, as now, lost 0 of
27000. `tests/c/pselect_signal.c` holds the cases, among them the fork and new-thread ones; builds
missing the plain-path drain or the fork's re-registration each fail it.

MEASURED 2026-11-06, the same guest: a program that closes every descriptor above stderr and opens
`/dev/null`, as sshd does with `closefrom(3)`, took over the number of a kqueue cached without a check;
each wait then slept its whole timeout with the handler run (the readable `/dev/null` read as a post
whose drain failed), and with the number left closed every wait failed with `EBADF`. With the
`EVFILT_USER` marker checked before each use, both pass.

The legacy `_pselect` symbol does not hold `nfds` to `FD_SETSIZE` on 10.9 (MEASURED), unlike `$1050` and
`$NOCANCEL`; Recaulk's does as 10.9's does.

`librecaulk.a` has no constructor (`tests/rule-backfills-add-only.sh`), so a program linking it registers
its main thread's kqueue at that thread's first wait, as any thread does; `libRecaulkSystem.dylib`'s
override constructor registers it as the dylib loads.

## mmap's address hint

REPORTED 2026-12-13 by jdk-25: hotspot's ZGC reserves its heap with hinted, non-`MAP_FIXED` `mmap`s and gives up
after 8,192 misses, so about one JVM start in 100-600 failed; 3,000 of 3,000 4 TB hints missed in a plain C
program, and ending the hole below the hint with a 4 KB mapping made the hint hit.

READ: xnu-2422.115.4 (10.9) `osfmk/vm/vm_map.c` `vm_map_enter`, the `VM_FLAGS_ANYWHERE` path `bsd/kern/kern_mman.c`
takes for a mmap without `MAP_FIXED` (after rounding the hint up to a page): when the hint is below the entry
after `map->first_free`, it sets `start = first_free->vme_end`, the lowest free address, and never looks at the
hint again; only a hint at or past that entry is looked up. xnu-2782.1.97 (10.10) has the same code; xnu-3248.20.55
(10.11) searches its hole list from the hint. Read from the tags on github.com/apple-oss-distributions/xnu.

MEASURED 2026-12-13 on this 10.9.5 Mac: 0 of 200 hints in the first free hole hit, in a program on 10.9's
`mmap` and in programs on the unfixed `librecaulk.a` and `libRecaulkSystem.dylib`; 200 of 200 with the fix
(`tests/mmap-hint-test.sh`, which fills the small holes between images first so the hints lie in the first one).

`src/backfills/mmap_hint.c` is our own. On a kernel before xnu-3248 it reserves the hint's pages with
`mach_vm_allocate(VM_FLAGS_FIXED)`, an atomic is-it-free test that also keeps other threads out, then maps over the
reservation with the system's `mmap` and `MAP_FIXED` (`kern_mman.c`: `VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE`, whose
failure restores what it replaced). A taken range or a failing call falls back to the system's `mmap` with the
original arguments, so result and errno are the system's. In `librecaulk.a` it is weak and hidden
(`build/image-local-shadows.txt`); `libRecaulkSystem.dylib` exports it through `src/overrides/mmap_jit.c`.

## fma, fmal and truncl

REPORTED 2026-11-07 by Swift's `test/stdlib/FloatingPoint` on 10.9.5: `Double.addingProduct`, which calls
`fma` at -Onone, gave `fma(1+ε, ε-1, 1) = -ε²`; `Float80.round(.towardZero)` on `-0` gave `+0`.

READ: Apple's last published Libm, Libm-2026 (10.9), `Source/Intel/xmm_fma.c` computes `fma` from
26/27-bit splits accumulated in x87 long double with hand-made sticky bits, and `fmal` by a
head-and-tail sum that "only works in round-to-nearest", returns the product when it alone overflows,
and returns `c` when the product's exponent is below the denormals. `Source/Intel/fmaf.c` computes in
double and repairs the one double-rounding case. `Source/Intel/truncl.s`, x86_64, for `|x| < 1` builds
the zero from `andl $0x80000000, %edx` after `movswl %cx, %edx`: `%cx`, not the exponent it loaded into
`%eax`, so the sign is whatever the caller left in `%rcx`. 10.9.5's `/usr/lib/system/libsystem_m.dylib`
(current version 3047.16.0) disassembles to that `truncl` instruction for instruction. No later Libm
source has been published, so nothing says when, or whether, a later x86_64 macOS fixed these.

MEASURED 2026-11-07 on a 10.9.5 Mac (Ivy Bridge, no FMA instructions), with `tests/c/libm_fixes.c` and
the cases in `tests/c/libm_cases.h`, a, b, c with a*b+c rounded once in each of the four rounding modes by
exact rational arithmetic (`tests/c/gen_libm_cases.py`, Python's `fractions`), 331 cases each: 10.9's
`fma` rounded 18 of its 1324 wrong, in 7 cases, and its `fmal` 127, in 87. To nearest, `fma` gave the
reported cancellation the wrong sign and tiny results the wrong zero; `fmal` gave `inf` where only the
product overflows, NaN where `-inf` is due, misrounded denormal results and gave zeros the wrong sign,
`fmal(-0, 1, -0)` among them. The rest were in the directed modes. `truncl` gave 4 of 18 inputs a zero of the
wrong sign: here -0, -0.5, -0x1.fffffffffffffffep-1 and -0x1p-16445 gave +0, while a build of the same
test that evaluated each call twice saw +0, 0.5 and the others give -0, as `%rcx` changed. `fmaf`, `trunc`
and `truncf` passed every case. With 20031 cases per function, 10.9's `fma` was wrong in 50 and `fmal` in
5484 of the 80124 roundings each; Recaulk's in none.

Recaulk's `fma` computes a*b+c exactly in integers (a 192-bit sum with a sticky bit), rounds it to odd at
64 bits into an x87 long double, and lets the hardware's conversion round that to double: Boldo and
Melquiond (IEEE Trans. Computers 57(4), 2008) prove rounding to odd at p+2 or more bits followed by
rounding to p bits is one correct rounding, and the conversion raises the flags and honours the mode.
`fmal` rounds the same exact sum to 64 bits itself, in the current mode, down to the denormals, and raises
the flags with `feraiseexcept`. Infinities, NaNs and zero operands go to the hardware's `a*b+c`, which is
exact or correctly rounded for them, except a finite product with an infinite `c`, which is `c`.

They are used on every macOS: with no evidence that any later x86_64 libm is right, a version boundary
would be a guess, and a wrong one returns wrong results silently. Reconsider when a later x86_64 macOS
passes `tests/c/libm_fixes.c` against its own libm: forward from that version, as `pselect` does.

`fma` does not need that evidence where the CPU has FMA: `vfmadd` is IEEE 754's fusedMultiplyAdd on every
OS, in the MXCSR's rounding mode and raising its flags, which Darwin's `fesetround` and `fetestexcept` set
and read with the x87's. So `fma` uses it when CPUID leaf 1 reports FMA, AVX and OSXSAVE and XCR0 has the
SSE and YMM state bits, checked once. MEASURED by the review of the first round, on this Ivy Bridge: the
software path took 48.2 ns a call, 10.9's own 11.1 ns. `tests/c/libm_fixes.c`, linked to `librecaulk.a`,
runs every case through `fma`, through `___recaulk_fma_software` and, where the CPU has FMA, through
`___recaulk_fma_hardware`, and prints which it ran. IEEE 754-2008 7.2(c) leaves it to the implementation
whether infinity times zero plus a quiet NaN signals invalid. MEASURED 2026-11-07 in the 10.9.5 guest
under KVM on a Coffee Lake host, the first run of the hardware path: `vfmadd` returns the NaN and signals
nothing, as 10.9's `fmaf` does. So the software path and `fmal` do the same (the x87 has no fused
operation to follow, and one rule for both keeps `fma` and `fmal` alike); a signalling NaN still signals
invalid on every path, and the test holds all three to both.

`fmal` judges tininess after rounding, as the x87 does and so as `fma`'s final conversion does: IEEE 754
asks one convention of all operations. `fmal(0x1.0000000000000008p-16382, 0x1.fffffffffffffffcp-1,
-0x1.8p-16444)` rounds to the least normal and raises inexact only. `truncl` builds its result from the
bits, so it raises nothing, as C23's `trunc` does not.

## Declarations from later SDKs, for sdl3

The recipes `appkit-event-v4`, `appkit-window-v7`, `appkit-pasteboard-v1`, `coreaudio-types-v1`,
`iokit-hidkeys-v1`, `appkit-statusitem-v1`, `appkit-application-v3` and `appkit-touch-v1` copy each name and value
from the 11.3 SDK (`MacOSX11.3.sdk`, the later SDK on hand; Recaulk has no 10.10 to 10.15 SDK to find the first
that declared each):

| Name | Value | 11.3 SDK header |
|---|---|---|
| `NSPointingDeviceType{Unknown,Pen,Cursor,Eraser}` | 10.9's `NS*PointingDevice` | `AppKit.framework/Headers/NSEvent.h`, deprecating the old names at 10.12 |
| `NSEventButtonMask`, `NSEventButtonMaskPen{Tip,LowerSide,UpperSide}` | `NSUInteger`; 10.9's `NSPen*Mask` | `NSEvent.h`, the same |
| `NSEventSubtype`, `NSEventSubtype{MouseEvent,TabletPoint,TabletProximity}` | `short`; 10.9's `NS*EventSubtype` | `NSEvent.h`, the same |
| `contentLayoutRect` | readonly `NSRect`, 10.10 | `NSWindow.h`, `API_AVAILABLE(macos(10.10))` |
| `NSPasteboardType` | `NSString *`, extensible | `NSPasteboard.h` |
| `kAudioChannelLayoutTag_WAVE_6_1`, `_WAVE_7_1` | `(188U<<16) \| 7`, `(189U<<16) \| 8` | `CoreAudioTypes.framework/Headers/CoreAudioBaseTypes.h` |
| `kIOHIDTransport{USB,Bluetooth,I2C,SPI}Value` | `"USB"`, `"Bluetooth"`, `"I2C"`, `"SPI"` | `IOKit.framework/Headers/hid/IOHIDKeys.h` |
| `-[NSStatusItem button]` | 10.10, an `NSStatusBarButton *` there; declared `NSStatusItem *`, what 10.9 returns | `NSStatusItem.h` |
| `NSWindowListOptions`, `NSWindowListOrderedFrontToBack`, `enumerateWindowsWithOptions:usingBlock:` | `NSInteger` options, `1 << 0`, 10.12 | `NSApplication.h` |
| `NSTouchType`, `NSTouchTypeDirect`, `NSTouchTypeIndirect`, `-[NSTouch type]` | `NSInteger`, 0, 1, 10.12.2 | `NSTouch.h` |

`src/objc/status-item.m`, `src/objc/application-windows.m` and `src/objc/touch.m` are Recaulk's own, from those
headers' comments: the status item's deprecated setters "simply forward their calls onto the button property", so
on 10.9 the item is its own button (a separate stand-in would be a class made at run time, which Drydock's analyzer
refuses as runtime-class-creation); the window walk "by default" uses `-[NSApp windows]`; and a touch from a
trackpad is "indirect", the only kind 10.9 has.

## Names and values for libRecaulkObjC.dylib and its groups, for JavaFX

The recipes `appkit-application-v5`, `appkit-window-v9`, `appkit-color-v5`, `appkit-workspace-v1` and
`quartzcore-opengllayer-v1`, and the symbols `src/objc-dylib/` exports, copy each name, type and value from the same
11.3 SDK, the later SDK on hand. The values no header gives are Recaulk's choices, cited here:

| Name | Value | Source |
|---|---|---|
| `effectiveAppearance` | 10.14; `NSAppearanceNameAqua`'s appearance | `NSApplication.h`; 10.9 draws Aqua only |
| `NSWindowTitleVisibility`, `titleVisibility` | `NSInteger`; Visible 0, Hidden 1; 10.10 | `NSWindow.h` |
| `NSWindowToolbarStyle`, `toolbarStyle` | `NSInteger`; Automatic 0 to UnifiedCompact 4; 11.0; reads Expanded (1) | `NSWindow.h` |
| `performWindowDragWithEvent:`, `allowsAutomaticWindowTabbing` | 10.11, 10.12 | `NSWindow.h` |
| `accessibilityDisplayShouldReduceTransparency` | 10.10; NO | `NSAccessibility.h` (declared on `NSWorkspace`) |
| `NSWorkspaceOpenConfiguration` and its opens | 10.15; the properties and their defaults as the header's comments give them | `NSWorkspace.h` |
| `colorspace`, `setColorspace:` | `CGColorSpaceRef`, on `CAOpenGLLayer` | `QuartzCore.framework/Headers/CAOpenGLLayer.h` |
| `secondaryLabelColor`, `tertiaryLabelColor`, `quaternaryLabelColor`, `placeholderTextColor` | `controlTextColor` at alpha 0.5, 0.25, 0.1, 0.25 | Recaulk's: 10.10's dimmed text, which no header values |
| `systemBlueColor` and the 10.10 system colors | sRGB of 255: Blue 0 122 255, Brown 162 132 94, Gray 142 142 147, Green 40 205 65, Orange 255 149 0, Pink 255 45 85, Purple 175 82 222, Red 255 59 48, Yellow 255 204 0 | Apple's Human Interface Guidelines, macOS "Color", the light appearance |
| `systemTealColor` (10.12), `systemIndigoColor` (10.15) | 89 173 196; 88 86 214 | the same |
| `findHighlightColor` (10.13) | `yellowColor` | Recaulk's: 10.9's find highlight is yellow |
| the 10.14 content colors | `textColor`, `secondarySelectedControlColor`, `alternateSelectedControlColor`, `gridColor`, `controlAlternatingRowBackgroundColors`, `colorForControlTint:` | Recaulk's: 10.9's nearest named colors |
| `CGColorCreateCopyByMatchingToColorSpace` | 10.11; NULL for a NULL argument or a pattern space | `CoreGraphics.framework/Headers/CGColor.h` |
| `NSPasteboardTypeURL`, `NSPasteboardTypeFileURL` | `public.url`, `public.file-url` | `NSPasteboard.h`: "Equivalent to kUTTypeURL", `kUTTypeFileURL` |
| `NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification` | its own name | `NSAccessibility.h` |
| `MTLCreateSystemDefaultDevice`, `MTLCopyAllDevices` | nil; an empty array, both returned retained | `Metal.framework/Headers/MTLDevice.h` |
| `nw_path_monitor_*`, `nw_path_is_expensive`, `nw_path_is_constrained` | one initial callback with both cost flags false | `Network.framework/Headers/path_monitor.h`, `path.h` |
| `matrix_identity_float4x4` | four 16-byte columns of the identity | `simd/matrix.h` |
| `NSApplication`'s `delegate` | `weak` from 10.12 (AppKit 1504), assign before; zeroed by the application-delegate root | `NSApplication.h`, `@property (nullable, weak)`; `NSAppKitVersionNumber10_12` in `NSApplication.h` |

## Initial path delivery

The [macOS 15.8.3 arm64 comparison](https://github.com/Mavergreen/recaulk/actions/runs/49877831745)
ran `./monitor` three times. Each waiting and suspended case recorded one update,
one cancellation, no wrong queue, no late callback and no null path. Delivery on the
suspended queue survived cancellation before resume. Other OS versions and subsequent
route changes remain unverified.

Mavericks-Porting-Resources efc6b84's NetworkStub.m motivated the initial callback.
[JavaFX PlatformSupport](https://github.com/openjdk/jfx/blob/88b3f2ef5ca6fa25c9721aa13eaa7e98eaa1a629/modules/javafx.graphics/src/main/native-glass/mac/PlatformSupport.m#L129-L137)
reads both cost flags and refreshes preferences. Recaulk keeps its existing constant
answers. A JavaFX application run remains unverified.

## Dispatch class imports

`tests/c/dispatch_binary_imports.m` independently tests two binary imports requested
by the Mavericks Porting Resources libSystem wrapper. The Swift declaration test
covers a separate question. A temporary link stub gives the executable and bundle
weak class imports so they can exercise real dispatch objects even on a system
missing both exports. An absent binding is reported. Any binding must agree with
the provider and the registered class, and the class chains must match a clean
process before and after loading the bundle.

On 10.9.5 at 3c62379 with the plain build, `sh tests/dispatch-binary-imports.sh`
reported `OBJC_CLASS_$_OS_dispatch_queue unavailable` and
`OBJC_CLASS_$_OS_dispatch_source unavailable`. With Apple's tools,
`nm -m obj/test-bin/dispatch-binary-imports/linked` showed both as
`(undefined) weak external` from libRecaulkSystem. This leaves clients requiring
strong imports unsupported. No substitute classes ship with this test.

To repeat the strong control with the plain tree in `$RECAULK_TREE`, run

```sh
sed 's/__attribute__((weak_import))//g' tests/c/dispatch_binary_imports.m >obj/strong.m
clang -arch x86_64 -fblocks -DIMPORTS obj/strong.m -L"$RECAULK_TREE/lib" -lRecaulkSystem -framework Foundation -o obj/strong
```

With Apple's clang on the same host, ld listed both class symbols under
`Undefined symbols for architecture x86_64` and clang exited 1. This is a
characterization. A future provider should require both bindings in the test.

## Framework values

Wowfunhappy's Mavericks-Porting-Resources at efc6b84 identified these gaps in
`framework-stubs/FoundationWrapper.m` and `framework-stubs/CoreVideoWrapper.m`.
The declarations follow MacOSX11.3.sdk NSGeometry.h and MacOSX26.1.sdk CVBuffer.h.
The [native comparison](https://github.com/Mavergreen/recaulk/actions/runs/49877831745)
ran `./compare` on arm64 macOS 15.8.3. Each changed field compared unequal, signed
zeros compared equal and NaNs compared unequal. An empty buffer produced a non-null
empty dictionary. Both propagation modes retained only their original entries after
replacement, removal and buffer release. Concurrent mutation remains unverified.

## CoreVideo color metadata

Mavericks-Porting-Resources efc6b84's CoreVideoWrapper.m identifies the symbols.
The [reference run](https://github.com/Mavergreen/recaulk/actions/runs/49899111870/attempts/2)
compiled reference.m with `xcrun clang reference.m -framework Cocoa -framework CoreVideo -o reference`
and ran `./reference` on arm64 macOS 15.8.3. The three functions were sampled for
every integer from -1 through 256 and both signed int limits. Only 0 and 2 returned
NULL. The remaining values matched the table and decimal fallbacks in
`tests/c/framework_values.m`. Other integers follow the same pattern by inference.
The seven key and color strings matched the values in the test. Compare strings by
value. Pointer identity and behavior on other Apple releases remain unverified.

## Electron-Converter reference

The Electron-Converter reference comes from
<https://github.com/Wowfunhappy/Electron-Converter.git>. The initial commit
is `a8c8bfc4359d3e0cdc9b4286b57ab7989351eee1`. The pin is
`50646792971a554743669c2276d9c23ee8758b52`. The local import merge
`ad31b81a2b6d75ca262c6a4c09775b5fccc0997f` has the destination base
`3c6237960c76453905b3ef990386c1467047d54e` as its first parent and the original pin
as its second. Its `electron/upstream` subtree is the complete pinned tree,
`b551fbd385b2310ad07b936ff70ae5640b9bec59`. The original commits preserve
upstream authorship and dates. The upstream public-domain dedication and
warranty disclaimer are in `electron/upstream/LICENSE`.

Drydock owns `bin/`, `src/` and `tools/`, including the auxiliary framework
stub generator. Recaulk owns `runtime/` and the inherited behavioral `tests/`.
Each retains the pinned `.gitignore`, `LICENSE`, `README.md` and `docs/` under
the import prefix. The split is a test-only reference for future parity work.

From the root of a full clone containing the import merge, run:

```sh
sh tests/electron/provenance.sh
sh tests/electron/export-reference.sh "/absolute/path/to/new reference"
```

The exporter requires a new directory name under an existing parent. It reads
the pin from Git, extracts its archive, and checks the complete Git tree using
a fresh index. A successful export prints the tree ID above. If extraction or
verification fails after directory creation, choose a fresh name for the retry.
A checkout missing the pin requires a full clone containing the import.
Reconstruction does not run the converter or the inherited suite.

The provenance test verifies the merge parents, ancestry, imported tree and
license, and compares each retained path, blob and Git mode at HEAD.
`electron/upstream` is a vendored tree (`INGREDIENTS.md`, `vendored:`): its
files are never edited. `components/electron-converter/version` pins its
`DIGEST` and `TREE_SHA256`, `sh build/update-electron-converter.sh` is the only
writer, and `tests/electron-vendored.sh` checks the hash in the suite.
Adaptations live outside it, as patches applied at build time or as Recaulk's
own code.

Recaulk retains 55 upstream files. On the verification host,
`git ls-files electron/upstream | wc -l` returned `55`.
`rg -i 'electron/upstream|tests/electron' CMakeLists.txt Makefile packaging build`
returned no matches (status 1). `rg -n 'cp ' build/package-{pkg,linux-tarball}.sh`
showed the package inputs under the built product stage and the Linux
`lib`, `include` and `share` directories, plus named auxiliary payloads.
`build/test.sh` invokes Shipyard's `run-repo-tests.sh`. Its discovery loop on
this host was `for t in tests/*.sh tests/*.bats; do`. Expanding those globs
and counting regular files found 193 tests and zero Electron paths.

These selector checks were run on Mac OS X 10.9.5 with Git 2.56.1. Packaging
and installation were not run for this source-only split.

## Renaming without replacing

Rust 1.101.0's standard library calls `renamex_np(old, new, RENAME_EXCL)` for `fs::rename_noreplace`
(`library/std/src/sys/fs/unix.rs` line 1931), and 10.9 has neither it nor `renameatx_np`. Its link of a 10.9
program failed on `renamex_np` (Mavergreen/rust run 51718321161). Wowfunhappy's `renameatx_np` checked the new
name with `fstatat`, which follows a symbolic link, then called `renameat`, so a name made in between was
replaced, and it took `RENAME_SWAP` as a plain rename. `src/backfills/rename_excl.h`, Recaulk's own, replaces
it, and `renamex_np` is the same with `AT_FDCWD`.

This is the deviation record for both: partial semantics, by the coordinator's rulings of 2026-12-25, with no exit
but this one: the 10.12 behaviour can't be had on 10.9's kernel. `RENAME_EXCL` is `link` then `unlink`, whose
`EEXIST` is the no-replace guarantee; the flags 10.9 cannot honour, a directory and a symbolic link fail with
`ENOTSUP` (README "Renaming without replacing"). xnu-2422's `link` (`bsd/vfs/vfs_syscalls.c`, at
`xnu-2422.115.4`) looks the old name up with `FOLLOW`, links a directory on a filesystem with
`VFC_VFSDIRLINKS` for its owner, and checks the volume (`EXDEV`) before the new directory's permission. HFS+
keeps a file's ID when it first gains a second link (`bsd/hfs/hfs_link.c`, `hfs_makelink`), so the identity
checks after the link hold there.

Where it differs from 10.12, measured with the real `renamex_np(RENAME_EXCL)` on macOS 27.3 (APFS, case
insensitive):

- Another hard link of the same file at the new name: 10.12 fails with `EEXIST`, and so does Recaulk.
- The same path, or a case-only rename (`foo` to `FOO`), of a file with two links: 10.12 renames (returns 0).
  Recaulk fails with `EEXIST`, by ruling: with more than one link it can't tell that entry from another hard
  link, where `renameat` would report success having done nothing; a refusal is safe, a false success isn't.
  With one link, by both names in one directory, it calls `renameat`, and matches 10.12 for the same
  path, a case-only rename and an NFC-to-NFD one; by two directories, or two descriptors of one, it fails
  with `EEXIST`, since a directory between could change before `renameat`, which would then replace.
- An immutable or append-only new directory: 10.12 fails with `EPERM`; `link` gives `EPERM` too, which Recaulk
  can't tell from a volume without hard links, so it fails with `ENOTSUP`. An immutable or append-only file
  matches (`EPERM`, checked before the link).
- A directory or a symbolic link: 10.12 renames; Recaulk fails with `ENOTSUP`, but renames a symbolic link (or a
  directory where it has one link) by its own entry as above.
- Another file at the new name after the link (the old name became a symbolic link, which the link followed,
  or another process replaced the new name): Recaulk can't tell which, fails with `ENOTSUP` and touches
  nothing, so in the first case the new name stays a hard link to what the symbolic link pointed at.
- When unlinking the old name fails and undoing the link fails too, 10.12 has moved nothing; Recaulk fails with
  the first unlink's `EPERM` and leaves both names (measured with an immutable old directory and an append-only
  new one). The same when the new name can't be checked after the link.
- The windows: the undo unlinks the new name only while `fstatat` finds the file it linked there, and the old
  name is unlinked only while it is the file moved; where the check doesn't match, nothing is touched and the
  original error stands. Each check narrows a race and doesn't close it, since a name can change between the
  check and the unlink, so another process's file can be lost in windows (b), (c) and (d) of README
  "Renaming without replacing"; (a), the new name replaced after the link, is closed, since the check after
  the link never unlinks. `tests/c/rename_excl_races.c` makes (b) and (c) happen at the step named, and
  shows (a) closed and the cases (d) was narrowed from refused. (d) needs a volume where the two names are separate
  entries swapped in under one name, which the test can't make; a fresh-context review found it, with an
  undo that unlinked another process's file after a symbolic-link swap, now removed.

## System directories

The 11.3 SDK's `sysdir.h` gives `sysdir_search_path_directory_t` and `sysdir_search_path_domain_mask_t` the
values of the 10.9 SDK's `NSSystemDirectories.h` `NSSearchPathDirectory` and `NSSearchPathDomainMask`, name for
name, and `sysdir_search_path_enumeration_state` its `NSSearchPathEnumerationState`, `unsigned int`. Rust
1.101.0's `std::os::darwin::fs` calls both enumeration functions (`library/std/src/os/darwin/fs/dirs.rs` lines
226 and 240). Recaulk's `sysdir.h` copies the names and values and spells out `os/base.h`'s `OS_ENUM` and
`OS_OPTIONS`, which the 10.9 SDK lacks, under their condition; with a later SDK it is that SDK's.
