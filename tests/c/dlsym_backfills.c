/*
 * Recaulk's dlsym at run time: one line per case, "ok <case>" or "FAIL <case>: <detail>"; exit non-zero on any FAIL.
 *
 * spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md sections 2 and 5 -- the system's answer always wins;
 * when it has none, an activated group's back-fill answers, for any handle, and dlerror() is consumed; otherwise
 * NULL, the system's error kept. tests/dlsym-backfills-test.sh links this source four ways:
 *   static-security          librecaulk-dlsym.a + -Wl,-u,___recaulk_dlsym_security          argv: security CERT
 *   static-system            librecaulk-dlsym.a + -Wl,-u,___recaulk_dlsym_system            argv: system
 *   static-none              librecaulk.a alone, no activator                               argv: none
 *   static-security-threads  as static-security, built with RECAULK_DLSYM_THREADS            argv: threads
 * and runs static-security and static-none with argv "print" to compare their RTLD_NEXT and RTLD_SELF answers.
 *
 * platform: every program is linked exporting only main, recaulk_dlsym_own and the mach header. An activated program
 * that exported its back-fills (the default) would let the system's own dlsym(RTLD_DEFAULT, ...) find them in the
 * main image, and a case using RTLD_DEFAULT would never reach the fallback. With the exports hidden, the system's
 * lookup misses on 10.9 for every back-filled name, through every handle, so the fallback is what answers.
 *
 * platform: "the system's answer" is __recaulk_system_dlsym(handle, name), librecaulk-dlsym.a's own route to libdyld's
 * dlsym (librecaulk.a's weak default in static-none). Each case compares Recaulk's dlsym with it: when the system has
 * an answer, Recaulk's must be that answer; when it has none, the case's own expectation holds. On 10.9 (Darwin 13)
 * each case that claims to reach the fallback also asserts that the system's answer is NULL, so a case that stops
 * reaching the fallback fails rather than passing vacuously. On a newer Mac the same assertions show the system wins.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <pthread.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

void *__recaulk_system_dlsym(void *handle, const char *name);
/* The 10.9 SDK declares neither; macOS 10.15 declares them in <spawn.h>. */
extern int posix_spawn_file_actions_addchdir_np(posix_spawn_file_actions_t *, const char *);
extern char **environ;

#define SECURITY "/System/Library/Frameworks/Security.framework/Security"
#define TRUST_NAME "SecTrustEvaluateWithError"

typedef bool (*trust_eval_fn)(SecTrustRef, CFErrorRef *);

static int fails, darwin;

static void report(int ok, const char *name, const char *detail) {
  if (ok) {
    printf("ok %s\n", name);
  } else {
    printf("FAIL %s: %s\n", name, detail);
    fails++;
  }
  fflush(stdout);
}

/* A program-defined name, exported, for the RTLD_SELF and RTLD_NEXT cases. */
int recaulk_dlsym_own(void);
int recaulk_dlsym_own(void) { return 7; }

static int darwin_major(void) {
  struct utsname u;
  return uname(&u) == 0 ? atoi(u.release) : 0;
}

static int same_image(const void *a, const void *b) {
  Dl_info ia, ib;
  return a && b && dladdr(a, &ia) && dladdr(b, &ib) && ia.dli_fbase == ib.dli_fbase;
}

static int owned_by(const void *p, const char *fragment) {
  Dl_info i;
  return p && dladdr(p, &i) && i.dli_fname && strstr(i.dli_fname, fragment);
}

/* spec: section 2 -- the system wins when it has an answer; the expectation when it has none. On 10.9, a case
 * claiming the fallback (want_system_null) also requires the system's answer to be NULL. */
static void expect(const char *name, void *got, void *sys, int want_system_null, void *when_system_null) {
  char d[256];
  if (darwin == 13 && want_system_null && sys) {
    snprintf(d, sizeof d, "on 10.9 the system's dlsym answered %p, so this case does not reach the fallback", sys);
    report(0, name, d);
  } else if (sys) {
    snprintf(d, sizeof d, "the system answered %p, Recaulk's dlsym %p", sys, got);
    report(got == sys, name, d);
  } else {
    snprintf(d, sizeof d, "the system has no answer; want %p, got %p", when_system_null, got);
    report(got == when_system_null, name, d);
  }
}

#ifndef RECAULK_DLSYM_THREADS
/* spec: section 5 constructor-first-call -- a lookup before main, through the fallback on 10.9 (exports hidden) */
static void *from_constructor;
__attribute__((constructor)) static void look_up_early(void) {
  from_constructor = dlsym(RTLD_DEFAULT, TRUST_NAME);
}
#endif

static void *security_handle(void) {
  void *h = dlopen(SECURITY, RTLD_LAZY);
  if (!h) {
    printf("FAIL setup: dlopen Security: %s\n", dlerror());
    exit(1);
  }
  return h;
}

static SecTrustRef trust_from(const char *path) {
  unsigned char buf[8192];
  FILE *f = fopen(path, "rb");
  size_t n;
  CFDataRef data;
  SecCertificateRef cert;
  SecPolicyRef policy;
  CFArrayRef certs;
  SecTrustRef trust = NULL;
  if (!f) return NULL;
  n = fread(buf, 1, sizeof buf, f);
  fclose(f);
  data = CFDataCreate(NULL, buf, (CFIndex)n);
  cert = SecCertificateCreateWithData(NULL, data);
  CFRelease(data);
  if (!cert) return NULL;
  policy = SecPolicyCreateBasicX509();
  certs = CFArrayCreate(NULL, (const void **)&cert, 1, &kCFTypeArrayCallBacks);
  if (SecTrustCreateWithCertificates(certs, policy, &trust) != errSecSuccess) trust = NULL;
  CFRelease(certs);
  CFRelease(policy);
  CFRelease(cert);
  return trust;
}

/* spec: section 5 -- dlsym(dlopen(Security), "SecTrustEvaluateWithError"). platform: a framework handle searches
 * Security and what it loads, never the main image, so on 10.9, whose Security lacks the name, only the fallback can
 * answer, and it answers with the program's own back-fill. On 10.14 and later Security has it, and the system wins. */
static void *framework_handle(const char *cert) {
  void *security = security_handle();
  void *sys = __recaulk_system_dlsym(security, TRUST_NAME);
  void *got = dlsym(security, TRUST_NAME);
  char d[256];
  if (sys) {
    /* The system wins; from 10.14 the answer is Security's own symbol. */
    snprintf(d, sizeof d, "the system answered %p, Recaulk's dlsym %p%s", sys, got,
        darwin == 13 ? " (on 10.9 Security has no such name, so the fallback is not reached)" : "");
    report(darwin != 13 && got == sys && (darwin < 18 || owned_by(got, "/Security.framework/")), "framework-handle", d);
  } else if (!got || !same_image(got, (void *)recaulk_dlsym_own)) {
    snprintf(d, sizeof d, "the system has no answer; want the program's own back-fill, got %p", got);
    report(0, "framework-handle", d);
  } else if (darwin == 13) {
    /* On 10.9, calling it evaluates a trust: a self-signed root no keychain trusts fails, with an error. */
    SecTrustRef trust = trust_from(cert);
    CFErrorRef err = NULL;
    bool ok = trust ? ((trust_eval_fn)got)(trust, &err) : true;
    snprintf(d, sizeof d, "evaluating a trust from %s: %s, error %p", cert, trust ? (ok ? "true" : "false") : "no trust",
        (void *)err);
    report(trust && !ok && err, "framework-handle", d);
    if (err) CFRelease(err);
    if (trust) CFRelease(trust);
  } else {
    report(darwin < 18, "framework-handle", "from 10.14 Security has the name, but the system's dlsym missed it");
  }
  return got;
}

/* platform: RTLD_DEFAULT searches every image; with the exports hidden, on 10.9 none has the name, so the fallback
 * answers, with the same back-fill the framework handle got. The pending error the failed system lookup left must be
 * consumed: dlerror() is NULL afterwards. */
static void default_handle(void *via_framework) {
  void *sys, *got;
  const char *e;
  (void)dlerror();
  sys = __recaulk_system_dlsym(RTLD_DEFAULT, TRUST_NAME);
  (void)dlerror();
  got = dlsym(RTLD_DEFAULT, TRUST_NAME);
  e = dlerror();
  if (sys) {
    expect("default-handle", got, sys, 1, NULL);
  } else {
    char d[256];
    snprintf(d, sizeof d, "want the framework handle's %p, got %p", via_framework, got);
    report(got && got == via_framework, "default-handle", d);
  }
  report(e == NULL, "dlerror-clear-on-hit", e ? e : "");
}

static void system_wins(void) {
  char d[128];
  void *got = dlsym(RTLD_DEFAULT, "malloc");
  snprintf(d, sizeof d, "got %p, malloc is %p", got, (void *)malloc);
  report(got == (void *)malloc, "system-wins", d);
}

static const char *describe(void *p) {
  Dl_info i;
  if (!p) return "NULL";
  if (p == (void *)recaulk_dlsym_own) return "own";
  if (!dladdr(p, &i) || !i.dli_fname) return "unknown";
  return i.dli_fname;
}

/* spec: section 5 -- RTLD_NEXT, RTLD_SELF and a dlopen'ed handle answer as without Recaulk; the shell compares this
 * mode's output from static-security and static-none. RTLD_NEXT for recaulk_dlsym_own and libz for a name it lacks
 * miss in the system, so they reach the fallback, which has nothing to add. */
static void print_next_self(void) {
  void *z = dlopen("/usr/lib/libz.1.dylib", RTLD_LAZY);
  printf("next strlen %s\n", describe(dlsym(RTLD_NEXT, "strlen")));
  printf("self strlen %s\n", describe(dlsym(RTLD_SELF, "strlen")));
  printf("next own %s\n", describe(dlsym(RTLD_NEXT, "recaulk_dlsym_own")));
  printf("self own %s\n", describe(dlsym(RTLD_SELF, "recaulk_dlsym_own")));
  printf("libz zlibVersion %s\n", describe(z ? dlsym(z, "zlibVersion") : NULL));
  printf("libz missing %s\n", describe(z ? dlsym(z, "recaulk_no_such_name") : (void *)1));
}

static void next_self_unchanged(void) {
  void *z = dlopen("/usr/lib/libz.1.dylib", RTLD_LAZY);
  void *self_own = dlsym(RTLD_SELF, "recaulk_dlsym_own");
  void *next_own = dlsym(RTLD_NEXT, "recaulk_dlsym_own");
  void *next_strlen = dlsym(RTLD_NEXT, "strlen");
  void *self_strlen = dlsym(RTLD_SELF, "strlen");
  void *zv = z ? dlsym(z, "zlibVersion") : NULL;
  void *zm = z ? dlsym(z, "recaulk_no_such_name") : (void *)1;
  char d[512];
  snprintf(d, sizeof d, "self own %p (own %p), next own %p, next strlen %p, self strlen %p, libz %p zlibVersion %p missing %p",
      self_own, (void *)recaulk_dlsym_own, next_own, next_strlen, self_strlen, z, zv, zm);
  report(self_own == (void *)recaulk_dlsym_own && !next_own && next_strlen && next_strlen == self_strlen
      && owned_by(next_strlen, "/usr/lib/") && z && zv && !zm, "next-self-unchanged", d);
}

/* platform: a name in no table, through RTLD_DEFAULT: the system misses, the fallback has nothing, the error stays */
static void dlerror_kept_on_miss(void) {
  void *got;
  const char *e;
  (void)dlerror();
  got = dlsym(RTLD_DEFAULT, "recaulk_no_such_name");
  e = dlerror();
  report(!got && e && strstr(e, "recaulk_no_such_name"), "dlerror-kept-on-miss", e ? e : "dlerror() is NULL");
}

/* spec: section 3 -- the posix_spawn chdir pair and the report-failure stub __chk_fail are never answered. platform:
 * the program holds Recaulk's copies but exports neither, and 10.9's libSystem has neither, so on 10.9 the lookup
 * misses in the system and reaches the fallback, whose tables must not hold them. Newer systems answer themselves. */
static void never_answered(void) {
  static const char *const names[] = {"posix_spawn_file_actions_addchdir_np", "posix_spawn_file_actions_addfchdir_np", "__chk_fail"};
  size_t i;
  for (i = 0; i < sizeof names / sizeof *names; i++) {
    char what[128];
    void *sys = __recaulk_system_dlsym(RTLD_DEFAULT, names[i]);
    snprintf(what, sizeof what, "never-answered %s", names[i]);
    expect(what, dlsym(RTLD_DEFAULT, names[i]), sys, 1, NULL);
  }
}

/* spec: section 5 -- exactly the name: no leading underscore matches; a NULL name gives NULL, with no crash (10.9's
 * own dlsym dereferences a NULL name, so Recaulk's answers it before the system is asked), and leaves dlerror() as it
 * was: an error set just before is still there */
static void exact_names(void) {
  void *security = security_handle();
  void *sys = __recaulk_system_dlsym(security, "_" TRUST_NAME);
  void *underscored = dlsym(security, "_" TRUST_NAME);
  void *null_name;
  const char *e;
  char d[256];
  (void)dlerror();
  (void)dlsym(RTLD_DEFAULT, "recaulk_no_such_name");
  null_name = dlsym(RTLD_DEFAULT, NULL);
  e = dlerror();
  snprintf(d, sizeof d, "_%s gave %p (the system's %p); a NULL name %p, dlerror() then %s", TRUST_NAME, underscored,
      sys, null_name, e ? e : "NULL");
  report(!sys && !underscored && !null_name && e && strstr(e, "recaulk_no_such_name"), "exact-names", d);
}

static void constructor_first_call(void *via_framework) {
#ifndef RECAULK_DLSYM_THREADS
  char d[128];
  snprintf(d, sizeof d, "the constructor got %p; main's default-handle lookup %p", from_constructor, via_framework);
  report(from_constructor != NULL && from_constructor == via_framework, "constructor-first-call", d);
#else
  (void)via_framework;
#endif
}

/* platform: posix_spawn_chdir.c finds the system's posix_spawn with an internal RTLD_NEXT lookup, through
 * ___recaulk_system_dlsym; the child must still start in the directory, and the parent get control back */
static void internal_lookups_bypass(void) {
  char dir[PATH_MAX], real[PATH_MAX], out[PATH_MAX];
  char tmpl[] = "/tmp/dlsym-backfills.XXXXXX";
  char *argv[] = {"/bin/pwd", "-P", NULL};
  posix_spawn_file_actions_t fa;
  int p[2], rc, st;
  pid_t pid;
  ssize_t n, got = 0;
  char d[PATH_MAX * 2 + 64];
  if (!mkdtemp(tmpl) || !realpath(tmpl, real) || pipe(p) != 0) {
    report(0, "internal-lookups-bypass", strerror(errno));
    return;
  }
  snprintf(dir, sizeof dir, "%s", real);
  posix_spawn_file_actions_init(&fa);
  posix_spawn_file_actions_addchdir_np(&fa, dir);
  posix_spawn_file_actions_adddup2(&fa, p[1], 1);
  posix_spawn_file_actions_addclose(&fa, p[0]);
  rc = posix_spawn(&pid, argv[0], &fa, NULL, argv, environ);
  close(p[1]);
  while (rc == 0 && (n = read(p[0], out + got, sizeof out - 1 - (size_t)got)) > 0) got += n;
  close(p[0]);
  out[got] = 0;
  if (got && out[got - 1] == '\n') out[got - 1] = 0;
  if (rc == 0) waitpid(pid, &st, 0);
  posix_spawn_file_actions_destroy(&fa);
  rmdir(dir);
  snprintf(d, sizeof d, "posix_spawn returned %d; the child ran in '%s', want '%s'", rc, out, dir);
  report(rc == 0 && strcmp(out, dir) == 0, "internal-lookups-bypass", d);
}

/* spec: section 5 -- a forwarded name the system lacks, called through its trampoline, returns (no recursion) with
 * the back-fill's result. platform: clock_gettime is a librecaulk.a trampoline in the system group's table. Its
 * resolver (src/forward/resolve.c) looks the name up with RTLD_NEXT through ___recaulk_system_dlsym: on 10.10 and
 * 10.11 that lookup misses, and were it answered from the table it would hand the trampoline back to itself. On 10.9
 * the resolver skips the lookup (its floor), so the case asserts the mechanism directly: the public dlsym's RTLD_NEXT
 * answer is the trampoline itself, the fallback's, while ___recaulk_system_dlsym's is NULL. Then it calls it. */
static void trampoline_no_recursion(void) {
  struct timespec ts = {0, 0};
  void *sys = __recaulk_system_dlsym(RTLD_NEXT, "clock_gettime");
  void *pub = dlsym(RTLD_NEXT, "clock_gettime");
  int rc = clock_gettime(CLOCK_REALTIME, &ts);
  char d[256];
  snprintf(d, sizeof d, "system %p, dlsym %p, trampoline %p; clock_gettime returned %d at %ld", sys, pub,
      (void *)clock_gettime, rc, (long)ts.tv_sec);
  if (darwin == 13) {
    report(!sys && pub == (void *)clock_gettime && rc == 0 && ts.tv_sec > 1700000000, "trampoline-no-recursion", d);
  } else {
    report((sys ? pub == sys : pub == (void *)clock_gettime) && rc == 0 && ts.tv_sec > 1700000000,
        "trampoline-no-recursion", d);
  }
}

/* spec: section 5 -- a group not activated gates its names: NULL (10.9), the system's answer otherwise */
static void gated(const char *name) {
  char what[64];
  void *security = security_handle();
  void *sys = __recaulk_system_dlsym(security, TRUST_NAME);
  snprintf(what, sizeof what, "%s framework-handle", name);
  expect(what, dlsym(security, TRUST_NAME), sys, 1, NULL);
  sys = __recaulk_system_dlsym(RTLD_DEFAULT, TRUST_NAME);
  snprintf(what, sizeof what, "%s default-handle", name);
  expect(what, dlsym(RTLD_DEFAULT, TRUST_NAME), sys, 1, NULL);
}

#define THREADS 8
static volatile int go;
static void *thread_found[THREADS];
static void *look_up(void *slot) {
  while (!__atomic_load_n(&go, __ATOMIC_ACQUIRE)) {}
  *(void **)slot = dlsym(RTLD_DEFAULT, TRUST_NAME);
  return NULL;
}

/* spec: section 2 "Reaching the system's dlsym" -- found lazily on first use: 8 threads make the first lookup at once */
static void concurrent_first_call(void) {
  pthread_t t[THREADS];
  int i, ok = 1;
  char d[256];
  for (i = 0; i < THREADS; i++) pthread_create(&t[i], NULL, look_up, &thread_found[i]);
  __atomic_store_n(&go, 1, __ATOMIC_RELEASE);
  for (i = 0; i < THREADS; i++) pthread_join(t[i], NULL);
  for (i = 0; i < THREADS; i++) ok = ok && thread_found[i] && thread_found[i] == thread_found[0];
  snprintf(d, sizeof d, "thread 0 got %p; some thread got another or NULL", thread_found[0]);
  report(ok, "concurrent-first-call", d);
}

int main(int argc, char **argv) {
  const char *mode = argc > 1 ? argv[1] : "";
  darwin = darwin_major();
  if (strcmp(mode, "threads") == 0) {
    concurrent_first_call();
  } else if (strcmp(mode, "print") == 0) {
    print_next_self();
  } else if (strcmp(mode, "security") == 0 && argc > 2) {
    void *via_framework = framework_handle(argv[2]);
    default_handle(via_framework);
    system_wins();
    next_self_unchanged();
    dlerror_kept_on_miss();
    never_answered();
    exact_names();
    constructor_first_call(via_framework);
    internal_lookups_bypass();
  } else if (strcmp(mode, "system") == 0) {
    gated("group-gates");
    never_answered();
    trampoline_no_recursion();
  } else if (strcmp(mode, "none") == 0) {
    gated("none-today");
  } else {
    fprintf(stderr, "usage: %s security CERT | system | none | threads | print\n", argv[0]);
    return 2;
  }
  return fails != 0;
}
