// spec: tests/electron/loader.sh -- a library that is there for its name and its load commands. HAS and NEEDS are for one that
//       defines, and one that calls, what a libnode would have
int EHTestLibrary(void);
__attribute__((visibility("default"))) int EHTestNode(void);
#ifdef HAS
int EHTestNode(void) { return 1; }
#endif
#ifdef NEEDS
int EHTestLibrary(void) { return EHTestNode(); }
#else
int EHTestLibrary(void) { return 1; }
#endif
