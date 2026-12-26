#ifndef EH_NODE_FACTS_H
#define EH_NODE_FACTS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// What share/node/embedding.json of an installed Node says, and where its files are.
typedef struct {
    char prefix[1024], release[64], libnode[1024], snapshot[1024], cxx_product[64], cxx_min[64];
    char version[64];           // process.versions.node
    int64_t modules, napi;
} EHNodeFacts;
// 0, or a named refusal. It refuses what can't be read, and a file outside PREFIX. Whether this Node will do for an app is for
// the rules installed and chosen, in electron/runtime/content/EHLaunch.h. A core compares MODULES with its own.
int EHNodeFactsRead(const char *prefix, EHNodeFacts *out, char *why, size_t size);
int EHNodeImagesCheck(const EHNodeFacts *facts, char *why, size_t size);                 // after loading; § 6's rule, by load commands only
int EHReleaseAtLeast(const char *have, const char *want);                                // X.Y.Z-mavericks.N; -1: unreadable

#ifdef __APPLE__
// spec: electron/content/schemas/requirements-schema.json, rule installed -- the same before any of it is loaded, with the C++
//       library that libnode's load commands lead to
typedef struct {
    char *embedding;            // the text of embedding.json, for free(), or NULL if there is none that can be read
    size_t length;
    char product[64], version[64];      // of the C++ library. Both are "" if either can't be told
    EHNodeFacts facts;          // whole only if the read was
} EHNodeInstalled;
// Whether all of it could be read. If not, what could be is in OUT, and WHY says what couldn't.
int EHNodeInstalledRead(const char *prefix, EHNodeInstalled *out, char *why, size_t size);
// After loading, for a caller that isn't on a C++ library itself: whether the only libnode is the one of FACTS, on the only C++
// library of its name, which is at least what FACTS asks for. PRODUCT and VERSION are that library's.
typedef enum { EHNodeLoaded, EHNodeNotLoaded, EHNodeCxxWrong } EHNodeLoad;
EHNodeLoad EHNodeLoadedCheck(const EHNodeFacts *facts, char product[64], char version[64], char *why, size_t size);
// 0, and the product and version of the prefix that LIBRARY, a real path, is in, by the nearest mavergreen.plist above it.
int EHProductOf(const char *library, char product[64], char version[64], char *why, size_t size);
// By its name alone, in a load command or as a file.
int EHIsLibnode(const char *path);
#endif

#ifdef __cplusplus
}
#endif

#endif
