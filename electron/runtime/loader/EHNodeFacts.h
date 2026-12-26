#ifndef EH_NODE_FACTS_H
#define EH_NODE_FACTS_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct { char prefix[1024], release[64], libnode[1024], snapshot[1024], cxx_product[64], cxx_min[64]; } EHNodeFacts;
int EHNodeFactsRead(const char *prefix, EHNodeFacts *out, char *why, size_t size);      // 0, or a named refusal
int EHNodeImagesCheck(const EHNodeFacts *facts, char *why, size_t size);                 // after loading; § 6's rule, by load commands only
int EHReleaseAtLeast(const char *have, const char *want);                                // X.Y.Z-mavericks.N; -1: unreadable

#ifdef __cplusplus
}
#endif

#endif
