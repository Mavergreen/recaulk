// spec: tests/electron/node-facts.sh -- a core as small as one can be: C++ against node.h, compiled with embedding.json's
//       own flags, linked to libnode and to its libc++, and holding EHNodeFacts.c as the real ones do
#include <string>
#include <vector>

#include "EHNodeFacts.h"
#include "node.h"
#include "uv.h"

static_assert(NODE_MODULE_VERSION == 137, "EHNodeFacts.c accepts module version 137 only");

extern "C" __attribute__((visibility("default"))) int node_facts_core(const char *prefix, char *why, size_t size) {
  EHNodeFacts facts;
  if (EHNodeFactsRead(prefix, &facts, why, size) != 0) return -1;
  return EHNodeImagesCheck(&facts, why, size);
}

// Never called: it holds the link to libnode through a function that takes C++ objects
extern "C" __attribute__((visibility("default"))) int node_facts_start(int argc, char **argv) {
  auto started = node::InitializeOncePerProcess(std::vector<std::string>(argv, argv + argc));
  return started->exit_code() + static_cast<int>(uv_version());
}
