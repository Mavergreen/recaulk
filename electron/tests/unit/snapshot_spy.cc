// platform: 10.9 x86_64 -- in node_host this definition is found before libnode's, which is reached through RTLD_NEXT
// spec: electron/runtime/node/EHNodeSnapshot.h -- stands between the host and Node and says what crosses. It lets a snapshot
//       through only with EH_SOUND=1, so a host that has lost its check fails the test, and Node ends no process
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>

#include <string_view>
#include <vector>

#include "node.h"

node::EmbedderSnapshotData::Pointer node::EmbedderSnapshotData::FromBlob(std::string_view blob) {
    fprintf(stderr, "Node is given %zu bytes\n", blob.size());
    if (!getenv("EH_SOUND")) return {};
    using Real = node::EmbedderSnapshotData::Pointer (*)(std::string_view);
    Real real = (Real)dlsym(RTLD_NEXT, "_ZN4node20EmbedderSnapshotData8FromBlobENSt3__117basic_string_viewIcNS1_11char_traitsIcEEEE");
    if (!real) abort();
    return real(blob);
}

// The other way in, which in libnode would call libnode's own
node::EmbedderSnapshotData::Pointer node::EmbedderSnapshotData::FromBlob(const std::vector<char> &blob) {
    return FromBlob(std::string_view(blob.data(), blob.size()));
}
